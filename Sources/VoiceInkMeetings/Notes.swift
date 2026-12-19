import Foundation
import FoundationModels

/// Meeting notes in Meeting Scribe's layout, written on this Mac by Apple's
/// on-device model (Apple Intelligence). Nothing leaves the Mac.
struct MeetingNotes {
    var title: String
    var overview: String
    var keyPoints: [String]
    var decisions: [String]
    var actionItems: [String]
    var parts: Int
    var seconds: Double

    /// Same sections and order as Meeting Scribe's summaries.
    var markdown: String {
        func list(_ items: [String], empty: String) -> String {
            items.isEmpty ? "- \(empty)" : items.map { "- \($0)" }.joined(separator: "\n")
        }
        return """
            ## Overview
            \(overview)

            ## Key points
            \(list(keyPoints, empty: "None noted."))

            ## Decisions
            \(list(decisions, empty: "None recorded."))

            ## Action items
            \(list(actionItems, empty: "None recorded."))
            """
    }
}

enum NotesError: LocalizedError {
    case unavailable(String)
    case empty
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let why): return why
        case .empty: return "The meeting has no transcript to write notes from."
        case .failed(let why): return "Apple's model couldn't write notes: \(why)"
        }
    }
}

enum NotesWriter {
    static var autoEnabled: Bool { UserDefaults.standard.object(forKey: "autoNotes") as? Bool ?? true }

    /// nil when available, otherwise a user-facing reason.
    static var unavailableReason: String? {
        guard #available(macOS 26.0, *) else { return "Meeting notes need macOS 26 or later." }
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.appleIntelligenceNotEnabled):
            return "Turn on Apple Intelligence in System Settings to write meeting notes."
        case .unavailable(.deviceNotEligible): return "This Mac can't run Apple Intelligence."
        case .unavailable(.modelNotReady): return "Apple Intelligence is still downloading its model. Try again later."
        case .unavailable(let other): return "Apple Intelligence isn't available (\(other))."
        }
    }

    /// `lines` are "Name: text" turns in order.
    static func write(lines: [String], progress: @escaping (String) -> Void) async throws -> MeetingNotes {
        guard #available(macOS 26.0, *) else { throw NotesError.unavailable("Meeting notes need macOS 26 or later.") }
        if let why = unavailableReason { throw NotesError.unavailable(why) }
        let cleaned = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !cleaned.isEmpty else { throw NotesError.empty }
        return try await AppleNotes().write(lines: cleaned, progress: progress)
    }
}

@available(macOS 26.0, *)
private struct AppleNotes {
    // Summarising is a "content transformation": the permissive guardrails
    // avoid refusals over ordinary meeting language. Plain-text output with
    // fixed headings keeps that mode available (it doesn't apply to guided
    // generation) and is easy to parse.
    let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)

    static let instructions = """
        You write concise, factual meeting notes from a meeting transcript. \
        Each transcript line starts with the speaker's name. "Me" is the person who recorded the meeting. \
        Only include what was actually said. Keep names, companies, numbers, amounts and dates exactly as spoken. \
        Write in English, in short plain sentences. Never invent owners or deadlines.
        """

    /// Words per part; the on-device model's context is about 4,000 tokens,
    /// shared by instructions, transcript and answer.
    var wordBudget: Int {
        let context = model.contextSize
        return max(600, Int(Double(context) * 0.45 / 1.35))
    }

    func write(lines: [String], progress: @escaping (String) -> Void) async throws -> MeetingNotes {
        let start = Date()
        let chunks = Self.chunk(lines, maxWords: wordBudget)
        var partials: [String] = []
        if chunks.count == 1 {
            progress("Writing meeting notes…")
            let notes = try await final(from: "TRANSCRIPT:\n" + chunks[0].joined(separator: "\n"), isPartials: false)
            return finish(notes, parts: 1, start: start)
        }
        for (i, c) in chunks.enumerated() {
            progress("Writing meeting notes (part \(i + 1) of \(chunks.count))…")
            partials.append(try await partNotes(c, part: i + 1, of: chunks.count))
        }
        // Combine part notes; if they don't fit, condense them in groups first.
        var level = partials
        while Self.words(level.joined(separator: "\n")) > wordBudget, level.count > 1 {
            progress("Combining notes…")
            var next: [String] = []
            for group in Self.groups(level, maxWords: wordBudget) {
                next.append(try await condense(group))
            }
            if next.count >= level.count { break }
            level = next
        }
        progress("Finishing meeting notes…")
        let text = level.enumerated().map { "PART \($0.offset + 1) NOTES:\n\($0.element)" }.joined(separator: "\n\n")
        let notes = try await final(from: text, isPartials: true)
        return finish(notes, parts: chunks.count, start: start)
    }

    private func finish(_ n: MeetingNotes, parts: Int, start: Date) -> MeetingNotes {
        var n = n
        n.parts = parts
        n.seconds = Date().timeIntervalSince(start)
        return n
    }

    // MARK: Prompts

    private func partNotes(_ lines: [String], part: Int, of total: Int) async throws -> String {
        let prompt = """
            This is part \(part) of \(total) of a meeting transcript.

            TRANSCRIPT:
            \(lines.joined(separator: "\n"))

            Write notes for this part in exactly this format:
            KEY POINTS:
            - <a point that was discussed>
            DECISIONS:
            - <something the group agreed or chose>
            ACTION ITEMS:
            - <owner> to <task>
            Write "- None" under a heading only if nothing fits it. A decision is something clearly agreed, not something still to be discussed or reviewed.
            """
        return try await respond(prompt, retryText: lines)
    }

    private func condense(_ notes: [String]) async throws -> String {
        let prompt = """
            Merge these meeting notes into one set. Remove duplicates and keep every decision and action item.

            \(notes.joined(separator: "\n\n"))

            Answer in exactly this format:
            KEY POINTS:
            - <point>
            DECISIONS:
            - <decision>
            ACTION ITEMS:
            - <owner> to <task>
            """
        return try await respond(prompt, retryText: nil)
    }

    private func final(from body: String, isPartials: Bool) async throws -> MeetingNotes {
        let source = isPartials ? "the notes below, taken from consecutive parts of one meeting" : "the transcript below"
        let prompt = """
            Write the final meeting notes from \(source).

            \(body)

            Answer in exactly this format, with nothing before or after it:
            TITLE: <3 to 7 words naming the main topic; no date>
            OVERVIEW: <2 to 4 sentences of plain prose on what was discussed and concluded; do not go speaker by speaker>
            KEY POINTS:
            - <point>
            DECISIONS:
            - <something agreed or chosen>
            ACTION ITEMS:
            - <owner> to <task>
            At most 10 key points. Only list decisions that were clearly agreed; write "- None" if nothing was settled. Write "- None" under ACTION ITEMS only if there are none.
            """
        let text = try await respond(prompt, retryText: nil)
        return Self.parse(text)
    }

    private func respond(_ prompt: String, retryText: [String]?) async throws -> String {
        let session = LanguageModelSession(model: model, instructions: Self.instructions)
        do {
            return try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.2)).content
        } catch {
            // Too long for the context: split this part in two and merge.
            if Self.isContextOverflow(error), let lines = retryText, lines.count > 1 {
                let half = lines.count / 2
                let a = try await respond(prompt.replacingOccurrences(of: lines.joined(separator: "\n"), with: lines[..<half].joined(separator: "\n")), retryText: Array(lines[..<half]))
                let b = try await respond(prompt.replacingOccurrences(of: lines.joined(separator: "\n"), with: lines[half...].joined(separator: "\n")), retryText: Array(lines[half...]))
                return a + "\n" + b
            }
            throw NotesError.failed(error.localizedDescription)
        }
    }

    static func isContextOverflow(_ error: Error) -> Bool {
        if #available(macOS 27.0, *), let e = error as? LanguageModelError, case .contextSizeExceeded = e { return true }
        if let e = error as? LanguageModelSession.GenerationError, case .exceededContextWindowSize = e { return true }
        return false
    }

    // MARK: Parsing and chunking

    static func parse(_ text: String) -> MeetingNotes {
        var section = ""
        var title = ""
        var overview: [String] = []
        var lists: [String: [String]] = [:]
        let heads = ["TITLE", "OVERVIEW", "KEY POINTS", "DECISIONS", "ACTION ITEMS"]
        func add(_ s: String) {
            switch section {
            case "TITLE": if title.isEmpty { title = s }
            case "OVERVIEW": if !s.hasPrefix("<") { overview.append(s) }
            case "KEY POINTS", "DECISIONS", "ACTION ITEMS":
                var item = s
                for _ in 0..<2 {
                    item = item.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”' "))
                    for p in ["- ", "• ", "* ", "-"] where item.hasPrefix(p) { item = String(item.dropFirst(p.count)) }
                }
                guard !item.isEmpty, !item.hasPrefix("<") else { return }
                // "[Speaker 1] to …" -> "Speaker 1 to …"
                item = item.replacingOccurrences(of: #"^\[([^\]]+)\]"#, with: "$1", options: .regularExpression)
                if item.range(of: #"^\d+[.)] "#, options: .regularExpression) != nil {
                    item = item.replacingOccurrences(of: #"^\d+[.)] "#, with: "", options: .regularExpression)
                }
                let lower = item.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                if !["none", "n/a", "none noted", "none recorded"].contains(lower) {
                    if !(lists[section] ?? []).contains(item) { lists[section, default: []].append(item) }
                }
            default: overview.append(s)
            }
        }
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            line = line.replacingOccurrences(of: "**", with: "")
            if line.hasPrefix("#") { line = String(line.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces) }
            if let h = heads.first(where: { line.uppercased().hasPrefix($0 + ":") || line.uppercased() == $0 }) {
                section = h
                let rest = line.dropFirst(min(line.count, h.count + 1)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { add(rest) }
                continue
            }
            if !line.isEmpty { add(line) }
        }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”. "))
        // Small models repeat action items under key points; keep them in one place.
        let actions = Set((lists["ACTION ITEMS"] ?? []).map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) })
        lists["KEY POINTS"] = (lists["KEY POINTS"] ?? []).filter { kp in
            let k = kp.lowercased().trimmingCharacters(in: .punctuationCharacters)
            return !actions.contains(k)
                && kp.range(of: #"^[A-Z][\w.'’-]*( [A-Z][\w.'’-]*){0,2} to [a-z]"#, options: .regularExpression) == nil
        }
        return MeetingNotes(
            title: String(title.prefix(80)),
            overview: overview.joined(separator: " ").replacingOccurrences(of: "- ", with: ""),
            keyPoints: lists["KEY POINTS"] ?? [], decisions: lists["DECISIONS"] ?? [],
            actionItems: lists["ACTION ITEMS"] ?? [], parts: 1, seconds: 0)
    }

    static func words(_ s: String) -> Int { s.split(whereSeparator: { $0 == " " || $0 == "\n" }).count }

    /// Splits turns into parts of at most `maxWords`, breaking long turns.
    static func chunk(_ lines: [String], maxWords: Int) -> [[String]] {
        var out: [[String]] = []
        var cur: [String] = []
        var n = 0
        for line in lines {
            var pieces = [line]
            let w = words(line)
            if w > maxWords {
                let ws = line.split(separator: " ").map(String.init)
                pieces = stride(from: 0, to: ws.count, by: maxWords / 2).map { ws[$0..<min($0 + maxWords / 2, ws.count)].joined(separator: " ") }
            }
            for p in pieces {
                let pw = words(p)
                if n + pw > maxWords, !cur.isEmpty {
                    out.append(cur)
                    cur = []
                    n = 0
                }
                cur.append(p)
                n += pw
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func groups(_ notes: [String], maxWords: Int) -> [[String]] {
        var out: [[String]] = []
        var cur: [String] = []
        var n = 0
        for x in notes {
            let w = words(x)
            if n + w > maxWords, !cur.isEmpty { out.append(cur); cur = []; n = 0 }
            cur.append(x)
            n += w
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
}
