import GaiaSDK
import SwiftUI
import WebKit
import OSLog

struct CompanionFrame: Encodable, Equatable {
    enum Phase: String, Encodable { case idle, attend, busy, speaking }
    var phase: Phase = .idle
    var level: Double = 0
    var style: CompanionDirection.Style = .balanced
    var completed = false
    var interrupt = 0
    var moodReset = 0
    var direction: CompanionDirection?
    var cueId = 0
    var preview = false
}

struct CompanionScene: View {
    let frame: CompanionFrame
    let still: Bool
    @Binding var ready: Bool
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let poster: UIImage? = Bundle.main.url(forResource: "calm", withExtension: "webp",
        subdirectory: "CompanionRenderer/voice-companion").flatMap { UIImage(contentsOfFile: $0.path) }

    var body: some View {
        let animated = !still && !reduceMotion && scene == .active
        ZStack {
            if !ready || !animated {
                if let image = Self.poster {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "sparkles").font(.title).foregroundStyle(.tint)
                }
            }
            if animated {
                CompanionWebView(frame: frame, ready: $ready)
                    .opacity(ready ? 1 : 0.01)
                    .onDisappear { ready = false }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The transparent canvas has no native message handlers, credentials or remote navigation.
/// Only numeric values and validated presentation enums cross into JavaScript.
private struct CompanionWebView: UIViewRepresentable {
    let frame: CompanionFrame
    @Binding var ready: Bool

    func makeCoordinator() -> Coordinator { Coordinator(ready: $ready) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.isUserInteractionEnabled = false
        view.navigationDelegate = context.coordinator
        context.coordinator.start(view)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.push(frame, to: view)
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        view.navigationDelegate = nil
        view.stopLoading()
        view.evaluateJavaScript("window.gaiaCompanion?.dispose()", completionHandler: nil)
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        static let entry = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "CompanionRenderer")
        private let ready: Binding<Bool>
        private var loaded = false
        private var warming = false
        private var last: CompanionFrame?
        private var pending: CompanionFrame?
        private var poll: Task<Void, Never>?
        private var timeout: Task<Void, Never>?
        private var retried = false
        private let log = Logger(subsystem: "com.gaiaframework.gaia", category: "Companion")

        func stop() {
            poll?.cancel()
            timeout?.cancel()
        }

        func start(_ view: WKWebView) {
            guard let url = Self.entry else { return }
            warming = false
            view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            armTimeout(view, after: .seconds(12))
        }

        private func armTimeout(_ view: WKWebView, after duration: Duration) {
            timeout?.cancel()
            timeout = Task { [weak self, weak view] in
                try? await Task.sleep(for: duration)
                guard !Task.isCancelled, let self, let view, !loaded else { return }
                recover(view)
            }
        }

        private func recover(_ view: WKWebView, retry: Bool = true) {
            stop()
            loaded = false
            last = nil
            ready.wrappedValue = false
            view.stopLoading()
            view.evaluateJavaScript("window.gaiaCompanion?.dispose()", completionHandler: nil)
            guard retry, !retried else {
                log.debug("Renderer using still fallback")
                return
            }
            log.debug("Retrying renderer startup")
            retried = true
            start(view)
        }

        init(ready: Binding<Bool>) { self.ready = ready }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let entry = Self.entry, action.targetFrame?.isMainFrame == true,
                  action.request.url?.standardizedFileURL == entry.standardizedFileURL else { return .cancel }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            poll?.cancel()
            poll = Task { [weak self, weak webView] in
                while !Task.isCancelled {
                    guard !Task.isCancelled, let self, let webView else { return }
                    let value = try? await webView.evaluateJavaScript("window.gaiaCompanion?.status()")
                    guard !Task.isCancelled else { return }
                    // The page is responsive. Allow a single graphics warm-up
                    // window, with no extension on subsequent polls.
                    if !warming, value as? String == "loading" {
                        warming = true
                        armTimeout(webView, after: .seconds(30))
                    }
                    if value as? String == "ready" {
                        timeout?.cancel()
                        log.debug("First frame ready")
                        loaded = true
                        ready.wrappedValue = true
                        if let pending { push(pending, to: webView) }
                        return
                    }
                    if let status = value as? String, status == "failed" || status == "still" {
                        recover(webView, retry: status == "failed")
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            recover(webView)
        }

        func push(_ frame: CompanionFrame, to view: WKWebView) {
            pending = frame
            guard loaded, last != frame, let json = try? JSONEncoder().encode(frame) else { return }
            if frame.direction != nil, last?.cueId != frame.cueId {
                log.debug("Forwarding validated direction to renderer")
            }
            last = frame
            let source = "window.gaiaCompanion.update(\(String(decoding: json, as: UTF8.self)))"
            view.evaluateJavaScript(source, completionHandler: nil)
        }
    }
}
