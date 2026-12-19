import AppKit
import Foundation

/// The app's Speaker ID state: people, voice prints, per-meeting decisions
/// and the background listener. Every user action goes through here, so the
/// transcript files, the voice prints and the matcher's snapshot stay in step.
@MainActor
final class SpeakerIDStore: ObservableObject {
    static let shared = SpeakerIDStore()

    @Published var data: VoicePrintData
    @Published private(set) var reviewItems: [ReviewItem] = []
    @Published private(set) var job: Job?
    @Published var lastError: String?
    private(set) var config: SpeakerIDConfig
    private var listener: VoiceListener?
    private var gateTimer: Timer?

    struct Job: Equatable {
        enum Kind: Equatable { case build, scan, find(UUID) }
        var kind: Kind
        var done: Int
        var total: Int
        var current: String
        var peopleDone: [String]
        var peopleTotal: Int
        var startedAt: Date
        var audioMinutesDone: Double
        var audioMinutesTotal: Double
        var paused: Bool

        /// Minutes left, from the pace so far (audio minutes per wall second).
        var minutesLeft: Int? {
            let elapsed = Date().timeIntervalSince(startedAt)
            guard audioMinutesDone > 5, elapsed > 20 else { return nil }
            let rate = audioMinutesDone / elapsed
            return max(1, Int(((audioMinutesTotal - audioMinutesDone) / rate / 60).rounded(.up)))
        }
    }

    private init() {
        data = VoicePrintData.load()
        config = SpeakerIDConfig.load(from: VoicePrintData.directory)
        publish()
    }

    // MARK: Snapshot

    /// Republishes the matcher's snapshot and the review queue. Call after every change.
    func publish() {
        let snap = data.snapshot(config: config, policy: SpeakerIDSettings.policy, enabled: SpeakerIDSettings.enabled)
        SpeakerIDEngine.current.withLock { $0 = snap }
        reviewItems = computeReview()
    }

    private func commit(reEvaluate: Bool = false) {
        if reEvaluate { data.evaluate(config: config) }
        do { try data.save() } catch { lastError = "Couldn’t save voice prints: \(error.localizedDescription)" }
        publish()
    }

    var snapshot: VoicePrintSnapshot { SpeakerIDEngine.snapshot }
    var hasVoicePrints: Bool { !data.prototypes.isEmpty }

    func readiness(_ id: UUID) -> Readiness { data.readiness(id, config: config) }
    func stats(_ id: UUID) -> PersonStats { data.stats[id] ?? PersonStats() }
    func person(_ id: UUID?) -> SpeakerPerson? { data.person(id) }
    var readyMeetings: Int { config.readyMeetings }
    var enrolMeetings: Int { config.enrolMeetings }

    /// People the matcher can name or suggest, then those still learning.
    var recognized: [SpeakerPerson] {
        data.people.filter { !$0.isMe && readiness($0.id) != .learning }
            .sorted { (data.meetingCount($0.id), $1.name) > (data.meetingCount($1.id), $0.name) }
    }
    var learning: [SpeakerPerson] {
        data.people.filter { !$0.isMe && readiness($0.id) == .learning }
            .sorted { (data.meetingCount($0.id), $1.name) > (data.meetingCount($1.id), $0.name) }
    }
    var autoCount: Int { data.people.filter { $0.isMe || snapshot.mayAutoName($0.id) }.count }

    /// Names typed in past meetings, for the first-run sentence.
    func typedPeopleCount() -> Int {
        Set(Library.shared.meetings.flatMap { m in
            m.speakers.compactMap { SpeakerIDEngine.typedName(app: m.app, key: $0.key, display: $0.value) }
        }).count
    }

    // MARK: New meetings (called by the processor, after the transcript is written)

    func recordNewMeeting(voices: MeetingVoices, decisions: [LabelDecision]) {
        try? VoicePrintData.saveVoices(voices)
        guard !decisions.isEmpty else { return }
        let ask = SpeakerIDSettings.askAfterMeeting
            && decisions.contains { $0.kind == .suggested || ($0.kind == .unknown && $0.speechS >= 20 && $0.original != "Me") }
        data.meetings[voices.meetingID] = MeetingSpeakerState(
            meetingID: voices.meetingID, folderName: voices.folderName, title: voices.title, date: voices.date,
            labels: Dictionary(uniqueKeysWithValues: decisions.map { ($0.label, $0) }), reviewPending: ask, source: "new")
        commit()
    }

    func state(for meeting: MeetingSummary) -> MeetingSpeakerState? {
        if let id = meetingID(meeting), let s = data.meetings[id] { return s }
        return nil
    }

    /// transcript.json "id" (the library already read it), else the folder name.
    func meetingID(_ m: MeetingSummary) -> String? { m.meetingID ?? m.folder.lastPathComponent }

    func meeting(for state: MeetingSpeakerState) -> MeetingSummary? { meeting(id: state.meetingID, folderName: state.folderName) }

    func meeting(id: String, folderName: String) -> MeetingSummary? {
        let all = Library.shared.meetings
        if let m = all.first(where: { $0.folder.lastPathComponent == folderName }) { return m }
        // Notes can retitle the folder; its "yyyy-MM-dd HH.mm" stamp stays.
        let stamp = String(folderName.prefix(16))
        return all.first { $0.folder.lastPathComponent.hasPrefix(stamp) && meetingID($0) == id }
    }

    func finishReview(_ meeting: MeetingSummary) {
        guard let id = meetingID(meeting), data.meetings[id]?.reviewPending == true else { return }
        data.meetings[id]?.reviewPending = false
        commit()
    }

    // MARK: Answers in a meeting

    /// "Confirm": names every line of that label and adds the speech to their voice print.
    func confirm(_ meeting: MeetingSummary, label: String) throws {
        guard let id = meetingID(meeting), var d = data.meetings[id]?.labels[label],
              let pid = d.personID, let person = data.person(pid) else { return }
        try Library.shared.renameSpeaker(meeting, label: label, to: person.isMe ? "Me" : person.name)
        d.kind = .confirmed
        data.meetings[id]?.labels[label] = d
        addPrototype(meeting: meeting, meetingID: id, label: label, personID: pid, source: "confirmed")
        writeProvenance(meeting, id: id)
        commit(reEvaluate: true)
    }

    /// "Not Jordan": never suggested for this voice again, and a mistake on Jordan's record.
    /// An automatic name goes back to what the label was.
    func reject(_ meeting: MeetingSummary, label: String) throws {
        guard let id = meetingID(meeting), var d = data.meetings[id]?.labels[label], let pid = d.personID else { return }
        if d.kind == .auto || d.kind == .confirmed {
            try Library.shared.renameSpeaker(meeting, label: label, to: d.original)
            data.prototypes.removeAll { $0.meetingID == id && $0.label == label && $0.personID == pid && $0.source == "confirmed" }
        }
        let vec = voices(id).flatMap { v in VoiceMath.centroid(v.clusters.filter { $0.label == label && !$0.echo }.map(\.vector)) }
        data.negatives.append(VoiceNegative(meetingID: id, label: label, personID: pid, vector: vec, date: Date()))
        d.kind = .rejected
        data.meetings[id]?.labels[label] = d
        writeProvenance(meeting, id: id)
        commit(reEvaluate: true)
    }

    /// "Someone else…" / naming a new voice: a typed name, as the rename popover does.
    func assign(_ meeting: MeetingSummary, label: String, name: String) throws {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        if let id = meetingID(meeting), let d = data.meetings[id]?.labels[label], let pid = d.personID,
           d.kind == .suggested || d.kind == .auto, data.person(pid)?.name.lowercased() != n.lowercased() {
            try reject(meeting, label: label)
        }
        try Library.shared.renameSpeaker(meeting, label: label, to: n)
        learnFromRename(meeting, label: label, name: n)
    }

    /// Any rename in a transcript is a name the user typed: it becomes part of that person's voice print.
    func learnFromRename(_ meeting: MeetingSummary, label: String, name: String) {
        guard let id = meetingID(meeting) else { return }
        data.prototypes.removeAll { $0.meetingID == id && $0.label == label }
        if var d = data.meetings[id]?.labels[label] {
            if let pid = d.personID, d.kind == .suggested, data.person(pid)?.name.lowercased() != name.lowercased() {
                data.negatives.append(VoiceNegative(meetingID: id, label: label, personID: pid, vector: nil, date: Date()))
            }
            d.kind = SpeakerIDEngine.isGeneric(name) ? .unknown : .confirmed
            d.personID = nil
            d.personName = name
            data.meetings[id]?.labels[label] = d
        }
        guard !SpeakerIDEngine.isGeneric(name), !data.forgottenNames.contains(name) else { commit(reEvaluate: true); return }
        let person = data.person(named: name) ?? {
            let p = data.newPerson(name)
            data.upsert(p)
            return p
        }()
        data.meetings[id]?.labels[label]?.personID = person.id
        addPrototype(meeting: meeting, meetingID: id, label: label, personID: person.id, source: "typed")
        writeProvenance(meeting, id: id)
        commit(reEvaluate: true)
    }

    private func voices(_ id: String) -> MeetingVoices? { VoicePrintData.loadVoices(id) }

    private func addPrototype(meeting: MeetingSummary, meetingID id: String, label: String, personID: UUID, source: String) {
        guard let v = voices(id) else { return }
        let cs = v.clusters.filter { $0.label == label && !$0.echo }
        guard !cs.isEmpty, let vec = VoiceMath.centroid(cs.map(\.vector)) else { return }
        let src = MeetingSource.load(meeting.folder)
        let cluster = cs.map(\.id).joined(separator: "+")
        data.prototypes.removeAll { $0.meetingID == id && $0.label == label }
        data.prototypes.append(VoicePrototype(
            id: UUID(), personID: personID, meetingID: id,
            group: data.prototypes.first { $0.meetingID == id }?.group ?? id,
            folderName: meeting.folder.lastPathComponent, meetingTitle: meeting.title, meetingDate: meeting.createdAt,
            track: cs[0].track, cluster: cluster, label: label, vector: vec, speechS: cs.reduce(0) { $0 + $1.speechS },
            source: source, clips: VoicePrintData.clips(for: cs, all: v.clusters, source: src)))
    }

    /// The `speaker_id` block in transcript.json: where each name came from.
    /// No voice vectors, only names, decisions and scores. Meeting Scribe ignores it.
    private func writeProvenance(_ meeting: MeetingSummary, id: String) {
        guard let s = data.meetings[id] else { return }
        try? JSONFileEditor.upsert(key: "speaker_id", with: Self.provenance(s.labels.values.sorted { $0.label < $1.label }, model: config.model),
                                   in: meeting.folder.appendingPathComponent("transcript.json"))
        Library.shared.reloadOne(meeting.folder)
    }

    nonisolated static func provenance(_ ds: [LabelDecision], model: String) -> JSON {
        func r3(_ x: Double) -> JSON { .number((x * 1000).rounded() / 1000) }
        return .object([
            ("version", .int(1)),
            ("model", .string(model)),
            ("updated_at", .string(TranscriptStore.formatter("yyyy-MM-dd'T'HH:mm:ss").string(from: Date()))),
            ("labels", .object(ds.map { d in
                (d.label, .object([
                    ("decision", .string(d.kind.rawValue)),
                    ("name", d.personName.map { .string($0) } ?? .null),
                    ("was", .string(d.original)),
                    ("score", r3(Double(d.score))),
                    ("p", r3(d.p)),
                ]))
            })),
        ])
    }

    // MARK: People

    func setAutoLabel(_ id: UUID, _ on: Bool) {
        guard var p = data.person(id) else { return }
        p.autoLabel = on
        data.upsert(p)
        commit()
    }

    /// ✓ on a clip keeps it in the voice print for good.
    func pin(_ protoID: UUID) {
        guard let i = data.prototypes.firstIndex(where: { $0.id == protoID }) else { return }
        data.prototypes[i].pinned.toggle()
        if data.prototypes[i].pinned { data.prototypes[i].excluded = false; data.prototypes[i].excludeReason = nil }
        commit(reEvaluate: true)
    }

    /// ✗ on a clip: out of the voice print, and the line is flagged for a new name.
    func excludeClip(_ protoID: UUID) {
        guard let i = data.prototypes.firstIndex(where: { $0.id == protoID }) else { return }
        let p = data.prototypes[i]
        data.prototypes[i].excluded = true
        data.prototypes[i].pinned = false
        data.prototypes[i].excludeReason = "You said this isn’t \(data.person(p.personID)?.firstName ?? "them")"
        data.dismissedReviews.remove("wrong:\(p.id)")
        commit(reEvaluate: true)
    }

    func setIncluded(_ protoID: UUID, _ on: Bool) {
        guard let i = data.prototypes.firstIndex(where: { $0.id == protoID }) else { return }
        data.prototypes[i].excluded = !on
        data.prototypes[i].excludeReason = on ? nil : "Left out by you"
        commit(reEvaluate: true)
    }

    /// Renames the person here and in every meeting where their name appears.
    func renameEverywhere(_ id: UUID, to newName: String) throws {
        let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var p = data.person(id), !n.isEmpty, n != p.name else { return }
        let old = p.name
        for m in Library.shared.meetings {
            for (label, name) in m.speakers where name == old { try Library.shared.renameSpeaker(m, label: label, to: n) }
        }
        p.aliases = Array(Set(p.aliases + [old])).filter { $0 != n }
        p.name = n
        data.upsert(p)
        for (k, s) in data.meetings { for (l, d) in s.labels where d.personID == id { data.meetings[k]?.labels[l]?.personName = n } }
        commit()
    }

    /// Merges a duplicate into another person (voice prints, answers and names everywhere).
    func merge(_ id: UUID, into target: UUID) throws {
        guard id != target, let from = data.person(id), var to = data.person(target) else { return }
        for m in Library.shared.meetings {
            for (label, name) in m.speakers where name == from.name { try Library.shared.renameSpeaker(m, label: label, to: to.name) }
        }
        for i in data.prototypes.indices where data.prototypes[i].personID == id { data.prototypes[i].personID = target }
        for i in data.negatives.indices where data.negatives[i].personID == id { data.negatives[i].personID = target }
        for (k, s) in data.meetings {
            for (l, d) in s.labels where d.personID == id {
                data.meetings[k]?.labels[l]?.personID = target
                data.meetings[k]?.labels[l]?.personName = to.name
            }
        }
        to.aliases = Array(Set(to.aliases + [from.name] + from.aliases))
        to.autoLabel = to.autoLabel || from.autoLabel
        to.isMe = to.isMe || from.isMe
        data.upsert(to)
        data.people.removeAll { $0.id == id }
        commit(reEvaluate: true)
    }

    /// Deletes their voice print and everything learned about their voice.
    /// Names already in transcripts stay. They are never enrolled again from typed names.
    func forget(_ id: UUID) {
        guard let p = data.person(id) else { return }
        data.prototypes.removeAll { $0.personID == id }
        data.negatives.removeAll { $0.personID == id }
        for (k, s) in data.meetings {
            for (l, d) in s.labels where d.personID == id {
                data.meetings[k]?.labels[l]?.personID = nil
                if d.kind == .suggested { data.meetings[k]?.labels[l]?.kind = .unknown }
            }
        }
        data.forgottenNames.formUnion([p.name] + p.aliases)
        data.people.removeAll { $0.id == id }
        commit(reEvaluate: true)
    }

    // MARK: Review queue

    func dismiss(_ item: ReviewItem) {
        data.dismissedReviews.insert(item.id)
        commit()
    }

    private func computeReview() -> [ReviewItem] {
        var out: [ReviewItem] = []
        let ppl = data.people
        let cents = Dictionary(uniqueKeysWithValues: ppl.compactMap { p in data.centroid(p.id).map { (p.id, $0) } })
        for (i, a) in ppl.enumerated() {
            for b in ppl[(i + 1)...] {
                let sameName = Self.spellingClose(a.name, b.name) || Self.shortName(a.name, b.name)
                guard let ca = cents[a.id], let cb = cents[b.id] else {
                    if sameName { out.append(ReviewItem(id: "same:\(Self.pairKey(a.id, b.id))", kind: .samePerson, personA: a.id, personB: b.id)) }
                    continue
                }
                let sim = VoiceMath.dot(ca, cb)
                // Voices are only compared once both have 3+ meetings: a print
                // from a single meeting is too rough to call two people alike.
                let bothEnrolled = readiness(a.id) != .learning && readiness(b.id) != .learning
                if sim >= config.tau || sameName {
                    // The one with more meetings is the merge target.
                    let (x, y) = data.meetingCount(a.id) >= data.meetingCount(b.id) ? (a.id, b.id) : (b.id, a.id)
                    out.append(ReviewItem(id: "same:\(Self.pairKey(a.id, b.id))", kind: .samePerson, personA: x, personB: y, similarity: sim))
                } else if bothEnrolled, sim >= config.tau - config.delta, !a.isMe, !b.isMe {
                    out.append(ReviewItem(id: "alike:\(Self.pairKey(a.id, b.id))", kind: .soundAlike, personA: a.id, personB: b.id, similarity: sim))
                }
            }
        }
        for p in data.prototypes where p.excluded && (p.excludeReason?.hasPrefix("Probably") == true || p.excludeReason?.hasPrefix("You said") == true) {
            out.append(ReviewItem(id: "wrong:\(p.id)", kind: .wrongClip, personA: p.personID, prototypeID: p.id, meetingID: p.meetingID, label: p.label))
        }
        for s in data.meetings.values where s.source == "scan" {
            for d in s.pending {
                out.append(ReviewItem(id: "past:\(s.meetingID)|\(d.label)", kind: .pastMeeting, personA: d.personID, meetingID: s.meetingID, label: d.label, similarity: d.score))
            }
        }
        let rank: [ReviewKind: Int] = [.samePerson: 0, .wrongClip: 1, .soundAlike: 2, .pastMeeting: 3]
        return out.filter { !data.dismissedReviews.contains($0.id) }
            .sorted { (rank[$0.kind]!, -$0.similarity) < (rank[$1.kind]!, -$1.similarity) }
    }

    nonisolated static func pairKey(_ a: UUID, _ b: UUID) -> String { [a.uuidString, b.uuidString].sorted().joined(separator: "|") }

    /// "Jordan" / "Jordan Patel": a first name alone that matches someone's full name.
    nonisolated static func shortName(_ a: String, _ b: String) -> Bool {
        let x = a.lowercased().split(separator: " "), y = b.lowercased().split(separator: " ")
        guard x.count != y.count, let short = (x.count < y.count ? x : y).first, (x.count < y.count ? x : y).count == 1 else { return false }
        return (x.count < y.count ? y : x).first == short && short.count >= 3
    }

    /// "Maya Linn" / "Maya Lin", "Elena Novack" / "Elena Novak".
    nonisolated static func spellingClose(_ a: String, _ b: String) -> Bool {
        let x = Array(a.lowercased()), y = Array(b.lowercased())
        guard x != y, abs(x.count - y.count) <= 2, min(x.count, y.count) >= 5 else { return false }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + [Int](repeating: 0, count: y.count)
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[y.count] <= 2
    }

    // MARK: Listening to past meetings

    /// Builds voice prints from every meeting with names the user typed.
    func buildVoicePrints() { run(.build) }
    /// Suggestions for past meetings that still have generic names (never changes them).
    func scanPastMeetings() { run(.scan) }
    func find(_ id: UUID) { run(.find(id)) }

    func cancelJob() { listener?.cancelled.withLock { $0 = true } }

    private func run(_ kind: Job.Kind) {
        guard job == nil else { return }
        guard LaunchGuard.isInstalledCopy else { lastError = LaunchGuard.notInstalledMessage; return }
        let library = TranscriptStore.library
        let config = self.config
        let forgotten = data.forgottenNames
        startGate()
        job = Job(kind: kind, done: 0, total: 0, current: "Reading the meetings library…", peopleDone: [], peopleTotal: 0,
                  startedAt: Date(), audioMinutesDone: 0, audioMinutesTotal: 0, paused: false)
        Task {
            let sources = await Task.detached(priority: .utility) { VoiceListener.sources(library: library) }.value
            let queue: [MeetingSource]
            switch kind {
            case .build:
                queue = VoiceListener.namedQueue(sources, forgotten: forgotten)
                job?.peopleTotal = Set(queue.flatMap { $0.typedNames.values }).subtracting(forgotten).count
            case .scan, .find:
                queue = sources.filter { !$0.audio.isEmpty && !$0.genericLabels.isEmpty }.reversed()
            }
            job?.total = queue.count
            let listener = VoiceListener(config: config)
            self.listener = listener
            let voices = await Task.detached(priority: .utility) {
                await listener.listen(queue) { p, v in
                    Task { @MainActor in
                        let store = SpeakerIDStore.shared
                        store.job?.done = p.done
                        store.job?.current = p.current
                        store.job?.peopleDone = p.peopleDone
                        store.job?.audioMinutesDone = p.audioMinutesDone
                        store.job?.audioMinutesTotal = p.audioMinutesTotal
                        if let v, kind != .build, let s = queue.first(where: { $0.meetingID == v.meetingID }) {
                            store.applyScan(s, v, focus: { if case .find(let id) = kind { return id } else { return nil } }())
                        }
                    }
                }
            }.value
            listener.release()
            self.listener = nil
            if kind == .build {
                let groups = DuplicateGroups.assign(sources)
                var d = data
                let started = job?.startedAt ?? Date()
                d = await Task.detached(priority: .utility) {
                    d.rebuild(sources: queue, voices: voices, groups: groups, config: config)
                    return d
                }.value
                // Keep anything the user changed while it was building (approvals).
                for p in data.people { if let i = d.people.firstIndex(where: { $0.id == p.id }) { d.people[i].autoLabel = p.autoLabel } }
                d.buildSeconds = Date().timeIntervalSince(started)
                d.meetingsListened = voices.count
                data = d
            }
            job = nil
            stopGate()
            commit()
        }
    }

    /// Past-meeting suggestions for one listened meeting (never auto, never a typed name).
    private func applyScan(_ s: MeetingSource, _ v: MeetingVoices, focus: UUID?) {
        if let existing = data.meetings[s.meetingID], existing.source == "new" { return }
        var ds: [LabelDecision]
        if let focus {
            ds = findDecisions(s, v, person: focus)
        } else {
            ds = SpeakerIDEngine.decide(
                clusters: v.clusters, names: s.speakers, meetingID: s.meetingID, in: snapshot,
                allowAuto: false, meLabel: s.meLabel, meByVoice: false, protectedLabels: Set(s.typedNames.keys))
        }
        // Keep earlier answers for this meeting.
        let old = data.meetings[s.meetingID]?.labels ?? [:]
        for i in ds.indices { if let o = old[ds[i].label], o.kind != .suggested && o.kind != .unknown { ds[i] = o } }
        for (l, o) in old where !ds.contains(where: { $0.label == l }) { ds.append(o) }
        guard ds.contains(where: { $0.kind != .unknown }) else { return }
        data.meetings[s.meetingID] = MeetingSpeakerState(
            meetingID: s.meetingID, folderName: s.folderName, title: s.title, date: s.date,
            labels: Dictionary(uniqueKeysWithValues: ds.map { ($0.label, $0) }), reviewPending: false, source: "scan")
        try? data.save()
        reviewItems = computeReview()
    }

    /// "Find Elena…": generic labels whose voice is closest to her, even while she is still learning.
    private func findDecisions(_ s: MeetingSource, _ v: MeetingVoices, person: UUID) -> [LabelDecision] {
        guard let c = data.centroid(person) else { return [] }
        let others = data.people.filter { $0.id != person }.compactMap { data.centroid($0.id) }
        var out: [LabelDecision] = []
        var byLabel: [String: [VoiceCluster]] = [:]
        for cl in v.clusters where !cl.echo { if let l = cl.label, s.genericLabels.contains(l) { byLabel[l, default: []].append(cl) } }
        for (label, cs) in byLabel {
            guard let vec = VoiceMath.centroid(cs.map(\.vector)) else { continue }
            let score = VoiceMath.dot(vec, c)
            let second = others.map { VoiceMath.dot(vec, $0) }.max() ?? 0
            guard score >= config.suggestTau, score > second,
                  !data.negatives.contains(where: { $0.meetingID == s.meetingID && $0.label == label && $0.personID == person }) else { continue }
            out.append(LabelDecision(
                label: label, track: cs[0].track, cluster: cs.map(\.id).joined(separator: "+"), original: s.speakers[label] ?? label,
                kind: .suggested, personID: person, personName: data.person(person)?.name, score: score, margin: score - second,
                p: data.calibration.p(score: score, margin: score - second), speechS: cs.reduce(0) { $0 + $1.speechS }))
        }
        return out
    }

    /// Pauses listening while the app records or transcribes, so a transcript never waits.
    private func startGate() {
        gateTimer?.invalidate()
        gateTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor in
                let busy = AppState.shared.isRecording || AppState.shared.isProcessing
                VoiceListener.paused.withLock { $0 = busy }
                if SpeakerIDStore.shared.job?.paused != busy { SpeakerIDStore.shared.job?.paused = busy }
            }
        }
    }

    private func stopGate() {
        gateTimer?.invalidate()
        gateTimer = nil
        VoiceListener.paused.withLock { $0 = false }
    }
}

extension JSONFileEditor {
    /// Replaces a top-level key, or adds it before the closing brace.
    static func upsert(key: String, with value: JSON, in url: URL) throws {
        guard let data = try? Data(contentsOf: url) else { throw LibraryError.unreadable }
        let bytes = [UInt8](data)
        if topLevelValueRange(key: key, in: bytes) != nil {
            try replace(key: key, with: value, in: url)
            return
        }
        guard let close = bytes.lastIndex(of: UInt8(ascii: "}")) else { throw LibraryError.editFailed("not an object") }
        var end = close
        while end > 0, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[end - 1]) { end -= 1 }
        let insert = Array((",\n " + JSON.quote(key) + ": " + value.render(indent: 1, level: 1) + "\n").utf8)
        let out = Array(bytes[..<end]) + insert + Array(bytes[close...])
        guard (try? JSONSerialization.jsonObject(with: Data(out))) != nil else { throw LibraryError.editFailed("result would not be valid JSON") }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".transcript.json.edit")
        try Data(out).write(to: tmp)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }
}
