import AppKit
import SwiftUI

/// Design tokens modelled on VoiceInk's DesignSystem (AppTheme), so the two
/// apps look like siblings: translucent sidebar, grouped cards, capsule
/// glass buttons, keycap shortcuts.
enum Theme {
    enum Accent {
        static let primary = Color.accentColor
        static let fill = primary.opacity(0.12)
        static let border = primary.opacity(0.40)
        static let foreground = primary.opacity(0.65)
    }

    enum Surface {
        static let subtle = Color.primary.opacity(0.06)
        static let card = Color.primary.opacity(0.10)
        static let controlActive = Color.primary.opacity(0.14)
        static let control = Color(nsColor: .controlBackgroundColor)
        static let window = Color(nsColor: .windowBackgroundColor)
    }

    enum GroupedCard {
        static var fill: Color {
            if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                return adaptive(light: .white, dark: liftedDark)
            }
            return adaptive(light: NSColor(white: 1, alpha: 0.8), dark: liftedDark.withAlphaComponent(0.6))
        }
        static var border: Color {
            adaptive(light: NSColor(white: 0, alpha: 0.09), dark: NSColor(white: 1, alpha: 0.09))
        }
        static let shadow = adaptive(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 0, alpha: 0))
        private static let liftedDark = NSColor(srgbRed: 58 / 255, green: 58 / 255, blue: 60 / 255, alpha: 1)
    }

    enum Backdrop {
        static let tint = Surface.window.opacity(0.5)
        static let darkTint = Color(nsColor: NSColor(white: 0.08, alpha: 0.58))
        static let chrome = adaptive(light: .clear, dark: NSColor(white: 0, alpha: 0.2))
    }

    enum Text {
        static let primary = Color(nsColor: .labelColor)
        static let secondary = Color(nsColor: .secondaryLabelColor)
        static let muted = secondary.opacity(0.70)
        static let onAccent = Color(nsColor: .alternateSelectedControlTextColor)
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

    /// Speaker colours: "Me" is always the accent; others cycle a palette
    /// chosen to stay readable on light and dark backgrounds.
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

// MARK: - Surfaces

struct VisualEffectView: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blendingMode
        v.state = .followsWindowActiveState
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blendingMode
    }
}

struct AppWindowBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        ZStack {
            VisualEffectView(material: .sidebar, blendingMode: .behindWindow)
            colorScheme == .dark ? Theme.Backdrop.darkTint : Theme.Backdrop.tint
        }
        .ignoresSafeArea()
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

    /// Main action (Liquid Glass on macOS 26+, bordered before).
    @ViewBuilder
    func glassPrimaryButton(_ size: ControlSize = .small) -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(size)
        } else {
            buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(size)
        }
    }

    @ViewBuilder
    func glassSecondaryButton(_ size: ControlSize = .small) -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(size)
        } else {
            buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(size)
        }
    }
}

struct GlassCircleBackground: ViewModifier {
    let isActive: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(
                isActive ? .regular.tint(Theme.Accent.primary.opacity(0.25)).interactive() : .regular.interactive(),
                in: Circle())
        } else {
            content.background(Circle().fill(isActive ? Theme.Accent.fill : Theme.Surface.controlActive))
        }
    }
}

struct GlassIconButton: View {
    let systemImage: String
    let help: String
    var isActive = false
    var size: CGFloat = 28
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 3 / 7, weight: .bold))
                .foregroundStyle(isActive ? Theme.Accent.primary : Theme.Text.secondary)
                .frame(width: size, height: size)
                .modifier(GlassCircleBackground(isActive: isActive))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.35)
        .help(help)
        .accessibilityLabel(Text(help))
    }
}

/// Text button with optional icon and shortcut hint (VoiceInk's GlassCommandButton).
struct GlassCommandButton: View {
    let title: String
    var systemImage: String?
    var isDestructive = false
    let action: () -> Void

    var body: some View {
        Button(role: isDestructive ? .destructive : nil, action: action) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title).lineLimit(1)
            }
            .foregroundStyle(isDestructive ? Theme.Status.error : Theme.Text.primary)
            .fixedSize()
        }
        .glassSecondaryButton(.regular)
    }
}

// MARK: - Headers, sections, rows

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
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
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

extension ScreenHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle, trailing: { EmptyView() })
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

/// Scrolling page with VoiceInk's large title and a centred column.
struct SettingsPage<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: title, subtitle: subtitle)
                .frame(maxWidth: SettingsLayout.maxContentWidth + SettingsLayout.pageInset * 2)
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
                    content()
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
                accessory().controlSize(.small)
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
                                    Divider().opacity(0.55).padding(.leading, SettingsLayout.rowLeading)
                                }
                            }
                    }
                }
            }
            .font(.body)
            .toggleStyle(SettingsToggleStyle())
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

struct SettingsToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 12)
            Toggle(isOn: configuration.$isOn) { EmptyView() }
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
        }
    }
}

/// Label with an optional explanation line, for the leading side of a row.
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

/// VoiceInk's coloured sidebar icon tile.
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

/// Small rounded pill, e.g. a speaker chip or a source badge.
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
    }
}

enum Format {
    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    static func duration(_ s: Double) -> String {
        let t = Int(s.rounded())
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// "1 h 5 min", "12 min", "45 s".
    static func spokenDuration(_ s: Double) -> String {
        let t = Int(s.rounded())
        if t < 60 { return "\(t) s" }
        let h = t / 3600, m = (t % 3600) / 60
        return h > 0 ? (m > 0 ? "\(h) h \(m) min" : "\(h) h") : "\(m) min"
    }

    static func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(
            cal.isDate(d, equalTo: Date(), toGranularity: .year) ? "EEEEMMMMd" : "EEEEMMMMdyyyy")
        return f.string(from: d)
    }

    static func time(_ d: Date) -> String {
        d.formatted(date: .omitted, time: .shortened)
    }
}
