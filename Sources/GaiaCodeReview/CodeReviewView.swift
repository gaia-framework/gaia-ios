import GaiaSDK
import SwiftUI

private let codeUnavailable = "Code is unavailable or you no longer have access."

/// SwiftUI List shares row identifiers across sections on macOS.
private struct ReviewRow<Element>: Identifiable {
    let id: String
    let value: Element
}

private func rows<Element>(_ values: [Element], group: String) -> [ReviewRow<Element>] {
    values.enumerated().map { ReviewRow(id: "\(group)-\($0.offset)", value: $0.element) }
}

func codeDenied(_ error: Error) -> Bool {
    switch error {
    case NetworkError.missingBearerToken: return true
    case NetworkError.httpError(let status, _), NetworkError.apiError(let status, _, _):
        return [401, 403, 404].contains(status)
    default: return false
    }
}

public struct CodeState: View {
    let item: CodeSession
    public init(item: CodeSession) { self.item = item }

    private var presentation: (String, String) {
        if item.approval != nil { return ("Approval requested", "shield.lefthalf.filled") }
        if item.question != nil { return ("Question", "questionmark.bubble") }
        if item.compaction?.state == "compacting" { return ("Compacting context", "text.alignleft") }
        return switch item.state {
        case "queued": ("Queued", "clock")
        case "running": ("Running", "play.circle")
        case "stopping": ("Stopping", "hourglass")
        case "stopped": ("Stopped", "stop.circle")
        case "failed": ("Task failed", "exclamationmark.triangle")
        case "blocked": ("Needs attention", "exclamationmark.circle")
        case "review": ("Ready for review", "doc.text.magnifyingglass")
        default: (item.state.capitalized, "doc.text")
        }
    }

    public var body: some View {
        Label(presentation.0, systemImage: presentation.1)
            .font(.caption.weight(.medium))
            .foregroundStyle(item.isActive ? Color.accentColor : Color.secondary)
    }
}

public struct CodeReviewView: View {
    let api: CodeSessionsClient
    let id: String
    let catalog: CodeCapabilities
    let isCurrent: () -> Bool
    let sessionChanged: (CodeSession?) -> Void
    let workspace: CodeWorkspaceClient?
    let refreshID: UUID?
    let isInspector: Bool
    let showsTaskControls: Bool
    let submittedTurn: CodeSession?
    let requestChanges: (() -> Void)?
    @State private var anchor: CommentAnchor?
    @Environment(\.scenePhase) private var phase
    @State private var item: CodeSession?
    @State private var failure: String?
    @State private var editing = false
    @State private var confirmingStop: UUID?
    @State private var stopping = false
    @State private var stopRequest = UUID()
    @State private var followUp = CodeFollowUpDraft()
    @State private var reload = UUID()
    @State private var decision: CodeAction?
    private enum Verification: Equatable {
        case checking, current, changed, offline
    }
    @State private var worktree: Verification = .checking
    @State private var verifiedVersion: Int?

    private var verification: Verification {
        guard let item, catalog.verifiesWorktree(item) else { return .current }
        return item.version == verifiedVersion ? worktree : .checking
    }

    private var verificationKey: String? {
        guard let item, catalog.verifiesWorktree(item), phase == .active, failure == nil,
            !editing && !stopping && decision == nil
        else { return nil }
        return "\(item.version):\(reload.uuidString)"
    }

    public init(
        api: CodeSessionsClient, id: String, catalog: CodeCapabilities, workspace: CodeWorkspaceClient? = nil,
        refreshID: UUID? = nil, isInspector: Bool = false, isCurrent: @escaping () -> Bool = { true },
        submittedTurn: CodeSession? = nil, requestChanges: (() -> Void)? = nil, showsTaskControls: Bool = true,
        sessionChanged: @escaping (CodeSession?) -> Void = { _ in }
    ) {
        self.api = api
        self.workspace = workspace
        self.refreshID = refreshID
        self.isInspector = isInspector
        self.showsTaskControls = showsTaskControls
        self.submittedTurn = submittedTurn
        self.requestChanges = requestChanges
        self.id = id
        self.catalog = catalog
        self.isCurrent = isCurrent
        self.sessionChanged = sessionChanged
    }

    // A macOS List can retain the height of the loading row after an
    // asynchronous patch arrives. A grouped form measures the live content.
    private func reviewContainer<Content: View>(@ViewBuilder rows: () -> Content) -> some View {
        #if os(macOS)
            Form(content: rows).formStyle(.grouped)
                .scrollContentBackground(isInspector ? .hidden : .automatic)
        #else
            List(content: rows)
        #endif
    }

    public var body: some View {
        reviewContainer {
            if let failure {
                Text(failure)
                Button("Refresh session") { reload = UUID() }
            }
            if let item {
                let diffFirst = isInspector && catalog.canReview && item.state == "review"
                    && item.review?.hasVerifiedChanges == true && verification == .current && failure == nil
                if !diffFirst { sessionInformation(item) }
                if api.isPaired, catalog.canReview, let captures = item.debugEvidence, !captures.isEmpty {
                    Section("Debugger captures") {
                        ForEach(rows(Array(captures.prefix(8)), group: "debug-evidence")) { row in
                            DebugEvidenceView(evidence: row.value)
                        }
                    }
                }
                if catalog.supportsHostedChecks(item), let sha = item.pushed {
                    HostedChecksSection(api: api, item: item, sha: sha).id([item.id, sha])
                }
                if catalog.canReview, let review = item.review {
                    reviewSections(review, diffFirst: diffFirst)
                }
                if diffFirst { sessionInformation(item) }
                if workspace == nil, catalog.canReview, let turns = item.history, !turns.isEmpty {
                    DisclosureGroup("Session history (\(turns.count))") {
                        ForEach(rows(turns, group: "turn")) { row in
                            CodeTurnView(turn: row.value, api: api, sessionID: item.id,
                                         latest: row.value.activity?.id == turns.last?.activity?.id,
                                         isCurrent: isCurrent)
                                .id(row.value.activity?.id ?? row.id)
                        }
                    }
                }
                if catalog.canReview, let checkpoints = item.checkpoints, !checkpoints.isEmpty {
                    DisclosureGroup("Checkpoints (\(checkpoints.count))") {
                        ForEach(rows(checkpoints, group: "checkpoint")) { row in
                            Text(verbatim: row.value).font(.system(.caption, design: .monospaced)).textSelection(
                                .enabled)
                        }
                    }
                }
                if catalog.canReview, let comments = item.comments, !comments.isEmpty {
                    Section("Comments") {
                        ForEach(rows(comments, group: "comment")) { row in
                            let comment = row.value
                            VStack(alignment: .leading, spacing: 5) {
                                Text(comment.body).textSelection(.enabled)
                                let anchor = (comment.path ?? "Review") + (comment.line.map { " · Line \($0)" } ?? "")
                                Text("\(anchor) · \(comment.revision.prefix(10))")
                                    .foregroundStyle(.secondary).font(.caption)
                            }
                        }
                    }
                }
                if failure == nil, let actions = availableActions?.filter({ $0 != .rerun }), !actions.isEmpty {
                    Section(item.state == "blocked" ? "Recovery" : "Review actions") {
                        ForEach(actions) { action in
                            Button(action.title, systemImage: action.symbol) { decision = action }
                                .buttonStyle(.bordered)
                        }
                    }
                }
                if showsTaskControls && catalog.canCreate && failure == nil {
                    if item.canStop && workspace != nil {
                        Button(role: .destructive) {
                            confirmingStop = stopRequest
                        } label: {
                            Label(stopping ? "Stopping…" : "Stop task", systemImage: "stop.circle")
                        }
                        .buttonStyle(.bordered)
                        .disabled(stopping)
                    } else if item.canContinue && verification == .current {
                        Button {
                            if let requestChanges { requestChanges() } else { editing = true }
                        } label: {
                            Label("Request changes", systemImage: "arrow.turn.up.right")
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("r", modifiers: [.command, .shift])
                    }
                }
            }
        }
        // A recycled list cell can keep its spinner animating after the session opens.
        .overlay {
            if item == nil, failure == nil {
                ProgressView("Opening session…").padding()
            }
        }
        .navigationTitle("Session")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if workspace == nil, let item, failure == nil {
                CodeSessionActivity(
                    api: api, session: item, catalog: catalog,
                    followUp: verification == .current ? followUp : nil, isCurrent: isCurrent
                ) { result in
                    if let result { accept(result) }
                    reload = UUID()
                }
            }
        }
        .refreshable { reload = UUID() }
        .onChange(of: failure == nil && verification == .current ? item?.version : nil, initial: true) {
            sessionChanged(failure == nil && verification == .current ? item : nil)
        }
        .task(id: verificationKey) {
            if verificationKey != nil, let item { await checkWorktree(item) }
        }
        .onChange(of: refreshID) { reload = UUID() }
        .onChange(of: failure == nil && item != nil ? submittedTurn?.version : nil, initial: true) {
            // Wait for the authorized detail before applying a retained receipt.
            guard let receipt = submittedTurn, let item, isCurrent(), failure == nil,
                  receipt.id.utf8.elementsEqual(id.utf8), receipt.id.utf8.elementsEqual(item.id.utf8),
                  receipt.targetId.map({ Data($0.utf8) }) == item.targetId.map({ Data($0.utf8) }),
                  receipt.supersedes(item) else { return }
            accept(receipt)
            reload = UUID()
        }
        .task(id: phase == .active && !editing && !stopping && decision == nil ? reload : nil) {
            guard phase == .active && !editing && !stopping && decision == nil else { return }
            await observe()
        }
        .sheet(
            item: $decision,
            onDismiss: {
                anchor = nil
                reload = UUID()
            }
        ) { action in
            if let item {
                DecisionSheet(
                    api: api, item: item, catalog: catalog, action: action, isCurrent: isCurrent, anchor: anchor
                ) { result in
                    if let result { accept(result) }
                    decision = nil
                }
            }
        }
        .onChange(of: failure == nil && catalog.canCreate ? item?.version : nil) { confirmingStop = nil }
        .confirmationDialog("Stop the current task?", isPresented: Binding(
            get: { confirmingStop != nil }, set: { if !$0 { confirmingStop = nil } }
        ), titleVisibility: .visible, presenting: confirmingStop) { request in
            Button(item?.queuedPrompt?.isEmpty == false ? "Stop both" : "Stop task", role: .destructive) {
                Task { await stop(request) }
            }
        } message: { _ in
            if item?.queuedPrompt?.isEmpty == false {
                Text("Stopping also cancels the queued follow-up.")
            }
        }
        .sheet(isPresented: $editing) {
            if let item {
                CodePrompt(api: api, targets: [], item: item, model: item.model, catalog: catalog, isCurrent: isCurrent)
                { value in
                    if let value { accept(value) }
                    editing = false
                    reload = UUID()
                }
            }
        }
    }

    private var availableActions: [CodeAction]? {
        guard let item else { return nil }
        return CodeAction.allCases.filter {
            (!$0.requiresPairing || workspace != nil) && api.allowsReview($0, on: item, capabilities: catalog)
                && (verification == .current || ($0 == .rerun && verification == .changed))
        }
    }

    @ViewBuilder private var verificationMessage: some View {
        switch verification {
        case .checking:
            ProgressView("Verifying worktree…").controlSize(.small)
        case .changed:
            Label(
                "Files changed. Rerun checks to review the current worktree.", systemImage: "exclamationmark.triangle"
            )
            .foregroundStyle(.orange)
        case .offline:
            Label("Couldn’t reach the agent. Showing the saved review while reconnecting.", systemImage: "wifi.slash")
                .foregroundStyle(.secondary)
            Button("Retry connection") { reload = UUID() }
        case .current:
            EmptyView()
        }
    }

    private func checkWorktree(_ snapshot: CodeSession) async {
        var retry = 3
        while !Task.isCancelled, isCurrent() {
            do {
                let result = try await api.freshness(of: snapshot)
                guard !Task.isCancelled, isCurrent(), snapshot.version == item?.version else { return }
                if result == .newerVersion {
                    let latest = try await api.detail(id: id)
                    guard !Task.isCancelled, latest.supersedes(snapshot) else { throw NetworkError.invalidResponse }
                    accept(latest)
                    if latest.isActive { reload = UUID() }
                    return
                }
                verifiedVersion = snapshot.version
                worktree = result == .current ? .current : .changed
                retry = 3
                try await Task.sleep(for: .seconds(30))
            } catch {
                guard !Task.isCancelled else { return }
                if codeDenied(error) || error is CancellationError || !isCurrent() {
                    item = nil
                    failure = codeUnavailable
                    return
                }
                verifiedVersion = snapshot.version
                worktree = .offline
                try? await Task.sleep(for: .seconds(retry))
                retry = min(30, retry * 2)
            }
        }
    }

    private func sessionInformation(_ item: CodeSession) -> some View {
        Section {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title).font(.headline)
                    if verification == .current { CodeState(item: item) } else { verificationMessage }
                }
                Spacer()
                if CodeHandoff(item.id)?.id == item.id {
                    ShareLink(item: item.id) {
                        Label("Share session ID", systemImage: "square.and.arrow.up")
                            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityHint("Shares the ID only. The recipient needs access to this session.")
                }
            }
            DisclosureGroup {
                LabeledContent("Repository", value: item.repository)
                LabeledContent("Branch", value: item.branch)
                LabeledContent("Host", value: item.host)
                if let routine = item.routine { LabeledContent("Routine", value: routine.name) }
                LabeledContent(
                    "Model", value: item.routine?.kind == "checks" ? "No model · checks only" : item.model)
                if let commit = item.commitSha {
                    LabeledContent("Commit", value: commit).textSelection(.enabled)
                }
                if let destination = item.destination { LabeledContent("Destination", value: destination) }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(item.repository) / \(item.branch)").font(.callout.weight(.medium))
                        .lineLimit(2).truncationMode(.middle)
                    Text(verbatim: item.host).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if let message = item.message {
                if isInspector {
                    DisclosureGroup("Session summary") { CodeMessage(message) }
                } else {
                    CodeMessage(message)
                }
            }
            if let pullRequest = item.pullRequest, !pullRequest.isEmpty {
                LabeledContent("Draft pull request", value: pullRequest)
                    .textSelection(.enabled)
            } else if api.isPaired && item.github == true && item.commitSha != nil {
                Label("Confirm GitHub publication in GAIA Assistant.", systemImage: "lock")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if item.state == "blocked", workspace == nil, item.interruptedBase != nil || item.review != nil {
                Label(
                    "To verify the retained checkout, open this session in paired GAIA Code.",
                    systemImage: "lock"
                ).foregroundStyle(.secondary).font(.callout)
            }
        }
    }

    @ViewBuilder private func reviewSections(_ review: CodeSession.Review, diffFirst: Bool) -> some View {
        let canRun = failure == nil && availableActions?.contains(.rerun) == true
        // Keep failed, stale and incomplete checks above the patch. Keep the
        // patch in one stable position in the view tree as the window resizes.
        if !diffFirst {
            Section("Workspace checks") { workspaceChecks(review, canRun: canRun) }
        }
        Section {
            if let item {
                PatchReview(
                    api: api, session: item, catalog: catalog, workspace: workspace, isInspector: isInspector,
                    comment: { location in
                        anchor = location
                        decision = .comment
                    },
                    updated: { next in
                        if let next { accept(next) }
                        reload = UUID()
                    }
                ).id(item.version).disabled(failure != nil || verification != .current)
            }
            Text("Revision \(review.revision)").font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        } header: {
            if !isInspector { Text("Changes") }
        }
        if diffFirst {
            Section {
                DisclosureGroup {
                    workspaceChecks(review, canRun: canRun)
                } label: {
                    Label {
                        Text("Checks passed")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
            }
        }
    }

    @ViewBuilder private func workspaceChecks(_ review: CodeSession.Review, canRun: Bool) -> some View {
        if verification == .changed {
            ReviewCheckResults(review, context: .changed)
        } else if verification == .current && failure == nil && item?.state == "review" {
            ReviewCheckResults(review, context: .current(canRerun: canRun))
        } else {
            ReviewCheckResults(review, context: .saved)
        }
        if canRun {
            Button {
                decision = .rerun
            } label: {
                Label(
                    review.checkStatus == .noResults ? "Run checks" : "Rerun checks", systemImage: "arrow.clockwise"
                )
            }
        }
    }

    private func accept(_ result: CodeSession) {
        guard isCurrent() else {
            item = nil
            failure = codeUnavailable
            return
        }
        if let item, !result.supersedes(item) { return }
        item = result
        failure = nil
        stopRequest = UUID()
    }

    private func observe() async {
        do {
            repeat {
                let result = try await api.detail(id: id)
                try Task.checkCancellation()
                guard !stopping && !editing else { return }
                if item?.version == result.version { failure = nil }
                accept(result)
                guard item?.isActive == true else { return }
                try await Task.sleep(for: .seconds(3))
            } while !Task.isCancelled
        } catch {
            guard !Task.isCancelled else { return }
            if codeDenied(error) || !isCurrent() || error is CancellationError {
                item = nil
                failure = codeUnavailable
            } else {
                failure =
                    item == nil
                    ? "Couldn’t load this session." : "Couldn’t refresh. Showing the last update in read-only mode."
            }
        }
    }

    private func stop(_ request: UUID) async {
        // accept(_:) rotates the request for each new version. A confirmation
        // must never carry over to a follow-up that started while it was open.
        guard let item, request == stopRequest, item.canStop, !stopping,
              failure == nil, catalog.canCreate, isCurrent() else { return }
        stopping = true
        defer { stopping = false }
        do {
            accept(try await api.stop(item, requestId: request))
        } catch {
            if codeDenied(error) {
                self.item = nil
                failure = codeUnavailable
            } else {
                failure = "Stopping was not confirmed. Check the latest status."
            }
        }
    }
}

public struct CodePrompt: View {
    let api: CodeSessionsClient
    let targets: [CodeCapabilities.Target]
    let item: CodeSession?
    let model: String?
    let models: [String]
    let catalog: CodeCapabilities?
    let isCurrent: () -> Bool
    let done: (CodeSession?) -> Void

    public init(
        api: CodeSessionsClient, targets: [CodeCapabilities.Target], item: CodeSession?, model: String? = nil,
        models: [String] = [], catalog: CodeCapabilities? = nil,
        isCurrent: @escaping () -> Bool = { true }, done: @escaping (CodeSession?) -> Void
    ) {
        self.api = api
        self.targets = targets
        self.model = model
        self.catalog = catalog
        let choices = item == nil ? models : (catalog?.selectableTurnModels ?? [])
        self.models = choices
        _selectedModel = State(
            initialValue: model.flatMap { choices.contains($0) ? $0 : nil }
                ?? (item == nil ? choices.first ?? "" : ""))
        _selected = State(initialValue: targets.first?.id ?? "")
        self.item = item
        _permissions = State(initialValue: item?.permissions ?? .init())
        self.isCurrent = isCurrent
        self.done = done
    }
    @State private var selected: String
    @State private var inspection: (id: String, checkout: CodeSessionsClient.Checkout)?
    @State private var inspectionFailed = false
    @State private var retryInspection = UUID()
    private var localTarget: CodeCapabilities.Target? {
        guard item == nil else { return nil }
        return targets.first { $0.id == selected && $0.local == true }
    }
    private var checkout: CodeSessionsClient.Checkout? {
        localTarget?.id == inspection?.id ? inspection?.checkout : nil
    }
    @State private var allowDebug = false
    @State private var permissions: CodeSession.Permissions

    private var sessionSupported: Bool {
        api.isPaired && item?.routine == nil && catalog?.sessionPermissions == true
    }

    private var tools: [String] {
        guard sessionSupported else { return [] }
        return catalog?.approvalTools(for: item?.targetId ?? selected) ?? []
    }

    private var canDebug: Bool {
        api.isPaired && catalog?.allowsAgentDebug(targetId: item?.targetId ?? selected, task: item) == true
    }

    @State private var selectedModel: String
    @State private var reasoning = CodeReasoningPreferences()
    private var effortModel: String {
        selectedModel.isEmpty ? (model ?? catalog?.model ?? "") : selectedModel
    }
    private var effort: CodeReasoning? {
        reasoning.parameter(for: effortModel, in: catalog, previous: item)
    }
    @State private var text = ""
    @State private var requestID = UUID()
    @State private var submitting = false
    @State private var failure: String?
    @State private var refreshRequired = false
    @FocusState private var focused: Bool

    public var body: some View {
        NavigationStack {
            Form {
                if let item {
                    Section("Session") {
                        Text(item.title).font(.headline)
                        LabeledContent("Branch", value: item.branch)
                        LabeledContent("Host", value: item.host)
                    }
                } else {
                    Section("Destination") {
                        if let target = targets.first(where: { $0.id == selected }) {
                            if targets.count > 1 {
                                Menu {
                                    Picker("Repository", selection: $selected) {
                                        ForEach(targets) { choice in
                                            Text(verbatim: "\(choice.name) · \(choice.branch) · \(choice.host)")
                                                .tag(choice.id)
                                        }
                                    }
                                    .pickerStyle(.inline)
                                } label: {
                                    LabeledContent("Repository") {
                                        HStack {
                                            Text(verbatim: target.name)
                                                .lineLimit(2).truncationMode(.middle)
                                            Image(systemName: "chevron.up.chevron.down").font(.caption2)
                                        }
                                    }
                                }
                                .accessibilityIdentifier("code.repository")
                            } else {
                                LabeledContent("Repository", value: target.name)
                            }
                            LabeledContent("Base branch", value: target.branch)
                            LabeledContent("Host", value: target.host)
                            if target.local == true {
                                checkoutDetails
                            }
                        }
                    }
                }
                Section("Task") {
                    CodeModelPicker(
                        model: Binding(
                            get: { effortModel },
                            set: { selectedModel = models.contains($0) ? $0 : "" }
                        ),
                        models: models, choices: $reasoning, catalog: catalog, previous: item,
                        identifier: item == nil ? "code.model" : "code.turnModel",
                        onPresent: { focused = false })
                    if canDebug || !tools.isEmpty {
                        CodeDebugPermissions(allowed: $allowDebug, permissions: $permissions,
                                             sessionSupported: sessionSupported, canDebug: canDebug, tools: tools,
                                             onPresent: { focused = false })
                    }
                    TextField("Describe the change or checks to run", text: $text, axis: .vertical)
                        .lineLimit(4...12).focused($focused)
                }
                if let failure { Text(failure).foregroundStyle(.secondary) }
            }
            .formStyle(.grouped)
            .disabled(submitting || refreshRequired)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(item == nil ? "New session" : "Request changes")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(refreshRequired ? "Refresh" : "Cancel") { done(nil) }.disabled(submitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await submit() }
                    } label: {
                        if submitting { ProgressView() } else { Text("Send") }
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(
                        submitting || refreshRequired || (item == nil && selected.isEmpty)
                            || (localTarget != nil && checkout == nil)
                            || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .interactiveDismissDisabled(submitting || refreshRequired || !text.isEmpty)
            #if os(macOS)
                .formStyle(.grouped)
                .frame(minWidth: 460, minHeight: 380)
            #endif
            .onAppear { focused = true }
            .task(id: selected + ":" + retryInspection.uuidString) { await inspect() }
            .onChange(of: selectedModel) { resetConsent() }
            .onChange(of: effort) { resetConsent() }
            .onChange(of: selected) { permissions = .init(); resetConsent() }
            .onChange(of: canDebug) { resetConsent() }
            .onChange(of: permissions) { requestID = UUID() }
            .onChange(of: allowDebug) { requestID = UUID() }
            .onChange(of: text) { requestID = UUID() }
        }
    }

    private func resetConsent() {
        allowDebug = false
        requestID = UUID()
    }

    @ViewBuilder private var checkoutDetails: some View {
        if let checkout {
            LabeledContent("New worktree", value: String(checkout.base.prefix(10))).monospacedDigit()
            if checkout.changed == 0 {
                Label("Working tree clean", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            } else {
                DisclosureGroup("Local changes (\(checkout.changed))") {
                    Text("These edits stay in the original folder. The task starts from the commit above.")
                    ForEach(checkout.paths.indices, id: \.self) { index in
                        Text(verbatim: checkout.paths[index]).font(.caption.monospaced())
                    }
                    if checkout.paths.count < checkout.changed { Text("Some paths omitted.") }
                }
            }
            Label(
                checkout.check
                    ? "Only approved checks run on this host. Direct shell access and restore are unavailable."
                    : "This host does not allow checks, direct shell access or restore.",
                systemImage: "lock"
            ).font(.caption).foregroundStyle(.secondary)
        } else if inspectionFailed {
            Text("Couldn’t inspect the branch. Check that the Local Agent is connected.")
        } else {
            ProgressView("Checking local repository…")
        }
        if checkout != nil || inspectionFailed {
            Button("Refresh checkout", systemImage: "arrow.clockwise") {
                inspection = nil
                retryInspection = UUID()
                requestID = UUID()
            }
        }
    }

    private func inspect() async {
        inspection = nil
        inspectionFailed = false
        guard let target = localTarget, isCurrent() else { return }
        do {
            let result = try await api.inspect(target)
            guard !Task.isCancelled, isCurrent(), target.id == selected else { return }
            inspection = (target.id, result)
        } catch {
            if !Task.isCancelled { inspectionFailed = true }
        }
    }

    private func submit() async {
        guard !submitting, !refreshRequired, isCurrent(), localTarget == nil || checkout != nil,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        submitting = true
        defer { submitting = false }
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let result: CodeSession
            if let item {
                result = try await api.turn(
                    item, prompt: prompt, model: selectedModel.isEmpty ? nil : selectedModel,
                    reasoningEffort: effort, capabilities: catalog, allowDebug: canDebug && allowDebug,
                    permissions: sessionSupported ? permissions : nil, requestId: requestID)
            } else {
                result = try await api.create(
                    targetId: selected, prompt: prompt,
                    model: models.count > 1 ? selectedModel : nil, reasoningEffort: effort,
                    expectedBase: checkout?.base, capabilities: catalog,
                    allowDebug: canDebug && allowDebug, permissions: sessionSupported ? permissions : nil,
                    requestId: requestID)
            }
            guard isCurrent(), !Task.isCancelled else { return }
            done(result)
        } catch NetworkError.httpError(409, _), NetworkError.apiError(409, _, _) {
            if localTarget != nil {
                failure = "The checkout changed. Review the latest commit before sending."
                inspection = nil
                retryInspection = UUID()
                resetConsent()
            } else {
                refreshRequired = true
                failure = "This session changed. Refresh it before sending another request."
            }
        } catch {
            refreshRequired = codeDenied(error)
            failure =
                refreshRequired
                ? codeUnavailable : "No confirmation received. Retry without editing to resend the same request."
        }
    }
}
