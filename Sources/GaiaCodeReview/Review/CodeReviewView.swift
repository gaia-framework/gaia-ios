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

    private var awaitingApproval: Bool {
        item.attentionReason == "approval" || (item.state == "running" && item.approval != nil)
    }

    private var awaitingAnswer: Bool {
        item.attentionReason == "question" || (["running", "review"].contains(item.state) && item.question != nil)
    }

    private var presentation: (String, String) {
        if item.state == "stopping" { return ("Stopping", "hourglass") }
        if item.state == "stopped" { return ("Stopped", "stop.circle") }
        if awaitingApproval { return ("Approval requested", "shield.lefthalf.filled") }
        if awaitingAnswer { return ("Question", "questionmark.bubble") }
        if item.hasFailedChecks { return ("Checks failed", "exclamationmark.triangle") }
        if item.compaction?.state == "compacting" { return ("Compacting context", "text.alignleft") }
        return switch item.state {
        case "queued": ("Queued", "clock")
        case "running": ("Running", "play.circle")
        case "failed": ("Task failed", "exclamationmark.triangle")
        case "blocked": ("Needs attention", "exclamationmark.circle")
        case "review": ("Completed", "checkmark.circle")
        default: (item.state.capitalized, "doc.text")
        }
    }

    public var body: some View {
        #if os(iOS)
        HStack(spacing: 5) {
            Image(systemName: presentation.1).foregroundStyle(symbolColor).accessibilityHidden(true)
            Text(presentation.0).foregroundStyle(Color.primary)
        }
        .font(.footnote.weight(.medium))
        #else
        Label(presentation.0, systemImage: presentation.1)
            .font(.caption.weight(.medium))
            .foregroundStyle(item.isActive ? Color.accentColor : Color.secondary)
        #endif
    }

    #if os(iOS)
    private var symbolColor: Color {
        switch item.state {
        case "stopped", "stopping": return .secondary
        case "failed": return .red
        case "blocked": return .orange
        default:
            if awaitingApproval || awaitingAnswer { return .orange }
            if item.hasFailedChecks { return .red }
            return item.state == "review" ? .green : .accentColor
        }
    }
    #endif
}

#if os(macOS)
/// Match the patch's full-row control. A grouped Mac form otherwise only
/// makes the small disclosure indicator reliably clickable.
private struct ReviewDetailsStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .frame(width: 10)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    configuration.label
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded {
                VStack(alignment: .leading, spacing: 10) { configuration.content }
                    .padding(.leading, 16)
            }
        }
    }
}
#endif

public struct CodeReviewView: View {
    let api: CodeSessionsClient
    let id: String
    let catalog: CodeCapabilities
    let isCurrent: () -> Bool
    let sessionChanged: (CodeSession?) -> Void
    let workspace: CodeWorkspaceClient?
    let refreshID: UUID?
    let isInspector: Bool
    let reviewPresented: Bool
    let checksOnly: Bool
    @State private var presentedVersion: Int?
    let showsTaskControls: Bool
    let submittedTurn: CodeSession?
    let requestChanges: (() -> Void)?
    @StateObject private var organization: CodeOrganizationViewModel
    @State private var anchor: CommentAnchor?
    @Environment(\.scenePhase) private var phase
    @State private var item: CodeSession?
    @State private var failure: String?
    @State private var editing = false
    @State private var confirmingStop: CodeSession?
    @State private var stopping = false
    @State private var stopRequest = UUID()
    @State private var followUp = CodeFollowUpDraft()
    @State private var reload = UUID()
    @State private var decision: CodeAction?
    @Binding private var requestedRetry: CodeSession?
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
        refreshID: UUID? = nil, isInspector: Bool = false, reviewPresented: Bool = true, checksOnly: Bool = false,
        isCurrent: @escaping () -> Bool = { true },
        submittedTurn: CodeSession? = nil, requestChanges: (() -> Void)? = nil, showsTaskControls: Bool = true,
        organization: CodeOrganizationViewModel? = nil, requestedRetry: Binding<CodeSession?> = .constant(nil),
        sessionChanged: @escaping (CodeSession?) -> Void = { _ in /* Standalone views have no parent list to update. */ }
    ) {
        self.api = api
        self.workspace = workspace
        self.refreshID = refreshID
        self.isInspector = isInspector
        self.reviewPresented = reviewPresented
        self.checksOnly = checksOnly
        self.showsTaskControls = showsTaskControls
        self.submittedTurn = submittedTurn
        self.requestChanges = requestChanges
        self.id = id
        self.catalog = catalog
        self.isCurrent = isCurrent
        self.sessionChanged = sessionChanged
        _requestedRetry = requestedRetry
        _organization = StateObject(wrappedValue: organization ?? CodeOrganizationViewModel())
    }

    // A macOS List can retain the height of the loading row after an
    // asynchronous patch arrives. A grouped form measures the live content.
    @ViewBuilder private func reviewContainer<Content: View>(@ViewBuilder rows: () -> Content) -> some View {
        #if os(macOS)
            Form(content: rows).formStyle(.grouped)
                .scrollContentBackground(workspace != nil || isInspector ? .hidden : .automatic)
        #else
            if workspace != nil {
                // Use the same canvas as Activity and Discuss. Grouped cells
                // need a secondary surface to stay distinct in light mode.
                List {
                    rows().listRowBackground(Color(uiColor: .secondarySystemBackground))
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            } else {
                List(content: rows)
            }
        #endif
    }

    private var reviewList: some View {
        ScrollViewReader { reader in
            reviewRows(reader)
        }
    }

    private func reviewRows(_ reader: ScrollViewProxy) -> some View {
        reviewContainer {
            if let failure {
                Text(failure)
                Button("Refresh session") { reload = UUID() }
            }
            // Keep detail loading and verification active on every pane. Defer the
            // diff and hosted checks until requested, then retain their state
            // through tab switches for the lifetime of this revision.
            if let item, reviewPresented || presentedVersion == item.version || failure != nil
                || verification == .changed || verification == .offline {
                let diffFirst = isInspector && catalog.canReview && item.state == "review"
                    && item.review?.hasVerifiedChanges == true && verification == .current && failure == nil
                if !diffFirst { sessionInformation(item) }
                if failure == nil, catalog.failureRecovery == true, item.currentFailure != nil {
                    Section("Recovery") {
                        CodeFailureRecovery(item, api: api, catalog: catalog, organization: organization,
                            changes: { reader.scrollTo(item.version, anchor: .top) },
                            followUp: verification == .current ? continueTask : nil,
                            retry: availableActions?.contains(.rerun) == true ? { decision = .rerun } : nil)
                    }
                }
                if api.isPaired, catalog.canReview, let captures = item.debugEvidence, !captures.isEmpty {
                    Section("Debugger captures") {
                        ForEach(rows(Array(captures.prefix(8)), group: "debug-evidence")) { row in
                            DebugEvidenceView(evidence: row.value)
                        }
                    }
                }
                if catalog.canReview, let review = item.review {
                    reviewSections(review, diffFirst: diffFirst)
                }
                if diffFirst { sessionInformation(item) }
                sessionHistory(item)
                sessionActions(item)
            }
        }
    }

    @ViewBuilder
    private func sessionHistory(_ item: CodeSession) -> some View {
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
            Section("Review notes") {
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
    }

    private func continueTask() {
        if let requestChanges { requestChanges() }
        else if item?.isChat == true { editing = true }
        else { followUp.focusRequest = UUID() }
    }

    @ViewBuilder
    private func sessionActions(_ item: CodeSession) -> some View {
        let actions = failure == nil ? availableActions ?? [] : []
        let manual = actions.filter { $0 != .rerun }
        let checks = !checksOnly && catalog.supportsHostedChecks(item)
        if item.state == "blocked", !manual.isEmpty {
            Section("Recovery") { decisionButtons(manual) }
        } else if !manual.isEmpty || item.githubPullRequestURL != nil || item.commitSha != nil {
            Section {
                Menu {
                    if let url = item.githubPullRequestURL {
                        Link("View PR #\(url.lastPathComponent) on GitHub", destination: url)
                    }
                    if item.commitSha != nil || item.pullRequest != nil {
                        Button("Publication details", systemImage: "info.circle") { showingPublication = true }
                    }
                    if !manual.isEmpty {
                        Divider()
                        decisionButtons(manual)
                    }
                } label: {
                    Label("Git and review", systemImage: "ellipsis.circle")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("code.review.menu")
                .sheet(isPresented: $showingPublication) {
                    NavigationStack {
                        Form {
                            PublicationStatus(session: item, paired: api.isPaired)
                        }
                        .formStyle(.grouped)
                        .navigationTitle("Publication details")
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showingPublication = false }
                            }
                        }
                    }
                    #if os(macOS)
                    .frame(minWidth: 420, minHeight: 320)
                    #endif
                }
            }
        }
        if checks, let sha = item.pushed {
            HostedChecksSection(api: api, item: item, sha: sha, showsCommit: item.commitSha != sha)
                .id([item.id, sha])
        }
        if (workspace != nil || item.isChat && catalog.allowsChat) && showsTaskControls && catalog.canCreate && failure == nil {
            if item.canStop {
                Button(role: .destructive) {
                    confirmingStop = item
                } label: {
                    Label(stopping ? "Stopping…" : "Stop task", systemImage: "stop.circle")
                }
                .buttonStyle(.bordered)
                .disabled(stopping)
            } else if item.canContinue && verification == .current && !(catalog.failureRecovery == true && item.currentFailure != nil) {
                Button {
                    if let requestChanges { requestChanges() } else { editing = true }
                } label: {
                    Label(item.isChat ? "Continue chat" : "Request changes", systemImage: "arrow.turn.up.right")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }
    }

    @State private var showingPublication = false

    private func decisionButtons(_ actions: [CodeAction]) -> some View {
        ForEach(actions) { action in
            Button(action.title, systemImage: action.symbol) { decision = action }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("code.review.\(action.rawValue)")
        }
    }

    private var reviewPanes: some View {
        reviewList
            .opacity(checksOnly ? 0 : 1)
            .allowsHitTesting(!checksOnly)
            .accessibilityHidden(checksOnly)
            .overlay {
                // Reuse the existing verified snapshot and decision sheet. Keep
                // the diff mounted so returning to Changes preserves its state.
                if checksOnly, let item, catalog.canReview {
                    reviewContainer {
                        if let review = item.review {
                            Section("Workspace checks") {
                                workspaceChecks(review, canRun: failure == nil && availableActions?.contains(.rerun) == true)
                            }
                        } else {
                            Label("Waiting for check results", systemImage: "clock")
                                .foregroundStyle(.secondary)
                        }
                        if catalog.supportsHostedChecks(item), let sha = item.pushed {
                            HostedChecksSection(api: api, item: item, sha: sha, showsCommit: true).id([item.id, sha])
                        }
                    }
                }
            }
    }

    private var sessionContent: some View {
        reviewPanes
            // A recycled list cell can keep its spinner animating after the session opens.
            .overlay {
                if item == nil, failure == nil {
                    ProgressView("Opening session…").padding()
                } else if !reviewPresented, presentedVersion != item?.version, verification == .checking, failure == nil {
                    verificationMessage
                }
            }
            .onChange(of: reviewPresented ? item?.version : nil, initial: true) {
                if reviewPresented { presentedVersion = item?.version }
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
    }

    private struct DetailUpdate: Equatable {
        let version: Int
        let related: [CodeSession.RelatedTask]?
    }

    private var verifiedReview: some View {
        sessionContent
            .refreshable { reload = UUID() }
            .onChange(of: failure == nil && verification == .current
                      ? item.map { DetailUpdate(version: $0.version, related: $0.relatedTasks) } : nil, initial: true) {
                sessionChanged(failure == nil && verification == .current ? item : nil)
            }
            .task(id: verificationKey) {
                if verificationKey != nil, let item { await checkWorktree(item) }
            }
            .onChange(of: refreshID) { reload = UUID() }
            .onChange(of: requestedRetry?.version) {
                guard let request = requestedRetry else { return }
                requestedRetry = nil
                guard isCurrent(), let item, item.id.utf8.elementsEqual(request.id.utf8),
                      item.version == request.version, let occurrence = request.currentFailure,
                      item.currentFailure?.id.utf8.elementsEqual(occurrence.id.utf8) == true,
                      availableActions?.contains(.rerun) == true, failure == nil else {
                    reload = UUID()
                    return
                }
                decision = .rerun
            }
            .onChange(of: organization.refreshNeeded) { reload = UUID() }
            .task(id: phase == .active && catalog.failureRecovery == true && catalog.projects == true
                    && item?.currentFailure != nil ? reload : nil) {
                if phase == .active, catalog.failureRecovery == true, catalog.projects == true,
                   item?.currentFailure != nil { await organization.load(api: api) }
            }
    }

    private var activeReview: some View {
        verifiedReview
            .onChange(of: failure == nil && item != nil ? submittedTurn?.version : nil, initial: true) {
                // Wait for the authorized detail before applying a retained receipt.
                guard let receipt = submittedTurn, let item, isCurrent(), failure == nil,
                      receipt.id.utf8.elementsEqual(id.utf8), receipt.id.utf8.elementsEqual(item.id.utf8),
                      acceptsReceipt(receipt, after: item),
                      receipt.supersedes(item) else { return }
                accept(receipt)
                reload = UUID()
            }
            .task(id: phase == .active && !editing && !stopping && decision == nil ? reload : nil) {
                guard phase == .active && !editing && !stopping && decision == nil else { return }
                await observe()
            }
    }

    public var body: some View {
        activeReview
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
            .onChange(of: failure == nil && catalog.canCreate ? item?.version : nil) {
                guard let confirmingStop else { return }
                if failure != nil || !catalog.canCreate || item?.permitsStopConfirmed(for: confirmingStop) != true {
                    self.confirmingStop = nil
                }
            }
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
                    CodePrompt(api: api, targets: item.isChat ? catalog.targets : [], item: item,
                               model: item.model, catalog: catalog, isCurrent: isCurrent)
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
            if workspace == nil, !api.isPaired, failure == nil, let link = CodeHandoff(item.id), link.id == item.id {
                OpenCodeClient(link: link, webOrigin: catalog.webOrigin)
            }
            DisclosureGroup {
                if !item.isChat {
                    LabeledContent("Repository", value: item.repository)
                    LabeledContent("Branch", value: item.branch)
                }
                LabeledContent("Host", value: item.host)
                if let routine = item.routine { LabeledContent("Routine", value: routine.name) }
                if item.routine?.kind == "checks" {
                    LabeledContent("Model", value: "No model · checks only")
                } else if workspace != nil {
                    LabeledContent("Session model") {
                        Text(verbatim: CodeModelName.menuTitle(item.model, choices: catalog.selectableModels))
                            .help(item.model)
                            .accessibilityValue(Text(verbatim: item.model))
                    }
                } else {
                    LabeledContent("Model", value: item.model)
                }
                if item.github != true, let commit = item.commitSha {
                    LabeledContent("Commit", value: commit).textSelection(.enabled)
                }
                if item.github != true || item.commitSha == nil, let destination = item.destination {
                    LabeledContent("Destination", value: destination)
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.isChat ? "Chat · No repository" : "\(item.repository) / \(item.branch)").font(.callout.weight(.medium))
                        .lineLimit(2).truncationMode(.middle)
                    Text(verbatim: item.host).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            #if os(macOS)
            .disclosureGroupStyle(ReviewDetailsStyle())
            #endif
            if let message = item.message {
                if isInspector {
                    DisclosureGroup("Session summary") { CodeMessage(message) }
                } else {
                    CodeMessage(message)
                }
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
        if item?.checkConfigured == false && review.checks.isEmpty {
            Label("No check configured", systemImage: "minus.circle")
        } else if verification == .changed {
            ReviewCheckResults(review, context: .changed)
        } else if verification == .current && failure == nil && item?.state == "review" {
            ReviewCheckResults(review, context: .current(canRerun: canRun))
        } else {
            ReviewCheckResults(review, context: .saved)
        }
        if canRun && (checksOnly || item?.currentFailure == nil || catalog.failureRecovery != true) {
            Button {
                decision = .rerun
            } label: {
                let checkTitle = review.checkStatus == .noResults ? "Run checks" : "Rerun checks"
                Label(item?.state == "failed" ? "Retry check" : checkTitle, systemImage: "arrow.clockwise")
            }
        }
    }

    private func acceptsReceipt(_ receipt: CodeSession, after previous: CodeSession) -> Bool {
        if previous.isChat, !receipt.isChat {
            return catalog.allowsChat && catalog.target(id: receipt.targetId) != nil
        }
        return receipt.targetId.map({ Data($0.utf8) }) == previous.targetId.map({ Data($0.utf8) })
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
                if let snapshot = item, snapshot.version == result.version, isCurrent() {
                    failure = nil
                    item = snapshot.updatingRelatedTasks(from: result)
                } else {
                    accept(result)
                }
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

    private func stop(_ requested: CodeSession) async {
        guard let item, item.permitsStopConfirmed(for: requested), !stopping,
              failure == nil, catalog.canCreate, isCurrent() else { return }
        stopping = true
        defer { stopping = false }
        do {
            let result = try await api.stop(item, requestId: stopRequest)
            guard result.acknowledgesStop(of: item) else {
                throw NetworkError.invalidResponse
            }
            accept(result)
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
    let onInteraction: () -> Void
    let done: (CodeSession?) -> Void
    let voiceTask: ((CodeSpeech.NewTask) -> Void)?
    private var requiresAttachment = false
    private let chat: CodeChatBinding?

    public init(attaching session: CodeSession, api: CodeSessionsClient, catalog: CodeCapabilities,
                draft: String, done: @escaping (CodeSession?) -> Void) {
        self.init(api: api, targets: catalog.targets, item: session, model: session.model, catalog: catalog, done: done)
        requiresAttachment = true
        _text = State(initialValue: draft)
        _selected = State(initialValue: "")
    }

    public init(
        api: CodeSessionsClient, targets: [CodeCapabilities.Target], item: CodeSession?, model: String? = nil,
        models: [String] = [], catalog: CodeCapabilities? = nil,
        chat: CodeChatBinding? = nil, draftText: String = "",
        voiceTask: ((CodeSpeech.NewTask) -> Void)? = nil,
        isCurrent: @escaping () -> Bool = { true },
        onInteraction: @escaping () -> Void = { /* Only embedded editors need to notify a host. */ },
        done: @escaping (CodeSession?) -> Void
    ) {
        self.api = api
        self.targets = targets
        self.voiceTask = voiceTask
        self.chat = chat
        _text = State(initialValue: draftText)
        self.model = model
        self.catalog = catalog
        let choices = item == nil ? models : (catalog?.selectableTurnModels ?? [])
        self.models = choices
        _selectedModel = State(
            initialValue: model.flatMap { choices.contains($0) ? $0 : nil }
                ?? (item == nil ? choices.first ?? "" : ""))
        let startInChat = catalog?.allowsChat == true && (item == nil || item?.isChat == true)
        let initial = startInChat || chat != nil ? nil : targets.first
        _selected = State(initialValue: initial?.id ?? "")
        _workspaceChoices = State(initialValue: TaskWorkspaceSelection(target: initial))
        self.item = item
        _permissions = State(initialValue: item?.permissions ?? .init())
        self.isCurrent = isCurrent
        self.onInteraction = onInteraction
        self.done = done
    }
    @State private var selected: String
    @State private var branchName = ""
    @State private var workspaceChoices = TaskWorkspaceSelection()
    @State private var workspaceExpanded = false
    private struct InspectionKey: Equatable {
        let target: Data
        let branch: Data
        let retry: UUID
    }
    @State private var inspection: (key: InspectionKey, checkout: CodeSessionsClient.Checkout)?
    @State private var inspectionFailed = false
    @State private var checkoutWarning: String?
    @State private var retryInspection = UUID()
    private var chatAvailable: Bool {
        chat == nil && catalog?.allowsChat == true && (item == nil || item?.isChat == true)
    }
    private var chatSelected: Bool { chatAvailable && selected.isEmpty }
    private var attaching: Bool { item?.isChat == true && !selected.isEmpty }
    private var destination: CodeCapabilities.Target? {
        guard item == nil || item?.isChat == true, !selected.isEmpty else { return nil }
        return targets.first { $0.id.utf8.elementsEqual(selected.utf8) }
    }
    private var localTarget: CodeCapabilities.Target? {
        destination.flatMap { $0.local == true ? $0 : nil }
    }
    private var validSelection: Bool {
        if let chat, item != nil || api.isPaired || (chat.draftID != nil && catalog?.chatDelegation != true) { return false }
        if requiresAttachment && !attaching { return false }
        guard selectedModel.isEmpty || models.contains(selectedModel) else { return false }
        if item?.isChat == true && !chatAvailable { return false }
        if chatSelected || (item != nil && !attaching) { return true }
        return destination != nil && (workspaceChoices.mode != .full || api.isPaired)
            && (catalog?.permits(taskWorkspace, on: selected) ?? true)
    }
    private var checkout: CodeSessionsClient.Checkout? {
        localTarget != nil && inspectionKey == inspection?.key ? inspection?.checkout : nil
    }
    private var inspectionKey: InspectionKey {
        let branch = workspaceChoices.base ?? localTarget?.branch ?? ""
        return InspectionKey(target: Data(selected.utf8), branch: Data(branch.utf8), retry: retryInspection)
    }
    @State private var allowDebug = false
    @State private var permissions: CodeSession.Permissions

    private var sessionSupported: Bool {
        !chatSelected && !attaching && api.isPaired && item?.routine == nil && catalog?.sessionPermissions == true
            && item?.accessMode != "read" && workspaceChoices.mode != .read
    }

    private var tools: [String] {
        guard sessionSupported else { return [] }
        return catalog?.approvalTools(for: item?.targetId ?? selected) ?? []
    }

    private var canDebug: Bool {
        !chatSelected && !attaching && api.isPaired && workspaceChoices.mode != .read
            && catalog?.allowsAgentDebug(targetId: item?.targetId ?? selected, task: item) == true
    }

    @State private var selectedModel: String
    @State private var reasoning = CodeReasoningPreferences()
    @State private var media = CodeAttachmentDraft()
    @State private var delegation: CodeDelegation?
    @State private var agentWorkspace: CodeAgentWorkspace?

    private var supportedDelegation: [CodeDelegation] {
        item == nil && !chatSelected && workspaceChoices.mode != .read ? catalog?.supportedDelegation ?? [] : []
    }

    private var workspaces: [CodeAgentWorkspace] {
        item == nil ? catalog?.agentWorkspaces(targetID: selected, delegation: delegation) ?? [] : []
    }

    private var confirmedWorkspace: CodeAgentWorkspace? {
        agentWorkspace.flatMap { workspaces.contains($0) ? $0 : nil }
    }

    private var agentOptions: some View {
        let mode = Binding<CodeDelegation?>(
            get: { delegation },
            set: { current in
                if delegation == nil || current == nil {
                    agentWorkspace = catalog?.defaultAgentWorkspace(targetID: selected, delegation: current)
                }
                delegation = current
                resetConsent()
            })
        return CodeDelegationPicker(
            selection: mode, workspace: $agentWorkspace, modes: supportedDelegation,
            workspaces: workspaces, local: localTarget != nil)
            .onChange(of: workspaces) {
                if let agentWorkspace, !workspaces.contains(agentWorkspace) { self.agentWorkspace = nil }
            }
            .onChange(of: agentWorkspace) { requestID = UUID() }
    }

    private var mediaKinds: Set<CodeAttachment.Kind> {
        if chatSelected || attaching { return [] }
        return catalog?.attachmentKinds(for: effortModel) ?? []
    }

    private var validDraft: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.utf16.count <= 4000 && media.ready(for: mediaKinds)
    }

    private var effortModel: String {
        selectedModel.isEmpty ? (model ?? catalog?.model ?? "") : selectedModel
    }
    private var effort: CodeReasoning? {
        reasoning.parameter(for: effortModel, in: catalog, previous: item)
    }

    private var taskWorkspace: CodeTaskWorkspace {
        .init(expectedBase: checkout?.base, branchName: branchName,
              delegation: delegation, agentWorkspace: confirmedWorkspace,
              baseBranch: workspaceChoices.base, accessMode: workspaceChoices.mode,
              additionalTargetIds: workspaceChoices.additional)
            .usingBranchCatalog(workspaceChoices.branchChoices)
    }

    private var voiceOptions: CodeSpeech.NewTask? {
        guard api.isPaired, item == nil, !submitting, !refreshRequired, !media.occupied,
              !allowDebug, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              validSelection, !effortModel.isEmpty, workspaceChoices.mode != .full,
              localTarget == nil || checkout != nil else { return nil }
        let level: String?
        if case .level(let selected)? = effort { level = selected } else { level = nil }
        return CodeSpeech.NewTask(
            targetId: selected, model: effortModel, reasoningEffort: level,
            permissions: sessionSupported ? permissions : nil, workspace: taskWorkspace
        )
    }
    @State private var text = ""
    @State private var requestID = UUID()
    @State private var submitting = false
    @State private var failure: String?
    @State private var refreshRequired = false
    @FocusState private var focused: Bool

    public var body: some View {
        NavigationStack {
            requestForm
        }
    }

    private var requestForm: some View {
        formObservingCapabilities
            .onChange(of: workspaceChoices) {
                if workspaceChoices.mode == .read {
                    delegation = nil
                    agentWorkspace = nil
                }
                permissions = .init()
                resetConsent()
                failure = nil
                onInteraction()
            }
            .onChange(of: permissions) { requestID = UUID() }
            .onChange(of: allowDebug) { requestID = UUID() }
            .onChange(of: branchName) {
                requestID = UUID()
                failure = nil
                checkoutWarning = nil
                onInteraction()
            }
            .onChange(of: workspaceChoices.base) { checkoutWarning = nil }
            .onChange(of: checkoutWarning) {
                if checkoutWarning != nil { focused = false }
            }
            .onChange(of: text) {
                requestID = UUID()
                onInteraction()
            }
    }

    private var formObservingCapabilities: some View {
        formObservingSelections
            .onChange(of: destination?.id) {
                if destination == nil { selected = "" }
                branchName = ""
                workspaceExpanded = false
                checkoutWarning = nil
                workspaceChoices = TaskWorkspaceSelection(target: destination)
                delegation = nil
                agentWorkspace = nil
                permissions = .init()
                resetConsent()
            }
            .onChange(of: models) {
                guard !models.contains(selectedModel) else { return }
                selectedModel = item == nil ? models.first ?? "" : ""
                resetConsent()
            }
            .onChange(of: canDebug) { resetConsent() }
    }

    private var formObservingSelections: some View {
        sessionForm
            .onChange(of: selectedModel) { resetConsent() }
            .onChange(of: supportedDelegation) {
                if let delegation, !supportedDelegation.contains(delegation) { self.delegation = nil }
            }
            .onChange(of: media.ids) {
                requestID = UUID()
                failure = nil
                onInteraction()
            }
            .onChange(of: effort) { resetConsent() }
    }

    private var sessionForm: some View {
        promptForm
            .onAppear {
                #if os(iOS)
                // Keep the destination visible when an iPad sheet opens. A docked
                // keyboard can consume most of the sheet in landscape.
                if chat != nil || (item == nil && UIDevice.current.userInterfaceIdiom == .pad) { return }
                // The call catalog may still be loading. Focusing the draft
                // here would bring up the keyboard over Start with voice.
                focused = item != nil || !api.isPaired
                #else
                focused = item != nil || !api.isPaired || voiceTask == nil
                #endif
            }
            .task(id: inspectionKey) { await inspect() }
    }

    private var promptForm: some View {
        Form {
            if let item, !item.isChat {
                Section("Session") {
                    Text(item.title).font(.headline)
                    LabeledContent("Branch", value: item.branch)
                    LabeledContent("Host", value: item.host)
                }
            } else {
                destinationSection
            }
            taskSection
            if let failure { Text(failure).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
        .disabled(submitting || refreshRequired)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(promptTitle)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            #if os(iOS)
            // Keep the dismiss action clear of the prompt and the keyboard.
            if item == nil && focused && UIDevice.current.userInterfaceIdiom == .phone {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Hide keyboard", systemImage: "keyboard.chevron.compact.down") {
                        focused = false
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("code.prompt.hideKeyboard")
                }
            }
            #endif
            ToolbarItem(placement: .cancellationAction) {
                Button(refreshRequired ? "Refresh" : "Cancel") { done(nil) }.disabled(submitting)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await submit() }
                } label: {
                    if submitting { ProgressView() } else { Text(chat == nil ? "Send" : "Start") }
                }
                .accessibilityIdentifier(chat == nil ? "code.prompt.send" : "chat.code.start")
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(
                    submitting || refreshRequired || !validSelection
                        || (localTarget != nil && checkout == nil)
                        || !validDraft)
            }
        }
        .interactiveDismissDisabled(submitting || refreshRequired || !text.isEmpty || !branchName.isEmpty || media.occupied)
        #if os(macOS)
            .frame(minWidth: 460, idealWidth: item == nil ? 560 : nil,
                   minHeight: 380, idealHeight: item == nil ? 520 : nil)
        #endif
    }

    private var promptTitle: String {
        if let chat { return chat.draftID == nil ? "New coding task" : "Review coding task" }
        if requiresAttachment { return "Choose repository" }
        guard let item else { return "New session" }
        return item.isChat ? "Continue chat" : "Request changes"
    }

    private var destinationSection: some View {
        Section("Destination") {
            if chat != nil {
                Text("Code receives your task and attached files. Chat history stays in Assistant.")
                    .font(.callout).foregroundStyle(Color.primary.opacity(0.72))
            }
            if targets.isEmpty, catalog?.canManageRepositories == true {
                LabeledContent("Repository", value: chatSelected && !requiresAttachment ? "None · Chat only" : "None connected")
            } else if targets.count > 6 {
                RepositoryPicker(targets: targets, selection: $selected, allowsChat: chatAvailable && !requiresAttachment) {
                    focused = false
                }
            } else if chatAvailable || targets.count > 1 || destination == nil {
                repositoryMenu
            } else if let target = destination {
                LabeledContent("Repository", value: target.name)
            }
            if let catalog, catalog.canManageRepositories {
                CodeRepositoryButton(api: api, catalog: catalog) { selected = $0 }
            }
            if chatSelected {
                Text(requiresAttachment ? "Select a repository and send a message to connect this chat."
                     : "Ask a question without giving access to files or commands. You can choose a repository later.")
                    .font(.callout).foregroundStyle(Color.primary.opacity(0.72))
                if let suggestion = item?.suggestedTargetId, let target = catalog?.target(id: suggestion) {
                    Button("Choose \(target.name) · \(target.host)") { selected = target.id }
                        .accessibilityIdentifier("code.repository.suggestion")
                }
            } else if let target = destination {
                if attaching {
                    Label("Sending connects this chat to this repository. To switch later, start a new session.",
                          systemImage: "link").font(.callout).foregroundStyle(.secondary)
                }
                if let catalog, catalog.customBranches == true || target.accessModes != nil
                    || target.baseBranches != nil || target.relatedTargetIds != nil {
                    TaskWorkspaceSettings(api: api, target: target, catalog: catalog, githubURL: api.githubSettingsURL, paired: api.isPaired,
                                          singleRepository: chat != nil,
                                          name: $branchName, choices: $workspaceChoices, expanded: $workspaceExpanded) {
                        focused = false
                    }
                    .id(target.id)
                } else {
                    LabeledContent("Base branch", value: target.branch)
                    if target.local == true {
                        TaskWorkspaceHost(target: target, expanded: $workspaceExpanded) { focused = false }
                    } else {
                        LabeledContent("Host", value: target.host)
                    }
                    if !branchName.isEmpty {
                        Button("Clear unavailable task branch") { branchName = "" }
                    }
                }
                if target.local == true {
                    checkoutDetails
                } else if target.host.localizedCaseInsensitiveContains("managed") {
                    Text("GAIA runs this task in a separate checkout on the server. Your local files stay unchanged.")
                        .font(.callout).foregroundStyle(Color.primary.opacity(0.72))
                }
            }
        }
    }

    private var repositoryMenu: some View {
        TaskFormMenu(title: "Repository", value: chatSelected && !requiresAttachment ? "None · Chat only" : destination?.name ?? "Choose a repository",
                     identifier: "code.repository") {
            Picker("Repository", selection: $selected) {
                if chatAvailable && !requiresAttachment { Text("None · Chat only").tag("") }
                else if destination == nil { Text("Choose a repository").tag("").disabled(true) }
                ForEach(targets) { choice in
                    Text(verbatim: "\(choice.name) · \(choice.branch) · \(choice.host)")
                        .tag(choice.id)
                }
            }
            .pickerStyle(.inline)
        }
        .disabled(targets.isEmpty)
    }

    private var taskSection: some View {
        Section(chatSelected ? "Message" : "Task") {
            if !attaching && !requiresAttachment {
                CodeModelPicker(
                    model: Binding(
                        get: { effortModel },
                        set: { selectedModel = models.contains($0) ? $0 : "" }
                    ),
                    models: models, choices: $reasoning, catalog: catalog, previous: item,
                    identifier: item == nil ? "code.model" : "code.turnModel",
                    allowsKeepingCurrent: item != nil,
                    onPresent: { focused = false })
            }
            if !supportedDelegation.isEmpty {
                agentOptions
            }
            if canDebug || !tools.isEmpty {
                CodeDebugPermissions(allowed: $allowDebug, permissions: $permissions,
                                     sessionSupported: sessionSupported, canDebug: canDebug, tools: tools,
                                     onPresent: { focused = false })
            }
            if item == nil || item?.isChat == true {
                newTaskField
                    .codeImagePaste(media, kinds: mediaKinds, enabled: focused && !submitting)
            } else {
                TextField("Describe the change or checks to run", text: $text, axis: .vertical)
                    .lineLimit(4...12).focused($focused)
                    .codeImagePaste(media, kinds: mediaKinds, enabled: focused && !submitting)
            }
            if text.utf16.count > 4000 {
                Text("Shorten this request to 4,000 characters.").font(.callout)
            }
            CodeAttachmentTray(draft: media, kinds: mediaKinds)
            if !chatSelected, !attaching, catalog?.offersMedia == true {
                CodeAttachmentPicker(draft: media, kinds: mediaKinds, compact: false) {
                    focused = false
                }
            }
            voiceControls
        }
    }

    @ViewBuilder
    private var voiceControls: some View {
        if item == nil, !chatSelected, api.isPaired, let voiceTask {
            Button("Start with voice", systemImage: "headphones") {
                guard isCurrent(), let options = voiceOptions else { return }
                focused = false
                onInteraction()
                voiceTask(options)
            }
            .disabled(voiceOptions == nil)
            .accessibilityIdentifier("voice.new")
            if workspaceChoices.mode == .full {
                Text("Full access requires a written task.").font(.callout).foregroundStyle(.secondary)
            } else if allowDebug {
                Text("One-turn debugging applies only to written requests.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if media.occupied || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Send or clear this draft before starting a voice call.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var newTaskField: some View {
        let hint = Text(chatSelected ? "Ask a question or plan a change" : "Describe the change or checks to run")
        #if os(macOS)
        // A labeled TextField in a grouped Mac form shares a row with its label.
        // Use the entire row for a multiline editor that accepts Return normally.
        TextEditor(text: $text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    hint.foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .focused($focused)
            .accessibilityLabel(hint)
            .accessibilityIdentifier("code.prompt")
        #else
        TextField(text: $text, prompt: hint, axis: .vertical) { hint }
            .labelsHidden()
            .lineLimit(3...8)
            .focused($focused)
            .accessibilityIdentifier("code.prompt")
        #endif
    }

    private func resetConsent() {
        allowDebug = false
        requestID = UUID()
    }

    @ViewBuilder private var checkoutDetails: some View {
        if let checkoutWarning {
            Label(checkoutWarning, systemImage: "exclamationmark.triangle").font(.callout)
        }
        if let checkout {
            let startingCommit = String(checkout.base.prefix(10))
            if workspaceExpanded {
                LabeledContent("Starting commit", value: startingCommit).monospacedDigit()
                    .accessibilityElement(children: .ignore)
                    #if os(macOS)
                    // AppKit exposes LabeledContent as an AXGroup with no separate AXValue.
                    .accessibilityLabel("Starting commit, \(startingCommit)")
                    #else
                    .accessibilityLabel("Starting commit")
                    .accessibilityValue(startingCommit)
                    #endif
                    .accessibilityIdentifier("code.task.checkout")
                if checkout.changed == 0 {
                    Label("No local changes at last check", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                }
            }
            if checkout.changed > 0 {
                DisclosureGroup("Local changes (\(checkout.changed))") {
                    Text("These edits stay in the original folder. The task starts from commit \(startingCommit).")
                    ForEach(checkout.paths.indices, id: \.self) { index in
                        Text(verbatim: checkout.paths[index]).font(.caption.monospaced())
                    }
                    if checkout.paths.count < checkout.changed { Text("Some paths omitted.") }
                }
            }
            if workspaceChoices.mode == .workspace && (workspaceExpanded || !checkout.check) {
                Label(
                    checkout.check
                        ? "Only approved checks run on this host. Direct shell access and restore are unavailable."
                        : "This host does not allow checks, direct shell access or restore.",
                    systemImage: "lock"
                ).font(.caption).foregroundStyle(.secondary)
            }
        } else if inspectionFailed {
            Text("Couldn’t inspect the branch. Check that the Local Agent is connected.")
        } else {
            ProgressView("Checking local repository…")
        }
        if (workspaceExpanded && checkout != nil) || inspectionFailed {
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
        if let base = workspaceChoices.base {
            let candidate = CodeTaskWorkspace(baseBranch: base, accessMode: workspaceChoices.mode)
                .usingBranchCatalog(workspaceChoices.branchChoices)
            guard catalog?.permits(candidate, on: selected) == true else { return }
        }
        let key = inspectionKey
        do {
            let result = try await api.inspect(target, baseBranch: workspaceChoices.base)
            guard !Task.isCancelled, isCurrent(), key == inspectionKey else { return }
            inspection = (key, result)
        } catch {
            if !Task.isCancelled, isCurrent(), key == inspectionKey { inspectionFailed = true }
        }
    }

    private func submit() async {
        guard !submitting, !refreshRequired, validSelection, isCurrent(), localTarget == nil || checkout != nil,
              validDraft else { return }
        submitting = true
        failure = nil
        checkoutWarning = nil
        defer { submitting = false }
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let result: CodeSession
            let model: String?
            if item != nil {
                model = selectedModel.isEmpty ? nil : selectedModel
            } else {
                model = chat != nil || models.count > 1 || media.occupied ? effortModel : nil
            }
            let options = CodeTurnOptions(
                model: model, reasoningEffort: effort, allowDebug: canDebug && allowDebug,
                permissions: sessionSupported ? permissions : nil, newTaskChat: chat)
            if let item, attaching, let catalog {
                result = try await api.attach(item, targetId: selected, prompt: prompt, workspace: taskWorkspace,
                                              capabilities: catalog, requestId: requestID)
            } else if let item {
                result = try await api.turn(
                    item, prompt: prompt, options: options, capabilities: catalog,
                    requestId: requestID, attachments: media.files)
            } else if chatSelected, let catalog {
                result = try await api.startChat(prompt: prompt, options: options, capabilities: catalog, requestId: requestID)
            } else {
                result = try await api.create(
                    targetId: selected, prompt: prompt, options: options, workspace: taskWorkspace,
                    capabilities: catalog, requestId: requestID, attachments: media.files)
            }
            guard isCurrent(), !Task.isCancelled else { return }
            done(result)
        } catch let problem as CodeAttachmentError {
            failure = problem.localizedDescription
        } catch NetworkError.httpError(422, _), NetworkError.apiError(422, _, _) {
            failure = branchName.isEmpty
                ? "Check the task and repository settings before sending."
                : "Check that the task branch is valid for this repository before sending."
        } catch NetworkError.httpError(409, _), NetworkError.apiError(409, _, _) {
            let branchWarning = "Check that the branch is available and the base revision is still current."
            if localTarget != nil {
                checkoutWarning = branchName.isEmpty
                    ? "The checkout changed. Review the latest commit before sending."
                    : branchWarning
                workspaceExpanded = true
                inspection = nil
                retryInspection = UUID()
                resetConsent()
            } else if !branchName.isEmpty {
                failure = branchWarning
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
