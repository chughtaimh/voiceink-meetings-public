import Foundation

/// Turns a finished staging folder (mic.caf, system.caf, recording.json) into
/// a library folder with audio.m4a, transcript.json and transcript.md.
enum Processor {
    private static let pipeline = Pipeline()

    @MainActor static func prewarm() { pipeline.prewarm() }

    /// Returns the library folder. The staging folder is removed only after
    /// every output file is written, so a failure never loses the recording.
    @discardableResult
    static func process(staging: URL, library: URL, progress: @escaping (String) -> Void) async throws -> URL {
        let info = RecordingInfo.load(from: staging) ?? fallbackInfo(for: staging)
        var result = try await pipeline.run(folder: staging, info: info, progress: progress)
        // The Opus 12 archive copy is made from the original tracks, on the
        // CPU, while the rest is saved; it becomes audio_file after the
        // archive age (Settings › Storage). It starts after transcription so
        // it is ducked where the echo filter heard echo, like audio.m4a.
        let archive = staging.appendingPathComponent(OpusArchive.fileName)
        let archiveTracks = Pipeline.mixTracks(folder: staging, info: info, duckMic: result.echoSpans)
        let archiveTask: Task<Void, Error>? = OpusArchive.archiveAfterDays == nil || archiveTracks.isEmpty
            ? nil : Task.detached(priority: .utility) { try await OpusArchive.write(mix: archiveTracks, to: archive) }

        // Speaker ID: match each voice against the voice prints (well under a
        // millisecond). Only people allowed to be named automatically, on a
        // strong match, get their name now; everything else is a suggestion.
        let sid = SpeakerIDMatch.run(&result, meetingID: info.id)

        progress("Saving transcript…")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        // Notes are written afterwards, in the background (see Library.writeNotes),
        // so the transcript is ready as soon as transcription finishes.
        let title = info.title ?? TranscriptStore.defaultTitle(created: info.createdAt)
        let folder = try TranscriptStore.makeFolder(in: library, created: info.createdAt, title: info.title ?? "Meeting")
        let fm = FileManager.default
        let imported = info.source != nil
        let retention = TrackRetention.current
        var audioFile = "audio.m4a"
        var tracksKept = false
        do {
            let video = staging.appendingPathComponent(Importer.compactVideo)
            if imported, fm.fileExists(atPath: video.path) {
                // "Keep video (compact)": the video file is the meeting's audio file too.
                audioFile = "audio.mp4"
                try fm.copyItem(at: video, to: folder.appendingPathComponent(audioFile))
            } else {
                try await Pipeline.exportMix(
                    folder: staging, info: info, duckMic: result.echoSpans, to: folder.appendingPathComponent(audioFile))
            }
            // Imports: audio_file already holds the sound, so system.m4a isn't copied.
            // Recordings: the separate tracks, as recorded, for the keep window.
            if !imported && retention != .none {
                for name in [MeetingRecorder.micFile, MeetingRecorder.systemFile] {
                    let src = staging.appendingPathComponent(name)
                    if fm.fileExists(atPath: src.path) {
                        try fm.copyItem(at: src, to: folder.appendingPathComponent(name))
                        tracksKept = true
                    }
                }
            }
            let keepUntil = tracksKept && retention == .days30 ? info.createdAt.addingTimeInterval(30 * 86400) : nil
            try TranscriptStore.write(
                folder: folder, info: info, title: title, result: result,
                audioFile: audioFile, tracksKept: tracksKept, keepUntil: keepUntil, speakerID: sid.provenance)
            sid.save(folder: folder, info: info, title: title, duration: result.duration)
            if let archiveTask, audioFile == "audio.m4a" {
                progress("Saving archive copy…")
                if (try? await archiveTask.value) != nil, fm.fileExists(atPath: archive.path) {
                    try? fm.copyItem(at: archive, to: folder.appendingPathComponent(OpusArchive.fileName))
                }
            }
        } catch {
            archiveTask?.cancel()
            _ = try? await archiveTask?.value
            try? FileManager.default.removeItem(at: archive)
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        try? FileManager.default.removeItem(at: staging)
        return folder
    }

    /// Staging folders left behind (app quit or crash mid-recording, or a failed run).
    static func pending(excluding active: URL? = nil) -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: TranscriptStore.stagingRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return [] }
        return items.filter { url in
            url.standardizedFileURL != active?.standardizedFileURL
                && (fm.fileExists(atPath: url.appendingPathComponent(MeetingRecorder.micFile).path)
                    || fm.fileExists(atPath: url.appendingPathComponent(MeetingRecorder.systemFile).path)
                    || fm.fileExists(atPath: url.appendingPathComponent(Importer.importedTrack).path))
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func fallbackInfo(for folder: URL) -> RecordingInfo {
        let created = (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        return RecordingInfo(
            id: String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)),
            createdAt: created, micOffset: 0, systemOffset: 0)
    }
}
