import GaiaSDK
import SwiftUI

struct MemoryManagementView: View {
    @StateObject private var viewModel: MemoryManagementViewModel
    @State private var isVisible = false
    @Environment(\.dynamicTypeSize) private var typeSize

    init(services: ServiceBundle) {
        self.init(memoryService: services.memoryService, projects: services.projectsService)
    }

    init(memoryService: MemoryService, projects: ProjectsClient? = nil) {
        _viewModel = StateObject(wrappedValue: MemoryManagementViewModel(memoryService: memoryService, projects: projects))
    }

    var body: some View {
        Form {
            collections
            preferences
            if let error = viewModel.learningError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    Button("Try again") { Task { await viewModel.refresh() } }
                        .disabled(viewModel.learningBusy)
                }
            }
            if let preference = viewModel.learningPreference, preference.enabled && preference.available {
                organization
            }
        }
        .formStyle(.grouped)
        .gaiaReadableListContent(maxWidth: 720)
        .navigationTitle("Memory")
        .gaiaLibraryTitleDisplayMode()
        .task { await viewModel.loadIfNeeded() }
        .refreshable { await viewModel.refresh() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                MemoryRefreshButton(model: viewModel)
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
        .memoryError(viewModel, presented: isVisible)
    }

    @ViewBuilder private var preferences: some View {
        if viewModel.freshDefault != nil || viewModel.learningPreference != nil {
            Section("Chat preferences") {
                if let fresh = viewModel.freshDefault {
                    preference("Start new chats Fresh by default",
                               description: "Fresh chats stay in history but don’t use or add memories. Existing chats keep their setting.",
                               value: fresh, update: viewModel.updateChatDefault)
                }
                if let learning = viewModel.learningPreference {
                    preference("Learn from future conversations",
                               description: learning.available
                                   ? "GAIA can learn from what you type or say in regular chats."
                                   : "Learning is unavailable on this server.",
                               value: learning.enabled, update: viewModel.updateLearning)
                        .disabled(!learning.available && !learning.enabled)
                }
            }
            .disabled(viewModel.learningBusy)
        } else if viewModel.learningBusy {
            ProgressView("Loading preferences…")
        }
    }

    private func preference(_ title: String, description: String, value: Bool,
                            update: @escaping (Bool) async -> Void) -> some View {
        Toggle(isOn: Binding(get: { value }, set: { newValue in Task { await update(newValue) } })) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(description).font(.footnote).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
        }
        .accessibilityLabel(title)
        .accessibilityHint(description)
    }

    private var collections: some View {
        Section("Your memories") {
            NavigationLink {
                LearnedMemoriesView(viewModel: viewModel)
            } label: {
                collection("Learned memories", icon: "brain.head.profile",
                           detail: "What GAIA learned from your chats.",
                           count: viewModel.learnedCursor == nil ? viewModel.learned.count : nil,
                           loaded: viewModel.hasLoadedLearning, failed: viewModel.learnedError != nil)
            }
            .accessibilityLabel("Review learned memories")
            .accessibilityHint("Review evidence, pin or correct memories learned from chats")
            NavigationLink {
                SavedMemoriesView(viewModel: viewModel)
            } label: {
                collection("Saved memories", icon: "bookmark",
                           detail: "Things you asked GAIA to remember.",
                           count: viewModel.allTotal, loaded: viewModel.hasLoadedSaved,
                           failed: viewModel.pageErrorMessage != nil)
            }
            .accessibilityLabel("Saved memories")
            .accessibilityHint("Search, edit or delete memories you asked GAIA to save")
        }
    }

    private func collection(_ title: String, icon: String, detail: String, count: Int?,
                            loaded: Bool, failed: Bool) -> some View {
        let number = loaded && !failed ? count : nil
        return HStack(alignment: .center, spacing: 12) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: icon)
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .fixedSize(horizontal: false, vertical: true)
                Text(failed ? "Couldn’t refresh. Open to try again." : detail)
                    .font(.footnote)
                    .foregroundStyle(Color.primary.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5)
        .badge(number ?? 0)
        .accessibilityValue(failed ? "Couldn’t refresh" : number?.formatted() ?? "")
    }

    private var organization: some View {
        Section {
            Menu {
                Picker("Memory scope", selection: $viewModel.organizeProject) {
                    Text("Personal").tag(nil as String?)
                    ForEach(viewModel.projects) { project in Text(project.name).tag(Optional(project.id)) }
                }
            } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        Text(viewModel.organizeScope).fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.tint)
                } label: {
                    Label("Scope", systemImage: "folder")
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Memory scope")
            .accessibilityValue(viewModel.organizeScope)
            .accessibilityIdentifier("organizeScope")
            Button {
                Task { await viewModel.organize() }
            } label: {
                HStack {
                    Label(viewModel.organizing ? "Organizing…" : "Organize now", systemImage: "sparkles")
                    Spacer()
                    if viewModel.organizing { ProgressView() }
                }
            }
            .accessibilityHint("Prioritize pending memories for \(viewModel.organizeScope)")
            if let receipt = viewModel.organizeReceipt {
                Label {
                    Text(receipt).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
        } header: {
            Text("Organize learned memories")
        } footer: {
            Text("Prioritize pending memories from personal chats or one project.")
        }
        .disabled(viewModel.learningBusy)
    }
}

private struct MemoryRefreshButton: View {
    @ObservedObject var model: MemoryManagementViewModel

    var body: some View {
        Button("Refresh memories", systemImage: "arrow.clockwise") {
            Task { await model.refresh() }
        }
        .keyboardShortcut("r", modifiers: .command)
        .help("Refresh memories")
        .disabled(model.learningBusy || model.isLoading || model.isMutating)
    }
}

private extension SearchFieldPlacement {
    static func memory(_ sizeClass: UserInterfaceSizeClass?) -> SearchFieldPlacement {
        sizeClass == .compact ? .navigationBarDrawer(displayMode: .always) : .toolbar
    }
}

private extension View {
    func memoryError(_ model: MemoryManagementViewModel, presented: Bool) -> some View {
        alert("Memory update failed", isPresented: Binding(
            get: { presented && model.mutationErrorMessage != nil },
            set: { if !$0 { model.clearMutationError() } }
        )) {
            Button("OK") { model.clearMutationError() }
        } message: { Text(model.mutationErrorMessage ?? "") }
    }
}

private enum LearnedSheet: Identifiable {
    case evidence(LearnedMemory)
    case correct(LearnedMemory)

    var id: String {
        switch self {
        case .evidence(let item): "source-\(item.id)"
        case .correct(let item): "correct-\(item.id)"
        }
    }
}

private struct LearnedMemoriesView: View {
    @ObservedObject var viewModel: MemoryManagementViewModel
    @State private var sheet: LearnedSheet?
    @State private var forgetting: LearnedMemory?
    @State private var query = ""
    @State private var pinnedOnly = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var matches: [LearnedMemory] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return viewModel.learned.filter { item in
            guard !pinnedOnly || item.pinned else { return false }
            return text.isEmpty || item.quote.localizedCaseInsensitiveContains(text)
                || item.displayKind.localizedCaseInsensitiveContains(text)
                || item.state.localizedCaseInsensitiveContains(text)
                || projectName(for: item)?.localizedCaseInsensitiveContains(text) == true
        }
    }

    private func projectName(for item: LearnedMemory) -> String? {
        guard let id = item.projectId else { return nil }
        return viewModel.projects.first { $0.id == id }?.name
    }

    var body: some View {
        let results = matches
        List {
            if let error = viewModel.learnedError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                    Button("Try again") { Task { await viewModel.refresh() } }
                        .disabled(viewModel.learningBusy || viewModel.isLoading)
                }
            }
            if !viewModel.hasLoadedLearning && viewModel.learnedError == nil {
                ProgressView("Loading learned memories…")
            } else if results.isEmpty {
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && viewModel.hasLoadedLearning {
                    ContentUnavailableView.search(text: query)
                } else if pinnedOnly && viewModel.hasLoadedLearning {
                    GaiaListEmptyState(title: "No pinned memories", icon: "pin",
                                       description: "Use a memory’s actions menu to pin it.")
                } else if viewModel.learnedError == nil {
                    GaiaListEmptyState(title: "No learned memories yet", icon: "brain.head.profile",
                                       description: "Memories GAIA learns from regular chats appear here.")
                }
            } else {
                Section {
                    ForEach(results) { learnedRow($0) }
                } header: {
                    if pinnedOnly { Label("Pinned", systemImage: "pin.fill") }
                }
            }
            if viewModel.learnedCursor != nil {
                Section {
                    Button {
                        Task { await viewModel.loadOlderLearning() }
                    } label: {
                        if viewModel.loadingOlder { ProgressView("Loading older memories…") }
                        else { Text("Load older learned memories") }
                    }
                    .disabled(viewModel.learningBusy)
                } footer: {
                    Text("Search and filters include only the memories you’ve loaded.")
                }
            }
        }
        .gaiaReadableListContent(maxWidth: 720)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Learned memories")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .memory(sizeClass),
                    prompt: viewModel.learnedCursor == nil ? "Search memories" : "Search loaded items")
        .toolbar {
            if ProcessInfo.processInfo.isiOSAppOnMac {
                ToolbarItem(placement: .primaryAction) { MemoryRefreshButton(model: viewModel) }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    pinnedOnly.toggle()
                } label: {
                    Label(pinnedOnly ? "Show all memories" : "Show pinned memories",
                          systemImage: pinnedOnly ? "pin.fill" : "pin")
                }
                .help(pinnedOnly ? "Show all memories" : "Show pinned memories")
            }
        }
        .refreshable { await viewModel.refresh() }
        .sheet(item: $sheet) { selection in
            switch selection {
            case .evidence(let item): MemoryEvidenceView(item: item, projectName: projectName(for: item))
            case .correct(let item): MemoryEditor(target: .learned(item), model: viewModel)
            }
        }
        .alert(item: $forgetting) { item in
            Alert(title: Text("Forget this learned memory?"), message: Text(item.quote),
                  primaryButton: .destructive(Text("Forget")) { Task { await viewModel.forgetLearned(item.id) } },
                  secondaryButton: .cancel())
        }
        .memoryError(viewModel, presented: sheet == nil)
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
                    if let name = projectName(for: item) {
                        Label(name, systemImage: "folder").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("View evidence and source details")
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
                Button("Forget", systemImage: "trash", role: .destructive) { forgetting = item }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
            }
            .help("Memory actions")
            .accessibilityLabel("Actions for \(item.quote)")
            .accessibilityIdentifier("memory.learned.actions")
            .disabled(viewModel.learningBusy)
        }
        .padding(.vertical, 6)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

}

private struct SavedMemoriesView: View {
    @ObservedObject var viewModel: MemoryManagementViewModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var editing: Memory?
    @State private var deleting: Memory?
    @State private var clearing = false
    @State private var searching = false

    var body: some View {
        List {
            if viewModel.searchPending || (!viewModel.hasLoadedSaved && viewModel.pageErrorMessage == nil) ||
                (viewModel.isLoading && !viewModel.hasSavedResults) {
                ProgressView("Loading saved memories…")
            } else {
                if let error = viewModel.pageErrorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                        Button("Try again") { Task { await viewModel.loadFirstPage() } }
                            .disabled(viewModel.isLoading)
                    }
                } else if !viewModel.hasSavedResults {
                    if viewModel.trimmedSearchText.isEmpty {
                        GaiaListEmptyState(title: "No saved memories yet", icon: "bookmark",
                                           description: "Ask GAIA to remember something in a regular chat.")
                    } else {
                        ContentUnavailableView.search(text: viewModel.trimmedSearchText)
                    }
                }
                if viewModel.hasSavedResults {
                    Section {
                        ForEach(viewModel.memories) { memory in
                            savedRow(memory)
                        }
                        if viewModel.hasMoreSaved {
                            Button {
                                Task { await viewModel.loadMore() }
                            } label: {
                                if viewModel.isLoadingMore { ProgressView("Loading more…") }
                                else { Text("Load more saved memories") }
                            }
                            .disabled(viewModel.isLoadingMore || viewModel.isLoading)
                        }
                    } header: {
                        Text(viewModel.trimmedSearchText.isEmpty
                             ? "Saved (\(viewModel.total))" : "Matches (\(viewModel.total))")
                    }
                }
                if !searching && viewModel.canClearSaved {
                    Section {
                        Button("Clear all saved memories", role: .destructive) { clearing = true }
                    } footer: {
                        Text("Learned memories are kept separately.")
                    }
                }
            }
        }
        .gaiaReadableListContent(maxWidth: 720)
        .disabled(viewModel.isMutating)
        .navigationTitle("Saved memories")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $viewModel.searchText, isPresented: $searching,
                    placement: .memory(sizeClass), prompt: "Search saved memories")
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            if ProcessInfo.processInfo.isiOSAppOnMac {
                ToolbarItem(placement: .primaryAction) { MemoryRefreshButton(model: viewModel) }
            }
        }
        .task { await viewModel.loadIfNeeded() }
        .task(id: viewModel.trimmedSearchText) {
            guard viewModel.searchPending else { return }
            if !viewModel.trimmedSearchText.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            await viewModel.applySearch()
        }
        .refreshable { await viewModel.refresh() }
        .sheet(item: $editing) { memory in
            MemoryEditor(target: .saved(memory), model: viewModel)
        }
        .alert(item: $deleting) { memory in
            Alert(title: Text("Delete saved memory?"), message: Text(memory.content),
                  primaryButton: .destructive(Text("Delete")) { Task { await viewModel.deleteMemory(memory) } },
                  secondaryButton: .cancel())
        }
        .alert("Clear all saved memories?", isPresented: $clearing) {
            Button("Clear All", role: .destructive) { Task { await viewModel.clearAllMemories() } }
            Button(dismissing: "Cancel", role: .cancel)
        } message: {
            Text("This permanently deletes all \(viewModel.allTotal) saved memories.")
        }
        .memoryError(viewModel, presented: editing == nil)
    }

    private func savedRow(_ memory: Memory) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                Text(memory.content).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if let updated = memory.updatedAtDate {
                    Text("Updated \(updated.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let created = memory.createdAtDate, memory.createdAt != memory.updatedAt {
                    Text("Created \(created.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button("Edit", systemImage: "pencil") { viewModel.clearMutationError(); editing = memory }
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = memory }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
            }
            .help("Memory actions")
            .accessibilityLabel("Actions for \(memory.content)")
            .accessibilityIdentifier("memory.saved.actions")
            .disabled(viewModel.isLoading)
        }
        .padding(.vertical, 6)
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
    let projectName: String?
    @Environment(\.dismiss) private var dismiss

    private func memoryLabel(_ raw: String) -> String {
        let words = raw.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private func receiptDate(_ raw: String) -> String {
        accountTimestamp(raw)?.formatted(date: .abbreviated, time: .shortened) ?? raw
    }

    private func receipt(_ title: String, status: String, date: String?) -> some View {
        LabeledContent(title) {
            VStack(alignment: .leading, spacing: 2) {
                Text(memoryLabel(status))
                if let date { Text(receiptDate(date)).foregroundStyle(.secondary) }
            }
        }
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.quote)
                        Text(item.summary).font(.footnote).foregroundStyle(.secondary)
                        if item.pinned { Label("Pinned", systemImage: "pin.fill").font(.footnote).foregroundStyle(.tint) }
                    }
                    .padding(.vertical, 4)
                } header: { Label(item.displayKind, systemImage: item.symbol) }
                if !item.verification.isEmpty {
                    Section("Verification") { Text(memoryLabel(item.verification)) }
                }
                if let support = item.support, !support.isEmpty {
                    Section("Evidence") {
                        ForEach(Array(support.enumerated()), id: \.offset) { _, entry in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(entry.role == "user" ? "You" : entry.role.capitalized).font(.subheadline.weight(.semibold))
                                Text(entry.quote)
                                if let at = entry.observedAt {
                                    Text(Date(timeIntervalSince1970: Double(at) / 1000), style: .date)
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                if entry.conversationId != item.conversationId {
                                    DisclosureGroup("Conversation ID") { Text(entry.conversationId).font(.footnote.monospaced()) }
                                }
                            }
                        }
                    }
                }
                if !item.actions.isEmpty {
                    Section("Related actions") {
                        ForEach(Array(item.actions.enumerated()), id: \.offset) { _, action in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(memoryLabel(action.kind)).font(.body.weight(.medium))
                                Text(memoryLabel(action.status)).font(.subheadline).foregroundStyle(.secondary)
                                if let status = action.deliveryStatus ?? action.deliveryReceipt?.status {
                                    receipt("Delivery", status: status, date: action.deliveryReceipt?.at)
                                }
                                if let execution = action.executionReceipt {
                                    receipt("Execution", status: execution.status, date: execution.at)
                                }
                            }
                        }
                    }
                }
                Section("Source") {
                    if let projectName { Label(projectName, systemImage: "folder") }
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

private struct MemoryEditor: View {
    enum Target {
        case learned(LearnedMemory)
        case saved(Memory)

        var original: String {
            switch self {
            case .learned(let item): item.quote
            case .saved(let item): item.content
            }
        }
    }

    let target: Target
    @ObservedObject var model: MemoryManagementViewModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var text: String
    @State private var confirmingDiscard = false
    @State private var saving = false

    init(target: Target, model: MemoryManagementViewModel) {
        self.target = target
        self.model = model
        _text = State(initialValue: target.original)
    }

    private var correcting: Bool {
        if case .learned = target { return true }
        return false
    }
    private var value: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var limit: Int { correcting ? 1200 : MemoryManagementViewModel.maxMemoryLength }
    private var changed: Bool { value != target.original.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .focused($focused)
                        .frame(minHeight: 150)
                        .accessibilityLabel(correcting ? "Corrected memory" : "Saved memory")
                        .disabled(saving)
                        .onChange(of: text) { _, _ in
                            if model.mutationErrorMessage != nil || model.editErrorMessage != nil {
                                model.clearMutationError()
                            }
                        }
                } header: {
                    Text(correcting ? "Correction" : "Memory")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(text.count) of \(limit) characters")
                            .monospacedDigit().foregroundStyle(text.count > limit ? Color.red : .secondary)
                        if text.count > limit {
                            Text("Shorten the text to save your changes.").foregroundStyle(.red)
                        } else if case .saved(let memory) = target, let updated = memory.updatedAtDate {
                            Text("Updated \(updated.formatted(date: .abbreviated, time: .shortened))")
                        }
                    }
                }
                if let error = correcting ? model.mutationErrorMessage : model.editErrorMessage {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
            }
            .onAppear { focused = true }
            .gaiaReadableListContent(maxWidth: 720)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(correcting ? "Correct memory" : "Edit saved memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if changed { confirmingDiscard = true } else { dismiss() }
                    }
                    .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        saving = true
                        focused = false
                        Task { await save() }
                    } label: {
                        if saving { ProgressView() } else { Text("Save") }
                    }
                    .disabled(saving || !changed || value.isEmpty || text.count > limit ||
                              (correcting ? model.learningBusy : model.isMutating))
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focused = false }
                }
            }
        }
        .alert("Discard changes?", isPresented: $confirmingDiscard) {
            Button("Discard changes", role: .destructive) { dismiss() }
            Button(dismissing: "Keep editing", role: .cancel)
        }
        .interactiveDismissDisabled(saving || changed)
        .onDisappear { model.clearMutationError() }
    }

    private func save() async {
        let success: Bool
        switch target {
        case .learned(let item): success = await model.changeLearned(item.id, content: value)
        case .saved(let item): success = await model.updateMemory(item, content: value)
        }
        saving = false
        if success { dismiss() }
    }
}
