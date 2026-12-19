import AVFoundation
import SwiftUI
import WebKit

/// Plays a meeting's audio. AVPlayer handles m4a/mp4/caf; Meeting Scribe's
/// older recordings are WebM (Opus), which AVFoundation can't open, so those
/// play through a hidden WebKit media element instead.
@MainActor
final class MeetingPlayer: NSObject, ObservableObject, WKNavigationDelegate {
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var isReady = false
    @Published private(set) var url: URL?
    @Published var rate: Float = 1 { didSet { applyRate() } }

    private var player: AVPlayer?
    /// Opus archive files: libopus with NoLACE + bandwidth extension.
    private var opus: OpusEnginePlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private(set) var webView: WKWebView?
    private var poll: Timer?
    private var pendingSeek: Double?
    private var pagePath: URL?

    var usesWebKit: Bool { url?.pathExtension.lowercased() == "webm" }

    func load(_ url: URL?, expectedDuration: Double) {
        guard url != self.url else { return }
        unload()
        self.url = url
        duration = expectedDuration
        guard let url else { return }
        if url.pathExtension.lowercased() == "opus",
           UserDefaults.standard.object(forKey: "enhancedVoice") as? Bool ?? true,
           let p = try? OpusEnginePlayer(url: url) {
            opus = p
            duration = p.duration
            p.rate = rate
            p.onEnd = { [weak self] in
                guard let self else { return }
                self.opus?.pause()
                self.isPlaying = false
            }
            poll = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let p = self.opus else { return }
                    self.currentTime = p.currentTime
                }
            }
            isReady = true
            return
        }
        if usesWebKit {
            let config = WKWebViewConfiguration()
            config.mediaTypesRequiringUserActionForPlayback = []
            let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 2, height: 2), configuration: config)
            web.navigationDelegate = self
            // Load a tiny page with a plain <audio> element. Opening the .webm
            // directly gives WebKit's media document, which autoplays.
            let page = FileManager.default.temporaryDirectory
                .appendingPathComponent("VoiceInkMeetings-player-\(UUID().uuidString).html")
            let src = url.absoluteString.replacingOccurrences(of: "\"", with: "%22")
            try? "<!doctype html><audio preload=\"auto\" src=\"\(src)\"></audio>"
                .write(to: page, atomically: true, encoding: .utf8)
            pagePath = page
            web.loadFileURL(page, allowingReadAccessTo: URL(fileURLWithPath: "/"))
            webView = web
            poll = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.pollWeb() }
            }
        } else {
            let p = AVPlayer(url: url)
            p.actionAtItemEnd = .pause
            player = p
            timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.currentTime = t.seconds.isFinite ? t.seconds : 0
                    self.isPlaying = (self.player?.rate ?? 0) > 0
                }
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: p.currentItem, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.isPlaying = false } }
            Task {
                if let d = try? await p.currentItem?.asset.load(.duration), d.seconds.isFinite, d.seconds > 0 {
                    self.duration = d.seconds
                }
                self.isReady = true
            }
        }
    }

    func unload() {
        opus?.stop()
        opus = nil
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        player = nil
        poll?.invalidate()
        poll = nil
        webView?.stopLoading()
        webView = nil
        if let pagePath { try? FileManager.default.removeItem(at: pagePath) }
        pagePath = nil
        url = nil
        isReady = false
        isPlaying = false
        currentTime = 0
    }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        if let opus {
            opus.rate = rate
            if (try? opus.play()) != nil { isPlaying = true }
        } else if let player {
            player.playImmediately(atRate: rate)
            isPlaying = true
        } else if webView != nil {
            js("m.playbackRate=\(rate); m.play();")
            isPlaying = true
        }
    }

    func pause() {
        opus?.pause()
        player?.pause()
        if webView != nil { js("m.pause();") }
        isPlaying = false
    }

    func seek(to seconds: Double, andPlay: Bool = false) {
        let t = max(0, min(seconds, duration > 0 ? duration : seconds))
        currentTime = t
        if let opus {
            opus.seek(to: t)
        } else if let player {
            player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        } else if webView != nil {
            if isReady { js("m.currentTime=\(t);") } else { pendingSeek = t }
        }
        if andPlay { play() }
    }

    func skip(_ delta: Double) { seek(to: currentTime + delta) }

    private func applyRate() {
        opus?.rate = rate
        if let player, isPlaying { player.rate = rate }
        if webView != nil { js("m.playbackRate=\(rate);") }
    }

    private func js(_ body: String) {
        webView?.evaluateJavaScript("(function(){var m=document.querySelector('video,audio'); if(!m) return; \(body)})()")
    }

    private func pollWeb() {
        webView?.evaluateJavaScript(
            "(function(){var m=document.querySelector('video,audio'); return m ? [m.currentTime, m.duration || 0, m.paused ? 1 : 0] : null})()"
        ) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, let v = result as? [Double], v.count == 3 else { return }
                self.currentTime = v[0]
                if v[1].isFinite, v[1] > 0 { self.duration = v[1] }
                self.isPlaying = v[2] == 0
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            js("m.autoplay=false; m.pause();")
            isReady = true
            if let t = pendingSeek { pendingSeek = nil; js("m.currentTime=\(t);") }
        }
    }
}

/// Keeps the WebKit player in the view hierarchy (WebKit pauses media in
/// views that aren't in a window). It is 2×2 points and invisible.
struct WebAudioHost: NSViewRepresentable {
    @ObservedObject var player: MeetingPlayer

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 2, height: 2))
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        guard let web = player.webView else {
            v.subviews.forEach { $0.removeFromSuperview() }
            return
        }
        if web.superview !== v {
            v.subviews.forEach { $0.removeFromSuperview() }
            web.frame = v.bounds
            v.addSubview(web)
        }
    }
}
