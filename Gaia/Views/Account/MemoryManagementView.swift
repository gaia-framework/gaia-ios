import GaiaSDK
import SwiftUI
import UIKit

private enum MemorySheet: Identifiable {
    case evidence(LearnedMemory)
    case correct(LearnedMemory)
    case edit(Memory)

    var id: String {
        switch self {
        case .evidence(let item): "source-\(item.id)"
        case .correct(let item): "correct-\(item.id)"
        case .edit(let item): "edit-\(item.id)"
        }
    }
}

private enum PendingMemoryAction: Identifiable {
    case forget(LearnedMemory)
    case delete(Memory)
    case clearAll

    var id: String {
        switch self {
        case .forget(let item): "forget-\(item.id)"
        case .delete(let item): "delete-\(item.id)"
        case .clearAll: "clear"
        }
    }
}

struct MemoryManagementView: View {
    @StateObject private var viewModel: MemoryManagementViewModel
    @State private var sheet: MemorySheet?
    @State private var pendingAction: PendingMemoryAction?
    @FocusState private var searching: Bool
    @State private var expanded = false
    @State private var hasLoaded = false

    init(services: ServiceBundle) {
        self.init(memoryService: services.memoryService, projects: services.projectsService)
    }

    init(memoryService: MemoryService, projects: ProjectsClient? = nil) {
        _viewModel = StateObject(wrappedValue: MemoryManagementViewModel(memoryService: memoryService, projects: projects))
    }

    var body: some View {
        Form {
            if !searching {
                preferences
                if let error = viewModel.learningError {
                    Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
                }
                learnedSection
            }
            savedSection
        }
        .formStyle(.grouped)
        .gaiaReadableListContent()
        .navigationTitle("Memory")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .task {
            guard !hasLoaded else { return }
            hasLoaded = true
            await viewModel.refresh()
        }
        .task(id: viewModel.searchText) {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await viewModel.applySearch()
        }
        .refreshable { await viewModel.refresh() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if searching {
                    Button("Done") { searching = false }
                } else {
                    Button("Refresh memories", systemImage: "arrow.clockwise") {
                        Task { await viewModel.refresh() }
                    }
                    .disabled(viewModel.learningBusy || viewModel.isLoading || viewModel.isMutating)
                }
            }
        }
        .sheet(item: $sheet) { selection in
            switch selection {
            case .evidence(let item):
                MemoryEvidenceView(item: item)
            case .correct(let item):
                MemoryCorrectionView(item: item, model: viewModel)
            case .edit(let memory):
                MemoryEditSheet(
                    memory: memory,
                    isSaving: viewModel.busyMemoryId == memory.id,
                    errorMessage: viewModel.editErrorMessage,
                    onCancel: { viewModel.clearMutationError(); sheet = nil },
                    onSave: { content in
                        if await viewModel.updateMemory(memory, content: content) { sheet = nil }
                    }
                )
                .interactiveDismissDisabled(viewModel.isMutating)
            }
        }
        .alert(item: $pendingAction) { action in
            switch action {
            case .forget(let item):
                return Alert(
                    title: Text("Forget this learned memory?"),
                    message: Text(item.quote),
                    primaryButton: .destructive(Text("Forget")) { Task { await viewModel.forgetLearned(item.id) } },
                    secondaryButton: .cancel()
                )
            case .delete(let memory):
                return Alert(
                    title: Text("Delete saved memory?"),
                    message: Text("This permanently removes the saved memory and its search index."),
                    primaryButton: .destructive(Text("Delete")) { Task { await viewModel.deleteMemory(memory) } },
                    secondaryButton: .cancel()
                )
            case .clearAll:
                return Alert(
                    title: Text("Clear all saved memories?"),
                    message: Text("This permanently deletes all \(viewModel.allTotal) saved memories, including any outside this search."),
                    primaryButton: .destructive(Text("Clear All")) { Task { await viewModel.clearAllMemories() } },
                    secondaryButton: .cancel()
                )
            }
        }
        .alert("Memory update failed", isPresented: Binding(
            get: { sheet == nil && viewModel.mutationErrorMessage != nil },
            set: { if !$0 { viewModel.clearMutationError() } }
        )) {
            Button("OK") { viewModel.clearMutationError() }
        } message: { Text(viewModel.mutationErrorMessage ?? "") }
    }

    private var preferences: some View {
        Section("Chat preferences") {
            if let fresh = viewModel.freshDefault {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle("Start new chats Fresh by default", isOn: Binding(
                        get: { fresh }, set: { value in Task { await viewModel.updateChatDefault(value) } }
                    ))
                    Text("Fresh chats stay in history but don’t use or add memories. Existing chats keep their setting.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            if let preference = viewModel.learningPreference {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle("Learn from future conversations", isOn: Binding(
                        get: { preference.enabled }, set: { value in Task { await viewModel.updateLearning(value) } }
                    ))
                    .disabled(!preference.available && !preference.enabled)
                    Text(preference.available
                         ? "GAIA can learn from what you type or say in regular chats."
                         : "Learning is unavailable on this server.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            if viewModel.learningBusy && viewModel.learningPreference == nil {
                ProgressView("Loading preferences…")
            }
        }
        .disabled(viewModel.learningBusy)
    }

    @ViewBuilder private var learnedSection: some View {
        if let preference = viewModel.learningPreference, preference.enabled && preference.available {
            Section {
                Picker(selection: $viewModel.organizeProject) {
                    Text("Personal").tag(nil as String?)
                    ForEach(viewModel.projects) { project in Text(project.name).tag(Optional(project.id)) }
                } label: {
                    Label("Scope", systemImage: "folder")
                }
                .pickerStyle(.menu)
                .accessibilityLabel("Memory scope")
                .accessibilityIdentifier("organizeScope")
                Button {
                    Task { await viewModel.organize() }
                } label: {
                    HStack {
                        Label("Organize now", systemImage: "sparkles")
                        Spacer()
                        if viewModel.organizing { ProgressView() }
                    }
                }
                if let receipt = viewModel.organizeReceipt {
                    Label(receipt, systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isStaticText)
                }
            } header: {
                Text("Learned memories")
            } footer: {
                Text("Prioritize pending memories from personal chats or a single project.")
            }
            .disabled(viewModel.learningBusy)
        }
        if viewModel.hasLoadedLearning {
            Section {
                DisclosureGroup(isExpanded: $expanded) {
                    if viewModel.learned.isEmpty {
                        Text("No learned memories yet.").foregroundStyle(.secondary)
                    }
                    ForEach(viewModel.learned) { item in
                        learnedRow(item)
                    }
                    if viewModel.learnedCursor != nil {
                        Button("Load older learned memories") { Task { await viewModel.loadOlderLearning() } }
                            .disabled(viewModel.learningBusy)
                    }
                } label: {
                    Label("Review learned memories", systemImage: "brain.head.profile")
                        .badge(viewModel.learnedCursor == nil ? viewModel.learned.count : 0)
                }
            }
        }
    }

    private func learnedRow(_ item: LearnedMemory) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Button { sheet = .evidence(item) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(item.displayKind, systemImage: item.symbol)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                        if item.pinned { Image(systemName: "pin.fill").accessibilityLabel("Pinned") }
                    }
                    Text(item.quote).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    Text(item.summary).font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows evidence and source details")
            Menu {
                Button("View evidence", systemImage: "text.quote") { sheet = .evidence(item) }
                if item.supersededAt == nil {
                    Button(item.pinned ? "Unpin" : "Pin", systemImage: item.pinned ? "pin.slash" : "pin") {
                        Task { await viewModel.changeLearned(item.id, pinned: !item.pinned) }
                    }
                    Button("Correct", systemImage: "pencil") {
                        viewModel.clearMutationError()
                        sheet = .correct(item)
                    }
                    if item.kind == "prospective" && item.state == "open" {
                        Button("Complete", systemImage: "checkmark.circle") {
                            Task { await viewModel.changeLearned(item.id, state: "completed") }
                        }
                    }
                }
                Divider()
                Button("Forget", systemImage: "trash", role: .destructive) { pendingAction = .forget(item) }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Actions for \(item.quote)")
            .accessibilityIdentifier("memory.learned.actions")
            .disabled(viewModel.learningBusy)
        }
        .padding(.vertical, 6)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    private var savedSection: some View {
        Section {
            if viewModel.allTotal > 0 || !viewModel.searchText.isEmpty {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search saved memories", text: $viewModel.searchText)
                        .focused($searching)
                        .submitLabel(.search)
                        .onSubmit { searching = false }
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !viewModel.searchText.isEmpty {
                        Button("Clear search", systemImage: "xmark.circle.fill") { viewModel.searchText = "" }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }

            }
            if let error = viewModel.pageErrorMessage {
                Text(error).foregroundStyle(.secondary)
                Button("Try again") { Task { await viewModel.loadFirstPage() } }
            } else if viewModel.isLoading {
                ProgressView("Loading saved memories…")
            } else if viewModel.memories.isEmpty {
                Text(viewModel.trimmedSearchText.isEmpty ? "No saved memories yet." : "No matching saved memories.")
                    .foregroundStyle(.secondary)
            }
            ForEach(viewModel.memories) { memory in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(memory.content).textSelection(.enabled)
                        Text("Updated \(MemoryDateFormatter.display(memory.updatedAt))")
                            .font(.footnote).foregroundStyle(.secondary)
                        if memory.createdAt != memory.updatedAt {
                            Text("Created \(MemoryDateFormatter.display(memory.createdAt))")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    Menu {
                        Button("Edit", systemImage: "pencil") { viewModel.clearMutationError(); sheet = .edit(memory) }
                        Button("Delete", systemImage: "trash", role: .destructive) { pendingAction = .delete(memory) }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Actions for \(memory.content)")
                }
                .padding(.vertical, 4)
            }
            if viewModel.nextCursor != nil {
                Button("Load more saved memories") { Task { await viewModel.loadMore() } }
                    .disabled(viewModel.isLoadingMore)
            }
            if !searching && viewModel.allTotal > 1 && viewModel.trimmedSearchText.isEmpty {
                Button("Clear all saved memories", role: .destructive) { pendingAction = .clearAll }
            }
        } header: {
            Text(viewModel.allTotal > 0 ? "Saved memories (\(viewModel.allTotal))" : "Saved memories")
        } footer: {
            Text("Things you explicitly asked GAIA to remember.")
        }
        .disabled(viewModel.isMutating)
    }
}

private extension LearnedMemory {
    var displayKind: String {
        switch kind {
        case "procedural": "How-to"
        case "semantic": "Fact"
        case "episodic": "Event"
        case "prospective": "Plan"
        case "user_model": "About you"
        default: kind.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    var symbol: String {
        switch kind {
        case "procedural": "list.number"
        case "semantic": "book"
        case "episodic": "calendar"
        case "prospective": "checklist"
        case "user_model": "person"
        default: "brain.head.profile"
        }
    }

    var summary: String {
        [supersededAt != nil ? "Earlier version" : nil,
         basis == "owner_correction" ? "Your correction" : nil,
         state.replacingOccurrences(of: "_", with: " ").capitalized,
         Date(timeIntervalSince1970: Double(observedAt) / 1000).formatted(date: .abbreviated, time: .omitted)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private struct MemoryEvidenceView: View {
    let item: LearnedMemory
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(item.quote)
                    Text(item.summary).font(.footnote).foregroundStyle(.secondary)
                } header: { Label(item.displayKind, systemImage: item.symbol) }
                if !item.verification.isEmpty {
                    Section("Verification") { Text(item.verification) }
                }
                if let support = item.support, !support.isEmpty {
                    Section("Evidence") {
                        ForEach(Array(support.enumerated()), id: \.offset) { _, entry in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(entry.role.capitalized).font(.subheadline.weight(.semibold))
                                Text(entry.quote)
                                if let at = entry.observedAt {
                                    Text(Date(timeIntervalSince1970: Double(at) / 1000), style: .date)
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                if entry.conversationId != item.conversationId {
                                    Text(entry.conversationId).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if !item.actions.isEmpty {
                    Section("Related actions") {
                        ForEach(Array(item.actions.enumerated()), id: \.offset) { _, action in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(action.kind.replacingOccurrences(of: "_", with: " ").capitalized)
                                Text([action.status, action.deliveryStatus, action.deliveryReceipt?.at,
                                      action.executionReceipt?.status, action.executionReceipt?.at]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("Source") {
                    DisclosureGroup("Conversation ID") {
                        Text(item.conversationId).font(.footnote.monospaced())
                    }
                }
            }
            .textSelection(.enabled)
            .gaiaReadableListContent()
            .navigationTitle("Memory details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

private struct MemoryCorrectionView: View {
    let item: LearnedMemory
    @ObservedObject var model: MemoryManagementViewModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var text: String

    init(item: LearnedMemory, model: MemoryManagementViewModel) {
        self.item = item
        self.model = model
        _text = State(initialValue: item.quote)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text).focused($focused).frame(minHeight: 140)
                        .accessibilityLabel("Corrected memory").disabled(model.learningBusy)
                } footer: {
                    Text("\(text.count)/1200").foregroundStyle(text.count > 1200 ? Color.red : .secondary)
                }
                if let error = model.mutationErrorMessage { Text(error).foregroundStyle(.red) }
            }
            .onAppear { focused = true }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Correct memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(model.learningBusy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    Button("Save") {
                        Task {
                            if await model.changeLearned(item.id, content: value) { dismiss() }
                        }
                    }
                    .disabled(model.learningBusy || value.isEmpty || value == item.quote || text.count > 1200)
                }
            }
        }
        .interactiveDismissDisabled(model.learningBusy)
        .onDisappear { model.clearMutationError() }
    }
}

private struct MemoryEditSheet: View {
    let memory: Memory
    let isSaving: Bool
    let errorMessage: String?
    let onCancel: () -> Void
    let onSave: (String) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var isEditorFocused: Bool

    init(
        memory: Memory,
        isSaving: Bool,
        errorMessage: String?,
        onCancel: @escaping () -> Void,
        onSave: @escaping (String) async -> Void
    ) {
        self.memory = memory
        self.isSaving = isSaving
        self.errorMessage = errorMessage
        self.onCancel = onCancel
        self.onSave = onSave
        _text = State(initialValue: memory.content)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                KeyboardDismissTapView {
                    clearFocus()
                }

                Form {
                    if let errorMessage {
                        Section {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Section {
                        TextEditor(text: $text)
                            .frame(minHeight: 150)
                            .focused($isEditorFocused)
                            .disabled(isSaving)
                            .onChange(of: text) { _, newValue in
                                if newValue.count > MemoryManagementViewModel.maxMemoryLength {
                                    text = String(newValue.prefix(MemoryManagementViewModel.maxMemoryLength))
                                }
                            }

                        HStack {
                            Text("\(text.count)/\(MemoryManagementViewModel.maxMemoryLength)")
                                .foregroundStyle(text.count > MemoryManagementViewModel.maxMemoryLength ? .red : Color.gaiaMutedText)
                            Spacer()
                            Text("Updated \(MemoryDateFormatter.display(memory.updatedAt))")
                                .foregroundStyle(Color.gaiaMutedText)
                        }
                        .font(.caption)
                    } header: {
                        Text("Memory")
                    } footer: {
                        Text("GAIA uses memories as durable facts and preferences across conversations.")
                    }
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("Edit Memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        clearFocus()
                        onCancel()
                        dismiss()
                    }
                    .disabled(isSaving)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        clearFocus()
                        Task {
                            await onSave(text)
                        }
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Save")
                        }
                    }
                    .disabled(isSaving || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        clearFocus()
                    }
                }
            }
        }
    }

    private func clearFocus() {
        isEditorFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

private struct KeyboardDismissTapView: UIViewRepresentable {
    let onTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        let recognizer = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = context.coordinator
        view.addGestureRecognizer(recognizer)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onTap = onTap
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onTap: () -> Void

        init(onTap: @escaping () -> Void) {
            self.onTap = onTap
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            onTap()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UIControl || current is UITextView || current is UITextField {
                    return false
                }
                view = current.superview
            }
            return true
        }
    }
}

private enum MemoryDateFormatter {
    private static let displayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static let iso8601WithFractionalSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func display(_ value: String?) -> String {
        guard let value,
              let date = iso8601WithFractionalSeconds.date(from: value) ?? iso8601.date(from: value) else {
            return "Unknown"
        }
        return displayFormatter.string(from: date)
    }
}
