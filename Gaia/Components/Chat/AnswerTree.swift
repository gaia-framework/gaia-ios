import SwiftUI

struct AnswerTree {
    let answer: InteractiveAnswer
    let inputs: [String: String]
    let change: (String, String) -> Void
    let connected: (InteractiveAnswer.Node, Bool) -> AnyView
    let nodes: [InteractiveAnswer.Node]

    init(answer: InteractiveAnswer, inputs: [String: String], change: @escaping (String, String) -> Void,
         connected: @escaping (InteractiveAnswer.Node, Bool) -> AnyView) {
        self.answer = answer
        self.inputs = inputs
        self.change = change
        self.connected = connected
        nodes = answer.resolved(inputs)
    }

    func children(of id: String) -> [InteractiveAnswer.Node] { nodes.filter { $0.parent == id } }

    func filter(for node: InteractiveAnswer.Node) -> String? {
        guard let i = nodes.firstIndex(where: { $0.id == node.id }), i > 0 else { return nil }
        let previous = nodes[i - 1]
        let id = previous.id.lowercased()
        guard previous.parent == node.parent, previous.kind == .input,
              id == "filter" || id.hasSuffix("_filter") else { return nil }
        return previous.value
    }
}

struct AnswerBlock: View {
    typealias Node = InteractiveAnswer.Node
    let node: Node
    let tree: AnswerTree
    var titled = false
    @Environment(\.dynamicTypeSize) private var size
    @State private var selection = 0

    private var original: Node { tree.answer.nodes.first { $0.id == node.id } ?? node }
    private var value: Binding<String> {
        Binding(get: { node.value }, set: { tree.change(node.id, $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if node.kind.container {
                layout
            } else if node.kind.control {
                control
            } else {
                content
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var title: some View {
        if !node.label.isEmpty && !titled && !(node.parent.isEmpty && node.kind.container && node.label == tree.answer.title) {
            Text(verbatim: node.label).font(.subheadline.weight(.semibold))
        }
    }

    private var children: [Node] {
        let nested = tree.children(of: node.id)
        if !nested.isEmpty { return nested }
        return node.items.enumerated().map { i, item in
            Node(id: "$\(i)", parent: node.id, kind: .text, label: item.label,
                 value: [item.value, item.detail].filter { !$0.isEmpty }.joined(separator: "\n"), items: [])
        }
    }

    @ViewBuilder private var layout: some View {
        let parts = children
        let card = node.kind == .card
        VStack(alignment: .leading, spacing: 12) {
            title
            if !node.value.isEmpty && (card || node.kind == .accordion || Int(node.value) == nil) {
                Text(verbatim: node.value).font(.subheadline).foregroundStyle(.secondary)
            }
            switch node.kind {
            case .tabs where !parts.isEmpty:
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(parts.indices, id: \.self) { i in
                            Button {
                                selection = i
                            } label: {
                                Text(verbatim: name(parts[i], index: i)).font(.subheadline.weight(.medium))
                                    .padding(.vertical, 8).padding(.horizontal, 12)
                                    .background(selection == i ? Color.accentColor.opacity(0.16) : .clear, in: Capsule())
                                    .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selection == i ? .isSelected : [])
                        }
                    }
                }
                let selected = parts[min(selection, parts.count - 1)]
                AnswerBlock(node: selected, tree: tree, titled: true).id(selected.id)
            case .accordion:
                ForEach(parts.indices, id: \.self) { i in
                    DisclosureGroup {
                        AnswerBlock(node: parts[i], tree: tree, titled: true).padding(.top, 8)
                    } label: {
                        Text(verbatim: name(parts[i], index: i)).font(.subheadline.weight(.medium))
                    }
                }
            case .row, .grid:
                let compact = parts.allSatisfy { [.metric, .progress, .badge, .icon].contains($0.kind) }
                let minimum: CGFloat = compact ? 145 : 260
                let pair = compact && !size.isAccessibilitySize && parts.count == 2
                let desired = parts.count > 1 && !pair && !size.isAccessibilitySize
                    ? GridItem.Size.adaptive(minimum: minimum) : .flexible()
                let item = GridItem(desired, spacing: 12, alignment: .topLeading)
                LazyVGrid(columns: pair ? [item, item] : [item], alignment: .leading, spacing: 12) {
                    ForEach(parts) { child in AnswerBlock(node: child, tree: tree) }
                }
            default:
                ForEach(parts) { child in AnswerBlock(node: child, tree: tree) }
            }
        }
        .padding(card ? 12 : 0)
        .background(card ? Color.secondary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 14))
    }

    private func name(_ block: Node, index: Int) -> String {
        block.label.isEmpty ? "Section \(index + 1)" : block.label
    }

    @ViewBuilder private var control: some View {
        switch node.kind {
        case .slider:
            if let range = InteractiveAnswer.SliderConfig(original.value) {
                let current = Double(node.value) ?? range.initial
                let displayed = current.formatted(.number.precision(.significantDigits(1...12)))
                HStack {
                    Text(verbatim: node.label).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(verbatim: displayed).monospacedDigit().bold().foregroundStyle(.tint)
                }.accessibilityHidden(true)
                Slider(value: Binding(get: { Double(node.value) ?? range.initial }, set: { new in
                    let rounded = range.minimum + ((new - range.minimum) / range.step).rounded() * range.step
                    value.wrappedValue = InteractiveAnswer.number(min(range.maximum, max(range.minimum, rounded)))
                }), in: range.minimum...range.maximum, step: range.step)
                    .accessibilityLabel(node.label)
                    .accessibilityValue(displayed)
                HStack {
                    Text(InteractiveAnswer.number(range.minimum))
                    Spacer()
                    Text(InteractiveAnswer.number(range.maximum))
                }.font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        case .input:
            title
            TextField(node.label, text: value).textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never).textContentType(nil)
                #endif
        case .checkbox:
            Toggle(isOn: Binding(get: { node.value == "true" }, set: { value.wrappedValue = String($0) })) {
                Text(verbatim: node.label)
            }
        case .options:
            Text(verbatim: node.label).font(.subheadline.weight(.semibold))
            ForEach(node.items.indices, id: \.self) { index in
                let item = node.items[index]
                let selected = node.value == item.value
                Button { value.wrappedValue = item.value } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(.tint).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: item.label).font(.subheadline.weight(.medium))
                            if !item.detail.isEmpty { Text(verbatim: item.detail).font(.footnote).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                        if !item.value.isEmpty && !item.label.contains(item.value) && !item.detail.contains(item.value) {
                            Text(verbatim: item.value).font(.footnote).monospacedDigit()
                        }
                    }
                    .padding(10).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(selected ? Color.accentColor.opacity(0.10) : .secondary.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("answer.option.\(index)")
            }
        case .select:
            Text(verbatim: node.label).font(.subheadline.weight(.semibold))
            Picker(node.label, selection: value) {
                ForEach(node.items.indices, id: \.self) { index in
                    Text(verbatim: node.items[index].label).tag(node.items[index].value)
                }
            }.labelsHidden().pickerStyle(.menu)
            if let selected = node.items.first(where: { $0.value == node.value }), !selected.detail.isEmpty {
                Text(verbatim: selected.detail).font(.footnote).foregroundStyle(.secondary)
            }
        case .date:
            DatePicker(node.label, selection: Binding(get: {
                Self.dateFormatter.date(from: node.value) ?? Date()
            }, set: { value.wrappedValue = Self.dateFormatter.string(from: $0) }), displayedComponents: .date)
            if node.value.isEmpty { Button("Use today") { value.wrappedValue = Self.dateFormatter.string(from: Date()) } }
        default: EmptyView()
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    @ViewBuilder private var content: some View {
        switch node.kind {
        case .heading:
            Text(verbatim: node.label.isEmpty ? node.value : node.label).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            if !node.label.isEmpty && !node.value.isEmpty && node.value != node.label {
                Text(verbatim: node.value).font(.subheadline).foregroundStyle(.secondary)
            }
        case .text, .markdown:
            title
            if !node.value.isEmpty {
                if node.kind == .markdown { Text(Self.markdown(node.value)) }
                else { Text(verbatim: node.value) }
            }
            ForEach(node.items.indices, id: \.self) { i in Text(verbatim: node.items[i].line) }
        case .divider: Divider()
        case .icon:
            Label(node.label, systemImage: Self.icons[node.value.lowercased()] ?? "info.circle").foregroundStyle(.tint)
        case .badge:
            Text(verbatim: [node.label, node.value].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption.bold()).padding(.vertical, 5).padding(.horizontal, 10)
                .background(.tint.opacity(0.12), in: Capsule())
        case .metric, .progress:
            title
            let number = Double(node.value)
            let progress = node.kind == .progress && number?.isFinite == true
            Text(verbatim: node.value + (progress ? "%" : "")).font(.title2.bold()).monospacedDigit()
            if progress, let number { ProgressView(value: min(100, max(0, number)), total: 100) }
        case .line, .pie, .bars:
            AnswerChart(node: node)
            if tree.answer.nodes.contains(where: { $0.kind.control }) && original.items.allSatisfy({ !$0.value.contains("{") }) {
                Text("Fixed chart · These values stay the same when controls change.").font(.caption).foregroundStyle(.secondary)
            }
        case .table: AnswerTable(node: node, search: tree.filter(for: node))
        case .timeline, .diagram, .comparison, .quiz, .checklist:
            AnswerList(node: node, bits: tree.inputs[node.id], change: { tree.change(node.id, $0) })
        case .button, .image, .media, .tasks, .devices, .approvals, .workflows:
            tree.connected(node, original.value == "create_tasks")
        default: EmptyView()
        }
    }

    private static func markdown(_ source: String) -> AttributedString {
        let text = source.replacingOccurrences(of: "\\n", with: "\n")
        guard let parsed = try? AttributedString(markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return .init(text) }
        var result = AttributedString()
        for run in parsed.runs {
            var span = AttributedString(String(parsed[run.range].characters))
            span.inlinePresentationIntent = run.inlinePresentationIntent
            result += span
        }
        return result
    }

    private static let icons = [
        "activity": "waveform.path.ecg", "calendar": "calendar", "check": "checkmark", "clock": "clock",
        "compass": "location.north", "heart": "heart", "info": "info.circle", "location": "mappin",
        "music": "music.note", "star": "star", "sun": "sun.max", "trend": "chart.line.uptrend.xyaxis", "zap": "bolt"
    ]
}
