import SwiftUI

// Settings › Speaker ID: inserted after "Meeting notes", in the app's own
// SettingsSection style. Five rows, one footer.

struct SettingsPageMock<Content: View>: View {
    var scroll: CGFloat = 0
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Settings", trailing: { EmptyView() })
                .frame(maxWidth: SettingsLayout.maxContentWidth + SettingsLayout.pageInset * 2)
            ScrollClip(offset: scroll) {
                VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) { content() }
                    .frame(maxWidth: SettingsLayout.maxContentWidth, alignment: .topLeading)
                    .padding(.horizontal, SettingsLayout.pageInset)
                    .padding(.top, 6)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }
}

struct SpeakerIDSettingsSection: View {
    var body: some View {
        SettingsSection(
            "Speaker ID",
            footer: "Voice prints are a few numbers per person, worked out from speech you’ve labeled, and kept in ~/Library/Application Support/VoiceInk Meetings. No audio is copied and nothing leaves this Mac. Each name you confirm makes them better."
        ) {
            ToggleRow(isOn: true) {
                RowLabel(title: "Recognize people I’ve named", detail: "Matches the voices in each new meeting against your voice prints. Adds no time to transcription.")
            }
            HStack {
                RowLabel(title: "Name automatically", detail: "Only when it’s at least 99.5% sure. Everyone else gets a suggestion to confirm.")
                Spacer()
                MockPopup(value: "People I approve")
            }
            ToggleRow(isOn: true) {
                RowLabel(title: "Ask who was there after a meeting", detail: "Only when there’s a suggestion or a new voice to name.")
            }
            HStack {
                RowLabel(title: "Past meetings", detail: "152 meetings still show “Speaker A”-style names. A scan only suggests; nothing changes until you confirm.")
                Spacer()
                MockButton(title: "Scan…")
            }
            HStack {
                RowLabel(title: "People", detail: "14 people · 4 named automatically")
                Spacer()
                MockButton(title: "Open People")
            }
        }
    }
}

/// The pop-up's menu, drawn open beside the screen to show the three choices.
struct NamePolicyMenu: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            item("People I approve", detail: "You switch it on per person", checked: true)
            item("Anyone who’s ready", detail: "Everyone at 99.5% or more", checked: false)
            item("No one, just suggest", detail: "You confirm every name", checked: false)
        }
        .padding(.vertical, 5)
        .frame(width: 250)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(white: 0.985)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
    }

    private func item(_ t: String, detail: String, checked: Bool) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).opacity(checked ? 1 : 0).frame(width: 14)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(t).font(.system(size: 13))
                Text(detail).font(.caption).foregroundStyle(Theme.Text.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }
}

struct SettingsScreen: View {
    var menuOpen = false
    var body: some View {
        MockWindow(page: .settings) {
            SettingsPageMock(scroll: 0) {
                SettingsSection(
                    "Meeting notes",
                    footer: nil
                ) {
                    ToggleRow(isOn: true) {
                        RowLabel(title: "Write notes after each meeting", detail: "Also names the meeting from its main topic unless you named it.")
                    }
                    HStack {
                        StatusDot(ok: true)
                        RowLabel(title: "Apple Intelligence", detail: "Ready on this Mac.")
                    }
                }
                SpeakerIDSettingsSection()
                    .overlay(alignment: .topTrailing) {
                        if menuOpen { NamePolicyMenu().padding(.top, 84).padding(.trailing, 4) }
                    }
                SettingsSection("Dictionary") {
                    ToggleRow(isOn: true) {
                        RowLabel(title: "Use VoiceInk’s dictionary", detail: "Fixes names and terms the same way VoiceInk does, e.g. “Mya” → “Maya”.")
                    }
                }
            }
        }
    }
}
