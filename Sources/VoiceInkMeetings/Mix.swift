import AVFoundation
import Foundation

/// One track of a meeting mix.
struct MixTrack {
    var url: URL
    /// Where the track's first sample sits on the meeting timeline, in seconds.
    var offset: Double
    /// Silence to insert into this track: `at` is seconds into the track's own
    /// audio, ascending. Used to repair recordings made before the capture
    /// filled lost audio itself (DriftRepair).
    var inserts: [(at: Double, seconds: Double)] = []
    /// Meeting-timeline spans where this track plays at `Mix.duckGain`.
    var duck: [ClosedRange<Double>] = []
}

enum Mix {
    /// −15 dB: where the echo filter heard the call coming back through the
    /// mic, the mic copy is turned down so the mix doesn't play it twice.
    static let duckGain: Float = 0.1778
    static let ramp = 0.04

    /// Spans to duck: each `duck` span padded, merged when close, then with
    /// every `keep` span (real speech) cut back out.
    static func spans(
        duck: [(start: Double, end: Double)], keep: [(start: Double, end: Double)] = [],
        padBefore: Double = 0.15, padAfter: Double = 0.3, mergeGap: Double = 0.6
    ) -> [ClosedRange<Double>] {
        var merged: [(Double, Double)] = []
        for s in duck.sorted(by: { $0.start < $1.start }) {
            let a = max(0, s.start - padBefore), b = s.end + padAfter
            guard b > a else { continue }
            if let last = merged.last, a - last.1 <= mergeGap {
                merged[merged.count - 1].1 = max(last.1, b)
            } else {
                merged.append((a, b))
            }
        }
        let keeps = keep.map { ($0.start - 0.05, $0.end + 0.05) }.sorted { $0.0 < $1.0 }
        var out: [ClosedRange<Double>] = []
        for (a, b) in merged {
            var cur = a
            for (ka, kb) in keeps where kb > cur && ka < b {
                if ka > cur { out.append(cur...ka) }
                cur = max(cur, kb)
            }
            if b > cur { out.append(cur...b) }
        }
        return out.filter { $0.upperBound - $0.lowerBound >= 0.1 }
    }

    /// The tracks as one composition, plus the volume changes for ducking.
    static func build(_ tracks: [MixTrack]) async throws -> (AVMutableComposition, AVAudioMix?) {
        let composition = AVMutableComposition()
        var params: [AVMutableAudioMixInputParameters] = []
        for t in tracks {
            guard FileManager.default.fileExists(atPath: t.url.path) else { continue }
            let asset = AVURLAsset(url: t.url)
            guard let src = try? await asset.loadTracks(withMediaType: .audio).first,
                  let range = try? await src.load(.timeRange), range.duration.seconds > 0.1,
                  let dst = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { continue }
            func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 48_000) }
            let start = range.start.seconds, end = range.end.seconds
            var cursor = start, shift = 0.0
            for ins in t.inserts.sorted(by: { $0.at < $1.at }) where ins.seconds > 0 {
                let cut = min(max(start + ins.at, cursor), end)
                if cut > cursor {
                    try dst.insertTimeRange(
                        CMTimeRange(start: time(cursor), end: time(cut)), of: src, at: time(t.offset + cursor - start + shift))
                }
                shift += ins.seconds
                cursor = cut
            }
            if end > cursor {
                try dst.insertTimeRange(
                    CMTimeRange(start: time(cursor), end: time(end)), of: src, at: time(t.offset + cursor - start + shift))
            }
            if !t.duck.isEmpty {
                let p = AVMutableAudioMixInputParameters(track: dst)
                p.setVolume(1, at: .zero)
                var last = 0.0
                for s in t.duck.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                    let a = max(s.lowerBound - ramp, last), b = s.upperBound
                    guard b - a > 2 * ramp else { continue }
                    p.setVolumeRamp(fromStartVolume: 1, toEndVolume: duckGain, timeRange: CMTimeRange(start: time(a), end: time(a + ramp)))
                    p.setVolumeRamp(fromStartVolume: duckGain, toEndVolume: duckGain, timeRange: CMTimeRange(start: time(a + ramp), end: time(b)))
                    p.setVolumeRamp(fromStartVolume: duckGain, toEndVolume: 1, timeRange: CMTimeRange(start: time(b), end: time(b + ramp)))
                    last = b + ramp
                }
                params.append(p)
            }
        }
        guard !composition.tracks(withMediaType: .audio).isEmpty else { throw AudioStoreError.noAudio }
        guard !params.isEmpty else { return (composition, nil) }
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        return (composition, mix)
    }
}
