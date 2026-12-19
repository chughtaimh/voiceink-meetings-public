import SwiftUI

// The app's window frame, sidebar and Meetings list, rebuilt from
// MainWindow.swift / MeetingsView.swift with the new "People" sidebar item.

enum MockPage: String, CaseIterable {
    case record = "Record", importFile = "Import", meetings = "Meetings", people = "People", settings = "Settings"

    var icon: String {
        switch self {
        case .record: return "record.circle"
        case .importFile: return "square.and.arrow.down.fill"
        case .meetings: return "doc.text.fill"
        case .people: return "person.2.fill"
        case .settings: return "gearshape.fill"
        }
    }

    var tint: Color {
        switch self {
        case .record: return Theme.Sidebar.record
        case .importFile: return Color(nsColor: .systemTeal)
        case .meetings: return Theme.Sidebar.meetings
        case .people: return Theme.Sidebar.people
        case .settings: return Theme.Sidebar.settings
        }
    }
}

enum WindowSize {
    static let width: CGFloat = 1180
    static let height: CGFloat = 800
}

/// Whole app window: traffic lights, sidebar, content.
struct MockWindow<Content: View>: View {
    var page: MockPage
    var peopleBadge: String? = "14"
    var reviewDot = false
    var height: CGFloat = WindowSize.height
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 0) {
            MockSidebar(page: page, peopleBadge: peopleBadge, reviewDot: reviewDot)
                .zIndex(1)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: WindowSize.width, height: height)
        .background(Theme.Surface.window)
        .overlay(alignment: .topLeading) { TrafficLights().padding(.leading, 10).padding(.top, 9) }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5))
    }
}

struct TrafficLights: View {
    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { _ in
                Circle().fill(Color.black.opacity(0.13))
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                    .frame(width: 12, height: 12)
            }
        }
    }
}

struct MockSidebar: View {
    let page: MockPage
    var peopleBadge: String?
    var reviewDot = false

    var body: some View {
        VStack(spacing: 0) {
            SearchFieldMock()
                .padding(.horizontal, 10)
                .padding(.top, 40)
                .padding(.bottom, 12)
            VStack(spacing: 3) {
                row(.record, badge: nil)
                row(.importFile, badge: nil)
                row(.meetings, badge: "408")
                row(.people, badge: peopleBadge, dot: reviewDot)
            }
            .padding(.horizontal, 10)
            Spacer(minLength: 16)
            row(.settings, badge: nil)
                .padding(.horizontal, 10)
                .padding(.bottom, 14)
        }
        .frame(width: 220)
        .frame(maxHeight: .infinity)
        .background {
            let shape = UnevenRoundedRectangle(bottomTrailingRadius: 14, topTrailingRadius: 14, style: .continuous)
            shape.fill(Theme.Surface.sidebar)
                .overlay(shape.stroke(Theme.Border.control.opacity(0.55), lineWidth: 1))
        }
    }

    private func row(_ p: MockPage, badge: String?, dot: Bool = false) -> some View {
        let selected = p == page
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
        return HStack(spacing: 9) {
            IconTile(systemName: p.icon, background: p.tint)
            Text(p.rawValue).font(.body.weight(selected ? .semibold : .medium)).lineLimit(1)
            Spacer(minLength: 0)
            if dot && !selected {
                Circle().fill(selected ? Color.white : Theme.Accent.primary).frame(width: 7, height: 7)
            }
            if let badge {
                Text(badge)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(selected ? Theme.Text.onAccent.opacity(0.85) : Theme.Text.secondary)
            }
        }
        .foregroundStyle(selected ? Theme.Text.onAccent : Theme.Text.primary)
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(height: 38)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            shape.fill(selected ? Theme.Accent.primary : .clear)
                .overlay { shape.strokeBorder(selected ? Color.white.opacity(0.18) : .clear, lineWidth: 1) }
        }
    }
}

struct SearchFieldMock: View {
    var placeholder = "Search meetings"
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.body.weight(.semibold)).foregroundStyle(Theme.Text.secondary)
            Text(placeholder).font(.body.weight(.medium)).foregroundStyle(Theme.Text.muted)
            Spacer()
            Text(verbatim: "⌘F")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(Theme.Surface.subtle, in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).fill(Theme.Surface.subtle))
    }
}

/// The column header used by Meetings (and now People): large title + icon button.
struct ColumnTitle: View {
    let title: String
    var icon: String = "arrow.clockwise"
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.largeTitle.weight(.bold))
            Spacer()
            GlassIconButton(systemImage: icon)
        }
        .padding(.horizontal, 18)
        .padding(.top, 20)
    }
}

/// A day/section header in a list column (MeetingsView.DayHeader).
struct ListSectionHeader: View {
    let title: String
    var trailing: String?
    var body: some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold))
            Spacer()
            if let trailing { Text(trailing).font(.caption).foregroundStyle(Theme.Text.secondary) }
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

// MARK: - Meetings list (left column of the Meetings page)

struct MockMeeting: Identifiable {
    let id = UUID()
    let title: String
    let time: String
    let duration: String
    let speakers: String
    var own = true
}

struct MeetingRowMock: View {
    let m: MockMeeting
    let selected: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(m.title).font(.body.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 4)
                Text(m.time).font(.caption.monospacedDigit())
                    .foregroundStyle(selected ? Theme.Text.onAccent.opacity(0.85) : Theme.Text.secondary)
            }
            HStack(spacing: 6) {
                Image(systemName: "clock").font(.caption2)
                Text(m.duration)
                Image(systemName: "person.2").font(.caption2)
                Text(m.speakers).lineLimit(1)
                Spacer(minLength: 0)
                if m.own { Image(systemName: "waveform").font(.caption2) }
            }
            .font(.caption)
            .foregroundStyle(selected ? Theme.Text.onAccent.opacity(0.85) : Theme.Text.secondary)
        }
        .foregroundStyle(selected ? Theme.Text.onAccent : Theme.Text.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).fill(selected ? Theme.Accent.primary : .clear))
    }
}

struct MeetingsListMock: View {
    var selectedTitle: String
    var body: some View {
        VStack(spacing: 0) {
            ColumnTitle(title: "Meetings")
            MockSegmented(items: ["All", "VoiceInk Meetings", "Meeting Scribe", "ChatGPT"])
                .padding(.horizontal, 16).padding(.top, 10)
            HStack {
                Text("408 meetings · 237 h 31 min").font(.caption).foregroundStyle(Theme.Text.secondary)
                Spacer()
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
            ScrollClip { VStack(alignment: .leading, spacing: 2) {
                ListSectionHeader(title: "Today", trailing: "55 min")
                ForEach(MockData.todayMeetings) { MeetingRowMock(m: $0, selected: $0.title == selectedTitle) }
                ListSectionHeader(title: "Friday, December 11", trailing: "3 h 4 min")
                ForEach(MockData.fridayMeetings) { MeetingRowMock(m: $0, selected: $0.title == selectedTitle) }
            }
            .padding(.horizontal, 8) }
        }
        .frame(width: 330)
        .frame(maxHeight: .infinity, alignment: .top)
        .clipped()
    }
}

/// The app's PlayerBar at rest (drawn).
struct PlayerBarMock: View {
    var current = "0:00"
    var total = "27:14"
    var progress: Double = 0
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "play.fill")
                .font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                .frame(width: 34, height: 34).background(Circle().fill(Theme.Accent.primary))
            GlassIconButton(systemImage: "gobackward.15", size: 26)
            GlassIconButton(systemImage: "goforward.15", size: 26)
            Text(current).font(.caption.monospacedDigit()).foregroundStyle(Theme.Text.secondary).frame(width: 56, alignment: .trailing)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1)).frame(height: 4)
                    Capsule().fill(Theme.Accent.primary).frame(width: g.size.width * progress, height: 4)
                    Circle().fill(.white).frame(width: 16, height: 16)
                        .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                        .offset(x: g.size.width * progress - 8 + (progress == 0 ? 8 : 0))
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 20)
            Text(total).font(.caption.monospacedDigit()).foregroundStyle(Theme.Text.secondary).frame(width: 56, alignment: .leading)
            HStack(spacing: 3) {
                Text("1×").font(.caption.weight(.semibold).monospacedDigit())
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            Image(systemName: "text.line.first.and.arrowtriangle.forward")
                .font(.system(size: 12)).frame(width: 34, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.1)))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .groupedCard(cornerRadius: Theme.Radius.large)
    }
}
