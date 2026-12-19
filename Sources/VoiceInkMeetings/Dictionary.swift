import Foundation
import SQLite3

/// VoiceInk's word replacements ("Shaun, Shawn" -> "Sean"), read live and
/// read-only from VoiceInk's own dictionary.store, so the two apps always
/// share one dictionary. Edit it in VoiceInk; this app never writes to it.
/// Matching copies VoiceInk's WordReplacementService: comma-separated
/// variants, longest first, case-insensitive, whole words for spaced scripts.
struct VoiceInkDictionary {
    struct Rule {
        let original: String
        let replacement: String
        let regex: NSRegularExpression?
    }

    let rules: [Rule]
    /// Number of entries in VoiceInk (before splitting variants).
    let entryCount: Int

    static let storeURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.prakashjoshipax.VoiceInk/dictionary.store")

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: "useVoiceInkDictionary") as? Bool ?? true }

    /// Loads the current rules; nil if VoiceInk's store isn't there or can't be read.
    static func load() -> VoiceInkDictionary? {
        guard FileManager.default.fileExists(atPath: storeURL.path) else { return nil }
        var rows: [(original: String, replacement: String, added: Double, id: String)] = []
        // mode=ro still sees VoiceInk's latest writes (WAL); immutable=1 is the
        // fallback when the WAL index can't be opened.
        for suffix in ["?mode=ro", "?immutable=1"] {
            var db: OpaquePointer?
            let uri = "file:" + storeURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)! + suffix
            guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
                sqlite3_close(db)
                continue
            }
            defer { sqlite3_close(db) }
            var stmt: OpaquePointer?
            let sql = "SELECT ZORIGINALTEXT, ZREPLACEMENTTEXT, ZDATEADDED, hex(ZID) FROM ZWORDREPLACEMENT"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { continue }
            defer { sqlite3_finalize(stmt) }
            rows = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
                rows.append((text(0), text(1).trimmingCharacters(in: .whitespacesAndNewlines),
                             sqlite3_column_double(stmt, 2), text(3)))
            }
            return VoiceInkDictionary(rows: rows)
        }
        return nil
    }

    private init(rows: [(original: String, replacement: String, added: Double, id: String)]) {
        entryCount = rows.count
        let variants = rows.flatMap { row in
            Self.parse(row.original).map { (original: $0, replacement: row.replacement, added: row.added, id: row.id) }
        }
        .filter { !$0.replacement.isEmpty }
        .sorted {
            if $0.original.count != $1.original.count { return $0.original.count > $1.original.count }
            let l = $0.original.lowercased(), r = $1.original.lowercased()
            if l != r { return l < r }
            if $0.added != $1.added { return $0.added < $1.added }
            return $0.id < $1.id
        }
        let wordChar = "[[\\p{L}\\p{M}\\p{N}]-[\\p{scx=Han}\\p{scx=Hiragana}\\p{scx=Katakana}\\p{scx=Hangul}\\p{scx=Thai}]]"
        rules = variants.compactMap { v in
            guard Self.usesWordBoundaries(v.original) else { return Rule(original: v.original, replacement: v.replacement, regex: nil) }
            let pattern = "(?<!\(wordChar))\(NSRegularExpression.escapedPattern(for: v.original))(?!\(wordChar))"
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
            return Rule(original: v.original, replacement: v.replacement, regex: re)
        }
    }

    /// Returns the corrected text and how many replacements were made.
    func apply(to text: String) -> (String, Int) {
        var out = text
        var count = 0
        for rule in rules {
            if let re = rule.regex {
                let range = NSRange(out.startIndex..., in: out)
                let n = re.numberOfMatches(in: out, range: range)
                guard n > 0 else { continue }
                // Skip no-op matches ("Sean" already spelt right).
                let changed = re.stringByReplacingMatches(
                    in: out, range: range, withTemplate: NSRegularExpression.escapedTemplate(for: rule.replacement))
                if changed != out { count += n; out = changed }
            } else {
                let changed = out.replacingOccurrences(of: rule.original, with: rule.replacement, options: .caseInsensitive)
                if changed != out { count += 1; out = changed }
            }
        }
        return (out, count)
    }

    static func parse(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func usesWordBoundaries(_ text: String) -> Bool {
        let nonSpaced: [ClosedRange<UInt32>] = [0x3040...0x309F, 0x30A0...0x30FF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0x0E00...0x0E7F]
        return !text.unicodeScalars.contains { s in nonSpaced.contains { $0.contains(s.value) } }
    }
}
