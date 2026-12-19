// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VoiceInkMeetings",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Pinned to the revision VoiceInk built against (see README). VoiceInk
        // follows FluidAudio's main branch; pinning protects this app from
        // upstream breakage. Bump deliberately, never automatically.
        .package(
            url: "https://github.com/FluidInference/FluidAudio",
            revision: "5be40c5efd544dfa8dcc6feea22c8068e5a10763",
            traits: ["Diarizer"]
        )
    ],
    targets: [
        // libopus 1.6.1 with OSCE (NoLACE + bandwidth extension), vendored:
        // see Sources/COpus/README.md.
        .target(
            name: "COpus",
            path: "Sources/COpus",
            exclude: ["COPYING", "README.md", "celt/mini_kfft.c", "dnn/dred_rdovae_dec_data.c", "dnn/dred_rdovae_enc_data.c"],
            publicHeadersPath: "include",
            cSettings: [
                .define("HAVE_CONFIG_H"),
                .headerSearchPath("."), .headerSearchPath("celt"), .headerSearchPath("silk"),
                .headerSearchPath("silk/float"), .headerSearchPath("dnn"), .headerSearchPath("src"),
                .unsafeFlags(["-O2", "-Wno-everything"]),
            ]
        ),
        .executableTarget(
            name: "VoiceInkMeetings",
            dependencies: ["COpus", .product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/VoiceInkMeetings",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
