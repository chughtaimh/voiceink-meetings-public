import Foundation

/// Writes meetings in Meeting Scribe's on-disk format (one dated folder per
/// meeting with audio.m4a, transcript.json, transcript.md), so the existing
/// library of past meetings carries on in the same folder.
enum TranscriptStore {
    // MARK: Folders

    static let stagingRoot: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("VoiceInk Meetings/Recordings", isDirectory: true)
    }()

    /// Default transcripts folder: ~/Documents/VoiceInk Meetings (or an
    /// existing Meeting Scribe transcripts_dir if configured in Application Support).
    static var defaultLibrary: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let scribeConfig = home.appendingPathComponent("Library/Application Support/MeetingScribe/data/config.json")
        if let data = try? Data(contentsOf: scribeConfig),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let dir = obj["transcripts_dir"] as? String, !dir.isEmpty {
            let url = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return home.appendingPathComponent("Documents/VoiceInk Meetings", isDirectory: true)
    }

    static var library: URL {
        if let custom = UserDefaults.standard.string(forKey: "libraryFolder"), !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return defaultLibrary
    }

    static func safeName(_ s: String, fallback: String = "Recording") -> String {
        var out = s.replacingOccurrences(of: "[\\\\/:*?\"<>|\\r\\n]+", with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        out = String(out.prefix(80)).trimmingCharacters(in: .whitespaces)
        return out.isEmpty ? fallback : out
    }

    static func makeFolder(in base: URL, created: Date, title: String) throws -> URL {
        let stamp = formatter("yyyy-MM-dd HH.mm").string(from: created)
        let name = "\(stamp) - \(safeName(title))"
        var folder = base.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = base.appendingPathComponent("\(name) (\(n))", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Meeting Scribe's fallback title: "Meeting Dec 9, 14:30".
    static func defaultTitle(created: Date) -> String {
        "Meeting " + formatter("MMM d, HH:mm").string(from: created)
    }

    static func formatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = pattern
        return f
    }

    static func fmtTs(_ seconds: Double) -> String {
        let s = Int(seconds)
        let (h, rem) = s.quotientAndRemainder(dividingBy: 3600)
        let (m, sec) = rem.quotientAndRemainder(dividingBy: 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    // MARK: Writing

    static func write(
        folder: URL, info: RecordingInfo, title: String, result: PipelineResult,
        summary: String = "", notesInfo: [(String, JSON)] = [],
        audioFile: String = "audio.m4a", tracksKept: Bool = true, keepUntil: Date? = nil,
        speakerID: JSON? = nil
    ) throws {
        let imported = info.source != nil
        func r3(_ x: Double) -> JSON { .number((x * 1000).rounded() / 1000) }
        let speakers = JSON.object(result.speakers.map { ($0.label, .string($0.name)) })

        let turns = JSON.array(result.turns.enumerated().map { i, t in
            .object([
                ("speaker", .string(t.speaker)), ("start_s", r3(t.start)), ("end_s", r3(t.end)),
                ("text", .string(t.text)), ("seq", .int(i)),
            ])
        })
        // Word-level timestamps (an addition; Meeting Scribe ignores unknown keys).
        let speakerLabel = result.labelFor
        let words = JSON.array(result.words.map { w in
            .array([.string(w.text), r3(w.start), r3(w.end), .string(speakerLabel[w.speaker] ?? "?")])
        })

        var meta: [(String, JSON)] = [
            ("id", .string(info.id)),
            ("title", .string(title)),
            ("mode", .string("meeting")),
            ("created_at", .string(formatter("yyyy-MM-dd'T'HH:mm:ss").string(from: info.createdAt))),
            ("duration_s", r3(result.duration)),
            ("audio_file", .string(audioFile)),
            ("summary", .string(summary)),
            ("speakers", speakers),
            ("folder", .string(folder.path)),
            ("status", .string("done")),
            ("app", .string("VoiceInk Meetings")),
            ("engine", .object([
                ("asr", .string(Pipeline.loadedVersionName.withLock { $0 } + " (FluidAudio)")),
                ("diarizer", .string("FluidAudio offline (pyannote community-1)")),
                // Imports keep one file (audio_file). Recordings keep their
                // separate tracks until keep_until (Settings › Storage).
                ("tracks", .object([
                    ("mic", !imported && tracksKept ? .string(MeetingRecorder.micFile) : .null), ("mic_offset_s", r3(info.micOffset)),
                    ("system", imported ? .string(audioFile) : (tracksKept ? .string(MeetingRecorder.systemFile) : .null)),
                    ("system_offset_s", r3(info.systemOffset)),
                    ("imported_from", info.source.map { .string($0) } ?? .null),
                    ("keep_until", keepUntil.map { .string(formatter("yyyy-MM-dd'T'HH:mm:ss").string(from: $0)) } ?? .null),
                    ("keep_tracks", .bool(false)),
                ])),
                ("system_speakers", .int(result.systemSpeakerCount)),
                ("mic_clusters", .array(result.micClusters.map { c in
                    .object([
                        ("id", .string(c.id)), ("words", .int(c.words)),
                        ("level_db", .number((c.levelDb * 10).rounded() / 10)), ("is_me", .bool(c.isMe)),
                    ] + TranscriptStore.meScoreField(c))
                })),
                ("echo_words_removed", .int(result.echoWordsRemoved)),
                ("timings_s", .object(result.timings.sorted { $0.key < $1.key }.map { ($0.key, r3($0.value)) })),
                ("notes", .object(notesInfo)),
                ("dictionary", result.dictionary.map {
                    .object([("source", .string("VoiceInk")), ("entries", .int($0.entries)), ("replacements", .int($0.replacements))])
                } ?? .null),
            ])),
            ("raw_turns", result.rawTurns.map { raw in
                JSON.array(raw.enumerated().map { i, t in
                    .object([("seq", .int(i)), ("speaker", .string(t.speaker)), ("start_s", r3(t.start)), ("end_s", r3(t.end)), ("text", .string(t.text))])
                })
            } ?? .null),
            ("turns", turns),
            ("words_format", .array([.string("word"), .string("start_s"), .string("end_s"), .string("speaker")])),
            ("words", words),
        ]

        // Speaker ID's decisions (names and scores only), after "speakers".
        if let speakerID, let i = meta.firstIndex(where: { $0.0 == "speakers" }) {
            meta.insert(("speaker_id", speakerID), at: i + 1)
        }
        let tmp = folder.appendingPathComponent("transcript.json.tmp")
        try (JSON.object(meta).render(indent: 1) + "\n").write(to: tmp, atomically: false, encoding: .utf8)
        let jsonURL = folder.appendingPathComponent("transcript.json")
        _ = try? FileManager.default.removeItem(at: jsonURL)
        try FileManager.default.moveItem(at: tmp, to: jsonURL)

        // transcript.md, same layout as Meeting Scribe's store.write_transcript_files.
        var lines = ["# \(title)", ""]
        let created = formatter("yyyy-MM-dd HH:mm").string(from: info.createdAt)
        lines += [[created, fmtTs(result.duration), "Meeting"].joined(separator: " · "), ""]
        if !summary.isEmpty {
            lines += [summary.trimmingCharacters(in: .whitespacesAndNewlines), "", "---", "", "## Transcript", ""]
        }
        let names = Dictionary(uniqueKeysWithValues: result.speakers.map { ($0.label, $0.name) })
        for t in result.turns {
            lines.append("**\(names[t.speaker] ?? "Speaker \(t.speaker)")** [\(fmtTs(t.start))]: \(t.text)")
            lines.append("")
        }
        let md = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        try md.write(to: folder.appendingPathComponent("transcript.md"), atomically: true, encoding: .utf8)
    }
}

extension TranscriptStore {
    static func meScoreField(_ c: MicCluster) -> [(String, JSON)] {
        guard let s = c.meScore else { return [] }
        return [("me_score", .number((s * 1000).rounded() / 1000))]
    }

    /// Puts `summary` into an existing transcript.md (ours or Meeting
    /// Scribe's): replaces the block between the info line and
    /// "## Transcript", or inserts one. Everything else is kept.
    static func replaceSummary(inMarkdown md: String, with summary: String, title: String? = nil) -> String {
        var lines = md.components(separatedBy: "\n")
        guard lines.count >= 3, lines[0].hasPrefix("# ") else { return md }
        if let title { lines[0] = "# \(title)" }
        let head = Array(lines[0...2])
        let rest = lines[3...].joined(separator: "\n")
        let marker = "---\n\n## Transcript\n"
        var body: String
        if let r = rest.range(of: marker) {
            body = String(rest[r.upperBound...])
        } else {
            body = rest
        }
        while body.hasPrefix("\n") { body.removeFirst() }
        let block = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return (head + ["", block, "", "---", "", "## Transcript", "", body]).joined(separator: "\n")
    }

    static func isDefaultTitle(_ title: String) -> Bool {
        title.range(of: #"^Meeting [A-Z][a-z]{2} \d{1,2}, \d{2}:\d{2}$"#, options: .regularExpression) != nil
    }
}

/// Minimal ordered JSON writer matching Python's json.dump(indent=1,
/// ensure_ascii=False) layout, so files look like Meeting Scribe's.
indirect enum JSON {
    case string(String), number(Double), int(Int), bool(Bool), null
    case array([JSON]), object([(String, JSON)])

    func render(indent: Int, level: Int = 0) -> String {
        let pad = String(repeating: " ", count: indent * (level + 1))
        let end = String(repeating: " ", count: indent * level)
        switch self {
        case .string(let s): return JSON.quote(s)
        case .number(let d): return d == d.rounded() && abs(d) < 1e15 ? String(format: "%.1f", d) : "\(d)"
        case .int(let i): return "\(i)"
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        case .array(let items):
            if items.isEmpty { return "[]" }
            // Keep short scalar arrays (word tuples) on one line.
            if items.allSatisfy({ if case .array = $0 { return false }; if case .object = $0 { return false }; return true }),
               items.count <= 4 {
                return "[" + items.map { $0.render(indent: indent) }.joined(separator: ", ") + "]"
            }
            return "[\n" + items.map { pad + $0.render(indent: indent, level: level + 1) }.joined(separator: ",\n") + "\n\(end)]"
        case .object(let pairs):
            if pairs.isEmpty { return "{}" }
            return "{\n" + pairs.map { pad + JSON.quote($0.0) + ": " + $0.1.render(indent: indent, level: level + 1) }
                .joined(separator: ",\n") + "\n\(end)}"
        }
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }
}
