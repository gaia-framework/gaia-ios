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
                HStack {
                    Button(chat.paintedDraft != nil ? "Edit selection" : (chat.savedImageReferences.count + chat.selectedImages.count > 1 ? "Select area on first image" : "Select area")) {
                        showingEditor = true
                    }.disabled(!editors.contains { $0.id == id })
                    if chat.paintedDraft != nil { Button("Clear selection") { chat.paintedDraft = nil } }
                }.frame(minHeight: 44)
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
            }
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
        let width = Int(size.width), height = Int(size.height)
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

struct PaintedImageEditor: View {
    let source: SavedImageReference
    let service: MediaLibraryService
    let editorID: String
    let limits: NativeImageEditingCapabilities.Limits?
    let onApply: (PaintedImageDraft) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var size: CGSize = .zero
    @State private var strokes: [PaintedStroke]
    @State private var erasing = false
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
        _strokes = State(initialValue: draft?.strokes ?? [])
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                if let image {
                    PaintedImageSurface(image: image, strokes: strokes, diameter: diameter,
                        erasing: erasing, showSelection: showSelection, onStroke: { strokes.append($0) })
                        .accessibilityLabel("Image selection canvas")
                        .accessibilityHint("Paint with one finger. Pinch to zoom or use two fingers to pan.")
                        .background(Color(uiColor: .secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    HStack {
                        Picker("Tool", selection: $erasing) {
                            Text("Brush").tag(false)
                            Text("Erase").tag(true)
                        }.pickerStyle(.segmented)
                        Button { _ = strokes.popLast() } label: { Image(systemName: "arrow.uturn.backward") }
                            .disabled(strokes.isEmpty).accessibilityLabel("Undo last stroke").frame(minWidth: 44, minHeight: 44)
                        Button { showSelection.toggle() } label: { Image(systemName: showSelection ? "eye" : "eye.slash") }
                            .accessibilityLabel(showSelection ? "Hide selection" : "Show selection").frame(minWidth: 44, minHeight: 44)
                    }
                    HStack {
                        Text("Brush size").font(.subheadline)
                        Slider(value: $diameter, in: 0.005...0.25)
                            .accessibilityLabel("Brush size").accessibilityValue("\(Int(diameter * 100)) percent")
                    }
                    Text("Pinch to zoom. Paint each area you want to change, including reflections.")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    if editorID.hasPrefix("openai/") {
                        Text(guidedEditHint).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if error == nil {
                    Spacer(); ProgressView("Loading original…"); Spacer()
                }
                if let error {
                    Text(error).font(.callout).foregroundStyle(.red)
                    if image == nil { Button("Retry") { attempt += 1 } }
                }
            }
            .disabled(saving)
            .padding()
            .navigationTitle("Select area").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { saveTask?.cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Use selection") { save() }
                        .disabled(image == nil || strokes.isEmpty || saving)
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
                } catch is CancellationError {} catch { self.error = error.localizedDescription }
            }
            .onDisappear { saveTask?.cancel() }
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        error = nil
        let submitted = strokes, dimensions = size, pixelLimit = limits?.maxInputPixels ?? 16_822_272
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
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
}

private struct PaintedImageSurface: UIViewRepresentable {
    let image: UIImage
    let strokes: [PaintedStroke]
    let diameter: CGFloat
    let erasing: Bool
    let showSelection: Bool
    let onStroke: (PaintedStroke) -> Void

    func makeUIView(context: Context) -> PaintScrollView { PaintScrollView(image: image) }
    func updateUIView(_ view: PaintScrollView, context: Context) {
        view.canvas.strokes = strokes
        view.canvas.diameter = diameter
        view.canvas.erasing = erasing
        view.canvas.isHidden = !showSelection
        view.canvas.onStroke = onStroke
        view.canvas.setNeedsDisplay()
    }
}

private final class PaintScrollView: UIScrollView, UIScrollViewDelegate {
    let artwork = UIImageView()
    let canvas = PaintOverlay(frame: .zero)
    private var previousSize: CGSize = .zero

    init(image: UIImage) {
        super.init(frame: .zero)
        artwork.image = image
        artwork.isUserInteractionEnabled = true
        artwork.addSubview(canvas)
        addSubview(artwork)
        delegate = self
        minimumZoomScale = 1; maximumZoomScale = 8
        panGestureRecognizer.minimumNumberOfTouches = 2
        showsHorizontalScrollIndicator = false; showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != .zero, let image = artwork.image else { return }
        if previousSize != bounds.size {
            previousSize = bounds.size
            setZoomScale(1, animated: false)
            let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
            artwork.frame = CGRect(origin: .zero, size: CGSize(width: image.size.width * scale, height: image.size.height * scale))
            canvas.frame = artwork.bounds
            contentSize = artwork.bounds.size
        }
        let left = max(0, (bounds.width - artwork.frame.width) / 2)
        let top = max(0, (bounds.height - artwork.frame.height) / 2)
        let insets = UIEdgeInsets(top: top, left: left, bottom: top, right: left)
        if contentInset != insets { contentInset = insets }
        let offset = CGPoint(x: left > 0 ? -left : contentOffset.x, y: top > 0 ? -top : contentOffset.y)
        if contentOffset != offset { contentOffset = offset }
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { artwork }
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
        let drag = UIPanGestureRecognizer(target: self, action: #selector(paint(_:)))
        drag.minimumNumberOfTouches = 1; drag.maximumNumberOfTouches = 1
        let tap = UITapGestureRecognizer(target: self, action: #selector(dot(_:)))
        tap.require(toFail: drag)
        addGestureRecognizer(drag); addGestureRecognizer(tap)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
    override func draw(_ rect: CGRect) {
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
