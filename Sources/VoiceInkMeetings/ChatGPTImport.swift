import Foundation

/// Imports meetings recorded with ChatGPT's Record feature. ChatGPT keeps
/// only recording metadata on the Mac (~/Library/Application Support/
/// ChatGPT Meetings/Rust/runtime-v3.sqlite3); audio is streamed to OpenAI
/// and deleted locally, and the notes and transcripts live in the ChatGPT
/// account as pages in the "My Meetings" space. This reads an export of
/// those pages (notes as Markdown plus the transcript segments) and writes
/// one meeting folder per page in Meeting Scribe's format.
enum ChatGPTImport {
    struct Export: Decodable {
        let items: [Item]
    }

    struct Item: Decodable {
        let page_id: String
        let title: String
        let created_at: String
        let notes_md: String?
        let transcript: Transcript?
    }

    struct Transcript: Decodable {
        let status: String?
        let source: String?
        let updates: [Segment]?
    }

    struct Segment: Decodable {
        let offsetSeconds: Double
        let endSeconds: Double
        let message: String
        let speaker: String
    }

    struct Summary {
        var imported: [URL] = []
        var skipped: [String] = []
        var failed: [(String, String)] = []
    }

    /// Imports every page not already in the library (matched by ChatGPT page id).
    static func run(exportFile: URL, library: URL) throws -> Summary {
        let data = try Data(contentsOf: exportFile)
        let export = try JSONDecoder().decode(Export.self, from: data)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let existing = existingPageIDs(in: library)
        let dictionary = VoiceInkDictionary.isEnabled ? VoiceInkDictionary.load() : nil
        var summary = Summary()
        for item in export.items {
            if existing.contains(item.page_id) {
                summary.skipped.append(item.title)
                continue
            }
            do {
                summary.imported.append(try write(item, library: library, dictionary: dictionary))
            } catch {
                summary.failed.append((item.title, error.localizedDescription))
            }
        }
        return summary
    }

    static func existingPageIDs(in library: URL) -> Set<String> {
        var ids = Set<String>()
        let dirs = (try? FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs {
            guard let j = Library.loadJSON(dir), let engine = j["engine"] as? [String: Any],
                  let chat = engine["chatgpt"] as? [String: Any], let id = chat["page_id"] as? String
            else { continue }
            ids.insert(id)
        }
        return ids
    }

    private static func parseISO(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    private static func write(_ item: Item, library: URL, dictionary: VoiceInkDictionary?) throws -> URL {
        let created = parseISO(item.created_at) ?? Date()
        let segments = (item.transcript?.updates ?? [])
            .filter { !$0.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.offsetSeconds < $1.offsetSeconds }

        // ChatGPT labels the mic "You" and the call audio "Others".
        var labelFor: [String: String] = [:]
        var speakers: [(String, String)] = []
        func label(_ who: String) -> String {
            if let l = labelFor[who] { return l }
            let l = Pipeline.letter(speakers.count)
            labelFor[who] = l
            speakers.append((l, who == "You" ? "Me" : who))
            return l
        }

        // Merge back-to-back segments of the same speaker into turns.
        var raw: [Turn] = []
        for s in segments {
            let l = label(s.speaker)
            let text = s.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if var last = raw.last, last.speaker == l, s.offsetSeconds - last.end < 2.0 {
                last.end = max(last.end, s.endSeconds)
                last.text += " " + text
                raw[raw.count - 1] = last
            } else {
                raw.append(Turn(speaker: l, start: s.offsetSeconds, end: s.endSeconds, text: text))
            }
        }
        var turns = raw
        var replacements = 0
        if let dictionary {
            for i in turns.indices {
                let (t, n) = dictionary.apply(to: turns[i].text)
                turns[i].text = t
                replacements += n
            }
        }
        let duration = segments.map(\.endSeconds).max() ?? 0
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "ChatGPT meeting" : item.title
        let folder = try TranscriptStore.makeFolder(in: library, created: created, title: title)

        // ChatGPT's page (date line, attendees, summary, action items) becomes the notes.
        let notes = (item.notes_md ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        func r3(_ x: Double) -> JSON { .number((x * 1000).rounded() / 1000) }
        func turnJSON(_ list: [Turn]) -> JSON {
            .array(list.enumerated().map { i, t in
                .object([("speaker", .string(t.speaker)), ("start_s", r3(t.start)), ("end_s", r3(t.end)),
                         ("text", .string(t.text)), ("seq", .int(i))])
            })
        }
        let pageURL = "https://chatgpt.com/space/\(item.page_id)"
        let meta: [(String, JSON)] = [
            ("id", .string(String(item.page_id.replacingOccurrences(of: "page_", with: "").prefix(12)))),
            ("title", .string(title)),
            ("mode", .string("meeting")),
            ("created_at", .string(TranscriptStore.formatter("yyyy-MM-dd'T'HH:mm:ss").string(from: created))),
            ("duration_s", r3(duration)),
            ("audio_file", .string("")),
            ("summary", .string(notes)),
            ("speakers", .object(speakers.map { ($0.0, .string($0.1)) })),
            ("folder", .string(folder.path)),
            ("status", .string("done")),
            ("app", .string("ChatGPT")),
            ("engine", .object([
                ("source", .string("ChatGPT Record (imported)")),
                ("chatgpt", .object([
                    ("page_id", .string(item.page_id)),
                    ("url", .string(pageURL)),
                    ("transcript_status", item.transcript?.status.map { .string($0) } ?? .null),
                    ("transcript_source", item.transcript?.source.map { .string($0) } ?? .null),
                    ("segments", .int(segments.count)),
                ])),
                ("dictionary", dictionary.map {
                    .object([("source", .string("VoiceInk")), ("entries", .int($0.entryCount)), ("replacements", .int(replacements))])
                } ?? .null),
            ])),
            ("raw_turns", replacements > 0 ? turnJSON(raw) : .null),
            ("turns", turnJSON(turns)),
        ]
        try (JSON.object(meta).render(indent: 1) + "\n")
            .write(to: folder.appendingPathComponent("transcript.json"), atomically: true, encoding: .utf8)

        var lines = ["# \(title)", ""]
        lines += [[TranscriptStore.formatter("yyyy-MM-dd HH:mm").string(from: created),
                   TranscriptStore.fmtTs(duration), "Meeting"].joined(separator: " · "), ""]
        if !notes.isEmpty { lines += [notes, "", "---", "", "## Transcript", ""] }
        lines += ["*Imported from ChatGPT: \(pageURL)*", ""]
        let names = Dictionary(uniqueKeysWithValues: speakers.map { ($0.0, $0.1) })
        for t in turns {
            lines.append("**\(names[t.speaker] ?? "Speaker \(t.speaker)")** [\(TranscriptStore.fmtTs(t.start))]: \(t.text)")
            lines.append("")
        }
        if turns.isEmpty { lines += ["*ChatGPT has no transcript for this meeting.*", ""] }
        try (lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n")
            .write(to: folder.appendingPathComponent("transcript.md"), atomically: true, encoding: .utf8)
        return folder
    }
}
