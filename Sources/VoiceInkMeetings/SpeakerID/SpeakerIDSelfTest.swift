import Foundation

/// `VoiceInkMeetings --speaker-id-selftest`: checks the matcher, the
/// readiness rule, label mapping and the transcript.json edit on synthetic
/// data (no library, no audio, no model).
enum SpeakerIDSelfTest {
    static func run() -> Int32 {
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "ok   " : "FAIL ") + what)
            if !ok { failures += 1 }
        }
        var rng = SystemRandomNumberGenerator()
        func unit(_ seed: Int) -> [Float] {
            var g = SeededGen(seed: UInt64(seed))
            return VoiceMath.normalized((0..<256).map { _ in Float.random(in: -1...1, using: &g) })
        }
        func near(_ v: [Float], _ noise: Float) -> [Float] {
            VoiceMath.normalized(v.map { $0 + Float.random(in: -noise...noise, using: &rng) })
        }
        let a = unit(1), b = unit(2), me = unit(3)
        let cfg = SpeakerIDConfig()

        // Readiness: a perfect record over 10+ meetings.
        var data = VoicePrintData()
        let pa = SpeakerPerson(id: UUID(), name: "Ann Example", autoLabel: true)
        let pb = SpeakerPerson(id: UUID(), name: "Bob Example")
        let pm = SpeakerPerson(id: UUID(), name: "Me Example", isMe: true, autoLabel: true)
        data.people = [pa, pb, pm]
        let day: TimeInterval = 86400
        for i in 0..<14 {
            for (p, v) in [(pa, a), (pm, me)] + (i < 5 ? [(pb, b)] : []) {
                data.prototypes.append(VoicePrototype(
                    id: UUID(), personID: p.id, meetingID: "m\(i)", group: "m\(i)", folderName: "f\(i)", meetingTitle: "M\(i)",
                    meetingDate: Date(timeIntervalSince1970: Double(i) * day), track: "system", cluster: "S1", label: "A",
                    vector: near(v, 0.05), speechS: 400, source: "typed"))
            }
        }
        data.evaluate(config: cfg)
        check(data.readiness(pa.id, config: cfg) == .ready, "Ann: 11 right meetings in a row -> Ready (streak \(data.stats[pa.id]?.streak ?? -1))")
        check(data.readiness(pb.id, config: cfg) == .suggest, "Bob: 2 tested meetings -> suggest only (streak \(data.stats[pb.id]?.streak ?? -1))")
        data.negatives.append(VoiceNegative(meetingID: "m13", label: "A", personID: pa.id, vector: nil, date: Date(timeIntervalSince1970: 13.5 * day)))
        data.evaluate(config: cfg)
        check(data.readiness(pa.id, config: cfg) == .suggest && data.stats[pa.id]?.wrongTags == 1, "A \"Not them\" resets Ann's streak")
        data.negatives.removeAll()
        data.evaluate(config: cfg)

        // Decisions.
        let snap = data.snapshot(config: cfg, policy: .approved, enabled: true)
        func cl(_ v: [Float], _ label: String, track: String = "system", id: String) -> VoiceCluster {
            VoiceCluster(track: track, id: id, vector: v, speechS: 60, spans: [0, 60], label: label)
        }
        var ds = SpeakerIDEngine.decide(
            clusters: [cl(near(a, 0.05), "B", id: "S1"), cl(near(b, 0.05), "C", id: "S2"), cl(unit(9), "D", id: "S3")],
            names: ["B": "Speaker 1", "C": "Speaker 2", "D": "Speaker 3"], meetingID: "new", in: snap,
            allowAuto: true, meLabel: nil, meByVoice: false)
        func kind(_ l: String) -> LabelKind? { ds.first { $0.label == l }?.kind }
        check(kind("B") == .auto, "Ann (switched on, strong match) is named automatically")
        check(kind("C") == .suggested, "Bob (switch off) is only suggested")
        check(kind("D") == .unknown, "A stranger stays unknown")
        ds = SpeakerIDEngine.decide(clusters: [cl(near(a, 0.05), "B", id: "S1"), cl(near(a, 0.08), "C", id: "S2")],
                                    names: [:], meetingID: "new", in: snap, allowAuto: true, meLabel: nil, meByVoice: false)
        check(ds.filter { $0.kind == .auto }.count == 1 && ds.filter { $0.kind == .suggested }.count == 1, "One automatic name per person per meeting")
        ds = SpeakerIDEngine.decide(clusters: [cl(near(a, 0.05), "B", id: "S1")], names: [:], meetingID: "past", in: snap,
                                    allowAuto: false, meLabel: nil, meByVoice: false)
        check(ds.first?.kind == .suggested, "Past meetings only ever get suggestions")
        var negSnap = snap
        negSnap.negatives.insert("new|B|\(pa.id.uuidString)")
        ds = SpeakerIDEngine.decide(clusters: [cl(near(a, 0.05), "B", id: "S1")], names: [:], meetingID: "new", in: negSnap,
                                    allowAuto: true, meLabel: nil, meByVoice: false)
        check(ds.first?.kind == .unknown, "\"Not Ann\" is never suggested again for that voice")
        ds = SpeakerIDEngine.decide(clusters: [cl(near(me, 0.05), "B", id: "S1")], names: [:], meetingID: "new", in: snap,
                                    allowAuto: true, meLabel: nil, meByVoice: false)
        check(ds.first?.kind == .unknown, "A call-track voice is never named \"Me\"")
        ds = SpeakerIDEngine.decide(clusters: [cl(near(a, 0.05), "B", id: "S1")], names: ["B": "Maya"], meetingID: "new", in: snap,
                                    allowAuto: true, meLabel: nil, meByVoice: false, protectedLabels: ["B"])
        check(ds.isEmpty, "A typed name is never touched")
        let off = data.snapshot(config: cfg, policy: .none, enabled: true)
        ds = SpeakerIDEngine.decide(clusters: [cl(near(a, 0.05), "B", id: "S1")], names: [:], meetingID: "new", in: off,
                                    allowAuto: true, meLabel: nil, meByVoice: false)
        check(ds.first?.kind == .suggested, "\"No one, just suggest\" never names automatically")
        let mic = SpeakerIDEngine.micClustersThatAreMe([cl(near(me, 0.05), "A", track: "mic", id: "S1"), cl(near(a, 0.05), "B", track: "mic", id: "S2")], in: snap)
        check(mic.ids == ["S1"], "\"Me\" is picked by voice on the mic track")

        // Label mapping and echo.
        var cs = [VoiceCluster(track: "system", id: "S1", vector: a, speechS: 20, spans: [0, 10, 20, 30]),
                  VoiceCluster(track: "mic", id: "S1", vector: b, speechS: 20, spans: [0.8, 10.8, 20.8, 30.8])]
        SpeakerIDEngine.mapLabels(&cs, spans: [(0, 10, "B"), (20, 30, "B"), (0.8, 10.8, "A"), (20.8, 30.8, "A")], names: [:], config: cfg)
        SpeakerIDEngine.markEcho(&cs, config: cfg)
        check(cs[1].echo && !cs[0].echo, "Mic cluster that repeats the call is echo")
        check(SpeakerIDStore.spellingClose("Maya Linn", "Maya Lin") && !SpeakerIDStore.spellingClose("Alex Rivera", "Marcus Webb"), "Spelling duplicates")

        // transcript.json edit: add, then replace, the speaker_id block; the rest stays byte-for-byte.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sid-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let url = tmp.appendingPathComponent("transcript.json")
        let original = "{\n \"id\": \"x\",\n \"speakers\": {\n  \"A\": \"Me\"\n },\n \"turns\": []\n}\n"
        try? original.write(to: url, atomically: true, encoding: .utf8)
        try? JSONFileEditor.upsert(key: "speaker_id", with: .object([("version", .int(1))]), in: url)
        try? JSONFileEditor.upsert(key: "speaker_id", with: .object([("version", .int(2))]), in: url)
        let after = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let obj = (try? JSONSerialization.jsonObject(with: Data(after.utf8))) as? [String: Any]
        check(((obj?["speaker_id"] as? [String: Any])?["version"] as? Int) == 2 && after.hasPrefix(String(original.dropLast(3))),
              "speaker_id block added and replaced without touching the rest")
        try? FileManager.default.removeItem(at: tmp)

        print(failures == 0 ? "All Speaker ID checks passed." : "\(failures) check(s) failed.")
        return failures == 0 ? 0 : 1
    }
}

struct SeededGen: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}
