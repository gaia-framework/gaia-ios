import GaiaSDK
import SwiftUI

struct AssistantPersonalityEditor: View {
    let id: String
    let service: AssistantService
    @State private var draft = ""
    @State private var saved: String?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                TextEditor(text: $draft).frame(minHeight: 180).accessibilityLabel("Authored instructions")
                    .disabled(saved == nil || busy)
            } footer: {
                Text("Authored instructions guide this Assistant in every chat, including Fresh chats.")
            }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .gaiaReadableListContent()
        .navigationTitle("Authored instructions")
        .toolbar {
            Button("Save") {
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        let result = try await service.updateInstructions(id: id, instructions: draft)
                        saved = result.instructions
                        draft = result.instructions
                        error = nil
                    } catch { self.error = error.localizedDescription }
                }
            }
            .disabled(busy || saved == nil || draft == saved || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .task {
            do {
                let result = try await service.getAssistant(id: id)
                saved = result.instructions
                draft = result.instructions
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct IdentityWordingComparison: View {
    let previous: String
    let current: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Before").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(previous).foregroundStyle(.secondary)
            Text("After").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
            Text(current)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct IdentityEntryView: View {
    @State var entry: IdentityJournalEntry
    let identityName: String
    let owner: AdaptiveIdentityOwner
    let client: AdaptiveIdentityClient
    let projectName: (String?) -> String
    private var destination: String { projectName(entry.projectId) }
    let services: ServiceBundle?
    let change: IdentityJournalEntry?
    private let authority = OAuthCredentialState.shared.currentAuthority
    let onChange: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var revisions: [IdentityJournalEntry] = []
    @State private var details: IdentityJournalDetail?
    @State private var error: String?
    @State private var changing = false
    @State private var editingRevision: IdentityJournalEntry?
    @State private var refreshing = false
    @State private var saveError: String?
    @State private var confirmForget = false
    @State private var reviewForget = false
    @State private var removalImpact: IdentityRemovalImpact?
    @State private var loadingImpact = false
    @State private var cause: IdentityJournalEntry?
    @State private var confirmRetire = false
    @State private var confirmShare = false
    @State private var shared = false

    var body: some View {
        Form {
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
            Section {
                Text(entry.content).textSelection(.enabled)
                LabeledContent("Destination", value: destination)
                LabeledContent("Written by", value: author(entry))
                LabeledContent("Revision", value: String(entry.revision))
                if entry.pinned || entry.retired {
                    Label(entry.retired ? "Retired" : "Pinned", systemImage: entry.retired ? "archivebox" : "pin.fill")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Occurred", value: date(entry.occurredAt))
                LabeledContent("Recorded", value: date(entry.recordedAt))
            }
            if let change {
                Section("Profile change") {
                    LabeledContent("Changed", value: date(change.recordedAt))
                    if let previous = change.previousContent, previous != change.content {
                        IdentityWordingComparison(previous: previous, current: change.content)
                    } else { Text(change.content) }
                    if let cause, cause.id != entry.id {
                        NavigationLink {
                            linkedDetail(cause)
                        } label: {
                            Label("Supporting entry: " + cause.content, systemImage: "link")
                        }
                    }
                }
            }
            Section("Supporting evidence") {
                Text(entry.evidence).textSelection(.enabled)
                if let services {
                    NavigationLink("Open source conversation") {
                        ProjectChatDestination(services: services, chatID: entry.conversationId, authority: authority,
                                               sourceMessageID: entry.messageId)
                    }
                }
            }
            if let details, !details.related.isEmpty {
                Section("Related evidence") {
                    ForEach(Array(details.related.enumerated()), id: \.offset) { _, item in
                        NavigationLink {
                            linkedDetail(item.entry)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.relation.replacingOccurrences(of: "_", with: " ").capitalized)
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(item.entry.content)
                                Text(item.entry.evidence).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("identity.related." + item.entry.id)
                    }
                }
            }
            if let details, !details.actions.isEmpty {
                Section("Recorded actions") {
                    ForEach(Array(details.actions.enumerated()), id: \.offset) { _, action in
                        let title = action.functionName.replacingOccurrences(of: "_", with: " ").capitalized
                        LabeledContent(title, value: action.status.replacingOccurrences(of: "_", with: " ").capitalized)
                            .contextMenu {
                                Button("Copy function name", systemImage: "doc.on.doc") {
                                    UIPasteboard.general.string = action.functionName
                                }
                            }
                    }
                }
            }
            Section("Manage entry") {
                Button("Correct wording…", systemImage: "pencil") {
                    editingRevision = entry
                    saveError = nil
                }
                Button(entry.pinned ? "Unpin" : "Pin", systemImage: entry.pinned ? "pin.slash" : "pin") { Task { await update(pinned: !entry.pinned) } }
                if entry.retired {
                    Button("Restore entry", systemImage: "arrow.uturn.backward") { Task { await update(retired: false) } }
                } else {
                    Button("Retire entry…", systemImage: "archivebox") { confirmRetire = true }
                }
                if case .assistant = owner, entry.kind == .lesson, !entry.retired {
                    Button(shared ? "Shared with GAIA" : "Share lesson with GAIA…") { confirmShare = true }
                        .disabled(shared)
                }
                Button("Forget entry…", systemImage: "trash", role: .destructive) { Task { await previewForget() } }
                if loadingImpact {
                    ProgressView("Checking affected entries…")
                }
            }
            .disabled(refreshing)
            let previousVersions = revisions.filter { $0.revision < entry.revision }.sorted { $0.revision > $1.revision }
            if !previousVersions.isEmpty {
                Section("Revision history") {
                    ForEach(previousVersions, id: \.revision) { previous in
                        DisclosureGroup {
                            Text(previous.content).textSelection(.enabled)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Revision \(previous.revision)")
                                Text("\(author(previous)) · \(date(previous.recordedAt))")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .gaiaReadableListContent()
        .disabled(changing)
        .refreshable { if !changing { await refreshHistory() } }
        .navigationTitle(entry.kind.rawValue.capitalized)
        .navigationBarTitleDisplayMode(.inline)
        .task { await refreshHistory() }
        .sheet(item: $editingRevision) { original in
            IdentityCorrectionSheet(original: original, current: entry, saving: changing,
                                    saveError: $saveError) { baseline, text in
                await update(content: text, baseline: baseline)
            }
        }
        .confirmationDialog("Retire this entry?", isPresented: $confirmRetire, titleVisibility: .visible) {
            Button("Retire entry") { Task { await update(retired: true) } }
            Button(dismissing: "Cancel", role: .cancel)
        } message: {
            Text("\(destination) · \(entry.content)\n\nThis entry stays in the journal. GAIA stops using it as an active memory, and tendencies that depended on it can change.")
        }
        .confirmationDialog("Share this lesson with GAIA?", isPresented: $confirmShare, titleVisibility: .visible) {
            Button("Share with GAIA") { Task { await share() } }
            Button(dismissing: "Cancel", role: .cancel)
        } message: {
            Text("\(destination)\n\n\(entry.content)")
        }
        .sheet(isPresented: $reviewForget) {
            if let removalImpact {
                IdentityImpactReview(impact: removalImpact, scope: destination + " · " + entry.content,
                                     action: "Forget entry") { Task { await forget() } }
            }
        }
        .alert("Forget this entry?", isPresented: $confirmForget) {
            Button("Forget entry", role: .destructive) { Task { await forget() } }
            Button(dismissing: "Cancel", role: .cancel)
        } message: {
            if let removalImpact {
                Text("\(destination) · \(entry.content)\n\nEntries removed: \(removalImpact.entries). Dependent entries affected: \(removalImpact.derivedEntries). Shared lessons affected: \(removalImpact.sharedLessons).")
            }
        }
    }

    private func update(content: String? = nil, baseline: IdentityJournalEntry? = nil,
                        pinned: Bool? = nil, retired: Bool? = nil) async {
        guard !changing, !refreshing else { return }
        let original = content == nil ? entry : baseline
        guard let original, original.revision == entry.revision else { return }
        changing = true
        defer { changing = false }
        do {
            entry = try await client.update(original, for: owner, content: content, pinned: pinned, retired: retired)
            editingRevision = nil
            error = nil
            await refreshHistory()
            await onChange()
        } catch {
            let message = error.localizedDescription
            await refreshHistory()
            if content != nil {
                saveError = entry.revision != original.revision
                    ? "This entry changed while you were editing. Compare the current wording with your draft before continuing."
                    : message
            } else {
                self.error = message
            }
        }
    }

    private func share() async {
        guard !changing, case let .assistant(id) = owner else { return }
        changing = true
        defer { changing = false }
        do {
            _ = try await client.shareLesson(entry, fromAssistant: id)
            shared = true
        } catch { self.error = error.localizedDescription }
    }

    private func previewForget() async {
        guard !changing else { return }
        changing = true
        loadingImpact = true
        defer {
            changing = false
            loadingImpact = false
        }
        do {
            removalImpact = try await client.removalImpact(for: owner, entryId: entry.id)
            if removalImpact?.affectedTendencies?.isEmpty == false {
                reviewForget = true
            } else {
                confirmForget = true
            }
        } catch { self.error = error.localizedDescription }
    }

    private func forget() async {
        guard !changing else { return }
        changing = true
        defer { changing = false }
        do {
            try await client.forget(entry, for: owner)
            dismiss()
            await onChange()
        } catch { self.error = error.localizedDescription }
    }

    private func refreshHistory() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            async let current = client.detail(for: owner, entryId: entry.id)
            async let history = client.revisions(for: owner, entryId: entry.id)
            let result = try await (current, history)
            guard !Task.isCancelled else { return }
            error = nil
            details = result.0
            entry = result.0.entry
            revisions = result.1
            if let id = change?.causeEntryId {
                cause = id == entry.id ? entry : try? await client.detail(for: owner, entryId: id).entry
            }
            if let latest = revisions.max(by: { $0.revision < $1.revision }), latest.revision > entry.revision {
                entry = latest
            }
        } catch { self.error = error.localizedDescription }
    }

    private func linkedDetail(_ linked: IdentityJournalEntry) -> AnyView {
        AnyView(IdentityEntryView(entry: linked, identityName: identityName, owner: owner, client: client,
                                  projectName: projectName, services: services, change: nil) {
            await refreshHistory()
            await onChange()
        })
    }

    private func author(_ item: IdentityJournalEntry) -> String {
        item.author == "identity" ? identityName : item.authorLabel
    }

    private func date(_ raw: String) -> String {
        IdentityJournalEntry.displayDate(raw)
    }
}

private struct IdentityCorrectionSheet: View {
    let current: IdentityJournalEntry
    let saving: Bool
    @Binding var saveError: String?
    let save: (IdentityJournalEntry, String) async -> Void
    @State private var baseline: IdentityJournalEntry
    @State private var draft: String
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(original: IdentityJournalEntry, current: IdentityJournalEntry, saving: Bool,
         saveError: Binding<String?>, save: @escaping (IdentityJournalEntry, String) async -> Void) {
        self.current = current
        self.saving = saving
        self._saveError = saveError
        self.save = save
        _baseline = State(initialValue: original)
        _draft = State(initialValue: original.content)
    }

    var body: some View {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let conflict = baseline.revision != current.revision
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $draft)
                        .accessibilityLabel("Correction")
                        .focused($focused)
                        .frame(minHeight: 160)
                        .disabled(saving)
                } footer: {
                    Text("\(draft.count)/800")
                        .foregroundStyle(draft.count > 800 ? Color.red : .secondary)
                }
                if let saveError {
                    Label(saveError, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                }
                if conflict {
                    Section("Current wording") {
                        Text(current.content).textSelection(.enabled)
                        Button("Continue from this revision") {
                            baseline = current
                            saveError = nil
                        }
                    }
                }
            }
            .gaiaReadableListContent()
            .onAppear { focused = true }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Correct entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        focused = false
                        Task { await save(baseline, text) }
                    }
                    .disabled(saving || text.isEmpty || draft.count > 800 || text == baseline.content || conflict)
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }
}
