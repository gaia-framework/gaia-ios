import CryptoKit
import GaiaSDK
import SwiftUI
import WebKit

struct LayerDraft {
    let svg: String
    let edits: [String: Any]

    init(svg: String, edits: [String: Any]) throws {
        guard !svg.isEmpty, svg.utf8.count <= 18 * 1024 * 1024, edits.count <= 6000,
              JSONSerialization.isValidJSONObject(edits) else { throw NativeImageError.invalid }
        self.svg = svg
        self.edits = edits
    }

    init(_ dictionary: [String: Any]) throws {
        guard let svg = dictionary["svg"] as? String, let edits = dictionary["edits"] as? [String: Any] else { throw NativeImageError.invalid }
        try self.init(svg: svg, edits: edits)
    }

    var dictionary: [String: Any] { ["svg": svg, "edits": edits] }

    static func location(_ scope: [String]) throws -> URL {
        let hash = SHA256.hash(data: try JSONEncoder().encode(scope)).map { String(format: "%02x", $0) }.joined()
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true).appendingPathComponent("LayerDrafts", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
        return directory.appendingPathComponent(hash + ".json")
    }
}

struct NativeLayerEditor: View {
    let item: MediaItem
    let service: MediaLibraryService
    @Environment(\.dismiss) private var dismiss
    @State private var initial: LayerDraft?
    @State private var draftURL: URL?
    @State private var shareURL: IdentifiableURL?
    @State private var original = false
    @State private var busy = true
    @State private var preparing = false
    @State private var restoredFromDisk = false
    @State private var dirty = false
    @State private var confirmClose = false
    @State private var error: String?
    @State private var authority: UUID?

    var body: some View {
        NavigationStack {
            VStack {
                if busy { ProgressView(preparing ? "Preparing editable layers…" : "Opening layers…") }
                if let initial {
                    LayerCanvas(draft: initial, saveOnOpen: !restoredFromDisk, onMessage: handle, onError: { error = $0 })
                } else if !busy {
                    SavedImageView(reference: SavedImageReference(mediaId: item.id), service: service, showActions: false, maximumHeight: 300)
                    Button("Prepare editable layers") { Task { await prepare() } }.buttonStyle(.borderedProminent)
                }
                if let error { Text(error).foregroundStyle(.red).padding(.horizontal) }
            }
            .navigationTitle("Edit layers").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { if dirty { confirmClose = true } else { dismiss() } }.disabled(preparing)
                }
            }
            .confirmationDialog("Discard unsaved edits?", isPresented: $confirmClose) {
                Button("Discard edits", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .sheet(isPresented: $original) {
                NavigationStack {
                    SavedImageView(reference: SavedImageReference(mediaId: item.id), service: service, showActions: false, maximumHeight: 720)
                        .navigationTitle("Original image")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { original = false }
                            }
                        }
                }
            }
            .sheet(item: $shareURL, onDismiss: cleanExport) { file in LibraryShareSheet(items: [file.url]) }
            .task { await restore() }
        }
        .interactiveDismissDisabled(dirty || preparing)
        .onDisappear { cleanExport() }
    }

    @State private var exportDirectory: URL?
    private func cleanExport() {
        if let exportDirectory { try? FileManager.default.removeItem(at: exportDirectory) }
        exportDirectory = nil
    }

    private func restore() async {
        authority = service.authorizationGeneration
        do {
            let scope = try await service.layerDraftScope()
            try Task.checkCancellation()
            guard authority == service.authorizationGeneration else { return }
            let url = try LayerDraft.location(scope + [item.id])
            draftURL = url
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw NativeImageError.invalid }
                initial = try LayerDraft(value)
                restoredFromDisk = true
            }
        } catch { self.error = "Local draft unavailable. You can still prepare and export layers." }
        busy = false
    }

    private func prepare() async {
        guard !busy, authority == service.authorizationGeneration else { return }
        busy = true; preparing = true; error = nil
        defer { busy = false; preparing = false }
        do {
            let svg = try await service.createLayerDocument(sourceMediaId: item.id)
            guard authority == service.authorizationGeneration else { return }
            initial = try LayerDraft(svg: svg, edits: [:])
        } catch { self.error = error.localizedDescription }
    }

    private func handle(_ message: [String: Any], _ web: WKWebView) {
        guard authority == service.authorizationGeneration else { dismiss(); return }
        do {
            switch message["type"] as? String {
            case "dirty": dirty = message["dirty"] as? Bool == true
            case "original": original = true
            case "save":
                guard let draftURL else { throw NSError(domain: "GaiaLayers", code: 1, userInfo: [NSLocalizedDescriptionKey: "Device storage is unavailable. Export your edits to keep them."]) }
                let draft = try LayerDraft(message)
                try JSONSerialization.data(withJSONObject: draft.dictionary).write(to: draftURL, options: [.atomic, .completeFileProtection])
                web.evaluateJavaScript("window.gaiaLayers.saved()", completionHandler: nil)
                dirty = false; error = nil
            case "export":
                guard let format = message["format"] as? String, let payload = message["data"] as? String,
                      payload.utf8.count <= 96 * 1024 * 1024 else { throw NativeImageError.oversized }
                let data: Data
                if format == "svg" { data = Data(payload.utf8) }
                else if format == "png", let png = Data(base64Encoded: payload), png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) { data = png }
                else { throw NativeImageError.invalid }
                cleanExport()
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                exportDirectory = directory
                let file = directory.appendingPathComponent("Edited image." + format)
                try data.write(to: file, options: [.atomic, .completeFileProtection])
                shareURL = IdentifiableURL(url: file)
            default: break
            }
        } catch {
            if message["type"] as? String == "save" { web.evaluateJavaScript("window.gaiaLayers.saveFailed()", completionHandler: nil) }
            self.error = error.localizedDescription
        }
    }
}

// WebKit on iOS can focus a canvas button without forwarding hardware arrow keys.
private final class LayerKeyboardWebView: WKWebView {
    private var canvasFocused = false

    func setCanvasFocus(_ focused: Bool) {
        canvasFocused = focused
        if focused {
            becomeFirstResponder()
        } else if isFirstResponder {
            resignFirstResponder()
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        guard canvasFocused && isFirstResponder else { return super.keyCommands }
        let arrows = [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow,
                      UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow]
        return (super.keyCommands ?? []) + arrows.flatMap { arrow in
            [UIKeyModifierFlags(), .shift].map { flags in
                let command = UIKeyCommand(input: arrow, modifierFlags: flags, action: #selector(nudge(_:)))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }
    }

    @objc private func nudge(_ command: UIKeyCommand) {
        let step = command.modifierFlags.contains(.shift) ? 10 : 1
        let dx: Int
        let dy: Int
        switch command.input {
        case UIKeyCommand.inputLeftArrow: (dx, dy) = (-step, 0)
        case UIKeyCommand.inputRightArrow: (dx, dy) = (step, 0)
        case UIKeyCommand.inputUpArrow: (dx, dy) = (0, -step)
        case UIKeyCommand.inputDownArrow: (dx, dy) = (0, step)
        default: return
        }
        callAsyncJavaScript("window.gaiaLayers.nudge(dx, dy)", arguments: ["dx": dx, "dy": dy],
                            in: nil, in: .page, completionHandler: nil)
    }
}

struct LayerCanvas: UIViewRepresentable {
    let draft: LayerDraft
    var saveOnOpen = true
    let onMessage: ([String: Any], WKWebView) -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "gaiaLayers")
        let web = LayerKeyboardWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        let rule = #"[{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^file:"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "GaiaOfflineLayers-v1", encodedContentRuleList: rule) { [weak web] rules, _ in
            guard let web else { return }
            guard let rules, let url = Bundle.main.url(forResource: "gaia-layer-editor", withExtension: "html"),
                  let page = try? String(contentsOf: url, encoding: .utf8) else {
                onError("The offline layer editor could not be loaded.")
                return
            }
            web.configuration.userContentController.add(rules)
            web.loadHTMLString(page, baseURL: nil)
        }
        return web
    }

    func updateUIView(_ webView: WKWebView, context: Context) { context.coordinator.host = self }
    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.stopLoading()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "gaiaLayers")
        web.navigationDelegate = nil
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var host: LayerCanvas
        private var opened = false
        init(_ host: LayerCanvas) { self.host = host }

        func webView(_ web: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(navigationAction.targetFrame?.isMainFrame == true &&
                            navigationAction.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let web = message.webView, let payload = message.body as? [String: Any] else { return }
            if payload["type"] as? String == "ready" {
                guard !opened else { return }
                opened = true
                Task {
                    do {
                        // Persist freshly prepared layers once. Reopening a saved draft should
                        // not copy the entire SVG back across the bridge and rewrite the file.
                        let value = try await web.callAsyncJavaScript(
                            "if (!window.gaiaLayers.open(documentData) || !saveOnOpen) return null; return window.gaiaLayers.snapshot();",
                            arguments: ["documentData": host.draft.dictionary, "saveOnOpen": host.saveOnOpen],
                            in: nil, contentWorld: .page)
                        if var snapshot = value as? [String: Any] {
                            snapshot["type"] = "save"
                            host.onMessage(snapshot, web)
                        }
                    } catch { host.onError(error.localizedDescription) }
                }
            } else if opened && payload["type"] as? String == "canvasFocus" {
                (web as? LayerKeyboardWebView)?.setCanvasFocus(payload["active"] as? Bool == true)
            } else if opened { host.onMessage(payload, web) }
        }
    }
}
