import AVFoundation
import Foundation

// Command-line use (no UI), handy for testing and for reprocessing:
//   VoiceInkMeetings --process <staging-folder> [--out <library-folder>]
//     Folder holds mic.caf and/or system.caf (+ optional recording.json).
//     Writes a new meeting folder into the library and prints its path.
let args = CommandLine.arguments

/// Notes after processing, as the app does in the background. Never fails the run.
func cliNotes(_ folder: URL) async -> URL {
    guard NotesWriter.autoEnabled, !args.contains("--no-notes"),
          let m = Library.summary(folder: folder, modified: Date()), m.turnCount > 0
    else { return folder }
    do {
        return try await Library.generateNotes(for: m) { msg in
            FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
        }
    } catch {
        FileHandle.standardError.write("Notes skipped: \(error.localizedDescription)\n".data(using: .utf8)!)
        return folder
    }
}
//   VoiceInkMeetings --launch-guard-status
//     Says whether this copy may start the app and whether it may record.
if args.contains("--launch-guard-status") {
    print("bundle: \(Bundle.main.bundlePath)\nbundle id: \(Bundle.main.bundleIdentifier ?? "none")\nmay start the app: \(LaunchGuard.isBundledApp)\nmay record: \(LaunchGuard.isInstalledCopy)")
    exit(0)
}
SpeakerIDCLI.runIfRequested(args)
DriftRepair.runIfRequested(args)
CaptureTest.runIfRequested(args)
if let i = args.firstIndex(of: "--asr"), i + 1 < args.count, args[i + 1] == "v3" {
    Pipeline.preferredVersion = .v3
}
if let i = args.firstIndex(of: "--process"), i + 1 < args.count {
    let staging = URL(fileURLWithPath: args[i + 1], isDirectory: true)
    var library = TranscriptStore.library
    if let o = args.firstIndex(of: "--out"), o + 1 < args.count {
        library = URL(fileURLWithPath: args[o + 1], isDirectory: true)
    }
    let keep = args.contains("--keep")
    SpeakerIDCLI.primeSnapshot()
    let sem = DispatchSemaphore(value: 0)
    var code: Int32 = 0
    Task {
        do {
            // --keep: work on a copy so the input folder survives.
            var input = staging
            if keep {
                input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.copyItem(at: staging, to: input)
            }
            let t = Date()
            var folder = try await Processor.process(staging: input, library: library) { msg in
                FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
            }
            folder = await cliNotes(folder)
            FileHandle.standardError.write(String(format: "Done in %.1fs\n", Date().timeIntervalSince(t)).data(using: .utf8)!)
            print(folder.path)
        } catch {
            FileHandle.standardError.write("Error: \(error.localizedDescription)\n".data(using: .utf8)!)
            code = 1
        }
        sem.signal()
    }
    sem.wait()
    exit(code)
}

//   VoiceInkMeetings --rename-speaker <meeting-folder> <label> <new name>
//     Same edit the app makes from the Meetings page.
if let i = args.firstIndex(of: "--rename-speaker"), i + 3 < args.count {
    let folder = URL(fileURLWithPath: args[i + 1], isDirectory: true)
    let code: Int32 = MainActor.assumeIsolated {
        guard let m = Library.summary(folder: folder, modified: Date()) else {
            FileHandle.standardError.write("Error: no transcript.json in \(folder.path)\n".data(using: .utf8)!)
            return 1
        }
        do {
            try Library.shared.renameSpeaker(m, label: args[i + 2], to: args[i + 3])
            return 0
        } catch {
            FileHandle.standardError.write("Error: \(error.localizedDescription)\n".data(using: .utf8)!)
            return 1
        }
    }
    exit(code)
}

//   VoiceInkMeetings --notes <meeting-folder>
//     Writes meeting notes into an existing meeting (Apple Intelligence).
if let i = args.firstIndex(of: "--notes"), i + 1 < args.count {
    let folder = URL(fileURLWithPath: args[i + 1], isDirectory: true)
    let sem = DispatchSemaphore(value: 0)
    var code: Int32 = 0
    Task {
        do {
            guard let m = Library.summary(folder: folder, modified: Date()) else { throw LibraryError.unreadable }
            let detail = try Library.detail(for: m)
            let lines = detail.turns.map { t in (t.speaker.map { (detail.meeting.speakers[$0] ?? "Speaker \($0)") + ": " } ?? "") + t.text }
            let notes = try await NotesWriter.write(lines: lines) { msg in
                FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
            }
            try Library.saveNotes(markdown: notes.markdown, title: notes.title, to: m)
            print("TITLE: \(notes.title)\nPARTS: \(notes.parts)  SECONDS: \(Int(notes.seconds))\n\n\(notes.markdown)")
        } catch {
            FileHandle.standardError.write("Error: \(error.localizedDescription)\n".data(using: .utf8)!)
            code = 1
        }
        sem.signal()
    }
    sem.wait()
    exit(code)
}

//   VoiceInkMeetings --import <audio-or-video-file> [--out <library-folder>]
if let i = args.firstIndex(of: "--import"), i + 1 < args.count {
    let file = URL(fileURLWithPath: args[i + 1])
    var library = TranscriptStore.library
    if let o = args.firstIndex(of: "--out"), o + 1 < args.count { library = URL(fileURLWithPath: args[o + 1], isDirectory: true) }
    let sem = DispatchSemaphore(value: 0)
    var code: Int32 = 0
    Task {
        do {
            let t = Date()
            let staging = try await Importer.stage(file)
            var folder = try await Processor.process(staging: staging, library: library) { msg in
                FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
            }
            folder = await cliNotes(folder)
            FileHandle.standardError.write(String(format: "Done in %.1fs\n", Date().timeIntervalSince(t)).data(using: .utf8)!)
            print(folder.path)
        } catch {
            FileHandle.standardError.write("Error: \(error.localizedDescription)\n".data(using: .utf8)!)
            code = 1
        }
        sem.signal()
    }
    sem.wait()
    exit(code)
}

//   VoiceInkMeetings --import-chatgpt <chatgpt-meetings-export.json> [--out <library-folder>]
//     Adds ChatGPT Record meetings (notes + transcripts) to the library; skips ones already there.
if let i = args.firstIndex(of: "--import-chatgpt"), i + 1 < args.count {
    var library = TranscriptStore.library
    if let o = args.firstIndex(of: "--out"), o + 1 < args.count { library = URL(fileURLWithPath: args[o + 1], isDirectory: true) }
    do {
        let s = try ChatGPTImport.run(exportFile: URL(fileURLWithPath: args[i + 1]), library: library)
        print("Imported \(s.imported.count), skipped \(s.skipped.count) already in the library, failed \(s.failed.count).")
        for (t, e) in s.failed { print("  failed: \(t): \(e)") }
        exit(s.failed.isEmpty ? 0 : 1)
    } catch {
        FileHandle.standardError.write("Error: \(error.localizedDescription)\n".data(using: .utf8)!)
        exit(1)
    }
}

func say(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }
func mb(_ n: Int64) -> String { String(format: "%.1f MB", Double(n) / 1e6) }
func cliLibrary() -> URL {
    if let o = args.firstIndex(of: "--out"), o + 1 < args.count { return URL(fileURLWithPath: args[o + 1], isDirectory: true) }
    return TranscriptStore.library
}
/// The app is recording, transcribing or writing notes.
func appBusy() -> Bool {
    guard let pid = Compactor.pidIn(AppState.lockURL) else { return false }
    return kill(pid, 0) == 0
}

//   VoiceInkMeetings --compact-library [--dry-run] [--include-video] [--limit N] [--only <folder name>]... [--out <library>]
//     Shrinks audio to HE-AAC 32 kbps with verify-then-swap; originals go to
//     ~/Library/Application Support/VoiceInk Meetings/Compaction backup/<date>/.
//   VoiceInkMeetings --archive-library [--days 90] [--dry-run] [--limit N] [--only <folder name>]...
//     Same procedure, for the Opus 12 archive tier: meetings older than --days
//     get audio.opus (verified) as audio_file; audio.m4a goes to the backup.
let archiveMode = args.contains("--archive-library")
if args.contains("--compact-library") || archiveMode {
    let library = cliLibrary()
    var days = OpusArchive.archiveAfterDays ?? 90
    if let d = args.firstIndex(of: "--days"), d + 1 < args.count, let n = Int(args[d + 1]) { days = n }
    var plan = archiveMode ? Compactor.planArchive(library: library, days: days)
        : Compactor.plan(library: library, includeVideo: args.contains("--include-video"))
    var only: [String] = []
    for (k, a) in args.enumerated() where a == "--only" && k + 1 < args.count { only.append(args[k + 1]) }
    if !only.isEmpty { plan.candidates = plan.candidates.filter { only.contains($0.folder.lastPathComponent) } }
    if let l = args.firstIndex(of: "--limit"), l + 1 < args.count, let n = Int(args[l + 1]) {
        // Whole folders, so a meeting's duplicate and its audio go together.
        var folders: [URL] = []
        for c in plan.candidates where !folders.contains(c.folder) { folders.append(c.folder) }
        let keep = Set(folders.prefix(n))
        plan.candidates = plan.candidates.filter { keep.contains($0.folder) }
    }
    var byKind: [String: (n: Int, before: Int64, after: Int64)] = [:]
    for c in plan.candidates {
        var v = byKind[c.kind.rawValue] ?? (0, 0, 0)
        v.n += 1; v.before += c.bytes; v.after += c.projected
        byKind[c.kind.rawValue] = v
    }
    print("Library: \(library.path)")
    for (k, v) in byKind.sorted(by: { $0.key < $1.key }) {
        print("  \(k): \(v.n) files, \(mb(v.before)) -> about \(mb(v.after))")
    }
    print("  Total: \(mb(plan.bytesBefore)) -> about \(mb(plan.bytesAfter)), saving about \(mb(plan.bytesBefore - plan.bytesAfter))")
    var reasons: [String: Int] = [:]
    for s in plan.skipped { reasons[s.reason, default: 0] += 1 }
    for (r, n) in reasons.sorted(by: { $0.value > $1.value }) { print("  skipped \(n): \(r)") }
    if args.contains("--dry-run") { exit(0) }
    guard !appBusy() else { say("The app is recording or transcribing; try again when it's idle."); exit(2) }
    guard Compactor.acquireLock() else { say("Another compaction is running."); exit(2) }
    let sem = DispatchSemaphore(value: 0)
    var failed = 0
    // --jobs N: encode N files at once (each swap and manifest write is still one at a time).
    var jobs = 1
    if let j = args.firstIndex(of: "--jobs"), j + 1 < args.count, let n = Int(args[j + 1]) { jobs = max(1, min(8, n)) }
    final class Tally: @unchecked Sendable {
        let lock = NSLock(); var done = 0; var failed = 0; var saved: Int64 = 0; var stop = false
    }
    let tally = Tally()
    let total = plan.candidates.count
    let candidates = plan.candidates
    Task {
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            func launch() {
                guard next < candidates.count else { return }
                let i = next, c = candidates[i]
                next += 1
                group.addTask {
                    if tally.lock.withLock({ tally.stop }) { return }
                    if appBusy() {
                        tally.lock.withLock { tally.stop = true }
                        say("The app started recording or transcribing; stopping here.")
                        return
                    }
                    let t = Date()
                    do {
                        let e = try await Compactor.compact(c)
                        tally.lock.withLock { tally.done += 1; tally.saved += e.oldBytes - e.newBytes }
                        let r = (e.correlations ?? []).map { String(format: "%.3f", $0) }.joined(separator: "/")
                        print(String(format: "[%d/%d] ok %@ %@: %@ -> %@ (%.1fs, r %@)", i + 1, total,
                                     c.kind.rawValue, c.folder.lastPathComponent, mb(e.oldBytes), mb(e.newBytes), Date().timeIntervalSince(t), r))
                    } catch {
                        tally.lock.withLock { tally.failed += 1 }
                        print("[\(i + 1)/\(total)] FAILED \(c.kind.rawValue) \(c.folder.lastPathComponent): \(error.localizedDescription) (original untouched)")
                    }
                    fflush(stdout)
                }
            }
            for _ in 0..<jobs { launch() }
            while await group.next() != nil { launch() }
        }
        let done = tally.done, saved = tally.saved
        failed = tally.failed
        if done > 0 && !archiveMode { UserDefaults.standard.set(true, forKey: "libraryCompacted") }
        // A full archive run (not a pilot) lets housekeeping take over from here.
        if archiveMode && done > 0 && failed == 0 && !args.contains("--limit") && !args.contains("--only") {
            UserDefaults.standard.set(true, forKey: "archiveMigrated")
        }
        Compactor.releaseLock()
        print("Done: \(done) compacted, \(failed) failed, \(plan.skipped.count) skipped. Saved \(mb(saved)).")
        print("Backup: \(Compactor.todayFolder.path)")
        sem.signal()
    }
    sem.wait()
    exit(failed == 0 ? 0 : 1)
}

//   VoiceInkMeetings --audit-compaction   Every backed-up original exists with its recorded SHA-256.
if args.contains("--audit-compaction") {
    let r = Compactor.audit()
    print("Backups verified: \(r.ok). Problems: \(r.problems.count).")
    for p in r.problems { print("  " + p) }
    exit(r.problems.isEmpty ? 0 : 1)
}

//   VoiceInkMeetings --undo-compaction   Puts every original back (compact copies are kept).
if args.contains("--undo-compaction") {
    guard Compactor.acquireLock() else { say("Another compaction is running."); exit(2) }
    let r = Compactor.undo(library: cliLibrary())
    Compactor.releaseLock()
    print("Restored \(r.restored). Failed \(r.failed.count).")
    for f in r.failed { print("  " + f) }
    exit(r.failed.isEmpty ? 0 : 1)
}

//   VoiceInkMeetings --encode-opus <audio file> <out.opus>   Opus 12 kbps archive copy of any audio file.
if let i = args.firstIndex(of: "--encode-opus"), i + 2 < args.count {
    let sem = DispatchSemaphore(value: 0)
    var code: Int32 = 0
    Task {
        do {
            let t = Date()
            try await OpusArchive.write(tracks: [(URL(fileURLWithPath: args[i + 1]), 0)], to: URL(fileURLWithPath: args[i + 2]))
            print(String(format: "Wrote %@ in %.1fs", args[i + 2], Date().timeIntervalSince(t)))
        } catch {
            say("Error: \(error.localizedDescription)")
            code = 1
        }
        sem.signal()
    }
    sem.wait()
    exit(code)
}

//   VoiceInkMeetings --test-opus-player <file.opus> <seek seconds> <seconds> <out.wav> [--plain]
//     Renders the in-app player's output offline (no sound) for checking.
if let i = args.firstIndex(of: "--test-opus-player"), i + 4 < args.count {
    do {
        let p = try OpusEnginePlayer(url: URL(fileURLWithPath: args[i + 1]), enhanced: !args.contains("--plain"))
        p.seek(to: Double(args[i + 2]) ?? 0)
        let samples = try p.renderOffline(seconds: Double(args[i + 3]) ?? 10)
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let f = try AVAudioFile(forWriting: URL(fileURLWithPath: args[i + 4]), settings: fmt.settings)
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count))!
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try f.write(from: buf)
        print(String(format: "duration %.3fs, rendered %d samples", p.duration, samples.count))
        exit(0)
    } catch {
        say("Error: \(error.localizedDescription)")
        exit(1)
    }
}

// Past this point only the window app is left: refuse unknown flags and
// unbundled copies (see LaunchGuard).
LaunchGuard.checkBeforeStartingApp(args)
VoiceInkMeetingsApp.main()
