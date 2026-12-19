import AVFoundation
import Foundation

/// Plays an Ogg Opus archive file through the bundled libopus with the
/// NoLACE + bandwidth-extension decoder (docs/STORAGE_RESEARCH_2.md): the
/// 12 kbps archive sounds level with HE-AAC 32. A background thread decodes
/// about two seconds ahead into a ring buffer that an AVAudioSourceNode
/// drains; a seek re-primes from 80 ms before the target.
final class OpusEnginePlayer: @unchecked Sendable {
    let stream: OpusArchive.Stream
    var duration: Double { stream.duration }
    /// Called on the main queue when playback reaches the end.
    var onEnd: (() -> Void)?

    let engine = AVAudioEngine()
    private let pitch = AVAudioUnitTimePitch()
    private var source: AVAudioSourceNode!
    private let decoder: OpusArchive.Decoder
    private let queue = DispatchQueue(label: "VoiceInkMeetings.opus-decode", qos: .userInitiated)

    // Shared state, guarded by `lock`.
    private let lock = NSLock()
    private var ring: [Float]
    private var head = 0, count = 0
    private var position: Int64 = 0  // playable sample of the next sample out of the ring
    private var nextPacket = 0
    private var discard = 0  // decoded samples still to drop after a seek
    private var decodedEnd: Int64 = 0  // absolute sample where the next decoded packet starts
    private var generation = 0
    private var eof = false
    private var endSignalled = false
    private var running = true

    private static let capacity = OpusArchive.sampleRate * 3
    private static let preroll: Int64 = 3_840  // 80 ms

    init(url: URL, enhanced: Bool = true) throws {
        stream = try OpusArchive.read(url)
        decoder = try OpusArchive.Decoder(enhanced: enhanced)
        ring = [Float](repeating: 0, count: Self.capacity)
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(OpusArchive.sampleRate), channels: 1)!
        source = AVAudioSourceNode(format: format) { [unowned self] _, _, frames, abl in
            self.render(frames: Int(frames), into: UnsafeMutableAudioBufferListPointer(abl))
            return noErr
        }
        engine.attach(source)
        engine.attach(pitch)
        engine.connect(source, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        seek(to: 0)
        queue.async { [weak self] in self?.decodeLoop() }
    }

    deinit { stop() }

    func stop() {
        lock.withLock { running = false }
        engine.stop()
    }

    var currentTime: Double { lock.withLock { Double(position) / Double(OpusArchive.sampleRate) } }

    var rate: Float {
        get { pitch.rate }
        set { pitch.rate = newValue }
    }

    func play() throws {
        lock.withLock { endSignalled = false }
        if !engine.isRunning { try engine.start() }
    }

    func pause() { engine.pause() }

    func seek(to seconds: Double) {
        let target = max(0, min(Int64(seconds * Double(OpusArchive.sampleRate)), stream.length))
        let absolute = target + Int64(stream.preSkip)
        let from = max(0, absolute - Self.preroll)
        // Last packet starting at or before `from`.
        var lo = 0, hi = stream.packets.count - 1, idx = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if stream.packets[mid].start <= from { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        lock.withLock {
            generation += 1
            head = 0; count = 0
            position = target
            nextPacket = idx
            decodedEnd = stream.packets.isEmpty ? 0 : stream.packets[idx].start
            discard = Int(absolute - decodedEnd)
            eof = target >= stream.length
            endSignalled = false
        }
    }

    private func decodeLoop() {
        var lastGeneration = -1
        while true {
            var job: (packet: OpusArchive.Packet, drop: Int, start: Int64, gen: Int)?
            var idle = false
            lock.withLock {
                guard running else { idle = true; return }
                if count > Self.capacity - 5_760 || eof || nextPacket >= stream.packets.count {
                    idle = true
                    if nextPacket >= stream.packets.count { eof = true }
                    return
                }
                job = (stream.packets[nextPacket], discard, decodedEnd, generation)
                nextPacket += 1
            }
            if !(lock.withLock { running }) { return }
            guard let job else {
                if idle { usleep(5_000) }
                continue
            }
            if job.gen != lastGeneration { decoder.reset(); lastGeneration = job.gen }
            var pcm = decoder.decode(job.packet.data)
            let end = Int64(stream.preSkip) + stream.length
            lock.withLock {
                guard job.gen == generation else { return }  // a seek happened meanwhile
                decodedEnd = job.start + Int64(job.packet.samples)
                var drop = min(discard, pcm.count)
                discard -= drop
                // End trim: nothing past the last real sample.
                let pcmEnd = job.start + Int64(pcm.count)
                if pcmEnd > end { pcm.removeLast(Int(min(Int64(pcm.count), pcmEnd - end))) }
                if drop > pcm.count { drop = pcm.count }
                for s in pcm[drop...] {
                    ring[(head + count) % Self.capacity] = s
                    count += 1
                }
                if decodedEnd >= end { eof = true }
            }
        }
    }

    private func render(frames: Int, into buffers: UnsafeMutableAudioBufferListPointer) {
        guard let out = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
        var finished = false
        lock.lock()
        let n = min(frames, count)
        for i in 0..<n { out[i] = ring[(head + i) % Self.capacity] }
        head = (head + n) % Self.capacity
        count -= n
        position = min(stream.length, position + Int64(n))
        if eof && count == 0 && !endSignalled && position >= stream.length { endSignalled = true; finished = true }
        lock.unlock()
        for i in n..<frames { out[i] = 0 }
        for b in buffers.dropFirst() { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
        if finished { DispatchQueue.main.async { [weak self] in self?.onEnd?() } }
    }

    /// For tests: pulls `seconds` of output without any audio device.
    func renderOffline(seconds: Double) throws -> [Float] {
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(OpusArchive.sampleRate), channels: 1)!
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
        try engine.start()
        defer { engine.stop() }
        var out: [Float] = []
        let buf = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4_096)!
        let total = Int(seconds * Double(OpusArchive.sampleRate))
        while out.count < total {
            // Let the decoder get ahead, as it does in real time.
            for _ in 0..<200 where lock.withLock({ count < 4_096 && !eof }) { usleep(1_000) }
            let want = AVAudioFrameCount(min(4_096, total - out.count))
            guard try engine.renderOffline(want, to: buf) == .success, let d = buf.floatChannelData else { break }
            out += UnsafeBufferPointer(start: d[0], count: Int(buf.frameLength))
        }
        return out
    }
}
