import AppKit
import Foundation

/// One meeting folder, as shown in the list. Built from transcript.json,
/// which both Meeting Scribe and this app write.
struct MeetingSummary: Identifiable, Hashable {
    var id: String { folder.path }
    let folder: URL
    var title: String
    var createdAt: Date
    var duration: Double
    var speakers: [String: String]
    var app: String
    var mode: String
    var audioFile: String?
    var hasSummary: Bool
    var turnCount: Int
    /// Lowercased title, speaker names and transcript text, for search.
    var searchBlob: String
    var modified: Date
    /// transcript.json "id" (stable when notes rename the folder).
    var meetingID: String? = nil

    var isOwn: Bool { app == "VoiceInk Meetings" }
    var isChatGPT: Bool { app == "ChatGPT" }
    var speakerNames: [String] {
        speakers.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map(\.value)
    }
    var audioURL: URL? {
        guard let audioFile, !audioFile.isEmpty else { return nil }
        let url = folder.appendingPathComponent(audioFile)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

struct DetailTurn: Identifiable, Hashable {
    let id: Int
    var speaker: String?
    var start: Double
    var end: Double
    var text: String
}

struct MeetingDetail {
    var meeting: MeetingSummary
    var summary: String
    var turns: [DetailTurn]
    var postTurns: [DetailTurn]
    /// Speaker labels in order of first appearance.
    var speakerOrder: [String]
    var engine: [String: Any]?
}

enum LibraryError: LocalizedError {
    case unreadable, editFailed(String)
    var errorDescription: String? {
        switch self {
        case .unreadable: return "The transcript file couldn't be read."
        case .editFailed(let why): return "The change couldn't be saved: \(why)"
        }
    }
}

@MainActor
final class Library: ObservableObject {
    static let shared = Library()

    @Published private(set) var meetings: [MeetingSummary] = []
    @Published private(set) var isLoading = false
    @Published private(set) var folder: URL = TranscriptStore.library
    /// Meeting id -> progress text, while notes are being written.
    @Published private(set) var notesInProgress: [String: String] = [:]
    @Published var notesErrors: [String: String] = [:]

    private var cache: [String: MeetingSummary] = [:]
    private var reloadTask: Task<Void, Never>?

    func reload() {
        let folder = TranscriptStore.library
        self.folder = folder
        let cache = self.cache
        isLoading = meetings.isEmpty
        reloadTask?.cancel()
        reloadTask = Task {
            let scanned = await Task.detached(priority: .userInitiated) {
                Library.scan(folder: folder, cache: cache)
            }.value
            guard !Task.isCancelled else { return }
            self.cache = Dictionary(uniqueKeysWithValues: scanned.map { ($0.id, $0) })
            self.meetings = scanned.sorted { $0.createdAt > $1.createdAt }
            self.isLoading = false
        }
    }

    nonisolated static func scan(folder: URL, cache: [String: MeetingSummary]) -> [MeetingSummary] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        else { return [] }
        var out: [MeetingSummary] = []
        for dir in dirs {
            let json = dir.appendingPathComponent("transcript.json")
            guard let attrs = try? fm.attributesOfItem(atPath: json.path),
                  let modified = attrs[.modificationDate] as? Date
            else { continue }
            if let hit = cache[dir.path], hit.modified == modified {
                out.append(hit)
                continue
            }
            if let m = summary(folder: dir, modified: modified) { out.append(m) }
        }
        return out
    }

    nonisolated static func loadJSON(_ folder: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("transcript.json")) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    nonisolated static func summary(folder: URL, modified: Date) -> MeetingSummary? {
        guard let j = loadJSON(folder) else { return nil }
        let turns = (j["turns"] as? [[String: Any]]) ?? []
        let speakers = (j["speakers"] as? [String: String]) ?? [:]
        let title = (j["title"] as? String) ?? folder.lastPathComponent
        var blob = title.lowercased() + "\n" + speakers.values.joined(separator: " ").lowercased()
        for t in turns { if let s = t["text"] as? String { blob += "\n" + s.lowercased() } }
        return MeetingSummary(
            folder: folder,
            title: title,
            createdAt: parseDate(j["created_at"] as? String) ?? folderDate(folder) ?? modified,
            duration: (j["duration_s"] as? Double) ?? Double((j["duration_s"] as? Int) ?? 0),
            speakers: speakers,
            app: (j["app"] as? String) ?? "Meeting Scribe",
            mode: (j["mode"] as? String) ?? "meeting",
            audioFile: j["audio_file"] as? String,
            hasSummary: !((j["summary"] as? String) ?? "").isEmpty,
            turnCount: turns.count,
            searchBlob: blob,
            modified: modified,
            meetingID: (j["id"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    nonisolated static func detail(for meeting: MeetingSummary) throws -> MeetingDetail {
        guard let j = loadJSON(meeting.folder) else { throw LibraryError.unreadable }
        func turns(_ raw: Any?) -> [DetailTurn] {
            ((raw as? [[String: Any]]) ?? []).enumerated().map { i, t in
                DetailTurn(
                    id: i,
                    speaker: (t["speaker"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    start: num(t["start_s"]), end: num(t["end_s"]),
                    text: (t["text"] as? String) ?? "")
            }
        }
        let main = turns(j["turns"])
        let post = turns((j["post_meeting"] as? [String: Any])?["turns"])
        var order: [String] = []
        for t in main + post { if let s = t.speaker, !order.contains(s) { order.append(s) } }
        for s in ((j["speakers"] as? [String: String]) ?? [:]).keys.sorted() where !order.contains(s) { order.append(s) }
        var m = meeting
        m.speakers = (j["speakers"] as? [String: String]) ?? [:]
        m.title = (j["title"] as? String) ?? m.title
        return MeetingDetail(
            meeting: m, summary: (j["summary"] as? String) ?? "", turns: main, postTurns: post,
            speakerOrder: order, engine: j["engine"] as? [String: Any])
    }

    nonisolated static func num(_ v: Any?) -> Double {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        return 0
    }

    nonisolated static func parseDate(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        // Meeting Scribe writes local time without a zone; drop fractions or a zone if present.
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        if let d = f.date(from: String(s.prefix(19))) { return d }
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let d = f.date(from: String(s.prefix(19))) { return d }
        return ISO8601DateFormatter().date(from: s)
    }

    nonisolated static func folderDate(_ folder: URL) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm"
        return f.date(from: String(folder.lastPathComponent.prefix(16)))
    }

    // MARK: Edits

    /// Renames one speaker label in transcript.json (only the "speakers"
    /// value changes; everything else stays byte-for-byte) and on the turn
    /// lines of transcript.md.
    func renameSpeaker(_ meeting: MeetingSummary, label: String, to newName: String) throws {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard let j = Self.loadJSON(meeting.folder) else { throw LibraryError.unreadable }
        var speakers = (j["speakers"] as? [String: String]) ?? [:]
        let old = speakers[label] ?? "Speaker \(label)"
        speakers[label] = name

        let ordered = speakers.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let value = JSON.object(ordered.map { ($0, .string(speakers[$0]!)) })
        try JSONFileEditor.replace(key: "speakers", with: value, in: meeting.folder.appendingPathComponent("transcript.json"))

        // transcript.md: rewrite the name on each turn line, matched to the JSON turns by order.
        let mdURL = meeting.folder.appendingPathComponent("transcript.md")
        if let md = try? String(contentsOf: mdURL, encoding: .utf8) {
            let detail = try Self.detail(for: meeting)
            let labels = (detail.turns + detail.postTurns).compactMap(\.speaker)
            var updated = Self.rewriteSpeakerNames(md: md, labels: labels, names: speakers)
                ?? md.replacingOccurrences(of: "**\(old)** [", with: "**\(name)** [")
            // The notes mention speakers by name too: swap the name there (no model run).
            let summary = (j["summary"] as? String) ?? ""
            if !summary.isEmpty {
                let renamed = Self.replaceName(old, with: name, in: summary)
                if renamed != summary {
                    try JSONFileEditor.replace(key: "summary", with: .string(renamed), in: meeting.folder.appendingPathComponent("transcript.json"))
                    updated = TranscriptStore.replaceSummary(inMarkdown: updated, with: renamed)
                }
            }
            try updated.write(to: mdURL, atomically: true, encoding: .utf8)
        }
        reloadOne(meeting.folder)
    }

    func renameTitle(_ meeting: MeetingSummary, to newTitle: String) throws {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != meeting.title else { return }
        try JSONFileEditor.replace(key: "title", with: .string(title), in: meeting.folder.appendingPathComponent("transcript.json"))
        let mdURL = meeting.folder.appendingPathComponent("transcript.md")
        if var md = try? String(contentsOf: mdURL, encoding: .utf8), md.hasPrefix("# ") {
            let end = md.firstIndex(of: "\n") ?? md.endIndex
            md.replaceSubrange(md.startIndex..<end, with: "# \(title)")
            try md.write(to: mdURL, atomically: true, encoding: .utf8)
        }
        reloadOne(meeting.folder)
    }

    /// Writes (or rewrites) meeting notes for an existing meeting with
    /// Apple's on-device model. Changes only "summary" (and "title" when it
    /// is still the automatic one) in transcript.json, and the notes block
    /// of transcript.md.
    func writeNotes(_ meeting: MeetingSummary) {
        guard notesInProgress[meeting.id] == nil else { return }
        let id = meeting.id
        notesErrors[id] = nil
        notesInProgress[id] = "Starting…"
        AppState.shared.refreshBusyLock()
        Task {
            do {
                        let final = try await Library.generateNotes(for: meeting) { msg in
                    Task { @MainActor in if Library.shared.notesInProgress[id] != nil { Library.shared.notesInProgress[id] = msg } }
                }
                if final.standardizedFileURL.path != meeting.folder.standardizedFileURL.path {
                    // The folder took the notes' title: follow it.
                    cache[id] = nil
                    meetings.removeAll { $0.id == id }
                    if Navigation.shared.selectedMeetingID == id { Navigation.shared.selectedMeetingID = final.standardizedFileURL.path }
                    if AppState.shared.lastFolder?.standardizedFileURL.path == id { AppState.shared.lastFolder = final }
                    notesInProgress[final.standardizedFileURL.path] = nil
                    reload()
                } else {
                    reloadOne(meeting.folder)
                }
            } catch {
                notesErrors[id] = error.localizedDescription
            }
            notesInProgress[id] = nil
            AppState.shared.refreshBusyLock()
        }
    }

    /// Writes notes for a meeting and saves them. Returns the meeting's
    /// folder, which is renamed to the notes' title when it still has the
    /// automatic name ("… - Meeting"). Speakers renamed while the notes were
    /// being written are carried over into them.
    nonisolated static func generateNotes(for meeting: MeetingSummary, progress: @escaping (String) -> Void) async throws -> URL {
        let detail = try detail(for: meeting)
        let before = detail.meeting.speakers
        let lines = detail.turns.map { t in (t.speaker.map { (before[$0] ?? "Speaker \($0)") + ": " } ?? "") + t.text }
        let notes = try await NotesWriter.write(lines: lines, progress: progress)
        var markdown = notes.markdown
        let now = (loadJSON(meeting.folder)?["speakers"] as? [String: String]) ?? before
        for (label, old) in before where now[label] != nil && now[label] != old {
            markdown = replaceName(old, with: now[label]!, in: markdown)
        }
        return try saveNotes(markdown: markdown, title: notes.title, to: meeting)
    }

    @discardableResult
    nonisolated static func saveNotes(markdown: String, title: String, to meeting: MeetingSummary) throws -> URL {
        let json = meeting.folder.appendingPathComponent("transcript.json")
        let current = (loadJSON(meeting.folder)?["title"] as? String) ?? meeting.title
        try JSONFileEditor.replace(key: "summary", with: .string(markdown), in: json)
        let newTitle = TranscriptStore.isDefaultTitle(current) && !title.isEmpty ? title : nil
        if let newTitle { try JSONFileEditor.replace(key: "title", with: .string(newTitle), in: json) }
        let mdURL = meeting.folder.appendingPathComponent("transcript.md")
        if let md = try? String(contentsOf: mdURL, encoding: .utf8) {
            try TranscriptStore.replaceSummary(inMarkdown: md, with: markdown, title: newTitle)
                .write(to: mdURL, atomically: true, encoding: .utf8)
        }
        // "2026-12-09 14.30 - Meeting" -> "2026-12-09 14.30 - Partner Renewals"
        let name = meeting.folder.lastPathComponent
        guard let newTitle,
              name.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}\.\d{2} - Meeting( \(\d+\))?$"#, options: .regularExpression) != nil
        else { return meeting.folder }
        let stamp = String(name.prefix(16))
        let parent = meeting.folder.deletingLastPathComponent()
        let base = "\(stamp) - \(TranscriptStore.safeName(newTitle))"
        var target = parent.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = parent.appendingPathComponent("\(base) (\(n))", isDirectory: true)
            n += 1
        }
        do {
            try FileManager.default.moveItem(at: meeting.folder, to: target)
        } catch {
            return meeting.folder  // keep the old name; the notes are saved either way
        }
        try? JSONFileEditor.replace(key: "folder", with: .string(target.path), in: target.appendingPathComponent("transcript.json"))
        return target
    }

    /// Whole-word, case-sensitive swap of a speaker name inside notes text.
    nonisolated static func replaceName(_ old: String, with new: String, in text: String) -> String {
        guard !old.isEmpty, old != new else { return text }
        let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: old) + "(?![\\p{L}\\p{N}])"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        return re.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: NSRegularExpression.escapedTemplate(for: new))
    }

    func moveToTrash(_ meeting: MeetingSummary) throws {
        try FileManager.default.trashItem(at: meeting.folder, resultingItemURL: nil)
        cache[meeting.id] = nil
        meetings.removeAll { $0.id == meeting.id }
    }

    func reloadOne(_ folder: URL) {
        let json = folder.appendingPathComponent("transcript.json")
        guard let modified = (try? FileManager.default.attributesOfItem(atPath: json.path))?[.modificationDate] as? Date,
              let m = Self.summary(folder: folder, modified: modified)
        else { return }
        cache[m.id] = m
        if let i = meetings.firstIndex(where: { $0.id == m.id }) { meetings[i] = m } else { reload() }
    }

    /// Replaces the name on every "**Name** [m:ss]: " line, in order. Returns
    /// nil when the line count doesn't match the turns (hand-edited file).
    nonisolated static func rewriteSpeakerNames(md: String, labels: [String], names: [String: String]) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"^\*\*(.+?)\*\* \[(\d+:\d{2}(?::\d{2})?)\]: "#) else { return nil }
        var lines = md.components(separatedBy: "\n")
        var idx: [Int] = []
        for (i, line) in lines.enumerated() {
            let ns = line as NSString
            if regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) != nil { idx.append(i) }
        }
        guard idx.count == labels.count else { return nil }
        for (k, i) in idx.enumerated() {
            let line = lines[i] as NSString
            guard let m = regex.firstMatch(in: lines[i], range: NSRange(location: 0, length: line.length)) else { continue }
            let label = labels[k]
            let name = names[label] ?? "Speaker \(label)"
            lines[i] = line.replacingCharacters(in: m.range(at: 1), with: name)
        }
        return lines.joined(separator: "\n")
    }
}

/// Edits one top-level value of a JSON file in place, leaving the rest of
/// the text untouched, then re-parses the result before saving it.
enum JSONFileEditor {
    static func replace(key: String, with value: JSON, in url: URL) throws {
        guard let data = try? Data(contentsOf: url) else { throw LibraryError.unreadable }
        let bytes = [UInt8](data)
        guard let range = topLevelValueRange(key: key, in: bytes) else {
            throw LibraryError.editFailed("“\(key)” not found")
        }
        // Match Python's indent=1 layout: top-level values sit at depth 1.
        let rendered = Array(value.render(indent: 1, level: 1).utf8)
        let out = Array(bytes[..<range.lowerBound]) + rendered + Array(bytes[range.upperBound...])
        guard (try? JSONSerialization.jsonObject(with: Data(out))) != nil else {
            throw LibraryError.editFailed("result would not be valid JSON")
        }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".transcript.json.edit")
        try Data(out).write(to: tmp)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    /// Replaces a nested value, e.g. ["engine", "tracks"]; the rest of the
    /// file stays byte-for-byte.
    static func replace(path: [String], with value: JSON, in url: URL) throws {
        guard let data = try? Data(contentsOf: url) else { throw LibraryError.unreadable }
        let bytes = [UInt8](data)
        var range: Range<Int>? = nil
        var start = 0
        for key in path {
            guard let r = valueRange(key: key, in: bytes, from: start) else {
                throw LibraryError.editFailed("“\(path.joined(separator: "."))” not found")
            }
            range = r
            start = r.lowerBound
        }
        guard let range else { throw LibraryError.editFailed("empty path") }
        let rendered = Array(value.render(indent: 1, level: path.count).utf8)
        let out = Array(bytes[..<range.lowerBound]) + rendered + Array(bytes[range.upperBound...])
        guard (try? JSONSerialization.jsonObject(with: Data(out))) != nil else {
            throw LibraryError.editFailed("result would not be valid JSON")
        }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".transcript.json.edit")
        try Data(out).write(to: tmp)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    static func topLevelValueRange(key: String, in b: [UInt8]) -> Range<Int>? {
        valueRange(key: key, in: b, from: 0)
    }

    /// Range of `key`'s value in the object that starts at `from`.
    static func valueRange(key: String, in b: [UInt8], from: Int) -> Range<Int>? {
        guard from >= 0 else { return nil }
        var i = from
        func ws() { while i < b.count, b[i] == 0x20 || b[i] == 0x0A || b[i] == 0x0D || b[i] == 0x09 { i += 1 } }
        ws()
        guard i < b.count, b[i] == UInt8(ascii: "{") else { return nil }
        i += 1
        while i < b.count {
            ws()
            if b[i] == UInt8(ascii: "}") { return nil }
            guard b[i] == UInt8(ascii: "\"") else { return nil }
            let ks = i
            guard let ke = skipString(b, i) else { return nil }
            let k = (try? JSONSerialization.jsonObject(with: Data(b[ks..<ke]), options: .fragmentsAllowed)) as? String
            i = ke
            ws()
            guard i < b.count, b[i] == UInt8(ascii: ":") else { return nil }
            i += 1
            ws()
            let vs = i
            guard let ve = skipValue(b, i) else { return nil }
            if k == key { return vs..<ve }
            i = ve
            ws()
            if i < b.count, b[i] == UInt8(ascii: ",") { i += 1 }
        }
        return nil
    }

    private static func skipString(_ b: [UInt8], _ start: Int) -> Int? {
        var i = start + 1
        while i < b.count {
            if b[i] == UInt8(ascii: "\\") { i += 2; continue }
            if b[i] == UInt8(ascii: "\"") { return i + 1 }
            i += 1
        }
        return nil
    }

    private static func skipValue(_ b: [UInt8], _ start: Int) -> Int? {
        guard start < b.count else { return nil }
        switch b[start] {
        case UInt8(ascii: "\""): return skipString(b, start)
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            var depth = 0
            var i = start
            while i < b.count {
                let c = b[i]
                if c == UInt8(ascii: "\"") { guard let e = skipString(b, i) else { return nil }; i = e; continue }
                if c == UInt8(ascii: "{") || c == UInt8(ascii: "[") { depth += 1 }
                if c == UInt8(ascii: "}") || c == UInt8(ascii: "]") {
                    depth -= 1
                    if depth == 0 { return i + 1 }
                }
                i += 1
            }
            return nil
        default:
            var i = start
            while i < b.count, ![UInt8(ascii: ","), UInt8(ascii: "}"), UInt8(ascii: "]"), 0x0A, 0x0D, 0x20, 0x09].contains(b[i]) {
                i += 1
            }
            return i
        }
    }
}
