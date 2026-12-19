import SwiftUI

// Record screen mock, matching Sources/VoiceInkMeetings/UI/RecordView.swift
// using the MockHarness palette, chrome, and fictional MockData cast.

struct RecordScreen: View {
    var isRecording: Bool = true
    var elapsed: String = "14:28"
    var micDb: Float = -14
    var systemDb: Float = -21

    var body: some View {
        MockWindow(page: .record) {
            VStack(spacing: 0) {
                ScreenHeader(
                    title: "Record",
                    subtitle: "Your mic and the call audio, transcribed on this Mac.",
                    trailing: { EmptyView() }
                )
                .frame(maxWidth: SettingsLayout.maxContentWidth + SettingsLayout.pageInset * 2)

                ScrollClip(offset: 0) {
                    VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
                        hero
                        stats
                        recent
                    }
                    .frame(maxWidth: SettingsLayout.maxContentWidth, alignment: .topLeading)
                    .padding(.horizontal, SettingsLayout.pageInset)
                    .padding(.top, 6)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
            }
        }
    }

    private var hero: some View {
        HStack(spacing: 28) {
            MockRecordButton(isRecording: isRecording)

            VStack(alignment: .leading, spacing: 10) {
                Text(isRecording ? "Recording" : "Ready to record")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.Text.primary)

                Text(elapsed)
                    .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(isRecording ? Theme.Text.primary : Theme.Text.muted)

                VStack(alignment: .leading, spacing: 6) {
                    MockLevelMeter(label: "You (microphone)", icon: "mic.fill", db: micDb, active: isRecording)
                    MockLevelMeter(label: "Call audio (this Mac)", icon: "speaker.wave.2.fill", db: systemDb, active: isRecording)
                }
                .frame(maxWidth: 380)

                HStack(spacing: 8) {
                    MockKeycapRow(tokens: ["⌃", "⌥", "⌘", "M"], compact: true)
                    Text(isRecording ? "to stop, from any app" : "to start, from any app")
                        .font(.callout)
                        .foregroundStyle(Theme.Text.secondary)
                    if isRecording {
                        Spacer(minLength: 16)
                        MockButton(title: "Discard", kind: .destructive)
                    }
                }
                .frame(maxWidth: 420, alignment: .leading)
            }

            Spacer(minLength: 0)

            VStack(alignment: .trailing, spacing: 6) {
                Pill(text: "On-device", color: Theme.Status.positive, systemImage: "lock.shield.fill")
                Text("Dual-track · 48 kHz")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.secondary)
            }
            .padding(.top, 4)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupedCard()
    }

    private var stats: some View {
        HStack(spacing: 14) {
            MockStatTile(title: "This week", value: "9", detail: "4 h 18 min", tint: Theme.Sidebar.record)
            MockStatTile(title: "This month", value: "34", detail: "18 h 42 min", tint: .indigo)
            MockStatTile(title: "All meetings", value: "408", detail: "237 h 31 min", tint: Theme.Sidebar.meetings)
        }
    }

    private var recentItems: [(day: String, meeting: MockMeeting)] {
        let today = MockData.todayMeetings.map { ("Today", $0) }
        let friday = MockData.fridayMeetings.prefix(3).map { ("Fri, Dec 11", $0) }
        return today + friday
    }

    private var recent: some View {
        SettingsSection(title: "Recent meetings") {
            ForEach(Array(recentItems.enumerated()), id: \.offset) { _, entry in
                let m = entry.meeting
                HStack(spacing: 12) {
                    IconTile(systemName: m.own ? "waveform" : "doc.text", background: m.own ? Theme.Sidebar.record : Theme.Status.neutral, size: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.title)
                            .foregroundStyle(Theme.Text.primary)
                            .lineLimit(1)
                        Text("\(entry.day) · \(m.time) · \(m.duration)")
                            .font(.subheadline)
                            .foregroundStyle(Theme.Text.secondary)
                    }
                    Spacer(minLength: 12)
                    Text(m.speakers)
                        .font(.subheadline)
                        .foregroundStyle(Theme.Text.secondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        } accessory: {
            MockButton(title: "Show All")
        }
    }
}

private struct MockRecordButton: View {
    let isRecording: Bool

    var body: some View {
        ZStack {
            if isRecording {
                Circle()
                    .stroke(Theme.Status.error.opacity(0.22), lineWidth: 10)
                    .scaleEffect(1.12)
            }
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color(red: 1, green: 0.38, blue: 0.33), Color(red: 0.86, green: 0.2, blue: 0.18)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
                .shadow(color: Theme.Status.error.opacity(0.32), radius: 10, y: 4)
            RoundedRectangle(cornerRadius: isRecording ? 8 : 30, style: .continuous)
                .fill(.white)
                .frame(width: isRecording ? 34 : 40, height: isRecording ? 34 : 40)
        }
        .frame(width: 112, height: 112)
    }
}

private struct MockLevelMeter: View {
    let label: String
    let icon: String
    let db: Float
    let active: Bool

    private var fraction: CGFloat { CGFloat(max(0, min(1, (db + 60) / 60))) }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(Theme.Text.secondary)
                .frame(width: 16)
            Text(label)
                .font(.caption)
                .foregroundStyle(Theme.Text.secondary)
                .frame(width: 140, alignment: .leading)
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
        }
    }
}

private struct MockStatTile: View {
    let title: String
    let value: String
    let detail: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 8, height: 8)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.Text.secondary)
            }
            Text(value)
                .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(Theme.Text.primary)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(Theme.Text.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupedCard()
    }
}

private struct MockKeycapRow: View {
    let tokens: [String]
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, t in
                Text(t)
                    .font(.system(compact ? .caption : .subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.Text.primary)
                    .padding(.horizontal, compact ? 4 : 5)
                    .frame(minWidth: compact ? 16 : 20, minHeight: compact ? 14 : 18)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.white)
                            .shadow(color: Color(nsColor: .systemGray).opacity(0.6), radius: 0, y: 1)
                    )
            }
        }
        .padding(compact ? 2 : 3)
        .frame(minHeight: compact ? 20 : 24)
        .fixedSize()
        .background(
            RoundedRectangle(cornerRadius: compact ? 5 : 7, style: .continuous)
                .fill(Theme.Surface.subtle)
        )
    }
}
