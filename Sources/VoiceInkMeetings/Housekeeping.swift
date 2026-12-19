import Foundation

/// Daily storage upkeep while the app is idle: separate mic/call tracks go
/// to the Trash once their keep window ends, and finished meetings still at
/// a high bitrate (e.g. new Meeting Scribe recordings) are compacted.
@MainActor
final class Housekeeping: ObservableObject {
    static let shared = Housekeeping()

    /// Progress text while compacting; nil when idle.
    @Published private(set) var status: String?
    @Published private(set) var lastResult: String?
    private var timer: Timer?

    var isBusy: Bool { status != nil }

    func start() {
        // First pass a day after this version is first launched (so it never
        // races a migration already under way), then daily, checked hourly.
        if UserDefaults.standard.object(forKey: "housekeepingLastRun") == nil {
            UserDefaults.standard.set(Date(), forKey: "housekeepingLastRun")
        }
        timer?.invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in self?.runIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            Task { @MainActor in Housekeeping.shared.runIfDue() }
        }
    }

    func runIfDue() {
        let last = UserDefaults.standard.object(forKey: "housekeepingLastRun") as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 23 * 3600 else { return }
        run(compact: UserDefaults.standard.object(forKey: "autoCompact") as? Bool ?? true)
    }

    private var appIdle: Bool {
        let s = AppState.shared
        return !s.isRecording && !s.isProcessing && Library.shared.notesInProgress.isEmpty
    }

    func run(compact: Bool) {
        guard appIdle, !isBusy else { return }
        UserDefaults.standard.set(Date(), forKey: "housekeepingLastRun")
        let library = TranscriptStore.library
        let expired = Self.expireTracks(library: library)
        // Auto-compaction starts only once the library has been compacted
        // by hand (Settings or --compact-library), after its safety copy.
        let compactOK = compact && (UserDefaults.standard.bool(forKey: "libraryCompacted") || !Compactor.manifests().isEmpty)
        // The archive tier runs on its own once the existing library has been
        // archived by hand (--archive-library) or the setting was chosen.
        let archiveOK = OpusArchive.archiveAfterDays != nil && UserDefaults.standard.bool(forKey: "archiveMigrated")
        guard compactOK || archiveOK else {
            if expired > 0 { Library.shared.reload() }
            return
        }
        compactLibrary(minAge: 24 * 3600, compact: compactOK, archive: archiveOK)
    }

    /// Compacts every eligible folder, one at a time, stopping if a
    /// recording starts. Originals go to the backup folder.
    func compactLibrary(minAge: TimeInterval = 3600, includeVideo: Bool = false, compact: Bool = true,
                        archive: Bool = OpusArchive.archiveAfterDays != nil) {
        guard !isBusy, appIdle else { return }
        guard Compactor.acquireLock() else { lastResult = "Another compaction is running."; return }
        status = "Looking for large audio files…"
        AppState.shared.refreshBusyLock()
        let library = TranscriptStore.library
        Task {
            let days = OpusArchive.archiveAfterDays
            let plan = await Task.detached { () -> Compactor.Plan in
                var p = compact ? Compactor.plan(library: library, minAge: minAge, includeVideo: includeVideo) : Compactor.Plan()
                if archive, let days {
                    // Archive what compaction leaves alone (compaction first, then archive next time).
                    let busy = Set(p.candidates.map(\.folder))
                    p.candidates += Compactor.planArchive(library: library, days: days, minAge: minAge).candidates.filter { !busy.contains($0.folder) }
                }
                return p
            }.value
            var done = 0, failed = 0
            var saved: Int64 = 0
            for (i, c) in plan.candidates.enumerated() {
                guard !AppState.shared.isRecording, !AppState.shared.isProcessing else { break }
                status = "Compacting \(i + 1) of \(plan.candidates.count): \(c.folder.lastPathComponent)"
                do {
                    let e = try await Compactor.compact(c)
                    saved += e.oldBytes - e.newBytes
                    done += 1
                } catch {
                    failed += 1
                    NSLog("Compaction skipped \(c.folder.lastPathComponent): \(error.localizedDescription)")
                }
            }
            if done > 0 { UserDefaults.standard.set(true, forKey: "libraryCompacted") }
            Compactor.releaseLock()
            lastResult = plan.candidates.isEmpty ? "Nothing to compact."
                : "Compacted \(done), saved \(Format.bytes(saved))" + (failed > 0 ? "; \(failed) left as they were" : "") + "."
            status = nil
            AppState.shared.refreshBusyLock()
            Library.shared.reload()
        }
    }

    /// Moves expired mic.caf/system.caf to the Trash and records it in
    /// transcript.json. Pinned meetings ("Keep tracks") are never touched.
    nonisolated static func expireTracks(library: URL, now: Date = Date()) -> Int {
        let retention = TrackRetention.current
        guard retention != .forever else { return 0 }
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: library, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return 0 }
        var count = 0
        for dir in dirs {
            let mic = dir.appendingPathComponent(MeetingRecorder.micFile)
            let sys = dir.appendingPathComponent(MeetingRecorder.systemFile)
            guard fm.fileExists(atPath: mic.path) || fm.fileExists(atPath: sys.path),
                  let j = Library.loadJSON(dir), (j["app"] as? String) == "VoiceInk Meetings", (j["status"] as? String) == "done",
                  let tracks = (j["engine"] as? [String: Any])?["tracks"] as? [String: Any],
                  (tracks["keep_tracks"] as? Bool) != true
            else { continue }
            let created = Library.parseDate(j["created_at"] as? String) ?? now
            let until = Library.parseDate(tracks["keep_until"] as? String) ?? created.addingTimeInterval(30 * 86400)
            guard retention == .none || now > until else { continue }
            guard fm.fileExists(atPath: dir.appendingPathComponent("audio.m4a").path)
                    || fm.fileExists(atPath: dir.appendingPathComponent(OpusArchive.fileName).path) else { continue }  // never the only copy
            for url in [mic, sys] where fm.fileExists(atPath: url.path) {
                try? fm.trashItem(at: url, resultingItemURL: nil)
            }
            try? Compactor.updateTracks(in: dir) {
                $0["mic"] = NSNull()
                $0["system"] = NSNull()
                $0["tracks_removed_at"] = Compactor.iso(now)
            }
            count += 1
        }
        return count
    }

    /// The per-meeting "Keep tracks" pin.
    nonisolated static func setKeepTracks(_ keep: Bool, folder: URL) throws {
        try Compactor.updateTracks(in: folder) { $0["keep_tracks"] = keep }
    }

    nonisolated static func hasTracks(_ folder: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: folder.appendingPathComponent(MeetingRecorder.micFile).path)
            || fm.fileExists(atPath: folder.appendingPathComponent(MeetingRecorder.systemFile).path)
    }
}
