import AVFoundation
import COpus
import Foundation

/// Opus 12 kbps in Ogg (`audio.opus`): the archive tier for meetings older
/// than 90 days (docs/STORAGE_RESEARCH_2.md). libopus 1.6.1 is bundled (COpus):
/// voip, VBR, complexity 10, 20 ms frames, mono 48 kHz. Every player reads the
/// file (AVAudioFile, AVPlayer, WebKit, Chrome, Meeting Scribe); in this app
/// playback also runs libopus's NoLACE + bandwidth-extension decoder.
enum OpusArchive {
    static let fileName = "audio.opus"
    static let bitrate: Int32 = 12_000
    static let sampleRate = 48_000
    static let frameSize = 960  // 20 ms

    enum ArchiveError: LocalizedError {
        case opus(String, Int32), noAudio, badFile(String)
        var errorDescription: String? {
            switch self {
            case .opus(let what, let code): return "Opus \(what) failed (\(String(cString: opus_strerror(code))))."
            case .noAudio: return "No audio to encode."
            case .badFile(let why): return "Not a valid Ogg Opus file: \(why)"
            }
        }
    }

    /// Settings › Storage › "Archive older meetings": days, or nil for Never.
    static var archiveAfterDays: Int? {
        let v = UserDefaults.standard.object(forKey: "archiveAfterDays") as? Int ?? 90
        return v > 0 ? v : nil
    }

    // MARK: - Encoding

    /// Mixes the tracks (each at its offset) to mono and writes Ogg Opus 12 kbps.
    /// Writes a temporary file next to `output`, then moves it into place.
    static func write(tracks: [(url: URL, offset: Double)], to output: URL) async throws {
        try await write(mix: tracks.map { MixTrack(url: $0.url, offset: $0.offset) }, to: output)
    }

    /// Same, with per-track repairs and ducking (see Mix).
    static func write(mix tracks: [MixTrack], to output: URL) async throws {
        let (composition, audioMix): (AVMutableComposition, AVAudioMix?)
        do { (composition, audioMix) = try await Mix.build(tracks) } catch AudioStoreError.noAudio { throw ArchiveError.noAudio }
        let audio = composition.tracks(withMediaType: .audio)
        let reader = try AVAssetReader(asset: composition)
        let out = AVAssetReaderAudioMixOutput(audioTracks: audio, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        out.audioMix = audioMix
        reader.add(out)
        guard reader.startReading() else { throw ArchiveError.badFile(reader.error?.localizedDescription ?? "read") }

        let tmp = output.deletingLastPathComponent().appendingPathComponent(".\(output.lastPathComponent).writing.opus")
        try? FileManager.default.removeItem(at: tmp)
        let encoder = try Encoder(writingTo: tmp)
        do {
            while let buffer = out.copyNextSampleBuffer() {
                guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
                let length = CMBlockBufferGetDataLength(block)
                var floats = [Float](repeating: 0, count: length / 4)
                _ = floats.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
                try encoder.append(floats)
            }
            guard reader.status == .completed else { throw ArchiveError.badFile(reader.error?.localizedDescription ?? "read") }
            try encoder.finish()
        } catch {
            encoder.abandon()
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        _ = try? FileManager.default.removeItem(at: output)
        try FileManager.default.moveItem(at: tmp, to: output)
    }

    /// Streaming encoder: 20 ms frames into Ogg pages of about one second.
    final class Encoder {
        private let enc: OpaquePointer
        private let ogg: OggWriter
        private var pending: [Float] = []
        private var inputSamples: Int64 = 0
        private var encodedSamples: Int64 = 0
        let preSkip: Int

        init(writingTo url: URL) throws {
            var err: Int32 = 0
            guard let e = opus_encoder_create(Int32(OpusArchive.sampleRate), 1, OPUS_APPLICATION_VOIP, &err), err == OPUS_OK else {
                throw ArchiveError.opus("encoder", err)
            }
            enc = e
            for (req, value) in [(OPUS_SET_BITRATE_REQUEST, OpusArchive.bitrate), (OPUS_SET_VBR_REQUEST, 1), (OPUS_SET_COMPLEXITY_REQUEST, 10)] {
                let r = vim_opus_encoder_set(enc, req, value)
                guard r == OPUS_OK else { opus_encoder_destroy(enc); throw ArchiveError.opus("setting \(req)", r) }
            }
            var lookahead: Int32 = 0
            _ = vim_opus_encoder_get(enc, OPUS_GET_LOOKAHEAD_REQUEST, &lookahead)
            preSkip = Int(lookahead)
            ogg = try OggWriter(url: url)
            try ogg.writeHeaders(preSkip: preSkip, inputRate: OpusArchive.sampleRate)
        }

        deinit { opus_encoder_destroy(enc) }

        func append(_ samples: [Float]) throws {
            inputSamples += Int64(samples.count)
            pending += samples
            var start = 0
            while pending.count - start >= OpusArchive.frameSize {
                try encodeFrame(pending[start..<(start + OpusArchive.frameSize)])
                start += OpusArchive.frameSize
            }
            pending.removeFirst(start)
        }

        /// Flushes the encoder's look-ahead and sets the end trim.
        func finish() throws {
            let needed = Int(inputSamples) + preSkip  // decoder output that must exist
            while encodedSamples < needed || !pending.isEmpty {
                var frame = pending.prefix(OpusArchive.frameSize).map { $0 }
                pending.removeFirst(frame.count)
                frame += [Float](repeating: 0, count: OpusArchive.frameSize - frame.count)
                try encodeFrame(frame[...])
            }
            try ogg.finish(finalGranule: Int64(preSkip) + inputSamples)
        }

        func abandon() { ogg.close() }

        private func encodeFrame(_ frame: ArraySlice<Float>) throws {
            var packet = [UInt8](repeating: 0, count: 1500)
            let pcm = Array(frame)
            let n = pcm.withUnsafeBufferPointer { opus_encode_float(enc, $0.baseAddress!, Int32(OpusArchive.frameSize), &packet, 1500) }
            guard n > 0 else { throw ArchiveError.opus("encode", n) }
            encodedSamples += Int64(OpusArchive.frameSize)
            try ogg.add(packet: Array(packet.prefix(Int(n))), granule: encodedSamples)
        }
    }

    // MARK: - Reading

    struct Packet {
        var data: [UInt8]
        /// Position (48 kHz samples, pre-skip included) where this packet starts.
        var start: Int64
        var samples: Int
    }

    struct Stream {
        var preSkip: Int
        var packets: [Packet]
        /// Playable samples after pre-skip and end trim.
        var length: Int64
        var duration: Double { Double(length) / Double(OpusArchive.sampleRate) }
    }

    /// Parses a whole Ogg Opus file (5.6 MB per hour) into packets.
    static func read(_ url: URL) throws -> Stream {
        let data = try [UInt8](Data(contentsOf: url, options: .mappedIfSafe))
        var i = 0
        var packets: [[UInt8]] = []
        var partial: [UInt8] = []
        var lastGranule: Int64 = 0
        while i + 27 <= data.count {
            guard data[i] == 0x4F, data[i + 1] == 0x67, data[i + 2] == 0x67, data[i + 3] == 0x53 else {
                throw ArchiveError.badFile("no page at byte \(i)")
            }
            var granule: Int64 = 0
            for k in 0..<8 { granule |= Int64(data[i + 6 + k]) << (8 * k) }
            let nseg = Int(data[i + 26])
            guard i + 27 + nseg <= data.count else { throw ArchiveError.badFile("truncated page") }
            var body = i + 27 + nseg
            for s in 0..<nseg {
                let len = Int(data[i + 27 + s])
                guard body + len <= data.count else { throw ArchiveError.badFile("truncated packet") }
                partial += data[body..<(body + len)]
                body += len
                if len < 255 { packets.append(partial); partial = [] }
            }
            if granule != -1 && granule > 0 { lastGranule = granule }
            i = body
        }
        guard packets.count >= 2, packets[0].count >= 19, String(bytes: packets[0][0..<8], encoding: .ascii) == "OpusHead" else {
            throw ArchiveError.badFile("missing OpusHead")
        }
        let preSkip = Int(packets[0][10]) | Int(packets[0][11]) << 8
        var out: [Packet] = []
        var pos: Int64 = 0
        for p in packets.dropFirst(2) where !p.isEmpty {
            let n = Int(opus_packet_get_nb_samples(p, Int32(p.count), Int32(OpusArchive.sampleRate)))
            guard n > 0 else { continue }
            out.append(Packet(data: p, start: pos, samples: n))
            pos += Int64(n)
        }
        let end = lastGranule > 0 ? min(lastGranule, pos) : pos
        return Stream(preSkip: preSkip, packets: out, length: max(0, end - Int64(preSkip)))
    }

    // MARK: - Decoding (in-app listening)

    /// libopus decoder. `enhanced`: decoder complexity 7 (NoLACE) plus blind
    /// bandwidth extension — for listening only; transcription reads the
    /// plain decode through AVAudioFile.
    final class Decoder {
        private let dec: OpaquePointer
        private let enhanced: Bool

        init(enhanced: Bool) throws {
            var err: Int32 = 0
            guard let d = opus_decoder_create(Int32(OpusArchive.sampleRate), 1, &err), err == OPUS_OK else {
                throw ArchiveError.opus("decoder", err)
            }
            dec = d
            self.enhanced = enhanced
            configure()
        }

        deinit { opus_decoder_destroy(dec) }

        private func configure() {
            guard enhanced else { return }
            _ = vim_opus_decoder_set(dec, OPUS_SET_COMPLEXITY_REQUEST, 7)
            _ = vim_opus_decoder_set(dec, OPUS_SET_OSCE_BWE_REQUEST, 1)
        }

        func reset() {
            _ = vim_opus_decoder_set(dec, OPUS_RESET_STATE, 0)
            configure()
        }

        /// Decodes one packet; returns its samples (48 kHz mono float).
        func decode(_ packet: [UInt8]) -> [Float] {
            var pcm = [Float](repeating: 0, count: 5760)
            let n = opus_decode_float(dec, packet, Int32(packet.count), &pcm, 5760, 0)
            return n > 0 ? Array(pcm.prefix(Int(n))) : []
        }
    }
}

/// Minimal Ogg page writer for one Opus stream (RFC 3533, RFC 7845).
final class OggWriter {
    private let handle: FileHandle
    private let serial = UInt32.random(in: 1...UInt32.max)
    private var sequence: UInt32 = 0
    private var segments: [UInt8] = []
    private var body: [UInt8] = []
    private var pageGranule: Int64 = 0
    private var packetsOnPage = 0

    init(url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
    }

    func writeHeaders(preSkip: Int, inputRate: Int) throws {
        var head = Array("OpusHead".utf8)
        head += [1, 1]  // version, channels
        head += [UInt8(preSkip & 0xFF), UInt8(preSkip >> 8)]
        head += withUnsafeBytes(of: UInt32(inputRate).littleEndian, Array.init)
        head += [0, 0, 0]  // output gain, mapping family 0
        try writePage(segments: lacing(head.count), body: head, granule: 0, flags: 0x02)
        let vendor = Array("libopus 1.6.1 (VoiceInk Meetings)".utf8)
        var tags = Array("OpusTags".utf8)
        tags += withUnsafeBytes(of: UInt32(vendor.count).littleEndian, Array.init) + vendor
        tags += withUnsafeBytes(of: UInt32(0).littleEndian, Array.init)
        try writePage(segments: lacing(tags.count), body: tags, granule: 0, flags: 0)
    }

    /// Adds an audio packet; `granule` is the stream position at its end.
    func add(packet: [UInt8], granule: Int64) throws {
        let lace = lacing(packet.count)
        if segments.count + lace.count > 255 || packetsOnPage >= 50 { try flush(flags: 0) }
        segments += lace
        body += packet
        pageGranule = granule
        packetsOnPage += 1
    }

    func finish(finalGranule: Int64) throws {
        pageGranule = finalGranule
        try flush(flags: 0x04)
        try handle.synchronize()
        try handle.close()
    }

    func close() { try? handle.close() }

    private func flush(flags: UInt8) throws {
        guard !segments.isEmpty || flags & 0x04 != 0 else { return }
        try writePage(segments: segments, body: body, granule: pageGranule, flags: flags)
        segments = []
        body = []
        packetsOnPage = 0
    }

    private func lacing(_ length: Int) -> [UInt8] {
        [UInt8](repeating: 255, count: length / 255) + [UInt8(length % 255)]
    }

    private func writePage(segments: [UInt8], body: [UInt8], granule: Int64, flags: UInt8) throws {
        var page = Array("OggS".utf8) + [0, flags]
        page += withUnsafeBytes(of: granule.littleEndian, Array.init)
        page += withUnsafeBytes(of: serial.littleEndian, Array.init)
        page += withUnsafeBytes(of: sequence.littleEndian, Array.init)
        page += [0, 0, 0, 0, UInt8(segments.count)]
        page += segments + body
        let crc = Self.crc(page)
        page[22] = UInt8(crc & 0xFF); page[23] = UInt8((crc >> 8) & 0xFF)
        page[24] = UInt8((crc >> 16) & 0xFF); page[25] = UInt8(crc >> 24)
        try handle.write(contentsOf: page)
        sequence += 1
    }

    private static let table: [UInt32] = (0..<256).map { i in
        var r = UInt32(i) << 24
        for _ in 0..<8 { r = r & 0x8000_0000 != 0 ? (r << 1) ^ 0x04C1_1DB7 : r << 1 }
        return r
    }

    static func crc(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0
        for b in bytes { c = (c << 8) ^ table[Int(((c >> 24) ^ UInt32(b)) & 0xFF)] }
        return c
    }
}
