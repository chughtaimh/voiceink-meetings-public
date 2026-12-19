import AVFoundation
import SwiftUI

// Shared pieces of the Speaker ID screens (design/speaker-id): avatars,
// clip playback straight from a meeting's own audio file, waveforms and
// the small controls the mock-ups use.

// MARK: - Clip playback

/// Plays a short stretch of a meeting's audio (m4a/mp4 through AVPlayer,
/// Opus archives through the enhanced decoder). Nothing is copied: it reads
/// the meeting's own file. One clip plays at a time.
@MainActor
final class ClipPlayer: ObservableObject {
    static let shared = ClipPlayer()
    @Published private(set) var playingID: String?
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var length: Double = 0
    @Published private(set) var levels: [String: [CGFloat]] = [:]

    private var player: AVPlayer?
    private var opus: OpusEnginePlayer?
    private var timer: Timer?
    private var start: Double = 0
    private var end: Double = 0

    var progress: Double { length > 0 ? min(1, elapsed / length) : 0 }

    func isPlaying(_ id: String) -> Bool { playingID == id }

    func toggle(id: String, url: URL?, start: Double, end: Double) {
        if playingID == id { stop(); return }
        stop()
        guard let url else { return }
        self.start = start
        self.end = end
        length = end - start
        elapsed = 0
        loadLevels(id: id, url: url)
        if url.pathExtension.lowercased() == "opus", let p = try? OpusEnginePlayer(url: url) {
            p.seek(to: start)
            do { try p.play() } catch { return }
            opus = p
        } else if url.pathExtension.lowercased() != "webm" {
            let p = AVPlayer(url: url)
            p.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                Task { @MainActor in p.play() }
            }
            player = p
        } else {
            return
        }
        playingID = id
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            Task { @MainActor in ClipPlayer.shared.tick() }
        }
    }

    private func tick() {
        let now: Double
        if let opus { now = opus.currentTime } else if let player { now = player.currentTime().seconds } else { return }
        guard now.isFinite else { return }
        elapsed = max(0, now - start)
        if now >= end { stop() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        player?.pause()
        player = nil
        opus?.stop()
        opus = nil
        playingID = nil
        elapsed = 0
    }

    /// Real loudness bars for the clip's waveform, read once in the background.
    private func loadLevels(id: String, url: URL) {
        guard levels[id] == nil else { return }
        let s = start, n = end - start
        Task.detached(priority: .userInitiated) {
            let env = AudioStore.envelope(url, start: s, seconds: n, hop: max(0.05, n / 56))
            // Relative to the clip's own loudest moment: the last 30 dB below it.
            let top = env.max() ?? -20
            let bars = env.map { CGFloat(max(0.08, min(1, ($0 - (top - 30)) / 30))) }
            await MainActor.run { ClipPlayer.shared.levels[id] = bars }
        }
    }
}

/// A clip of a person (from a prototype) or of a label in a meeting.
struct ClipSource: Identifiable, Hashable {
    var id: String
    var url: URL?
    var start: Double
    var end: Double
    var quote: String
    var meetingTitle: String
    var date: Date
}

extension SpeakerIDStore {
    /// Clips of a person: one per meeting, newest first, from their prototypes.
    func clips(for person: UUID, includeExcluded: Bool = true) -> [(ClipSource, VoicePrototype)] {
        let protos = data.prototypes.filter { $0.personID == person && (includeExcluded || !$0.excluded) && !$0.clips.isEmpty }
            .sorted { ($0.pinned ? 0 : 1, $1.meetingDate) < ($1.pinned ? 0 : 1, $0.meetingDate) }
        return protos.compactMap { p in
            let m = meeting(id: p.meetingID, folderName: p.folderName)
            guard let c = p.clips.first(where: { !$0.quote.isEmpty }) ?? p.clips.first else { return nil }
            return (ClipSource(id: "\(p.id)", url: m?.audioURL, start: c.start, end: c.end, quote: c.quote,
                               meetingTitle: m?.title ?? p.meetingTitle, date: p.meetingDate), p)
        }
    }

    /// A clip of one label in one meeting, from the cached voices.
    func clip(meeting: MeetingSummary, label: String) -> ClipSource? {
        guard let id = meetingID(meeting), let v = VoicePrintData.loadVoices(id) else { return nil }
        let cs = v.clusters.filter { $0.label == label && !$0.echo }
        let src = MeetingSource.load(meeting.folder)
        let clips = VoicePrintData.clips(for: cs, all: v.clusters, source: src)
        guard let c = clips.first(where: { !$0.quote.isEmpty }) ?? clips.first else { return nil }
        return ClipSource(id: "\(id)|\(label)", url: meeting.audioURL, start: c.start, end: c.end, quote: c.quote,
                          meetingTitle: meeting.title, date: meeting.createdAt)
    }

    func color(_ p: SpeakerPerson?) -> Color {
        guard let p else { return Theme.Text.secondary }
        return p.isMe ? Theme.Accent.primary : Theme.speakerPalette[p.colorIndex % Theme.speakerPalette.count]
    }
}

// MARK: - Small views

/// Initials in a coloured circle; the microphone for "Me".
struct PersonAvatar: View {
    let name: String
    let color: Color
    var size: CGFloat = 28
    var isMe = false

    var body: some View {
        ZStack {
            Circle().fill(color.gradient)
            if isMe {
                Image(systemName: "mic.fill").font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white)
            } else {
                Text(initials).font(.system(size: size * 0.38, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.75))
        .accessibilityHidden(true)
    }

    private var initials: String {
        name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
}

/// Round play/pause button for a clip.
struct ClipPlayButton: View {
    let clip: ClipSource?
    var size: CGFloat = 26
    var color: Color = Theme.Accent.primary
    @ObservedObject private var player = ClipPlayer.shared

    var body: some View {
        let playing = clip.map { player.isPlaying($0.id) } ?? false
        Button {
            if let c = clip { player.toggle(id: c.id, url: c.url, start: c.start, end: c.end) }
        } label: {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundStyle(.white)
                .offset(x: playing ? 0 : size * 0.03)
                .frame(width: size, height: size)
                .background(Circle().fill(clip?.url == nil ? Theme.Text.muted : color))
        }
        .buttonStyle(.plain)
        .disabled(clip?.url == nil)
        .help(clip?.url == nil ? "This meeting has no audio file" : (playing ? "Stop" : "Play this clip"))
    }
}

/// The clip's real waveform; the played part in the speaker's colour.
struct ClipWaveform: View {
    let id: String
    var color: Color
    var height: CGFloat = 14
    @ObservedObject private var player = ClipPlayer.shared

    var body: some View {
        let bars = player.levels[id] ?? Array(repeating: 0.25, count: 48)
        let progress = player.isPlaying(id) ? player.progress : 0
        GeometryReader { geo in
            let gap: CGFloat = 1.6
            let w = max(1.2, (geo.size.width - gap * CGFloat(bars.count - 1)) / CGFloat(max(1, bars.count)))
            HStack(alignment: .center, spacing: gap) {
                ForEach(Array(bars.enumerated()), id: \.offset) { i, v in
                    Capsule()
                        .fill(Double(i) / Double(bars.count) < progress ? color : Theme.Text.secondary.opacity(0.32))
                        .frame(width: w, height: max(3, v * geo.size.height))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: height)
    }
}

/// ✓ / ✗ for "is this clip them?".
struct VerdictButtons: View {
    var yes: Bool
    var no: Bool
    let onYes: () -> Void
    let onNo: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            circle("checkmark", on: yes, color: Theme.Status.positive, dim: no, help: "Yes, keep this clip in the voice print", action: onYes)
            circle("xmark", on: no, color: Theme.Status.error, dim: yes, help: "No: take it out and flag that line for a new name", action: onNo)
        }
    }

    private func circle(_ icon: String, on: Bool, color: Color, dim: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .heavy))
                .foregroundStyle(on ? .white : (dim ? Theme.Text.muted.opacity(0.5) : Theme.Text.secondary))
                .frame(width: 24, height: 24)
                .background(Circle().fill(on ? color : Theme.Surface.control))
                .overlay(Circle().strokeBorder(on ? .clear : Theme.Border.control.opacity(dim ? 0.5 : 1), lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// One clip row: play, the line itself, where it came from; the waveform only while it plays.
struct ClipRow: View {
    let clip: ClipSource
    let color: Color
    var pinned = false
    var excluded = false
    var note: String?
    let onYes: () -> Void
    let onNo: () -> Void
    @ObservedObject private var player = ClipPlayer.shared

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ClipPlayButton(clip: clip, size: 26, color: color)
            VStack(alignment: .leading, spacing: 3) {
                Text(clip.quote.isEmpty ? "(no words in this stretch)" : "“\(clip.quote)”")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(excluded ? Theme.Text.secondary : Theme.Text.primary)
                    .strikethrough(excluded, color: Theme.Text.muted)
                if player.isPlaying(clip.id) {
                    HStack(spacing: 8) {
                        ClipWaveform(id: clip.id, color: color).frame(width: 170)
                        Text("\(Format.duration(player.elapsed)) / \(Format.duration(clip.end - clip.start))")
                            .font(.caption.monospacedDigit()).foregroundStyle(Theme.Text.secondary)
                    }
                } else {
                    Text(note ?? "\(clip.meetingTitle) · \(PeopleFormat.shortDate(clip.date))")
                        .font(.caption).foregroundStyle(note == nil ? Theme.Text.secondary : Theme.Status.warning).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            VerdictButtons(yes: pinned, no: excluded, onYes: onYes, onNo: onNo)
        }
        .padding(.vertical, 2)
    }
}

/// Collapsed/expanded disclosure row with its answer as a summary.
struct DisclosureRow: View {
    let title: String
    let summary: String
    @Binding var expanded: Bool

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.Text.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 12)
                Text(title).foregroundStyle(Theme.Text.primary)
                Spacer()
                Text(summary).foregroundStyle(Theme.Text.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// "6 of 10" as one ring.
struct ProgressRing: View {
    let value: Double
    let label: String
    var color: Color = Theme.Status.warning

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: 5)
            Circle().trim(from: 0, to: max(0.001, min(1, value))).stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(label).font(.system(size: 12, weight: .bold, design: .rounded)).minimumScaleFactor(0.7)
        }
        .frame(width: 46, height: 46)
    }
}

/// Shimmering placeholder bar for skeleton loading.
struct SkeletonBar: View {
    var width: CGFloat
    var height: CGFloat = 9
    @State private var phase = 0.0

    var body: some View {
        Capsule()
            .fill(LinearGradient(colors: [Color.primary.opacity(0.07), Color.primary.opacity(0.13), Color.primary.opacity(0.07)],
                                 startPoint: UnitPoint(x: phase - 0.5, y: 0), endPoint: UnitPoint(x: phase + 0.5, y: 0)))
            .frame(width: width, height: height)
            .onAppear { withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1.5 } }
    }
}

struct SkeletonPersonRow: View {
    var w: CGFloat
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Color.primary.opacity(0.08)).frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 6) {
                SkeletonBar(width: w, height: 10)
                SkeletonBar(width: w * 0.6, height: 7)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

enum PeopleFormat {
    static func shortDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) ? "MMM d" : "MMM d, yyyy"
        return f.string(from: d)
    }

    static func longDay(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEEE, MMMM d"
        return f.string(from: d)
    }

    static func pronoun(_ p: SpeakerPerson) -> String { "their" }
}
