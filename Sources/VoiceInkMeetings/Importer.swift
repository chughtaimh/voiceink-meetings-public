import AVFoundation
import Foundation
import UniformTypeIdentifiers

enum ImportError: LocalizedError {
    case unreadable(String)
    case noAudio(String)
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): return "“\(name)” can't be opened. Supported: mp4, mov, m4a, mp3, wav, aiff, caf (not WebM)."
        case .noAudio(let name): return "“\(name)” has no audio track."
        case .exportFailed(let why): return "Couldn't read the audio: \(why)"
        }
    }
}

/// Turns an audio or video file into a staging folder the normal pipeline
/// processes: its sound becomes the "system" track (everyone diarized as
/// Speaker 1, 2…, since there is no separate mic for "Me"). The original
/// file is never changed or moved.
enum Importer {
    static let importedTrack = "system.m4a"
    static let compactVideo = "video.mp4"

    /// Settings › Storage › Imported video: "audio" (default) or "compact".
    static var keepsVideo: Bool { UserDefaults.standard.string(forKey: "importVideo") == "compact" }

    static let supportedTypes: [UTType] = [.audiovisualContent, .audio, .movie, .mpeg4Movie, .quickTimeMovie, .mpeg4Audio, .mp3, .wav, .aiff]

    static func stage(_ file: URL) async throws -> URL {
        let name = file.lastPathComponent
        let asset = AVURLAsset(url: file)
        guard (try? await asset.load(.isReadable)) == true else { throw ImportError.unreadable(name) }
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else {
            throw ImportError.noAudio(name)
        }

        let stamp = TranscriptStore.formatter("yyyy-MM-dd HH.mm.ss").string(from: Date())
        let folder = TranscriptStore.stagingRoot.appendingPathComponent("\(stamp) import", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let out = folder.appendingPathComponent(importedTrack)

        // Audio only, AAC: drops any video and normalises odd codecs.
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            try? FileManager.default.removeItem(at: folder)
            throw ImportError.exportFailed("no exporter for this file")
        }
        do {
            try await export.export(to: out, as: .m4a)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw ImportError.exportFailed(error.localizedDescription)
        }

        if keepsVideo, let v = try? await asset.loadTracks(withMediaType: .video), !v.isEmpty {
            do {
                try await AudioStore.writeCompactVideo(from: file, to: folder.appendingPathComponent(compactVideo))
            } catch {
                // Audio only, then: the transcript matters more than the picture.
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(compactVideo))
            }
        }

        let values = try? file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let base = file.deletingPathExtension().lastPathComponent
        let info = RecordingInfo(
            id: String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)),
            createdAt: values?.creationDate ?? values?.contentModificationDate ?? Date(),
            micOffset: 0, systemOffset: 0,
            title: isGenericName(base) ? nil : base,
            source: name)
        try info.save(in: folder)
        return folder
    }

    /// "GMT20261209-150000_Recording", "zoom_0", "Screen Recording 2026-…",
    /// "audio1" and the like get a title from the meeting notes instead.
    static func isGenericName(_ s: String) -> Bool {
        let lower = s.lowercased()
        let generic = ["gmt", "zoom", "recording", "screen recording", "audio", "video", "untitled", "new recording",
                       "voice memo", "img_", "mov_", "meeting", "output", "capture"]
        if generic.contains(where: { lower.hasPrefix($0) }) { return true }
        let letters = lower.filter(\.isLetter).count
        return letters < 4
    }
}
