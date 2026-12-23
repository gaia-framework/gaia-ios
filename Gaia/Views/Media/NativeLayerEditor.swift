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

    static func location(_ scope: [String], documentId: String? = nil) throws -> URL {
        guard scope.count == 3, scope.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw NativeImageError.unavailable
        }
        // Preserve pre-existing media drafts. Each paid chat extraction has its own copy.
        var key = scope
        if let documentId {
            guard !documentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NativeImageError.invalid
            }
            key.append(documentId)
        }
        let hash = SHA256.hash(data: try JSONEncoder().encode(key)).map { String(format: "%02x", $0) }.joined()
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
        private var release: (@MainActor @Sendable () -> Void)?

        fileprivate init(file: URL, release: @escaping @MainActor @Sendable () -> Void) {
            self.file = file
            self.release = release
        }

        // SwiftUI can retain a dismissed cover. Release synchronously on Close,
        // and never let that cover's later deinit release a new editor's lease.
        @MainActor func close() {
            let callback = release
            release = nil
            callback?()
        }

        deinit {
            if let release { Task { @MainActor in release() } }
        }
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

struct LayerChoice: Identifiable, Equatable {
    enum Kind: Int { case original, design, text }

    let id: String
    let title: String
    let kind: Kind

    static func available(for item: MediaItem, models: [GenerationModel]) -> [Self] {
        guard item.type == .image, !item.isGIF, item.metadata?["kind"]?.stringValue != "image_edit_mask" else { return [] }
        return choices(source: item.generationModel, raster: VideoReferencePlan.isSupportedImage(item), models: models)
    }

    static func available(for reference: SavedImageReference, models: [GenerationModel]) -> [Self] {
        guard !reference.isGIF else { return [] }
        // A chat result may omit MIME information. Check the authoritative media item on open.
        let raster = reference.mimeType.map { ["image/png", "image/jpeg", "image/webp"].contains($0.lowercased()) } ?? true
        return choices(source: reference.generationModel, raster: raster, models: models)
    }

    private static func choices(source: String?, raster: Bool, models: [GenerationModel]) -> [Self] {
        // A provider can keep reporting its legacy source-only route for older clients.
        // Offer its explicit extraction choices once instead of duplicating that route.
        let explicitProviders = Set(models.compactMap { model in
            ["design", "text"].contains(model.capabilities?.layerization ?? "") ? model.provider : nil
        })
        var seen = Set<String>()
        return models.compactMap { model -> Self? in
            guard !model.id.isEmpty, seen.insert(model.id).inserted, let capabilities = model.capabilities else {
                return nil
            }
            if raster, capabilities.layerization == "design" {
                return Self(id: model.id, title: model.displayName, kind: .design)
            }
            if raster, capabilities.layerization == "text" {
                return Self(id: model.id, title: model.displayName, kind: .text)
            }
            guard source == model.id, capabilities.supportsLayerEditor == true,
                  capabilities.layerization == nil, !explicitProviders.contains(model.provider) else { return nil }
            return Self(id: model.id, title: model.displayName, kind: .original)
        }
        .sorted { $0.kind.rawValue < $1.kind.rawValue }
    }

    func request(prompt: String, editableText: Bool) -> ImageLayerRequest {
        switch kind {
        case .original: .original
        case .text: .text(model: id)
        case .design: .design(model: id, prompt: prompt, editableText: editableText)
        }
    }
}

private struct LayerSetup: View {
    let item: MediaItem
    let service: MediaLibraryService
    let choices: [LayerChoice]
    let prepare: (ImageLayerRequest) async -> Void

    @Binding var selection: String
    @Binding var prompt: String
    @Binding var editableText: Bool

    private var selected: LayerChoice? {
        choices.first { $0.id == selection } ?? choices.first
    }

    var body: some View {
        Form {
            Section {
                SavedImageView(reference: SavedImageReference(mediaId: item.id), service: service,
                               showActions: false, maximumHeight: 210, centersPreview: true)
                    .frame(maxWidth: .infinity)
            }
            if let selected {
                Section {
                    if choices.count > 1 {
                        Picker("Layer model", selection: Binding(get: { selected.id }, set: { selection = $0 })) {
                            ForEach(choices) { choice in
                                Text(choice.title).tag(choice.id)
                            }
                        }
                    } else {
                        LabeledContent("Layer model", value: selected.title)
                    }
                    if selected.kind == .design {
                        Toggle("Editable text", isOn: $editableText)
                        TextField("Optional instructions", text: $prompt, axis: .vertical)
                            .lineLimit(2...5)
                            .accessibilityHint("Describe which objects to separate, or leave blank for automatic detection.")
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        explanation(selected.kind)
                        Text("Preparing layers may incur a charge.")
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                    }
                }

                Section {
                    Button {
                        let request = selected.request(prompt: prompt, editableText: editableText)
                        Task { await prepare(request) }
                    } label: {
                        Label("Prepare editable layers", systemImage: "square.3.layers.3d")
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected.kind == .design && remaining < 0)
                    .accessibilityIdentifier("layers.prepare")
                } footer: {
                    Text("Your original image stays unchanged. Edits are saved on this device.")
                }
            }
        }
        .gaiaReadableListContent(maxWidth: 640)
        .scrollDismissesKeyboard(.interactively)
    }

    private var remaining: Int {
        ImageLayerRequest.promptLimit - prompt.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
    }

    @ViewBuilder private func explanation(_ kind: LayerChoice.Kind) -> some View {
        switch kind {
        case .design:
            Text("Leave blank for automatic layers, or name the parts to separate.")
            if remaining < 0 {
                Text("Shorten your instructions by \(-remaining) characters.").foregroundStyle(.red)
            }
        case .text:
            Text("Separates text from the background. Objects stay together.")
        case .original:
            Text("Prepare editable layers using the original image model.")
        }
    }
}

struct NativeLayerEditor: View {
    let item: MediaItem
    let service: MediaLibraryService
    let choices: [LayerChoice]
    var documentId: String? = nil

    var body: some View {
        LayerDocumentView(item: item, service: service, choices: choices, documentId: documentId)
            .id(documentId)
            .id(item.id)
            .id(ObjectIdentifier(service))
    }
}

private struct LayerDocumentView: View {
    let item: MediaItem
    let service: MediaLibraryService
    let choices: [LayerChoice]
    let documentId: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.layerEditorWindow) private var window
    @State private var selection = ""
    @State private var prompt = ""
    @State private var editableText = true
    @State private var lease: LayerEditorRegistry.Lease?
    @State private var session = LayerEditingSession()
    @State private var shareURL: IdentifiableURL?
    @State private var inspector = LayerInspector()
    @State private var confirmClose = false
    @State private var error: String?
    @State private var authority: UUID?

    private var hasUnsavedWork: Bool { session.needsInitialSave || inspector.dirty || inspector.problem != nil }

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
                    Button("Close") { if hasUnsavedWork { confirmClose = true } else { close() } }
                        .disabled(session.blocksClose)
                }
                if session.phase == .editing {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { inspector.send(.save) }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut("s", modifiers: .command)
                            .accessibilityLabel("Save edits")
                            .accessibilityIdentifier("layers.save")
                            .disabled(!hasUnsavedWork || inspector.problem != nil || inspector.comparing)
                    }
                }
            }
            .alert(session.needsInitialSave ? "Discard prepared layers?" : "Discard unsaved edits?", isPresented: $confirmClose) {
                Button("Discard", role: .destructive) { close() }
                Button("Keep editing", role: .cancel) {}
            } message: {
                if session.needsInitialSave {
                    Text(documentId == nil
                         ? "These layers haven’t been saved. Preparing them again may incur another charge."
                         : "These edits haven’t been saved. You can reopen the original layers from chat.")
                }
            }
            .sheet(item: $shareURL, onDismiss: cleanExport) { file in LibraryShareSheet(items: [file.url]) }
            .task { if authority == nil { await restore() } }
        }
        .interactiveDismissDisabled(hasUnsavedWork || session.blocksClose)
        .onChange(of: service.authorizationGeneration) { _, _ in close() }
        .onDisappear { cleanExport() }
    }

    private func close() {
        lease?.close()
        dismiss()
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
        case .ready where documentId != nil:
            ContentUnavailableView {
                Label("Couldn’t open prepared layers", systemImage: "square.3.layers.3d")
            } description: {
                Text("Try reopening the saved document. This won’t start another generation.")
            } actions: {
                Button("Try again") { Task { await restore() } }
            }
        case .ready where choices.isEmpty:
            ContentUnavailableView("Layers unavailable", systemImage: "square.3.layers.3d",
                                   description: Text("There’s no saved draft on this device, and this server can’t prepare new layers for this image."))
        case .ready:
            LayerSetup(item: item, service: service, choices: choices, prepare: prepare,
                       selection: $selection, prompt: $prompt, editableText: $editableText)
        case .requesting:
            ProgressView(documentId == nil ? "Preparing editable layers…" : "Opening prepared layers…")
        case .opening, .editing:
            if let draft = session.draft {
                LayerWorkspace(inspector: inspector) {
                    LayerCanvas(draft: draft, saveOnOpen: session.needsInitialSave, onMessage: handle, onError: openingFailed)
                } original: { height in
                    SavedImageView(reference: SavedImageReference(mediaId: item.id), service: service,
                                   showActions: false, maximumHeight: height, centersPreview: true)
                }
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
        error = nil
        authority = service.authorizationGeneration
        do {
            let scope = try await service.layerDraftScope()
            try Task.checkCancellation()
            guard isCurrent else { dismiss(); return }
            let file = try LayerDraft.location(scope + [item.id], documentId: documentId)
            if lease?.file != file {
                lease = LayerEditorRegistry.shared.acquire(file, in: window ?? UUID())
            }
            guard lease != nil else { session.alreadyOpen(); return }
            try session.restore(from: file)
            if session.phase == .ready, let documentId {
                await prepare(.prepared(layerDocumentId: documentId))
            }
        } catch { session.restoreFailed() }
    }

    private func prepare(_ request: ImageLayerRequest) async {
        guard isCurrent else { dismiss(); return }
        guard session.beginPreparation() else { return }
        error = nil
        do {
            let svg = try await service.createLayerDocument(sourceMediaId: item.id, request: request)
            guard isCurrent else { dismiss(); return }
            try session.prepared(svg)
        } catch {
            session.requestFailed()
            self.error = error.localizedDescription
        }
    }

    private func openingFailed(_ message: String) {
        guard isCurrent else { dismiss(); return }
        error = inspector.dirty ? "The editor stopped. Unsaved edits could not be recovered." : message
        inspector = LayerInspector()
        session.openingFailed()
    }

    private func handle(_ message: [String: Any], _ web: WKWebView) {
        guard isCurrent else { dismiss(); return }
        switch message["type"] as? String {
        case "inspector":
            do { try inspector.receive(message, from: web) }
            catch { openingFailed("Couldn’t load the layer controls.") }
        case "notice":
            inspector.notice = message["message"] as? String
            inspector.exporting = false
        case "opened": session.openedStoredDraft()
        case "save": save(message, web)
        case "export":
            inspector.exporting = false
            do { try export(message) }
            catch { self.error = error.localizedDescription }
        default: break
        }
    }

    private func save(_ message: [String: Any], _ web: WKWebView) {
        do {
            try session.saveSnapshot(LayerDraft(message))
            web.evaluateJavaScript("window.gaiaLayers.saved()", completionHandler: nil)
            inspector.dirty = false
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
        let undo = UIKeyCommand(input: "z", modifierFlags: .command, action: #selector(undoLayerEdit))
        return (super.keyCommands ?? []) + [undo] + arrows.flatMap { arrow in
            [UIKeyModifierFlags(), .shift].map { flags in
                let command = UIKeyCommand(input: arrow, modifierFlags: flags, action: #selector(nudge(_:)))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }
    }

    @objc private func undoLayerEdit() {
        evaluateJavaScript("window.gaiaLayers.command('undo')", completionHandler: nil)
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
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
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
                guard value is [String: Any] || value as? Bool == true else {
                    fail("This image does not contain a supported layer document.")
                    return
                }
                opened = true
                _ = try await web.evaluateJavaScript("window.gaiaLayers.present()")
                guard opening, web.navigationDelegate === self else { return }
                cancelOpening()
                opening = false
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
