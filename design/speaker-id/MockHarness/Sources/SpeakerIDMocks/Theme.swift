import AppKit
import SwiftUI

// Copied from Sources/VoiceInkMeetings/UI/Theme.swift (design tokens, layout
// constants, Pill, IconTile, RowLabel, Format). Two deliberate changes so the
// mock renders deterministically with ImageRenderer:
// 1. Accent is the colour sampled from the live app (rgb 104,52,255), not
//    Color.accentColor, which would follow the rendering process.
// 2. Translucent materials (NSVisualEffectView) and AppKit-backed controls
//    are replaced by flat colours and SwiftUI-drawn look-alikes (Controls.swift).
enum Theme {
    enum Accent {
        static let primary = Color(red: 104 / 255, green: 52 / 255, blue: 1)
        static let fill = primary.opacity(0.12)
        static let border = primary.opacity(0.40)
        static let foreground = primary.opacity(0.65)
    }

    enum Surface {
        static let subtle = Color.primary.opacity(0.06)
        static let card = Color.primary.opacity(0.10)
        static let controlActive = Color.primary.opacity(0.14)
        static let control = Color(nsColor: .controlBackgroundColor)
        /// Flat stand-in for the window's translucent backdrop (sampled: 239).
        static let window = adaptive(light: NSColor(white: 239 / 255, alpha: 1), dark: NSColor(white: 0.13, alpha: 1))
        static let sidebar = adaptive(light: NSColor(srgbRed: 238 / 255, green: 237 / 255, blue: 235 / 255, alpha: 1),
                                      dark: NSColor(white: 0.17, alpha: 1))
    }

    enum GroupedCard {
        static var fill: Color {
            adaptive(light: NSColor(white: 1, alpha: 0.8), dark: liftedDark.withAlphaComponent(0.6))
        }
        static var border: Color {
            adaptive(light: NSColor(white: 0, alpha: 0.09), dark: NSColor(white: 1, alpha: 0.09))
        }
        static let shadow = adaptive(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 0, alpha: 0))
        private static let liftedDark = NSColor(srgbRed: 58 / 255, green: 58 / 255, blue: 60 / 255, alpha: 1)
    }

    enum Text {
        static let primary = Color(nsColor: .labelColor)
        static let secondary = Color(nsColor: .secondaryLabelColor)
        static let muted = secondary.opacity(0.70)
        static let onAccent = Color.white
    }

    enum Status {
        static let positive = Color(nsColor: .systemGreen)
        static let warning = Color(nsColor: .systemOrange)
        static let error = Color(nsColor: .systemRed)
        static let neutral = Color(nsColor: .systemGray)
    }

    enum Sidebar {
        static let record = Color(red: 0.86, green: 0.32, blue: 0.27)
        static let meetings = Color(nsColor: .systemPink)
        static let settings = Color(nsColor: .systemGray)
        /// New: People (Speaker ID).
        static let people = Color(nsColor: .systemBlue)
    }

    enum Border {
        static let control = Color(nsColor: .separatorColor)
    }

    enum Radius {
        static let small: CGFloat = 6
        static let medium: CGFloat = 10
        static let large: CGFloat = 14
        static let xlarge: CGFloat = 20
    }

    static let speakerPalette: [Color] = [
        Color(nsColor: .systemPink), Color(nsColor: .systemTeal), Color(nsColor: .systemOrange),
        Color(nsColor: .systemPurple), Color(nsColor: .systemGreen), Color(nsColor: .systemBrown),
        Color(nsColor: .systemIndigo), Color(nsColor: .systemMint), Color(nsColor: .systemRed),
        Color(nsColor: .systemCyan),
    ]

    static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}

struct GroupedCardBackground: View {
    var cornerRadius: CGFloat = Theme.Radius.xlarge
    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Theme.GroupedCard.fill)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Theme.GroupedCard.border, lineWidth: 1)
            )
            .shadow(color: Theme.GroupedCard.shadow, radius: 2, y: 1)
    }
}

extension View {
    func groupedCard(cornerRadius: CGFloat = Theme.Radius.xlarge) -> some View {
        clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .background(GroupedCardBackground(cornerRadius: cornerRadius))
    }
}

// MARK: - Headers, sections, rows (as in the app)

struct ScreenHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(Theme.Text.primary)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.callout).foregroundStyle(Theme.Text.secondary)
                }
            }
            Spacer()
            trailing()
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
    }
}

enum SettingsLayout {
    static let maxContentWidth: CGFloat = 860
    static let pageInset: CGFloat = 24
    static let sectionSpacing: CGFloat = 22
    static let rowLeading: CGFloat = 14
    static let rowTrailing: CGFloat = 10
    static let rowVertical: CGFloat = 7
    static let controlHeight: CGFloat = 24
}

/// Titled card whose children become rows separated by inset dividers.
struct SettingsSection<Content: View, Accessory: View>: View {
    let title: String
    var footer: String?
    @ViewBuilder var content: () -> Content
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(Theme.Text.primary)
                Spacer(minLength: 8)
                accessory()
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 22)

            VStack(spacing: 0) {
                Group(subviews: content()) { rows in
                    ForEach(rows) { row in
                        row
                            .frame(maxWidth: .infinity, minHeight: SettingsLayout.controlHeight, alignment: .leading)
                            .padding(.leading, SettingsLayout.rowLeading)
                            .padding(.trailing, SettingsLayout.rowTrailing)
                            .padding(.vertical, SettingsLayout.rowVertical)
                            .overlay(alignment: .top) {
                                if row.id != rows.first?.id {
                                    Rectangle().fill(Theme.Border.control.opacity(0.55)).frame(height: 1)
                                        .padding(.leading, SettingsLayout.rowLeading)
                                }
                            }
                    }
                }
            }
            .font(.body)
            .groupedCard()

            if let footer {
                Text(footer)
                    .font(.subheadline)
                    .foregroundStyle(Theme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

extension SettingsSection where Accessory == EmptyView {
    init(_ title: String, footer: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, footer: footer, content: content, accessory: { EmptyView() })
    }
}

struct RowLabel: View {
    let title: String
    var detail: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct IconTile: View {
    let systemName: String
    let background: Color
    var size: CGFloat = 24

    var body: some View {
        let scale = size / 24
        ZStack {
            RoundedRectangle(cornerRadius: 6 * scale, style: .continuous)
                .fill(background)
                .overlay(alignment: .top) {
                    RoundedRectangle(cornerRadius: 6 * scale, style: .continuous)
                        .fill(Color.white.opacity(0.2))
                        .frame(height: 11 * scale)
                        .blendMode(.screen)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6 * scale, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5 * max(1, scale * 0.8))
                }
                .shadow(color: .black.opacity(0.15), radius: 1.2 * scale, y: scale)
            Image(systemName: systemName)
                .font(.system(size: 14.5 * scale, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.15), radius: 0.5 * scale, y: 0.5 * scale)
        }
        .frame(width: size, height: size)
    }
}

struct Pill: View {
    let text: String
    var color: Color = Theme.Text.secondary
    var systemImage: String?

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).font(.caption2.weight(.bold)) }
            Text(text).font(.caption.weight(.semibold)).lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(color.opacity(0.13)))
        .fixedSize()
    }
}

struct StatusDot: View {
    let ok: Bool
    var warn = false
    var body: some View {
        Circle()
            .fill(ok && !warn ? Theme.Status.positive : (warn ? Theme.Status.warning : Theme.Status.error))
            .frame(width: 8, height: 8)
    }
}

struct Banner: View {
    let icon: String
    let tint: Color
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous).fill(tint.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous).strokeBorder(tint.opacity(0.3), lineWidth: 1))
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 40, weight: .light)).foregroundStyle(Theme.Text.muted)
            Text(title).font(.title3.weight(.semibold))
            Text(detail).font(.callout).foregroundStyle(Theme.Text.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .padding()
    }
}
