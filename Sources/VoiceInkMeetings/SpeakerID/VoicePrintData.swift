import Foundation

/// Everything Speaker ID keeps, in one file in Application Support:
/// people, their voice-print building blocks, the "not them" answers, the
/// per-meeting decisions and the test results. Plain values, so the
/// command-line tools and the app share it.
struct VoicePrintData: Codable, Sendable {
    var version = 1
    var people: [SpeakerPerson] = []
    var prototypes: [VoicePrototype] = []
    var negatives: [VoiceNegative] = []
    var meetings: [String: MeetingSpeakerState] = [:]
    var stats: [UUID: PersonStats] = [:]
    var calibration: Calibration = .fallback
    var impostorTrials = 0
    var impostorFalseAccepts = 0
    var dismissedReviews: Set<String> = []
    /// Names the user asked to forget: never enrolled again from typed names.
    var forgottenNames: Set<String> = []
    var builtAt: Date?
    var buildSeconds: Double?
    var meetingsListened = 0

    // MARK: Files

    static var directory: URL {
        if let custom = ProcessInfo.processInfo.environment["VIM_SPEAKER_ID_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return TranscriptStore.stagingRoot.deletingLastPathComponent().appendingPathComponent("Speaker ID", isDirectory: true)
    }

    static func fileURL(_ dir: URL = directory) -> URL { dir.appendingPathComponent("voiceprints.json") }
    static func voicesDir(_ dir: URL = directory) -> URL { dir.appendingPathComponent("voices", isDirectory: true) }

    static func load(_ dir: URL = directory) -> VoicePrintData {
        guard let data = try? Data(contentsOf: fileURL(dir)) else { return VoicePrintData() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return (try? dec.decode(VoicePrintData.self, from: data)) ?? VoicePrintData()
    }

    func save(_ dir: URL = Self.directory) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        let data = try enc.encode(self)
        try data.write(to: Self.fileURL(dir), options: .atomic)
    }

    static func loadVoices(_ meetingID: String, dir: URL = directory) -> MeetingVoices? {
        guard let data = try? Data(contentsOf: voicesDir(dir).appendingPathComponent(safe(meetingID) + ".json")) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(MeetingVoices.self, from: data)
    }

    static func saveVoices(_ v: MeetingVoices, dir: URL = directory) throws {
        let d = voicesDir(dir)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        try enc.encode(v).write(to: d.appendingPathComponent(safe(v.meetingID) + ".json"), options: .atomic)
    }

    static func safe(_ s: String) -> String {
        s.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
    }

    // MARK: Derived

    func person(_ id: UUID?) -> SpeakerPerson? { id.flatMap { i in people.first { $0.id == i } } }

    func person(named name: String) -> SpeakerPerson? {
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        return people.first { $0.name.lowercased() == n || $0.aliases.contains { $0.lowercased() == n } }
    }

    var me: SpeakerPerson? { people.first { $0.isMe } }

    func included(_ id: UUID) -> [VoicePrototype] { prototypes.filter { $0.personID == id && !$0.excluded } }

    func meetingCount(_ id: UUID) -> Int { Set(included(id).map(\.group)).count }
    func seconds(_ id: UUID) -> Double { included(id).reduce(0) { $0 + $1.speechS } }
    func lastHeard(_ id: UUID) -> Date? { prototypes.filter { $0.personID == id }.map(\.meetingDate).max() }

    func centroid(_ id: UUID) -> [Float]? { VoiceMath.centroid(included(id).map(\.vector)) }

    func readiness(_ id: UUID, config: SpeakerIDConfig) -> Readiness {
        if meetingCount(id) < config.enrolMeetings || seconds(id) < config.enrolSeconds { return .learning }
        return (stats[id]?.streak ?? 0) >= config.readyMeetings ? .ready : .suggest
    }

    func snapshot(config: SpeakerIDConfig, policy: AutoNamePolicy, enabled: Bool) -> VoicePrintSnapshot {
        var cents: [UUID: [Float]] = [:]
        var ready: [UUID: Readiness] = [:]
        var map: [UUID: SpeakerPerson] = [:]
        for p in people {
            map[p.id] = p
            ready[p.id] = readiness(p.id, config: config)
            if let c = centroid(p.id) { cents[p.id] = c }
        }
        let negs = Set(negatives.map { "\($0.meetingID)|\($0.label)|\($0.personID.uuidString)" })
        return VoicePrintSnapshot(
            config: config, people: map, centroids: cents, readiness: ready, calibration: calibration,
            negatives: negs, policy: policy, enabled: enabled, meID: me?.id)
    }

    // MARK: Building

    /// Rebuilds the typed-name prototypes from listened meetings, keeping
    /// everything the user decided (confirmations, ✓ pins, ✗ exclusions,
    /// approvals), then re-runs the "next meeting" test.
    mutating func rebuild(sources: [MeetingSource], voices: [String: MeetingVoices], groups: [String: String], config: SpeakerIDConfig) {
        let old = Dictionary(prototypes.map { ("\($0.meetingID)|\($0.track)|\($0.cluster)", $0) }, uniquingKeysWith: { a, _ in a })
        var fresh: [VoicePrototype] = prototypes.filter { $0.source != "typed" }
        let freshKeys = Set(fresh.map { "\($0.meetingID)|\($0.label)" })

        // The user: the most-typed name across meetings (VoiceInk's own "Me" is not evidence).
        if me == nil {
            var counts: [String: Int] = [:]
            for s in sources { for n in Set(s.typedNames.values) { counts[n, default: 0] += 1 } }
            if let top = counts.max(by: { $0.value < $1.value })?.key {
                var p = person(named: top) ?? newPerson(top)
                p.isMe = true
                p.autoLabel = true
                upsert(p)
            }
        }

        for s in sources {
            guard let v = voices[s.meetingID] else { continue }
            let names = s.typedNames
            for (label, name) in names where !forgottenNames.contains(name) && !freshKeys.contains("\(s.meetingID)|\(label)") {
                let cs = v.clusters.filter { $0.label == label && !$0.echo }
                guard !cs.isEmpty, let vec = VoiceMath.centroid(cs.map(\.vector)) else { continue }
                let pid = (person(named: name) ?? { let p = newPerson(name); upsert(p); return p }()).id
                let key = "\(s.meetingID)|\(cs[0].track)|\(cs.map(\.id).joined(separator: "+"))"
                var proto = VoicePrototype(
                    id: old[key]?.id ?? UUID(), personID: pid, meetingID: s.meetingID, group: groups[s.meetingID] ?? s.meetingID,
                    folderName: s.folderName, meetingTitle: s.title, meetingDate: s.date, track: cs[0].track,
                    cluster: cs.map(\.id).joined(separator: "+"), label: label, vector: vec,
                    speechS: cs.reduce(0) { $0 + $1.speechS }, source: "typed",
                    clips: Self.clips(for: cs, all: v.clusters, source: s))
                if let o = old[key] {
                    proto.pinned = o.pinned
                    if o.excluded && o.excludeReason != nil && !(o.excludeReason ?? "").hasPrefix("Probably") {
                        proto.excluded = true
                        proto.excludeReason = o.excludeReason
                    }
                }
                fresh.append(proto)
            }
        }
        prototypes = fresh
        flagProbableMislabels(config: config)
        // People who no longer have any prototype and were never confirmed go away.
        let used = Set(prototypes.map(\.personID))
        people.removeAll { !used.contains($0.id) && !$0.isMe && !$0.autoLabel }
        evaluate(config: config)
        builtAt = Date()
    }

    /// A typed label whose voice sits far from that person's other meetings,
    /// or that clearly sounds like someone else (a merged or mistyped label,
    /// e.g. the user's own voice under a colleague's name), is probably a
    /// labelling slip: left out of the voice print and queued for review.
    /// Pinned clips (the user said ✓) stay.
    mutating func flagProbableMislabels(config: SpeakerIDConfig) {
        func isAutoFlag(_ i: Int) -> Bool { (prototypes[i].excludeReason ?? "").hasPrefix("Probably") }
        // Clear earlier automatic flags; they are recomputed from scratch.
        for i in prototypes.indices where isAutoFlag(i) {
            prototypes[i].excluded = false
            prototypes[i].excludeReason = nil
        }
        let byPerson = Dictionary(grouping: prototypes.indices.filter { !prototypes[$0].excluded }, by: { prototypes[$0].personID })
        let names = Dictionary(uniqueKeysWithValues: people.map { ($0.id, $0.name) })
        var flags: [Int: String] = [:]
        for (pid, idx) in byPerson {
            for i in idx where !prototypes[i].pinned && prototypes[i].source == "typed" {
                let v = prototypes[i].vector
                let own = idx.count >= 3 ? VoiceMath.centroid(idx.filter { $0 != i }.map { prototypes[$0].vector }) : nil
                let ownScore = own.map { VoiceMath.dot(v, $0) }
                if let s = ownScore, s < config.wrongClipCosine {
                    flags[i] = String(format: "Probably not them (voice match %.2f)", s)
                    continue
                }
                // Sounds clearly like another well-known voice (3+ meetings of their own).
                var best: (UUID, Float)? = nil
                for (other, oidx) in byPerson where other != pid && Set(oidx.map { prototypes[$0].group }).count >= config.enrolMeetings {
                    guard let c = VoiceMath.centroid(oidx.map { prototypes[$0].vector }) else { continue }
                    let sc = VoiceMath.dot(v, c)
                    if sc > (best?.1 ?? -1) { best = (other, sc) }
                }
                if let (other, sc) = best, sc >= config.tau, sc - max(0, ownScore ?? 0) >= config.delta {
                    flags[i] = String(format: "Probably %@, not them (voice match %.2f)", names[other] ?? "someone else", sc)
                }
            }
        }
        for (i, why) in flags {
            prototypes[i].excluded = true
            prototypes[i].excludeReason = why
        }
    }

    mutating func evaluate(config: SpeakerIDConfig) {
        let data = prototypes.filter { !$0.excluded }.map {
            SpeakerIDEngine.LabelledCluster(
                group: $0.group, date: $0.meetingDate, meetingID: $0.meetingID, label: $0.label, personID: $0.personID,
                vector: $0.vector, speechS: $0.speechS)
        }
        let e = SpeakerIDEngine.evaluate(data, negatives: negatives, config: config)
        stats = e.stats
        calibration = e.calibration
        impostorTrials = e.impostorTrials
        impostorFalseAccepts = e.impostorFalseAccepts
    }

    mutating func newPerson(_ name: String) -> SpeakerPerson {
        SpeakerPerson(id: UUID(), name: name, colorIndex: people.count % Theme.speakerPaletteCount)
    }

    mutating func upsert(_ p: SpeakerPerson) {
        if let i = people.firstIndex(where: { $0.id == p.id }) { people[i] = p } else { people.append(p) }
    }

    /// Up to four clips where this cluster speaks alone for 3 s or more,
    /// trimmed 0.3 s at each edge, spread across the meeting.
    static func clips(for cs: [VoiceCluster], all: [VoiceCluster], source: MeetingSource?) -> [ClipRef] {
        let mine = Set(cs.map(\.key))
        let others = all.filter { !mine.contains($0.key) && !$0.echo }.flatMap(\.segments).sorted { $0.0 < $1.0 }
        let starts = others.map(\.0)
        var candidates: [(Double, Double)] = []
        for c in cs {
            for (s, e) in c.segments where e - s >= 3.6 {
                var k = max(0, SpeakerIDEngine.lowerBound(starts, s - 60))
                var clash = false
                while k < others.count, others[k].0 < e {
                    if others[k].1 > s + 0.1 && others[k].0 < e - 0.1 { clash = true; break }
                    k += 1
                }
                if !clash { candidates.append((s + 0.3, min(e - 0.3, s + 0.3 + 12))) }
            }
        }
        guard !candidates.isEmpty else { return [] }
        candidates.sort { $0.0 < $1.0 }
        // Prefer 4–10 s clips, then spread them across the meeting.
        let good = candidates.filter { $0.1 - $0.0 >= 4 }
        let pool = good.count >= 4 ? good : candidates
        let picks = (0..<min(4, pool.count)).map { pool[$0 * pool.count / min(4, pool.count)] }
        return picks.map { ClipRef(start: $0.0, end: $0.1, quote: source?.quote($0.0, $0.1) ?? "") }
    }
}

extension Theme {
    static var speakerPaletteCount: Int { speakerPalette.count }
}
