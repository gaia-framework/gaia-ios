import GaiaSDK
import SwiftUI
import ImageIO

@MainActor
final class WorkspaceDesktopModel: ObservableObject {
    let service: ComputersService
    let expectedParent: String?
    let expectedGeneration: Int?
    let workspace: String
    let stream: DesktopStream
    private let viewId = UUID().uuidString
    private(set) var view: DesktopViewBinding?
    private var pinned: DesktopViewBinding?
    private(set) var channel: DesktopInput?
    @Published var control: DesktopAuthority.Control?
    @Published var performance: DesktopPerformance?
    @Published var image: UIImage?
    @Published var error: String?
    @Published private(set) var controlNotice: String?
    @Published var busy = false
    @Published var verified = false
    @Published private(set) var unavailable: DesktopBindingError?
    private var ticket = UUID()
    private var operation: Task<Void, Never>?
    private var monitoring: Task<Void, Never>?
    private var reconnect: Task<Void, Never>?
    @Published private(set) var paused = false
    @Published private(set) var preferredRate = 30
    private var requestedRate: Int?
    private var attempts = 0
    private var queued: [(String, [String: JSONValue])] = []
    private var drag: (id: String, first: [String: JSONValue], point: [String: JSONValue], release: Bool)?
    private var dragUpdates: Task<Void, Never>?
    private var suspendedInput: DesktopInput?

    init(_ service: ComputersService, _ workspace: String, expectedParent: String?, expectedGeneration: Int? = nil, stream: DesktopStream? = nil) {
        self.stream = stream ?? DesktopStream()
        self.service = service
        self.workspace = workspace
        self.expectedGeneration = expectedGeneration
        self.expectedParent = expectedParent
        self.stream.didDisconnect = { [weak self] reason in self?.streamDisconnected(reason) }
    }

    func close() {
        reconnect?.cancel()
        reconnect = nil
        ticket = UUID()
        monitoring?.cancel()
        monitoring = nil
        dragUpdates?.cancel()
        dragUpdates = nil
        drag = nil
        queued.removeAll()
        if channel?.uncertain != nil { suspendedInput = channel }
        if service.authorizationLost { suspendedInput = nil; pinned = nil }
        operation?.cancel()
        operation = nil
        stream.stop()
        channel?.close()
        channel = nil
        image = nil
        paused = false
        control = nil
        controlNotice = nil
        view = nil
        verified = false
        unavailable = nil
        performance = nil
        busy = false
        error = nil
    }

    func open() {
        attempts = 0
        openVerifiedDesktop()
    }

    private func openVerifiedDesktop() {
        close()
        run(openingDesktop: true) {
            let binding = try await self.service.desktopBinding(workspace: self.workspace, viewId: self.viewId,
                parent: self.pinned?.parentRunId ?? self.expectedParent, generation: self.pinned?.generation ?? self.expectedGeneration)
            self.pinned = binding
            self.view = binding
            try await self.inspect(binding)
            try await self.refreshPerformance(binding)
            self.verified = true
            self.monitor(binding)
            if let rate = self.requestedRate {
                self.resume(rate: rate, binding: binding)
            } else if try await !self.refreshPreview(binding) {
                self.requestedRate = self.preferredRate
                self.resume(rate: self.preferredRate, binding: binding)
            }
            if let control = self.control, control.owned {
                if let old = self.suspendedInput, old.matches(binding, epoch: control.epoch), old.uncertain != nil {
                    self.channel = old
                } else if control.pendingInput == nil {
                    try await self.bind(binding, control: control)
                }
            }
        }
    }

    func inspect(_ binding: DesktopViewBinding, polling: Bool = false) async throws {
        try service.checkAuthority()
        let revisionBeforeRead = control?.revision
        let state: DesktopAuthority = try await service.desktopControl(workspace, view: binding)
        try service.checkAuthority()
        try state.validate(workspace, binding)
        // A transfer or input can finish while a background read is in flight.
        if polling && (busy || control?.revision != revisionBeforeRead) { return }
        if control?.epoch != state.control?.epoch || control?.owned != state.control?.owned {
            channel?.close()
            channel = nil
            queued.removeAll()
        }
        control = state.control
    }

    @discardableResult
    func refreshPreview(_ binding: DesktopViewBinding) async throws -> Bool {
        let shot: DesktopScreenshot
        do {
            shot = try await service.desktopScreenshot(workspace, view: binding, operationId: UUID().uuidString)
        } catch NetworkError.apiError(409, _, "workspace_gui_input_unresolved") {
            try await inspect(binding)
            image = nil
            controlNotice = "Preview unavailable. Desktop control refreshed."
            return false
        }
        try service.checkAuthority()
        guard shot.mimeType == "image/png", shot.image.utf8.count <= 8_000_000,
              let data = Data(base64Encoded: shot.image), let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.png",
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              props[kCGImagePropertyPixelWidth] as? Int == 1280, props[kCGImagePropertyPixelHeight] as? Int == 800,
              let frame = UIImage(data: data) else { throw NetworkError.invalidResponse }
        image = frame
        return true
    }

    func selectRate(_ rate: Int) {
        preferredRate = rate
        if requestedRate != nil { watch(rate) }
    }

    private func refreshPerformance(_ binding: DesktopViewBinding) async throws {
        do {
            let latest = try await service.desktopPerformance(workspace, view: binding)
            try service.checkAuthority()
            updatePerformance(latest)
        } catch where Self.isTemporaryConnectionFailure(error) {
            // This sample is optional. Control has its own check, and a new binding needs
            // a positive capability response before requesting 60 fps.
            try service.checkAuthority()
            if performance == nil && preferredRate == 60 {
                preferredRate = 30
                if requestedRate == 60 { requestedRate = 30 }
            }
        }
    }

    private func updatePerformance(_ latest: DesktopPerformance) {
        performance = latest
        if !latest.supports60 && preferredRate == 60 {
            preferredRate = 30
            if requestedRate == 60 {
                requestedRate = 30
                if verified, let view { resume(rate: 30, binding: view) }
            }
        }
    }

    func watch(_ rate: Int) {
        guard verified, !busy, let view else { return }
        attempts = 0
        error = nil
        requestedRate = rate
        resume(rate: rate, binding: view)
    }

    private func resume(rate: Int, binding: DesktopViewBinding) {
        image = nil
        paused = false
        stream.watch(service: service, workspace: workspace, view: binding, rate: rate)
    }

    func pause() {
        if let buffer = stream.frames.latest {
            let captured = CIImage(cvPixelBuffer: buffer)
            if let snapshot = CIContext().createCGImage(captured, from: captured.extent) { image = UIImage(cgImage: snapshot) }
        }
        paused = true
        requestedRate = nil
        reconnect?.cancel()
        stream.stop()
    }

    private func streamDisconnected(_ reason: String) {
        close()
        error = reason
        if requestedRate != nil { scheduleReconnect() }
    }

    private func scheduleReconnect() {
        guard !service.authorizationLost, attempts < 3 else { return }
        error = "Desktop connection interrupted. Reconnecting…"
        attempts += 1
        let delay = attempts
        reconnect = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            openVerifiedDesktop()
        }
    }

    static func isTemporaryConnectionFailure(_ failure: Error) -> Bool {
        if let url = failure as? URLError {
            return [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
                    .cannotFindHost, .dnsLookupFailed].contains(url.code)
        }
        switch failure {
        case NetworkError.httpError(let status, _), NetworkError.apiError(let status, _, _):
            return [408, 500, 502, 503, 504].contains(status)
        default:
            return false
        }
    }

    private func accessCheckFailed(_ failure: Error) {
        close()
        if case NetworkError.apiError(409, _, "workspace_gui_binding_stale") = failure {
            unavailable = .replaced
        } else {
            error = failure.localizedDescription
            if Self.isTemporaryConnectionFailure(failure) { scheduleReconnect() }
        }
    }

    func screenshot() {
        pause()
        guard let view else { return }
        run {
            self.controlNotice = nil
            try await self.inspect(view)
            try await self.refreshPreview(view)
        }
    }

    func changeControl() {
        guard let view, control?.pendingInput == nil, channel?.uncertain == nil else { return }
        run {
            let returning = self.control?.owned == true
            self.channel?.close()
            self.channel = nil
            self.controlNotice = nil
            do {
                let next: DesktopAuthority = try await self.service.changeDesktopControl(self.workspace, view: view, returnToRun: returning, revision: self.control?.revision)
                try self.service.checkAuthority()
                try next.validate(self.workspace, view)
                self.control = next.control
            } catch NetworkError.apiError(409, _, let code) {
                let notice: String
                switch code {
                case "workspace_gui_control_conflict": notice = "Control changed. Check who has control before trying again."
                case "workspace_gui_input_unresolved", "workspace_gui_activity_unresolved":
                    notice = "Another desktop action is in progress. You can keep watching."
                case "workspace_gui_uncontained_activity", "workspace_gui_activity_history_unavailable", "workspace_gui_authority_unavailable":
                    notice = "The server can’t safely transfer control right now. You can keep watching."
                case "workspace_gui_binding_stale": throw DesktopBindingError.replaced
                default: throw NetworkError.apiError(statusCode: 409, message: nil, code: code)
                }
                try await self.inspect(view)
                self.controlNotice = notice
            }
            if let control = self.control, control.owned, control.pendingInput == nil {
                try await self.bind(view, control: control)
            }
            if self.controlNotice == nil && !returning && self.requestedRate == nil {
                try await self.refreshPreview(view)
            }
        }
    }

    private func bind(_ view: DesktopViewBinding, control: DesktopAuthority.Control) async throws {
        let channel = DesktopInput(service: service, workspace: workspace, view: view, epoch: control.epoch)
        self.channel = channel
        channel.disconnected = { [weak self, weak channel] in
            guard let self, self.channel === channel else { return }
            self.stream.stop()
            self.image = nil
            self.queued.removeAll()
            self.error = "Desktop input disconnected. Reconnect to check control."
        }
        try await channel.connect()
    }

    private func monitor(_ binding: DesktopViewBinding) {
        monitoring?.cancel()
        monitoring = Task {
            var samples = 0
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(3))
                    guard !busy else { continue }
                    try await inspect(binding, polling: true)
                    guard !busy else { continue }
                    if requestedRate == nil || stream.frames.latest != nil { attempts = 0 }
                    samples += 1
                    if samples.isMultiple(of: 3) {
                        try await refreshPerformance(binding)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                accessCheckFailed(error)
            }
        }
    }

    func credentialChanged() {
        if service.authorizationLost { requestedRate = nil; close(); return }
        // The desktop socket in this contract expires with its upgrade bearer. Rebind with a fresh bearer.
        if verified { open() }
    }

    @discardableResult func input(_ action: String, _ payload: [String: JSONValue]) -> Bool {
        guard verified, channel?.ready == true, control?.owned == true, queued.count < 32 else { return false }
        if action == "gui_move", queued.last?.0 == action { queued.removeLast() }
        queued.append((action, payload))
        drainQueue()
        return true
    }

    private func drainQueue() {
        guard !busy, !queued.isEmpty, let channel, channel.ready, channel.uncertain == nil,
              let view, let control, control.owned, control.pendingInput == nil else { return }
        let (action, payload) = queued.removeFirst()
        let operation = UUID().uuidString
        run {
            try await channel.send(action: action, payload: payload, revision: control.revision, operation: operation)
            try await self.inspect(view)
            if self.stream.track == nil && !self.stream.showingHTTPS { try await self.refreshPreview(view) }
        }
    }

    func dragAt(_ point: [String: JSONValue], first: [String: JSONValue], gestureID: String, release: Bool) {
        guard let channel, channel.ready, let control, control.owned, let view else { return }
        if var active = drag {
            guard active.id == gestureID, !active.release else { return }
            active.point = point
            active.release = release
            drag = active
            return
        }
        guard performance?.orderedPointer == true else {
            if release { input("gui_drag", ["path": .array([.object(first), .object(point)])]) }
            return
        }
        guard !busy, !release, channel.uncertain == nil else { return }
        let id = gestureID
        drag = (id, first, point, false)
        run {
            defer {
                if self.drag?.id == id {
                    self.dragUpdates?.cancel()
                    self.dragUpdates = nil
                    self.drag = nil
                }
            }
            self.dragUpdates = Task {
                var sequence = 0
                while let current = self.drag, current.id == id, !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .milliseconds(35))
                        sequence += 1
                        let edges = current.release ? [current.first, current.point] : [current.first]
                        let accepted = try await channel.progress(operation: id, point: current.point, edges: edges, sequence: sequence, release: current.release)
                        if accepted && current.release { return }
                    } catch { return }
                }
            }
            try await channel.send(action: "gui_drag", payload: ["path": .array([.object(first), .object(first)]),
                "interactive": .bool(true), "buttonEdges": .array([.object(first)])], revision: control.revision, operation: id)
            try await self.inspect(view)
            if self.stream.track == nil && !self.stream.showingHTTPS { try await self.refreshPreview(view) }
        }
    }

    func recover() {
        guard let view else { return }
        run {
            if let channel = self.channel, channel.uncertain != nil {
                try await channel.recover()
                self.suspendedInput = nil
            }
            else if let control = self.control, control.pendingInput != nil {
                var body = view.fields
                body["source"] = .string("pending")
                body["expectedRevision"] = .number(Double(control.revision))
                body["cancelIfUndelivered"] = .bool(control.owned)
                let receipt: DesktopReceipt = try await self.service.desktopInputResult(self.workspace, request: body)
                guard .string(receipt.commandId) == control.pendingInput?["commandId"],
                      .string(receipt.action) == control.pendingInput?["action"] else { throw NetworkError.invalidResponse }
            }
            try await self.inspect(view)
            if let control = self.control, control.owned, control.pendingInput == nil, self.channel?.ready != true {
                try await self.bind(view, control: control)
            }
        }
    }

    func run(openingDesktop: Bool = false, _ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        let expected = ticket
        busy = true
        error = nil
        operation = Task {
            defer { if ticket == expected { busy = false; drainQueue() } }
            do { try service.checkAuthority(); try await action() }
            catch {
                guard ticket == expected else { return }
                queued.removeAll()
                if let unavailable = error as? DesktopBindingError {
                    close()
                    self.unavailable = unavailable
                    return
                }
                if openingDesktop {
                    accessCheckFailed(error)
                    return
                }
                if case NetworkError.apiError(_, _, "workspace_gui_input_unresolved") = error {
                    self.error = "A desktop action is still in progress."
                    return
                }
                stream.stop()
                image = nil
                channel?.close()
                self.error = error.localizedDescription
            }
        }
    }
}

struct WorkspaceDesktopView: View {
    @StateObject private var model: WorkspaceDesktopModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var full = false
    @State private var text = ""
    @State private var viewport = DesktopViewport()
    @State private var pointerX = 640
    @State private var pointerY = 400

    private func typeText() {
        guard !text.isEmpty, model.input("gui_type", ["text": .string(text)]) else { return }
        text = ""
    }
    init(service: ComputersService, workspaceId: String, expectedParent: String? = nil, expectedGeneration: Int? = nil) {
        _model = StateObject(wrappedValue: WorkspaceDesktopModel(service, workspaceId, expectedParent: expectedParent, expectedGeneration: expectedGeneration))
    }
    var body: some View {
        GeometryReader { bounds in
            if let unavailable = model.unavailable {
                ContentUnavailableView("Desktop unavailable", systemImage: "desktopcomputer",
                                       description: Text(unavailable.localizedDescription))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                desktop(in: bounds)
            }
        }
        .navigationTitle("Desktop")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(full || horizontalSizeClass == .compact ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            if model.verified {
                Button(full ? "Show controls" : "Full screen", systemImage: full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") { full.toggle() }
            }
        }
        .onAppear { if phase == .active { model.open() } }
        .onChange(of: phase) { _, next in text = ""; if next == .active { model.open() } else { model.close() } }
        .onReceive(NotificationCenter.default.publisher(for: .gaiaAuthorizationChanged)) { _ in
            text = ""; model.credentialChanged()
        }
        .onChange(of: model.verified) { _, verified in if !verified { full = false } }
        .onChange(of: model.error) { _, error in if error != nil { full = false } }
        .onDisappear { text = ""; model.close() }
    }

    private func desktop(in bounds: GeometryProxy) -> some View {
        let size = bounds.size
        let sideBySide = !full && size.width >= 570 && size.height < 440 && size.width > size.height * 1.45
        let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        let controlsWidth = min(360, max(260, size.width * 0.40))
        return layout {
            DesktopSurface(model: model, stream: model.stream, viewport: $viewport)
                .frame(width: sideBySide ? size.width - controlsWidth : nil,
                       height: full || sideBySide ? size.height : min(size.width * 0.625, size.height * 0.55))
            if !full {
                Form {
                    if let message = model.error {
                        Section {
                            Text(message)
                            Button("Reconnect") { model.open() }
                        }
                    }
                    DesktopVideoControls(model: model, stream: model.stream, viewport: $viewport)
                    if model.verified {
                        Section("Control") {
                            if let notice = model.controlNotice { Text(notice).font(.callout).foregroundStyle(.secondary) }
                            if model.channel?.uncertain != nil || (model.control?.pendingInput != nil && model.control?.owned == true) {
                                Button("Check original action") { model.recover() }
                            } else if model.control?.pendingInput != nil {
                                Text("A desktop action is in progress. You can keep watching.").font(.callout).foregroundStyle(.secondary)
                                Button("Check action status") { model.recover() }
                            } else if let control = model.control, control.controller.kind == "human", !control.owned {
                                Text("Desktop is under manual control")
                                Button("Take control here", action: model.changeControl)
                                    .disabled(model.busy)
                            } else {
                                if let control = model.control {
                                    LabeledContent("Controlled by", value: control.owned ? "You" : "Run")
                                }
                                Button(model.control?.owned == true ? "Return control to Run" : "Take control") { model.changeControl() }
                                    .disabled(model.busy)
                            }
                            if model.control?.owned == true && model.channel?.ready == true {
                                TextField("Text for desktop", text: $text)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .submitLabel(.send)
                                    .onSubmit(typeText)
                                Button("Type text", action: typeText).disabled(text.isEmpty)
                                Menu("Keys") {
                                    Button("Paste") { model.input("gui_keypress", ["keys": .array([.string("ctrl"), .string("v")])]) }
                                    Button("Select all") { model.input("gui_keypress", ["keys": .array([.string("ctrl"), .string("a")])]) }
                                    Button("Copy") { model.input("gui_keypress", ["keys": .array([.string("ctrl"), .string("c")])]) }
                                    ForEach(["Return", "Tab", "Escape", "BackSpace"], id: \.self) { key in
                                        Button(key) { model.input("gui_keypress", ["keys": .array([.string(key)])]) }
                                    }
                                }
                                DisclosureGroup("Pointer controls") {
                                    Stepper("Horizontal position · "+String(pointerX), value: $pointerX, in: 0...1279)
                                    Stepper("Vertical position · "+String(pointerY), value: $pointerY, in: 0...799)
                                    let point: [String: JSONValue] = ["x": .number(Double(pointerX)), "y": .number(Double(pointerY))]
                                    Button("Click") { model.input("gui_click", point.merging(["button": .number(1)]) { _, new in new }) }
                                    Button("Double-click") { model.input("gui_double_click", point) }
                                }
                            }
                        }
                    }
                    if let usage = model.performance?.usage, let memory = Int64(exactly: usage.memoryBytes.rounded()), memory >= 0 {
                        Section("Resource usage") {
                            LabeledContent("CPU", value: "\(usage.cpuMillis.formatted(.number.precision(.fractionLength(0)))) mCPU")
                            LabeledContent("Memory", value: ByteCountFormatter.string(fromByteCount: memory, countStyle: .memory))
                        }
                    }
                }.scrollDismissesKeyboard(.interactively)
            }
        }

    }
}

private struct DesktopVideoControls: View {
    @ObservedObject var model: WorkspaceDesktopModel
    @ObservedObject var stream: DesktopStream
    @Binding var viewport: DesktopViewport

    private var watching: Bool { stream.showingHTTPS || stream.track != nil || (stream.message != nil && model.error == nil) }

    var body: some View {
        if model.verified {
            Section("Desktop view") {
                Button {
                    if watching { model.pause() } else { model.watch(model.preferredRate) }
                } label: {
                    let watchAction: LocalizedStringKey = if watching {
                        "Pause"
                    } else if model.paused { "Resume" } else { "Watch" }
                    Text(watchAction)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.disabled(!watching && model.busy)
                if let message = stream.message { Text(message).foregroundStyle(.secondary) }
                Button { model.screenshot() } label: {
                    Text("Refresh screenshot").frame(maxWidth: .infinity, alignment: .leading)
                }.disabled(model.busy)
                Picker("Frame rate", selection: Binding(get: { model.preferredRate }, set: model.selectRate)) {
                    ForEach(model.performance?.supports60 == true ? [12, 30, 60] : [12, 30], id: \.self) { Text("\($0) fps").tag($0) }
                }.pickerStyle(.menu)
                .disabled(model.busy)
                Picker("Zoom", selection: Binding(get: { viewport.zoom }, set: { viewport = DesktopViewport(zoom: $0) })) {
                    Text("Fit").tag(CGFloat(1))
                    Text("1.5×").tag(CGFloat(1.5))
                    Text("2×").tag(CGFloat(2))
                    if ![1, 1.5, 2].contains(viewport.zoom) {
                        Text(viewport.zoom, format: .percent.precision(.fractionLength(0))).tag(viewport.zoom)
                    }
                }.pickerStyle(.menu)
                if stream.showingHTTPS || stream.track != nil { DesktopFrameRate(frames: stream.frames) }
            }
        }
    }
}

private struct DesktopSurface: View {
    @ObservedObject var model: WorkspaceDesktopModel
    @ObservedObject var stream: DesktopStream
    @Binding var viewport: DesktopViewport
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if stream.showingHTTPS || stream.track != nil { DesktopMetalVideo(surface: stream.frames, track: stream.track) }
                else if let image = model.image { Image(uiImage: image).resizable().scaledToFit() }
                else if model.busy && !model.verified { ProgressView("Loading desktop…").tint(.white).foregroundStyle(.white) }
                else { Text(model.error == nil ? "Desktop preview" : "Desktop unavailable").foregroundStyle(.white) }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .scaleEffect(viewport.zoom)
            .offset(viewport.offset)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .contentShape(Rectangle())
            .accessibilityHidden(true)
            .overlay {
                DesktopPointerOverlay(viewport: $viewport, model: model)
            }
            .onChange(of: geometry.size) { _, size in viewport.constrain(to: size) }
        }
    }
}

import CoreImage
import MetalKit
import LiveKit

/// Keep only the most recent decoded frame. Count presentations at the drawable, including repeated content only once per submission.
@MainActor
final class DesktopFrameSurface: ObservableObject {
    @Published private(set) var fps = 0
    private(set) var latest: CVPixelBuffer?
    private(set) var submission: UInt64 = 0
    var invalidDimensions: (() -> Void)?
    weak var view: MTKView?
    private(set) var epoch = UUID()
    private var start = CACurrentMediaTime()
    private var count = 0

    func submit(_ image: CVPixelBuffer, epoch expected: UUID? = nil) {
        guard expected == nil || expected == epoch else { return }
        submission &+= 1
        latest = image
        view?.setNeedsDisplay()
    }
    func observe(_ drawable: CAMetalDrawable, command: MTLCommandBuffer) {
        let expected = epoch
        let record: @Sendable (CFTimeInterval) -> Void = { [weak self] time in
            Task { @MainActor in
                guard let self, self.epoch == expected, time > self.start else { return }
                self.count += 1
                let elapsed = time - self.start
                if elapsed >= 1 { self.fps = Int((Double(self.count) / elapsed).rounded()); self.count = 0; self.start = time }
            }
        }
        #if targetEnvironment(simulator)
        command.addCompletedHandler { _ in record(CACurrentMediaTime()) }
        #else
        drawable.addPresentedHandler { output in record(output.presentedTime) }
        #endif
    }
    func clear() { latest = nil; epoch = UUID(); start = CACurrentMediaTime(); count = 0; fps = 0; view?.setNeedsDisplay() }
}

private struct DesktopMetalVideo: UIViewRepresentable {
    let surface: DesktopFrameSurface
    let track: VideoTrack?
    func makeCoordinator() -> Coordinator { Coordinator(surface) }
    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.framebufferOnly = false
        view.delegate = context.coordinator
        view.isOpaque = true
        view.backgroundColor = .black
        surface.view = view
        context.coordinator.setup(view)
        return view
    }
    func updateUIView(_: MTKView, context: Context) { context.coordinator.subscribe(track) }
    static func dismantleUIView(_ view: MTKView, coordinator: Coordinator) { coordinator.subscribe(nil); view.delegate = nil }

    @MainActor final class Coordinator: NSObject, MTKViewDelegate {
        let surface: DesktopFrameSurface
        var context: CIContext?
        var queue: MTLCommandQueue?
        var lastDrawn: UInt64?
        var renderer: Receiver?
        var track: VideoTrack?
        init(_ surface: DesktopFrameSurface) { self.surface = surface }
        func setup(_ view: MTKView) {
            guard let device = view.device else { return }
            context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
            queue = device.makeCommandQueue()
        }
        func subscribe(_ next: VideoTrack?) {
            guard track !== next else { return }
            if let renderer { track?.remove(videoRenderer: renderer) }
            renderer = nil
            track = next
            surface.clear()
            if let next {
                let receiver = Receiver()
                receiver.owner = self
                receiver.epoch = surface.epoch
                renderer = receiver
                next.add(videoRenderer: receiver)
            }
        }
        func mtkView(_: MTKView, drawableSizeWillChange _: CGSize) { /* draw(in:) reads the drawable size on each frame. */ }
        func draw(in view: MTKView) {
            guard let context, let drawable = view.currentDrawable, let command = queue?.makeCommandBuffer() else { return }
            let rect = CGRect(origin: .zero, size: view.drawableSize)
            let black = CIImage(color: .black).cropped(to: rect)
            var result = black
            if let buffer = surface.latest {
                let image = CIImage(cvPixelBuffer: buffer)
                let scale = min(rect.width / image.extent.width, rect.height / image.extent.height)
                let fitted = image.transformed(by: .init(scaleX: scale, y: scale))
                result = fitted.transformed(by: .init(translationX: (rect.width-fitted.extent.width)/2,
                                                      y: (rect.height-fitted.extent.height)/2)).composited(over: black)
                if lastDrawn != surface.submission {
                    lastDrawn = surface.submission
                    surface.observe(drawable, command: command)
                }
            }
            context.render(result, to: drawable.texture, commandBuffer: command, bounds: rect, colorSpace: CGColorSpaceCreateDeviceRGB())
            command.present(drawable)
            command.commit()
        }
    }

    final class Receiver: NSObject, VideoRenderer, @unchecked Sendable {
        private let bufferLock = NSLock()
        private var buffered: CVPixelBuffer?
        @MainActor var epoch = UUID()
        @MainActor weak var owner: Coordinator?
        @MainActor var isAdaptiveStreamEnabled: Bool { false }
        @MainActor var adaptiveStreamSize: CGSize { .zero }
        nonisolated func render(frame: VideoFrame) {
            let buffer = (frame.buffer as? CVPixelVideoBuffer)?.pixelBuffer ?? (frame.buffer as? I420VideoBuffer)?.toPixelBuffer()
            guard let buffer, CVPixelBufferGetWidth(buffer) == 1280, CVPixelBufferGetHeight(buffer) == 800 else {
                Task { @MainActor [weak self] in
                    guard let self, let owner, owner.renderer === self, owner.surface.epoch == self.epoch else { return }
                    owner.surface.invalidDimensions?()
                }
                return
            }
            let needsDelivery = bufferLock.withLock {
                let empty = buffered == nil
                buffered = buffer
                return empty
            }
            guard needsDelivery else { return }
            Task { @MainActor [weak self] in
                guard let self, let owner, owner.renderer === self else { return }
                let newest = self.bufferLock.withLock {
                    let current = self.buffered
                    self.buffered = nil
                    return current
                }
                if let newest { owner.surface.submit(newest, epoch: self.epoch) }
            }
        }
    }
}

private struct DesktopFrameRate: View {
    @ObservedObject var frames: DesktopFrameSurface
    var body: some View {
        #if targetEnvironment(simulator)
        Text("\(frames.fps) rendered fps").font(.caption).monospacedDigit()
        #else
        Text("\(frames.fps) displayed fps").font(.caption).monospacedDigit()
        #endif
    }
}

/// A scroll gesture belongs to the guest; a two-finger drag pans the magnified local viewport.
private struct DesktopPointerOverlay: UIViewRepresentable {
    @Binding var viewport: DesktopViewport
    let model: WorkspaceDesktopModel
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let c = context.coordinator
        let single = UITapGestureRecognizer(target: c, action: #selector(c.tap(_:)))
        let double = UITapGestureRecognizer(target: c, action: #selector(c.tap(_:)))
        double.numberOfTapsRequired = 2
        single.require(toFail: double)
        let pan = UIPanGestureRecognizer(target: c, action: #selector(c.pan(_:)))
        pan.maximumNumberOfTouches = 1
        let two = UIPanGestureRecognizer(target: c, action: #selector(c.localPan(_:)))
        two.minimumNumberOfTouches = 2
        two.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(c.pinch(_:)))
        c.localPanGesture = two
        c.pinchGesture = pinch
        pinch.delegate = c
        view.isMultipleTouchEnabled = true
        view.isAccessibilityElement = true
        view.accessibilityLabel = String(localized: "Workspace desktop")
        view.accessibilityTraits = .image
        let wheel = UIPanGestureRecognizer(target: c, action: #selector(c.wheel(_:)))
        wheel.allowedScrollTypesMask = .all
        wheel.allowedTouchTypes = []
        for gesture in [single, double, pan, pinch, two, wheel, UIHoverGestureRecognizer(target: c, action: #selector(c.hover(_:)))] {
            view.addGestureRecognizer(gesture)
        }
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.overlay = self
        uiView.accessibilityValue = Double(viewport.zoom).formatted(.percent.precision(.fractionLength(0)))
    }
    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var localPanGesture: UIPanGestureRecognizer?
        weak var pinchGesture: UIPinchGestureRecognizer?
        private var pinchCenter: CGPoint?
        private var panBelongsToPinch = false
        var overlay: DesktopPointerOverlay
        var dragGestureID = ""
        var first: [String: JSONValue]?
        var last: [String: JSONValue]?
        init(_ overlay: DesktopPointerOverlay) { self.overlay = overlay }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer === pinchGesture && otherGestureRecognizer === localPanGesture
        }

        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            guard let view = g.view else { return }
            switch g.state {
            case .began, .changed:
                guard g.numberOfTouches == 2 else { return }
                let center = g.location(in: view)
                overlay.viewport.magnify(by: g.scale, from: pinchCenter ?? center, to: center, in: view.bounds.size)
                pinchCenter = center
                panBelongsToPinch = true
                g.scale = 1
            default:
                pinchCenter = nil
            }
        }

        func location(_ gesture: UIGestureRecognizer) -> [String: JSONValue]? {
            guard let view = gesture.view else { return nil }
            return overlay.viewport.point(gesture.location(in: view), in: view.bounds.size)
        }
        @objc func tap(_ g: UITapGestureRecognizer) {
            guard var p = location(g) else { return }
            if g.numberOfTapsRequired == 2 { overlay.model.input("gui_double_click", p) }
            else { p["button"] = .number(1); overlay.model.input("gui_click", p) }
        }
        @objc func pan(_ g: UIPanGestureRecognizer) {
            if g.state == .began {
                dragGestureID = UUID().uuidString
                // The recognizer begins after a movement threshold. Recover the actual press coordinate.
                if let view = g.view {
                    let position = g.location(in: view)
                    let delta = g.translation(in: view)
                    first = overlay.viewport.point(CGPoint(x: position.x - delta.x, y: position.y - delta.y), in: view.bounds.size)
                }
            }
            guard let first else { return }
            let p = location(g) ?? last ?? first
            let release = [.ended, .cancelled, .failed].contains(g.state)
            overlay.model.dragAt(p, first: first, gestureID: dragGestureID, release: release)
            last = p
            if release { self.first = nil; last = nil }
        }
        @objc func localPan(_ g: UIPanGestureRecognizer) {
            guard let view = g.view else { return }
            let t = g.translation(in: view)
            if g.state == .began { panBelongsToPinch = pinchCenter != nil }
            guard !panBelongsToPinch else { return }
            if overlay.viewport.zoom == 1 {
                if let p = location(g), abs(t.y) >= 24 {
                    scroll(p, x: 0, y: t.y < 0 ? 50 : -50)
                    g.setTranslation(.zero, in: view)
                }
                return
            }
            overlay.viewport.pan(by: t, in: view.bounds.size)
            g.setTranslation(.zero, in: view)
        }
        @objc func wheel(_ g: UIPanGestureRecognizer) {
            guard let view = g.view, let p = location(g) else { return }
            let t = g.translation(in: view)
            if max(abs(t.x), abs(t.y)) >= 16 {
                func scrollStep(_ delta: CGFloat) -> Double {
                    if abs(delta) < 16 { return 0 }
                    return delta < 0 ? 50 : -50
                }
                scroll(p, x: scrollStep(t.x), y: scrollStep(t.y))
                g.setTranslation(.zero, in: view)
            }
        }
        private func scroll(_ point: [String: JSONValue], x: Double, y: Double) {
            var payload = point
            payload["scroll_x"] = .number(x)
            payload["scroll_y"] = .number(y)
            overlay.model.input("gui_scroll", payload)
        }
        @objc func hover(_ g: UIHoverGestureRecognizer) {
            if g.state == .changed, let p = location(g) { overlay.model.input("gui_move", p) }
        }
    }
}
