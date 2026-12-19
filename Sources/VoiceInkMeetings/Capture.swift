import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

enum CaptureError: LocalizedError {
    case noMicrophone
    case coreAudio(String, OSStatus)
    case badFormat(String)

    var errorDescription: String? {
        switch self {
        case .noMicrophone: return "No microphone input is available."
        case .coreAudio(let what, let status): return "\(what) failed (Core Audio error \(status))."
        case .badFormat(let what): return "Unsupported audio format: \(what)."
        }
    }
}

/// AAC in a CAF container: compact like m4a, but a CAF file that was never
/// closed (crash, power loss) is still readable up to the last packet written.
private func aacSettings(sampleRate: Double, channels: AVAudioChannelCount) -> [String: Any] {
    [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: channels,
        AVEncoderBitRateKey: 64_000 * Int(channels),
    ]
}

/// Peak level of a buffer in dBFS (first channel), for the live meters.
private func peakDb(_ buffer: AVAudioPCMBuffer) -> Float {
    guard let d = buffer.floatChannelData, buffer.frameLength > 0 else { return -120 }
    let stride = buffer.format.isInterleaved ? Int(buffer.format.channelCount) : 1
    var peak: Float = 0
    for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(d[0][i * stride])) }
    return 20 * log10(max(peak, 1e-6))
}

/// Keeps a recorded track on the device clock. Each buffer carries the
/// sample time of its first frame; when that is later than where the last
/// buffer ended, audio was lost (a skipped I/O cycle under heavy CPU load), so
/// the same span of silence is written first. Without this, every loss shifts
/// the rest of the track earlier against the other track: on 2026-12-14 the
/// call track ended up 1.8 s ahead of the mic, and the mix played the other
/// side twice (the call, then its echo off the speakers through the mic).
struct TrackClock {
    /// Longest gap that is filled; a bigger jump is a clock reset, not a loss.
    static let maxGapSeconds = 30.0
    private var next: Double = -1
    private(set) var filledFrames: Int64 = 0
    private(set) var gaps = 0

    /// Frames of silence to write before a buffer of `frames` starting at `sampleTime`.
    mutating func gap(at sampleTime: Double?, frames: AVAudioFrameCount, sampleRate: Double) -> AVAudioFrameCount {
        guard let sampleTime, sampleTime.isFinite else { return 0 }
        defer { next = sampleTime + Double(frames) }
        guard next >= 0 else { return 0 }
        let missing = (sampleTime - next).rounded()
        guard missing >= 1, missing <= Self.maxGapSeconds * sampleRate else { return 0 }
        filledFrames += Int64(missing)
        gaps += 1
        return AVAudioFrameCount(missing)
    }
}

/// Writes `frames` of silence in `format` to `file`.
private func writeSilence(_ frames: AVAudioFrameCount, format: AVAudioFormat, to file: AVAudioFile) {
    var left = frames
    let chunk: AVAudioFrameCount = 48_000
    guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return }
    for b in UnsafeMutableAudioBufferListPointer(buf.mutableAudioBufferList) {
        if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) }
    }
    while left > 0 {
        buf.frameLength = min(left, chunk)
        try? file.write(from: buf)
        left -= buf.frameLength
    }
}

/// Records the default microphone to a mono AAC file.
final class MicRecorder {
    private let engine = AVAudioEngine()
    private var file: AVAudioFile?
    private let lock = NSLock()
    private(set) var firstHostTime: UInt64 = 0
    private var _level: Float = -120
    private var clock = TrackClock()
    var level: Float { lock.withLock { _level } }
    /// Seconds of silence written for lost input, and how many times.
    var filled: (seconds: Double, gaps: Int) {
        lock.withLock { (Double(clock.filledFrames) / max(sampleRate, 1), clock.gaps) }
    }
    private var sampleRate: Double = 48_000

    func start(writingTo url: URL) throws {
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw CaptureError.noMicrophone }
        guard let mono = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: inFormat.sampleRate, channels: 1, interleaved: false)
        else { throw CaptureError.badFormat("microphone") }

        let file = try AVAudioFile(
            forWriting: url, settings: aacSettings(sampleRate: inFormat.sampleRate, channels: 1),
            commonFormat: .pcmFormatFloat32, interleaved: false)
        lock.withLock { self.file = file; self.sampleRate = inFormat.sampleRate }

        input.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { [weak self] buffer, time in
            guard let self else { return }
            self.lock.withLock {
                guard let file = self.file else { return }
                if self.firstHostTime == 0 {
                    self.firstHostTime = time.isHostTimeValid ? time.hostTime : mach_absolute_time()
                }
                self._level = peakDb(buffer)
                let gap = self.clock.gap(
                    at: time.isSampleTimeValid ? Double(time.sampleTime) : nil,
                    frames: buffer.frameLength, sampleRate: inFormat.sampleRate)
                if gap > 0 { writeSilence(gap, format: mono, to: file) }
                // Keep the first channel only: built-in mic arrays can report 3+ channels.
                if buffer.format.channelCount == 1, buffer.format.commonFormat == .pcmFormatFloat32,
                   !buffer.format.isInterleaved {
                    try? file.write(from: buffer)
                } else if let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
                          let src = buffer.floatChannelData, let dst = out.floatChannelData {
                    out.frameLength = buffer.frameLength
                    let stride = buffer.format.isInterleaved ? Int(buffer.format.channelCount) : 1
                    for i in 0..<Int(buffer.frameLength) { dst[0][i] = src[0][i * stride] }
                    try? file.write(from: out)
                }
            }
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.withLock { file = nil }  // releasing the AVAudioFile finalizes it
    }
}

/// Records everything the Mac plays (all apps) through a Core Audio process
/// tap, macOS 14.2+. No virtual driver needed. Needs the "System Audio
/// Recording" permission; macOS asks the first time a tap starts.
final class SystemAudioRecorder {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var file: AVAudioFile?
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "VoiceInkMeetings.system-audio", qos: .userInteractive)
    /// AAC encoding and disk writes happen here, off the I/O callback, so a
    /// slow encode under load can't make the HAL skip cycles.
    private let writeQueue = DispatchQueue(label: "VoiceInkMeetings.system-audio.write", qos: .userInitiated)
    private(set) var firstHostTime: UInt64 = 0
    private var _level: Float = -120
    private var clock = TrackClock()
    private var sampleRate: Double = 48_000
    var level: Float { lock.withLock { _level } }
    /// Seconds of silence written for lost call audio, and how many times.
    var filled: (seconds: Double, gaps: Int) {
        lock.withLock { (Double(clock.filledFrames) / max(sampleRate, 1), clock.gaps) }
    }

    func start(writingTo url: URL) throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = "VoiceInk Meetings"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { throw CaptureError.coreAudio("Creating the system-audio tap", status) }

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd)
        guard status == noErr else { cleanup(); throw CaptureError.coreAudio("Reading the tap format", status) }
        guard let format = AVAudioFormat(streamDescription: &asbd) else {
            cleanup(); throw CaptureError.badFormat("system audio")
        }

        let outputUID = try Self.defaultOutputDeviceUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "VoiceInk Meetings Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard status == noErr else { cleanup(); throw CaptureError.coreAudio("Creating the capture device", status) }

        let channels = min(format.channelCount, 2)
        let file = try AVAudioFile(
            forWriting: url, settings: aacSettings(sampleRate: format.sampleRate, channels: channels),
            commonFormat: .pcmFormatFloat32, interleaved: format.isInterleaved)
        lock.withLock { self.file = file; self.sampleRate = format.sampleRate }

        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) {
            [weak self] _, inInputData, inInputTime, _, _ in
            guard let self else { return }
            // Copy the input (it is only valid during this call) and hand it
            // to the writer queue; note any lost span by its sample time.
            guard let src = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inInputData, deallocator: nil),
                  src.frameLength > 0,
                  let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: src.frameLength)
            else { return }
            copy.frameLength = src.frameLength
            let from = UnsafeMutableAudioBufferListPointer(src.mutableAudioBufferList)
            let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            for (a, b) in zip(from, to) {
                if let s = a.mData, let d = b.mData { memcpy(d, s, Int(min(a.mDataByteSize, b.mDataByteSize))) }
            }
            let t = inInputTime.pointee
            let gap: AVAudioFrameCount = self.lock.withLock {
                guard self.file != nil else { return 0 }
                if self.firstHostTime == 0 {
                    self.firstHostTime = (t.mFlags.contains(.hostTimeValid) && t.mHostTime != 0)
                        ? t.mHostTime : mach_absolute_time()
                }
                self._level = peakDb(copy)
                return self.clock.gap(
                    at: t.mFlags.contains(.sampleTimeValid) ? t.mSampleTime : nil,
                    frames: copy.frameLength, sampleRate: format.sampleRate)
            }
            self.writeQueue.async {
                guard let file = self.lock.withLock({ self.file }) else { return }
                if gap > 0 { writeSilence(gap, format: format, to: file) }
                try? file.write(from: copy)
            }
        }
        guard status == noErr else { cleanup(); throw CaptureError.coreAudio("Starting system-audio capture", status) }
        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { cleanup(); throw CaptureError.coreAudio("Starting system-audio capture", status) }
    }

    func stop() {
        cleanup()
        writeQueue.sync {}  // everything captured is on disk
        lock.withLock { file = nil }
    }

    private func cleanup() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    private static func defaultOutputDeviceUID() throws -> String {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        guard status == noErr else { throw CaptureError.coreAudio("Finding the output device", status) }

        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        address.mSelector = kAudioDevicePropertyDeviceUID
        status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &uid)
        guard status == noErr, let uid else { throw CaptureError.coreAudio("Reading the output device", status) }
        return uid.takeRetainedValue() as String
    }
}

/// Info written next to the tracks when a recording stops, so it can be
/// (re)processed later without the app's memory of it.
struct RecordingInfo: Codable {
    var id: String
    var createdAt: Date
    /// Seconds from the earliest track start to this track's first sample.
    var micOffset: Double
    var systemOffset: Double
    var title: String?
    /// File name, when the meeting was imported rather than recorded.
    var source: String? = nil
    /// Seconds of silence written in place of lost audio while recording
    /// (see TrackClock), and how many separate losses. Nil for older recordings.
    var micFilledSeconds: Double? = nil
    var systemFilledSeconds: Double? = nil
    var micGaps: Int? = nil
    var systemGaps: Int? = nil

    static let fileName = "recording.json"

    func save(in folder: URL) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: folder.appendingPathComponent(Self.fileName))
    }

    static func load(from folder: URL) -> RecordingInfo? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)) else { return nil }
        return try? dec.decode(RecordingInfo.self, from: data)
    }
}

/// Mic + system audio as two separate tracks in one staging folder.
final class MeetingRecorder {
    static let micFile = "mic.caf"
    static let systemFile = "system.caf"

    /// The call-audio track in a staging folder: recorded (system.caf) or imported (system.m4a).
    static func systemTrack(in folder: URL) -> URL {
        let imported = folder.appendingPathComponent(Importer.importedTrack)
        return FileManager.default.fileExists(atPath: imported.path) ? imported : folder.appendingPathComponent(systemFile)
    }

    let folder: URL
    let info: RecordingInfo
    private let mic = MicRecorder()
    private let system = SystemAudioRecorder()
    private(set) var systemError: Error?
    private var activity: NSObjectProtocol?

    /// Current peak levels in dBFS.
    var levels: (mic: Float, system: Float) { (mic.level, system.level) }

    init(folder: URL) {
        self.folder = folder
        self.info = RecordingInfo(
            id: String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)),
            createdAt: Date(), micOffset: 0, systemOffset: 0)
    }

    func start() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try info.save(in: folder)
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a meeting")
        // System audio first: if it fails, the mic still records and the
        // user is told. A missing mic is fatal (no "Me" track).
        do { try system.start(writingTo: folder.appendingPathComponent(Self.systemFile)) } catch {
            systemError = error
        }
        do { try mic.start(writingTo: folder.appendingPathComponent(Self.micFile)) } catch {
            system.stop()
            endActivity()
            throw error
        }
    }

    /// Stops both tracks and records their relative start offsets.
    func stop() -> RecordingInfo {
        mic.stop()
        system.stop()
        endActivity()
        var info = self.info
        let starts = [mic.firstHostTime, system.firstHostTime].filter { $0 != 0 }
        if let t0 = starts.min() {
            if mic.firstHostTime != 0 {
                info.micOffset = AVAudioTime.seconds(forHostTime: mic.firstHostTime - t0)
            }
            if system.firstHostTime != 0 {
                info.systemOffset = AVAudioTime.seconds(forHostTime: system.firstHostTime - t0)
            }
        }
        let (micS, micN) = mic.filled, (sysS, sysN) = system.filled
        info.micFilledSeconds = micS
        info.micGaps = micN
        info.systemFilledSeconds = sysS
        info.systemGaps = sysN
        if micN + sysN > 0 {
            NSLog("Recording %@: filled %.3f s of lost mic audio (%d gaps), %.3f s of lost call audio (%d gaps)",
                  info.id, micS, micN, sysS, sysN)
        }
        try? info.save(in: folder)
        return info
    }

    private func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}
