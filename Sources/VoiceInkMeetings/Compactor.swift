import AVFoundation
import Foundation

/// Shrinks the library's audio safely (docs/STORAGE_RESEARCH.md, "Safe
/// procedure"): encode next to the original, verify, then swap by rename.
/// The original moves into "Compaction backup/<date>/" with a manifest of
/// SHA-256s, so every change can be undone. Nothing is ever hard-deleted.
enum Compactor {
    static let appSupport = TranscriptStore.stagingRoot.deletingLastPathComponent()
    /// VIM_BACKUP_ROOT moves it elsewhere (tests on a scratch library).
    static let backupRoot = ProcessInfo.processInfo.environment["VIM_BACKUP_ROOT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? appSupport.appendingPathComponent("Compaction backup", isDirectory: true)
    static let lockURL = ProcessInfo.processInfo.environment["VIM_BACKUP_ROOT"] != nil
        ? backupRoot.appendingPathComponent("compaction.lock") : appSupport.appendingPathComponent("compaction.lock")
    /// Files above this are compacted (247 kbps originals; never our own ≤64 kbps output).
    static let thresholdKbps = 80.0

    enum Kind: String, Codable { case audio, duplicate, video, webm, archive }

    struct Candidate {
        var folder: URL
        var kind: Kind
        var file: String
        var bytes: Int64
        var duration: Double
        var kbps: Double
        /// Estimated size afterwards.
        var projected: Int64
    }

    struct Plan {
        var candidates: [Candidate] = []
        var skipped: [(folder: URL, reason: String)] = []
        var bytesBefore: Int64 { candidates.reduce(0) { $0 + $1.bytes } }
        var bytesAfter: Int64 { candidates.reduce(0) { $0 + $1.projected } }
    }

    struct Entry: Codable {
        var kind: Kind
        var meetingId: String
        var folder: String
        var file: String
        var backupPath: String
        var newFile: String?
        var oldBytes: Int64
        var newBytes: Int64
        var oldSha256: String
        var newSha256: String?
        var oldDurationS: Double
        var newDurationS: Double?
        var correlations: [Double]?
        var oldAudioFile: String?
        var newAudioFile: String?
        var at: String
        var undoneAt: String?
    }

    // MARK: - Planning

    static func bytesPerSecond(_ q: AudioQuality) -> Double {
        switch q {
        case .standard: return 15.0e6 / 3600
        case .compact: return 11.3e6 / 3600
        case .high: return 29.5e6 / 3600
        }
    }

    /// What would be compacted, and what is left alone and why.
    /// `minAge`: skip folders with any file changed more recently.
    static func plan(library: URL, minAge: TimeInterval = 3600, includeVideo: Bool = false,
                     quality: AudioQuality = .current) -> Plan {
        let fm = FileManager.default
        var plan = Plan()
        guard let dirs = try? fm.contentsOfDirectory(at: library, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        else { return plan }
        for dir in dirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let j = Library.loadJSON(dir) else { continue }
            let audioFile = (j["audio_file"] as? String) ?? ""
            func skip(_ why: String) { plan.skipped.append((dir, why)) }
            if fm.fileExists(atPath: dir.appendingPathComponent("recording.lock").path) { skip("recording.lock present"); continue }
            guard (j["status"] as? String) == "done" else { skip("status isn't done"); continue }
            if let newest = newestChange(in: dir), Date().timeIntervalSince(newest) < minAge { skip("changed recently"); continue }

            // Imports kept the same sound twice (system.m4a and audio.m4a).
            let engine = j["engine"] as? [String: Any]
            let tracks = engine?["tracks"] as? [String: Any]
            let dup = dir.appendingPathComponent(Importer.importedTrack)
            if (j["app"] as? String) == "VoiceInk Meetings", tracks?["imported_from"] is String,
               fm.fileExists(atPath: dup.path), fm.fileExists(atPath: dir.appendingPathComponent("audio.m4a").path) {
                plan.candidates.append(Candidate(
                    folder: dir, kind: .duplicate, file: Importer.importedTrack, bytes: AudioStore.fileSize(dup),
                    duration: AudioStore.duration(dup), kbps: AudioStore.kbps(dup) ?? 0, projected: 0))
            }

            guard !audioFile.isEmpty else { continue }
            let url = dir.appendingPathComponent(audioFile)
            guard fm.fileExists(atPath: url.path) else { skip("\(audioFile) missing"); continue }
            let ext = url.pathExtension.lowercased()
            if ext == "webm" { skip("WebM (the app can't decode it; convert with ffmpeg)"); continue }
            if ext == "opus" { continue }  // already the archive tier
            let bytes = AudioStore.fileSize(url)
            let duration = AudioStore.duration(url)
            guard duration > 1 else { skip("\(audioFile) unreadable or empty"); continue }
            let kbps = Double(bytes) * 8 / duration / 1000
            if ext == "mp4" || ext == "mov" {
                guard includeVideo else { skip("video (use --include-video)"); continue }
                guard kbps > 400 else { skip(String(format: "video already %.0f kbps", kbps)); continue }
                plan.candidates.append(Candidate(
                    folder: dir, kind: .video, file: audioFile, bytes: bytes, duration: duration, kbps: kbps,
                    projected: Int64(duration * 96e6 / 3600)))
                continue
            }
            guard audioFile == "audio.m4a" else { skip("\(audioFile): unexpected name"); continue }
            guard kbps > thresholdKbps else { skip(String(format: "already %.0f kbps", kbps)); continue }
            plan.candidates.append(Candidate(
                folder: dir, kind: .audio, file: audioFile, bytes: bytes, duration: duration, kbps: kbps,
                projected: Int64(duration * bytesPerSecond(quality))))
        }
        return plan
    }

    /// Meetings older than `days` whose audio_file is still audio.m4a: they
    /// move to Opus 12 (audio.opus). Pinned meetings ("Keep tracks") stay.
    static func planArchive(library: URL, days: Int, minAge: TimeInterval = 3600, now: Date = Date()) -> Plan {
        let fm = FileManager.default
        var plan = Plan()
        guard let dirs = try? fm.contentsOfDirectory(at: library, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return plan }
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        for dir in dirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let j = Library.loadJSON(dir) else { continue }
            func skip(_ why: String) { plan.skipped.append((dir, why)) }
            guard (j["audio_file"] as? String) == "audio.m4a" else { continue }
            let created = Library.parseDate(j["created_at"] as? String) ?? Library.folderDate(dir) ?? now
            guard created < cutoff else { continue }
            if fm.fileExists(atPath: dir.appendingPathComponent("recording.lock").path) { skip("recording.lock present"); continue }
            guard (j["status"] as? String) == "done" else { skip("status isn't done"); continue }
            let tracks = ((j["engine"] as? [String: Any])?["tracks"] as? [String: Any]) ?? [:]
            if (tracks["keep_tracks"] as? Bool) == true || (j["keep_full_quality"] as? Bool) == true { skip("pinned"); continue }
            if let newest = newestChange(in: dir), now.timeIntervalSince(newest) < minAge { skip("changed recently"); continue }
            let url = dir.appendingPathComponent("audio.m4a")
            guard fm.fileExists(atPath: url.path) else { skip("audio.m4a missing"); continue }
            let duration = AudioStore.duration(url)
            guard duration > 1 else { skip("audio.m4a unreadable or empty"); continue }
            let bytes = AudioStore.fileSize(url)
            plan.candidates.append(Candidate(
                folder: dir, kind: .archive, file: "audio.m4a", bytes: bytes, duration: duration,
                kbps: Double(bytes) * 8 / duration / 1000, projected: Int64(duration * 5.6e6 / 3600)))
        }
        return plan
    }

    static func newestChange(in dir: URL) -> Date? {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [])) ?? []
        return items.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
    }

    // MARK: - Lock

    /// One compaction at a time, across the app and the command line.
    static func acquireLock() -> Bool {
        if let pid = pidIn(lockURL), pid != ProcessInfo.processInfo.processIdentifier, kill(pid, 0) == 0 { return false }
        // The one-time library migration (scripts/compact_library.py) marks itself here.
        if let pid = pidIn(backupRoot.appendingPathComponent("MIGRATION_IN_PROGRESS")), kill(pid, 0) == 0 { return false }
        try? FileManager.default.createDirectory(at: lockURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? "\(ProcessInfo.processInfo.processIdentifier)".write(to: lockURL, atomically: true, encoding: .utf8)) != nil
    }

    static func releaseLock() {
        if pidIn(lockURL) == ProcessInfo.processInfo.processIdentifier { try? FileManager.default.removeItem(at: lockURL) }
    }

    static func pidIn(_ url: URL) -> Int32? {
        (try? String(contentsOf: url, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    // MARK: - Compacting one item

    static func compact(_ c: Candidate, quality: AudioQuality = .current) async throws -> Entry {
        let original = c.folder.appendingPathComponent(c.file)
        switch c.kind {
        case .duplicate:
            // Same sound as audio.m4a: check that, then move it to the backup.
            let mix = c.folder.appendingPathComponent("audio.m4a")
            let dMix = AudioStore.duration(mix)
            guard dMix > 1, abs(dMix - c.duration) < 1.0 else {
                throw AudioStoreError.verify(String(format: "audio.m4a (%.1fs) doesn't match system.m4a (%.1fs)", dMix, c.duration))
            }
            var e = try makeEntry(c, original: original)
            try moveToBackup(original, entry: &e)
            do {
                try updateTracks(in: c.folder) { $0["system"] = "audio.m4a" }
                try appendManifest(e)
            } catch {
                try? FileManager.default.moveItem(at: URL(fileURLWithPath: e.backupPath), to: original)
                throw error
            }
            return e
        case .audio, .video:
            let ext = c.kind == .video ? "mp4" : "m4a"
            let candidate = c.folder.appendingPathComponent("audio.compact.\(ext)")
            defer { try? FileManager.default.removeItem(at: candidate) }
            if c.kind == .video {
                try await AudioStore.writeCompactVideo(from: original, to: candidate, quality: quality)
                guard try await !AVURLAsset(url: candidate).loadTracks(withMediaType: .video).isEmpty else {
                    throw AudioStoreError.verify("compact video has no picture")
                }
            } else {
                try await AudioStore.writeSpeechM4A(tracks: [(original, 0)], to: candidate, quality: quality)
            }
            return try adopt(c, candidate: candidate, reference: original)
        case .archive:
            // Opus 12 for meetings past the archive age. Prefer the copy made
            // from the original tracks at processing time; otherwise transcode.
            let fm = FileManager.default
            let target = c.folder.appendingPathComponent(OpusArchive.fileName)
            if fm.fileExists(atPath: target.path) {
                if (try? AudioStore.verify(reference: original, candidate: target)) != nil {
                    return try adopt(c, candidate: target, reference: original)
                }
                try? fm.trashItem(at: target, resultingItemURL: nil)  // a bad copy: make a new one
            }
            let tmp = c.folder.appendingPathComponent(".audio.archive.opus")
            defer { try? fm.removeItem(at: tmp) }
            try await OpusArchive.write(tracks: [(original, 0)], to: tmp)
            return try adopt(c, candidate: tmp, reference: original)
        case .webm:
            throw AudioStoreError.verify("WebM goes through adopt()")
        }
    }

    /// Verifies `candidate` against `reference` (the original, or a decoded
    /// copy of it), then swaps it in. Used for WebM via scripts/convert-webm.sh.
    static func adopt(_ c: Candidate, candidate: URL, reference: URL) throws -> Entry {
        let fm = FileManager.default
        let original = c.folder.appendingPathComponent(c.file)
        let check = try AudioStore.verify(reference: reference, candidate: candidate)
        let newName = c.kind == .video ? c.file : (c.kind == .archive ? OpusArchive.fileName : "audio.m4a")
        let target = c.folder.appendingPathComponent(newName)
        let inPlace = candidate.standardizedFileURL.path == target.standardizedFileURL.path
        if newName != c.file, !inPlace, fm.fileExists(atPath: target.path) {
            throw AudioStoreError.verify("\(newName) already exists")
        }
        var e = try makeEntry(c, original: original)
        e.newFile = newName
        e.newBytes = AudioStore.fileSize(candidate)
        e.newSha256 = try AudioStore.sha256(candidate)
        e.newDurationS = check.candidateDuration
        e.oldDurationS = check.referenceDuration
        e.correlations = check.correlations.map { ($0 * 1000).rounded() / 1000 }

        try moveToBackup(original, entry: &e)
        do {
            if !inPlace { try fm.moveItem(at: candidate, to: target) }
        } catch {
            try? fm.moveItem(at: URL(fileURLWithPath: e.backupPath), to: original)
            throw error
        }
        do {
            if newName != c.file {
                e.oldAudioFile = c.file
                e.newAudioFile = newName
                try JSONFileEditor.replace(key: "audio_file", with: .string(newName), in: c.folder.appendingPathComponent("transcript.json"))
            }
            try appendManifest(e)
            if newName != c.file { MeetingScribeIndex.setAudioFile(folder: c.folder, to: newName) }
        } catch {
            // Put everything back exactly as it was.
            if !inPlace { try? fm.moveItem(at: target, to: candidate) }
            try? fm.moveItem(at: URL(fileURLWithPath: e.backupPath), to: original)
            if newName != c.file {
                try? JSONFileEditor.replace(key: "audio_file", with: .string(c.file), in: c.folder.appendingPathComponent("transcript.json"))
            }
            throw error
        }
        return e
    }

    private static func makeEntry(_ c: Candidate, original: URL) throws -> Entry {
        let id = (Library.loadJSON(c.folder)?["id"] as? String) ?? ""
        return Entry(
            kind: c.kind, meetingId: id, folder: c.folder.path, file: c.file, backupPath: "", newFile: nil,
            oldBytes: AudioStore.fileSize(original), newBytes: 0, oldSha256: try AudioStore.sha256(original),
            newSha256: nil, oldDurationS: c.duration, newDurationS: nil, correlations: nil,
            oldAudioFile: nil, newAudioFile: nil, at: iso(Date()), undoneAt: nil)
    }

    static var todayFolder: URL {
        backupRoot.appendingPathComponent(TranscriptStore.formatter("yyyy-MM-dd").string(from: Date()), isDirectory: true)
    }

    private static func moveToBackup(_ original: URL, entry: inout Entry) throws {
        let fm = FileManager.default
        var dir = todayFolder.appendingPathComponent(original.deletingLastPathComponent().lastPathComponent, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: dir.appendingPathComponent(original.lastPathComponent).path) {
            dir = todayFolder.appendingPathComponent(original.deletingLastPathComponent().lastPathComponent + " (\(n))", isDirectory: true)
            n += 1
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(original.lastPathComponent)
        try fm.moveItem(at: original, to: dest)  // same volume: a rename, no copy
        entry.backupPath = dest.path
    }

    // MARK: - Manifest

    static func manifestURL(in day: URL) -> URL { day.appendingPathComponent("manifest.json") }

    private static let manifestLock = NSLock()

    static func appendManifest(_ e: Entry) throws {
        manifestLock.lock()
        defer { manifestLock.unlock() }
        let url = manifestURL(in: todayFolder)
        // Never rewrite a manifest we can't fully read: it would drop entries.
        if FileManager.default.fileExists(atPath: url.path), (try? decodeManifest(url)) == nil {
            throw AudioStoreError.writer("can't read \(url.path); leaving it alone")
        }
        var entries = readManifest(url)
        entries.append(e)
        try writeManifest(entries, to: url)
    }

    static func readManifest(_ url: URL) -> [Entry] { (try? decodeManifest(url)) ?? [] }

    static func decodeManifest(_ url: URL) throws -> [Entry] {
        let data = try Data(contentsOf: url)
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode([Entry].self, from: data)
    }

    static func writeManifest(_ entries: [Entry], to url: URL) throws {
        let enc = JSONEncoder()
        enc.keyEncodingStrategy = .convertToSnakeCase
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try enc.encode(entries).write(to: url, options: .atomic)
    }

    static func manifests() -> [URL] {
        let days = (try? FileManager.default.contentsOfDirectory(at: backupRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return days.map { manifestURL(in: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }.sorted { $0.path < $1.path }
    }

    // MARK: - Audit, undo, empty

    /// Every backed-up original exists and still has the recorded SHA-256.
    static func audit() -> (ok: Int, problems: [String]) {
        var ok = 0
        var problems: [String] = []
        for m in manifests() {
            for e in readManifest(m) where e.undoneAt == nil {
                guard FileManager.default.fileExists(atPath: e.backupPath) else { problems.append("missing: \(e.backupPath)"); continue }
                guard (try? AudioStore.sha256(URL(fileURLWithPath: e.backupPath))) == e.oldSha256 else {
                    problems.append("checksum differs: \(e.backupPath)")
                    continue
                }
                ok += 1
            }
        }
        return (ok, problems)
    }

    /// Puts every backed-up original back. The compact copies are kept in
    /// the backup folder under "Undone", not deleted.
    static func undo(library: URL) -> (restored: Int, failed: [String]) {
        let fm = FileManager.default
        var restored = 0
        var failed: [String] = []
        for m in manifests() {
            guard var entries = try? decodeManifest(m) else { failed.append("\(m.path): unreadable manifest"); continue }
            for i in entries.indices.reversed() where entries[i].undoneAt == nil {
                let e = entries[i]
                guard let folder = locate(e, library: library) else { failed.append("\(e.folder): folder not found"); continue }
                let backup = URL(fileURLWithPath: e.backupPath)
                guard fm.fileExists(atPath: backup.path), (try? AudioStore.sha256(backup)) == e.oldSha256 else {
                    failed.append("\(e.backupPath): backup missing or changed")
                    continue
                }
                let original = folder.appendingPathComponent(e.file)
                do {
                    if let newFile = e.newFile {
                        let current = folder.appendingPathComponent(newFile)
                        if fm.fileExists(atPath: current.path) {
                            let keep = m.deletingLastPathComponent().appendingPathComponent("Undone", isDirectory: true)
                                .appendingPathComponent(folder.lastPathComponent, isDirectory: true)
                            try fm.createDirectory(at: keep, withIntermediateDirectories: true)
                            var dest = keep.appendingPathComponent(newFile)
                            var n = 2
                            while fm.fileExists(atPath: dest.path) { dest = keep.appendingPathComponent("\(n)-\(newFile)"); n += 1 }
                            try fm.moveItem(at: current, to: dest)
                        }
                    }
                    guard !fm.fileExists(atPath: original.path) else { throw AudioStoreError.verify("\(e.file) is in the way") }
                    try fm.moveItem(at: backup, to: original)
                    let json = folder.appendingPathComponent("transcript.json")
                    if let old = e.oldAudioFile {
                        try JSONFileEditor.replace(key: "audio_file", with: .string(old), in: json)
                        MeetingScribeIndex.setAudioFile(folder: folder, to: old)
                    }
                    if e.kind == .duplicate { try updateTracks(in: folder) { $0["system"] = Importer.importedTrack } }
                    entries[i].undoneAt = iso(Date())
                    restored += 1
                } catch {
                    failed.append("\(folder.lastPathComponent): \(error.localizedDescription)")
                }
            }
            try? writeManifest(entries, to: m)
        }
        return (restored, failed)
    }

    /// The meeting folder may have been renamed since (notes rename "… - Meeting").
    static func locate(_ e: Entry, library: URL) -> URL? {
        let fm = FileManager.default
        let direct = URL(fileURLWithPath: e.folder, isDirectory: true)
        if fm.fileExists(atPath: direct.appendingPathComponent("transcript.json").path) { return direct }
        guard !e.meetingId.isEmpty,
              let dirs = try? fm.contentsOfDirectory(at: library, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return nil }
        return dirs.first { (Library.loadJSON($0)?["id"] as? String) == e.meetingId }
    }

    /// Moves the whole backup folder to the Trash (only when the user asks).
    static func emptyBackup() throws {
        guard FileManager.default.fileExists(atPath: backupRoot.path) else { return }
        try FileManager.default.trashItem(at: backupRoot, resultingItemURL: nil)
    }

    static func folderSize(_ url: URL) -> Int64 {
        guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
        else { return 0 }
        var total: Int64 = 0
        for case let f as URL in en {
            let v = try? f.resourceValues(forKeys: [.fileSizeKey])
            total += Int64(v?.fileSize ?? 0)
        }
        return total
    }

    // MARK: - Tracks

    /// Rewrites engine.tracks in transcript.json (known keys first, in order).
    static func updateTracks(in folder: URL, _ change: (inout [String: Any]) -> Void) throws {
        guard let j = Library.loadJSON(folder), let engine = j["engine"] as? [String: Any],
              var tracks = engine["tracks"] as? [String: Any]
        else { throw LibraryError.editFailed("no engine.tracks") }
        change(&tracks)
        let order = ["mic", "mic_offset_s", "system", "system_offset_s", "imported_from", "keep_until", "keep_tracks", "tracks_removed_at"]
        var pairs: [(String, JSON)] = []
        for k in order where tracks.keys.contains(k) { pairs.append((k, jsonValue(tracks[k]!))) }
        for k in tracks.keys.sorted() where !order.contains(k) { pairs.append((k, jsonValue(tracks[k]!))) }
        try JSONFileEditor.replace(path: ["engine", "tracks"], with: .object(pairs), in: folder.appendingPathComponent("transcript.json"))
    }

    static func jsonValue(_ v: Any) -> JSON {
        switch v {
        case is NSNull: return .null
        case let s as String: return .string(s)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            if CFNumberIsFloatType(n) { return .number(n.doubleValue) }
            return .int(n.intValue)
        case let a as [Any]: return .array(a.map(jsonValue))
        case let o as [String: Any]: return .object(o.keys.sorted().map { ($0, jsonValue(o[$0]!)) })
        default: return .null
        }
    }

    static func iso(_ d: Date) -> String { TranscriptStore.formatter("yyyy-MM-dd'T'HH:mm:ss").string(from: d) }
}
