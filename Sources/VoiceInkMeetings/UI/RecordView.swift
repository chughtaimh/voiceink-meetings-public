import AVFoundation
import SwiftUI

struct RecordView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var library: Library
    @EnvironmentObject var nav: Navigation
    @ObservedObject private var hotkeys = HotkeyCenter.shared
    @State private var confirmDiscard = false

    var body: some View {
        SettingsPage(title: "Record", subtitle: "Your mic and the call audio, transcribed on this Mac.") {
            hero
            if let w = state.warning { Banner(icon: "exclamationmark.triangle.fill", tint: Theme.Status.warning, text: w) }
            if let e = state.lastError {
                Banner(icon: "xmark.octagon.fill", tint: Theme.Status.error, text: e) { state.lastError = nil }
            }
            if state.pendingCount > 0 && !state.isProcessing { pendingCard }
            stats
            recent
        }
        .confirmationDialog("Discard this recording?", isPresented: $confirmDiscard) {
            Button("Discard Recording", role: .destructive) { state.discard() }
        } message: {
            Text("The audio is deleted and nothing is transcribed.")
        }
    }

    // MARK: Hero

    private var hero: some View {
        HStack(spacing: 28) {
            RecordButton(isRecording: state.isRecording) { state.toggle() }

            VStack(alignment: .leading, spacing: 10) {
                Text(heroTitle)
                    .font(.title2.weight(.semibold))
                Text(Format.duration(state.elapsed))
                    .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(state.isRecording ? Theme.Text.primary : Theme.Text.muted)
                VStack(alignment: .leading, spacing: 6) {
                    LevelMeter(label: "You (microphone)", icon: "mic.fill", db: state.micLevel, active: state.isRecording)
                    LevelMeter(label: "Call audio (this Mac)", icon: "speaker.wave.2.fill", db: state.systemLevel, active: state.isRecording)
                }
                .frame(maxWidth: 360)
                HStack(spacing: 8) {
                    if let combo = hotkeys.combo(for: .toggle) {
                        KeycapRow(tokens: combo.tokens, compact: true)
                        Text(state.isRecording ? "to stop, from any app" : "to start, from any app")
                            .font(.callout).foregroundStyle(Theme.Text.secondary)
                    } else {
                        Button("Set a shortcut…") { nav.page = .settings }.glassSecondaryButton()
                    }
                    if state.isRecording {
                        Spacer(minLength: 12)
                        Button("Discard", role: .destructive) { confirmDiscard = true }.glassSecondaryButton()
                    }
                }
            }
            Spacer(minLength: 0)
            if let msg = state.processingMessage {
                ProcessingBadge(message: msg, queued: state.queuedCount)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupedCard()
    }

    private var heroTitle: String {
        state.isRecording ? "Recording" : (state.isProcessing ? "Ready for the next meeting" : "Ready to record")
    }

    private var pendingCard: some View {
        SettingsSection(title: "Not transcribed yet", footer: "Left over from a quit, a crash or a failed run. The audio is safe.") {
            HStack {
                RowLabel(
                    title: "\(state.pendingCount) recording\(state.pendingCount == 1 ? "" : "s") waiting",
                    detail: TranscriptStore.stagingRoot.path)
                Spacer()
                Button("Transcribe Now") { state.processPending() }.glassPrimaryButton()
            }
        } accessory: {
            EmptyView()
        }
    }

    // MARK: Stats

    private var stats: some View {
        let cal = Calendar.current
        let now = Date()
        let week = library.meetings.filter { cal.isDate($0.createdAt, equalTo: now, toGranularity: .weekOfYear) }
        let month = library.meetings.filter { cal.isDate($0.createdAt, equalTo: now, toGranularity: .month) }
        return HStack(spacing: 14) {
            StatTile(title: "This week", value: "\(week.count)", detail: Format.spokenDuration(week.reduce(0) { $0 + $1.duration }), tint: Theme.Sidebar.record)
            StatTile(title: "This month", value: "\(month.count)", detail: Format.spokenDuration(month.reduce(0) { $0 + $1.duration }), tint: .indigo)
            StatTile(title: "All meetings", value: "\(library.meetings.count)", detail: Format.spokenDuration(library.meetings.reduce(0) { $0 + $1.duration }), tint: Theme.Sidebar.meetings)
        }
    }

    // MARK: Recent

    private var recent: some View {
        SettingsSection(title: "Recent meetings") {
            if library.meetings.isEmpty {
                Text(library.isLoading ? "Loading…" : "No meetings yet. Press Record when your next meeting starts.")
                    .foregroundStyle(Theme.Text.secondary)
            }
            ForEach(library.meetings.prefix(5)) { m in
                Button {
                    nav.selectedMeetingID = m.id
                    nav.page = .meetings
                } label: {
                    HStack(spacing: 12) {
                        IconTile(systemName: m.isOwn ? "waveform" : "doc.text", background: m.isOwn ? Theme.Sidebar.record : Theme.Status.neutral, size: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.title).lineLimit(1)
                            Text("\(Format.dayTitle(m.createdAt)) · \(Format.time(m.createdAt)) · \(Format.spokenDuration(m.duration))")
                                .font(.subheadline).foregroundStyle(Theme.Text.secondary)
                        }
                        Spacer()
                        Text(m.speakerNames.prefix(3).joined(separator: ", "))
                            .font(.subheadline).foregroundStyle(Theme.Text.secondary).lineLimit(1)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } accessory: {
            Button("Show All") { nav.page = .meetings }.glassSecondaryButton()
        }
    }
}

struct RecordButton: View {
    let isRecording: Bool
    let action: () -> Void
    @State private var pulse = false
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(Theme.Status.error.opacity(isRecording ? 0.35 : 0), lineWidth: 10)
                    .scaleEffect(pulse ? 1.18 : 1)
                    .opacity(pulse ? 0 : 1)
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 1, green: 0.38, blue: 0.33), Color(red: 0.86, green: 0.2, blue: 0.18)],
                            startPoint: .top, endPoint: .bottom))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
                    .shadow(color: Theme.Status.error.opacity(hover ? 0.45 : 0.25), radius: hover ? 14 : 8, y: 4)
                RoundedRectangle(cornerRadius: isRecording ? 8 : 30, style: .continuous)
                    .fill(.white)
                    .frame(width: isRecording ? 34 : 40, height: isRecording ? 34 : 40)
            }
            .frame(width: 112, height: 112)
            .contentShape(Circle())
            .animation(.spring(duration: 0.3), value: isRecording)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(isRecording ? "Stop and transcribe" : "Start recording")
        .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")
        .onChange(of: isRecording, initial: true) { _, rec in
            pulse = false
            if rec { withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { pulse = true } }
        }
    }
}

struct LevelMeter: View {
    let label: String
    let icon: String
    let db: Float
    let active: Bool

    private var fraction: CGFloat { CGFloat(max(0, min(1, (db + 60) / 60))) }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.caption).foregroundStyle(Theme.Text.secondary).frame(width: 16)
            Text(label).font(.caption).foregroundStyle(Theme.Text.secondary).frame(width: 140, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.Surface.card)
                    Capsule()
                        .fill(LinearGradient(colors: [.green, .yellow, .orange], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width)
                        .mask(alignment: .leading) {
                            Capsule().frame(width: active ? geo.size.width * fraction : 0)
                        }
                }
            }
            .frame(height: 6)
            .animation(.linear(duration: 0.1), value: fraction)
        }
    }
}

struct ProcessingBadge: View {
    let message: String
    let queued: Int
    var body: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.large)
            Text(message).font(.callout.weight(.medium)).multilineTextAlignment(.center)
            if queued > 0 {
                Text("\(queued) more waiting").font(.caption).foregroundStyle(Theme.Text.secondary)
            }
        }
        .frame(width: 190)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous).fill(Theme.Surface.subtle))
    }
}

struct StatTile: View {
    let title: String
    let value: String
    let detail: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 8, height: 8)
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.Text.secondary)
            }
            Text(value).font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
            Text(detail).font(.subheadline).foregroundStyle(Theme.Text.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupedCard()
    }
}

struct Banner: View {
    let icon: String
    let tint: Color
    let text: String
    var onClose: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let onClose { GlassIconButton(systemImage: "xmark", help: "Dismiss", size: 22, action: onClose) }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous).fill(tint.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous).strokeBorder(tint.opacity(0.3), lineWidth: 1))
    }
}
