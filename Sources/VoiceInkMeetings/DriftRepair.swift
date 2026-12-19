import Foundation

/// Re-mixes a recorded meeting from its kept tracks with a repair plan:
/// silence put back where the call track lost audio while recording (before
/// the capture filled such gaps itself), and the mic turned down where it only
/// carries the call's echo. Writes new files to `out`; never touches the tracks
/// or the meeting folder. scripts/repair_call_drift.py measures the plan,
/// verifies the result and swaps the files in, with a backup.
///
///   VoiceInkMeetings --render-repair <meeting-folder> <plan.json> <out-folder> [--opus]
enum DriftRepair {
    struct Plan: Decodable {
        var micOffset: Double
        var systemOffset: Double
        var micInserts: [[Double]]
        var systemInserts: [[Double]]
        var duck: [[Double]]
        var quality: String?

        enum CodingKeys: String, CodingKey {
            case micOffset = "mic_offset", systemOffset = "system_offset", micInserts = "mic_inserts"
            case systemInserts = "system_inserts", duck, quality
        }
    }

    static func render(folder: URL, plan: Plan, out: URL, opus: Bool) async throws {
        func inserts(_ v: [[Double]]) -> [(at: Double, seconds: Double)] { v.filter { $0.count == 2 }.map { ($0[0], $0[1]) } }
        let tracks = [
            MixTrack(
                url: folder.appendingPathComponent(MeetingRecorder.micFile), offset: plan.micOffset,
                inserts: inserts(plan.micInserts),
                duck: plan.duck.filter { $0.count == 2 && $0[1] > $0[0] }.map { $0[0]...$0[1] }),
            MixTrack(
                url: folder.appendingPathComponent(MeetingRecorder.systemFile), offset: plan.systemOffset,
                inserts: inserts(plan.systemInserts)),
        ].filter { Pipeline.duration(of: $0.url) > 0.1 }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let quality = plan.quality.flatMap(AudioQuality.init(rawValue:)) ?? .current
        try await AudioStore.writeSpeechM4A(mix: tracks, to: out.appendingPathComponent("audio.m4a"), quality: quality)
        if opus { try await OpusArchive.write(mix: tracks, to: out.appendingPathComponent(OpusArchive.fileName)) }
    }

    static func runIfRequested(_ args: [String]) {
        guard let i = args.firstIndex(of: "--render-repair"), i + 3 < args.count else { return }
        let folder = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        let out = URL(fileURLWithPath: args[i + 3], isDirectory: true)
        let sem = DispatchSemaphore(value: 0)
        var code: Int32 = 0
        Task {
            do {
                let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: args[i + 2])))
                let t = Date()
                try await render(folder: folder, plan: plan, out: out, opus: args.contains("--opus"))
                print(String(format: "Rendered %@ in %.1fs", out.path, Date().timeIntervalSince(t)))
            } catch {
                FileHandle.standardError.write("Error: \(error.localizedDescription)\n".data(using: .utf8)!)
                code = 1
            }
            sem.signal()
        }
        sem.wait()
        exit(code)
    }
}

/// Records both tracks for a while into a scratch folder (never the library)
/// and reports each track's length against the wall clock, to check that the
/// call track stays in step under load.
///
///   VoiceInkMeetings --test-capture <seconds> <scratch-folder>
enum CaptureTest {
    static func runIfRequested(_ args: [String]) {
        guard let i = args.firstIndex(of: "--test-capture"), i + 2 < args.count,
              let seconds = Double(args[i + 1]) else { return }
        let folder = URL(fileURLWithPath: args[i + 2], isDirectory: true)
        // Never alongside a real recording, and never into the library.
        if FileManager.default.fileExists(atPath: AppState.lockURL.path) {
            print("Refused: VoiceInk Meetings is recording or transcribing (recording.lock).")
            exit(4)
        }
        if folder.standardizedFileURL.path.hasPrefix(TranscriptStore.library.standardizedFileURL.path)
            || folder.standardizedFileURL.path.hasPrefix(TranscriptStore.stagingRoot.standardizedFileURL.path) {
            print("Refused: test recordings go to a scratch folder, not the library or staging.")
            exit(4)
        }
        let recorder = MeetingRecorder(folder: folder)
        do {
            try recorder.start()
            if let e = recorder.systemError { print("System audio: \(e.localizedDescription)") }
            let t0 = Date()
            while Date().timeIntervalSince(t0) < seconds { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
            let info = recorder.stop()
            let wall = Date().timeIntervalSince(t0)
            let mic = Pipeline.duration(of: folder.appendingPathComponent(MeetingRecorder.micFile))
            let sys = Pipeline.duration(of: folder.appendingPathComponent(MeetingRecorder.systemFile))
            print(String(format: "wall %.3f s | mic %.3f s (+%.3f offset), filled %.3f s in %d gaps | call %.3f s (+%.3f offset), filled %.3f s in %d gaps | call minus mic end %+.3f s",
                         wall, mic, info.micOffset, info.micFilledSeconds ?? 0, info.micGaps ?? 0,
                         sys, info.systemOffset, info.systemFilledSeconds ?? 0, info.systemGaps ?? 0,
                         (sys + info.systemOffset) - (mic + info.micOffset)))
            exit(0)
        } catch {
            print("Error: \(error.localizedDescription)")
            exit(1)
        }
    }
}
