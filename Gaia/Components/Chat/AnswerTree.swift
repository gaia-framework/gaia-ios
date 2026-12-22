import SwiftUI

/// Session-only presentation state. Switching tabs or display modes can dismantle
/// subviews. Nothing in this store is serialized or sent to a model.
final class AnswerPresentation {
    private var states = [String: AnswerVisualState]()

    private var reminders = [String: AnswerReminderState]()

    func reminder(for id: String) -> AnswerReminderState {
        if let reminder = reminders[id] { return reminder }
        let reminder = AnswerReminderState()
        reminders[id] = reminder
        return reminder
    }

    func state(for id: String) -> AnswerVisualState {
        if let state = states[id] { return state }
        let state = AnswerVisualState()
        states[id] = state
        return state
    }
}

struct AnswerTree {
    let presentation: AnswerPresentation

    func visualState(for id: String) -> AnswerVisualState { presentation.state(for: id) }

    let answer: InteractiveAnswer
    let inputs: [String: String]
    let change: (String, String) -> Void
    let connected: (InteractiveAnswer.Node, Bool) -> AnyView
    let nodes: [InteractiveAnswer.Node]

    init(answer: InteractiveAnswer, inputs: [String: String], change: @escaping (String, String) -> Void,
         presentation: AnswerPresentation = .init(), connected: @escaping (InteractiveAnswer.Node, Bool) -> AnyView) {
        self.presentation = presentation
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

extension InteractiveAnswer.Item {
    var additionalValue: String? {
        guard !value.isEmpty, !label.localizedCaseInsensitiveContains(value),
              !detail.localizedCaseInsensitiveContains(value) else { return nil }
        return value
    }

    var choiceName: String { [label, additionalValue].compactMap { $0 }.joined(separator: " · ") }
}

extension AnswerTree {
    // Literal model estimates are common even alongside a working slider.
    // Do not attempt to infer or repair a financial formula on the client.
    var hasFixedEstimates: Bool {
        answer.nodes.contains { [.slider, .options, .select].contains($0.kind) } &&
            answer.nodes.contains { node in
                node.kind == .metric && !node.value.contains("{") &&
                    Double(node.value.trimmingCharacters(in: CharacterSet(charactersIn: "= "))) != nil
            }
    }

    struct TextSection: Identifiable {
        let id: String
        let title: String
        let lines: [String]
    }

    /// Render the same resolved values as the controls. Never dump internal
    /// action names, indices, formula definitions or unrevealed quiz answers.
    var textSections: [TextSection] {
        nodes.compactMap { node in
            let title = node.kind.container && node.label == answer.title ? "" : node.label
            let lines = textLines(for: node).filter { !$0.isEmpty && $0 != title }
            guard !title.isEmpty || !lines.isEmpty else { return nil }
            return TextSection(id: node.id, title: title, lines: lines)
        }
    }

    private func textLines(for node: InteractiveAnswer.Node) -> [String] {
        switch node.kind {
        case .options, .select:
            guard let original = answer.nodes.first(where: { $0.id == node.id }),
                  let i = original.items.indices.first(where: { original.choice(at: $0) == (inputs[node.id] ?? original.initialChoice) })
            else { return [] }
            let choice = node.items[i]
            return ["Selected · " + choice.choiceName, choice.detail]
        case .checkbox: return [node.value == "true" ? "Checked" : "Unchecked"]
        case .checklist:
            let checks = Array(inputs[node.id] ?? "")
            let done = checks.filter { $0 == "1" }.count
            return ["\(done) of \(node.items.count) done"] + node.items.enumerated().map { i, item in
                let checked = checks.indices.contains(i) && checks[i] == "1"
                let description = [item.label, item.detail].filter { !$0.isEmpty }.joined(separator: " · ")
                return (checked ? "Done · " : "To do · ") + description
            }
        case .quiz:
            return node.items.map { "• " + $0.label }
        case .table:
            let table = AnswerTableData(node: node)
            let state = visualState(for: node.id)
            let rows = table.visible(query: filter(for: node) ?? state.filter, sort: state.sort, descending: state.descending)
            guard !rows.isEmpty else { return ["No matching rows"] }
            let summary = rows.count < table.rows.count ? ["Showing \(rows.count) of \(table.rows.count) rows"] : []
            return summary + rows.map { table.accessibilityText(for: $0) }
        case .progress:
            return [Double(node.value)?.isFinite == true ? node.value + "%" : node.value]
        case .tasks, .devices, .approvals, .media, .image, .workflows, .button:
            return ["Open the interactive view to review this action."]
        case .icon, .divider: return []
        default:
            let hideValue = node.kind.container && Int(node.value) != nil
            return (hideValue ? [] : [node.value]) + node.items.map { "• " + $0.line }
        }
    }
}

/// A compact date control keeps its intrinsic width. Give its label a separate
/// line when sharing a row would squeeze it down to individual characters.
struct AnswerDatePicker: View {
    let label: String
    @Binding var selection: Date
    let displayedComponents: DatePickerComponents

    var body: some View {
        ViewThatFits(in: .horizontal) {
            DatePicker(label, selection: $selection, displayedComponents: displayedComponents)
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: label).font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
                DatePicker(label, selection: $selection, displayedComponents: displayedComponents)
                    .labelsHidden()
            }
        }.datePickerStyle(.compact)
    }
}

struct AnswerBlock: View {
    typealias Node = InteractiveAnswer.Node
    let node: Node
    let tree: AnswerTree
    var titled = false
    @Environment(\.dynamicTypeSize) private var size
    private var state: AnswerVisualState { tree.visualState(for: node.id) }
    private var choice: Binding<String> {
        Binding(get: { tree.inputs[node.id] ?? original.initialChoice }, set: { tree.change(node.id, $0) })
    }

    private var controlLabel: String {
        if !node.label.isEmpty { return node.label }
        switch node.kind {
        case .slider: return "Amount"
        case .checkbox: return "Include"
        case .date: return "Date"
        case .input: return "Enter text"
        default: return "Choose an option"
        }
    }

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
                if parts.count <= 2 && !size.isAccessibilitySize {
                    HStack(spacing: 6) {
                        ForEach(parts.indices, id: \.self) { i in
                            let selected = state.tab == i
                            Button { state.tab = i } label: {
                                Text(verbatim: name(parts[i], index: i))
                                    .font(.subheadline.weight(selected ? .semibold : .medium))
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(selected ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.07),
                                                in: RoundedRectangle(cornerRadius: 12))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                } else {
                    Menu {
                        Picker("Section", selection: Binding(get: { state.tab }, set: { state.tab = $0 })) {
                            ForEach(parts.indices, id: \.self) { i in Text(verbatim: name(parts[i], index: i)).tag(i) }
                        }
                    } label: {
                        let index = min(state.tab, parts.count - 1)
                        HStack {
                            Text(verbatim: name(parts[index], index: index)).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
                        }.frame(minHeight: 44)
                    }.accessibilityHint("Choose a section")
                }
                let selected = parts[min(state.tab, parts.count - 1)]
                AnswerBlock(node: selected, tree: tree, titled: true).id(selected.id)
            case .accordion:
                ForEach(parts.indices, id: \.self) { i in
                    DisclosureGroup(isExpanded: Binding(get: { state.open.contains(i) }, set: { expanded in
                        if expanded { state.open.insert(i) } else { state.open.remove(i) }
                    })) {
                        AnswerBlock(node: parts[i], tree: tree, titled: true).padding(.top, 8)
                    } label: {
                        Text(verbatim: name(parts[i], index: i)).font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }
                }
            case .row, .grid:
                let compact = parts.allSatisfy { [.metric, .progress, .badge, .icon].contains($0.kind) }
                let minimum: CGFloat = compact ? 145 : 260
                let desired = parts.count > 1 && !size.isAccessibilitySize
                    ? GridItem.Size.adaptive(minimum: minimum) : .flexible()
                let metrics = parts.allSatisfy { $0.kind == .metric }
                let item = GridItem(desired, spacing: 12, alignment: metrics ? .bottomLeading : .topLeading)
                LazyVGrid(columns: [item], alignment: .leading, spacing: 12) {
                    ForEach(parts) { child in AnswerBlock(node: child, tree: tree) }
                }
                .padding(metrics ? 10 : 0)
                .background(metrics ? Color.secondary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 12))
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
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text(verbatim: controlLabel).font(.subheadline.weight(.semibold)).fixedSize()
                        Spacer(minLength: 8)
                        Text(verbatim: displayed).monospacedDigit().bold().fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: controlLabel).font(.subheadline.weight(.semibold))
                        Text(verbatim: displayed).monospacedDigit().bold()
                    }
                }.accessibilityHidden(true)
                Slider(value: Binding(get: { Double(node.value) ?? range.initial }, set: { new in
                    let rounded = range.minimum + ((new - range.minimum) / range.step).rounded() * range.step
                    value.wrappedValue = InteractiveAnswer.number(min(range.maximum, max(range.minimum, rounded)))
                }), in: range.minimum...range.maximum, step: range.step)
                    .accessibilityLabel(controlLabel)
                    .accessibilityValue(displayed)
                HStack {
                    Text(InteractiveAnswer.number(range.minimum))
                    Spacer()
                    Text(InteractiveAnswer.number(range.maximum))
                }.font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        case .input:
            title
            TextField(controlLabel, text: value).textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never).textContentType(nil)
                #endif
        case .checkbox:
            Toggle(isOn: Binding(get: { node.value == "true" }, set: { value.wrappedValue = String($0) })) {
                Text(verbatim: controlLabel)
            }
        case .options:
            Text(verbatim: controlLabel).font(.subheadline.weight(.semibold))
            ForEach(node.items.indices, id: \.self) { index in
                let item = node.items[index]
                let selected = choice.wrappedValue == original.choice(at: index)
                Button { choice.wrappedValue = original.choice(at: index) } label: {
                    HStack(alignment: .top) {
                        Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(.tint).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: item.label).font(.subheadline.weight(selected ? .semibold : .medium))
                            if !item.detail.isEmpty { Text(verbatim: item.detail).font(.footnote).foregroundStyle(.secondary) }
                            if let extra = item.additionalValue, size.isAccessibilitySize || extra.count > 10 {
                                Text(verbatim: extra).font(.subheadline.weight(.medium)).monospacedDigit()
                            }
                        }
                        Spacer(minLength: 0)
                        if let extra = item.additionalValue, !size.isAccessibilitySize && extra.count <= 10 {
                            Text(verbatim: extra).font(.subheadline.weight(.medium)).monospacedDigit()
                        }
                    }
                    .padding(10).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(selected ? Color.accentColor.opacity(0.10) : .secondary.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("answer.option.\(index)")
            }
        case .select:
            Text(verbatim: controlLabel).font(.subheadline.weight(.semibold))
            Picker(controlLabel, selection: choice) {
                ForEach(node.items.indices, id: \.self) { index in
                    Text(verbatim: node.items[index].choiceName).tag(original.choice(at: index))
                }
            }.labelsHidden().pickerStyle(.menu).frame(minHeight: 44)
            if let index = node.items.indices.first(where: { original.choice(at: $0) == choice.wrappedValue }),
               !node.items[index].detail.isEmpty {
                Text(verbatim: node.items[index].detail).font(.footnote).foregroundStyle(.secondary)
            }
        case .date:
            AnswerDatePicker(label: controlLabel, selection: Binding(get: {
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
            let number = Double(node.value)
            let progress = node.kind == .progress && number?.isFinite == true
            VStack(alignment: .leading, spacing: 4) {
                if !node.label.isEmpty && !titled {
                    Text(verbatim: node.label).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
                Text(verbatim: node.value + (progress ? "%" : "")).font(.title2.bold()).monospacedDigit()
                if progress, let number {
                    ProgressView(value: min(100, max(0, number)), total: 100).accessibilityHidden(true)
                }
            }.accessibilityElement(children: .combine)
        case .line, .pie, .bars:
            AnswerChart(node: node, state: state)
            if tree.answer.nodes.contains(where: { $0.kind.control }) && original.items.allSatisfy({ !$0.value.contains("{") }) {
                Text("Fixed chart · These values stay the same when controls change.").font(.caption).foregroundStyle(.secondary)
            }
        case .table: AnswerTable(node: node, search: tree.filter(for: node), state: state)
        case .timeline, .diagram, .comparison, .quiz, .checklist:
            AnswerList(node: node, bits: tree.inputs[node.id], change: { tree.change(node.id, $0) }, state: state)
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
