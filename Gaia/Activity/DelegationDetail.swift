import GaiaSDK
import SwiftUI
import UniformTypeIdentifiers

struct DelegationDetail: View {
    let services: any ActivityServices
    let sources: [InsightSource]
    let onOpen: (String) -> Void
    @StateObject private var model: DelegationReviewModel
    @StateObject private var continuity: ActivityContinuityModel
    @EnvironmentObject private var session: AppSessionStore
    @Environment(\.scenePhase) private var phase
    @State private var sharing = false
    @State private var discussion: Delegation?
    @EnvironmentObject private var router: AppRouter
    @State private var draft: Draft?

    private struct Draft: Identifiable {
        let id = UUID()
        let source: Delegation
        var copy: ActivitySelection.Draft?
        var patch: PatchProposal?
    }

    init(services: any ActivityServices, id: String, sources: [InsightSource], onOpen: @escaping (String) -> Void) {
        self.services = services
        self.sources = sources
        self.onOpen = onOpen
        _model = StateObject(wrappedValue: DelegationReviewModel(id, api: services.activity))
        _continuity = StateObject(wrappedValue: ActivityContinuityModel(api: services.activity))
    }

    var body: some View {
        List {
            if phase == .active, model.current {
                if let issue = model.issue {
                    Section {
                        Label(issue, systemImage: "exclamationmark.triangle")
                        Button("Refresh") { Task { await model.load() } }
                            .disabled(model.loading || model.saving)
                    }
                }
                if let notice = model.notice { Text(notice).foregroundStyle(.secondary) }
                if model.assignment == nil, model.loading {
                    ProgressView("Checking assignment…")
                }
                if let value = model.assignment {
                    summary(value)
                    let active = ["monitoring", "running", "review"].contains(value.item.status) &&
                        value.steps.contains(where: \.changesRepository)
                    if active { actions(value) }
                    milestones(value)
                    if !active { actions(value) }
                    if value.canPlanNextSteps, model.access != nil, continuity.scope == value.item.scope {
                        ActivityBriefingSection(model: continuity, services: services, sources: sources,
                                                presentation: .assignment(value), onOpen: onOpen)
                            .disabled(!model.canAct)
                    }
                    controls(value)
                    if !value.events.isEmpty { audit(value) }
                }
            }
        }
        .activityPlanning(continuity, sources: sources, access: model.access,
                          source: model.assignment, delivery: services, onOpen: onOpen)
        .privacySensitive()
        .gaiaReadableListContent()
        .refreshable { await model.load() }
        .toolbar {
            // Polling should never shift the rows beneath a reader’s finger.
            if phase == .active, model.current, model.assignment != nil, model.loading || model.saving {
                ToolbarItem(placement: .topBarTrailing) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(model.saving ? "Waiting for confirmation…" : "Checking assignment…")
                }
            }
        }
        .onChange(of: phase) {
            if phase != .active {
                model.clear()
                if phase == .background { continuity.clear() }
                sharing = false
                discussion = nil
                if draft?.patch != nil { draft = nil }
            }
        }
        .onChange(of: model.access?.context) { _, allowed in
            guard allowed == false else { return }
            // The assignment can remain readable after context sharing is revoked.
            sharing = false
            discussion = nil
            if draft?.copy != nil { draft = nil }
        }
        .onChange(of: model.assignment == nil && model.issue != nil) { _, unavailable in
            guard unavailable else { return }
            // Retract every private presentation when a detail refresh withdraws access.
            continuity.clear()
            draft = nil
            sharing = false
            discussion = nil
        }
        .task(id: ActivityInvalidation(phase, session)) {
            guard phase == .active else { return }
            await model.load()
            await model.followRepositoryChange()
        }
        .task(id: model.assignment?.item.revision) {
            guard let value = model.assignment, value.canPlanNextSteps else { return }
            await continuity.load(value.item.scope)
        }
        .sheet(item: $draft) { draft in
            if model.current, let access = model.access {
                let value = draft.source
                NavigationStack {
                    DelegationEditor(services: services, capabilities: access, scope: value.item.scope, sources: sources,
                                     destination: value.item.destination(sources),
                                     replacing: draft.copy == nil && draft.patch == nil ? value : nil,
                                     copy: draft.copy, patch: draft.patch) { id in
                        self.draft = nil
                        onOpen(id)
                    }
                }
            }
        }
        .sheet(item: $discussion) { value in
            ActivityDiscussionView(api: services.activity, assignment: value,
                                   destination: value.item.destination(sources)) { run in
                discussion = nil
                router.openConversation(.init(id: run.conversationId, runId: run.runId, approvalRequestId: nil))
            }
        }
        .sheet(isPresented: $sharing) {
            if let value = model.assignment, model.access?.context == true, model.current {
                NavigationStack {
                    ActivityHandoffView(api: services.activity, assignment: value) { _ in sharing = false }
                }
            }
        }
        .sheet(item: pendingDecision(release: true)) { decision in
            if model.current, phase == .active, model.assignment?.item.revision == decision.value.item.revision {
                ReleaseReview(decision: decision, destination: decision.value.item.destination(sources),
                              checking: model.loading, canConfirm: model.available(decision.command)) {
                    guard model.available(decision.command), phase == .active else { return }
                    model.pending = nil
                    Task { @MainActor in
                        await model.decide(decision)
                        session.invalidateActivity()
                    }
                }
            }
        }
        .alert(item: pendingDecision(release: false)) { decision in
            let action = {
                guard phase == .active else { return }
                Task { @MainActor in
                    await model.decide(decision)
                    session.invalidateActivity()
                }
            }
            let button: Alert.Button = decision.command.destructive
                ? .destructive(Text(decision.title), action: action)
                : .default(Text(decision.title), action: action)
            let target = confirmationTarget(decision)
            return Alert(title: Text(decision.title + "?"), message: Text(target + "\n\n" + decision.explanation),
                         primaryButton: button, secondaryButton: .cancel())
        }
    }

    private func pendingDecision(release: Bool) -> Binding<DelegationReviewModel.Decision?> {
        Binding(get: {
            model.pending?.isReleaseReview == release ? model.pending : nil
        }, set: { decision in
            if model.pending?.isReleaseReview == release { model.pending = decision }
        })
    }

    private func confirmationTarget(_ decision: DelegationReviewModel.Decision) -> String {
        switch decision.command {
        case .authorize: return decision.value.selectedReminder?.readableLabel ?? ""
        case .approve:
            guard let step = decision.value.nextStep else { return "" }
            return step.kind == "remind" ? step.readableLabel : step.detail
        case .confirm: return decision.value.nextStep?.label ?? ""
        default: return decision.value.objective
        }
    }

    @ViewBuilder private func summary(_ value: Delegation) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: value.objective).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Label(value.item.stateLabel, systemImage: value.item.needsYou ? "person.crop.circle.badge.clock" : "list.bullet")
                    .font(.subheadline.weight(.semibold))
                if !value.item.readableDetail.isEmpty {
                    Text(verbatim: value.item.readableDetail).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            if let done = value.item.done, let total = value.item.total, total > 1, (0...total).contains(done) {
                ProgressView(value: Double(done), total: Double(total)) {
                    Text("\(done) of \(total) steps complete").font(.subheadline)
                }
            }
            if value.replaces != nil, value.item.status == "proposed" {
                Text("Starting replaces the paused plan. Its previous confirmations and approvals won’t carry over.")
                    .font(.subheadline.weight(.medium))
            }
            if let next = value.item.nextCheckAt {
                let pending = value.item.status == "proposed"
                Text((pending ? "Review by " : "Next check ") + InsightClock.display(next)).foregroundStyle(.secondary)
            }
            if let result = value.result, !result.isEmpty {
                DisclosureGroup("Private report") {
                    Text(verbatim: result).font(.subheadline).textSelection(.enabled)
                }
            }
        } header: {
            Text(value.item.destination(sources))
        } footer: {
            Text("Updated \(InsightClock.display(value.item.updatedAt)) · Revision \(value.item.revision)")
        }
        Section("Permission") {
            if let level = DelegationPermission(rawValue: value.permission) {
                Text(level == .release ? "One-time release plan" : level.label).font(.headline)
                Text(level.explanation)
            } else {
                Text("This version of the app can’t manage this permission.")
            }
            GaiaDetailLabel(title: "Expires", value: InsightClock.display(value.expiresAt))
            if let limit = value.changeLimit, limit > 0 || value.steps.contains(where: {
                $0.changesRepository || ["workflow", "remind"].contains($0.kind)
            }) {
                LabeledContent("Assignment changes", value: "\(value.changesUsed ?? 0) of \(limit) used")
                if value.changeLimitReached {
                    Label("No changes remain under this limit.", systemImage: "lock")
                        .font(.footnote.weight(.medium))
                }
            }
            if value.steps.contains(where: { ["npm", "artifact", "patch", "provenance"].contains($0.kind) }) {
                Text("Package checks can send package names, versions and dependency lookups to public npm.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if value.permission == "release", value.item.status == "proposed",
               model.access?.permitsRelease(value) != true {
                Label("Release authorization isn’t available for every step.", systemImage: "lock")
            }
            if let selected = value.selectedReminder, value.item.status == "proposed" {
                Text(verbatim: selected.readableLabel).font(.headline)
                if model.access?.permissions.contains(.selected) != true {
                    Label("This authorization is currently unavailable.", systemImage: "lock")
                }
            }
        }
        if value.item.needsYou, let step = value.nextStep, value.item.status != "proposed" {
            Section("Needs you") {
                Text(verbatim: step.readableLabel).font(.headline)
                Text(verbatim: step.detail)
                if value.item.status == "review", !model.available(.approve), model.canAct {
                    Label(model.access?.frozen == true ? "Changes are frozen in Activity." : "Approval isn’t available for this change.",
                          systemImage: "lock")
                }
                if value.item.status == "review", step.kind == "workflow", let version = step.version {
                    LabeledContent("Pinned workflow version", value: "\(version)")
                    LabeledContent("Input", value: "{}")
                    Text("This may change external data. Only approve a version you have reviewed.")
                        .font(.subheadline)
                    if let id = workflowID(step) {
                        NavigationLink("Inspect workflow", value: GaiaTabShellView.MoreRoute.workflows(.definition(id)))
                    }
                }
            }
        }
    }

    private func workflowID(_ step: Delegation.Step) -> String? {
        guard step.kind == "workflow", step.label.lowercased().hasPrefix("workflow ") else { return nil }
        let id = String(step.label.dropFirst("workflow ".count))
        return UUID(uuidString: id) != nil ? id : nil
    }

    private func milestones(_ value: Delegation) -> some View {
        Section {
            ForEach(Array(value.steps.enumerated()), id: \.offset) { index, step in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "\(index + 1). " + step.readableLabel).font(.headline)
                    Label(ActivityItem.displayStatus(step.status), systemImage: icon(step.status))
                        .font(.subheadline.weight(.medium))
                    stepEvidence(step)
                    if model.canAct, let patch = step.verifiedPatch ?? step.proposedPatch {
                        if step.verifiedPatch != nil {
                            DisclosureGroup("Assignment ID for this patch") {
                                Text(verbatim: value.id).font(.footnote.monospaced())
                                Text("Step " + String(index + 1)).font(.footnote)
                            }
                        }
                        PrivatePatchReview(patch: patch)
                        if model.access?.permitsApproval("apply-patch") == true,
                           let proposal = PatchProposal(source: value, index: index) {
                            Button("Plan a new branch", systemImage: "arrow.triangle.branch") {
                                draft = Draft(source: value, patch: proposal)
                            }
                            .buttonStyle(.borderless)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("activity.applyPatch")
                        }
                    }
                    if step.kind == "workflow", let id = step.executionId {
                        NavigationLink("Review execution", value: GaiaTabShellView.MoreRoute.workflows(.execution(id)))
                    } else if step.kind == "remind", step.executionId != nil, value.item.status != "completed" {
                        Text("A schedule confirms creation only. Check Tasks for reminder status.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .textSelection(.enabled)
            }
        } header: {
            if let done = value.item.done, let total = value.item.total {
                Text("Steps · \(done) of \(total) complete")
            } else {
                Text("Steps")
            }
        }
    }

    @ViewBuilder private func stepEvidence(_ step: Delegation.Step) -> some View {
        // Preserve full targets and conditions while work is pending or uncertain.
        let releaseCheck = ReleaseCheck(rawValue: step.kind) != nil
        if step.status == "verified", step.changesRepository || releaseCheck {
            if let date = step.verifiedAt {
                Text(InsightClock.display(date)).font(.footnote).foregroundStyle(.secondary)
            }
            DisclosureGroup("View evidence") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: step.detail).font(.subheadline)
                    Text(verbatim: step.label).font(.footnote.monospaced())
                    repositoryReceipt(step)
                }
                .padding(.vertical, 5)
            }
            .accessibilityIdentifier("activity.step.evidence")
        } else {
            if step.changesRepository {
                Text(verbatim: step.label).font(.footnote.monospaced())
                DisclosureGroup("Repository details") {
                    Text(verbatim: step.detail).font(.subheadline)
                }
                repositoryReceipt(step)
            } else if !step.repeatsWaitTime {
                Text(verbatim: step.detail)
                if step.kind == "patch" || releaseCheck {
                    Text(verbatim: step.label).font(.footnote.monospaced())
                }
            }
            if let at = step.verifiedAt {
                Text(InsightClock.display(at)).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func repositoryReceipt(_ step: Delegation.Step) -> some View {
        if let receipt = step.executionId {
            Text(verbatim: "GitHub reference · " + receipt).font(.footnote.monospaced())
        }
        if let at = step.authorizedAt {
            Text("Authorized " + InsightClock.display(at)).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func icon(_ status: String) -> String {
        switch status {
        case "verified": return "checkmark.seal"
        case "confirmed": return "person.crop.circle.badge.checkmark"
        case "failed", "blocked": return "exclamationmark.triangle"
        case "running": return "clock"
        default: return "circle"
        }
    }

    @ViewBuilder private func actions(_ value: Delegation) -> some View {
        let controls = value.commands.filter { !$0.isFeedback }
        if !controls.isEmpty {
            Section("Controls") {
                ForEach(controls, id: \.self) { command in
                    let decision = DelegationReviewModel.Decision(command: command, value: value)
                    let title = decision.isReleaseReview ? "Review repository changes" : decision.title
                    Button(title, role: command.destructive ? .destructive : nil) { model.prepare(command) }
                        .accessibilityIdentifier("activity." + command.rawValue)
                        .disabled(!model.available(command))
                }
            }
            .disabled(!model.canAct)
        }
    }

    @ViewBuilder private func controls(_ value: Delegation) -> some View {
        let feedback = value.commands.filter(\.isFeedback)
        if !feedback.isEmpty {
            Section {
                ForEach(feedback, id: \.self) { command in
                    Button(command.label) {
                        guard phase == .active, model.available(command) else { return }
                        Task { @MainActor in
                            await model.decide(.init(command: command, value: value))
                            session.invalidateActivity()
                        }
                    }
                    .accessibilityIdentifier("activity." + command.rawValue)
                }
            } header: {
                Text("Feedback")
            } footer: {
                Text("Your feedback doesn’t approve, repeat or reverse a change.")
            }
            .disabled(!model.canAct)
        }
        if value.canReplan {
            Section {
                Button("Revise plan", systemImage: "pencil") { draft = Draft(source: value) }
                    .accessibilityIdentifier("activity.replan")
                    .disabled(!model.canAct)
            }
        }
        if model.access?.context == true {
            ActivityReferenceView(api: services.activity, assignment: value, scope: value.item.scope) {
                draft = Draft(source: value, copy: $0)
            }
            .disabled(!model.canAct)
            Section {
                Button("Discuss with GAIA", systemImage: "bubble.left.and.bubble.right") { discussion = value }
                    .accessibilityIdentifier("activity.discuss")
                    .disabled(!model.canAct)
                Button("Continue on another device", systemImage: "arrow.right.arrow.left") { sharing = true }
                    .accessibilityIdentifier("activity.share")
                    .disabled(!model.canAct)
            }
        }
    }

    private func audit(_ value: Delegation) -> some View {
        Section {
            DisclosureGroup("Activity history") {
                ForEach(Array(value.events.enumerated()), id: \.offset) { _, event in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: event.message)
                        Text(InsightClock.display(event.at)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct PrivatePatchReview: View {
    let patch: String
    var title: LocalizedStringKey = "Review private changes"
    @State private var exporting = false
    @State private var page = 0
    @State private var expanded = false
    private let pageSize = 50
    @State private var notice: String?

    var body: some View {
        DisclosureGroup(title, isExpanded: $expanded) {
            Text("Review against the listed commit. Copy or export includes every page.")
                .font(.footnote).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) {
                Button("Copy on this device", systemImage: "doc.on.doc") {
                    UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: patch]],
                                                 options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                    notice = "Copied for two minutes."
                }
                .frame(minHeight: 44)
                Button("Export patch", systemImage: "square.and.arrow.up") { exporting = true }
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderless)
            if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            if expanded { patchPages }
        }
        .privacySensitive()
        .fileExporter(isPresented: $exporting, document: PatchDocument(patch),
                      contentType: .data, defaultFilename: "dependency.patch") { result in
            switch result {
            case .success: notice = "Patch exported."
            case .failure: notice = "The patch couldn’t be saved."
            }
        }
    }

    private var patchPages: some View {
        let lines = patch.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let pages = max(1, (lines.count + pageSize - 1) / pageSize)
        let current = min(page, pages - 1)
        return VStack(alignment: .leading, spacing: 1) {
            if pages > 1 {
                Stepper("Page \(current + 1) of \(pages)", value: $page, in: 0...(pages - 1))
            }
            ForEach(Array(lines.dropFirst(current * pageSize).prefix(pageSize).enumerated()), id: \.offset) { _, line in
                Text(verbatim: String(line))
                    .font(.footnote.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(background(for: line))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .textSelection(.disabled)
    }

    private func background(for line: Substring) -> Color {
        if line.hasPrefix("--- ") || line.hasPrefix("+++ ") { return Color.secondary.opacity(0.15) }
        if line.hasPrefix("+") { return Color.green.opacity(0.12) }
        if line.hasPrefix("-") { return Color.red.opacity(0.12) }
        return Color.secondary.opacity(0.06)
    }

    private struct PatchDocument: FileDocument {
        static var readableContentTypes: [UTType] { [.data] }
        let bytes: Data

        init(_ patch: String) { bytes = Data(patch.utf8) }
        init(configuration _: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
        func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
            FileWrapper(regularFileWithContents: bytes)
        }
    }
}
