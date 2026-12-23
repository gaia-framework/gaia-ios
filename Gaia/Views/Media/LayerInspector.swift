import SwiftUI
import WebKit

/// Artwork is rendered offline. Controls, validation and accessibility belong to SwiftUI.
@MainActor @Observable
final class LayerInspector {
    struct Choice: Identifiable, Decodable {
        let id: Int
        let label: String
        let definition: Bool
    }

    struct Fields: Decodable {
        let id: Int
        let text: String?
        let color: String?
        let stroke: Bool?
        let x: Double
        let y: Double
        let canMove: Bool
        let linking: Bool
        let companions: [String]
    }

    private struct Update: Decodable {
        let choices: [Choice]?
        let fields: Fields?
        let dirty: Bool
        let canUndo: Bool
    }

    enum Action: String {
        case select, text, color, x, y, link, unlink, finish, undo, save, png, svg
    }

    @ObservationIgnored private weak var canvas: WKWebView?
    private(set) var choices: [Choice] = []
    private(set) var fields: Fields?
    private(set) var canUndo = false
    var dirty = false
    var notice: String?
    var exporting = false
    var comparing = false
    var text = ""
    var hex = ""
    var x = ""
    var y = ""

    var selectedLabel: String {
        if fields?.text != nil, !text.isEmpty { return String(text.prefix(80)) }
        return choices.first { $0.id == fields?.id }?.label ?? "Layer"
    }

    var problem: String? {
        guard let fields else { return nil }
        if fields.text != nil && text.utf16.count > 4000 {
            return "Shorten the text to 4,000 characters."
        }
        if fields.color != nil && Self.hexColor(hex) == nil {
            return "Enter a six-digit color, like #00BBAA."
        }
        if fields.canMove && (Self.number(x) == nil || Self.number(y) == nil) {
            return "Enter a number for each offset."
        }
        return nil
    }

    func receive(_ message: [String: Any], from web: WKWebView) throws {
        try apply(message)
        canvas = web
    }

    func apply(_ message: [String: Any]) throws {
        let update = try JSONDecoder().decode(Update.self, from: JSONSerialization.data(withJSONObject: message))
        dirty = update.dirty
        canUndo = update.canUndo
        if let choices = update.choices { self.choices = choices }
        // Typing acknowledgments never replace a field currently being edited.
        guard let fields = update.fields else { return }
        self.fields = fields
        text = fields.text ?? ""
        hex = fields.color?.uppercased() ?? ""
        x = Self.offset(fields.x)
        y = Self.offset(fields.y)
        notice = nil
    }

    func send(_ action: Action, value: Any = NSNull()) {
        guard let canvas, let fields else { return }
        if action == .png || action == .svg { exporting = true }
        if [.text, .color, .x, .y].contains(action) { dirty = true }
        notice = nil
        canvas.callAsyncJavaScript(
            "window.gaiaLayers.command(action, value, target)",
            arguments: ["action": action.rawValue, "value": value, "target": fields.id],
            in: nil, in: .page
        ) { [weak self] result in
            if case .failure = result {
                self?.notice = "Couldn’t update the image. Try again."
                self?.exporting = false
            }
        }
    }

    func editText(_ value: String) {
        text = value
        guard text.utf16.count <= 4000 else { return }
        send(.text, value: value)
    }

    func editColor(_ value: String) {
        hex = value
        guard let color = Self.hexColor(value) else { return }
        send(.color, value: color)
    }

    func chooseColor(_ color: Color) {
        let rgb = color.resolve(in: EnvironmentValues())
        let bytes = [rgb.red, rgb.green, rgb.blue].map { Int((max(0, min(1, $0)) * 255).rounded()) }
        editColor(String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2]))
    }

    func move(_ axis: Action, to value: String) {
        if axis == .x { x = value } else { y = value }
        guard let number = Self.number(value) else { return }
        send(axis, value: number)
    }

    func adjust(_ axis: Action, by step: Int) {
        let current = Self.number(axis == .x ? x : y) ?? 0
        move(axis, to: Self.offset(current + Double(step)))
    }

    private static func number(_ value: String) -> Double? {
        guard let number = Double(value.replacingOccurrences(of: ",", with: ".")), number.isFinite else { return nil }
        return number
    }

    private static func offset(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US_POSIX")))
    }

    static func hexColor(_ value: String) -> String? {
        let digits = value.hasPrefix("#") ? String(value.dropFirst()) : value
        guard digits.count == 6, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return "#" + digits.uppercased()
    }
}

struct LayerWorkspace<Canvas: View, Original: View>: View {
    let inspector: LayerInspector
    @ViewBuilder let canvas: () -> Canvas
    @ViewBuilder let original: (CGFloat) -> Original
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var active: LayerInspector.Action?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let sideBySide = size.width >= (typeSize.isAccessibilitySize ? 980 : 680)
                && (size.width >= 980 || size.width > size.height)
            let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                preview
                    .frame(height: sideBySide ? nil : previewHeight(size))
                Divider()
                controls
                    .frame(width: sideBySide ? min(410, max(320, size.width * 0.36)) : nil)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .onChange(of: active) { _, _ in inspector.send(.finish) }
        .onChange(of: inspector.fields?.id) { _, _ in active = nil }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if active != nil {
                HStack {
                    if let problem = inspector.problem {
                        Text(problem).font(.footnote).foregroundStyle(.red)
                    }
                    Spacer()
                    Button("Done") { active = nil }
                        .fontWeight(.semibold)
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, 20)
                .background(.bar)
            }
        }
    }

    private func previewHeight(_ size: CGSize) -> CGFloat {
        if size.width >= 640 {
            let controlsHeight: CGFloat = typeSize.isAccessibilitySize ? 480 : 416
            return max(size.height * 0.36, min(size.width + 54, size.height - controlsHeight))
        }
        return max(115, size.height * 0.45)
    }

    private var preview: some View {
        VStack(spacing: 8) {
            actions
            GeometryReader { frame in
                ZStack {
                    canvas()
                        .opacity(inspector.comparing ? 0 : 1)
                        .allowsHitTesting(!inspector.comparing)
                        .accessibilityHidden(inspector.comparing)
                    if inspector.comparing {
                        original(max(1, frame.size.height))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
            .clipShape(.rect(cornerRadius: 14))
        }
        .padding([.horizontal, .bottom], 16)
        .padding(.top, 6)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Picker("Preview", selection: Binding(get: { inspector.comparing }, set: { value in
                active = nil
                inspector.comparing = value
            })) {
                Text("Layers").tag(false)
                Text("Original").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 275)
            Spacer(minLength: 0)
            Button("Undo", systemImage: "arrow.uturn.backward") {
                active = nil
                inspector.send(.undo)
            }
            .disabled(!inspector.canUndo || inspector.comparing)
            .help("Undo the last edit")
            Menu {
                Button("Export PNG", systemImage: "photo") { inspector.send(.png) }
                Button("Export SVG", systemImage: "square.3.layers.3d") { inspector.send(.svg) }
            } label: {
                if inspector.exporting { ProgressView() }
                else { Label("Export", systemImage: "square.and.arrow.up") }
            }
            .disabled(inspector.comparing || inspector.problem != nil || inspector.exporting)
            .help("Export an edited copy")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .controlSize(.large)
        .frame(minHeight: 44)
    }

    private var controls: some View {
        Form {
            if let fields = inspector.fields {
                Section {
                    layerSelection(fields)
                    if fields.canMove && inspector.choices.contains(where: { !$0.definition && $0.id != fields.id }) {
                        linkActions(fields)
                    }
                } footer: {
                    if let notice = inspector.notice {
                        Text(notice).foregroundStyle(.red)
                    } else if fields.linking {
                        Text("Select the other layer in the image or list to move them together.")
                    } else if !fields.companions.isEmpty {
                        Text("Linked to \(fields.companions.joined(separator: ", "))")
                    } else if fields.canMove {
                        Text("Drag a layer to move it. Use offsets for precise placement.")
                    } else {
                        Text("This style applies to every copy of the layer.")
                    }
                }
                if !fields.linking {
                    properties(fields)
                }
            }
        }
        .disabled(inspector.comparing)
        .contentMargins(.top, 12, for: .scrollContent)
        .gaiaReadableListContent(maxWidth: 680)
        .scrollDismissesKeyboard(.interactively)
    }

    private func layerSelection(_ fields: LayerInspector.Fields) -> some View {
        Picker("Layer", selection: Binding(get: { fields.id }, set: { value in
            active = nil
            inspector.send(.select, value: value)
        })) {
            ForEach(inspector.choices) { choice in
                Text(choice.id == fields.id ? inspector.selectedLabel : choice.label).tag(choice.id)
            }
        }
        .accessibilityIdentifier("layers.selection")
    }

    private func linkActions(_ fields: LayerInspector.Fields) -> some View {
        HStack {
            Button(fields.linking ? "Cancel linking" : "Link layers", systemImage: fields.linking ? "xmark" : "link") {
                active = nil
                inspector.send(.link)
            }
            if !fields.companions.isEmpty && !fields.linking {
                Spacer()
                Button("Unlink") { inspector.send(.unlink) }
            }
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder private func properties(_ fields: LayerInspector.Fields) -> some View {
        if fields.text != nil || fields.color != nil {
            Section {
                if fields.text != nil {
                    LabeledContent("Text") {
                        TextField("Layer text", text: Binding(get: { inspector.text }, set: inspector.editText), axis: .vertical)
                            .lineLimit(1...6)
                            .multilineTextAlignment(.trailing)
                            .focused($active, equals: .text)
                            .accessibilityIdentifier("layers.text")
                    }
                }
                if let original = fields.color {
                    let label = fields.stroke == true ? "Stroke color" : "Fill color"
                    HStack {
                        ColorPicker(label, selection: Binding(get: {
                            Color(hex: LayerInspector.hexColor(inspector.hex) ?? original)
                        }, set: inspector.chooseColor), supportsOpacity: false)
                        TextField("Hex color", text: Binding(get: { inspector.hex }, set: inspector.editColor))
                            .monospaced()
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.characters)
                            .focused($active, equals: .color)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 116)
                            .accessibilityIdentifier("layers.color")
                    }
                }
            }
        }
        Section {
            if fields.canMove {
                HStack(spacing: 16) {
                    offset("X offset", axis: .x)
                    Divider()
                    offset("Y offset", axis: .y)
                }
            }
        } footer: {
            if let problem = inspector.problem {
                Text(problem).foregroundStyle(.red)
            } else {
                Label(inspector.dirty ? "Unsaved changes" : "Saved on this device",
                      systemImage: inspector.dirty ? "pencil" : "checkmark.circle")
            }
        }
    }

    private func offset(_ label: String, axis: LayerInspector.Action) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, text: Binding(get: { axis == .x ? inspector.x : inspector.y },
                                          set: { inspector.move(axis, to: $0) }))
                .focused($active, equals: axis)
                .keyboardType(.numbersAndPunctuation)
                .monospacedDigit()
                .accessibilityLabel(label)
                .accessibilityAdjustableAction { direction in
                    inspector.adjust(axis, by: direction == .increment ? 1 : -1)
                }
                .accessibilityIdentifier("layers.\(axis.rawValue)")
        }
    }
}
