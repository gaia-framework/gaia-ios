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
    private let onPresent: () -> Void
    @State private var presented = false
    @State private var query = ""

    public init(model: Binding<String>, models: [String], choices: Binding<CodeReasoningPreferences>,
                catalog: CodeCapabilities?, previous: CodeSession?, identifier: String, compact: Bool = false,
                onPresent: @escaping () -> Void = {}) {
        _model = model
        _choices = choices
        self.models = models
        self.catalog = catalog
        self.previous = previous
        self.identifier = identifier
        self.compact = compact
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
                HStack(spacing: 6) {
                    if compact {
                        Image(systemName: "cpu")
                    } else {
                        Text("Model").foregroundStyle(.primary)
                        Spacer(minLength: 8)
                    }
                    Text(verbatim: model.isEmpty ? "Choose a model" : model)
                        .lineLimit(1).truncationMode(.middle)
                    if !levels.isEmpty {
                        Text("·").foregroundStyle(.secondary)
                        Text(verbatim: selected.title).lineLimit(1).layoutPriority(1)
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .frame(minHeight: compact ? 36 : 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Model and reasoning")
            .accessibilityValue(summary)
            .accessibilityIdentifier(identifier)
            .help(summary)
            .popover(isPresented: $presented) { picker }
        } else if !model.isEmpty {
            LabeledContent("Model", value: model)
        }
    }

    private var picker: some View {
        NavigationStack {
            List {
                if models.count > 6 { effortSection }
                Section("Model") {
                    if models.isEmpty {
                        Text(verbatim: model)
                    } else {
                        if let previous, !models.contains(previous.model), model == previous.model {
                            row(previous.model, selected: true) {}
                        }
                        ForEach(models.filter { query.isEmpty || $0.localizedStandardContains(query) }, id: \.self) { name in
                            row(name, selected: model == name) { model = name }
                        }
                    }
                }
                if models.count <= 6 { effortSection }
            }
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
                if models.count > 6 {
                    TextField("Filter models", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .padding(.horizontal)
                        .padding(.vertical, 6)
                }
            }
        }
        #if os(macOS)
        .frame(width: 374, height: 376)
        #else
        .frame(idealWidth: 380, idealHeight: 530)
        .presentationDetents([.fraction(0.76), .large])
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
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
