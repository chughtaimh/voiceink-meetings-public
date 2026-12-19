import FluidAudio
import Foundation
import Synchronization

/// Everything the matcher needs, as one immutable value that the
/// transcription pipeline can read from any thread.
struct VoicePrintSnapshot: Sendable {
    var config: SpeakerIDConfig
    var people: [UUID: SpeakerPerson]
    var centroids: [UUID: [Float]]
    var readiness: [UUID: Readiness]
    var calibration: Calibration
    /// "meetingID|label|personID"
    var negatives: Set<String>
    var policy: AutoNamePolicy
    var enabled: Bool
    var meID: UUID?

    static let empty = VoicePrintSnapshot(
        config: SpeakerIDConfig(), people: [:], centroids: [:], readiness: [:], calibration: .fallback,
        negatives: [], policy: .approved, enabled: false, meID: nil)

    var isUsable: Bool { enabled && !centroids.isEmpty }

    /// May this person be named without asking? The user's per-person switch
    /// is the final say (it can be on before they are "Ready"); the meeting's
    /// own match must still clear tau and delta (see passesAuto).
    func mayAutoName(_ id: UUID) -> Bool {
        guard let p = people[id], let r = readiness[id], r != .learning else { return false }
        if p.isMe { return policy != .none }
        switch policy {
        case .approved: return p.autoLabel
        case .anyoneReady: return p.autoLabel || r == .ready
        case .none: return false
        }
    }
}

enum SpeakerIDEngine {
    /// Published by SpeakerIDStore whenever voice prints or settings change.
    static let current = Mutex(VoicePrintSnapshot.empty)
    static var snapshot: VoicePrintSnapshot { current.withLock { $0 } }

    // MARK: Inline voice vectors

    /// Per-cluster voice vectors straight from a diarization result:
    /// FluidAudio's speakerDatabase centroid (the research's choice; the
    /// mean of exposed chunk embeddings scored the same), else that mean.
    /// No extra model run.
    static func clusters(from result: DiarizationResult, track: String, offset: Double) -> [VoiceCluster] {
        var spans: [String: [Float]] = [:]
        var speech: [String: Double] = [:]
        for s in result.segments {
            let a = Double(s.startTimeSeconds) + offset, b = Double(s.endTimeSeconds) + offset
            spans[s.speakerId, default: []] += [Float(a), Float(b)]
            speech[s.speakerId, default: 0] += max(0, b - a)
        }
        var chunks: [String: [[Float]]] = [:]
        for c in result.chunkEmbeddings ?? [] where !c.embedding256.isEmpty {
            chunks[c.speakerId, default: []].append(c.embedding256)
        }
        var ids = Set(spans.keys)
        ids.formUnion(result.speakerDatabase?.keys ?? [:].keys)
        return ids.sorted().compactMap { id in
            let vec: [Float]?
            if let c = result.speakerDatabase?[id], !c.isEmpty, c.allSatisfy(\.isFinite) {
                vec = VoiceMath.normalized(c)
            } else if let cs = chunks[id], !cs.isEmpty {
                vec = VoiceMath.centroid(cs)
            } else {
                vec = nil
            }
            guard let vec, speech[id, default: 0] > 0 else { return nil }
            return VoiceCluster(track: track, id: id, vector: vec, speechS: speech[id] ?? 0, spans: spans[id] ?? [])
        }
    }

    // MARK: Matching

    struct Match: Sendable {
        var personID: UUID
        var score: Float
        var margin: Float
        var p: Double
    }

    /// Best person for a voice vector among enrolled people, with the lead
    /// over the runner-up. `exclude` drops people as answers (they still count
    /// for the margin).
    static func best(_ v: [Float], in s: VoicePrintSnapshot, excludeAnswer: Set<UUID> = []) -> Match? {
        var ranked: [(UUID, Float)] = []
        for (id, c) in s.centroids where s.readiness[id] != .learning {
            ranked.append((id, VoiceMath.dot(v, c)))
        }
        ranked.sort { $0.1 > $1.1 }
        guard let top = ranked.first, !excludeAnswer.contains(top.0) else { return nil }
        let second = ranked.count > 1 ? ranked[1].1 : 0
        let margin = top.1 - max(0, second)
        return Match(personID: top.0, score: top.1, margin: margin, p: s.calibration.p(score: top.1, margin: margin))
    }

    /// Me's score and lead for one mic cluster (used to pick "Me" by voice).
    static func meMatch(_ v: [Float], in s: VoicePrintSnapshot) -> Match? {
        guard let me = s.meID, let c = s.centroids[me] else { return nil }
        let score = VoiceMath.dot(v, c)
        var second: Float = 0
        for (id, o) in s.centroids where id != me && s.readiness[id] != .learning {
            second = max(second, VoiceMath.dot(v, o))
        }
        let margin = score - second
        return Match(personID: me, score: score, margin: margin, p: s.calibration.p(score: score, margin: margin))
    }

    static func passesAuto(_ m: Match, speech: Double, _ s: VoicePrintSnapshot) -> Bool {
        m.score >= s.config.tau && m.margin >= s.config.delta && speech >= s.config.minSpeechS
    }

    static func passesSuggest(_ m: Match, _ s: VoicePrintSnapshot) -> Bool {
        m.score >= s.config.suggestTau || m.p >= s.config.suggestP
    }

    /// The mic clusters that are the user by voice, when Me is ready and the
    /// match clears the automatic bar. Empty means "keep the loudness rule".
    static func micClustersThatAreMe(_ mic: [VoiceCluster], in s: VoicePrintSnapshot) -> (ids: Set<String>, scores: [String: Float]) {
        guard s.isUsable, let me = s.meID, s.mayAutoName(me) else {
            var scores: [String: Float] = [:]
            if s.isUsable { for c in mic { scores[c.id] = meMatch(c.vector, in: s)?.score } }
            return ([], scores)
        }
        var ids = Set<String>()
        var scores: [String: Float] = [:]
        for c in mic {
            guard let m = meMatch(c.vector, in: s) else { continue }
            scores[c.id] = m.score
            if passesAuto(m, speech: c.speechS, s) { ids.insert(c.id) }
        }
        return (ids, scores)
    }

    /// Decides every transcript label of one meeting. `allowAuto` is false for
    /// past meetings: those only ever get suggestions. `meLabel` is the label
    /// the pipeline gave the microphone owner; `meByVoice` says whether the
    /// voice print (not loudness) picked it.
    static func decide(
        clusters: [VoiceCluster], names: [String: String], meetingID: String, in s: VoicePrintSnapshot,
        allowAuto: Bool, meLabel: String?, meByVoice: Bool, protectedLabels: Set<String> = []
    ) -> [LabelDecision] {
        guard s.isUsable else { return [] }
        var byLabel: [String: [VoiceCluster]] = [:]
        for c in clusters where !c.echo { if let l = c.label { byLabel[l, default: []].append(c) } }
        var out: [LabelDecision] = []
        var autoCandidates: [(Int, Float)] = []
        for (label, cs) in byLabel.sorted(by: { $0.key < $1.key }) {
            guard let vec = VoiceMath.centroid(cs.map(\.vector)) else { continue }
            let speech = cs.reduce(0) { $0 + $1.speechS }
            let original = names[label] ?? "Speaker \(label)"
            let track = cs.max { $0.speechS < $1.speechS }?.track ?? "system"
            var d = LabelDecision(
                label: label, track: track, cluster: cs.map(\.id).joined(separator: "+"), original: original,
                kind: .unknown, speechS: speech)
            if label == meLabel {
                // The mic owner. New meetings: "Me" stays, recorded with how it was decided.
                // Past meetings: VoiceInk picked "Me" by loudness, so check it by voice.
                if let me = s.meID, let m = meMatch(vec, in: s) {
                    d.personID = me
                    d.personName = s.people[me]?.name
                    d.score = m.score; d.margin = m.margin; d.p = m.p
                }
                if meByVoice || allowAuto {
                    d.kind = meByVoice ? .me : .unknown
                } else if let me = s.meID, let other = best(vec, in: s, excludeAnswer: [me]),
                          passesSuggest(other, s),
                          !s.negatives.contains("\(meetingID)|\(label)|\(other.personID.uuidString)") {
                    d.kind = .suggested
                    d.personID = other.personID
                    d.personName = s.people[other.personID]?.name
                    d.score = other.score; d.margin = other.margin; d.p = other.p
                } else {
                    d.kind = (d.personID != nil && passesSuggest(meMatch(vec, in: s)!, s)) ? .me : .unknown
                }
                out.append(d)
                continue
            }
            if protectedLabels.contains(label) { continue }  // a name the user typed is never touched
            // A call-track voice is never "Me"; a room voice can be (past meetings: VoiceInk's loudness guess was wrong).
            let excludeMe: Set<UUID> = track == "system" && s.meID != nil ? [s.meID!] : []
            guard let m = best(vec, in: s, excludeAnswer: excludeMe),
                  !s.negatives.contains("\(meetingID)|\(label)|\(m.personID.uuidString)")
            else {
                out.append(d)
                continue
            }
            d.score = m.score; d.margin = m.margin; d.p = m.p
            if allowAuto, passesAuto(m, speech: speech, s), s.mayAutoName(m.personID), !(s.people[m.personID]?.isMe ?? false) {
                d.kind = .auto
                d.personID = m.personID
                d.personName = s.people[m.personID]?.name
                autoCandidates.append((out.count, m.score))
            } else if passesSuggest(m, s) {
                d.kind = .suggested
                d.personID = m.personID
                d.personName = s.people[m.personID]?.name
            }
            out.append(d)
        }
        // At most one automatic name per person per meeting: a diarizer split
        // gets the weaker cluster as a suggestion.
        var taken = Set<UUID>()
        for (i, _) in autoCandidates.sorted(by: { $0.1 > $1.1 }) {
            guard let pid = out[i].personID else { continue }
            if taken.contains(pid) { out[i].kind = .suggested } else { taken.insert(pid) }
        }
        return out
    }

    // MARK: Ground truth from transcripts

    static let genericName = try! NSRegularExpression(
        pattern: #"^(Speaker [A-Z0-9]+|Speaker X\d+|Room \d+|Unknown|Others|Me|You|[A-Z])$"#)

    static func isGeneric(_ name: String) -> Bool {
        let s = name.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return true }
        return genericName.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// The name on a label when the user typed it. Meeting Scribe's June
    /// voice-profile names (keyed by name, not letter) and VoiceInk's "Me"
    /// are automatic, so they are not evidence.
    static func typedName(app: String, key: String, display: String) -> String? {
        let name = display.trimmingCharacters(in: .whitespaces)
        if isGeneric(name) { return nil }
        if app == "ChatGPT" { return nil }
        if app != "VoiceInk Meetings", key.range(of: #"^[A-Z]$"#, options: .regularExpression) == nil { return nil }
        if name.contains("/") || name.contains(" + ") || name.contains(" & ") { return nil }
        return name
    }

    // MARK: Cluster -> label

    /// Gives each cluster the transcript label it overlaps, when one name
    /// holds at least `purity` of its labelled time (labels showing the same
    /// name are pooled first).
    static func mapLabels(_ clusters: inout [VoiceCluster], spans: [(Double, Double, String)], names: [String: String], config: SpeakerIDConfig) {
        let sorted = spans.sorted { $0.0 < $1.0 }
        let starts = sorted.map(\.0)
        for i in clusters.indices {
            var ov: [String: Double] = [:]
            for (s, e) in clusters[i].segments {
                var k = lowerBound(starts, s - 120)
                while k < sorted.count, sorted[k].0 < e {
                    let o = min(e, sorted[k].1) - max(s, sorted[k].0)
                    if o > 0 { ov[sorted[k].2, default: 0] += o }
                    k += 1
                }
            }
            let total = ov.values.reduce(0, +)
            guard total >= config.minOverlapS else { clusters[i].label = nil; continue }
            var groups: [String: Double] = [:]
            for (k, v) in ov { groups[names[k] ?? k, default: 0] += v }
            guard let (g, v) = groups.max(by: { $0.value < $1.value }), v / total >= config.purity else {
                clusters[i].label = nil
                continue
            }
            clusters[i].label = ov.filter { (names[$0.key] ?? $0.key) == g }.max { $0.value < $1.value }?.key
        }
    }

    /// Mic clusters that mostly coincide with call-track speech are the call
    /// playing through the speakers: never voice prints.
    static func markEcho(_ clusters: inout [VoiceCluster], config: SpeakerIDConfig) {
        let system = clusters.filter { $0.track == "system" }.flatMap(\.segments).sorted { $0.0 < $1.0 }
        guard !system.isEmpty else { return }
        // Merge, dilated by 1 s for the loudspeaker delay.
        var merged: [(Double, Double)] = []
        for (s, e) in system {
            let a = s - 0.2, b = e + 1.0
            if let last = merged.last, a <= last.1 { merged[merged.count - 1].1 = max(last.1, b) } else { merged.append((a, b)) }
        }
        let starts = merged.map(\.0)
        for i in clusters.indices where clusters[i].track == "mic" {
            var inCall = 0.0, total = 0.0
            for (s, e) in clusters[i].segments {
                total += e - s
                var k = max(0, lowerBound(starts, s) - 1)
                while k < merged.count, merged[k].0 < e {
                    inCall += max(0, min(e, merged[k].1) - max(s, merged[k].0))
                    k += 1
                }
            }
            clusters[i].echo = total > 0 && inCall / total >= config.echoShare
        }
    }

    static func lowerBound(_ a: [Double], _ x: Double) -> Int {
        var lo = 0, hi = a.count
        while lo < hi { let m = (lo + hi) / 2; if a[m] < x { lo = m + 1 } else { hi = m } }
        return lo
    }

    // MARK: Testing ("next meeting" protocol)

    struct LabelledCluster: Sendable {
        var group: String  // duplicate imports share a group
        var date: Date
        var meetingID: String
        var label: String
        var personID: UUID
        var vector: [Float]
        var speechS: Double
    }

    struct Evaluation: Sendable {
        var stats: [UUID: PersonStats]
        var calibration: Calibration
        var impostorTrials: Int
        var impostorFalseAccepts: Int
    }

    /// Scores every meeting in date order against voice prints built only
    /// from earlier meetings, at the global operating point. Gives each
    /// person's measured precision, and fits P(correct) from score and lead.
    static func evaluate(_ data: [LabelledCluster], negatives: [VoiceNegative], config: SpeakerIDConfig) -> Evaluation {
        var groups: [String: [LabelledCluster]] = [:]
        for d in data { groups[d.group, default: []].append(d) }
        let order = groups.keys.sorted { (groups[$0]!.map(\.date).min()!) < (groups[$1]!.map(\.date).min()!) }

        var enrolled: [UUID: (vectors: [[Float]], groups: Set<String>, seconds: Double)] = [:]
        var stats: [UUID: PersonStats] = [:]
        var samples: [(Float, Float, Bool)] = []
        var impostorTrials = 0, impostorFA = 0
        // Per person, in date order: true = a meeting tagged right, false = a wrong tag.
        var events: [UUID: [(Date, Bool)]] = [:]

        for g in order {
            let items = groups[g]!
            let date = items.map(\.date).min()!
            // Voice prints from earlier meetings only.
            var cents: [UUID: [Float]] = [:]
            for (id, e) in enrolled where e.groups.count >= config.enrolMeetings && e.seconds >= config.enrolSeconds {
                cents[id] = VoiceMath.centroid(e.vectors)
            }
            if !cents.isEmpty {
                var results: [(item: LabelledCluster, top: UUID, score: Float, margin: Float)] = []
                for it in items {
                    var ranked = cents.map { ($0.key, VoiceMath.dot(it.vector, $0.value)) }
                    ranked.sort { $0.1 > $1.1 }
                    let margin = ranked[0].1 - max(0, ranked.count > 1 ? ranked[1].1 : 0)
                    results.append((it, ranked[0].0, ranked[0].1, margin))
                }
                // Automatic names: strongest first, one per person per meeting.
                var autoIdx = Set<Int>()
                var taken = Set<UUID>()
                for (i, r) in results.enumerated().sorted(by: { $0.element.score > $1.element.score })
                where r.score >= config.tau && r.margin >= config.delta && r.item.speechS >= config.minSpeechS && !taken.contains(r.top) {
                    autoIdx.insert(i)
                    taken.insert(r.top)
                }
                var rightHere = Set<UUID>()
                for (i, r) in results.enumerated() {
                    let truthEnrolled = cents[r.item.personID] != nil
                    let correct = r.top == r.item.personID
                    samples.append((r.score, r.margin, correct))
                    if truthEnrolled {
                        stats[r.item.personID, default: PersonStats()].tested += 1
                        if correct { stats[r.item.personID, default: PersonStats()].topRight += 1 }
                    } else {
                        impostorTrials += 1
                    }
                    let isAuto = autoIdx.contains(i)
                    let tagged = isAuto || r.score >= config.suggestTau
                    guard tagged else { continue }
                    if isAuto {
                        if correct { stats[r.top, default: PersonStats()].autoRight += 1 } else { stats[r.top, default: PersonStats()].autoWrong += 1 }
                        if !correct && !truthEnrolled { impostorFA += 1 }
                        if correct { stats[r.top, default: PersonStats()].bestScore = max(stats[r.top]!.bestScore, r.score) }
                    } else {
                        if correct { stats[r.top, default: PersonStats()].suggestRight += 1 } else { stats[r.top, default: PersonStats()].suggestWrong += 1 }
                    }
                    if correct { rightHere.insert(r.top) } else { events[r.top, default: []].append((date, false)) }
                }
                for id in rightHere { events[id, default: []].append((date, true)) }
            }
            for it in items {
                var e = enrolled[it.personID] ?? ([], [], 0)
                e.vectors.append(it.vector)
                e.groups.insert(g)
                e.seconds += it.speechS
                enrolled[it.personID] = e
            }
        }
        // Every "Not them" is a mistake on the day it was said, whatever today's print would score.
        for n in negatives {
            events[n.personID, default: []].append((n.date, false))
            if let v = n.vector {
                // Also a calibration sample when it would have been their top guess.
                var best: (UUID, Float)? = nil
                var second: Float = 0
                for (id, e) in enrolled where e.groups.count >= config.enrolMeetings && e.seconds >= config.enrolSeconds {
                    guard let c = VoiceMath.centroid(e.vectors) else { continue }
                    let s = VoiceMath.dot(v, c)
                    if s > (best?.1 ?? -2) { second = max(second, best?.1 ?? 0); best = (id, s) } else { second = max(second, s) }
                }
                if let b = best, b.0 == n.personID { samples.append((b.1, b.1 - second, false)) }
            }
        }
        for (id, evs) in events {
            var s = stats[id] ?? PersonStats()
            s.rightMeetings = evs.filter(\.1).count
            s.wrongTags = evs.filter { !$0.1 }.count
            var streak = 0
            for e in evs.sorted(by: { $0.0 < $1.0 }) {
                if e.1 { streak += 1 } else { streak = 0; s.lastMistake = e.0 }
            }
            s.streak = streak
            stats[id] = s
        }
        return Evaluation(stats: stats, calibration: fitCalibration(samples), impostorTrials: impostorTrials, impostorFalseAccepts: impostorFA)
    }

    /// Logistic regression P(top guess right | score, lead), by gradient descent.
    static func fitCalibration(_ samples: [(Float, Float, Bool)]) -> Calibration {
        let pos = samples.filter(\.2).count
        guard samples.count >= 20, pos >= 5, samples.count - pos >= 5 else { return .fallback }
        var w = [Double](repeating: 0, count: 3)
        let x = samples.map { [1.0, Double($0.0), Double(min($0.1, 0.5))] }
        let y = samples.map { $0.2 ? 1.0 : 0.0 }
        let lr = 0.5, lambda = 1e-3
        for _ in 0..<4000 {
            var g = [0.0, 0.0, 0.0]
            for i in x.indices {
                let z = w[0] * x[i][0] + w[1] * x[i][1] + w[2] * x[i][2]
                let p = 1 / (1 + exp(-z))
                for k in 0..<3 { g[k] += (p - y[i]) * x[i][k] }
            }
            for k in 0..<3 { w[k] -= lr * (g[k] / Double(x.count) + (k == 0 ? 0 : lambda * w[k])) }
        }
        return Calibration(w0: w[0], wScore: w[1], wMargin: w[2], trials: samples.count)
    }
}
