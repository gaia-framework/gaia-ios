import GaiaSDK
import SwiftUI

struct PromptsView: View {
    private struct PromptEditorContext: Identifiable {
        let id = UUID()
        let prompt: Prompt?
    }

    private struct PromptChatLaunch: Identifiable, Hashable {
        let id = UUID()
        let instructions: String
    }

    private struct PromptPreviewContext: Identifiable {
        let prompt: Prompt

        var id: String { prompt.id }
    }

    let services: ServiceBundle

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var viewModel: PromptsViewModel
    @State private var searchText = ""
    @State private var editorContext: PromptEditorContext?
    @State private var promptPendingDeletion: Prompt?
    @State private var promptForVariableFill: Prompt?
    @State private var promptPreviewContext: PromptPreviewContext?
    @State private var pendingChatLaunch: PromptChatLaunch?
    @State private var alertMessage: String?
    @State private var hasLoadedPrompts = false

    init(services: ServiceBundle) {
        self.services = services
        _viewModel = StateObject(wrappedValue: PromptsViewModel(services: services))
    }

    private var filteredPrompts: [Prompt] {
        guard !searchText.isEmpty else {
            return viewModel.prompts
        }

        return viewModel.prompts.filter { prompt in
            prompt.name.localizedCaseInsensitiveContains(searchText)
                || (prompt.description?.localizedCaseInsensitiveContains(searchText) == true)
                || PromptTemplateParser.extractVariables(from: PromptTemplateParser.reconstruct(prompt.content))
                    .contains(where: { $0.localizedCaseInsensitiveContains(searchText) })
        }
    }

    private var totalVariableCount: Int {
        viewModel.prompts.reduce(into: 0) { partialResult, prompt in
            partialResult += Set(prompt.content.compactMap(\.variableName)).count
        }
    }

    private var promptsUsingVariablesCount: Int {
        viewModel.prompts.filter { !$0.content.compactMap(\.variableName).isEmpty }.count
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                promptSummaryHeader

                if viewModel.isLoading && viewModel.prompts.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else if filteredPrompts.isEmpty {
                    ContentUnavailableView(
                        searchText.isEmpty ? "No Prompts Yet" : "No Matching Prompts",
                        systemImage: "text.badge.plus",
                        description: Text(
                            searchText.isEmpty
                                ? "Create reusable instructions with input variables, then start chats from them."
                                : "Try a different search term or create a new prompt."
                        )
                    )
                    .frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    ForEach(filteredPrompts) { prompt in
                        PromptCard(
                            prompt: prompt,
                            onOpen: {
                                promptPreviewContext = PromptPreviewContext(prompt: prompt)
                            },
                            onEdit: {
                                editorContext = PromptEditorContext(prompt: prompt)
                            },
                            onStartChat: {
                                promptForVariableFill = prompt
                            },
                            onDelete: {
                                promptPendingDeletion = prompt
                            }
                        )
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
            .gaiaReadableContent(maxWidth: 820)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Prompts")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .gaiaLibrary(horizontalSizeClass: horizontalSizeClass), prompt: "Search prompts or variables")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editorContext = PromptEditorContext(prompt: nil)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Create prompt")
            }
        }
        .task {
            guard !hasLoadedPrompts else { return }
            hasLoadedPrompts = true
            await viewModel.fetchPrompts()
        }
        .refreshable {
            await viewModel.fetchPrompts()
        }
        .sheet(item: $editorContext) { context in
            PromptEditorView(prompt: context.prompt) { submission in
                try await savePrompt(submission, editingPrompt: context.prompt)
            }
        }
        .sheet(item: $promptForVariableFill) { prompt in
            PromptVariableFillView(prompt: prompt) { values in
                let instructions = PromptTemplateParser.fill(prompt.content, values: values)
                pendingChatLaunch = PromptChatLaunch(instructions: instructions)
                promptForVariableFill = nil
            }
        }
        .sheet(item: $promptPreviewContext) { context in
            PromptDetailView(
                prompt: context.prompt,
                onEdit: {
                    promptPreviewContext = nil
                    editorContext = PromptEditorContext(prompt: context.prompt)
                },
                onStartChat: {
                    promptPreviewContext = nil
                    promptForVariableFill = context.prompt
                }
            )
        }
        .navigationDestination(item: $pendingChatLaunch) { launch in
            ChatView(
                viewModel: ChatViewModel(services: services, id: nil),
                services: services,
                draftInstructions: launch.instructions
            )
        }
        .alert("Delete Prompt", isPresented: deleteAlertBinding) {
            Button("Delete", role: .destructive) {
                guard let prompt = promptPendingDeletion else {
                    return
                }

                Task {
                    do {
                        try await viewModel.deletePrompt(id: prompt.id)
                        promptPendingDeletion = nil
                    } catch {
                        alertMessage = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                promptPendingDeletion = nil
            }
        } message: {
            Text("Are you sure you want to delete \(promptPendingDeletion?.name ?? "this prompt")?")
        }
        .alert("Prompts", isPresented: errorAlertBinding) {
            Button("OK", role: .cancel) {
                alertMessage = nil
                viewModel.errorMessage = nil
            }
        } message: {
            Text(alertMessage ?? viewModel.errorMessage ?? "An unknown prompts error occurred.")
        }
    }

    private var promptSummaryHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            let headerLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
            headerLayout {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Reusable prompt library")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.primary)

                    Text("Save structured prompts, fill inputs fast, and launch a chat with the final instructions already applied.")
                        .font(.subheadline)
                        .foregroundStyle(Color.gaiaMutedText)
                }

                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }

                Button("Create") {
                    editorContext = PromptEditorContext(prompt: nil)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .fixedSize(horizontal: true, vertical: false)
            }

            let metricsLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(spacing: 12))
            metricsLayout {
                promptMetric(title: "Saved", value: "\(viewModel.prompts.count)", tint: .primary, systemImage: "square.stack.3d.up.fill")
                promptMetric(title: "Inputs", value: "\(totalVariableCount)", tint: .secondary, systemImage: "slider.horizontal.below.rectangle")
            }

            if viewModel.prompts.isEmpty == false {
                Text("\(promptsUsingVariablesCount) \(promptsUsingVariablesCount == 1 ? "prompt uses" : "prompts use") reusable variables")
                    .font(.caption)
                    .foregroundStyle(Color.gaiaMutedText)
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.gaiaSurfacePrimary, Color.gaiaSurfaceSecondary],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(Color.gaiaSurfaceBorder.opacity(0.9), lineWidth: 1)
        }
        .shadow(color: Color.gaiaShadow.opacity(0.04), radius: 10, x: 0, y: 6)
    }

    private func promptMetric(title: String, value: String, tint: Color, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.bold))
                .foregroundStyle(tint)

            Text(value)
                .font(.headline.weight(.semibold))
                .foregroundStyle(.primary)

            Text(title)
                .font(.caption)
                .foregroundStyle(Color.gaiaMutedText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.gaiaIconPlate)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.gaiaSurfaceBorder.opacity(0.65), lineWidth: 1)
        }
    }

    private func savePrompt(_ submission: PromptEditorSubmission, editingPrompt: Prompt?) async throws {
        if let editingPrompt {
            _ = try await viewModel.updatePrompt(
                id: editingPrompt.id,
                name: submission.name,
                description: submission.description,
                content: submission.content
            )
        } else {
            _ = try await viewModel.createPrompt(
                name: submission.name,
                description: submission.description,
                content: submission.content
            )
        }
    }

    private var deleteAlertBinding: Binding<Bool> {
        Binding(
            get: { promptPendingDeletion != nil },
            set: { isPresented in
                if !isPresented {
                    promptPendingDeletion = nil
                }
            }
        )
    }

    private var errorAlertBinding: Binding<Bool> {
        Binding(
            get: { alertMessage != nil || viewModel.errorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    alertMessage = nil
                    viewModel.errorMessage = nil
                }
            }
        )
    }
}

private struct PromptCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let prompt: Prompt
    let onOpen: () -> Void
    let onEdit: () -> Void
    let onStartChat: () -> Void
    let onDelete: () -> Void

    private var previewText: String {
        PromptTemplateParser.reconstruct(prompt.content)
    }

    private var variables: [String] {
        Array(Set(prompt.content.compactMap(\.variableName))).sorted()
    }

    private var variableCountLabel: String {
        "\(variables.count) \(variables.count == 1 ? "input" : "inputs")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(prompt.name)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)

                    HStack(spacing: 8) {
                        if !variables.isEmpty {
                            PromptMetaBadge(
                                title: variableCountLabel,
                                systemImage: "slider.horizontal.below.rectangle",
                                tint: .primary
                            )
                        }
                    }
                }

                Spacer(minLength: 0)

                Button(action: onOpen) {
                    Image(systemName: "arrow.up.right")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Color.gaiaMutedText)
                        .frame(width: 34, height: 34)
                        .background(
                            Circle()
                                .fill(Color.gaiaIconPlate)
                        )
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View prompt: \(prompt.name)")
            }

            if let description = prompt.description, !description.isEmpty {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(Color.gaiaMutedText)
                    .multilineTextAlignment(.leading)
            }

            Text(previewText)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .lineLimit(4)
                .lineSpacing(3)
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)

            if !variables.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(variables, id: \.self) { variable in
                            PromptVariableBadge(title: variable, tint: .primary)
                        }
                    }
                }
            }

            let actionsLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 10))
                : AnyLayout(HStackLayout(spacing: 10))
            actionsLayout {
                actionButton(title: "Edit", systemImage: "pencil", tint: .primary, action: onEdit)
                actionButton(title: "Chat", systemImage: "message.fill", tint: .primary, action: onStartChat)
                actionButton(title: "Delete", systemImage: "trash", tint: .red, action: onDelete)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.gaiaSurfacePrimary, Color.gaiaSurfaceSecondary],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Color.gaiaSurfaceBorder.opacity(0.9), lineWidth: 1)
        }
        .shadow(color: Color.gaiaShadow.opacity(0.08), radius: 12, x: 0, y: 10)
    }

    private func actionButton(title: String, systemImage: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.gaiaIconPlate)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.gaiaSurfaceBorder.opacity(0.7), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
    }
}

private struct PromptDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    let prompt: Prompt
    let onEdit: () -> Void
    let onStartChat: () -> Void

    @State private var isShowingFullPrompt = false

    private var templateText: String {
        PromptTemplateParser.reconstruct(prompt.content)
    }

    private var variables: [String] {
        Array(Set(prompt.content.compactMap(\.variableName))).sorted()
    }

    private func detailMetaBadge(title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemFill))
            )
    }

    private func detailVariableChip(_ value: String) -> some View {
        Text(value)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemFill))
            )
    }

    private var promptActions: some View {
        (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))) {
            Button("Close") {
                dismiss()
            }
            .buttonStyle(.bordered)

            Button("Edit") {
                dismiss()
                onEdit()
            }
            .buttonStyle(.bordered)

            Button("Chat") {
                dismiss()
                onStartChat()
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(prompt.name)
                            .font(.title2.weight(.bold))

                        if let description = prompt.description, !description.isEmpty {
                            Text(description)
                                .font(.subheadline)
                                .foregroundStyle(Color.gaiaMutedText)
                        }

                        HStack(spacing: 8) {
                            detailMetaBadge(
                                title: "\(variables.count) \(variables.count == 1 ? "input" : "inputs")",
                                systemImage: "slider.horizontal.below.rectangle"
                            )
                        }
                    }
                    .promptDetailCardStyle(cornerRadius: 26)

                    if !variables.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Variables")
                                .font(.headline.weight(.semibold))

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 180 : 90), spacing: 8)], alignment: .leading, spacing: 8) {
                                ForEach(variables, id: \.self) { variable in
                                    detailVariableChip(variable)
                                }
                            }
                        }
                        .promptDetailCardStyle(cornerRadius: 24)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Inputs")
                                .font(.headline.weight(.semibold))

                            Text("No variables")
                                .foregroundStyle(Color.gaiaMutedText)
                        }
                        .promptDetailCardStyle(cornerRadius: 24)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout())) {
                            Text("Prompt")
                                .font(.headline.weight(.semibold))
                            if !typeSize.isAccessibilitySize { Spacer() }
                            Button("Open Full") {
                                isShowingFullPrompt = true
                            }
                        }

                        Text(templateText)
                            .font(.body.monospaced())
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .background(
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 1)
                            }
                            .textSelection(.enabled)
                    }
                    .promptDetailCardStyle(cornerRadius: 24)
                    if typeSize.isAccessibilitySize { promptActions }
                }
                .padding(20)
                .gaiaReadableContent()
            }
            .accessibilityIdentifier("prompt.detail.scroll")
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Prompt")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                if !typeSize.isAccessibilitySize { promptActions }
            }
        }
        .sheet(isPresented: $isShowingFullPrompt) {
            PromptTemplateFullscreenEditor(title: prompt.name, text: .constant(templateText), isReadOnly: true)
        }
    }
}

private extension View {
    func promptDetailCardStyle(cornerRadius: CGFloat) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 1)
            }
    }
}

private struct PromptVariableFillView: View {
    @Environment(\.dismiss) private var dismiss

    let prompt: Prompt
    let onSubmit: ([String: String]) -> Void

    @State private var values: [String: String]

    init(prompt: Prompt, onSubmit: @escaping ([String: String]) -> Void) {
        self.prompt = prompt
        self.onSubmit = onSubmit
        let variables = prompt.content.compactMap(\.variableName)
        self._values = State(initialValue: Dictionary(uniqueKeysWithValues: variables.map { ($0, "") }))
    }

    private var variables: [String] {
        Array(Set(prompt.content.compactMap(\.variableName))).sorted()
    }

    private var canSubmit: Bool {
        variables.allSatisfy { !(values[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    }

    private func variableFillBadge(_ title: String) -> some View {
        Label(title, systemImage: "slider.horizontal.below.rectangle")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemFill))
            )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Fill the prompt inputs below. The rendered prompt becomes the instructions for the new chat.")
                            .font(.subheadline)
                            .foregroundStyle(Color.gaiaMutedText)

                        Text(PromptTemplateParser.reconstruct(prompt.content))
                            .font(.footnote.monospaced())
                            .foregroundStyle(.primary)
                            .lineLimit(4)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 1)
                            }
                    }
                    .promptDetailCardStyle(cornerRadius: 24)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Variables")
                            .font(.headline.weight(.semibold))

                        ForEach(variables, id: \.self) { variable in
                            VStack(alignment: .leading, spacing: 10) {
                                variableFillBadge(variable)

                                TextField(variable, text: Binding(
                                    get: { values[variable] ?? "" },
                                    set: { values[variable] = $0 }
                                ), axis: .vertical)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .background(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(Color(uiColor: .secondarySystemGroupedBackground))
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 1)
                                }
                            }
                        }
                    }
                    .promptDetailCardStyle(cornerRadius: 24)
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(prompt.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Start Chat") {
                        onSubmit(values)
                    }
                    .disabled(!canSubmit)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct PromptEditorSubmission {
    let name: String
    let description: String
    let content: [PromptContentPiece]
}

private struct PromptEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let prompt: Prompt?
    let onSave: (PromptEditorSubmission) async throws -> Void

    @State private var name: String
    @State private var description: String
    @State private var template: String
    @State private var renamingVariable: String?
    @State private var renamedVariableValue = ""
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var isShowingExpandedEditor = false

    init(prompt: Prompt?, onSave: @escaping (PromptEditorSubmission) async throws -> Void) {
        self.prompt = prompt
        self.onSave = onSave
        _name = State(initialValue: prompt?.name ?? "")
        _description = State(initialValue: prompt?.description ?? "")
        _template = State(initialValue: prompt.map { PromptTemplateParser.reconstruct($0.content) } ?? "")
    }

    private var variables: [String] {
        PromptTemplateParser.extractVariables(from: template)
    }

    private var helperText: String {
        if variables.isEmpty {
            return "Use {{variable_name}} to create inputs people fill before starting a chat."
        }

        return "Detected \(variables.count) reusable \(variables.count == 1 ? "input" : "inputs"). Tap one to rename it everywhere in the template."
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    TextField("Name", text: $name)
                    TextField("Description", text: $description, axis: .vertical)
                        .lineLimit(2...4)

                }

                Section("Prompt Template") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(helperText)
                            .font(.subheadline)
                            .foregroundStyle(Color.gaiaMutedText)

                        TextEditor(text: $template)
                            .font(.body.monospaced())
                            .frame(minHeight: 220)
                            .scrollContentBackground(.hidden)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 10)
                            .gaiaComposerGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                        HStack {
                            Button("Expand") {
                                isShowingExpandedEditor = true
                            }
                            .buttonStyle(.borderless)

                            Spacer()

                            Text("\(template.count) chars")
                                .font(.caption)
                                .foregroundStyle(Color.gaiaMutedText)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Variables") {
                    if variables.isEmpty {
                        Text("No variables detected.")
                            .foregroundStyle(Color.gaiaMutedText)
                    } else {
                        FlowChipsView(values: variables) { variable in
                            renamingVariable = variable
                            renamedVariableValue = variable
                        }
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(prompt == nil ? "Create Prompt" : "Edit Prompt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(prompt == nil ? "Create" : "Save") {
                            handleSave()
                        }
                    }
                }
            }
            .alert("Prompt", isPresented: errorAlertBinding) {
                Button("OK", role: .cancel) {
                    errorMessage = nil
                }
            } message: {
                Text(errorMessage ?? "An unknown prompt error occurred.")
            }
            .sheet(isPresented: $isShowingExpandedEditor) {
                PromptTemplateFullscreenEditor(title: prompt?.name ?? "Prompt Template", text: $template, isReadOnly: false)
            }
            .sheet(isPresented: renamingSheetBinding) {
                if let variable = renamingVariable {
                    PromptVariableRenameView(variable: variable, value: $renamedVariableValue) { newValue in
                        template = PromptTemplateParser.renameVariable(variable, to: newValue, in: template)
                        renamingVariable = nil
                    }
                }
            }
        }
    }

    private func handleSave() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            errorMessage = "Name is required."
            return
        }

        if PromptTemplateParser.hasEmptyVariables(in: template) {
            errorMessage = "Variables must have a name. Fix any empty {{}} placeholders."
            return
        }

        let parsedContent = PromptTemplateParser.parseTemplate(template)
        if parsedContent.count == 1, case .text(let text) = parsedContent[0], text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorMessage = "Prompt content is required."
            return
        }

        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await onSave(
                    PromptEditorSubmission(
                        name: trimmedName,
                        description: description.trimmingCharacters(in: .whitespacesAndNewlines),
                        content: parsedContent
                    )
                )
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private var errorAlertBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    errorMessage = nil
                }
            }
        )
    }

    private var renamingSheetBinding: Binding<Bool> {
        Binding(
            get: { renamingVariable != nil },
            set: { isPresented in
                if !isPresented {
                    renamingVariable = nil
                }
            }
        )
    }
}

private struct PromptVariableRenameView: View {
    @Environment(\.dismiss) private var dismiss

    let variable: String
    @Binding var value: String
    let onSave: (String) -> Void

    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Variable name", text: $value)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Text("Use lowercase letters, numbers, and underscores only.")
                        .font(.caption)
                        .foregroundStyle(Color.gaiaMutedText)
                }
            }
            .navigationTitle("Rename Variable")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard PromptTemplateParser.isValidVariableName(trimmed) else {
                            errorMessage = "Variable names must use lowercase letters, numbers, and underscores only."
                            return
                        }

                        onSave(trimmed)
                    }
                }
            }
            .alert("Variable", isPresented: errorBinding) {
                Button("OK", role: .cancel) {
                    errorMessage = nil
                }
            } message: {
                Text(errorMessage ?? "Invalid variable name.")
            }
        }
        .presentationDetents([.fraction(0.32)])
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    errorMessage = nil
                }
            }
        )
    }
}

private struct PromptTemplateFullscreenEditor: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    @Binding var text: String
    let isReadOnly: Bool

    var body: some View {
        NavigationStack {
            VStack {
                TextEditor(text: $text)
                    .font(.body.monospaced())
                    .padding(16)
                    .disabled(isReadOnly)
            }
            .background(Color(uiColor: .systemBackground))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(isReadOnly ? "Close" : "Done") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

private struct FlowChipsView: View {
    let values: [String]
    var onTap: ((String) -> Void)? = nil

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(values, id: \.self) { value in
                Button {
                    onTap?(value)
                } label: {
                    PromptVariableBadge(
                        title: value,
                        tint: .primary,
                        systemImage: onTap == nil ? nil : "pencil"
                    )
                }
                .buttonStyle(.plain)
                .disabled(onTap == nil)
            }
        }
    }
}

private struct PromptMetaBadge: View {
    let title: String
    let systemImage: String
    let tint: Color

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.gaiaIconPlate)
            )
            .overlay {
                Capsule(style: .continuous)
                    .stroke(Color.gaiaSurfaceBorder.opacity(0.78), lineWidth: 1)
            }
    }
}

private struct PromptVariableBadge: View {
    let title: String
    let tint: Color
    let systemImage: String?

    init(title: String, tint: Color, systemImage: String? = "slider.horizontal.below.rectangle") {
        self.title = title
        self.tint = tint
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.bold))
            }

            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Capsule(style: .continuous)
                .fill(Color.gaiaIconPlate)
        )
        .overlay {
            Capsule(style: .continuous)
                .stroke(Color.gaiaSurfaceBorder.opacity(0.78), lineWidth: 1)
        }
    }
}

private extension View {
    func promptPanelStyle(cornerRadius: CGFloat) -> some View {
        padding(18)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.gaiaSurfacePrimary, Color.gaiaSurfaceSecondary],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.gaiaSurfaceBorder.opacity(0.9), lineWidth: 1)
            }
    }
}
