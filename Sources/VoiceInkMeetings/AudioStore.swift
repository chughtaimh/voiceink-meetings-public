import AVFoundation
import CryptoKit
import Foundation

/// How playback audio is stored. Measured in docs/STORAGE_RESEARCH.md:
/// HE-AAC 32 kbps mono re-transcribes as well as the 247 kbps originals.
enum AudioQuality: String, CaseIterable, Identifiable {
    case standard, compact, high
    var id: String { rawValue }

    static var current: AudioQuality {
        AudioQuality(rawValue: UserDefaults.standard.string(forKey: "audioQuality") ?? "") ?? .standard
    }

    var title: String {
        switch self {
        case .standard: return "Standard"
        case .compact: return "Compact"
        case .high: return "High"
        }
    }

    var detail: String {
        switch self {
        case .standard: return "HE-AAC 32 kbps, about 15 MB an hour"
        case .compact: return "HE-AAC 24 kbps, about 11 MB an hour"
        case .high: return "AAC 64 kbps, about 29 MB an hour"
        }
    }

    var settings: [String: Any] {
        switch self {
        case .standard: return AudioStore.settings(format: kAudioFormatMPEG4AAC_HE, bitrate: 32_000)
        case .compact: return AudioStore.settings(format: kAudioFormatMPEG4AAC_HE, bitrate: 24_000)
        case .high: return AudioStore.settings(format: kAudioFormatMPEG4AAC, bitrate: 64_000)
        }
    }
}

/// How long the separate mic and call tracks of a recording are kept.
enum TrackRetention: String, CaseIterable, Identifiable {
    case days30, forever, none
    var id: String { rawValue }

    static var current: TrackRetention {
        TrackRetention(rawValue: UserDefaults.standard.string(forKey: "trackRetention") ?? "") ?? .days30
    }

    var title: String {
        switch self {
        case .days30: return "30 days"
        case .forever: return "Forever"
        case .none: return "Don't keep"
        }
    }
}

enum AudioStoreError: LocalizedError {
    case noAudio, writer(String), verify(String)
    var errorDescription: String? {
        switch self {
        case .noAudio: return "No audio to write."
        case .writer(let why): return "Couldn't write the audio: \(why)"
        case .verify(let why): return "Check failed: \(why)"
        }
    }
}

enum AudioStore {
    static func settings(format: AudioFormatID, bitrate: Int) -> [String: Any] {
        [AVFormatIDKey: format, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: bitrate]
    }

    /// Mixes the tracks (each placed at its offset) to one mono speech file.
    /// Writes to a temporary name next to `output`, then moves it into place.
    static func writeSpeechM4A(
        tracks: [(url: URL, offset: Double)], to output: URL, quality: AudioQuality = .current
    ) async throws {
        try await writeSpeechM4A(mix: tracks.map { MixTrack(url: $0.url, offset: $0.offset) }, to: output, quality: quality)
    }

    /// Same, with per-track repairs and ducking (see Mix).
    static func writeSpeechM4A(mix tracks: [MixTrack], to output: URL, quality: AudioQuality = .current) async throws {
        let (composition, audioMix) = try await Mix.build(tracks)
        let audioTracks = composition.tracks(withMediaType: .audio)

        let tmp = output.deletingLastPathComponent().appendingPathComponent(".\(output.lastPathComponent).writing.m4a")
        try? FileManager.default.removeItem(at: tmp)
        let reader = try AVAssetReader(asset: composition)
        let mixOut = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        mixOut.alwaysCopiesSampleData = false
        mixOut.audioMix = audioMix
        guard reader.canAdd(mixOut) else { throw AudioStoreError.writer("reader") }
        reader.add(mixOut)

        let writer = try AVAssetWriter(outputURL: tmp, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: quality.settings)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw AudioStoreError.writer("encoder settings") }
        writer.add(input)

        try await pump(reader: reader, writer: writer, pairs: [(mixOut, input)])
        guard FileManager.default.fileExists(atPath: tmp.path) else { throw AudioStoreError.writer("no output") }
        _ = try? FileManager.default.removeItem(at: output)
        try FileManager.default.moveItem(at: tmp, to: output)
    }

    /// Copies samples from reader outputs to writer inputs until all are done.
    static func pump(
        reader: AVAssetReader, writer: AVAssetWriter, pairs: [(AVAssetReaderOutput, AVAssetWriterInput)],
        keep: [Int: @Sendable (CMSampleBuffer) -> Bool] = [:]
    ) async throws {
        guard reader.startReading() else { throw AudioStoreError.writer(reader.error?.localizedDescription ?? "read") }
        guard writer.startWriting() else { throw AudioStoreError.writer(writer.error?.localizedDescription ?? "write") }
        writer.startSession(atSourceTime: .zero)
        await withTaskGroup(of: Void.self) { group in
            for (i, pair) in pairs.enumerated() {
                let (out, input) = pair
                let filter = keep[i]
                nonisolated(unsafe) let o = out
                nonisolated(unsafe) let inp = input
                group.addTask {
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                        let queue = DispatchQueue(label: "audiostore.pump.\(i)")
                        var finished = false
                        inp.requestMediaDataWhenReady(on: queue) {
                            while inp.isReadyForMoreMediaData, !finished {
                                if let buf = o.copyNextSampleBuffer() {
                                    if let filter, !filter(buf) { continue }
                                    if !inp.append(buf) { finished = true }
                                } else {
                                    finished = true
                                }
                                if finished {
                                    inp.markAsFinished()
                                    done.resume()
                                }
                            }
                        }
                    }
                }
            }
        }
        if reader.status == .failed { writer.cancelWriting(); throw AudioStoreError.writer(reader.error?.localizedDescription ?? "read") }
        await writer.finishWriting()
        if writer.status != .completed { throw AudioStoreError.writer(writer.error?.localizedDescription ?? "finish") }
    }

    // MARK: - Video

    /// "Keep video (compact)": HEVC (hvc1), at most 1080p, 5 frames a
    /// second, with the speech audio, as one .mp4. About 96 MB an hour for a
    /// screen share, with slide text still sharp.
    static func writeCompactVideo(from source: URL, to output: URL, quality: AudioQuality = .current) async throws {
        let asset = AVURLAsset(url: source)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw AudioStoreError.writer("no video track") }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let natural = try await video.load(.naturalSize)
        let transform = try await video.load(.preferredTransform)
        let shown = natural.applying(transform)
        var (w, h) = (abs(shown.width), abs(shown.height))
        if max(w, h) > 1920 || min(w, h) > 1080 {
            let scale = min(1920 / max(w, h), 1080 / min(w, h))
            w *= scale; h *= scale
        }
        let width = Int(w / 2) * 2, height = Int(h / 2) * 2

        let tmp = output.deletingLastPathComponent().appendingPathComponent(".\(output.lastPathComponent).writing.mp4")
        try? FileManager.default.removeItem(at: tmp)
        let reader = try AVAssetReader(asset: asset)
        let vOut = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        vOut.alwaysCopiesSampleData = false
        reader.add(vOut)
        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: [
                AVVideoQualityKey: 0.5, AVVideoExpectedSourceFrameRateKey: 5, AVVideoMaxKeyFrameIntervalKey: 50,
            ],
        ])
        vIn.transform = transform
        vIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(vIn) else { throw AudioStoreError.writer("video encoder settings") }
        writer.add(vIn)
        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(vOut, vIn)]
        if !audio.isEmpty {
            let aOut = AVAssetReaderAudioMixOutput(audioTracks: audio, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false,
            ])
            reader.add(aOut)
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: quality.settings)
            aIn.expectsMediaDataInRealTime = false
            guard writer.canAdd(aIn) else { throw AudioStoreError.writer("audio encoder settings") }
            writer.add(aIn)
            pairs.append((aOut, aIn))
        }
        // Keep one frame per 0.2 s.
        final class Gate: @unchecked Sendable { var next = -Double.infinity }
        let gate = Gate()
        try await pump(reader: reader, writer: writer, pairs: pairs, keep: [0: { buf in
            let t = CMSampleBufferGetPresentationTimeStamp(buf).seconds
            guard t.isFinite, t + 0.001 >= gate.next else { return false }
            gate.next = t + 0.2
            return true
        }])
        _ = try? FileManager.default.removeItem(at: output)
        try FileManager.default.moveItem(at: tmp, to: output)
    }

    // MARK: - Measuring

    static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Duration from the decoder's point of view (what the pipeline sees).
    static func duration(_ url: URL) -> Double {
        guard let f = try? AVAudioFile(forReading: url), f.processingFormat.sampleRate > 0 else { return 0 }
        return Double(f.length) / f.processingFormat.sampleRate
    }

    /// Average bitrate in kbps (file size over duration).
    static func kbps(_ url: URL) -> Double? {
        let d = duration(url)
        guard d > 1 else { return nil }
        return Double(fileSize(url)) * 8 / d / 1000
    }

    static func sha256(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Verification

    struct Check {
        var referenceDuration: Double
        var candidateDuration: Double
        var correlations: [Double]
    }

    /// Before an original is replaced: the new file opens, its duration is
    /// within 0.1 s, it decodes end to end, and its loudness over 10 s at
    /// 10%, 50% and 90% follows the original's (correlation above 0.9).
    static func verify(reference: URL, candidate: URL) throws -> Check {
        guard let ref = try? AVAudioFile(forReading: reference) else { throw AudioStoreError.verify("original won't open") }
        guard let new = try? AVAudioFile(forReading: candidate) else { throw AudioStoreError.verify("new file won't open") }
        let refDur = Double(ref.length) / ref.processingFormat.sampleRate
        let newDur = Double(new.length) / new.processingFormat.sampleRate
        guard refDur > 0.5 else { throw AudioStoreError.verify("original has no audio") }
        guard abs(refDur - newDur) <= 0.1 else {
            throw AudioStoreError.verify(String(format: "duration %.2fs vs original %.2fs", newDur, refDur))
        }

        // Full decode of the new file.
        let chunk: AVAudioFrameCount = 1 << 16
        guard let buf = AVAudioPCMBuffer(pcmFormat: new.processingFormat, frameCapacity: chunk) else {
            throw AudioStoreError.verify("buffer")
        }
        var decoded: AVAudioFramePosition = 0
        while decoded < new.length {
            do { try new.read(into: buf, frameCount: chunk) } catch {
                throw AudioStoreError.verify("decode error at \(Int(Double(decoded) / new.processingFormat.sampleRate))s")
            }
            if buf.frameLength == 0 { break }
            decoded += AVAudioFramePosition(buf.frameLength)
        }
        guard Double(new.length - decoded) / new.processingFormat.sampleRate < 0.1 else {
            throw AudioStoreError.verify("decoded only \(decoded) of \(new.length) frames")
        }

        // Loudness per 20 ms over 10 s; best match within ±0.1 s, since
        // encoders handle AAC priming (~44 ms) differently.
        var correlations: [Double] = []
        for fraction in [0.1, 0.5, 0.9] {
            let window = min(10, refDur * 0.15)
            let start = max(0, min(refDur * fraction, refDur - window))
            let a = envelope(reference, start: start, seconds: window, hop: 0.02)
            let b = envelope(candidate, start: start, seconds: window, hop: 0.02)
            let n = min(a.count, b.count)
            guard n >= 25 else { throw AudioStoreError.verify("couldn't read \(Int(fraction * 100))% window") }
            let (x, y) = (Array(a.prefix(n)), Array(b.prefix(n)))
            let loudest = max(x.max() ?? -90, y.max() ?? -90)
            if loudest < -55 {
                // Both silent here: nothing to correlate, but they must agree.
                guard abs(mean(x) - mean(y)) < 6 else { throw AudioStoreError.verify("silence mismatch at \(Int(fraction * 100))%") }
                correlations.append(1)
                continue
            }
            var best = -1.0
            for lag in -5...5 {
                let xs = Array(x[max(0, -lag)..<min(n, n - lag)])
                let ys = Array(y[max(0, lag)..<min(n, n + lag)])
                best = max(best, pearson(xs, ys))
            }
            guard best > 0.9 else {
                throw AudioStoreError.verify(String(format: "loudness at %d%% doesn't match (r = %.2f)", Int(fraction * 100), best))
            }
            correlations.append(best)
        }
        return Check(referenceDuration: refDur, candidateDuration: newDur, correlations: correlations)
    }

    /// Loudness (dB, floored at -90) per `hop` seconds, channels averaged.
    static func envelope(_ url: URL, start: Double, seconds: Double, hop seconds_: Double = 0.1) -> [Double] {
        guard let f = try? AVAudioFile(forReading: url) else { return [] }
        let sr = f.processingFormat.sampleRate
        f.framePosition = AVAudioFramePosition(start * sr)
        let hop = AVAudioFrameCount(sr * seconds_)
        guard let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: hop) else { return [] }
        var out: [Double] = []
        let channels = Int(f.processingFormat.channelCount)
        while out.count < Int(seconds / seconds_) {
            guard (try? f.read(into: buf, frameCount: hop)) != nil, buf.frameLength > 0, let d = buf.floatChannelData else { break }
            var sum = 0.0
            let n = Int(buf.frameLength)
            for i in 0..<n {
                var s: Float = 0
                for c in 0..<channels { s += d[c][i] }
                s /= Float(channels)
                sum += Double(s * s)
            }
            out.append(max(-90, 10 * log10(max(sum / Double(n), 1e-12))))
        }
        return out
    }

    private static func mean(_ v: [Double]) -> Double { v.reduce(0, +) / Double(max(1, v.count)) }

    private static func pearson(_ x: [Double], _ y: [Double]) -> Double {
        let mx = mean(x), my = mean(y)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for i in x.indices {
            sxy += (x[i] - mx) * (y[i] - my)
            sxx += (x[i] - mx) * (x[i] - mx)
            syy += (y[i] - my) * (y[i] - my)
        }
        guard sxx > 1e-9, syy > 1e-9 else { return abs(mx - my) < 3 ? 1 : 0 }
        return sxy / (sxx * syy).squareRoot()
    }
}
