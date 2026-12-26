import GaiaSDK
import SwiftUI

extension CodeReasoning {
    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .level("xhigh"): return "Extra high"
        case .level("none"): return "None"
        case .level("max"): return "Maximum"
        case .level(let level): return level.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

/// Keep unsent choices with their own model. Catalog changes take effect before the next submission.
public struct CodeReasoningPreferences: Sendable {
    private var choices: [String: CodeReasoning] = [:]

    public init() {}

    mutating func select(_ value: CodeReasoning, for model: String) {
        choices[model] = value
    }

    func selection(for model: String, in catalog: CodeCapabilities, previous: CodeSession?) -> CodeReasoning {
        let stored = previous?.model == model ? previous?.reasoningEffort.map(CodeReasoning.level) : nil
        let choice = choices[model] ?? stored ?? .automatic
        return catalog.supports(choice, for: model) ? choice : .automatic
    }

    public func parameter(for model: String, in catalog: CodeCapabilities?, previous: CodeSession?) -> CodeReasoning? {
        guard let catalog, catalog.reasoningEfforts != nil else { return nil }
        let value = selection(for: model, in: catalog, previous: previous)
        if value == .automatic && (previous?.model != model || previous?.reasoningEffort == nil) {
            return nil
        }
        return value
    }
}

/// A single popover keeps the available effort choices in sync as the model changes.
public struct CodeModelPicker: View {
    @Binding private var model: String
    @Binding private var choices: CodeReasoningPreferences
    private let models: [String]
    private let catalog: CodeCapabilities?
    private let previous: CodeSession?
    private let compact: Bool
    private let identifier: String
    private let nameForModel: (String) -> String
    private let onPresent: () -> Void
    @State private var presented = false
    @State private var query = ""
    @FocusState private var searching: Bool

    public init(model: Binding<String>, models: [String], choices: Binding<CodeReasoningPreferences>,
                catalog: CodeCapabilities?, previous: CodeSession?, identifier: String, compact: Bool = false,
                nameForModel: @escaping (String) -> String = { $0 }, onPresent: @escaping () -> Void = {}) {
        _model = model
        _choices = choices
        self.models = models
        self.catalog = catalog
        self.previous = previous
        self.identifier = identifier
        self.compact = compact
        self.nameForModel = nameForModel
        self.onPresent = onPresent
    }

    private var levels: [String] { catalog?.reasoningLevels(for: model) ?? [] }

    private var selected: CodeReasoning {
        guard let catalog else { return .automatic }
        return choices.selection(for: model, in: catalog, previous: previous)
    }

    private var summary: String {
        let name = model.isEmpty ? "Choose a model" : model
        return levels.isEmpty ? name : "\(name) · \(selected.title)"
    }

    public var body: some View {
        if models.count > 1 || !levels.isEmpty || (model.isEmpty && !models.isEmpty) {
            Button {
                onPresent()
                query = ""
                presented = true
            } label: {
                if compact {
                    ViewThatFits(in: .horizontal) {
                        pickerLabel(showEffort: true).fixedSize()
                        pickerLabel(showEffort: false)
                    }
                    .font(.subheadline.weight(.medium))
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .frame(minHeight: activityHitHeight)
                    .contentShape(Rectangle())
                } else {
                    HStack {
                        Text("Model").foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        pickerLabel(showEffort: true)
                    }
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Model and reasoning")
            .accessibilityValue(summary)
            .accessibilityIdentifier(identifier)
            .help(summary)
            .popover(isPresented: $presented) { picker }
        } else if !model.isEmpty {
            if compact {
                Text(verbatim: nameForModel(model)).lineLimit(1).truncationMode(.middle)
                    .font(.callout).foregroundStyle(.secondary).help(model)
            } else {
                LabeledContent("Model", value: model)
            }
        }
    }

    private func pickerLabel(showEffort: Bool) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: model.isEmpty ? "Choose a model" : nameForModel(model))
                .lineLimit(1).truncationMode(.middle)
            if showEffort && !levels.isEmpty {
                Text("·").foregroundStyle(.secondary)
                Text(verbatim: selected.title).lineLimit(1).layoutPriority(1)
            }
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.semibold))
        }
    }

    private var filteredModels: [String] {
        var names = models
        if let previous, !models.contains(previous.model), model == previous.model {
            names.insert(previous.model, at: 0)
        }
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return names }
        return names.filter { name in
            let title = nameForModel(name)
            return terms.allSatisfy { term in
                name.localizedStandardContains(term) || (title != name && title.localizedStandardContains(term))
            }
        }
    }

    private var picker: some View {
        NavigationStack {
            List {
                let matches = filteredModels
                let searchingModels = query.contains { !$0.isWhitespace }
                if models.count > 6 && !searchingModels { effortSection }
                Section("Model") {
                    if models.isEmpty {
                        Text(verbatim: model)
                    } else if matches.isEmpty {
                        Text("No matching models").foregroundStyle(.secondary)
                        Button("Clear search") { query = "" }
                    } else {
                        ForEach(matches, id: \.self) { name in
                            row(nameForModel(name), selected: model == name) {
                                model = name
                                searching = false
                                query = ""
                            }
                        }
                    }
                }
                if models.count <= 6 && !searchingModels { effortSection }
            }
            .scrollDismissesKeyboard(.interactively)
            #if os(iOS)
            .listStyle(.insetGrouped)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle("Model settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { presented = false }
                        .accessibilityIdentifier("code.model.done")
                }
            }
            .safeAreaInset(edge: .top) {
                if models.count > 1 {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search models", text: $query)
                            .accessibilityIdentifier("code.model.search")
                            .focused($searching)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                        if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .frame(width: activityHitHeight, height: activityHitHeight)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Clear search")
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                    }
                    .textFieldStyle(.plain)
                    .padding(.leading, 12)
                    .frame(minHeight: activityHitHeight)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 11))
                    .padding(.horizontal)
                    .padding(.vertical, 5)
                }
            }
        }
        #if os(macOS)
        .frame(width: 374, height: 456)
        #else
        .frame(idealWidth: 380, idealHeight: 610)
        .presentationDetents([.fraction(0.86), .large])
        #endif
    }

    @ViewBuilder
    private var effortSection: some View {
        if !levels.isEmpty {
            Section("Reasoning") {
                effortRow(.automatic)
                ForEach(levels, id: \.self) { effortRow(.level($0)) }
            }
            .accessibilityIdentifier("code.effort")
        }
    }

    private func effortRow(_ effort: CodeReasoning) -> some View {
        row(effort.title, selected: selected == effort) {
            choices.select(effort, for: model)
        }
    }

    private func row(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(verbatim: text)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold)).foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: activityHitHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
