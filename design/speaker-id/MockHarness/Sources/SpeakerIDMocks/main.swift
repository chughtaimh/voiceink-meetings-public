import AppKit
import SwiftUI

// Renders every mock to ../screens/*.png at 2x.
// Usage: swift run SpeakerIDMocks [output dir] [only-name-prefix]

struct Backdrop<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .shadow(color: .black.opacity(0.22), radius: 22, y: 10)
            .padding(36)
            .background(LinearGradient(colors: [Color(white: 0.86), Color(white: 0.80)], startPoint: .top, endPoint: .bottom))
    }
}

@MainActor
func render<V: View>(_ name: String, to dir: URL, @ViewBuilder _ view: () -> V) {
    let v = view()
    let root = Backdrop { v }
        .environment(\.colorScheme, .light)
        .environment(\.locale, Locale(identifier: "en_US"))
    let renderer = ImageRenderer(content: root)
    renderer.scale = 2
    renderer.isOpaque = true
    guard let cg = renderer.cgImage else { print("FAILED", name); return }
    let rep = NSBitmapImageRep(cgImage: cg)
    rep.size = NSSize(width: cg.width / 2, height: cg.height / 2)
    let url = dir.appendingPathComponent(name + ".png")
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
    print("wrote", url.lastPathComponent, cg.width, "x", cg.height); fflush(stdout)
}

let args = CommandLine.arguments
let out = URL(fileURLWithPath: args.count > 1 ? args[1] : "../screens", isDirectory: true)
let only = args.count > 2 ? args[2] : ""
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

NSApplication.shared.appearance = NSAppearance(named: .aqua)

MainActor.assumeIsolated {
    NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
        for (name, make) in Screens.all where only.isEmpty || name.hasPrefix(only) {
            render(name, to: out) { make() }
        }
    }
}
