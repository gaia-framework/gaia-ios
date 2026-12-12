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
        guard scope.count == 3, scope.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw NativeImageError.unavailable
        }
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

extension EnvironmentValues {
    @Entry var layerEditorWindow: UUID?
}

/// Each account-scoped file can have one writer. A second window must not
/// offer a second paid preparation or overwrite edits made in the first.
@MainActor
final class LayerEditorRegistry: ObservableObject {
    static let shared = LayerEditorRegistry()
    @Published private var windows: [URL: UUID] = [:]

    func isEditing(in window: UUID) -> Bool { windows.values.contains(window) }

    func acquire(_ file: URL, in window: UUID) -> Lease? {
        guard windows[file] == nil else { return nil }
        windows[file] = window
        return Lease(file: file) { [weak self] in self?.windows[file] = nil }
    }

    // Tie ownership to the presented editor, including when an export sheet covers it.
    final class Lease {
        let file: URL
        private let release: @MainActor @Sendable () -> Void

        fileprivate init(file: URL, release: @escaping @MainActor @Sendable () -> Void) {
            self.file = file
            self.release = release
        }

        deinit { Task { @MainActor [release] in release() } }
    }
}

/// The provider returns untrusted SVG. Only a snapshot from the offline
/// sanitizer can become a file. Local retries must not start another request.
struct LayerEditingSession {
    enum Phase: Equatable {
        case restoring, unavailable, inUse, ready, requesting, opening, editing, openFailed
    }

    private(set) var phase: Phase = .restoring
    private(set) var draft: LayerDraft?
    private(set) var needsInitialSave = false
    private var file: URL?

    var blocksClose: Bool { phase == .requesting || (phase == .opening && needsInitialSave) }

    mutating func restore(from url: URL) throws {
        file = url
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            // An inaccessible draft is not an invitation to pay for a replacement.
            phase = .ready
            return
        }
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NativeImageError.invalid
        }
        draft = try LayerDraft(value)
        phase = .opening
    }

    mutating func restoreFailed() { phase = .unavailable }
    mutating func alreadyOpen() { phase = .inUse }

    mutating func beginPreparation() -> Bool {
        guard phase == .ready, file != nil else { return false }
        phase = .requesting
        return true
    }

    mutating func requestFailed() { phase = .ready }

    mutating func prepared(_ svg: String) throws {
        draft = try LayerDraft(svg: svg, edits: [:])
        needsInitialSave = true
        phase = .opening
    }

    mutating func openedStoredDraft() {
        if !needsInitialSave { phase = .editing }
    }

    mutating func openingFailed() { phase = .openFailed }
    mutating func retryOpening() { phase = .opening }

    mutating func saveSnapshot(_ snapshot: LayerDraft) throws {
        guard let file else { throw NativeImageError.unavailable }
        // Keep even a failed first save usable for retry and export.
        if needsInitialSave { draft = snapshot }
        defer { phase = .editing }
        try JSONSerialization.data(withJSONObject: snapshot.dictionary)
            .write(to: file, options: [.atomic, .completeFileProtection])
        draft = snapshot
        needsInitialSave = false
    }
}

struct NativeLayerEditor: View {
    let item: MediaItem
    let service: MediaLibraryService
    let canPrepare: Bool

    var body: some View {
        LayerDocumentView(item: item, service: service, canPrepare: canPrepare)
            .id(item.id)
            .id(ObjectIdentifier(service))
    }
}

private struct LayerDocumentView: View {
    let item: MediaItem
    let service: MediaLibraryService
    let canPrepare: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.layerEditorWindow) private var window
    @State private var lease: LayerEditorRegistry.Lease?
    @State private var session = LayerEditingSession()
    @State private var shareURL: IdentifiableURL?
    @State private var original = false
    @State private var dirty = false
    @State private var confirmClose = false
    @State private var error: String?
    @State private var authority: UUID?

    private var hasUnsavedWork: Bool { session.needsInitialSave || dirty }

    var body: some View {
        NavigationStack {
            VStack {
                content
                if let error {
                    Text(error).font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal)
                }
            }
            .navigationTitle("Edit layers").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { if hasUnsavedWork { confirmClose = true } else { dismiss() } }
                        .disabled(session.blocksClose)
                }
            }
            .alert(session.needsInitialSave ? "Discard prepared layers?" : "Discard unsaved edits?", isPresented: $confirmClose) {
                Button("Discard", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            } message: {
                if session.needsInitialSave {
                    Text("These layers haven’t been saved. Preparing them again may incur another charge.")
                }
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
            .task { if authority == nil { await restore() } }
        }
        .interactiveDismissDisabled(hasUnsavedWork || session.blocksClose)
        .onChange(of: service.authorizationGeneration) { _, _ in dismiss() }
        .onDisappear { cleanExport() }
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .restoring:
            ProgressView("Checking for saved layers…")
        case .unavailable:
            ContentUnavailableView {
                Label("Couldn’t check saved layers", systemImage: "doc.badge.ellipsis")
            } description: {
                Text("Check your connection and device storage. No new layers were requested.")
            } actions: {
                Button("Try again") { Task { await restore() } }
            }
        case .inUse:
            ContentUnavailableView {
                Label("Editing in another window", systemImage: "rectangle.on.rectangle")
            } description: {
                Text("Close the layer editor in the other window, then try again here.")
            } actions: {
                Button("Try again") { Task { await restore() } }
            }
        case .ready where !canPrepare:
            ContentUnavailableView("Layers unavailable", systemImage: "square.3.layers.3d",
                                   description: Text("There’s no saved draft on this device, and this server can’t prepare new layers for this image."))
        case .ready:
            ScrollView {
                SavedImageView(reference: SavedImageReference(mediaId: item.id), service: service, showActions: false, maximumHeight: 300)
                Button("Prepare editable layers") { Task { await prepare() } }.buttonStyle(.borderedProminent)
                Text("This uses your image provider and may incur a charge.")
                    .font(.footnote).foregroundStyle(.secondary).padding()
            }
        case .requesting:
            ProgressView("Preparing editable layers…")
        case .opening, .editing:
            if let draft = session.draft {
                LayerCanvas(draft: draft, saveOnOpen: session.needsInitialSave, onMessage: handle, onError: openingFailed)
                    .disabled(session.phase == .opening)
                    .accessibilityHidden(session.phase == .opening)
                    .overlay {
                        if session.phase == .opening {
                            ProgressView(session.needsInitialSave ? "Checking and saving layers…" : "Opening layers…")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color(uiColor: .systemBackground))
                        }
                    }
            }
        case .openFailed:
            ContentUnavailableView {
                Label("Couldn’t open layers", systemImage: "square.3.layers.3d")
            } description: {
                Text("Try opening the document again without requesting new layers.")
            } actions: {
                Button("Retry opening") {
                    guard isCurrent else { dismiss(); return }
                    error = nil
                    session.retryOpening()
                }
            }
        }
    }

    @State private var exportDirectory: URL?
    private func cleanExport() {
        if let exportDirectory { try? FileManager.default.removeItem(at: exportDirectory) }
        exportDirectory = nil
    }

    private var isCurrent: Bool { authority == service.authorizationGeneration }

    private func restore() async {
        guard authority == nil || isCurrent else { dismiss(); return }
        session = LayerEditingSession()
        authority = service.authorizationGeneration
        do {
            let scope = try await service.layerDraftScope()
            try Task.checkCancellation()
            guard isCurrent else { dismiss(); return }
            let file = try LayerDraft.location(scope + [item.id])
            if lease?.file != file {
                lease = LayerEditorRegistry.shared.acquire(file, in: window ?? UUID())
            }
            guard lease != nil else { session.alreadyOpen(); return }
            try session.restore(from: file)
        } catch { session.restoreFailed() }
    }

    private func prepare() async {
        guard isCurrent else { dismiss(); return }
        guard canPrepare, session.beginPreparation() else { return }
        error = nil
        do {
            let svg = try await service.createLayerDocument(sourceMediaId: item.id)
            guard isCurrent else { dismiss(); return }
            try session.prepared(svg)
        } catch {
            session.requestFailed()
            self.error = error.localizedDescription
        }
    }

    private func openingFailed(_ message: String) {
        guard isCurrent else { dismiss(); return }
        error = dirty ? "The editor stopped. Unsaved edits could not be recovered." : message
        dirty = false
        session.openingFailed()
    }

    private func handle(_ message: [String: Any], _ web: WKWebView) {
        guard isCurrent else { dismiss(); return }
        switch message["type"] as? String {
        case "dirty": dirty = message["dirty"] as? Bool == true
        case "original": original = true
        case "opened": session.openedStoredDraft()
        case "save": save(message, web)
        case "export":
            do { try export(message) }
            catch { self.error = error.localizedDescription }
        default: break
        }
    }

    private func save(_ message: [String: Any], _ web: WKWebView) {
        do {
            try session.saveSnapshot(LayerDraft(message))
            web.evaluateJavaScript("window.gaiaLayers.saved()", completionHandler: nil)
            dirty = false
            error = nil
        } catch {
            web.evaluateJavaScript("window.gaiaLayers.saveFailed()", completionHandler: nil)
            if session.phase == .opening {
                openingFailed("The document could not be validated.")
            } else {
                self.error = "Layers weren’t saved. Check device storage, then choose Save again or export a copy."
            }
        }
    }

    private func export(_ message: [String: Any]) throws {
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
        context.coordinator.watchOpening(web)
        let rule = #"[{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^file:"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "GaiaOfflineLayers-v1", encodedContentRuleList: rule) { [weak web] rules, _ in
            guard let web, let coordinator = web.navigationDelegate as? Coordinator else { return }
            guard let rules, let url = Bundle.main.url(forResource: "gaia-layer-editor", withExtension: "html"),
                  let page = try? String(contentsOf: url, encoding: .utf8) else {
                coordinator.fail("The offline layer editor could not be loaded.")
                return
            }
            web.configuration.userContentController.add(rules)
            web.loadHTMLString(page, baseURL: nil)
        }
        return web
    }

    func updateUIView(_ webView: WKWebView, context: Context) { context.coordinator.host = self }
    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.cancelOpening()
        web.navigationDelegate = nil
        web.stopLoading()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "gaiaLayers")
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var host: LayerCanvas
        private var opening = false
        private var opened = false
        private var timeout: Task<Void, Never>?
        init(_ host: LayerCanvas) { self.host = host }

        func watchOpening(_ web: WKWebView) {
            timeout = Task { [weak self, weak web] in
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                guard let self, let web, web.navigationDelegate === self else { return }
                fail("The layer editor took too long to open.")
            }
        }

        func cancelOpening() {
            timeout?.cancel()
            timeout = nil
        }

        func fail(_ message: String) {
            cancelOpening()
            opening = false
            opened = false
            host.onError(message)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            fail("The layer editor stopped unexpectedly.")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            fail("The offline layer editor couldn’t load.")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            fail("The offline layer editor couldn’t start.")
        }

        func webView(_ web: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(navigationAction.targetFrame?.isMainFrame == true &&
                            navigationAction.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let web = message.webView, web.navigationDelegate === self,
                  let payload = message.body as? [String: Any] else { return }
            if payload["type"] as? String == "ready" {
                guard !opening, !opened, timeout != nil else { return }
                opening = true
                Task { await open(web) }
            } else if opened && payload["type"] as? String == "canvasFocus" {
                (web as? LayerKeyboardWebView)?.setCanvasFocus(payload["active"] as? Bool == true)
            } else if opened { host.onMessage(payload, web) }
        }

        private func open(_ web: WKWebView) async {
            do {
                // A rejected document and a successful restore must not both return null.
                let value = try await web.callAsyncJavaScript(
                    "if (!window.gaiaLayers.open(documentData)) return null; return saveOnOpen ? window.gaiaLayers.snapshot() : true;",
                    arguments: ["documentData": host.draft.dictionary, "saveOnOpen": host.saveOnOpen],
                    in: nil, contentWorld: .page)
                guard opening, web.navigationDelegate === self else { return }
                cancelOpening()
                opening = false
                opened = true
                if var snapshot = value as? [String: Any], host.saveOnOpen {
                    snapshot["type"] = "save"
                    host.onMessage(snapshot, web)
                } else if value as? Bool == true, !host.saveOnOpen {
                    host.onMessage(["type": "opened"], web)
                } else {
                    fail("This image does not contain a supported layer document.")
                }
            } catch {
                guard opening, web.navigationDelegate === self else { return }
                fail("The layer editor couldn’t read this document.")
            }
        }
    }
}
