import AVFoundation
import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    /// Set while recording. Recording and transcribing can overlap: a new
    /// meeting can start while the previous one is still being processed.
    @Published private(set) var recordingSince: Date?
    @Published private(set) var processingMessage: String?
    @Published private(set) var queuedCount = 0
    @Published var lastFolder: URL?
    @Published var lastError: String?
    @Published var warning: String?
    @Published private(set) var pendingCount = 0
    @Published private(set) var now = Date()
    /// Live peak levels in dBFS while recording.
    @Published private(set) var micLevel: Float = -120
    @Published private(set) var systemLevel: Float = -120

    private var recorder: MeetingRecorder?
    private var queue: [URL] = []
    private var timer: Timer?

    /// Holds this process's pid while recording, transcribing or writing
    /// notes; external update scripts can check it before replacing the app.
    nonisolated static let lockURL = TranscriptStore.stagingRoot.deletingLastPathComponent().appendingPathComponent("recording.lock")

    func refreshBusyLock() {
        let busy = isRecording || !queue.isEmpty || !Library.shared.notesInProgress.isEmpty || Housekeeping.shared.isBusy
        if busy {
            try? "\(ProcessInfo.processInfo.processIdentifier)".write(to: Self.lockURL, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: Self.lockURL)
        }
    }

    init() {
        refreshPending()
    }

    var isRecording: Bool { recordingSince != nil }
    var isProcessing: Bool { processingMessage != nil }
    var elapsed: TimeInterval { recordingSince.map { now.timeIntervalSince($0) } ?? 0 }

    // MARK: Open at login

    var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            lastError = "Couldn't change Open at Login: \(error.localizedDescription)"
        }
        objectWillChange.send()
    }

    // MARK: Recording

    func toggle() { isRecording ? stop() : start() }

    func start() {
        guard !isRecording else { return }
        guard LaunchGuard.isInstalledCopy else {
            lastError = LaunchGuard.notInstalledMessage
            return
        }
        lastError = nil
        warning = nil
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            Task { @MainActor in
                guard granted else {
                    self.lastError = "Microphone access is off. Turn it on in System Settings › Privacy & Security › Microphone."
                    self.notify("Can't record", self.lastError ?? "")
                    return
                }
                self.beginRecording()
            }
        }
    }

    private func beginRecording() {
        guard !isRecording, LaunchGuard.isInstalledCopy else { return }
        let stamp = TranscriptStore.formatter("yyyy-MM-dd HH.mm.ss").string(from: Date())
        let folder = TranscriptStore.stagingRoot.appendingPathComponent(stamp, isDirectory: true)
        let recorder = MeetingRecorder(folder: folder)
        do {
            try recorder.start()
        } catch {
            lastError = "Couldn't start recording: \(error.localizedDescription)"
            notify("Recording failed", lastError ?? "")
            return
        }
        if let e = recorder.systemError {
            warning = "Call audio isn't being captured (\(e.localizedDescription)). Only your mic is recording."
        }
        self.recorder = recorder
        recordingSince = Date()
        refreshBusyLock()
        now = Date()
        Processor.prewarm()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            Task { @MainActor in AppState.shared.tick() }
        }
    }

    private func tick() {
        now = Date()
        guard let recorder else { return }
        let l = recorder.levels
        // Fast attack, slow release, like a VU meter.
        micLevel = l.mic > micLevel ? l.mic : max(l.mic, micLevel - 3)
        systemLevel = l.system > systemLevel ? l.system : max(l.system, systemLevel - 3)
    }

    func stop() {
        guard let recorder = endRecording() else { return }
        enqueue(recorder.folder)
    }

    /// Stops and keeps the tracks as a pending recording (used when quitting).
    func stopWithoutProcessing() { _ = endRecording() }

    /// Stops and deletes the recording.
    func discard() {
        guard let recorder = endRecording() else { return }
        try? FileManager.default.removeItem(at: recorder.folder)
        refreshPending()
    }

    private func endRecording() -> MeetingRecorder? {
        guard let recorder else { return nil }
        _ = recorder.stop()
        self.recorder = nil
        recordingSince = nil
        refreshBusyLock()
        timer?.invalidate()
        timer = nil
        micLevel = -120
        systemLevel = -120
        return recorder
    }

    // MARK: Import

    /// Imports audio/video files: each is converted to a staging folder and
    /// queued like a recording (transcript, speakers, notes).
    func importFiles(_ urls: [URL]) {
        for url in urls {
            Task { @MainActor in
                let name = url.lastPathComponent
                if !isProcessing { processingMessage = "Reading \(name)…" }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do {
                    let staging = try await Importer.stage(url)
                    enqueue(staging)
                } catch {
                    lastError = error.localizedDescription
                    notify("Import failed", error.localizedDescription)
                    if queue.isEmpty { processingMessage = nil }
                }
            }
        }
    }

    // MARK: Processing

    func processPending() {
        for url in Processor.pending(excluding: recorder?.folder) where !queue.contains(url) { enqueue(url) }
    }

    private func enqueue(_ url: URL) {
        guard LaunchGuard.isInstalledCopy else {
            lastError = LaunchGuard.notInstalledMessage
            return
        }
        queue.append(url)
        refreshBusyLock()
        queuedCount = queue.count - 1
        if queue.count == 1 { runQueue() }
    }

    private func runQueue() {
        guard let staging = queue.first else {
            processingMessage = nil
            queuedCount = 0
            refreshPending()
            refreshBusyLock()
            return
        }
        processingMessage = "Starting…"
        queuedCount = queue.count - 1
        Task { @MainActor in
            do {
                let folder = try await Processor.process(staging: staging, library: TranscriptStore.library) { msg in
                    Task { @MainActor in AppState.shared.processingMessage = msg }
                }
                lastFolder = folder
                Library.shared.reload()
                notify("Transcript ready", folder.lastPathComponent, folder: folder)
                // Notes follow in the background; the transcript is already usable.
                if NotesWriter.autoEnabled,
                   let m = Library.summary(folder: folder.standardizedFileURL, modified: Date()), m.turnCount > 0 {
                    Library.shared.writeNotes(m)
                }
            } catch {
                lastError = "Transcription failed: \(error.localizedDescription). The audio is kept; use Process Pending Recordings to retry."
                notify("Transcription failed", error.localizedDescription)
            }
            queue.removeFirst()
            runQueue()
        }
    }

    func refreshPending() {
        pendingCount = Processor.pending(excluding: recorder?.folder).filter { !queue.contains($0) }.count
    }

    // MARK: Helpers

    func openLast() {
        guard let f = lastFolder else { return }
        WindowController.shared.show()
        Navigation.shared.openMeeting(folder: f)
    }

    func openLibrary() {
        let lib = TranscriptStore.library
        try? FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        NSWorkspace.shared.open(lib)
    }

    func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = TranscriptStore.library
        panel.prompt = "Use This Folder"
        panel.message = "Choose where meetings are saved. Meeting Scribe's Transcripts folder keeps one library."
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            UserDefaults.standard.set(url.path, forKey: "libraryFolder")
            objectWillChange.send()
            Library.shared.reload()
        }
    }

    func useDefaultLibrary() {
        UserDefaults.standard.removeObject(forKey: "libraryFolder")
        objectWillChange.send()
        Library.shared.reload()
    }

    func notify(_ title: String, _ body: String, folder: URL? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let folder { content.userInfo = ["folder": folder.path] }
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var launchedAtLogin = false
    private var isDuplicate = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Only one copy may run: two copies answer the same hotkey and record
        // into the same files, which corrupts both recordings. A second copy
        // (say, a development build found by Spotlight) hands over to the
        // running one by opening its window, then quits.
        let me = ProcessInfo.processInfo.processIdentifier
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id)
               .first(where: { $0.processIdentifier != me && !$0.isTerminated }) {
            isDuplicate = true
            if let bundle = other.bundleURL, let show = URL(string: "voiceinkmeetings://show") {
                NSWorkspace.shared.open([show], withApplicationAt: bundle,
                                        configuration: NSWorkspace.OpenConfiguration()) { _, _ in exit(0) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { exit(0) }
            return
        }
        // The launch Apple event is only available this early.
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if isDuplicate { return }
        MainActor.assumeIsolated {
            UNUserNotificationCenter.current().delegate = self
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
            HotkeyCenter.shared.onAction = { action in
                MainActor.assumeIsolated {
                    switch action {
                    case .toggle: AppState.shared.toggle()
                    case .start: AppState.shared.start()
                    case .stop: AppState.shared.stop()
                    case .showWindow: WindowController.shared.show()
                    }
                }
            }
            // Only the installed copy answers the record hotkeys, transcribes
            // waiting recordings and tidies the library (LaunchGuard).
            let installed = LaunchGuard.isInstalledCopy
            if installed { HotkeyCenter.shared.registerAll() }
            // Speaker ID: publish the saved voice prints before any recording is processed.
            SpeakerIDStore.shared.publish()
            Library.shared.reload()
            // Finish anything left waiting by a quit, crash or update.
            AppState.shared.refreshBusyLock()
            if installed && AppState.shared.pendingCount > 0 { AppState.shared.processPending() }
            if installed { Housekeeping.shared.start() } else { AppState.shared.warning = LaunchGuard.notInstalledMessage }

            // Open the window when the user launches the app, but not when
            // macOS starts it at login or a background relaunch passes --background.
            let background = CommandLine.arguments.contains("--background") || launchedAtLogin
            if !background && UserDefaults.standard.object(forKey: "showWindowOnLaunch") as? Bool ?? true {
                WindowController.shared.show()
            }
        }
    }

    /// Clicking the app in the Dock, Launchpad or Spotlight while it runs opens the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if isDuplicate { return false }
        MainActor.assumeIsolated { WindowController.shared.show() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Quitting mid-recording finalizes the tracks first; they are then
    /// processed via Process Pending Recordings.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            if AppState.shared.isRecording { AppState.shared.stopWithoutProcessing() }
        }
        return .terminateNow
    }

    /// voiceinkmeetings://start, ://stop, ://toggle, ://show — for Shortcuts, hotkey tools and testing.
    func application(_ application: NSApplication, open urls: [URL]) {
        if isDuplicate { return }
        // Files dropped on the Dock icon or opened with the app are imported.
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty {
            MainActor.assumeIsolated {
                WindowController.shared.show()
                Navigation.shared.page = .importFile
                AppState.shared.importFiles(files)
            }
        }
        for url in urls where url.scheme == "voiceinkmeetings" {
            let action = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            MainActor.assumeIsolated {
                switch action {
                case "start", "record": AppState.shared.start()
                case "stop": AppState.shared.stop()
                case "toggle": AppState.shared.toggle()
                case "process-pending": AppState.shared.processPending()
                case "show": WindowController.shared.show()
                default: break
                }
            }
        }
    }

    // Show banners even while the app is frontmost.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list] }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let path = response.notification.request.content.userInfo["folder"] as? String
        await MainActor.run {
            WindowController.shared.show()
            if let path { Navigation.shared.openMeeting(folder: URL(fileURLWithPath: path)) }
        }
    }
}

struct VoiceInkMeetingsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @ObservedObject var state = AppState.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent(state: state)
        } label: {
            Image(systemName: state.isRecording ? "record.circle.fill" : "waveform.circle")
        }
    }
}

struct MenuContent: View {
    @ObservedObject var state: AppState
    @ObservedObject var hotkeys = HotkeyCenter.shared

    private func hint(_ a: ShortcutAction) -> String {
        HotkeyCenter.shared.combo(for: a).map { "   " + $0.display } ?? ""
    }

    var body: some View {
        if let since = state.recordingSince {
            Text("Recording · \(Format.duration(state.now.timeIntervalSince(since)))")
        } else if let msg = state.processingMessage {
            Text(msg)
        } else {
            Text("Ready")
        }
        if let w = state.warning { Text("⚠︎ " + w) }
        if let e = state.lastError { Text("⚠︎ " + e) }

        Divider()
        if state.isRecording {
            Button("Stop Recording" + hint(.toggle)) { state.stop() }
        } else {
            Button("Record Meeting" + hint(.toggle)) { state.start() }
        }
        Divider()
        Button("Open VoiceInk Meetings…") { WindowController.shared.show() }
        Button("Import Recording…") {
            WindowController.shared.show()
            ImportView.choose()
        }
        if state.lastFolder != nil {
            Button("Open Last Transcript") { state.openLast() }
        }
        Button("Open Meetings Folder") { state.openLibrary() }
        if state.pendingCount > 0 {
            Button("Process Pending Recordings (\(state.pendingCount))") { state.processPending() }
        }
        Divider()
        Button("Settings…") {
            WindowController.shared.show()
            Navigation.shared.page = .settings
        }
        Button("Quit VoiceInk Meetings") {
            if state.isRecording { state.stop() }
            NSApp.terminate(nil)
        }.keyboardShortcut("q")
    }
}
