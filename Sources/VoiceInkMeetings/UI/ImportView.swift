import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Transcribe a recording you already have (Zoom/Meet/Teams exports, voice
/// memos, phone recordings), like VoiceInk's Transcribe Audio page.
struct ImportView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var nav: Navigation
    @State private var targeted = false

    var body: some View {
        SettingsPage(title: "Import", subtitle: "Transcribe a recording you already have: video or audio.") {
            dropZone
            if let msg = state.processingMessage {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(msg)
                    if state.queuedCount > 0 {
                        Text("· \(state.queuedCount) more waiting").foregroundStyle(Theme.Text.secondary)
                    }
                    Spacer()
                }
                .padding(14)
                .groupedCard(cornerRadius: Theme.Radius.large)
            }
            if let e = state.lastError {
                Banner(icon: "xmark.octagon.fill", tint: Theme.Status.error, text: e) { state.lastError = nil }
            }
            if let f = state.lastFolder {
                HStack {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.Status.positive)
                    Text("Last finished: \(f.lastPathComponent)").lineLimit(1)
                    Spacer()
                    Button("Open") { nav.openMeeting(folder: f) }.glassSecondaryButton()
                }
                .padding(14)
                .groupedCard(cornerRadius: Theme.Radius.large)
            }
            SettingsSection(
                "How imports work",
                footer: "The original file is never changed or moved. Its audio is copied into the meeting's folder as system.m4a, next to the mixed audio.m4a."
            ) {
                RowLabel(title: "Speakers", detail: "Everyone is separated by voice and labelled Speaker 1, 2… (there's no separate mic track to tell which voice is you). Rename them on the Meetings page.")
                RowLabel(title: "Date and title", detail: "The meeting is dated by the file's creation date. A descriptive file name becomes the title; names like “zoom_0” or “GMT2026…” get a title from the meeting notes.")
                RowLabel(title: "Formats", detail: "mp4, mov, m4a, mp3, wav, aiff, caf. Not WebM. You can also drop files on the app's Dock icon.")
            }
        }
    }

    private var dropZone: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(targeted ? Theme.Accent.primary : Theme.Text.muted)
            Text("Drop a recording here")
                .font(.title3.weight(.semibold))
            Text("Video or audio. It's transcribed, split by speaker and summarised on this Mac.")
                .font(.callout).foregroundStyle(Theme.Text.secondary)
            Button("Choose File…") { Self.choose() }
                .glassPrimaryButton(.regular)
                .help("Choose files (⌘O)")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.xlarge, style: .continuous)
                .fill(targeted ? Theme.Accent.fill : Theme.GroupedCard.fill))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.xlarge, style: .continuous)
                .strokeBorder(targeted ? Theme.Accent.primary : Theme.Border.control.opacity(0.6),
                              style: StrokeStyle(lineWidth: targeted ? 2 : 1.5, dash: [7, 5])))
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            state.importFiles(files)
            return true
        } isTargeted: { targeted = $0 }
        .animation(.easeOut(duration: 0.12), value: targeted)
    }

    @MainActor
    static func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Importer.supportedTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Transcribe"
        panel.message = "Choose recordings to transcribe. Each becomes a meeting in your library."
        if panel.runModal() == .OK {
            Navigation.shared.page = .importFile
            AppState.shared.importFiles(panel.urls)
        }
    }
}
