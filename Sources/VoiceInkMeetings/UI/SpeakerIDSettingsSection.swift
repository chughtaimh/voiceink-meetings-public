import SwiftUI

/// Settings › Speaker ID (design screen 5): five rows and a privacy footer.
struct SpeakerIDSettingsSection: View {
    @AppStorage("speakerIDEnabled") private var enabled = true
    @AppStorage("speakerIDPolicy") private var policy = AutoNamePolicy.approved.rawValue
    @AppStorage("speakerIDAsk") private var ask = true
    @ObservedObject private var store = SpeakerIDStore.shared
    @EnvironmentObject var nav: Navigation
    @EnvironmentObject var library: Library

    var body: some View {
        SettingsSection(
            "Speaker ID",
            footer: "A voice print is a short list of numbers per person, worked out from speech you’ve labeled. They’re kept in ~/Library/Application Support/VoiceInk Meetings/Speaker ID, never in the meetings folder. No audio is copied and nothing leaves this Mac. Each name you confirm makes them better."
        ) {
            Toggle(isOn: $enabled) {
                RowLabel(title: "Recognize people I’ve named", detail: "Matches the voices in each new meeting against your voice prints. Adds no time to transcription.")
            }
            HStack {
                RowLabel(title: "Name automatically",
                         detail: "Only on a strong match. Everyone else gets a suggestion to confirm.")
                Spacer()
                Picker("", selection: $policy) {
                    ForEach(AutoNamePolicy.allCases) { p in
                        Text(p.title).tag(p.rawValue)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help(AutoNamePolicy.allCases.map { "\($0.title): \($0.detail)" }.joined(separator: "\n"))
            }
            .disabled(!enabled)
            Toggle(isOn: $ask) {
                RowLabel(title: "Ask who was there after a meeting", detail: "Only when there’s a suggestion or a new voice to name.")
            }
            .disabled(!enabled)
            HStack {
                RowLabel(title: "Past meetings", detail: pastDetail)
                Spacer()
                Button(store.job?.kind == .scan ? "Scanning…" : "Scan…") {
                    store.scanPastMeetings()
                    nav.selectedPersonID = "review"
                    nav.page = .people
                }
                .glassSecondaryButton()
                .disabled(!enabled || store.job != nil || !store.hasVoicePrints)
            }
            HStack {
                RowLabel(title: "People", detail: peopleDetail)
                Spacer()
                Button("Open People") { nav.page = .people }.glassSecondaryButton()
            }
        }
        .onChange(of: enabled) { _, _ in store.publish() }
        .onChange(of: policy) { _, _ in store.publish() }
    }

    private var genericCount: Int {
        library.meetings.filter { m in m.audioURL != nil && m.speakers.values.contains { SpeakerIDEngine.isGeneric($0) && $0 != "Me" } }.count
    }

    private var pastDetail: String {
        "\(genericCount) meetings still show “Speaker A”-style names. A scan only suggests; nothing changes until you confirm."
    }

    private var peopleDetail: String {
        guard store.hasVoicePrints else { return "No voice prints yet" }
        let n = store.recognized.count + store.learningShown.count + 1
        return "\(n) people · \(store.autoCount) named automatically"
    }
}
