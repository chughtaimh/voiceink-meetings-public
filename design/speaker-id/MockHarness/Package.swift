// swift-tools-version: 6.2
// Design-only harness: renders the Speaker ID mock-ups to PNG at 2x.
// It copies the app's Theme (Sources/VoiceInkMeetings/UI/Theme.swift) and
// never links or modifies the real app.
import PackageDescription

let package = Package(
    name: "SpeakerIDMocks",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "SpeakerIDMocks",
            path: "Sources/SpeakerIDMocks",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
