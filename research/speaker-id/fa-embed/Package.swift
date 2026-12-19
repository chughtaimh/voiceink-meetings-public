// swift-tools-version: 5.9
// Research harness only: embeds time spans of a 16 kHz mono WAV with FluidAudio's speaker models.
// Depends on the app's pinned FluidAudio checkout (rev 5be40c5) by local path; never touches the app.
import PackageDescription

let package = Package(
    name: "fa-embed",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "fa-embed", targets: ["fa-embed"]),
        .executable(name: "fa-diarize", targets: ["fa-diarize"]),
    ],
    dependencies: [
        .package(path: "../../../.build/checkouts/FluidAudio")
    ],
    targets: [
        .executableTarget(
            name: "fa-embed",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/fa-embed"
        ),
        .executableTarget(
            name: "fa-diarize",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/fa-diarize"
        ),
    ]
)
