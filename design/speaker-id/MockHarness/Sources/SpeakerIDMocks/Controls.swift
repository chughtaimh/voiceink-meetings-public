import SwiftUI

// SwiftUI-drawn look-alikes of the AppKit controls the app uses, so they
// render deterministically in ImageRenderer.

/// Small macOS switch (`.toggleStyle(.switch).controlSize(.small)`), drawn in the active-window state.
struct MockSwitch: View {
    var isOn: Bool
    var enabled = true
    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule().fill(isOn ? Theme.Accent.primary : Color.primary.opacity(0.12))
                .overlay(Capsule().strokeBorder(Color.black.opacity(isOn ? 0.05 : 0.08), lineWidth: 0.5))
            Circle().fill(.white)
                .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                .padding(1.5)
        }
        .frame(width: 32, height: 19)
        .opacity(enabled ? 1 : 0.4)
    }
}

/// A settings row with a switch on the trailing side (SettingsToggleStyle).
struct ToggleRow<Label: View>: View {
    var isOn: Bool
    var enabled = true
    @ViewBuilder var label: () -> Label
    var body: some View {
        HStack(spacing: 12) {
            label()
            Spacer(minLength: 12)
            MockSwitch(isOn: isOn, enabled: enabled)
        }
    }
}

/// Segmented picker as drawn by macOS for `.pickerStyle(.segmented)`.
struct MockSegmented: View {
    let items: [String]
    var selected: Int = 0
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                Text(item)
                    .font(.system(size: 12, weight: i == selected ? .semibold : .regular))
                    .lineLimit(1)
                    .foregroundStyle(Theme.Text.primary)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity)
                    .frame(height: 20)
                    .background {
                        if i == selected {
                            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.white)
                                .shadow(color: .black.opacity(0.18), radius: 0.8, y: 0.5)
                        }
                    }
                    .overlay(alignment: .trailing) {
                        if i < items.count - 1 && i != selected && i + 1 != selected {
                            Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 12)
                        }
                    }
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.07)))
    }
}

enum MockButtonKind { case secondary, primary, destructive, plainAccent }

/// Capsule push button (the app's glassSecondaryButton / glassPrimaryButton).
struct MockButton: View {
    let title: String
    var systemImage: String?
    var kind: MockButtonKind = .secondary
    var large = false
    var enabled = true

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage { Image(systemName: systemImage).font(.system(size: large ? 12 : 11, weight: .semibold)) }
            Text(title).lineLimit(1)
        }
        .font(.system(size: large ? 13 : 12, weight: kind == .primary ? .semibold : .regular))
        .foregroundStyle(foreground)
        .padding(.horizontal, large ? 14 : 10)
        .frame(height: large ? 28 : 22)
        .background(Capsule().fill(fill))
        .overlay(Capsule().strokeBorder(border, lineWidth: 0.75))
        .shadow(color: .black.opacity(kind == .primary ? 0.12 : 0.05), radius: 1, y: 0.5)
        .opacity(enabled ? 1 : 0.45)
        .fixedSize()
    }

    private var fill: Color {
        switch kind {
        case .primary: return Theme.Accent.primary
        case .destructive, .secondary: return Color.white.opacity(0.9)
        case .plainAccent: return Theme.Accent.fill
        }
    }
    private var border: Color {
        switch kind {
        case .primary: return Color.black.opacity(0.06)
        case .plainAccent: return Theme.Accent.primary.opacity(0.25)
        default: return Color.black.opacity(0.12)
        }
    }
    private var foreground: Color {
        switch kind {
        case .primary: return .white
        case .destructive: return Theme.Status.error
        case .plainAccent: return Theme.Accent.primary
        case .secondary: return Theme.Text.primary
        }
    }
}

/// Pop-up button (Picker with the default menu style).
struct MockPopup: View {
    let value: String
    var body: some View {
        HStack(spacing: 8) {
            Text(value).font(.system(size: 13)).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.Text.secondary)
        }
        .padding(.leading, 9)
        .padding(.trailing, 6)
        .frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.black.opacity(0.13), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.06), radius: 1, y: 0.5)
        .fixedSize()
    }
}

/// The app's GlassIconButton, with the glass drawn as a light circle.
struct GlassIconButton: View {
    let systemImage: String
    var isActive = false
    var size: CGFloat = 28
    var tint: Color? = nil

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 3 / 7, weight: .bold))
            .foregroundStyle(tint ?? (isActive ? Theme.Accent.primary : Theme.Text.secondary))
            .frame(width: size, height: size)
            .background(
                Circle().fill(isActive ? Theme.Accent.fill : Color.white.opacity(0.75))
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.1), lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.06), radius: 1.5, y: 0.5))
    }
}

struct MockCheckbox: View {
    var isOn: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
            .fill(isOn ? Theme.Accent.primary : .white)
            .overlay(RoundedRectangle(cornerRadius: 3.5, style: .continuous).strokeBorder(Color.black.opacity(isOn ? 0 : 0.25), lineWidth: 0.75))
            .overlay { if isOn { Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white) } }
            .frame(width: 14, height: 14)
    }
}

struct MockTextField: View {
    let text: String
    var placeholder = ""
    var focused = false
    var width: CGFloat? = nil
    var body: some View {
        HStack(spacing: 0) {
            Text(text.isEmpty ? placeholder : text)
                .font(.system(size: 13))
                .foregroundStyle(text.isEmpty ? Theme.Text.muted : Theme.Text.primary)
            if focused { Rectangle().fill(Theme.Text.primary).frame(width: 1, height: 14).padding(.leading, 1) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 7)
        .frame(width: width, height: 24)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.black.opacity(0.15), lineWidth: 0.75))
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.Accent.border, lineWidth: 3).padding(-2)
            }
        }
    }
}

/// Deterministic speech-like waveform. `progress` colours the played part.
struct Waveform: View {
    let seed: Int
    var bars = 48
    var progress: Double = 0
    var color: Color = Theme.Accent.primary
    var height: CGFloat = 26

    var body: some View {
        GeometryReader { geo in
            let gap: CGFloat = 1.6
            let w = max(1.2, (geo.size.width - gap * CGFloat(bars - 1)) / CGFloat(bars))
            HStack(alignment: .center, spacing: gap) {
                ForEach(0..<bars, id: \.self) { i in
                    let played = Double(i) / Double(bars) < progress
                    Capsule()
                        .fill(played ? color : Theme.Text.secondary.opacity(0.32))
                        .frame(width: w, height: max(3, Self.level(seed: seed, i: i, n: bars) * geo.size.height))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: height)
    }

    static func level(seed: Int, i: Int, n: Int) -> CGFloat {
        let x = Double(i)
        let s = Double(seed)
        // Syllable-ish envelope: a few overlapping sines plus hash noise, with short pauses.
        var v = 0.55 + 0.25 * sin(x * 0.55 + s) + 0.18 * sin(x * 1.7 + s * 2.3) + 0.12 * sin(x * 3.1 + s * 0.7)
        var h = UInt64(truncatingIfNeeded: (i + 1) &* 2654435761 &+ seed &* 40503)
        h ^= h >> 13; h = h &* 0x5bd1e995; h ^= h >> 15
        v += (Double(h % 1000) / 1000.0 - 0.5) * 0.35
        let pause = sin(x * 0.23 + s * 1.9)
        if pause > 0.88 { v *= 0.18 }
        let edge = min(1, Double(min(i, n - 1 - i)) / 3.0 + 0.25)
        return CGFloat(max(0.08, min(1, v * edge)))
    }
}

/// Initials in a coloured circle, the person avatar used across Speaker ID.
struct Avatar: View {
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
    }

    private var initials: String {
        let parts = name.split(separator: " ")
        return parts.prefix(2).compactMap { $0.first.map(String.init) }.joined()
    }
}

/// Round accent play/pause button (as in the app's PlayerBar, smaller).
struct PlayButton: View {
    var playing = false
    var size: CGFloat = 26
    var color: Color = Theme.Accent.primary
    var body: some View {
        Image(systemName: playing ? "pause.fill" : "play.fill")
            .font(.system(size: size * 0.4, weight: .bold))
            .foregroundStyle(.white)
            .offset(x: playing ? 0 : size * 0.03)
            .frame(width: size, height: size)
            .background(Circle().fill(color))
    }
}

/// Thin progress meter with an optional threshold tick.
struct Meter: View {
    let value: Double // 0...1
    var threshold: Double? = nil
    var color: Color = Theme.Status.positive
    var height: CGFloat = 6
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule().fill(color).frame(width: max(height, g.size.width * value))
                if let threshold {
                    Rectangle().fill(Theme.Text.primary.opacity(0.7))
                        .frame(width: 1.5, height: height + 6)
                        .offset(x: g.size.width * threshold - 0.75)
                }
            }
        }
        .frame(height: height)
    }
}

/// Stands in for a ScrollView: the content keeps its natural height, is
/// shifted by `offset` and clipped to whatever space the parent gives.
struct ScrollClip<Content: View>: View {
    var offset: CGFloat = 0
    @ViewBuilder var content: () -> Content
    var body: some View {
        Color.clear
            .overlay(alignment: .top) {
                content()
                    .fixedSize(horizontal: false, vertical: true)
                    .offset(y: -offset)
            }
            .clipped()
    }
}
