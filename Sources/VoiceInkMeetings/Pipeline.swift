import AVFoundation
import CoreML
import FluidAudio
import Foundation
import Synchronization

/// One recognised word on the meeting timeline.
struct Word {
    var text: String
    var start: Double
    var end: Double
    /// "me" for the mic track, otherwise the diarizer's cluster id on the system track.
    var speaker: String
    var echo = false
}

struct Turn {
    var speaker: String  // letter label, as Meeting Scribe uses ("A", "B", ...)
    var start: Double
    var end: Double
    var text: String
}

struct PipelineResult {
    var turns: [Turn]
    var words: [Word]
    var speakers: [(label: String, name: String)]
    /// Internal speaker id ("me", diarizer cluster id) -> letter label.
    var labelFor: [String: String]
    var duration: Double
    var echoWordsRemoved: Int
    var systemSpeakerCount: Int
    /// How the mic track was split: one entry per diarizer cluster.
    var micClusters: [MicCluster]
    var timings: [String: Double]
    /// Turns before VoiceInk's dictionary was applied (only when it changed something).
    var rawTurns: [Turn]? = nil
    /// VoiceInk dictionary entries read, and replacements made.
    var dictionary: (entries: Int, replacements: Int)? = nil
    /// Speaker ID: each diarizer cluster's voice vector (from speakerDatabase,
    /// already computed) and the transcript label it became.
    var voiceClusters: [VoiceCluster] = []
    /// "Me" was picked by the user's voice print rather than by loudness.
    var meByVoice = false
    /// Meeting-timeline spans where the mic only carries the call coming back
    /// off the speakers (the echo filter's verdict); the mix turns the mic
    /// down there.
    var echoSpans: [ClosedRange<Double>] = []
}

struct MicCluster {
    var id: String
    var words: Int
    var levelDb: Double
    var isMe: Bool
    /// Cosine to the user's voice print, when Speaker ID has one.
    var meScore: Double? = nil
}

enum PipelineError: LocalizedError {
    case noAudio
    var errorDescription: String? { "The recording has no usable audio." }
}

/// Transcribes both tracks with Parakeet V3, diarizes the system track, and
/// merges everything into speaker turns. Runs fully on this Mac.
final class Pipeline {
    static let micSpeaker = "me"
    /// Parakeet Ultra by default; `--asr v3` on the command line for comparisons.
    nonisolated(unsafe) static var preferredVersion: AsrModelVersion = .ultra
    static let loadedVersionName = Mutex("parakeet-ultra")
    static let roomPrefix = "room:"
    private var diarizer: OfflineDiarizerManager?
    nonisolated(unsafe) private static var simulatedFailure = false

    func run(folder: URL, info: RecordingInfo, progress: @escaping (String) -> Void) async throws -> PipelineResult {
        var timings: [String: Double] = [:]
        let micURL = folder.appendingPathComponent(MeetingRecorder.micFile)
        let sysURL = MeetingRecorder.systemTrack(in: folder)
        let micDur = Self.duration(of: micURL)
        let sysDur = Self.duration(of: sysURL)
        let duration = max(micDur + info.micOffset, sysDur + info.systemOffset)
        guard duration > 0.5 else { throw PipelineError.noAudio }

        progress("Loading speech model…")
        var t = Date()
        let asr = try await loadASR()
        timings["asr_load_s"] = Date().timeIntervalSince(t)

        var micWords: [Word] = []
        if micDur > 1 {
            progress("Transcribing your microphone…")
            t = Date()
            micWords = try await transcribe(micURL, asr: asr, offset: info.micOffset, speaker: Self.micSpeaker)
            timings["asr_mic_s"] = Date().timeIntervalSince(t)
        }

        var sysWords: [Word] = []
        var clusterCount = 0
        var sysVoices: [VoiceCluster] = []
        var micVoices: [VoiceCluster] = []
        let speakerID = SpeakerIDEngine.snapshot
        if sysDur > 1, Self.hasSignal(sysURL) {
            progress("Transcribing call audio…")
            t = Date()
            sysWords = try await transcribe(sysURL, asr: asr, offset: info.systemOffset, speaker: "?")
            timings["asr_system_s"] = Date().timeIntervalSince(t)

            if !sysWords.isEmpty {
                progress("Separating speakers…")
                t = Date()
                // A near-silent call track can hold a few recognised words but
                // no speech the diarizer accepts: one call speaker, not a failure.
                let (segments, voices) = try await diarizeAllowingSilence(sysURL, offset: info.systemOffset, track: "system") ?? ([], [])
                sysVoices = voices
                timings["diarize_s"] = Date().timeIntervalSince(t)
                Self.assignSpeakers(&sysWords, segments: segments)
                clusterCount = Set(sysWords.map(\.speaker)).count
            }
        }

        let echoRemoved = Self.markEcho(&micWords, against: sysWords)
        if let dump = ProcessInfo.processInfo.environment["VIM_DUMP_WORDS"] {
            // Debugging aid: every word from both tracks with its echo verdict.
            let lines = micWords.map { String(format: "mic %.2f %.2f %@ %@", $0.start, $0.end, $0.echo ? "ECHO" : "keep", $0.text) }
                + sysWords.map { String(format: "sys %.2f %.2f %@ %@", $0.start, $0.end, $0.speaker, $0.text) }
            try? lines.joined(separator: "\n").write(toFile: dump, atomically: true, encoding: .utf8)
        }
        let echoSpans = Mix.spans(
            duck: micWords.filter(\.echo).map { ($0.start, $0.end) },
            keep: micWords.filter { !$0.echo }.map { ($0.start, $0.end) })
        micWords.removeAll { $0.echo }

        // In-person meetings: everyone in the room is on the mic track.
        // Diarize it too; the loudest voice (closest to the mic) is "Me".
        var micClusters: [MicCluster] = []
        var meByVoice = false
        if micWords.count >= 30 {
            progress("Separating people in the room…")
            t = Date()
        }
        // No speech the diarizer accepts on the mic: no room split, everything stays "Me".
        if micWords.count >= 30, let (segments, voices) = try await diarizeAllowingSilence(micURL, offset: info.micOffset, track: "mic") {
            micVoices = voices
            timings["diarize_mic_s"] = Date().timeIntervalSince(t)
            Self.assignSpeakers(&micWords, segments: segments)
            let envelope = Self.levelEnvelope(of: micURL)
            // Speaker ID: when the user's voice print is ready, "Me" is the
            // cluster that sounds like them; otherwise the loudest, as before.
            let voiceMe = SpeakerIDEngine.micClustersThatAreMe(micVoices, in: speakerID)
            micClusters = Self.chooseMe(&micWords, envelope: envelope, offset: info.micOffset, voiceMe: voiceMe.ids)
            for i in micClusters.indices { micClusters[i].meScore = voiceMe.scores[micClusters[i].id].map(Double.init) }
            meByVoice = !voiceMe.ids.isEmpty
        }

        let words = (micWords + sysWords).sorted { $0.start < $1.start }
        let (raw, speakers, labelFor) = Self.buildTurns(micWords: micWords, sysWords: sysWords)

        // Each voice cluster's transcript label (no model run: bookkeeping only).
        let meIDs = Set(micClusters.filter(\.isMe).map(\.id))
        var voiceClusters = sysVoices.map { c -> VoiceCluster in
            var c = c
            c.label = labelFor[c.id]
            return c
        }
        for var c in micVoices {
            c.label = labelFor[meIDs.contains(c.id) || micClusters.isEmpty ? Self.micSpeaker : Self.roomPrefix + c.id]
            voiceClusters.append(c)
        }
        SpeakerIDEngine.markEcho(&voiceClusters, config: speakerID.config)

        // VoiceInk's dictionary (names, companies, jargon), read live from VoiceInk.
        var turns = raw
        var dictionary: (entries: Int, replacements: Int)?
        if VoiceInkDictionary.isEnabled, let dict = VoiceInkDictionary.load() {
            var total = 0
            for i in turns.indices {
                let (text, n) = dict.apply(to: turns[i].text)
                turns[i].text = text
                total += n
            }
            dictionary = (dict.entryCount, total)
        }
        return PipelineResult(
            turns: turns, words: words, speakers: speakers, labelFor: labelFor, duration: duration,
            echoWordsRemoved: echoRemoved, systemSpeakerCount: clusterCount, micClusters: micClusters,
            timings: timings, rawTurns: (dictionary?.replacements ?? 0) > 0 ? raw : nil, dictionary: dictionary,
            voiceClusters: voiceClusters, meByVoice: meByVoice, echoSpans: echoSpans)
    }

    // MARK: - Models

    private var asrLoad: Task<AsrManager, Error>?
    private let asrLock = NSLock()

    /// Loads Parakeet in the background (called when a recording starts, so
    /// the ~30 s model load is done by the time the meeting ends).
    func prewarm() { _ = asrTask() }

    private func loadASR() async throws -> AsrManager {
        do { return try await asrTask().value } catch {
            asrLock.withLock { asrLoad = nil }
            throw error
        }
    }

    private func asrTask() -> Task<AsrManager, Error> {
        asrLock.lock()
        defer { asrLock.unlock() }
        if let asrLoad { return asrLoad }
        let preferred = Self.preferredVersion
        let task = Task<AsrManager, Error> {
            // Shares VoiceInk's downloads in ~/Library/Application Support/FluidAudio/Models.
            // Parakeet Ultra (V3 post-trained by Moondream) is what VoiceInk's
            // Enhancement mode uses; fall back to plain V3 if only that is on disk.
            var version = preferred
            if !AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: version), version: version),
               version == .ultra, AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3), version: .v3) {
                version = .v3
            }
            let dir = AsrModels.defaultCacheDirectory(for: version)
            let models: AsrModels
            if AsrModels.modelsExist(at: dir, version: version) {
                models = try await AsrModels.load(from: dir, version: version, encoderPrecision: .int8)
            } else {
                models = try await AsrModels.downloadAndLoad(version: version, encoderPrecision: .int8)
            }
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            Pipeline.loadedVersionName.withLock { $0 = version == .ultra ? "parakeet-ultra" : "parakeet-tdt-0.6b-v3" }
            return manager
        }
        asrLoad = task
        return task
    }

    private func transcribe(_ url: URL, asr: AsrManager, offset: Double, speaker: String) async throws -> [Word] {
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(url, decoderState: &state)
        return buildWordTimings(from: result.tokenTimings ?? []).map {
            Word(text: $0.word, start: $0.startTime + offset, end: $0.endTime + offset, speaker: speaker)
        }
    }

    /// diarize(), but a track with no speech the diarizer accepts gives nil
    /// instead of failing the whole meeting.
    private func diarizeAllowingSilence(_ url: URL, offset: Double, track: String) async throws
        -> ([(speaker: String, start: Double, end: Double)], [VoiceCluster])? {
        do {
            return try await diarize(url, offset: offset, track: track)
        } catch OfflineDiarizationError.noSpeechDetected {
            return nil
        }
    }

    private func diarize(_ url: URL, offset: Double, track: String) async throws -> ([(speaker: String, start: Double, end: Double)], [VoiceCluster]) {
        let manager: OfflineDiarizerManager
        if let diarizer { manager = diarizer } else {
            manager = OfflineDiarizerManager(config: .default)
            try await manager.prepareModels()  // downloads once to FluidAudio/Models, then cached
            diarizer = manager
        }
        let result: DiarizationResult
        do {
            // VIM_TEST_DIARIZE_NOSPEECH=1 simulates a track the diarizer finds silent.
            if ProcessInfo.processInfo.environment["VIM_TEST_DIARIZE_NOSPEECH"] == "1" { throw OfflineDiarizationError.noSpeechDetected }
            // VIM_TEST_DIARIZE_FAIL=1 simulates the GPU timeout once (tests the retry).
            if ProcessInfo.processInfo.environment["VIM_TEST_DIARIZE_FAIL"] == "1", !Self.simulatedFailure {
                Self.simulatedFailure = true
                throw PipelineError.noAudio
            }
            result = try await manager.process(url)
        } catch OfflineDiarizationError.noSpeechDetected {
            // Not a GPU problem: retrying on fresh models would only fail the same way.
            throw OfflineDiarizationError.noSpeechDetected
        } catch {
            // The segmentation model can time out on a busy GPU
            // (kIOGPUCommandBufferCallbackErrorTimeout), which leaves its
            // CoreML state broken. Retry once with freshly loaded models
            // that stay off the GPU (CPU and Neural Engine).
            diarizer = nil
            try await Task.sleep(for: .seconds(2))
            let config = MLModelConfiguration()
            config.computeUnits = .cpuAndNeuralEngine
            let fresh = OfflineDiarizerManager(config: .default)
            try await fresh.prepareModels(configuration: config)
            result = try await fresh.process(url)
        }
        let segments = result.segments.map {
            (speaker: $0.speakerId, start: Double($0.startTimeSeconds) + offset, end: Double($0.endTimeSeconds) + offset)
        }
        // Speaker ID reuses the voice vectors the diarizer already computed (speakerDatabase): no extra work.
        return (segments, SpeakerIDEngine.clusters(from: result, track: track, offset: offset))
    }

    // MARK: - Alignment

    /// Each word gets the speaker whose segment overlaps it most; words in
    /// gaps get the nearest segment (within 2 s) or the previous word's speaker.
    static func assignSpeakers(_ words: inout [Word], segments: [(speaker: String, start: Double, end: Double)]) {
        guard !segments.isEmpty else {
            for i in words.indices { words[i].speaker = "S1" }
            return
        }
        let segs = segments.sorted { $0.start < $1.start }
        var previous = segs[0].speaker
        for i in words.indices {
            let w = words[i]
            let wEnd = max(w.end, w.start + 0.05)
            var best: String?
            var bestOverlap = 0.0
            var nearest: String?
            var nearestDist = Double.infinity
            for s in segs {
                if s.start > wEnd + 2 { break }
                let overlap = min(wEnd, s.end) - max(w.start, s.start)
                if overlap > bestOverlap { bestOverlap = overlap; best = s.speaker }
                let mid = (w.start + wEnd) / 2
                let dist = mid < s.start ? s.start - mid : (mid > s.end ? mid - s.end : 0)
                if dist < nearestDist { nearestDist = dist; nearest = s.speaker }
            }
            let chosen = best ?? (nearestDist <= 2 ? nearest : nil) ?? previous
            words[i].speaker = chosen
            previous = chosen
        }
    }

    /// When the call plays through speakers, the mic hears the other side
    /// too. Mic words that repeat a system-track word at about the same time
    /// are echo. Echo the recognizer heard slightly differently is caught by
    /// its neighbours: a mic word is echo when most mic words around it are.
    /// Only while the call track has speech, though: a mic word with nothing
    /// playing from the call is the room talking, never echo. (Judging whole
    /// unbroken stretches instead dropped people who answered without a pause
    /// before or after an echoed turn.)
    static func markEcho(_ mic: inout [Word], against system: [Word]) -> Int {
        guard !mic.isEmpty, !system.isEmpty else { return 0 }
        let sys = system.map { (key: normalize($0.text), start: $0.start, end: $0.end) }
        var isEcho = [Bool](repeating: false, count: mic.count)
        var lags: [Double] = []
        var j = 0
        for i in mic.indices {
            while j < sys.count, sys[j].start < mic[i].start - 1.5 { j += 1 }
            let key = normalize(mic[i].text)
            guard !key.isEmpty else { continue }
            var k = j
            while k < sys.count, sys[k].start <= mic[i].start + 1.5 {
                if sys[k].key == key {
                    isEcho[i] = true
                    if key.count >= 4 { lags.append(mic[i].start - sys[k].start) }
                    break
                }
                k += 1
            }
        }
        // The echo reaches the mic a fixed delay after the call track has it
        // (speaker and room latency; 0.7-1.0 s on MacBook speakers). Measure it
        // per meeting, then treat a mic word as overlapping the call only when
        // call speech falls in that delayed window, so the last words someone
        // says right before the other side starts talking are not swept up.
        lags.sort()
        let lag = lags.count >= 20 ? lags[lags.count / 2] : 0
        var callActive = [Bool](repeating: false, count: mic.count)
        j = 0
        for i in mic.indices {
            let lo = mic[i].start - lag - 0.5, hi = mic[i].end - lag + 0.3
            while j < sys.count, sys[j].end < lo { j += 1 }
            var k = j
            while k < sys.count, sys[k].start <= hi {
                if sys[k].end >= lo { callActive[i] = true; break }
                k += 1
            }
        }
        // Neighbourhood vote: mic words within 4 s on either side that also
        // fall while the call is talking.
        var removed = 0
        var lo = 0, hi = 0, echoes = 0, voters = 0
        var drop = [Bool](repeating: false, count: mic.count)
        for i in mic.indices {
            while hi < mic.count, mic[hi].start <= mic[i].start + 4 {
                if callActive[hi] { voters += 1; if isEcho[hi] { echoes += 1 } }
                hi += 1
            }
            while lo < i, mic[lo].start < mic[i].start - 4 {
                if callActive[lo] { voters -= 1; if isEcho[lo] { echoes -= 1 } }
                lo += 1
            }
            guard callActive[i] else { continue }
            if isEcho[i] || (voters > 0 && Double(echoes) / Double(voters) >= 0.5) { drop[i] = true }
        }
        // A stretch of mic speech (no pause over 1 s) in which not one word
        // matches the call is the room talking, never echo: keep it whole.
        var runStart = 0
        for i in 1...mic.count where i == mic.count || mic[i].start - mic[i - 1].end > 1.0 {
            if !isEcho[runStart..<i].contains(true) {
                for x in runStart..<i { drop[x] = false }
            }
            runStart = i
        }
        for i in mic.indices where drop[i] { mic[i].echo = true; removed += 1 }
        return removed
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    // MARK: - Turns

    /// Builds speech runs per speaker first, then orders runs by time, so
    /// crosstalk doesn't shred both people's words into alternating fragments.
    static func buildTurns(micWords: [Word], sysWords: [Word]) -> ([Turn], [(label: String, name: String)], [String: String]) {
        struct Run { var speaker: String; var words: [Word] }
        var runs: [Run] = []
        for stream in [micWords, sysWords] {
            var current: Run?
            for w in stream.sorted(by: { $0.start < $1.start }) {
                if var c = current, c.speaker == w.speaker, let last = c.words.last, w.start - last.end <= 1.5 {
                    c.words.append(w)
                    current = c
                } else {
                    if let c = current { runs.append(c) }
                    current = Run(speaker: w.speaker, words: [w])
                }
            }
            if let c = current { runs.append(c) }
        }
        runs.sort { $0.words[0].start < $1.words[0].start }

        // Merge neighbouring runs of the same speaker; split very long turns
        // at a sentence end so the transcript stays readable.
        var merged: [Run] = []
        for r in runs {
            if var last = merged.last, last.speaker == r.speaker,
               r.words[0].start - (last.words.last?.end ?? 0) <= 3.0 {
                last.words += r.words
                merged[merged.count - 1] = last
            } else {
                merged.append(r)
            }
        }
        var pieces: [Run] = []
        for r in merged {
            var chunk: [Word] = []
            for w in r.words {
                chunk.append(w)
                if let first = chunk.first, w.end - first.start > 60,
                   let ch = w.text.last, ".?!".contains(ch) {
                    pieces.append(Run(speaker: r.speaker, words: chunk))
                    chunk = []
                }
            }
            if !chunk.isEmpty { pieces.append(Run(speaker: r.speaker, words: chunk)) }
        }
        // Splitting a long run can leave its later pieces ahead of another
        // speaker's interjection; restore strict time order.
        pieces.sort { $0.words[0].start < $1.words[0].start }

        // Letters in order of first appearance; the mic is always "Me".
        var labelFor: [String: String] = [:]
        var speakers: [(label: String, name: String)] = []
        var systemCount = 0
        var roomCount = 0
        for p in pieces where labelFor[p.speaker] == nil {
            let label = letter(speakers.count)
            labelFor[p.speaker] = label
            if p.speaker == micSpeaker {
                speakers.append((label, "Me"))
            } else if p.speaker.hasPrefix(roomPrefix) {
                roomCount += 1
                speakers.append((label, "Room \(roomCount)"))
            } else {
                systemCount += 1
                speakers.append((label, "Speaker \(systemCount)"))
            }
        }
        let turns = pieces.map { p in
            Turn(
                speaker: labelFor[p.speaker]!, start: p.words[0].start, end: p.words.last!.end,
                text: p.words.map(\.text).joined(separator: " "))
        }
        return (turns, speakers, labelFor)
    }

    static func letter(_ i: Int) -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return i < 26 ? String(letters[i]) : "S\(i + 1)"
    }

    // MARK: - Room speakers

    /// Level of the mic track in dBFS, one value per 100 ms of file time.
    static func levelEnvelope(of url: URL) -> [Float] {
        guard let f = try? AVAudioFile(forReading: url) else { return [] }
        let hop = AVAudioFrameCount(max(1, f.processingFormat.sampleRate / 10))
        guard let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: hop) else { return [] }
        var env: [Float] = []
        while (try? f.read(into: buf, frameCount: hop)) != nil, buf.frameLength > 0, let d = buf.floatChannelData {
            var sum: Float = 0
            let n = Int(buf.frameLength)
            for i in 0..<n { sum += d[0][i] * d[0][i] }
            env.append(10 * log10(max(sum / Float(n), 1e-10)))
        }
        return env
    }

    /// Picks which mic cluster is the user: the loudest one (median level of
    /// its words) among clusters holding at least 15% of the mic words. Tiny
    /// clusters (<5% and <25 words) are usually the same voice split off, so
    /// they fold into "Me". Everyone else becomes "room:<id>".
    static func chooseMe(_ words: inout [Word], envelope: [Float], offset: Double, voiceMe: Set<String> = []) -> [MicCluster] {
        var levels: [String: [Float]] = [:]
        var counts: [String: Int] = [:]
        for w in words {
            counts[w.speaker, default: 0] += 1
            let a = max(0, Int(((w.start - offset) * 10).rounded(.down)))
            let b = min(envelope.count, Int(((w.end - offset) * 10).rounded(.up)))
            if a < b { levels[w.speaker, default: []] += envelope[a..<b] }
        }
        let total = max(1, words.count)
        func median(_ v: [Float]) -> Double {
            guard !v.isEmpty else { return -100 }
            return Double(v.sorted()[v.count / 2])
        }
        var clusters = counts.map { id, n in MicCluster(id: id, words: n, levelDb: median(levels[id] ?? []), isMe: false) }
        clusters.sort { $0.words > $1.words }
        let candidates = clusters.filter { Double($0.words) / Double(total) >= 0.15 }
        let me = (candidates.isEmpty ? clusters : candidates).max { $0.levelDb < $1.levelDb }?.id
        var isMe = Set<String>()
        for c in clusters where (voiceMe.isEmpty ? c.id == me : voiceMe.contains(c.id))
            || (Double(c.words) / Double(total) < 0.05 && c.words < 25) {
            isMe.insert(c.id)
        }
        for i in clusters.indices { clusters[i].isMe = isMe.contains(clusters[i].id) }
        for i in words.indices {
            words[i].speaker = isMe.contains(words[i].speaker) ? micSpeaker : roomPrefix + words[i].speaker
        }
        return clusters
    }

    // MARK: - Audio helpers

    static func duration(of url: URL) -> Double {
        guard let f = try? AVAudioFile(forReading: url), f.processingFormat.sampleRate > 0 else { return 0 }
        return Double(f.length) / f.processingFormat.sampleRate
    }

    /// False when the system track is pure digital silence (nothing played,
    /// or the System Audio Recording permission was denied).
    static func hasSignal(_ url: URL) -> Bool {
        guard let f = try? AVAudioFile(forReading: url),
              let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 48_000)
        else { return false }
        while (try? f.read(into: buf)) != nil, buf.frameLength > 0 {
            guard let data = buf.floatChannelData else { return true }
            for c in 0..<Int(buf.format.channelCount) {
                for i in 0..<Int(buf.frameLength) where abs(data[c][i]) > 1e-4 { return true }
            }
        }
        return false
    }

    /// The two tracks as the mix plays them: each at its offset, with the mic
    /// turned down where it only carries the call's echo (`duckMic`).
    static func mixTracks(folder: URL, info: RecordingInfo, duckMic: [ClosedRange<Double>] = []) -> [MixTrack] {
        [
            MixTrack(url: folder.appendingPathComponent(MeetingRecorder.micFile), offset: info.micOffset, duck: duckMic),
            MixTrack(url: MeetingRecorder.systemTrack(in: folder), offset: info.systemOffset),
        ].filter { duration(of: $0.url) > 0.1 }
    }

    /// Mixes both tracks into audio.m4a (the single file Meeting Scribe's
    /// library plays), as mono HE-AAC (Settings › Storage).
    static func exportMix(folder: URL, info: RecordingInfo, duckMic: [ClosedRange<Double>] = [], to output: URL) async throws {
        let tracks = mixTracks(folder: folder, info: info, duckMic: duckMic)
        guard !tracks.isEmpty else { throw PipelineError.noAudio }
        try await AudioStore.writeSpeechM4A(mix: tracks, to: output)
    }
}
