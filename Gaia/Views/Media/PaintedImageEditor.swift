import GaiaSDK
import ImageIO
import SwiftUI
import UIKit

private let guidedEditHint: LocalizedStringKey = "GPT Image uses your selection as guidance and may also change details outside it."

struct PaintedSelectionControls: View {
    @ObservedObject var chat: ChatViewModel
    let service: MediaLibraryService
    @EnvironmentObject private var settings: SettingsManager
    @State private var showingEditor = false

    private var editors: [NativeImageEditingCapabilities.Editor] { chat.paintedEditors(settings: settings) }
    private var editorID: String? {
        if let selected = chat.paintedDraft?.selection.model { return selected }
        let preferred = chat.imageCapabilities?.defaultModel
        return editors.first(where: { $0.id == preferred })?.id ?? editors.first?.id
    }
    var body: some View {
        if let source = chat.savedImageReferences.first, let id = editorID {
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { selectionActions(editorID: id) }
                    VStack(alignment: .leading, spacing: 4) { selectionActions(editorID: id) }
                }
                if let draft = chat.paintedDraft {
                    Picker("Image editor", selection: Binding(get: { draft.selection.model }, set: { selected in
                        chat.paintedDraft = PaintedImageDraft(selection: .init(model: selected, maskMediaId: draft.selection.maskMediaId,
                            maskSourceMediaId: draft.selection.maskSourceMediaId), strokes: draft.strokes)
                    })) {
                        if !editors.contains(where: { $0.id == id }) { Text("Unavailable").tag(id) }
                        ForEach(editors, id: \.id) { editor in Text(editor.displayName ?? editor.id).tag(editor.id) }
                    }.pickerStyle(.menu)
                    if id.hasPrefix("openai/") {
                        Text(guidedEditHint).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(chat.isStartingRun || chat.activeRunId != nil)
            .sheet(isPresented: $showingEditor) {
                PaintedImageEditor(source: source, service: service, editorID: id, limits: chat.imageCapabilities?.limits,
                                   draft: chat.paintedDraft) { draft in
                    if chat.savedImageReferences.first?.mediaId == source.mediaId { chat.paintedDraft = draft }
                }
                .id(source.mediaId)
            }
        }
    }

    @ViewBuilder private func selectionActions(editorID: String) -> some View {
        let multipleImages = chat.savedImageReferences.count + chat.selectedImages.count > 1
        let title: LocalizedStringKey = if chat.paintedDraft != nil {
            "Edit selection"
        } else if multipleImages { "Select area on first image" } else { "Select area" }
        Button {
            showingEditor = true
        } label: {
            Label(title, systemImage: "paintbrush")
        }
        .buttonStyle(.bordered)
        .disabled(!editors.contains { $0.id == editorID })
        if chat.paintedDraft != nil {
            Button("Clear selection") { chat.paintedDraft = nil }
                .accessibilityHint("Use the whole image for the edit.")
        }
    }
}

enum PaintedMaskRaster {
    static func displayedSize(_ original: OriginalNativeImage) throws -> CGSize {
        guard let source = CGImageSourceCreateWithData(original.data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int else { throw NativeImageError.invalid }
        let swaps = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        return CGSize(width: swaps ? h : w, height: swaps ? w : h)
    }

    static func draw(_ stroke: PaintedStroke, size: CGSize, context: CGContext) {
        guard let first = stroke.points.first else { return }
        func scaled(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * size.width, y: point.y * size.height) }
        let width = stroke.diameter * min(size.width, size.height)
        let start = scaled(first)
        if stroke.points.count == 1 {
            context.fillEllipse(in: CGRect(x: start.x - width / 2, y: start.y - width / 2, width: width, height: width))
        } else {
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineWidth(width)
            context.beginPath()
            context.move(to: start)
            stroke.points.dropFirst().forEach { context.addLine(to: scaled($0)) }
            context.strokePath()
        }
    }

    static func png(strokes: [PaintedStroke], size: CGSize, pixelLimit: Int) throws -> Data {
        let width = Int(size.width)
        let height = Int(size.height)
        guard width > 0, height > 0, width <= pixelLimit / height,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw NativeImageError.oversized }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        for stroke in strokes {
            let value: CGFloat = stroke.erases ? 0 : 1
            context.setFillColor(gray: value, alpha: 1)
            context.setStrokeColor(gray: value, alpha: 1)
            draw(stroke, size: size, context: context)
        }
        guard let pixels = context.data, UnsafeBufferPointer(start: pixels.assumingMemoryBound(to: UInt8.self),
                  count: width * height).contains(where: { $0 > 0 }) else { throw PaintedEditError.empty }
        guard let bitmap = context.makeImage(), let png = UIImage(cgImage: bitmap).pngData() else { throw NativeImageError.invalid }
        return png
    }
}

private enum PaintedEditError: LocalizedError {
    case empty, tooLarge
    var errorDescription: String? {
        switch self {
        case .empty: "Paint an area before using the selection."
        case .tooLarge: "This image or selection exceeds the server’s image editing limit."
        }
    }
}

private enum PaintTool { case brush, erase, move }

private struct PaintZoomRequest {
    var scale: CGFloat = 1
    var revision = 0
}

struct PaintedImageEditor: View {
    let source: SavedImageReference
    let service: MediaLibraryService
    let editorID: String
    let limits: NativeImageEditingCapabilities.Limits?
    let onApply: (PaintedImageDraft) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var image: UIImage?
    @State private var size: CGSize = .zero
    private let originalStrokes: [PaintedStroke]
    @StateObject private var history: PaintedStrokeHistory
    private var strokes: [PaintedStroke] { history.strokes }
    @State private var confirmingDiscard = false
    @State private var tool = PaintTool.brush
    @State private var zoom = PaintZoomRequest()
    @State private var showSelection = true
    @State private var diameter = 0.055
    @State private var error: String?
    @State private var saving = false
    @State private var attempt = 0
    @State private var saveTask: Task<Void, Never>?

    init(source: SavedImageReference, service: MediaLibraryService, editorID: String,
         limits: NativeImageEditingCapabilities.Limits?, draft: PaintedImageDraft?, onApply: @escaping (PaintedImageDraft) -> Void) {
        self.source = source
        self.service = service
        self.editorID = editorID
        self.limits = limits
        self.onApply = onApply
        originalStrokes = draft?.strokes ?? []
        _history = StateObject(wrappedValue: PaintedStrokeHistory(strokes: draft?.strokes ?? []))
    }

    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    GeometryReader { geometry in
                        let wideWindow = geometry.size.width >= 740 && geometry.size.width > geometry.size.height * 1.15
                        let sideBySide = wideWindow || (geometry.size.height < 420 && geometry.size.width > geometry.size.height)
                        let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 12))
                        layout {
                            canvas(image)
                            if sideBySide {
                                ScrollView { controls }
                                    .frame(width: min(270, geometry.size.width * 0.41))
                            } else {
                                ViewThatFits(in: .vertical) {
                                    controls.fixedSize(horizontal: false, vertical: true)
                                    ScrollView { controls }
                                }
                                .frame(maxHeight: geometry.size.height * 0.48)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: 620)
                            }
                        }
                    }
                } else if let error {
                    ContentUnavailableView {
                        Label("Couldn’t open image", systemImage: "photo")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") { attempt += 1 }
                            .buttonStyle(.bordered)
                    }
                } else {
                    ProgressView("Loading original…")
                }
            }
            .padding()
            .disabled(saving)
            .navigationTitle("Select area")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(hasChanges || saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        saveTask?.cancel()
                        if hasChanges { confirmingDiscard = true } else { dismiss() }
                    } label: {
                        if dynamicType.isAccessibilitySize {
                            Image(systemName: "xmark")
                        } else {
                            Text("Cancel")
                        }
                    }
                    .accessibilityLabel("Cancel")
                    .confirmationDialog("Discard changes to the selection?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                        Button("Discard Changes", role: .destructive) {
                            dismiss()
                        }
                        Button(dismissing: "Keep Editing", role: .cancel)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        if hasChanges { save() } else { dismiss() }
                    } label: {
                        if dynamicType.isAccessibilitySize {
                            if saving { ProgressView() } else { Image(systemName: "checkmark") }
                        } else {
                            Text(saving ? "Saving…" : "Use selection")
                        }
                    }
                    .accessibilityLabel(saving ? "Saving…" : "Use selection")
                    .disabled(image == nil || !strokes.contains(where: { !$0.erases }) || saving)
                }
            }
            .task(id: attempt) {
                error = nil
                do {
                    let original = try await service.originalImage(id: source.mediaId)
                    let displayed = try PaintedMaskRaster.displayedSize(original)
                    guard Int(displayed.width) <= (limits?.maxInputPixels ?? 16_822_272) / max(1, Int(displayed.height)),
                          original.data.count <= (limits?.maxInputBytes ?? 10 * 1024 * 1024) else { throw PaintedEditError.tooLarge }
                    let preview = try original.preview(maximumDimension: 1600)
                    try Task.checkCancellation()
                    size = displayed; image = UIImage(cgImage: preview)
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = error.localizedDescription
                }
            }
            .onChange(of: strokes) { error = nil }
            .onDisappear { saveTask?.cancel() }
        }
        .presentationSizing(.page)
    }

    private var hasChanges: Bool { strokes != originalStrokes }

    private func canvas(_ image: UIImage) -> some View {
        PaintedImageSurface(image: image, strokes: strokes, diameter: diameter,
                            tool: tool, showSelection: showSelection, zoom: zoom,
                            strokeUndoManager: showSelection && !saving ? history.manager : nil,
                            onStroke: history.add)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Selection tool", selection: $tool) {
                Label("Brush", systemImage: "paintbrush").tag(PaintTool.brush)
                Label("Erase", systemImage: "eraser").tag(PaintTool.erase)
                if UIDevice.current.userInterfaceIdiom == .pad || ProcessInfo.processInfo.isiOSAppOnMac {
                    Label("Move", systemImage: "hand.draw").tag(PaintTool.move)
                }
            }
            .pickerStyle(.segmented)
            .disabled(!showSelection)

            let sizeLayout = dynamicType.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(spacing: 10))
            sizeLayout {
                Text(tool == .erase ? "Eraser size" : "Brush size").font(.subheadline)
                Slider(value: $diameter, in: 0.005...0.25)
                    .accessibilityLabel(tool == .erase ? "Eraser size" : "Brush size")
                    .accessibilityValue(diameter.formatted(.percent.precision(.fractionLength(0...1))))
                Text(diameter, format: .percent.precision(.fractionLength(0...1)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .disabled(!showSelection || tool == .move)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { historyButtons; zoomMenu; Spacer(minLength: 0); compareButton.fixedSize() }
                VStack(alignment: .leading, spacing: 0) { HStack { historyButtons; zoomMenu }; compareButton }
            }
            Text(gestureHint)
                .font(.caption)
                .foregroundStyle(.secondary)
            if editorID.hasPrefix("openai/") {
                Text(guidedEditHint).font(.caption).foregroundStyle(.secondary)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
    }

    private var gestureHint: LocalizedStringKey {
        if !showSelection { return "Viewing the original. Show the selection to keep painting." }
        if tool == .move { return "Drag to move around the zoomed image." }
        if ProcessInfo.processInfo.isiOSAppOnMac { return "Drag to paint. Choose Move to pan the zoomed image." }
        return "Paint with one finger. Use two fingers to zoom or move the image."
    }

    private var zoomMenu: some View {
        Menu {
            Button("Fit image") { requestZoom(1) }
            Button("2×") { requestZoom(2) }
            Button("4×") { requestZoom(4) }
            Button("8×") { requestZoom(8) }
        } label: {
            Image(systemName: "magnifyingglass").frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Zoom")
    }

    private func requestZoom(_ scale: CGFloat) {
        zoom = PaintZoomRequest(scale: scale, revision: zoom.revision + 1)
    }

    @ViewBuilder private var historyButtons: some View {
        Button { history.manager.undo() } label: {
            Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Undo last stroke")
        .disabled(!history.manager.canUndo || !showSelection)
        Button { history.manager.redo() } label: {
            Image(systemName: "arrow.uturn.forward").frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Redo last stroke")
        .disabled(!history.manager.canRedo || !showSelection)
    }

    private var compareButton: some View {
        Button {
            showSelection.toggle()
        } label: {
            Label(showSelection ? "View original" : "Show selection", systemImage: showSelection ? "photo" : "paintbrush")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 44)
        }
        .disabled(strokes.isEmpty && showSelection)
    }

    private func save() {
        guard !saving else { return }
        saving = true
        error = nil
        let submitted = strokes
        let dimensions = size
        let pixelLimit = limits?.maxInputPixels ?? 16_822_272
        saveTask = Task {
            defer { saving = false }
            do {
                let png = try await Task.detached(priority: .userInitiated) {
                    try PaintedMaskRaster.png(strokes: submitted, size: dimensions, pixelLimit: pixelLimit)
                }.value
                try Task.checkCancellation()
                guard png.count <= (limits?.maxInputBytes ?? 10 * 1024 * 1024) else { throw PaintedEditError.tooLarge }
                let maskID = try await service.uploadEditMask(sourceMediaId: source.mediaId, png: png)
                try Task.checkCancellation()
                onApply(PaintedImageDraft(selection: ImageEditSelection(model: editorID, maskMediaId: maskID,
                    maskSourceMediaId: source.mediaId), strokes: submitted))
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }
}

@MainActor
private final class PaintedStrokeHistory: ObservableObject {
    @Published private(set) var strokes: [PaintedStroke] = []
    let manager = UndoManager()

    init(strokes: [PaintedStroke]) {
        manager.groupsByEvent = false
        strokes.forEach(add)
    }

    func add(_ stroke: PaintedStroke) {
        manager.beginUndoGrouping()
        append(stroke)
        manager.endUndoGrouping()
    }

    private func append(_ stroke: PaintedStroke) {
        strokes.append(stroke)
        manager.registerUndo(withTarget: self) { $0.removeLast() }
        manager.setActionName(String(localized: "Stroke"))
    }

    private func removeLast() {
        guard let stroke = strokes.popLast() else { return }
        manager.registerUndo(withTarget: self) { $0.append(stroke) }
        manager.setActionName(String(localized: "Stroke"))
    }
}

private struct PaintedImageSurface: UIViewRepresentable {
    let image: UIImage
    let strokes: [PaintedStroke]
    let diameter: CGFloat
    let tool: PaintTool
    let showSelection: Bool
    let zoom: PaintZoomRequest
    let strokeUndoManager: UndoManager?
    let onStroke: (PaintedStroke) -> Void

    func makeUIView(context _: Context) -> PaintScrollView { PaintScrollView(image: image) }
    func updateUIView(_ view: PaintScrollView, context _: Context) {
        view.strokeUndoManager = strokeUndoManager
        view.canvas.strokes = strokes
        view.canvas.diameter = diameter
        view.canvas.erasing = tool == .erase
        let navigating = tool == .move || !showSelection
        view.canvas.isUserInteractionEnabled = !navigating
        view.panGestureRecognizer.minimumNumberOfTouches = navigating ? 1 : 2
        view.requestZoom(zoom)
        view.canvas.isHidden = !showSelection
        view.canvas.onStroke = { [weak view] stroke in
            view?.becomeFirstResponder()
            onStroke(stroke)
        }
        view.canvas.setNeedsDisplay()
    }
}

private final class PaintScrollView: UIScrollView, UIScrollViewDelegate {
    let artwork = UIImageView()
    let canvas = PaintOverlay(frame: .zero)
    private var previousSize: CGSize = .zero
    private var zoomRequest = PaintZoomRequest()
    private var appliedZoomRevision = 0

    var strokeUndoManager: UndoManager?
    override var undoManager: UndoManager? { strokeUndoManager }
    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { becomeFirstResponder() }
    }

    init(image: UIImage) {
        super.init(frame: .zero)
        artwork.image = image
        artwork.isUserInteractionEnabled = true
        artwork.addSubview(canvas)
        addSubview(artwork)
        delegate = self
        minimumZoomScale = 1; maximumZoomScale = 8
        panGestureRecognizer.minimumNumberOfTouches = 2
        panGestureRecognizer.allowedScrollTypesMask = .all
        showsHorizontalScrollIndicator = false; showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
    }
    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func requestZoom(_ request: PaintZoomRequest) {
        guard request.revision != zoomRequest.revision else { return }
        zoomRequest = request
        setNeedsLayout()
    }

    private func applyZoom(_ request: PaintZoomRequest) {
        guard request.revision != appliedZoomRevision else { return }
        appliedZoomRevision = request.revision
        if request.scale == 1 {
            setZoomScale(minimumZoomScale, animated: false)
            let insets = centeringInsets
            contentInset = insets
            setContentOffset(CGPoint(x: -insets.left, y: -insets.top), animated: false)
        } else {
            let center = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: artwork)
            let size = CGSize(width: bounds.width / request.scale, height: bounds.height / request.scale)
            zoom(to: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                            width: size.width, height: size.height), animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != .zero, let image = artwork.image else { return }
        var resizedCenter: CGPoint?
        if previousSize != bounds.size {
            let oldZoom = zoomScale
            if previousSize != .zero && oldZoom > 1 {
                let oldCenter = CGPoint(x: contentOffset.x + previousSize.width / 2, y: contentOffset.y + previousSize.height / 2)
                let point = convert(oldCenter, to: artwork)
                resizedCenter = CGPoint(x: point.x / artwork.bounds.width, y: point.y / artwork.bounds.height)
            }
            previousSize = bounds.size
            setZoomScale(1, animated: false)
            let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
            artwork.frame = CGRect(origin: .zero, size: CGSize(width: image.size.width * scale, height: image.size.height * scale))
            canvas.frame = artwork.bounds
            contentSize = artwork.bounds.size
            if oldZoom > 1 { setZoomScale(oldZoom, animated: false) }
        }
        let insets = centeringInsets
        let left = insets.left
        let top = insets.top
        if contentInset != insets { contentInset = insets }
        var offset = CGPoint(x: left > 0 ? -left : contentOffset.x, y: top > 0 ? -top : contentOffset.y)
        if let center = resizedCenter {
            offset.x = min(max(-left, center.x * contentSize.width - bounds.width / 2), max(-left, contentSize.width - bounds.width + left))
            offset.y = min(max(-top, center.y * contentSize.height - bounds.height / 2), max(-top, contentSize.height - bounds.height + top))
        }
        if contentOffset != offset { contentOffset = offset }
        applyZoom(zoomRequest)
    }
    private var centeringInsets: UIEdgeInsets {
        let left = max(0, (bounds.width - artwork.frame.width) / 2)
        let top = max(0, (bounds.height - artwork.frame.height) / 2)
        return UIEdgeInsets(top: top, left: left, bottom: top, right: left)
    }

    func scrollViewDidEndZooming(_: UIScrollView, with _: UIView?, atScale _: CGFloat) {
        setNeedsLayout()
    }

    func viewForZooming(in _: UIScrollView) -> UIView? { artwork }
}

private final class PaintOverlay: UIView {
    var strokes: [PaintedStroke] = []
    var diameter: CGFloat = 0.055
    var erasing = false
    var onStroke: ((PaintedStroke) -> Void)?
    private var active: PaintedStroke?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false; backgroundColor = .clear; contentMode = .redraw
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Image selection canvas")
        accessibilityHint = String(localized: "Paint with one finger. Use two fingers to zoom or move the image.")
        accessibilityTraits = [.image, .allowsDirectInteraction]
        let drag = UIPanGestureRecognizer(target: self, action: #selector(paint(_:)))
        drag.minimumNumberOfTouches = 1; drag.maximumNumberOfTouches = 1
        let tap = UITapGestureRecognizer(target: self, action: #selector(dot(_:)))
        tap.require(toFail: drag)
        addGestureRecognizer(drag); addGestureRecognizer(tap)
    }
    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func point(_ location: CGPoint) -> CGPoint {
        CGPoint(x: min(1, max(0, location.x / max(bounds.width, 1))), y: min(1, max(0, location.y / max(bounds.height, 1))))
    }
    @objc private func dot(_ gesture: UITapGestureRecognizer) {
        onStroke?(PaintedStroke(points: [point(gesture.location(in: self))], diameter: diameter, erases: erasing))
    }
    @objc private func paint(_ gesture: UIPanGestureRecognizer) {
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            let translation = gesture.translation(in: self)
            active = PaintedStroke(points: [point(CGPoint(x: location.x - translation.x, y: location.y - translation.y)), point(location)],
                                   diameter: diameter, erases: erasing)
        case .changed: active?.points.append(point(location))
        case .ended:
            active?.points.append(point(location))
            if let active { onStroke?(active) }
            active = nil
        case .failed, .cancelled: active = nil
        default: break
        }
        setNeedsDisplay()
    }
    override func draw(_: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.setAlpha(0.55)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        for stroke in strokes + [active].compactMap({ $0 }) {
            context.setBlendMode(stroke.erases ? .clear : .normal)
            context.setStrokeColor(UIColor.systemCyan.cgColor)
            context.setFillColor(UIColor.systemCyan.cgColor)
            PaintedMaskRaster.draw(stroke, size: bounds.size, context: context)
        }
        context.endTransparencyLayer()
    }
}
