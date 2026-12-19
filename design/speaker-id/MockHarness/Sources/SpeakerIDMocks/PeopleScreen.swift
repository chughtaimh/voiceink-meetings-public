import SwiftUI

// People page. Design rule (user, 2026-12-14): keep it as calm as the rest of
// the app. One fact per row, one decision per card, details behind
// disclosure rows, actions behind a "…" menu.

// MARK: - Shared Speaker ID components

struct ReadinessPill: View {
    let readiness: Readiness
    var body: some View {
        Pill(text: readiness.title, color: readiness.color, systemImage: readiness.icon)
    }
}

/// ✓ / ✗ buttons for "is this clip them?".
struct VerdictButtons: View {
    let verdict: Clip.Verdict
    var body: some View {
        HStack(spacing: 6) {
            circle("checkmark", on: verdict == .yes, color: Theme.Status.positive, dim: verdict == .no)
            circle("xmark", on: verdict == .no, color: Theme.Status.error, dim: verdict == .yes)
        }
    }

    private func circle(_ icon: String, on: Bool, color: Color, dim: Bool) -> some View {
        Image(systemName: icon)
            .font(.system(size: 10.5, weight: .heavy))
            .foregroundStyle(on ? .white : (dim ? Theme.Text.muted.opacity(0.5) : Theme.Text.secondary))
            .frame(width: 24, height: 24)
            .background(Circle().fill(on ? color : Color.white.opacity(0.9)))
            .overlay(Circle().strokeBorder(on ? .clear : Color.black.opacity(dim ? 0.06 : 0.13), lineWidth: 0.75))
            .shadow(color: .black.opacity(on ? 0 : 0.05), radius: 1, y: 0.5)
    }
}

/// One clip: play, the line itself, where it's from. The waveform only
/// appears while the clip plays (progressive disclosure).
struct ClipRow: View {
    let clip: Clip
    var color: Color
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            PlayButton(playing: clip.playing != nil, size: 26, color: color)
            VStack(alignment: .leading, spacing: 3) {
                Text("“\(clip.quote)”")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(clip.verdict == .no ? Theme.Text.secondary : Theme.Text.primary)
                if let p = clip.playing {
                    HStack(spacing: 8) {
                        Waveform(seed: clip.seed, bars: 56, progress: p, color: color, height: 14).frame(width: 170)
                        Text("0:03 / \(clip.length)").font(.caption.monospacedDigit()).foregroundStyle(Theme.Text.secondary)
                    }
                } else {
                    Text("\(clip.meeting) · \(clip.date)").font(.caption).foregroundStyle(Theme.Text.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            VerdictButtons(verdict: clip.verdict)
        }
        .padding(.vertical, 2)
    }
}

/// A collapsed (or expanded) disclosure row, like Xero's "History and notes".
struct DisclosureRow: View {
    let title: String
    let summary: String
    var expanded = false
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.Text.secondary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .frame(width: 12)
            Text(title)
            Spacer()
            Text(summary).foregroundStyle(Theme.Text.secondary)
        }
    }
}

// MARK: - People list column

struct PersonRow: View {
    let person: Person
    var selected = false

    var body: some View {
        let fg2: Color = selected ? Theme.Text.onAccent.opacity(0.85) : Theme.Text.secondary
        HStack(spacing: 10) {
            Avatar(name: person.name, color: person.color, size: 28, isMe: person.readiness == .me)
                .overlay(Circle().strokeBorder(selected ? Color.white.opacity(0.7) : .clear, lineWidth: 1.5))
            VStack(alignment: .leading, spacing: 2) {
                Text(person.readiness == .me ? "Me" : person.name).font(.body.weight(.semibold)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(fg2).lineLimit(1)
            }
            Spacer(minLength: 4)
            if person.readiness == .me || person.approved {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 14))
                    .foregroundStyle(selected ? Color.white : Theme.Status.positive)
            }
        }
        .foregroundStyle(selected ? Theme.Text.onAccent : Theme.Text.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).fill(selected ? Theme.Accent.primary : .clear))
    }

    private var subtitle: String {
        switch person.readiness {
        case .me: return "Your microphone"
        case .needsAudio: return "\(person.meetings) of 3 meetings"
        default: return "\(person.meetings) meetings · \(person.lastHeard)"
        }
    }
}

/// Appears only when something needs the user; quiet single line.
struct ReviewRow: View {
    var selected = false
    var count = 5
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(selected ? .white : Theme.Accent.primary)
                .frame(width: 28, height: 28)
            Text("\(count) to review").font(.body.weight(.semibold))
            Spacer()
            Circle().fill(selected ? Color.white : Theme.Accent.primary).frame(width: 7, height: 7)
        }
        .foregroundStyle(selected ? Theme.Text.onAccent : Theme.Text.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).fill(selected ? Theme.Accent.primary : Theme.Accent.fill))
    }
}

struct PeopleRows: View {
    var selectedName: String?
    var reviewSelected = false
    var showReview = true
    private func section(_ r: Readiness) -> [Person] { MockData.people.filter { $0.readiness == r } }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showReview { ReviewRow(selected: reviewSelected).padding(.bottom, 6) }
            ForEach(section(.me)) { PersonRow(person: $0, selected: $0.name == selectedName) }
            ListSectionHeader(title: "Recognized", trailing: "7")
            ForEach(section(.ready) + section(.suggest)) { PersonRow(person: $0, selected: $0.name == selectedName) }
            ListSectionHeader(title: "Still learning", trailing: "6")
            ForEach(section(.needsAudio)) { PersonRow(person: $0, selected: $0.name == selectedName) }
        }
        .padding(.horizontal, 8)
    }
}

struct PeopleListColumn: View {
    var selectedName: String? = "Maya Lin"
    var reviewSelected = false
    var scroll: CGFloat = 0
    var body: some View {
        VStack(spacing: 0) {
            ColumnTitle(title: "People", icon: "arrow.triangle.2.circlepath")
            HStack {
                Text("14 people · voice prints stay on this Mac").font(.caption).foregroundStyle(Theme.Text.secondary)
                Spacer()
            }
            .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 10)
            ScrollClip(offset: scroll) { PeopleRows(selectedName: selectedName, reviewSelected: reviewSelected) }
        }
        .frame(width: 300)
    }
}

// MARK: - Person detail

struct PersonHeader: View {
    let person: Person
    let meta: String
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Avatar(name: person.name, color: person.color, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(person.name).font(.title.weight(.bold))
                Text(meta).font(.callout).foregroundStyle(Theme.Text.secondary)
            }
            Spacer(minLength: 8)
            GlassIconButton(systemImage: "ellipsis")
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
        .padding(.bottom, 16)
    }
}

/// The one decision on the page.
struct ApprovalCard: View {
    var title = "Name Maya automatically"
    var detail = "99.8% sure on her past meetings. Below 99.5% you get a suggestion instead."
    var isOn = true
    var enabled = true
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 20))
                .foregroundStyle(enabled ? Theme.Status.positive : Theme.Text.muted)
            RowLabel(title: title, detail: detail)
            Spacer(minLength: 12)
            MockSwitch(isOn: isOn, enabled: enabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .groupedCard()
    }
}

struct ClipsSection: View {
    let firstName: String
    let clips: [Clip]
    let color: Color
    var footer: String? = nil
    var body: some View {
        SettingsSection(
            title: "Is this \(firstName)?",
            footer: footer,
            content: { ForEach(clips) { ClipRow(clip: $0, color: color) } },
            accessory: { Text("Other clips").font(.callout).foregroundStyle(Theme.Accent.primary) })
    }
}

struct DetailsSection: View {
    var expanded = false
    var body: some View {
        SettingsSection("Details") {
            DisclosureRow(title: "How her voice print was built", summary: "7 meetings · 148 min", expanded: expanded)
            if expanded {
                ForEach(MockData.mayaSources) { s in
                    HStack(spacing: 10) {
                        MockCheckbox(isOn: s.included).padding(.leading, 22)
                        Text(s.meeting).lineLimit(1).foregroundStyle(s.included ? Theme.Text.primary : Theme.Text.secondary)
                        if let r = s.reason {
                            Text(r).font(.subheadline).foregroundStyle(Theme.Status.warning).lineLimit(1)
                        }
                        Spacer()
                        Text(s.included ? "\(s.minutes) min" : "").font(.callout.monospacedDigit()).foregroundStyle(Theme.Text.secondary)
                        Text(s.date).font(.callout).foregroundStyle(Theme.Text.secondary).frame(width: 46, alignment: .trailing)
                    }
                }
            }
            DisclosureRow(title: "How sure it has to be", summary: "14 right · 0 wrong", expanded: expanded)
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    TierScale(marker: 0.998, markerLabel: "Maya: 99.8%")
                    Text("Named automatically only at 99.5% or more: on your own past meetings, at most 1 wrong name in 200. From 80% it’s a suggestion you confirm. Below that, the speaker stays “Speaker A”.")
                        .font(.subheadline).foregroundStyle(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 22)
                .padding(.vertical, 4)
            }
        }
    }
}

struct TierScale: View {
    var marker: Double? = nil
    var markerLabel: String = ""
    private func x(_ v: Double, _ w: CGFloat) -> CGFloat {
        if v < 0.8 { return w * 0.40 * v / 0.8 }
        if v < 0.995 { return w * (0.40 + 0.38 * (v - 0.8) / 0.195) }
        return w * (0.78 + 0.22 * (v - 0.995) / 0.005)
    }
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack(alignment: .topLeading) {
                HStack(spacing: 2) {
                    UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 4).fill(Color.primary.opacity(0.10)).frame(width: w * 0.40 - 2)
                    Rectangle().fill(Color(nsColor: .systemBlue).opacity(0.45)).frame(width: w * 0.38 - 2)
                    UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4).fill(Theme.Status.positive.opacity(0.8))
                }
                .frame(height: 8)
                .offset(y: 20)
                Text("Stays “Speaker A”").font(.caption2).foregroundStyle(Theme.Text.secondary).fixedSize().offset(x: 0, y: 32)
                Text("Suggested · 80%+").font(.caption2).foregroundStyle(Theme.Text.secondary).fixedSize().offset(x: w * 0.40, y: 32)
                Text("Named · 99.5%+").font(.caption2).foregroundStyle(Theme.Text.secondary).fixedSize().offset(x: w * 0.78, y: 32)
                if let marker {
                    VStack(spacing: 1) {
                        Text(markerLabel).font(.caption.weight(.semibold)).fixedSize()
                        Image(systemName: "arrowtriangle.down.fill").font(.system(size: 7))
                    }
                    .frame(width: 120)
                    .offset(x: min(w - 120, x(marker, w) - 60), y: 0)
                }
            }
        }
        .frame(height: 46)
    }
}

/// The "…" menu (rename, merge, forget), drawn open.
struct ActionsMenu: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            item("Rename Everywhere…", "pencil")
            item("Merge With…", "arrow.triangle.merge")
            item("Find in Past Meetings…", "magnifyingglass")
            Rectangle().fill(Theme.Border.control.opacity(0.6)).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 10)
            item("Forget Voice Print…", "trash", destructive: true)
        }
        .padding(.vertical, 5)
        .frame(width: 220)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(white: 0.985)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
    }

    private func item(_ t: String, _ icon: String, destructive: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 16)
            Text(t)
            Spacer()
        }
        .font(.system(size: 13))
        .foregroundStyle(destructive ? Theme.Status.error : Theme.Text.primary)
        .padding(.horizontal, 12)
        .frame(height: 24)
    }
}

struct PersonDetail: View {
    var expanded = false
    var menuOpen = false
    var scroll: CGFloat = 0
    var body: some View {
        VStack(spacing: 0) {
            PersonHeader(person: MockData.person("Maya Lin"), meta: "7 meetings · last heard Friday, December 11")
            ScrollClip(offset: scroll) {
                VStack(alignment: .leading, spacing: 22) {
                    ApprovalCard()
                    ClipsSection(firstName: "Maya", clips: Array(MockData.mayaClips.prefix(3)), color: MockData.person("Maya Lin").color,
                                 footer: expanded ? nil : "✓ keeps a clip in her voice print. ✗ takes it out and flags that line for a new name.")
                    DetailsSection(expanded: expanded)
                }
                .padding(.horizontal, 24)
                .padding(.top, 2)
                .padding(.bottom, 24)
            }
        }
        .overlay(alignment: .topTrailing) {
            if menuOpen { ActionsMenu().padding(.top, 62).padding(.trailing, 24) }
        }
    }
}

struct PeopleScreen: View {
    var expanded = false
    var menuOpen = false
    var scroll: CGFloat = 0
    var body: some View {
        MockWindow(page: .people, reviewDot: true) {
            HStack(spacing: 0) {
                PeopleListColumn()
                Rectangle().fill(Theme.Border.control.opacity(0.5)).frame(width: 1)
                PersonDetail(expanded: expanded, menuOpen: menuOpen, scroll: scroll)
            }
        }
    }
}
