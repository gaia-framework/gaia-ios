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
    @State private var modelTitles = CodeModelTitles()
    private let nameForModel: ((String) -> String)?
    private let onPresent: () -> Void
    @State private var presented = false
    @State private var query = ""
    #if os(iOS)
    @State private var searchSession = 0
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif

    public init(model: Binding<String>, models: [String], choices: Binding<CodeReasoningPreferences>,
                catalog: CodeCapabilities?, previous: CodeSession?, identifier: String, compact: Bool = false,
                allowsKeepingCurrent: Bool = false, nameForModel: ((String) -> String)? = nil,
                onPresent: @escaping () -> Void = { /* The host can clear editor focus before showing model choices. */ }) {
        _model = model
        _choices = choices
        // A follow-up can omit its model override. A handoff must select an
        // allowed destination model even when its previous one is unavailable.
        if allowsKeepingCurrent, let current = previous?.model, !current.isEmpty, !models.contains(current) {
            self.models = [current] + models
        } else {
            self.models = models
        }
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

    private func title(_ id: String) -> String {
        guard !id.isEmpty else { return "Choose a model" }
        return nameForModel?(id) ?? modelTitles.titles(for: models)[id] ?? CodeModelName.menuTitle(id, choices: models)
    }

    private var displaySummary: String {
        levels.isEmpty ? title(model) : "\(title(model)) · \(selected.title)"
    }

    public var body: some View {
        // Keep a way back to the remaining model if a catalog refresh removed
        // the draft's override. Keep the popover mounted until Done.
        if presented || models.count > 1 || !levels.isEmpty || (!models.isEmpty && !models.contains(model)) {
            let control = Button {
                onPresent()
                query = ""
                presented = true
            } label: {
                HStack(spacing: 4) {
                    selectionLabel
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .frame(minWidth: activityHitHeight, minHeight: activityHitHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Model and reasoning")
            .accessibilityValue(Text(verbatim: summary))
            .accessibilityIdentifier(identifier)
            .help(summary)
            #if os(iOS)
            // The full-width form row leaves very little room for an
            // anchored popover in the middle of a landscape iPad.
            if compact {
                control.popover(isPresented: $presented) { picker }
            } else {
                control.sheet(isPresented: $presented) { picker }
            }
            #else
            control.popover(isPresented: $presented) { picker }
            #endif
        } else if !model.isEmpty {
            Group {
                if compact {
                    Text(verbatim: title(model))
                        .lineLimit(1).truncationMode(.middle)
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    LabeledContent("Model", value: title(model))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Model")
            .accessibilityValue(Text(verbatim: model))
            .help(model)
        }
    }

    @ViewBuilder private var selectionLabel: some View {
        if compact {
            ViewThatFits(in: .horizontal) {
                Text(verbatim: displaySummary).lineLimit(1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title(model)).truncationMode(.middle)
                    if !levels.isEmpty {
                        Text(verbatim: selected.title).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
            }
            .font(.subheadline.weight(.medium))
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text("Model").foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Text(verbatim: displaySummary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Model").foregroundStyle(.primary)
                    Text(verbatim: displaySummary).multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var filteredModels: [String] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard models.count > 1, !terms.isEmpty else { return models }
        return models.filter { name in
            let display = title(name)
            let formats = supportedMedia(name)
            return terms.allSatisfy { term in
                name.localizedStandardContains(term) || (display != name && display.localizedStandardContains(term))
                    || formats?.localizedStandardContains(term) == true
            }
        }
    }

    private func supportedMedia(_ name: String) -> String? {
        guard let catalog, catalog.offersMedia else { return nil }
        let kinds = catalog.attachmentKinds(for: name)
        if kinds.isEmpty { return "Text only" }
        return CodeAttachment.Kind.allCases.filter(kinds.contains)
            .map { $0 == .image ? "Images" : $0.rawValue.capitalized }
            .joined(separator: " · ")
    }

    private var picker: some View {
        CodeSettingsPopover(title: "Model settings", identifier: "code.model.done", presented: $presented) {
            #if os(iOS)
            // Use the width of a landscape phone so the reasoning choices
            // don't disappear below the search field and model list.
            if height == .compact && !typeSize.isAccessibilitySize && !levels.isEmpty {
                HStack(spacing: 0) {
                    modelList(split: true)
                    List { effortSection }.listStyle(.insetGrouped)
                }
            } else {
                modelList(split: false)
            }
            #else
            modelList(split: false)
            #endif
        }
        #if os(macOS)
        .frame(width: 374, height: 456)
        #else
        .frame(idealWidth: 380, idealHeight: 610)
        .presentationDetents([.fraction(0.86), .large])
        #endif
    }

    private func modelList(split: Bool) -> some View {
        List {
            let matches = filteredModels
            let searchingModels = models.count > 1 && query.contains { !$0.isWhitespace }
            if !split && models.count > 6 && !searchingModels { effortSection }
            Section("Model") {
                if models.isEmpty {
                    Text(verbatim: title(model))
                } else if matches.isEmpty {
                    Text("No matching models").foregroundStyle(.secondary)
                    Button("Clear search") { query = "" }
                } else {
                    ForEach(matches, id: \.self) { name in
                        row(title(name), selected: model == name, subtitle: supportedMedia(name)) {
                            if model != name { model = name }
                            query = ""
                            #if os(iOS)
                            // Retire the popover's first responder, including
                            // when reselecting the current model after a search.
                            searchSession += 1
                            #endif
                        }
                        .help(name)
                    }
                }
            }
            if !split && models.count <= 6 && !searchingModels { effortSection }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        #else
        .listStyle(.inset)
        #endif
        .safeAreaInset(edge: .top) {
            if models.count > 1 {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search models", text: $query)
                        .accessibilityIdentifier("code.model.search")
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .id(searchSession)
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

    private func row(_ text: String, selected: Bool, subtitle: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: text).foregroundStyle(.primary)
                    if let subtitle {
                        Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .padding(.vertical, subtitle == nil ? 0 : 5)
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
        #if os(iOS)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        #endif
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// AppKit popovers can drop navigation toolbar items. Keep the completion
/// action above the scrolling list even when the user filters a long catalog.
struct CodeSettingsPopover<Content: View>: View {
    let title: LocalizedStringKey
    let identifier: String
    @Binding var presented: Bool
    @ViewBuilder let content: Content

    private var done: some View {
        Button("Done") { presented = false }
            .accessibilityIdentifier(identifier)
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                done.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            content
        }
        .controlSize(.regular)
        #else
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { done }
                }
        }
        #endif
    }
}
