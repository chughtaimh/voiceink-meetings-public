import CoreML
import FluidAudio
import Foundation
import Synchronization

/// Listens to past meetings once (FluidAudio's offline diarizer, exactly as
/// the transcription pipeline runs it) and
/// caches each meeting's voice vectors. Meeting audio is only ever read.
///
/// It never competes with a transcript: while the app records or
/// transcribes, the gate pauses it between diarizer chunks.
final class VoiceListener: @unchecked Sendable {
    /// True while the app records or transcribes.
    static let paused = Mutex(false)
    /// Set to stop a run early.
    let cancelled = Mutex(false)

    private var diarizer: OfflineDiarizerManager?
    let dir: URL
    let config: SpeakerIDConfig

    init(dir: URL = VoicePrintData.directory, config: SpeakerIDConfig) {
        self.dir = dir
        self.config = config
    }

    func release() { diarizer = nil }

    static func waitWhilePaused() {
        while paused.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.25) }
    }

    struct Progress: Sendable {
        var done: Int
        var total: Int
        var current: String
        /// People whose meetings have all been listened to.
        var peopleDone: [String]
        var secondsSoFar: Double
        var audioMinutesDone: Double
        var audioMinutesTotal: Double
    }

    /// The meeting's voices: from the cache, else by diarizing its audio.
    func voices(for s: MeetingSource) async throws -> MeetingVoices {
        if let v = VoicePrintData.loadVoices(s.meetingID, dir: dir), v.model == config.model {
            return relabel(v, s)
        }
        let t0 = Date()
        var clusters: [VoiceCluster] = []
        for job in s.audio {
            if cancelled.withLock({ $0 }) { throw CancellationError() }
            Self.waitWhilePaused()
            do {
                let r = try await diarize(job.url)
                clusters += SpeakerIDEngine.clusters(from: r, track: job.track, offset: job.offset)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A silent call track (in-room meeting) has no speech: nothing to add.
                continue
            }
        }
        var v = MeetingVoices(
            meetingID: s.meetingID, folderName: s.folderName, title: s.title, date: s.date, duration: s.duration,
            clusters: clusters, model: config.model, diarizeSeconds: Date().timeIntervalSince(t0))
        v = relabel(v, s)
        try? VoicePrintData.saveVoices(v, dir: dir)
        return v
    }

    /// Labels can change (renames, a moved folder): map clusters to the
    /// transcript as it is now.
    func relabel(_ v: MeetingVoices, _ s: MeetingSource) -> MeetingVoices {
        var v = v
        SpeakerIDEngine.mapLabels(&v.clusters, spans: s.spans, names: s.speakers, config: config)
        SpeakerIDEngine.markEcho(&v.clusters, config: config)
        v.folderName = s.folderName
        v.title = s.title
        return v
    }

    private func diarize(_ url: URL) async throws -> DiarizationResult {
        // The app's own diarizer config: speakerDatabase carries the voice vectors.
        let cfg = OfflineDiarizerConfig.default
        let manager: OfflineDiarizerManager
        if let diarizer { manager = diarizer } else {
            manager = OfflineDiarizerManager(config: cfg)
            try await manager.prepareModels()
            diarizer = manager
        }
        let progress: @Sendable (Int, Int) -> Void = { _, _ in VoiceListener.waitWhilePaused() }
        do {
            return try await manager.process(url, progressCallback: progress)
        } catch {
            // Same recovery as the pipeline: a GPU timeout leaves CoreML state
            // broken, so retry once on CPU + Neural Engine.
            if cancelled.withLock({ $0 }) { throw CancellationError() }
            diarizer = nil
            try await Task.sleep(for: .seconds(2))
            let mc = MLModelConfiguration()
            mc.computeUnits = .cpuAndNeuralEngine
            let fresh = OfflineDiarizerManager(config: cfg)
            try await fresh.prepareModels(configuration: mc)
            diarizer = fresh
            return try await fresh.process(url, progressCallback: progress)
        }
    }

    // MARK: Library

    /// Every meeting folder in the library, read for Speaker ID.
    static func sources(library: URL) -> [MeetingSource] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: library, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return dirs.compactMap { MeetingSource.load($0) }.sorted { $0.date < $1.date }
    }

    /// Meetings with audio and at least one name the user typed, ordered so
    /// that people finish one by one (fewest meetings first, the user last).
    static func namedQueue(_ sources: [MeetingSource], forgotten: Set<String>) -> [MeetingSource] {
        let named = sources.filter { !$0.audio.isEmpty && !$0.typedNames.values.filter { !forgotten.contains($0) }.isEmpty }
        var byPerson: [String: [MeetingSource]] = [:]
        for s in named { for n in Set(s.typedNames.values) where !forgotten.contains(n) { byPerson[n, default: []].append(s) } }
        var seen = Set<String>()
        var out: [MeetingSource] = []
        for (_, ms) in byPerson.sorted(by: { $0.value.count < $1.value.count || ($0.value.count == $1.value.count && $0.key < $1.key) }) {
            for m in ms where !seen.contains(m.meetingID) {
                seen.insert(m.meetingID)
                out.append(m)
            }
        }
        return out
    }

    /// Listens to `queue`, reporting progress after each meeting.
    func listen(_ queue: [MeetingSource], progress: @escaping @Sendable (Progress, MeetingVoices?) -> Void) async -> [String: MeetingVoices] {
        var out: [String: MeetingVoices] = [:]
        var remaining: [String: Int] = [:]
        for s in queue { for n in Set(s.typedNames.values) { remaining[n, default: 0] += 1 } }
        var peopleDone: [String] = []
        let totalMin = queue.reduce(0) { $0 + $1.duration } / 60
        var doneMin = 0.0
        let t0 = Date()
        for (i, s) in queue.enumerated() {
            if cancelled.withLock({ $0 }) { break }
            progress(Progress(done: i, total: queue.count, current: s.title, peopleDone: peopleDone,
                              secondsSoFar: Date().timeIntervalSince(t0), audioMinutesDone: doneMin, audioMinutesTotal: totalMin), nil)
            let v = try? await voices(for: s)
            if let v { out[s.meetingID] = v }
            doneMin += s.duration / 60
            for n in Set(s.typedNames.values) {
                remaining[n, default: 1] -= 1
                if remaining[n] == 0 { peopleDone.append(n) }
            }
            progress(Progress(done: i + 1, total: queue.count, current: s.title, peopleDone: peopleDone,
                              secondsSoFar: Date().timeIntervalSince(t0), audioMinutesDone: doneMin, audioMinutesTotal: totalMin), v)
        }
        return out
    }
}
