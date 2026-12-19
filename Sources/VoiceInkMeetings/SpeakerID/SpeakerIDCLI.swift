import Foundation

// Command-line Speaker ID tools (no UI). They read the meetings library and
// never write to it; results go to the Speaker ID folder, which
// VIM_SPEAKER_ID_DIR can point somewhere else for a dry run.
//
//   VoiceInkMeetings --speaker-id-build [--library DIR] [--limit N]
//       Listens to every meeting with names you typed, builds voice prints,
//       runs the "next meeting" test and prints who is ready.
//   VoiceInkMeetings --speaker-id-report
//       Prints the test results of the current store.
//   VoiceInkMeetings --speaker-id-tag <meeting folder>
//       Shows what Speaker ID would decide for one meeting (nothing is written).
//   VoiceInkMeetings --speaker-id-scan [--library DIR] [--limit N]
//       Suggestions for meetings that still have generic names, as a report.
enum SpeakerIDCLI {
    static func runIfRequested(_ args: [String]) {
        if args.contains("--speaker-id-selftest") { exit(SpeakerIDSelfTest.run()) }
        let cmds = ["--speaker-id-build", "--speaker-id-report", "--speaker-id-tag", "--speaker-id-scan"]
        guard let cmd = args.first(where: { cmds.contains($0) }) else { return }
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        let library = value("--library").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? TranscriptStore.library
        let limit = value("--limit").flatMap(Int.init)
        let dir = VoicePrintData.directory
        let config = SpeakerIDConfig.load(from: dir)
        // The app's busy lock (recording, transcribing): pause while it exists.
        let lockWatch = Thread {
            while true {
                let busy = FileManager.default.fileExists(atPath: AppState.lockURL.path)
                VoiceListener.paused.withLock { $0 = busy }
                Thread.sleep(forTimeInterval: 2)
            }
        }
        lockWatch.start()
        let sem = DispatchSemaphore(value: 0)
        var code: Int32 = 0
        Task.detached {
            switch cmd {
            case "--speaker-id-build": await build(library: library, dir: dir, config: config, limit: limit)
            case "--speaker-id-report": report(VoicePrintData.load(dir), config: config)
            case "--speaker-id-tag":
                if let f = value("--speaker-id-tag") { await tag(URL(fileURLWithPath: f, isDirectory: true), dir: dir, config: config) } else { code = 2 }
            case "--speaker-id-scan": await scan(library: library, dir: dir, config: config, limit: limit)
            default: break
            }
            sem.signal()
        }
        sem.wait()
        exit(code)
    }

    /// For `--process`: the matcher reads the saved voice prints, as the app does.
    static func primeSnapshot() {
        let dir = VoicePrintData.directory
        let snap = VoicePrintData.load(dir).snapshot(
            config: SpeakerIDConfig.load(from: dir), policy: SpeakerIDSettings.policy, enabled: SpeakerIDSettings.enabled)
        SpeakerIDEngine.current.withLock { $0 = snap }
    }

    static func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

    static func build(library: URL, dir: URL, config: SpeakerIDConfig, limit: Int?) async {
        var data = VoicePrintData.load(dir)
        let sources = VoiceListener.sources(library: library)
        var queue = VoiceListener.namedQueue(sources, forgotten: data.forgottenNames)
        if let limit { queue = Array(queue.prefix(limit)) }
        log("Library: \(sources.count) meetings; \(queue.count) with audio and typed names (\(Int(queue.reduce(0) { $0 + $1.duration } / 60)) min).")
        let listener = VoiceListener(dir: dir, config: config)
        let t0 = Date()
        let voices = await listener.listen(queue) { p, v in
            if let v {
                log(String(format: "[%d/%d] %@  %d clusters  %.0fs  (%.0f of %.0f min, %.0fs so far)", p.done, p.total, String(v.title.prefix(50)),
                           v.clusters.count, v.diarizeSeconds ?? 0, p.audioMinutesDone, p.audioMinutesTotal, p.secondsSoFar))
            }
        }
        listener.release()
        let groups = DuplicateGroups.assign(sources)
        data.rebuild(sources: queue, voices: voices, groups: groups, config: config)
        data.buildSeconds = Date().timeIntervalSince(t0)
        data.meetingsListened = voices.count
        do { try data.save(dir) } catch { log("Could not save: \(error)") }
        report(data, config: config)
    }

    static func report(_ data: VoicePrintData, config: SpeakerIDConfig) {
        let snap = data.snapshot(config: config, policy: .anyoneReady, enabled: true)
        print("Speaker ID test (\(config.model); tau \(config.tau), delta \(config.delta); ready = perfect record over >= \(config.readyMeetings) meetings)")
        if let b = data.buildSeconds { print(String(format: "Built in %.0f s from %d meetings.", b, data.meetingsListened)) }
        print("Impostor clusters (people not enrolled yet): \(data.impostorTrials), wrongly named: \(data.impostorFalseAccepts)")
        print(String(format: "Calibration: P = 1/(1+exp(-(%.2f + %.2f*score + %.2f*lead))) from %d trials", data.calibration.w0, data.calibration.wScore, data.calibration.wMargin, data.calibration.trials))
        print("person\tmeetings\tminutes\treadiness\tstreak\tright mtgs\twrong\tauto right\tauto wrong\tsuggest right\tsuggest wrong\ttop-1\ttested\texcluded")
        let rows = data.people.sorted { data.meetingCount($0.id) > data.meetingCount($1.id) }
        for p in rows {
            let s = data.stats[p.id] ?? PersonStats()
            let excluded = data.prototypes.filter { $0.personID == p.id && $0.excluded }.count
            print("\(p.name)\(p.isMe ? " (me)" : "")\t\(data.meetingCount(p.id))\t\(Int(data.seconds(p.id) / 60))\t\(snap.readiness[p.id]?.rawValue ?? "-")\t\(s.streak)\t\(s.rightMeetings)\t\(s.wrongTags)\t\(s.autoRight)\t\(s.autoWrong)\t\(s.suggestRight)\t\(s.suggestWrong)\t\(s.topRight)\t\(s.tested)\t\(excluded)")
        }
        let flagged = data.prototypes.filter { ($0.excludeReason ?? "").hasPrefix("Probably") }
        if !flagged.isEmpty {
            print("\nProbable wrong labels (left out of voice prints, queued for review):")
            for f in flagged { print("  \(data.person(f.personID)?.name ?? "?") · \(f.meetingTitle) · label \(f.label) · \(f.excludeReason ?? "")") }
        }
    }

    static func tag(_ folder: URL, dir: URL, config: SpeakerIDConfig) async {
        let data = VoicePrintData.load(dir)
        guard let s = MeetingSource.load(folder) else { log("No transcript.json in \(folder.path)"); return }
        let listener = VoiceListener(dir: dir, config: config)
        guard let v = try? await listener.voices(for: s) else { log("Could not listen to \(s.title)"); return }
        let snap = data.snapshot(config: config, policy: SpeakerIDSettings.policy, enabled: true)
        let ds = SpeakerIDEngine.decide(clusters: v.clusters, names: s.speakers, meetingID: s.meetingID, in: snap,
                                         allowAuto: false, meLabel: s.meLabel, meByVoice: false, protectedLabels: Set(s.typedNames.keys))
        print("\(s.title): \(v.clusters.count) clusters")
        for c in v.clusters {
            let m = SpeakerIDEngine.best(c.vector, in: snap)
            print(String(format: "  %@ %@ label %@ %4.0fs%@  best %@ %.2f lead %.2f", c.track, c.id, c.label ?? "-", c.speechS, c.echo ? " ECHO" : "",
                         m.flatMap { snap.people[$0.personID]?.name } ?? "-", m?.score ?? 0, m?.margin ?? 0))
        }
        for d in ds { print("  \(d.label) \(d.original) -> \(d.kind.rawValue) \(d.personName ?? "") \(String(format: "%.2f p%.3f", d.score, d.p))") }
    }

    static func scan(library: URL, dir: URL, config: SpeakerIDConfig, limit: Int?) async {
        let data = VoicePrintData.load(dir)
        let snap = data.snapshot(config: config, policy: .approved, enabled: true)
        var queue = VoiceListener.sources(library: library).filter { !$0.audio.isEmpty && !$0.genericLabels.isEmpty }
        if let limit { queue = Array(queue.suffix(limit)) }
        log("Scanning \(queue.count) meetings with generic names.")
        let listener = VoiceListener(dir: dir, config: config)
        var n = 0
        for s in queue {
            guard let v = try? await listener.voices(for: s) else { continue }
            let ds = SpeakerIDEngine.decide(clusters: v.clusters, names: s.speakers, meetingID: s.meetingID, in: snap,
                                             allowAuto: false, meLabel: s.meLabel, meByVoice: false, protectedLabels: Set(s.typedNames.keys))
            for d in ds where d.kind == .suggested {
                n += 1
                print(String(format: "%@\t%@\t%@\t%@\t%.2f\t%.3f", s.folderName, d.label, d.original, d.personName ?? "", d.score, d.p))
            }
        }
        log("\(n) suggestions.")
    }
}
