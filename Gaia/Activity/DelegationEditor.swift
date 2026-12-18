import GaiaSDK
import SwiftUI

/// The editor creates proposals only. Starting or authorizing is a separate owner decision.
struct DelegationEditor: View {
    let services: any ActivityServices
    let capabilities: DelegationCapabilities
    let sources: [InsightSource]
    let goal: InsightGoal?
    let replacing: Delegation?
    let appointment: Insight?
    let patch: PatchProposal?
    let destination: String?
    let onOpen: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var session: AppSessionStore
    @State private var objective: String
    @State private var lines: String
    @State private var branchName: String
    @State private var includeDraft = false
    @State private var target = ""
    private var branch: String { "gaia/" + branchName }
    @State private var permission: DelegationPermission = .track
    @State private var changeLimit: Int?
    @State private var scope: InsightScope
    @State private var expires = minute(after: 7 * 86_400)
    @State private var wait = minute(after: 3600)
    @State private var remindAt = minute(after: 3600)
    @State private var reminder = ""
    @State private var issue: String?
    @State private var saving = false
    @State private var pendingID: String?
    @State private var authority = OAuthCredentialState.shared.currentAuthority
    @FocusState private var editing: EditorField?
    private enum EditorField { case objective, steps, reminder, branch, target }

    /// The native picker exposes minute precision only.
    private static func minute(after interval: TimeInterval) -> Date {
        let seconds = Date().addingTimeInterval(interval).timeIntervalSince1970
        return Date(timeIntervalSince1970: (seconds / 60).rounded(.down) * 60)
    }

    init(services: any ActivityServices, capabilities: DelegationCapabilities, scope: InsightScope,
         sources: [InsightSource], goal: InsightGoal? = nil, destination: String? = nil,
         replacing: Delegation? = nil, copy: ActivitySelection.Draft? = nil, appointment: Insight? = nil,
         patch: PatchProposal? = nil, onOpen: @escaping (String) -> Void) {
        self.services = services
        self.capabilities = capabilities
        self.sources = sources
        self.goal = goal
        self.replacing = replacing
        _changeLimit = State(initialValue: replacing?.changeLimit)
        self.appointment = appointment
        self.patch = patch
        _branchName = State(initialValue: patch?.branchName ?? "")
        self.destination = destination
        self.onOpen = onOpen
        _scope = State(initialValue: scope)
        if let replacing, let level = DelegationPermission(rawValue: replacing.permission),
           capabilities.permissions.contains(level) {
            _permission = State(initialValue: [.selected, .release].contains(level) ? .review : level)
        }
        let initial = replacing?.objective ?? copy?.objective ?? goal?.title ?? (appointment == nil ? "" : "Prepare for my appointment")
        if patch != nil { _permission = State(initialValue: .review) }
        _objective = State(initialValue: patch?.objective ?? initial)
        let remaining = replacing?.steps.map(\.label) ?? copy?.steps ?? goal?.steps.filter { !$0.done }.map(\.label) ?? []
        _lines = State(initialValue: remaining.joined(separator: "\n"))
    }

    private var steps: [String] {
        if let patch { return patch.labels(branch: branch, target: includeDraft ? target : nil) }
        let required = appointment.map { ["appointment \($0.id) \($0.revision) \($0.expiresAt)"] } ?? []
        return required + lines.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var title: String { objective.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var current: Bool { authority == OAuthCredentialState.shared.currentAuthority }
    private var permissions: [DelegationPermission] {
        if patch != nil { return capabilities.permissions.filter { $0 == .review } }
        return capabilities.permissions.filter {
            switch $0 {
            case .selected: return scope == .personal && replacing == nil
            case .release: return replacing == nil && appointment == nil
            default: return true
            }
        }
    }

    private var selectedProblem: String? {
        guard permission == .selected else { return nil }
        guard permissions.contains(.selected) else { return "Choose a new personal plan for this reminder." }
        if steps.contains(where: { $0.hasPrefix("workflow ") || $0.hasPrefix("draft-pr ") }) {
            return "Use Ask before changes for workflows and draft pull requests."
        }
        guard steps.last?.hasPrefix("remind ") == true, steps.filter({ $0.hasPrefix("remind ") }).count == 1 else {
            return "Add exactly one personal reminder as the last step."
        }
        return nil
    }
    private var releaseProblem: String? {
        let plan = ReleasePlan(steps)
        if let issue = plan.problem { return issue }
        let kinds = plan.kinds
        let writes = kinds.filter(Delegation.repositoryOperations.contains)
        if permission == .release {
            if writes.isEmpty { return "Add a release action or choose another permission." }
            if kinds.contains(where: { !Delegation.releaseChecks.contains($0) && !writes.contains($0) }) {
                return "Use only release checks, waits and supported repository actions in this plan."
            }
        }
        guard !writes.isEmpty else { return nil }
        if ![.review, .release].contains(permission) { return "Choose Ask before changes to review repository actions." }
        if writes.contains(where: { !capabilities.permitsApproval($0) }) {
            return "A repository action is currently unavailable. Check Activity controls."
        }
        return nil
    }

    private var problem: String? {
        if patch != nil, !PatchProposal.valid(branch: branch) {
            return "Choose a new gaia/ branch using letters, numbers, dashes, underscores or dots."
        }
        if includeDraft && !PatchProposal.valid(target: target, from: branch) {
            return "Enter a different, existing target branch. Each branch can have up to 91 characters."
        }
        if title.utf16.count > 500 { return "Shorten the objective to 500 characters." }
        if steps.count > capabilities.maxSteps { return "Use up to \(capabilities.maxSteps) steps." }
        if Set(steps).count != steps.count { return "Give each step a distinct label." }
        if scope != .personal, steps.contains(where: { $0.hasPrefix("appointment ") || $0.contains(": appointment ") }) {
            return "Remove calendar steps or switch to Personal."
        }
        if [.track, .selected].contains(permission), steps.contains(where: { $0.hasPrefix("patch ") || $0.contains(": patch ") }) {
            return "Choose Prepare privately or Ask before changes for a patch."
        }
        if let selectedProblem { return selectedProblem }
        if let issue = releaseProblem { return issue }
        if let change = steps.first(where: { line in
            ["workflow ", "remind "].contains { line.hasPrefix($0) }
        }) {
            if permission != .review && permission != .selected { return "Choose Ask before changes for this step." }
            if change.hasPrefix("remind ") && scope != .personal { return "Reminders require a personal plan." }
            if capabilities.frozen == true { return "Changes are frozen. You can still track work." }
        }
        if steps.contains(where: { $0.utf16.count > 512 }) { return "Limit each step to 512 characters." }
        if steps.isEmpty && goal == nil && (title.utf16.count > 512 || title.contains(where: \.isNewline)) {
            return "Add at least one step for a longer objective."
        }
        if expires <= Date() { return "Choose an expiry in the future." }
        return nil
    }

    var body: some View {
        Form {
            if phase == .active && current {
                if replacing != nil {
                    Text("The previous plan stays paused until you accept a replacement. Recheck steps and permissions before starting.")
                }
                Section("What should GAIA do?") {
                    TextField("Objective", text: $objective, axis: .vertical)
                        .focused($editing, equals: .objective)
                        .lineLimit(2...6)
                        .accessibilityIdentifier("activity.objective")
                    if let destination {
                        GaiaDetailLabel(title: "Destination", value: destination)
                    } else {
                        destinationControls
                    }
                    DatePicker("Stop by", selection: $expires, in: Date()...Date().addingTimeInterval(89 * 86_400))
                }
                Section {
                    if patch == nil {
                        Picker("Permission", selection: $permission) {
                            ForEach(permissions, id: \.self) { level in Text(level.label).tag(level) }
                        }
                        .accessibilityIdentifier("activity.permission")
                    } else {
                        LabeledContent("Permission", value: permission.label)
                            .accessibilityLabel("Permission")
                            .accessibilityValue(permission.label)
                    }
                } footer: {
                    Text(permission.explanation)
                }
                if let appointment {
                    Section("Required appointment") {
                        Text(verbatim: appointment.title)
                        Text("Starts " + InsightClock.display(appointment.expiresAt))
                        Text("Changes or lost access block dependent actions. This doesn’t schedule a reminder.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let patch {
                    patchFields(patch)
                } else {
                    if capabilities.context {
                        ActivityReferenceView(api: services.activity, assignment: nil, scope: scope) { draft in
                            draft.steps.forEach(append)
                        }
                    }
                    stepsSection
                }
                if (capabilities.metrics != nil || replacing?.changeLimit != nil) &&
                    [.review, .selected, .release].contains(permission) {
                    changeBudget
                }
                Section {
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.circle")
                            .accessibilityIdentifier("activity.editor.issue")
                    }
                    let feedback = reviewHint
                    if let feedback { Label(feedback, systemImage: "info.circle").font(.subheadline) }
                    Button("Review plan") { Task { await submit() } }
                        .disabled(feedback != nil)
                        .accessibilityIdentifier("activity.propose")
                    if saving { ProgressView("Preparing plan…") }
                } footer: {
                    Text("You’ll see the exact plan in Activity before you start it. Unstarted proposals expire within a day.")
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .gaiaReadableListContent()
        .navigationTitle(replacing == nil ? "Delegate work" : "Revise plan")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .toolbar {
            if editing != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Hide keyboard", systemImage: "keyboard.chevron.compact.down") { editing = nil }
                        .accessibilityIdentifier("activity.dismissKeyboard")
                }
            }
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
        }
        .onChange(of: phase) {
            if phase == .active, current, let pendingID { onOpen(pendingID) }
        }
        .onChange(of: permissions) {
            if !permissions.contains(permission) { permission = .track }
        }
    }

    private var reviewHint: String? {
        if let problem { return problem }
        if !permissions.contains(permission) { return "Choose an available permission for this assignment." }
        return title.isEmpty ? "Enter an objective to review your plan." : nil
    }

    private var changeBudget: some View {
        let writes = ReleasePlan(steps).writes
        return Section {
            LabeledContent("Planned changes", value: "\(writes)")
            Toggle(replacing == nil ? "Set a change limit" : "Choose a change limit", isOn: Binding(
                get: { changeLimit != nil },
                set: { changeLimit = $0 ? min(16, writes) : nil }
            ))
            .accessibilityIdentifier("activity.limitAssignment")
            if let cap = changeLimit {
                Stepper("Maximum changes · \(cap)", value: Binding(
                    get: { changeLimit ?? cap }, set: { changeLimit = $0 }
                ), in: 0...16)
                .accessibilityIdentifier("activity.changeLimit")
            }
        } header: {
            Text("This assignment")
        } footer: {
            if changeLimit == nil, let previous = replacing?.changeLimit {
                Text("The previous change limit (\(previous)) still applies. Turn on the setting to choose a different limit.")
            } else if let cap = changeLimit, cap < writes {
                Text(cap == 0
                     ? "Only checks can run. The plan pauses before making a change."
                     : "The plan pauses before exceeding this limit. Completed changes stay in place.")
            } else {
                Text("Defaults to one change per planned action. Checks don’t count toward this limit. Daily limits and approvals still apply.")
            }
        }
    }

    @ViewBuilder private func patchFields(_ patch: PatchProposal) -> some View {
        Section {
            GaiaDetailLabel(title: "Repository", value: patch.repository)
            VStack(alignment: .leading, spacing: 6) {
                Text("New branch").font(.subheadline.weight(.medium))
                HStack(spacing: 0) {
                    Text(verbatim: "gaia/").foregroundStyle(.secondary)
                    TextField("update-sdk", text: $branchName)
                        .focused($editing, equals: .branch)
                        .submitLabel(.done)
                        .onSubmit { editing = nil }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("New branch under gaia/")
                        .accessibilityIdentifier("activity.patchBranch")
                    if !branchName.isEmpty {
                        Button {
                            branchName = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Clear branch name")
                        .accessibilityIdentifier("activity.clearBranch")
                    }
                }
                .frame(minHeight: 44)
            }
            DisclosureGroup("Source · Step \(patch.number)") {
                Text(verbatim: patch.assignment).font(.footnote.monospaced())
                Text(verbatim: patch.sourceLabel).font(.footnote.monospaced())
            }
        } header: {
            Text("Prepared dependency changes")
        } footer: {
            Text("GAIA will recheck the exact patch and show you the diff. Creating a proposal doesn’t write a branch.")
        }
        if capabilities.permitsApproval("draft-pr"), capabilities.maxSteps >= 2 {
            Section {
                Toggle("Include a draft pull request", isOn: $includeDraft)
                    .accessibilityIdentifier("activity.linkDraft")
                if includeDraft {
                    TextField("Existing target branch", text: $target)
                        .focused($editing, equals: .target)
                        .submitLabel(.done)
                        .onSubmit { editing = nil }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("activity.targetBranch")
                }
            } footer: {
                Text("The pull request needs separate approval after GAIA verifies the new branch.")
            }
        }
    }

    @ViewBuilder private var destinationControls: some View {
        ForEach(["project", "assistant"], id: \.self) { kind in
            let options = sources.filter { $0.kind == kind && $0.id.hasPrefix(kind + ":") }
            let project = kind == "project"
            let selection = Binding<String?>(
                get: { project ? scope.projectId : scope.assistantId },
                set: { id in
                    scope = project ? .init(projectId: id, assistantId: scope.assistantId)
                        : .init(projectId: scope.projectId, assistantId: id)
                })
            if !options.isEmpty || selection.wrappedValue != nil {
                Picker(kind.capitalized, selection: selection) {
                    Text(project ? "Personal" : "GAIA").tag(String?.none)
                    ForEach(options) { row in
                        Text(verbatim: row.label).tag(Optional(String(row.id.dropFirst(kind.count + 1))))
                    }
                    if let id = selection.wrappedValue, !options.contains(where: { $0.id == kind + ":" + id }) {
                        Text("Selected " + kind).tag(Optional(id))
                    }
                }
            } else if project {
                LabeledContent("Destination", value: "Personal")
            }
        }
    }

    private var stepsSection: some View {
        Section {
            TextField("One step per line", text: $lines, axis: .vertical)
                .focused($editing, equals: .steps)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .lineLimit(3...12)
                .accessibilityIdentifier("activity.steps")
            if scope == .personal, appointment == nil, permission != .release {
                AppointmentPicker(api: services.activity, steps: steps, maximum: capabilities.maxSteps, append: append)
            }
            DisclosureGroup("Add a waiting period") {
                DatePicker("Wait until", selection: $wait)
                let invalidWait = wait >= expires || wait <= Date()
                if invalidWait {
                    Text("Choose a future time before this assignment stops.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("Add wait") { append("wait " + wait.ISO8601Format()) }
                    .disabled(invalidWait || steps.count >= capabilities.maxSteps)
            }
            if [.review, .selected].contains(permission), scope == .personal, capabilities.permitsApproval("remind") {
                reminderPicker
            }
            RepositoryStepPicker(access: capabilities, steps: steps,
                                 allowPreparation: [.prepare, .review, .release].contains(permission),
                                 allowWrites: [.review, .release].contains(permission), append: append)
                .disabled(steps.count >= capabilities.maxSteps)
            if [.review, .release].contains(permission), capabilities.permitsApproval("draft-pr") {
                DisclosureGroup("Request a draft pull request") {
                    Text("Use the repository, source branch and target branch. You’ll review the details before anything is published.")
                    Text(verbatim: "draft-pr owner/repo feature develop")
                        .font(.callout.monospaced()).textSelection(.enabled)
                }
            }
            if permission == .review, scope.assistantId == nil, capabilities.permitsApproval("workflow") {
                PublishedWorkflowPicker(services: services, projectID: scope.projectId, authority: authority,
                                        canAdd: steps.count < capabilities.maxSteps, append: append)
                    .id(scope.projectId)
            }
            DisclosureGroup("How to verify steps") {
                Text("For recorded workspace test evidence, use workspace followed by the run ID. GAIA checks the saved evidence without running new commands.")
                Text("For automatic checks, use an exact reference on its own line. Enable the corresponding sources and investigations in Insights.")
                Text("npm, artifact and patch checks send the package name and version to the public npm registry.")
                Text(verbatim: "pr org/repo#42\nrelease org/repo v1.2.3\nnpm @scope/name@1.2.3\nconsumer org/repo @scope/name@1.2.3")
                    .font(.callout.monospaced()).textSelection(.enabled)
                Text("To check a specific build, use checks org/repo#42 followed by the full commit SHA and check name.")
                Text(verbatim: "asset org/repo v1.2.3 app.zip\nlock org/repo @scope/name@1.2.3")
                    .font(.callout.monospaced()).textSelection(.enabled)
                Text("For a package integrity check, replace the dots with the full SHA-512 digest.")
                Text(verbatim: "artifact name@1.2.3 sha512-...")
                    .font(.callout.monospaced()).textSelection(.enabled)
            }
            DisclosureGroup("Plan dependencies and private patches") {
                Text("Start an independent check with “after none”. Use “after 1,2” to wait for both numbered steps.")
                Text(verbatim: "after none: npm @scope/name@1.2.3\nafter 1,2: build org/repo SHA Tests")
                    .font(.callout.monospaced()).textSelection(.enabled)
                if capabilities.resolverAvailable == true {
                    Text("Prepare a private diff for the root or a workspace. GAIA replaces direct version ranges with exact pins. Dependency names and versions can go to public npm.")
                    Text(verbatim: "patch org/repo SHA packages/app @scope/sdk@1.2.3 lib@2.1.0")
                        .font(.callout.monospaced()).textSelection(.enabled)
                } else {
                    Text("Prepare a private diff for a root npm pin with a compatible lockfile. GAIA sends the package and version to public npm.")
                }
                Text(verbatim: "patch org/repo SHA @scope/name@1.2.3")
                    .font(.callout.monospaced()).textSelection(.enabled)
            }
            DisclosureGroup("Release checks") {
                Text("Use the full 40-character commit ID. For sync, published, build and provenance checks, you can also reference an earlier merge in this repository, such as @1.")
                Text(verbatim: "ready org/repo#42 HEAD_SHA BASE_SHA\nmerged org/repo#42 HEAD_SHA main MERGE_SHA\nsync org/repo SHA develop\npublished org/repo v1.2.3 SHA\nbuild org/repo SHA Tests\ndependency org/repo SHA packages/app @scope/name@1.2.3")
                    .font(.callout.monospaced()).textSelection(.enabled)
                Text(verbatim: "provenance org/repo @scope/name@1.2.3 latest @1")
                    .font(.callout.monospaced()).textSelection(.enabled)
            }
        } header: {
            Text("Steps · \(steps.count) of \(capabilities.maxSteps)")
        } footer: {
            Text(goal == nil
                 ? "Steps run in order unless you specify dependencies. Plain text needs your confirmation. Leave blank to use the objective."
                 : "Review remaining steps before starting. Leave blank to use the current goal’s milestones.")
        }
    }

    private var reminderPicker: some View {
        let text = reminder.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "remind \(remindAt.ISO8601Format()) "
        let line = prefix + text
        let tooLate = remindAt <= Date()
        return DisclosureGroup("Add a personal reminder") {
            DatePicker("Remind me", selection: $remindAt)
            TextField("Reminder message", text: $reminder)
                .focused($editing, equals: .reminder)
                .submitLabel(.done)
                .onSubmit { editing = nil }
                .accessibilityIdentifier("activity.reminder")
            Text("After approval, GAIA schedules one reminder in a dedicated conversation. Scheduling doesn’t confirm delivery.")
                .font(.footnote).foregroundStyle(.secondary)
            if tooLate {
                Label("Choose a future reminder time.", systemImage: "clock.badge.exclamationmark").font(.footnote)
            } else if line.utf16.count > 512 {
                Label("Shorten the reminder to \(512 - prefix.utf16.count) characters.", systemImage: "info.circle")
                    .font(.footnote)
            }
            Button("Add reminder") {
                append(line)
                reminder = ""
            }
            .accessibilityIdentifier("activity.addReminder")
            .disabled(text.isEmpty || line.utf16.count > 512 || tooLate || steps.count >= capabilities.maxSteps)
        }
    }

    private func append(_ value: String) {
        if !lines.isEmpty && !lines.hasSuffix("\n") { lines += "\n" }
        lines += value
    }

    private func submit() async {
        guard !saving, current, phase == .active, reviewHint == nil else { return }
        editing = nil
        issue = nil
        saving = true
        defer { saving = false }
        var draft = DelegationDraft(objective: title, permission: permission, steps: steps,
                                    expiresAt: expires.ISO8601Format(), goalId: goal?.id ?? replacing?.goalId, scope: scope)
        draft.replaces = replacing.map(DelegationRevision.init)
        // A limit belongs to the reviewed plan, independently of the optional delivery metrics.
        draft.changeLimit = changeLimit
        do {
            let preview = try await services.activity.propose(draft)
            guard current else { return }
            session.invalidateActivity()
            if phase == .active { onOpen(preview.id) } else { pendingID = preview.id }
        } catch {
            issue = ActivityProblem.message(error, writing: true)
        }
    }
}

private struct PublishedWorkflowPicker: View {
    let services: any ActivityServices
    let projectID: String?
    let authority: UUID
    let canAdd: Bool
    let append: (String) -> Void
    @State private var expanded = false
    @State private var refresh = UUID()
    @State private var choices: [GaiaWorkflowChildChoice]?
    @State private var failed = false

    var body: some View {
        DisclosureGroup("Add a published workflow", isExpanded: $expanded) {
            if failed {
                Label("Can’t load workflows.", systemImage: "exclamationmark.triangle")
                Button("Try again", systemImage: "arrow.clockwise") { refresh = UUID() }
            } else if let choices {
                if choices.isEmpty {
                    Text("No published workflows in this destination.").foregroundStyle(.secondary)
                }
                ForEach(choices) { workflow in
                    Button(workflow.name + " · v\(workflow.latestVersion)") { append("workflow " + workflow.id) }
                        .disabled(!canAdd)
                }
            } else {
                ProgressView("Checking workflows…")
            }
        }
        .task(id: expanded ? refresh : nil) {
            failed = false
            guard expanded else { choices = nil; return }
            guard choices == nil, authority == OAuthCredentialState.shared.currentAuthority else { return }
            do {
                let result = try await services.workflowsService.publishedChildren(parentId: "", projectId: projectID)
                guard !Task.isCancelled, authority == OAuthCredentialState.shared.currentAuthority else { return }
                choices = result
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
    }
}

private struct AppointmentPicker: View {
    let api: ActivityClient
    let steps: [String]
    let maximum: Int
    let append: (String) -> Void
    @State private var expanded = false
    @State private var choices: DelegationAppointments?
    @State private var issue: String?
    @State private var refresh = UUID()

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text("Check the next seven days in your selected calendars. Only the reference and time are added. A moved or unavailable event blocks dependent steps.")
                .font(.footnote).foregroundStyle(.secondary)
            if let choices {
                if choices.incomplete {
                    Label("Some events couldn’t be listed.", systemImage: "exclamationmark.triangle")
                } else if choices.items.isEmpty {
                    Text("No upcoming events. Check your calendar sources in Insights.")
                }
                ForEach(choices.items) { event in
                    let added = steps.contains(event.label)
                    Button {
                        append(event.label)
                        expanded = false
                    } label: {
                        Label {
                            VStack(alignment: .leading) {
                                Text(verbatim: event.title)
                                Text(InsightClock.display(event.startsAt)).font(.subheadline).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: added ? "checkmark" : "calendar.badge.plus")
                        }
                    }
                    .disabled(added || steps.count >= maximum || (InsightClock.date(event.startsAt) ?? .distantPast) <= Date())
                    .accessibilityIdentifier("activity.appointment")
                }
            } else if let issue {
                Text(issue)
            } else {
                ProgressView("Checking calendars…")
            }
            if choices != nil || issue != nil {
                Button("Refresh events", systemImage: "arrow.clockwise") { refresh = UUID() }
            }
        } label: {
            Label("Check a personal appointment", systemImage: "calendar")
        }
        .privacySensitive()
        .task(id: expanded ? refresh : nil) {
            choices = nil
            issue = nil
            guard expanded else { return }
            do {
                let result = try await api.appointments()
                guard !Task.isCancelled else { return }
                choices = result
            } catch {
                guard !Task.isCancelled else { return }
                issue = ActivityProblem.message(error)
            }
        }
    }
}
