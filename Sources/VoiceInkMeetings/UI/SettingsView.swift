import AVFoundation
import FluidAudio
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var library: Library
    @ObservedObject private var hotkeys = HotkeyCenter.shared
    @AppStorage("showWindowOnLaunch") private var showWindowOnLaunch = true
    @AppStorage("autoNotes") private var autoNotes = true
    @AppStorage("useVoiceInkDictionary") private var useDictionary = true
    @State private var dictionary = VoiceInkDictionary.load()
    @State private var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)

    var body: some View {
        SettingsPage(title: "Settings") {
            shortcuts
            notes
            SpeakerIDSettingsSection()
            dictionarySection
            StorageSection()
            meetingsFolder
            startup
            permissions
            models
            about
        }
        .onAppear { micStatus = AVCaptureDevice.authorizationStatus(for: .audio) }
    }

    // MARK: Shortcuts

    private var shortcuts: some View {
        SettingsSection(
            "Keyboard shortcuts",
            footer: "These work in every app, even with this window closed. Click a shortcut, then press the new keys. Esc cancels; ⌫ removes it."
        ) {
            ForEach(ShortcutAction.allCases) { action in
                HStack(alignment: .center) {
                    RowLabel(title: action.title, detail: action.detail)
                    Spacer(minLength: 12)
                    ShortcutRecorder(action: action)
                }
            }
        }
    }

    // MARK: Notes

    private var notes: some View {
        let reason = NotesWriter.unavailableReason
        return SettingsSection(
            "Meeting notes",
            footer: "Written by Apple's on-device model (Apple Intelligence) in Meeting Scribe's format: overview, key points, decisions and action items. Nothing leaves this Mac. Long meetings are summarised in parts, then combined; about a minute per 30 minutes of meeting."
        ) {
            Toggle(isOn: $autoNotes) {
                RowLabel(title: "Write notes after each meeting", detail: "Also names the meeting from its main topic unless you named it.")
            }
            HStack {
                StatusDot(ok: reason == nil)
                RowLabel(title: "Apple Intelligence", detail: reason ?? "Ready on this Mac.")
                Spacer()
                if reason != nil {
                    Button("Open Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!)
                    }.glassSecondaryButton()
                }
            }
        }
    }

    // MARK: Dictionary

    private var dictionarySection: some View {
        SettingsSection(
            "Dictionary",
            footer: "Shared with VoiceInk: edit it in VoiceInk › Dictionary and new meetings pick up the change. This app only reads it. The transcript as heard is kept in transcript.json under raw_turns."
        ) {
            Toggle(isOn: $useDictionary) {
                RowLabel(title: "Use VoiceInk's dictionary", detail: "Fixes names and terms the same way VoiceInk does, e.g. “Shawn” → “Sean”.")
            }
            HStack {
                StatusDot(ok: dictionary != nil, warn: dictionary == nil)
                RowLabel(
                    title: dictionary.map { "\($0.entryCount) replacement\($0.entryCount == 1 ? "" : "s") from VoiceInk" } ?? "VoiceInk's dictionary wasn't found",
                    detail: VoiceInkDictionary.storeURL.path)
                Spacer()
                Button("Refresh") { dictionary = VoiceInkDictionary.load() }.glassSecondaryButton()
                Button("Open VoiceInk") {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.prakashjoshipax.VoiceInk") {
                        NSWorkspace.shared.openApplication(at: url, configuration: .init())
                    }
                }.glassSecondaryButton()
            }
        }
    }

    // MARK: Folder

    private var meetingsFolder: some View {
        SettingsSection(
            "Meetings folder",
            footer: "Each meeting gets its own dated folder with audio.m4a, transcript.md and transcript.json, in Meeting Scribe's format. Meeting Scribe's library and this app share one folder."
        ) {
            HStack {
                RowLabel(title: library.folder.lastPathComponent, detail: library.folder.path)
                Spacer()
                Button("Show in Finder") { state.openLibrary() }.glassSecondaryButton()
                Button("Change…") { state.chooseLibrary() }.glassSecondaryButton()
            }
            if UserDefaults.standard.string(forKey: "libraryFolder") != nil {
                HStack {
                    RowLabel(title: "Default", detail: TranscriptStore.defaultLibrary.path)
                    Spacer()
                    Button("Use Default") { state.useDefaultLibrary() }.glassSecondaryButton()
                }
            }
            HStack {
                RowLabel(
                    title: "Recordings waiting to be transcribed",
                    detail: state.pendingCount == 0 ? "None" : "\(state.pendingCount) in \(TranscriptStore.stagingRoot.path)")
                Spacer()
                Button("Transcribe Now") { state.processPending() }.glassSecondaryButton()
                    .disabled(state.pendingCount == 0)
            }
        }
    }

    // MARK: Startup

    private var startup: some View {
        SettingsSection("Startup") {
            Toggle(isOn: Binding(get: { state.opensAtLogin }, set: { state.setOpenAtLogin($0) })) {
                RowLabel(title: "Open at login", detail: "Starts quietly in the menu bar, ready to record.")
            }
            Toggle(isOn: $showWindowOnLaunch) {
                RowLabel(title: "Show this window when the app opens", detail: "Off: opening the app only adds the menu bar icon.")
            }
        }
    }

    // MARK: Permissions

    private var permissions: some View {
        SettingsSection(
            "Permissions",
            footer: "Both stay granted across rebuilds when the app is signed with a stable local signing certificate."
        ) {
            HStack {
                StatusDot(ok: micStatus == .authorized, warn: micStatus == .notDetermined)
                RowLabel(title: "Microphone", detail: micText)
                Spacer()
                Button("Open Privacy Settings") { openPrivacy("Privacy_Microphone") }.glassSecondaryButton()
            }
            HStack {
                StatusDot(ok: true, warn: true)
                RowLabel(
                    title: "System Audio Recording",
                    detail: "Captures the people on your call. macOS asks once, at the first recording. If call audio comes out silent, check it here.")
                Spacer()
                Button("Open Privacy Settings") { openPrivacy("Privacy_AudioCapture") }.glassSecondaryButton()
            }
        }
    }

    private var micText: String {
        switch micStatus {
        case .authorized: return "Allowed."
        case .denied, .restricted: return "Blocked. Allow VoiceInk Meetings in Privacy & Security › Microphone."
        default: return "macOS will ask the first time you record."
        }
    }

    private func openPrivacy(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Models

    private var models: some View {
        let parakeet = AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .ultra), version: .ultra)
        let diarizerDir = AsrModels.defaultCacheDirectory(for: .ultra).deletingLastPathComponent()
            .appendingPathComponent("speaker-diarization")
        let diarizer = FileManager.default.fileExists(atPath: diarizerDir.path)
        return SettingsSection(
            "On-device models",
            footer: "Everything runs on this Mac. Nothing is uploaded. Models live in ~/Library/Application Support/FluidAudio/Models, shared with VoiceInk."
        ) {
            HStack {
                StatusDot(ok: parakeet, warn: !parakeet)
                RowLabel(title: "Parakeet Ultra", detail: parakeet ? "Speech to text with word timings: Parakeet V3 post-trained by Moondream. The same model VoiceInk's Enhancement mode uses." : "Downloads (~640 MB) at the first transcription.")
            }
            HStack {
                StatusDot(ok: diarizer, warn: !diarizer)
                RowLabel(title: "Speaker separation (pyannote community-1)", detail: diarizer ? "Finds who spoke when, on the call audio and among people in the room." : "Downloads (~21 MB) at the first transcription.")
            }
        }
    }

    // MARK: About

    private var about: some View {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "dev"
        let commit = info["VIMGitCommit"] as? String ?? "local build"
        return SettingsSection("About") {
            HStack {
                IconTile(systemName: "person.2.wave.2.fill", background: .indigo, size: 28)
                RowLabel(title: "VoiceInk Meetings \(version)", detail: "Build \(commit). Fully local meeting recorder and transcriber for macOS.")
                Spacer()
                Button("GitHub") {
                    NSWorkspace.shared.open(URL(string: "https://github.com/chughtaimh/voiceink-meetings-public")!)
                }.glassSecondaryButton()
            }
        }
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

// MARK: - Storage

struct StorageSection: View {
    @ObservedObject private var keeper = Housekeeping.shared
    @AppStorage("audioQuality") private var quality = AudioQuality.standard.rawValue
    @AppStorage("trackRetention") private var retention = TrackRetention.days30.rawValue
    @AppStorage("importVideo") private var importVideo = "audio"
    @AppStorage("autoCompact") private var autoCompact = true
    @AppStorage("archiveAfterDays") private var archiveDays = 90
    @AppStorage("enhancedVoice") private var enhancedVoice = true
    @State private var archivePlan: Compactor.Plan?
    @State private var librarySize: Int64?
    @State private var backupSize: Int64 = 0
    @State private var plan: Compactor.Plan?
    @State private var confirmCompact = false
    @State private var confirmEmpty = false
    @State private var confirmUndo = false
    @State private var message: String?

    var body: some View {
        SettingsSection(
            "Storage",
            footer: "Speech is stored as mono HE-AAC: tested to transcribe as accurately as the large originals. Compacting keeps every original in a backup folder until you empty it, and Undo puts them back. Separate tracks are what label “Me” and remove call echo when a meeting is reprocessed."
        ) {
            HStack {
                RowLabel(title: "Audio quality", detail: AudioQuality(rawValue: quality)?.detail)
                Spacer()
                Picker("", selection: $quality) {
                    ForEach(AudioQuality.allCases) { Text($0.title).tag($0.rawValue) }
                }.labelsHidden().fixedSize()
            }
            HStack {
                RowLabel(title: "Keep separate mic and call tracks", detail: "As recorded. After this they go to the Trash, unless the meeting is pinned.")
                Spacer()
                Picker("", selection: $retention) {
                    ForEach(TrackRetention.allCases) { Text($0.title).tag($0.rawValue) }
                }.labelsHidden().fixedSize()
            }
            HStack {
                RowLabel(title: "Imported video", detail: importVideo == "compact" ? "Kept as compact HEVC, 5 frames a second (about 96 MB an hour)." : "Only the sound is kept.")
                Spacer()
                Picker("", selection: $importVideo) {
                    Text("Audio only").tag("audio")
                    Text("Keep compact video").tag("compact")
                }.labelsHidden().fixedSize()
            }
            HStack {
                RowLabel(
                    title: "Archive older meetings",
                    detail: archiveDays > 0
                        ? "Opus 12 kbps, about 5.6 MB an hour, made from the original audio. "
                            + (archivePlan.map { p in p.candidates.isEmpty ? "Nothing waiting." : "\(p.candidates.count) meetings waiting: \(Format.bytes(p.bytesBefore)) → about \(Format.bytes(p.bytesAfter))." } ?? "")
                        : "Meetings keep HE-AAC 32 forever.")
                Spacer()
                Picker("", selection: $archiveDays) {
                    Text("After 30 days").tag(30)
                    Text("After 90 days").tag(90)
                    Text("After 1 year").tag(365)
                    Text("Never").tag(0)
                }.labelsHidden().fixedSize()
                    .onChange(of: archiveDays) { _, _ in
                        UserDefaults.standard.set(true, forKey: "archiveMigrated")
                        Task { await measure() }
                    }
            }
            Toggle(isOn: $enhancedVoice) {
                RowLabel(title: "Enhanced voice for archived meetings", detail: "Plays them through libopus's neural decoder (NoLACE and bandwidth extension). Transcription always reads the plain audio.")
            }
            Toggle(isOn: $autoCompact) {
                RowLabel(title: "Compact new large recordings daily", detail: "Meeting Scribe still records at 247 kbps; those are shrunk a day later, with the same backup.")
            }
            HStack {
                RowLabel(
                    title: "Library " + (librarySize.map(Format.bytes) ?? "…"),
                    detail: keeper.status ?? keeper.lastResult ?? message ?? plan.map { p in
                        p.candidates.isEmpty ? "Nothing left to compact."
                            : "\(p.candidates.count) files could shrink from \(Format.bytes(p.bytesBefore)) to about \(Format.bytes(p.bytesAfter))."
                    })
                Spacer()
                if keeper.isBusy { ProgressView().controlSize(.small) }
                Button("Compact Now…") { confirmCompact = true }
                    .glassSecondaryButton()
                    .disabled(keeper.isBusy || ((plan?.candidates.isEmpty ?? true) && (archivePlan?.candidates.isEmpty ?? true)))
            }
            if backupSize > 0 {
                HStack {
                    RowLabel(title: "Compaction backup " + Format.bytes(backupSize), detail: "Originals of compacted files. Listen to a few meetings before emptying it.")
                    Spacer()
                    Button("Show") { NSWorkspace.shared.open(Compactor.backupRoot) }.glassSecondaryButton()
                    Button("Undo All…") { confirmUndo = true }.glassSecondaryButton().disabled(keeper.isBusy)
                    Button("Empty Backup…") { confirmEmpty = true }.glassSecondaryButton().disabled(keeper.isBusy)
                }
            }
        }
        .task(id: keeper.status) { await measure() }
        .confirmationDialog("Compact \((plan?.candidates.count ?? 0) + (archivePlan?.candidates.count ?? 0)) files?", isPresented: $confirmCompact) {
            Button("Compact") { keeper.compactLibrary() }
        } message: {
            Text("Each file is checked against its original before it is swapped in. Originals move to the backup folder.")
        }
        .confirmationDialog("Move the backup to the Trash?", isPresented: $confirmEmpty) {
            Button("Move to Trash", role: .destructive) {
                do { try Compactor.emptyBackup(); message = "Backup moved to the Trash." } catch { message = error.localizedDescription }
                Task { await measure() }
            }
        } message: {
            Text("The original, larger files go to the Trash. After you empty the Trash, compaction can't be undone.")
        }
        .confirmationDialog("Put every original back?", isPresented: $confirmUndo) {
            Button("Undo All") {
                let r = Compactor.undo(library: TranscriptStore.library)
                message = "Restored \(r.restored)" + (r.failed.isEmpty ? "." : "; \(r.failed.count) couldn't be restored.")
                Library.shared.reload()
                Task { await measure() }
            }
        } message: {
            Text("The compact copies are kept in the backup folder under “Undone”.")
        }
    }

    private func measure() async {
        let lib = TranscriptStore.library
        let days = archiveDays
        let (size, backup, p, a) = await Task.detached(priority: .utility) {
            (Compactor.folderSize(lib), Compactor.folderSize(Compactor.backupRoot), Compactor.plan(library: lib),
             days > 0 ? Compactor.planArchive(library: lib, days: days) : Compactor.Plan())
        }.value
        archivePlan = a
        librarySize = size
        backupSize = backup
        plan = p
    }
}
