import GaiaCodeReview
import GaiaSDK
import SwiftUI

extension View {
    func assistantGitHubSettings(_ services: ServiceBundle, authority: UUID) -> some View {
        codeGitHubSettings {
            AssistantGitHubSheet(services: services, authority: authority)
        }
    }
}

private struct AssistantGitHubSheet: View {
    let services: ServiceBundle
    let authority: UUID
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            if authority == OAuthCredentialState.shared.currentAuthority {
                IntegrationsView(services: services, githubOnly: true)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
        }
    }
}

/// A personal chat can open an existing task without giving its transcript to Code.
struct ChatCodeView: View {
    @ObservedObject var chat: ChatViewModel
    let services: ServiceBundle
    @Binding var showingOptions: Bool
    let authority: UUID

    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var catalog: CodeCapabilities?
    @State private var sessions = [CodeSession]()
    @State private var selected: String?
    @State private var submitted: String?
    @State private var confirming = false
    @State private var detail: String?
    @State private var editor: ChatCodeTask?
    @State private var checkedDraft: String?
    @State private var failure: String?
    @State private var refreshID = UUID()

    private var api: CodeSessionsClient { services.codeAPI.codeSessions }
    private var current: Bool { authority == OAuthCredentialState.shared.currentAuthority && chat.allowsChatCode }
    private var suggestion: ChatCodeTask? {
        guard !chat.browsingHistory, catalog?.chatDelegation == true, catalog?.canCreate == true else { return nil }
        return ChatCodeTask.latest(in: chat.messages, origin: chat.currentChatId)
    }
    private var pending: ChatCodeTask? {
        guard let suggestion, let id = suggestion.binding.draftID,
              id == checkedDraft, id != submitted, !sessions.contains(where: { $0.draftId == id })
        else { return nil }
        return suggestion
    }
    private var active: CodeSession? {
        let preferred = sessions.first { $0.id == selected }
        if preferred?.isActive == true { return preferred }
        return sessions.first(where: \.isActive) ?? preferred ?? sessions.first
    }
    private var canCompose: Bool {
        chat.currentChatId != nil && catalog?.canStartSession == true
            && (catalog?.targets.isEmpty == false || catalog?.canManageRepositories == true)
    }
    private var offersTools: Bool {
        catalog?.canCreate == true && (catalog?.chatDelegation == true || catalog?.canManageChatTasks == true)
    }
    private struct Refresh: Equatable {
        let phase: ScenePhase
        let draft: String?
        let run: String?
        let requested: UUID
    }

    var body: some View {
        VStack(spacing: 0) {
            if current, catalog != nil, chat.currentChatId != nil || offersTools {
                shortcut
                    .padding(.horizontal, MessageInput.horizontalInset)
                    .privacySensitive()
            }
        }
        .sheet(isPresented: $showingOptions, onDismiss: closed) {
            panel
                .presentationSizing(.page)
                .tint(Color.gaiaAccentBlue)
                .assistantGitHubSettings(services, authority: authority)
                .onCodeRepositoriesChanged { if current { apply($0) } }
                .privacySensitive()
        }
        .coversInlineVoiceCall(showingOptions)
        .task(id: Refresh(phase: phase, draft: suggestion?.binding.draftID, run: chat.activeRunId, requested: refreshID)) {
            await observe()
        }
        .onChange(of: showingOptions) { if showingOptions && catalog == nil { refreshID = UUID() } }
    }

    private var shortcut: some View {
        HStack(spacing: 0) {
            Button {
                if let pending {
                    if canCompose { editor = pending }
                } else if let active {
                    detail = active.id
                } else if canCompose {
                    compose()
                }
                showingOptions = true
            } label: {
                HStack(spacing: 10) {
                    if !typeSize.isAccessibilitySize {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.body.weight(.semibold)).foregroundStyle(Color.gaiaAccentBlue)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        if confirming {
                            ProgressView("Linking task…").progressViewStyle(.circular)
                        } else if chat.currentChatId == nil {
                            Text(welcomeTitle).fontWeight(.medium)
                        } else if let pending {
                            Text("Review coding task").fontWeight(.semibold)
                            Text(verbatim: pending.text).font(.footnote)
                                .foregroundStyle(Color.primary.opacity(0.72)).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        } else if let active {
                            Text(verbatim: active.title).fontWeight(.semibold).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                            HStack(spacing: 6) {
                                CodeState(item: active).layoutPriority(1)
                                if !typeSize.isAccessibilitySize {
                                    Text("·").accessibilityHidden(true)
                                    ViewThatFits(in: .horizontal) {
                                        Text(verbatim: "\(active.repository) · \(active.host)").fixedSize()
                                        Text(verbatim: active.repository).lineLimit(1).truncationMode(.middle)
                                    }
                                    .font(.footnote).foregroundStyle(Color.primary.opacity(0.72))
                                }
                                if sessions.count > 1 {
                                    Text("+\(sessions.count - 1)").font(.caption.bold()).layoutPriority(1)
                                        .accessibilityLabel("\(sessions.count - 1) more tasks")
                                }
                            }
                        } else {
                            Text(canCompose ? "New coding task" : "Coding tasks").fontWeight(.medium)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").font(.caption.bold()).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .multilineTextAlignment(.leading)
                .padding(.leading, 12).padding(.vertical, 6)
                .padding(.trailing, chat.currentChatId == nil ? 12 : 0)
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(confirming)
            .font(.subheadline)
            .accessibilityHint(shortcutHint)
            .accessibilityIdentifier("chat.code.card")
            if chat.currentChatId != nil {
                Divider().frame(height: 22).padding(.leading, 10)
                Button { showingOptions = true } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .tint(Color.gaiaAccentBlue)
                .accessibilityLabel("Coding tasks and settings")
                .accessibilityIdentifier("chat.code.settings")
            }
        }
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var welcomeTitle: LocalizedStringKey {
        if chat.codeTools.enabled(for: authority).isEmpty { return "Use GAIA Code in this chat" }
        return chat.codeTools.tasks ? "GAIA Code tasks enabled" : "GAIA Code drafts enabled"
    }

    private var shortcutHint: String {
        if pending != nil && canCompose { return "Review the instructions and choose a repository" }
        if pending == nil, let active { return "Open the task on \(active.repository), \(active.host)" }
        if canCompose { return "Write a new task for this conversation" }
        return "Open coding tasks and permissions"
    }

    @ViewBuilder private var panel: some View {
        if let editor, let catalog, current, canCompose {
            CodePrompt(api: api, targets: catalog.targets, item: nil, model: catalog.model,
                       models: catalog.selectableModels, catalog: catalog, chat: editor.binding, draftText: editor.text,
                       isCurrent: { current && chat.currentChatId == editor.binding.origin }) { result in
                if let result, current {
                    submitted = editor.binding.draftID
                    selected = result.id
                    // The create receipt can omit the origin. Only show details
                    // when the scoped list confirms the conversation binding.
                    confirming = true
                    refreshID = UUID()
                }
                showingOptions = false
            }
        } else {
            NavigationStack {
                List {
                    if let failure {
                        Section {
                            Label(failure, systemImage: "exclamationmark.triangle")
                            Button("Try again") { refreshID = UUID() }
                        }
                    }
                    if let catalog, current {
                        if chat.currentChatId != nil || !offersTools || catalog.targets.isEmpty {
                            taskList(catalog)
                        }
                        preferences(catalog)
                        Section {
                            NavigationLink {
                                CodeSessionsView(client: services.codeAPI, authority: authority, services: services)
                            } label: {
                                Label("Open Code", systemImage: "chevron.left.forwardslash.chevron.right")
                            }
                            .accessibilityIdentifier("chat.code.open")
                            CodeRepositoryButton(api: api, catalog: catalog)
                                .buttonStyle(CodeActionButton(iconWidth: 24))
                                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
                            NavigationLink {
                                IntegrationsView(services: services, githubOnly: true)
                            } label: {
                                Label("Manage GitHub connection", systemImage: "link")
                            }
                            .accessibilityIdentifier("chat.code.github")
                        }
                    } else if failure == nil {
                        ProgressView("Loading Code…")
                    }
                }
                .listSectionSpacing(.compact)
                .navigationTitle("Coding tasks")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { showingOptions = false } }
                }
                .navigationDestination(item: $detail) { id in
                    if let catalog, current, sessions.contains(where: { $0.id == id }) {
                        CodeReviewView(api: api, id: id, catalog: catalog, isCurrent: { current })
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) { Button("Done") { showingOptions = false } }
                            }
                    }
                }
                .onChange(of: detail) { if detail == nil { refreshID = UUID() } }
            }
        }
    }

    @ViewBuilder private func taskList(_ catalog: CodeCapabilities) -> some View {
        Section {
            if chat.currentChatId == nil && !offersTools {
                Text("Send a message to link a coding task to this chat.")
            } else if !catalog.canCreate {
                Text("You can review existing tasks. Ask your administrator for permission to start new ones.")
            } else if catalog.targets.isEmpty {
                Text(catalog.canManageRepositories
                     ? "Add a GitHub repository below, then choose it when you start a task."
                     : "Ask your administrator to connect a repository or Local Agent for this account.")
            }
            if confirming {
                ProgressView("Linking task…")
            } else if canCompose {
                if let pending { Button("Review coding task", systemImage: "doc.text") { editor = pending } }
                Button("New coding task", systemImage: "plus") { compose() }
                    .accessibilityIdentifier("chat.code.new")
            }
            ForEach(sessions) { session in
                Button {
                    selected = session.id
                    detail = session.id
                } label: {
                    CodeSessionSummary(item: session)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Open this coding task")
            }
        } header: {
            Text("This conversation").foregroundStyle(Color.primary)
        }
    }

    @ViewBuilder private func preferences(_ catalog: CodeCapabilities) -> some View {
        if offersTools {
            Section {
                if catalog.chatDelegation == true {
                    Toggle(isOn: $chat.codeTools.suggestions) {
                        Text("Suggest tasks for review")
                        Text("You choose a repository and start each draft.")
                            .foregroundStyle(Color.primary.opacity(0.72))
                    }
                    .accessibilityIdentifier("chat.code.suggest")
                }
                if catalog.canManageChatTasks {
                    Toggle(isOn: $chat.codeTools.tasks) {
                        Text("Manage tasks from chat")
                        Text("Find repositories, check results, and start, continue or stop tasks.")
                            .foregroundStyle(Color.primary.opacity(0.72))
                    }
                    .accessibilityIdentifier("chat.code.manage")
                }
            } header: { Text("While this chat is open").foregroundStyle(Color.primary) } footer: {
                if catalog.canManageChatTasks {
                    if catalog.chatTaskPolicy == "confirm" {
                        Text("You confirm before work starts, continues or stops. Publishing needs separate permission.")
                            .foregroundStyle(Color.primary.opacity(0.72))
                    } else {
                        Text("Tasks may run without confirmation. Publishing needs separate permission.")
                            .fontWeight(.semibold).foregroundStyle(Color.primary)
                    }
                }
            }
            if chat.currentChatId == nil, !catalog.targets.isEmpty,
               !chat.codeTools.enabled(for: authority).isEmpty {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Try in your first message").font(.subheadline.weight(.semibold))
                            Text(chat.codeTools.tasks
                                 ? "“Use GAIA Code to run the tests in my calendar repository.”"
                                 : "“Draft a coding task to test my calendar filters.”")
                                .font(.subheadline).foregroundStyle(Color.primary.opacity(0.72))
                        }
                    } icon: {
                        Image(systemName: "bubble.left").foregroundStyle(Color.gaiaAccentBlue)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("chat.code.example")
                }
            }
        }
    }

    private func compose() {
        guard let origin = chat.currentChatId, let binding = CodeChatBinding(origin: origin) else { return }
        editor = ChatCodeTask(binding: binding, text: "")
    }

    private func closed() {
        editor = nil
        detail = nil
        refreshID = UUID()
    }

    private func apply(_ value: CodeCapabilities?) {
        catalog = value
        chat.codeTools.reconcile(value, authority: authority)
        if value == nil { sessions = []; checkedDraft = nil; editor = nil; detail = nil }
    }

    private func observe() async {
        guard phase == .active, current else { return }
        let origin = chat.currentChatId
        var tick = 0
        while current && !Task.isCancelled {
            do {
                if tick % 5 == 0 {
                    let next = try await api.capabilities()
                    guard !Task.isCancelled, current else { return }
                    guard next.available else { throw NetworkError.httpError(statusCode: 403, message: nil) }
                    apply(next)
                }
                guard let origin else { failure = nil; return }
                let id = suggestion?.binding.draftID
                let rows = try await api.list(origin: origin)
                guard !Task.isCancelled, current, chat.currentChatId == origin else { return }
                sessions = rows
                confirming = false
                checkedDraft = id
                if let id, let started = rows.first(where: { $0.draftId == id }), id != submitted {
                    selected = started.id
                    submitted = id
                }
                failure = nil
            } catch {
                guard !Task.isCancelled, current else { return }
                confirming = false
                checkedDraft = nil
                if ActivityProblem.denied(error) {
                    apply(nil)
                    failure = "Code is unavailable. Ask your administrator to enable Code and grant access to a repository."
                    return
                }
                failure = "Couldn’t refresh coding tasks. Check your connection and try again."
                if catalog == nil { return }
            }
            tick += 1
            let busy = sessions.contains(where: \.isActive) || chat.activeRunId != nil
            do { try await Task.sleep(for: .seconds(busy ? 4 : 12)) } catch { return }
        }
    }
}
