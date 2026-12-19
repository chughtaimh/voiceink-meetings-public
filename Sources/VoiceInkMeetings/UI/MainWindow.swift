import AppKit
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case record = "Record"
    case importFile = "Import"
    case meetings = "Meetings"
    case people = "People"
    case settings = "Settings"
    var id: String { rawValue }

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
        case .people: return Color(nsColor: .systemBlue)
        case .settings: return Theme.Sidebar.settings
        }
    }

    static let primary: [Page] = [.record, .importFile, .meetings, .people]
    static let secondary: [Page] = [.settings]
}

@MainActor
final class Navigation: ObservableObject {
    static let shared = Navigation()
    @Published var page: Page = .record
    @Published var selectedMeetingID: String?
    /// People page: a person's id, or "review" for the review queue.
    @Published var selectedPersonID: String?
    @Published var searchText = ""
    /// Bumped to focus the sidebar search field (⌘F).
    @Published var searchFocusRequest = 0

    func openMeeting(folder: URL) {
        page = .meetings
        searchText = ""
        selectedMeetingID = folder.standardizedFileURL.path
        if !Library.shared.meetings.contains(where: { $0.id == selectedMeetingID }) {
            Library.shared.reload()
        }
    }
}

enum WindowLayout {
    static let minWidth: CGFloat = 960
    static let minHeight: CGFloat = 620
    static let defaultWidth: CGFloat = 1180
    static let defaultHeight: CGFloat = 800
}

/// Owns the main window. The app lives in the menu bar; while this window
/// is open it also shows in the Dock and ⌘-Tab, like VoiceInk.
@MainActor
final class WindowController: NSObject, NSWindowDelegate {
    static let shared = WindowController()
    private var window: NSWindow?

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.setActivationPolicy(.regular)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Library.shared.reload()
    }

    private func makeWindow() -> NSWindow {
        let root = RootView()
            .environmentObject(AppState.shared)
            .environmentObject(Navigation.shared)
            .environmentObject(Library.shared)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: WindowLayout.defaultWidth, height: WindowLayout.defaultHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: root)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "VoiceInk Meetings"
        window.backgroundColor = .clear
        window.isOpaque = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.minSize = NSSize(width: WindowLayout.minWidth, height: WindowLayout.minHeight)
        window.delegate = self
        if !window.setFrameUsingName("VoiceInkMeetingsMainWindow") { window.center() }
        window.setFrameAutosaveName("VoiceInkMeetingsMainWindow")
        return window
    }

    func windowWillClose(_ notification: Notification) {
        // Back to menu-bar only once the window is gone.
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

// MARK: - Root

struct RootView: View {
    @EnvironmentObject var nav: Navigation
    @State private var displayRevision = 0

    var body: some View {
        HStack(spacing: 0) {
            Sidebar()
                .zIndex(1)
            Group {
                switch nav.page {
                case .record: RecordView()
                case .importFile: ImportView()
                case .meetings: MeetingsView()
                case .people: PeopleView()
                case .settings: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(AppWindowBackground())
        .id(displayRevision)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)) { _ in
            displayRevision += 1
        }
        .background(hiddenShortcuts)
        .frame(minWidth: WindowLayout.minWidth, minHeight: WindowLayout.minHeight)
    }

    /// In-window keyboard shortcuts (the app has no menu bar of its own).
    private var hiddenShortcuts: some View {
        ZStack {
            Button("Search") { nav.searchFocusRequest += 1 }.keyboardShortcut("f", modifiers: .command)
            Button("Record") { nav.page = .record }.keyboardShortcut("1", modifiers: .command)
            Button("Import") { nav.page = .importFile }.keyboardShortcut("2", modifiers: .command)
            Button("Meetings") { nav.page = .meetings }.keyboardShortcut("3", modifiers: .command)
            Button("People") { nav.page = .people }.keyboardShortcut("4", modifiers: .command)
            Button("Import File") { ImportView.choose() }.keyboardShortcut("o", modifiers: .command)
            Button("Settings") { nav.page = .settings }.keyboardShortcut(",", modifiers: .command)
            Button("Close") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w", modifiers: .command)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Sidebar

enum SidebarLayout {
    static let width: CGFloat = 220
    static let inset: CGFloat = 10
    static let topInset: CGFloat = 40
    static let rowHeight: CGFloat = 38
    static let rowRadius: CGFloat = Theme.Radius.medium
    static let trailingRadius: CGFloat = Theme.Radius.large
}

struct Sidebar: View {
    @EnvironmentObject var nav: Navigation
    @EnvironmentObject var state: AppState
    @EnvironmentObject var library: Library
    @ObservedObject private var speakerID = SpeakerIDStore.shared

    var body: some View {
        VStack(spacing: 0) {
            SidebarSearchField(text: $nav.searchText, focusRequest: nav.searchFocusRequest)
                .padding(.horizontal, SidebarLayout.inset)
                .padding(.top, SidebarLayout.topInset)
                .padding(.bottom, 12)
                .onChange(of: nav.searchText) { _, q in
                    if !q.isEmpty { nav.page = .meetings }
                }

            VStack(spacing: 3) {
                ForEach(Page.primary) { page in
                    SidebarRow(page: page, isSelected: nav.page == page, badge: badge(for: page),
                               dot: page == .people && !speakerID.reviewItems.isEmpty) { nav.page = page }
                }
            }
            .padding(.horizontal, SidebarLayout.inset)

            Spacer(minLength: 16)

            if state.isRecording || state.isProcessing || !library.notesInProgress.isEmpty {
                SidebarStatus()
                    .padding(.horizontal, SidebarLayout.inset)
                    .padding(.bottom, 10)
                    .onTapGesture { nav.page = .record }
            }

            VStack(spacing: 3) {
                ForEach(Page.secondary) { page in
                    SidebarRow(page: page, isSelected: nav.page == page, badge: nil) { nav.page = page }
                }
            }
            .padding(.horizontal, SidebarLayout.inset)
            .padding(.bottom, 14)
        }
        .frame(width: SidebarLayout.width)
        .frame(maxHeight: .infinity)
        .background(SidebarBackground())
        .ignoresSafeArea(.container, edges: .top)
    }

    private func badge(for page: Page) -> String? {
        switch page {
        case .meetings: return library.meetings.isEmpty ? nil : "\(library.meetings.count)"
        case .people:
            let n = speakerID.data.people.filter { speakerID.data.meetingCount($0.id) >= 2 || $0.isMe }.count
            return n == 0 ? nil : "\(n)"
        default: return nil
        }
    }
}

private struct SidebarBackground: View {
    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            bottomTrailingRadius: SidebarLayout.trailingRadius, topTrailingRadius: SidebarLayout.trailingRadius,
            style: .continuous)
    }

    var body: some View {
        VisualEffectView(material: .sidebar, blendingMode: .behindWindow)
            .overlay(Theme.Backdrop.chrome)
            .clipShape(shape)
            .overlay {
                shape.stroke(Theme.Border.control.opacity(0.55), lineWidth: 2)
                    .clipShape(shape)
                    .mask(alignment: .trailing) { Rectangle().frame(width: SidebarLayout.trailingRadius + 2) }
            }
            .ignoresSafeArea(.container, edges: .top)
    }
}

private struct SidebarRow: View {
    let page: Page
    let isSelected: Bool
    let badge: String?
    var dot = false
    let action: () -> Void
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: SidebarLayout.rowRadius, style: .continuous) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                IconTile(systemName: page.icon, background: page.tint)
                Text(page.rawValue)
                    .font(.body.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if dot && !isSelected {
                    Circle().fill(Theme.Accent.primary).frame(width: 7, height: 7)
                        .accessibilityLabel(Text("Something to review"))
                }
                if let badge {
                    Text(badge)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isSelected ? Theme.Text.onAccent.opacity(0.85) : Theme.Text.secondary)
                }
            }
            .foregroundStyle(isSelected ? Theme.Text.onAccent : Theme.Text.primary)
            .padding(.leading, 8)
            .padding(.trailing, 10)
            .frame(height: SidebarLayout.rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                shape.fill(isSelected ? Theme.Accent.primary : .clear)
                    .overlay { shape.strokeBorder(isSelected ? Theme.Text.onAccent.opacity(0.18) : .clear, lineWidth: 1) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.12), value: isSelected)
    }
}

/// Small live status above Settings while recording or transcribing.
private struct SidebarStatus: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var library: Library
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 8) {
            if state.isRecording {
                Circle().fill(Theme.Status.error).frame(width: 9, height: 9)
                    .opacity(pulse ? 0.35 : 1)
                    .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { pulse = true } }
                Text("Recording").font(.callout.weight(.semibold))
                Spacer()
                Text(Format.duration(state.elapsed)).font(.callout.monospacedDigit()).foregroundStyle(Theme.Text.secondary)
            } else if let msg = state.processingMessage {
                ProgressView().controlSize(.small)
                Text(msg).font(.callout).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            } else if let msg = library.notesInProgress.values.first {
                Image(systemName: "sparkles").foregroundStyle(.purple)
                Text(msg).font(.callout).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: SidebarLayout.rowRadius, style: .continuous).fill(Theme.Surface.subtle))
        .contentShape(Rectangle())
    }
}

struct SidebarSearchField: View {
    @Binding var text: String
    let focusRequest: Int
    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: SidebarLayout.rowRadius, style: .continuous) }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.semibold))
                .foregroundStyle(isFocused ? Theme.Text.primary : Theme.Text.secondary)
            TextField("Search meetings", text: $text)
                .textFieldStyle(.plain)
                .font(.body.weight(.medium))
                .focused($isFocused)
                .onKeyPress(.escape) {
                    text = ""
                    isFocused = false
                    return .handled
                }
            if !text.isEmpty {
                Button {
                    text = ""
                    isFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear")
            } else if !isFocused {
                Text(verbatim: "⌘F")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .frame(height: 18)
                    .background(Theme.Surface.subtle, in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(height: 34)
        .background { shape.fill(isFocused ? Theme.Surface.control : (isHovered ? Theme.Surface.card : Theme.Surface.subtle)) }
        .overlay { shape.strokeBorder(isFocused ? Theme.Accent.foreground : Theme.Surface.subtle, lineWidth: 1) }
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: SidebarLayout.rowRadius + 2.5, style: .continuous)
                    .stroke(Theme.Accent.border, lineWidth: 3)
                    .padding(-2.5)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(shape)
        .onTapGesture { isFocused = true }
        .onHover { isHovered = $0 }
        .onChange(of: focusRequest) { _, _ in isFocused = true }
    }
}
