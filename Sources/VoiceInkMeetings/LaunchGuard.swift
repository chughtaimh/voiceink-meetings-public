import Foundation

/// Only one real copy of the app may ever record. Two copies (the installed
/// app and a development build) once answered the same hotkey and corrupted
/// both recordings, and a bare development binary has no bundle id, so the
/// running-copy check in AppDelegate cannot see it. So:
/// - the window app starts only from inside a VoiceInk Meetings .app bundle;
/// - an unknown "--" flag is a usage error, never a silent GUI launch;
/// - only /Applications/VoiceInk Meetings.app records, registers the
///   record hotkeys, transcribes waiting recordings and tidies the library.
///   Any other copy (say, build/VoiceInk Meetings.app) can only browse.
enum LaunchGuard {
    static let bundleID = "com.local.VoiceInkMeetings"
    static let installedPath = "/Applications/VoiceInk Meetings.app"
    /// Flags the window app itself understands (`--asr` takes a value).
    static let appFlags: Set<String> = ["--background", "--asr"]

    static var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier == bundleID
    }

    /// The installed copy: the only one allowed to record or change recordings.
    static var isInstalledCopy: Bool {
        isBundledApp && Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path == installedPath
    }

    static let notInstalledMessage =
        "This copy of VoiceInk Meetings isn’t the installed one, so it can’t record or transcribe. Use /Applications/VoiceInk Meetings.app."

    /// Called after every command-line tool has had its turn, right before
    /// the window app would start. Exits instead of starting it when the
    /// launch is wrong.
    static func checkBeforeStartingApp(_ args: [String]) {
        let unknown = args.dropFirst().filter { $0.hasPrefix("--") && !appFlags.contains($0) }
        if !unknown.isEmpty {
            FileHandle.standardError.write(Data((
                "VoiceInkMeetings: unknown or incomplete option \(unknown.joined(separator: " ")).\n"
                + "Command-line tools: --process, --import, --import-chatgpt, --notes, --rename-speaker, --compact-library, "
                + "--archive-library, --audit-compaction, --undo-compaction, --encode-opus, --test-opus-player, "
                + "--speaker-id-build, --speaker-id-report, --speaker-id-tag, --speaker-id-scan, --speaker-id-selftest.\n"
                + "The app itself starts only from \(installedPath).\n").utf8))
            exit(2)
        }
        guard isBundledApp else {
            FileHandle.standardError.write(Data((
                "VoiceInkMeetings: refusing to start the app outside its .app bundle (\(Bundle.main.bundlePath)).\n"
                + "Open \(installedPath) instead, or pass a command-line tool option.\n").utf8))
            exit(3)
        }
    }
}
