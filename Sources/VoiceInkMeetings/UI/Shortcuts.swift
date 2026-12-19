import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A key plus Carbon modifier flags (cmdKey, optionKey, controlKey, shiftKey).
struct KeyCombo: Codable, Equatable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32

    var tokens: [String] {
        var t: [String] = []
        if modifiers & UInt32(controlKey) != 0 { t.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { t.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { t.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { t.append("⌘") }
        t.append(KeyCombo.keyName(keyCode))
        return t
    }

    var display: String { tokens.joined() }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }

    static func modifierTokens(_ flags: NSEvent.ModifierFlags) -> [String] {
        var t: [String] = []
        if flags.contains(.control) { t.append("⌃") }
        if flags.contains(.option) { t.append("⌥") }
        if flags.contains(.shift) { t.append("⇧") }
        if flags.contains(.command) { t.append("⌘") }
        return t
    }

    static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    static let specialKeys: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_Escape: "⎋",
        kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑",
        kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_ANSI_KeypadEnter: "⌤",
    ]

    var isFunctionKey: Bool { KeyCombo.functionKeys[Int(keyCode)] != nil }

    /// The character the key types on the current keyboard layout.
    static func keyName(_ code: UInt32) -> String {
        if let f = functionKeys[Int(code)] { return f }
        if let s = specialKeys[Int(code)] { return s }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return "#\(code)" }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(
                layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, 4, &length, &chars)
        }
        guard status == noErr, length > 0 else { return "#\(code)" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }
}

enum ShortcutAction: String, CaseIterable, Identifiable {
    case toggle, start, stop, showWindow
    var id: String { rawValue }

    var title: String {
        switch self {
        case .toggle: return "Start or stop recording"
        case .start: return "Start recording"
        case .stop: return "Stop recording"
        case .showWindow: return "Show VoiceInk Meetings"
        }
    }

    var detail: String {
        switch self {
        case .toggle: return "One shortcut for both. Works from any app."
        case .start: return "Only starts; does nothing while recording."
        case .stop: return "Only stops and transcribes."
        case .showWindow: return "Brings up this window."
        }
    }

    /// ⌃⌥⌘M ("meeting") toggles by default: rarely used by other apps.
    var defaultCombo: KeyCombo? {
        switch self {
        case .toggle: return KeyCombo(keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(controlKey | optionKey | cmdKey))
        default: return nil
        }
    }

    fileprivate var hotKeyID: UInt32 { UInt32(ShortcutAction.allCases.firstIndex(of: self)! + 1) }
}

/// Registers system-wide shortcuts with Carbon's RegisterEventHotKey, which
/// needs no Accessibility permission (unlike an event tap).
final class HotkeyCenter: ObservableObject {
    static let shared = HotkeyCenter()
    static let changed = Notification.Name("HotkeyCenterChanged")

    var onAction: ((ShortcutAction) -> Void)?
    @Published private(set) var registrationErrors: [ShortcutAction: String] = [:]

    private var refs: [ShortcutAction: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private var suspended = false

    private func key(_ a: ShortcutAction) -> String { "shortcut.\(a.rawValue)" }

    func combo(for action: ShortcutAction) -> KeyCombo? {
        guard let data = UserDefaults.standard.data(forKey: key(action)) else { return action.defaultCombo }
        // An empty value means the user cleared it.
        return try? JSONDecoder().decode(KeyCombo.self, from: data)
    }

    func isDefault(_ action: ShortcutAction) -> Bool { UserDefaults.standard.data(forKey: key(action)) == nil }

    /// Returns an error message, or nil when saved and registered.
    @discardableResult
    func set(_ combo: KeyCombo?, for action: ShortcutAction) -> String? {
        if let combo {
            if let other = ShortcutAction.allCases.first(where: { $0 != action && self.combo(for: $0) == combo }) {
                return "Already used for “\(other.title)”."
            }
            let mods = combo.modifiers & UInt32(cmdKey | optionKey | controlKey)
            if !combo.isFunctionKey {
                if mods == 0 { return "Add ⌘, ⌥ or ⌃ so normal typing isn't captured." }
                if mods == UInt32(cmdKey) { return "Add ⌥ or ⌃: ⌘-only shortcuts clash with app menus." }
            }
        }
        let previous = UserDefaults.standard.data(forKey: key(action))
        UserDefaults.standard.set(combo.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: key(action))
        registerAll()
        if let err = registrationErrors[action] {
            // Another app owns it: put the old one back.
            if let previous { UserDefaults.standard.set(previous, forKey: key(action)) } else {
                UserDefaults.standard.removeObject(forKey: key(action))
            }
            registerAll()
            return err
        }
        NotificationCenter.default.post(name: Self.changed, object: action)
        return nil
    }

    func reset(_ action: ShortcutAction) {
        UserDefaults.standard.removeObject(forKey: key(action))
        registerAll()
        NotificationCenter.default.post(name: Self.changed, object: action)
    }

    /// Unregisters while a recorder is listening, so the current shortcut can be pressed to re-record it.
    func suspend() { suspended = true; unregisterAll() }
    func resume() { suspended = false; registerAll() }

    func registerAll() {
        installHandlerIfNeeded()
        unregisterAll()
        guard !suspended else { return }
        var errors: [ShortcutAction: String] = [:]
        for action in ShortcutAction.allCases {
            guard let combo = combo(for: action) else { continue }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x5649_4D54), id: action.hotKeyID)  // 'VIMT'
            let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs[action] = ref
            } else {
                errors[action] = status == eventHotKeyExistsErr
                    ? "Another app already uses \(combo.display)."
                    : "macOS refused \(combo.display) (error \(status))."
            }
        }
        registrationErrors = errors
    }

    private func unregisterAll() {
        for (_, ref) in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                MemoryLayout<EventHotKeyID>.size, nil, &hk)
            if let action = ShortcutAction.allCases.first(where: { $0.hotKeyID == hk.id }) {
                DispatchQueue.main.async { HotkeyCenter.shared.onAction?(action) }
            }
            return noErr
        }, 1, &spec, nil, &handler)
    }
}

// MARK: - Recorder

/// Click, then press a shortcut. Esc cancels, ⌫ clears. Looks like VoiceInk's keycap recorder.
struct ShortcutRecorder: View {
    let action: ShortcutAction
    @State private var combo: KeyCombo?
    @State private var isRecording = false
    @State private var liveModifiers: NSEvent.ModifierFlags = []
    @State private var error: String?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Button(action: toggleRecording) {
                    KeycapRow(tokens: displayTokens, placeholder: isRecording ? "Press shortcut" : "Record", isRecording: isRecording)
                }
                .buttonStyle(.plain)
                .help(isRecording ? "Press the new shortcut. Esc cancels, ⌫ clears." : "Click to record a new shortcut")

                if isRecording {
                    GlassIconButton(systemImage: "xmark", help: "Cancel", size: 22) { stop() }
                } else if combo != nil {
                    GlassIconButton(systemImage: "xmark", help: "Remove shortcut", size: 22) {
                        error = HotkeyCenter.shared.set(nil, for: action)
                        reload()
                    }
                }
                if !HotkeyCenter.shared.isDefault(action) && action.defaultCombo != nil && !isRecording {
                    GlassIconButton(systemImage: "arrow.counterclockwise", help: "Restore default", size: 22) {
                        HotkeyCenter.shared.reset(action)
                        error = nil
                        reload()
                    }
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(Theme.Status.error)
            }
        }
        .onAppear(perform: reload)
        .onDisappear { if isRecording { stop() } }
        .onReceive(NotificationCenter.default.publisher(for: HotkeyCenter.changed)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: Self.otherRecorderStarted)) { note in
            if (note.object as? String) != action.rawValue, isRecording { stop() }
        }
    }

    private static let otherRecorderStarted = Notification.Name("ShortcutRecorderStarted")

    private var displayTokens: [String] {
        if isRecording { return KeyCombo.modifierTokens(liveModifiers) }
        return combo?.tokens ?? []
    }

    private func reload() {
        combo = HotkeyCenter.shared.combo(for: action)
        if let e = HotkeyCenter.shared.registrationErrors[action] { error = e }
    }

    private func toggleRecording() { isRecording ? stop() : start() }

    private func start() {
        NotificationCenter.default.post(name: Self.otherRecorderStarted, object: action.rawValue)
        error = nil
        isRecording = true
        liveModifiers = []
        HotkeyCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            handle(event)
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
        HotkeyCenter.shared.resume()
        reload()
    }

    private func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.type == .flagsChanged {
            liveModifiers = flags
            return
        }
        let code = Int(event.keyCode)
        if flags.isEmpty, code == kVK_Escape { stop(); return }
        if flags.isEmpty, code == kVK_Delete || code == kVK_ForwardDelete {
            stop()
            error = HotkeyCenter.shared.set(nil, for: action)
            reload()
            return
        }
        let newCombo = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: KeyCombo.carbonModifiers(flags))
        stop()
        error = HotkeyCenter.shared.set(newCombo, for: action)
        reload()
    }
}

struct KeycapRow: View {
    let tokens: [String]
    var placeholder = "Record"
    var isRecording = false
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            if tokens.isEmpty {
                Text(placeholder)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(isRecording ? .primary : .secondary)
                    .padding(.horizontal, 6)
            } else {
                ForEach(Array(tokens.enumerated()), id: \.offset) { _, t in
                    Text(t)
                        .font(.system(compact ? .caption : .subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.Text.primary)
                        .padding(.horizontal, compact ? 4 : 5)
                        .frame(minWidth: compact ? 16 : 20, minHeight: compact ? 14 : 18)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Theme.adaptive(light: .white, dark: NSColor(white: 0.2, alpha: 1)))
                                .shadow(color: Theme.adaptive(light: .systemGray, dark: .black), radius: 0, y: 1))
                }
            }
        }
        .padding(compact ? 2 : 3)
        .frame(minWidth: tokens.isEmpty ? 96 : nil, minHeight: compact ? 20 : 24)
        .fixedSize()
        .background(
            RoundedRectangle(cornerRadius: compact ? 5 : 7, style: .continuous)
                .fill(isRecording ? Theme.Accent.fill : Theme.Surface.subtle))
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 5 : 7, style: .continuous)
                .strokeBorder(isRecording ? Theme.Accent.border : .clear, lineWidth: 1))
    }
}
