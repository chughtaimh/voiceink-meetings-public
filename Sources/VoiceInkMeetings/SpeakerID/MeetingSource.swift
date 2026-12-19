import Foundation

/// A meeting folder read for Speaker ID, strictly read-only: which audio the
/// app would diarize, the labelled speech, and the names the user typed.
struct MeetingSource: Sendable {
    let folder: URL
    let meetingID: String
    let title: String
    let date: Date
    let duration: Double
    let app: String
    let speakers: [String: String]
    /// (start, end, label) in meeting time.
    let spans: [(Double, Double, String)]
    /// (text, start, end, label) when the transcript has word timings.
    let words: [(String, Double, Double, String)]
    let turns: [(Double, Double, String, String)]  // start, end, label, text
    let audio: [(track: String, url: URL, offset: Double)]
    /// The label the app treats as the mic owner ("Me"), if any.
    let meLabel: String?

    var folderName: String { folder.lastPathComponent }

    /// Labels carrying a name the user typed -> that name.
    var typedNames: [String: String] {
        var out: [String: String] = [:]
        for (k, v) in speakers { if let n = SpeakerIDEngine.typedName(app: app, key: k, display: v) { out[k] = n } }
        return out
    }

    var genericLabels: [String] {
        speakers.filter { SpeakerIDEngine.isGeneric($0.value) && $0.value != "Me" }.map(\.key).sorted()
    }

    static func load(_ folder: URL) -> MeetingSource? {
        guard let j = Library.loadJSON(folder) else { return nil }
        let app = (j["app"] as? String) ?? "Meeting Scribe"
        let speakers = (j["speakers"] as? [String: String]) ?? [:]
        let num = Library.num
        // Meeting Scribe: the diarizer's own turns when it kept them.
        let rawTurns = app == "Meeting Scribe" ? ((j["raw_turns"] as? [[String: Any]]) ?? (j["turns"] as? [[String: Any]])) : (j["turns"] as? [[String: Any]])
        var turns: [(Double, Double, String, String)] = []
        for t in rawTurns ?? [] {
            guard let sp = t["speaker"] as? String, !sp.isEmpty else { continue }
            let s = num(t["start_s"]), e = num(t["end_s"])
            if e > s { turns.append((s, e, sp, (t["text"] as? String) ?? "")) }
        }
        var words: [(String, Double, Double, String)] = []
        for w in (j["words"] as? [[Any]]) ?? [] where w.count >= 4 {
            guard let text = w[0] as? String, let label = w[3] as? String, label != "?" else { continue }
            words.append((text, num(w[1]), num(w[2]), label))
        }
        // Labelled spans: words when present (precise), else turns.
        var spans: [(Double, Double, String)] = []
        if !words.isEmpty {
            for w in words {
                if let last = spans.last, last.2 == w.3, w.1 - last.1 <= 1.0 {
                    spans[spans.count - 1].1 = max(last.1, w.2)
                } else {
                    spans.append((w.1, max(w.2, w.1 + 0.05), w.3))
                }
            }
        } else {
            spans = turns.map { ($0.0, $0.1, $0.2) }
        }
        // Audio the app would diarize: VoiceInk's separate tracks while kept, else the single file.
        var audio: [(String, URL, Double)] = []
        let engine = j["engine"] as? [String: Any]
        let tracks = engine?["tracks"] as? [String: Any]
        let imported = (tracks?["imported_from"] as? String) != nil
        for t in ["mic", "system"] {
            guard let f = tracks?[t] as? String, !f.isEmpty else { continue }
            let url = folder.appendingPathComponent(f)
            if FileManager.default.fileExists(atPath: url.path) {
                audio.append((imported ? "system" : t, url, num(tracks?["\(t)_offset_s"])))
            }
        }
        if audio.isEmpty, let f = j["audio_file"] as? String, !f.isEmpty {
            let url = folder.appendingPathComponent(f)
            if FileManager.default.fileExists(atPath: url.path) { audio.append(("mix", url, 0)) }
        }
        let meLabel = app == "VoiceInk Meetings" ? speakers.first { $0.value == "Me" }?.key : nil
        return MeetingSource(
            folder: folder,
            meetingID: (j["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? folder.lastPathComponent,
            title: (j["title"] as? String) ?? folder.lastPathComponent,
            date: Library.parseDate(j["created_at"] as? String) ?? Library.folderDate(folder) ?? Date.distantPast,
            duration: num(j["duration_s"]),
            app: app, speakers: speakers, spans: spans, words: words, turns: turns,
            audio: audio.map { (track: $0.0, url: $0.1, offset: $0.2) }, meLabel: meLabel)
    }

    /// What was said between two times: the words themselves when the
    /// transcript has word timings, else the matching stretch of the turn.
    func quote(_ start: Double, _ end: Double, maxWords: Int = 24) -> String {
        if !words.isEmpty {
            let ws = words.filter { $0.1 >= start - 0.15 && $0.2 <= end + 0.15 }.map(\.0)
            return ws.prefix(maxWords).joined(separator: " ")
        }
        guard let t = turns.first(where: { $0.0 <= start + 0.5 && $0.1 >= start }) ?? turns.first(where: { $0.0 >= start }) else { return "" }
        let ws = t.3.split(separator: " ")
        guard !ws.isEmpty else { return "" }
        let frac = max(0, min(1, (start - t.0) / max(0.1, t.1 - t.0)))
        let n = max(4, Int(Double(ws.count) * min(1, (end - start) / max(0.1, t.1 - t.0))))
        let a = min(ws.count - 1, Int(Double(ws.count) * frac))
        return ws[a..<min(ws.count, a + min(n, maxWords))].joined(separator: " ")
    }
}

/// Meetings that are the same recording imported twice (a Meeting Scribe
/// copy and a VoiceInk import) count as one meeting.
enum DuplicateGroups {
    static func assign(_ meetings: [MeetingSource]) -> [String: String] {
        var group: [String: String] = [:]
        let sorted = meetings.filter { $0.duration >= 60 }.sorted { $0.duration < $1.duration }
        var i = 0
        while i < sorted.count {
            var j = i + 1
            while j < sorted.count, sorted[j].duration - sorted[i].duration <= 0.6 { j += 1 }
            let members = Array(sorted[i..<j])
            let head = members.min { $0.date < $1.date }!.meetingID
            for m in members { group[m.meetingID] = head }
            i = j
        }
        for m in meetings where group[m.meetingID] == nil { group[m.meetingID] = m.meetingID }
        return group
    }
}
