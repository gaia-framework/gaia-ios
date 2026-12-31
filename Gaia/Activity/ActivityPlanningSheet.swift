import GaiaSDK
import SwiftUI

enum ActivityPlanningPage: String, Identifiable {
    case plan = "Plan next steps"
    case preview = "Review draft"
    case objectives = "Ongoing objectives"
    case routines = "Routines & outcomes"
    case replan = "Replan"
    case saveRoutine = "Save a routine"
    case settings = "Assignment alerts"
    case controls = "Planning controls"
    case editRoutine = "Edit routine"
    case useRoutine = "Use routine"

    var id: String { rawValue }
}

/// All entry points lead to an editable draft, then the normal assignment review and start decision.
struct ActivityPlanningSheet: View {
    @ObservedObject var model: ActivityContinuityModel
    let destination: String
    let access: DelegationCapabilities?
    let delivery: (any ActivityServices)?
    let onOpen: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var page: ActivityPlanningPage
    @State private var source: Delegation?
    @State private var decision: Decision?
    @State private var confirmDismissal = false
    @State private var discardIntent = DiscardIntent.dismiss
    private enum DiscardIntent { case dismiss, closeObjective, reloadDraft, reloadSettings, closeRoutine }
    @State private var notice: Notice?
    private enum Notice: String {
        case preferences = "Preferences saved."
        case objective = "Objective saved."
        case routine = "Routine saved."
        case dismissed = "Advice dismissed."
        case added = "Check added to your draft. Review the order before creating a proposal."
        case stale = "This work changed. Review it before deciding again."
    }
    @State private var title = ""
    @State private var lines = ""
    @State private var deadline = false
    @State private var target: Date
    private let clock: InsightClock?
    @State private var adding = false
    @State private var insightGoalId: String?
    @State private var routineDraft: ActivityRoutineDraft?
    @State private var planning: ActivityBriefing.Planning?
    @State private var reviewedPlan: ActivityBriefing.Plan?
    @State private var initialRoutineName = ""
    @State private var alerts: AssignmentAlerts
    @State private var learning: Bool
    @State private var savedPreferences: Preferences
    private struct Preferences {
        let revision: Int
        let alerts: AssignmentAlerts
        let learning: Bool
        let planning: ActivityBriefing.Planning?

        init(_ value: ActivityBriefing) {
            revision = value.revision
            alerts = value.alerts
            learning = value.learning
            planning = value.planning
        }
    }
    @FocusState private var editing: Field?
    private enum Field { case title, lines }

    private struct Decision: Identifiable {
        let id = UUID()
        let state: ActivityContinuity
        let action: ActivityContinuityAction
        let title: String
        let message: String
        let button: String
        let destructive: Bool
    }

    init(model: ActivityContinuityModel, initial: ActivityContinuity, start: ActivityPlanningPage,
         destination: String, access: DelegationCapabilities?, assignment: Delegation?,
         delivery: (any ActivityServices)?, onOpen: @escaping (String) -> Void) {
        self.model = model
        self.destination = destination
        self.access = access
        self.delivery = delivery
        self.onOpen = onOpen
        _page = State(initialValue: start)
        _source = State(initialValue: assignment)
        let briefing = initial.briefing
        let clock = try? InsightClock(serverTime: briefing.asOf)
        self.clock = clock
        _target = State(initialValue: (clock?.now ?? Date()).addingTimeInterval(30 * 86_400))
        _alerts = State(initialValue: briefing.alerts)
        _learning = State(initialValue: briefing.learning)
        _planning = State(initialValue: briefing.planning)
        _savedPreferences = State(initialValue: Preferences(briefing))
        if start == .preview, let plan = briefing.plan {
            _reviewedPlan = State(initialValue: plan)
            _title = State(initialValue: plan.title)
            _lines = State(initialValue: plan.steps.joined(separator: "\n"))
        } else if start == .saveRoutine {
            _initialRoutineName = State(initialValue: assignment?.objective ?? "")
            _title = State(initialValue: assignment?.objective ?? "")
        }
    }

    @ScaledMetric(relativeTo: .body) private var linesHeight: CGFloat = 100

    private var planningForm: some View {
        ScrollViewReader { proxy in
            Form {
                if phase == .active, model.current, let state = model.state {
                    Section {
                        Label(destination, systemImage: "person.crop.circle")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .id("planning.destination")
                        if let issue = model.issue {
                            Label(issue, systemImage: "exclamationmark.triangle")
                            Button("Refresh") { Task { await model.load() } }
                                .disabled(model.busy)
                        } else if let notice {
                            Label(notice.rawValue, systemImage: notice == .stale ? "arrow.clockwise.circle" : "checkmark.circle")
                                .foregroundStyle(.secondary)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier(notice == .stale ? "activity.changed" : "activity.saved")
                        }
                    }
                    Group {
                        switch page {
                        case .plan:
                            planner(state, ongoing: false)
                        case .objectives:
                            objectives(state)
                        case .preview:
                            preview(state)
                        case .replan, .saveRoutine:
                            if let source { assignment(state, value: source) }
                        case .routines:
                            routines(state)
                        case .controls:
                            controls(state)
                        case .editRoutine, .useRoutine:
                            routineEditor(state)
                        case .settings:
                            preferences(state)
                        }
                    }
                    .disabled(!model.canEdit)
                }
            }
            .id(page)
            .onChange(of: notice) {
                guard phase == .active, let notice else { return }
                // Keep the draft in view when adding a check. Saved settings and stale
                // decisions need visible feedback even at the bottom of a long form.
                if notice != .added {
                    proxy.scrollTo("planning.destination", anchor: .top)
                }
                AccessibilityNotification.Announcement(notice.rawValue).post()
            }
            .onChange(of: model.issue) {
                guard phase == .active, model.current, let issue = model.issue else { return }
                editing = nil
                proxy.scrollTo("planning.destination", anchor: .top)
                AccessibilityNotification.Announcement(issue).post()
            }
        }
    }

    var body: some View {
        NavigationStack {
            planningForm
            .gaiaReadableListContent()
            .scrollDismissesKeyboard(.interactively)
            .privacySensitive()
            .navigationTitle(page.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.busy {
                    ToolbarItem(placement: .topBarTrailing) {
                        ProgressView().controlSize(.small).accessibilityLabel("Checking activity…")
                    }
                } else if editing != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Hide keyboard", systemImage: "keyboard.chevron.compact.down") { editing = nil }
                            .accessibilityIdentifier("activity.planning.dismissKeyboard")
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { request(.dismiss) }
                    .disabled(model.busy)
                    .accessibilityIdentifier("activity.planning.done")
                    .confirmationDialog("Discard unsaved changes?", isPresented: $confirmDismissal, titleVisibility: .visible) {
                        Button("Discard edits", role: .destructive) { proceed(discardIntent) }
                        Button(dismissing: "Keep editing", role: .cancel)
                    } message: {
                        Text("Only your unsaved edits will be lost.")
                    }
                }
            }
            .alert(item: $decision) { choice in
                let confirm = { send(choice.action, on: choice.state) }
                let button: Alert.Button = choice.destructive
                    ? .destructive(Text(choice.button), action: confirm)
                    : .default(Text(choice.button), action: confirm)
                return Alert(title: Text(choice.title), message: Text(verbatim: choice.message),
                             primaryButton: button, secondaryButton: .cancel())
            }
            .onChange(of: phase) {
                if phase != .active {
                    decision = nil
                    confirmDismissal = false
                }
            }
            .onChange(of: model.state?.briefing.revision) {
                if let choice = decision, choice.state.briefing.revision != model.state?.briefing.revision {
                    decision = nil
                    notice = .stale
                }
            }
            .onChange(of: alerts) { notice = nil }
            .onChange(of: planning) { notice = nil }
            .onChange(of: learning) { notice = nil }
        }
        .interactiveDismissDisabled(model.busy || hasUnsavedChanges)
    }

    private func request(_ intent: DiscardIntent) {
        if hasUnsavedChanges {
            discardIntent = intent
            confirmDismissal = true
        } else {
            proceed(intent)
        }
    }

    private func proceed(_ intent: DiscardIntent) {
        guard phase == .active, model.current else { return }
        switch intent {
        case .dismiss: dismiss()
        case .closeRoutine:
            routineDraft = nil
            page = .routines
        case .closeObjective:
            insightGoalId = nil
            title = ""
            lines = ""
            deadline = false
            adding = false
        case .reloadDraft:
            if let draft = model.state?.briefing.plan { review(draft) }
        case .reloadSettings:
            if let value = model.state?.briefing { readSettings(value) }
        }
    }

    private var hasUnsavedChanges: Bool {
        switch page {
        case .controls:
            return planning != savedPreferences.planning
        case .editRoutine, .useRoutine:
            return routineDraft?.hasChanges == true
        case .settings:
            return learning != savedPreferences.learning ||
                (model.scope.assistantId == nil && alerts != savedPreferences.alerts)
        case .saveRoutine:
            return title != initialRoutineName
        case .preview:
            guard let draft = reviewedPlan else { return false }
            return title != draft.title || lines != draft.steps.joined(separator: "\n")
        case .plan, .objectives:
            return !name.isEmpty || !steps.isEmpty || deadline || insightGoalId != nil
        default: return false
        }
    }

    private var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var steps: [String] {
        lines.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var maxSteps: Int { min(16, access?.maxSteps ?? 16) }

    private func problem(ongoing: Bool = false, freeform: Bool = false) -> String? {
        let limit = freeform ? 500 : 200
        if name.utf16.count > limit { return "Shorten the title to \(limit) characters." }
        let count = ongoing ? 50 : maxSteps
        if steps.count > count { return "Enter up to \(count) lines." }
        if steps.contains(where: { $0.utf16.count > 300 }) { return "Limit each line to 300 characters." }
        if Set(steps).count != steps.count { return "Give each line a different label." }
        if ongoing {
            if deadline && target <= (clock?.now ?? Date()) { return "Choose a future target date." }
        } else {
            if let issue = ReleasePlan(steps).problem { return issue }
        }
        return nil
    }

    private func nameField(_ prompt: String) -> some View {
        TextField(prompt, text: $title, axis: .vertical)
            .accessibilityLabel(prompt)
            .focused($editing, equals: .title)
            .lineLimit(1...6)
            .accessibilityIdentifier("activity.planning.title")
    }

    private func stepEditor(_ prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(prompt).font(.subheadline).foregroundStyle(.secondary)
            TextEditor(text: $lines)
                .focused($editing, equals: .lines)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .scrollContentBackground(.hidden)
                .frame(minHeight: min(linesHeight, 220))
                .accessibilityLabel(prompt)
                .accessibilityIdentifier("activity.planning.lines")
        }
    }

    @ViewBuilder private func planner(_ state: ActivityContinuity, ongoing: Bool) -> some View {
        let issue = problem(ongoing: ongoing, freeform: !ongoing)
        let links = state.briefing.planning == nil ? [] : (state.briefing.linkableGoals ?? [])
        let missing = insightGoalId != nil && !links.contains { $0.id == insightGoalId }
        Section {
            nameField(ongoing ? "Objective title" : "What do you want to accomplish?")
            stepEditor(ongoing ? "One milestone per line" : "Optional steps, one per line")
            if ongoing {
                if missing {
                    Text("The selected Insights goal is no longer available.")
                    Button("Remove link") { insightGoalId = nil }
                } else if !links.isEmpty {
                    Picker("Insights goal", selection: $insightGoalId) {
                        Text("None").tag(String?.none)
                        ForEach(links) { goal in
                            Text(verbatim: goal.title).tag(Optional(goal.id))
                        }
                    }
                    .accessibilityIdentifier("activity.objective.link")
                }
                Toggle("Set a target date", isOn: $deadline)
                if deadline { DatePicker("Target", selection: $target, in: (clock?.now ?? Date())...) }
            } else {
                dependencyHelp
            }
            if let issue { Label(issue, systemImage: "info.circle").font(.subheadline) }
            if ongoing {
                Button("Save objective") {
                    send(.objective(title: name, milestones: steps, targetAt: deadline ? target : nil,
                                    insightGoalId: insightGoalId), on: state)
                }
                .accessibilityIdentifier("activity.objective.save")
                .disabled(name.isEmpty || steps.isEmpty || issue != nil || missing)
            } else {
                Button("Preview steps") { plan(.objective(name, milestones: steps), on: state) }
                    .accessibilityIdentifier("activity.previewSteps")
                    .disabled(name.isEmpty || issue != nil)
            }
        } footer: {
            Text(ongoing
                 ? "Add 1 to 50 milestones to track across assignments. Each assignment has its own review and expiry."
                 : "GAIA prepares an editable draft. You’ll decide whether to start it in Activity.")
        }
    }

    private var dependencyHelp: some View {
        DisclosureGroup("Steps and dependencies") {
            Text("Confirm plain-language steps yourself. Checks run in order unless you give a supported check or private preparation an explicit dependency.")
            Text("Use “after none” for an independent check or “after 1,2” to wait for steps 1 and 2. Renumber dependencies after moving a step.")
            Text(verbatim: "after none: npm @scope/library@1.2.3\nafter 1: release org/repo v1.2.3")
                .font(.callout.monospaced()).textSelection(.enabled)
        }
    }

    @ViewBuilder private func preview(_ state: ActivityContinuity) -> some View {
        if let draft = state.briefing.plan, reviewedPlan?.id == draft.id {
            let issue = problem()
            Section {
                nameField("Plan title")
                LabeledContent("Permission", value: draft.permission.label)
                if let limit = draft.changeLimit, draft.permission == .review {
                    LabeledContent("Change limit", value: String(limit))
                }
                ForEach(Array(draft.explanation.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line).font(.subheadline)
                }
            } footer: { Text(draft.permission.explanation) }
            reviewLines("Evidence kept", values: draft.preserved.map(Self.localReceipt))
            reviewLines("Steps removed", values: draft.removed)
            if !steps.isEmpty, issue == nil {
                // The source assignment may describe an older revision. Only the resolved
                // draft identifies the exact repository and commit currently under review.
                advice(state, .draft(steps: steps, planId: draft.id), editable: true)
            }
            Section {
                stepEditor("Edit steps, one per line")
                dependencyHelp
                if let issue {
                    Label(issue, systemImage: "info.circle").font(.subheadline)
                } else if name.isEmpty || steps.isEmpty {
                    Text("Enter a plan title and at least one step to continue.").font(.subheadline)
                }
                let permitted = access?.permissions.contains(draft.permission) == true
                if !permitted { Text("This permission is unavailable. Check Activity controls before continuing.") }
                Button("Create proposal for review") {
                    send(.propose(planId: draft.id, title: name, steps: steps), on: state)
                }
                .disabled(!permitted || name.isEmpty || steps.isEmpty || issue != nil)
                .accessibilityIdentifier("activity.planning.propose")
                Button("Discard draft", role: .destructive) {
                    confirm(.discard(planId: draft.id), state, "Discard this draft?", draft.title, "Discard")
                }
                .accessibilityIdentifier("activity.planning.discard")
            } footer: {
                Text("Creating a proposal won’t start work. Review the exact checks, dependencies and changes in Activity. Edits here are saved only when you create a proposal.")
            }
        } else {
            Section {
                Text("This draft changed elsewhere. Your edits haven’t been applied.")
                if hasUnsavedChanges {
                    Text("Copy your edits before loading another draft.").font(.subheadline)
                    Text(verbatim: title + "\n" + lines).textSelection(.enabled)
                }
                if state.briefing.plan != nil {
                    Button("Load current draft") { request(.reloadDraft) }
                }
            }
        }
    }

    private static func localReceipt(_ text: String) -> String {
        guard let boundary = text.range(of: " · ", options: .backwards),
              let instant = InsightClock.date(String(text[boundary.upperBound...])) else { return text }
        let stamp = instant.formatted(date: .abbreviated, time: .standard)
        let zone = TimeZone.current.abbreviation(for: instant) ?? TimeZone.current.identifier
        return String(text[..<boundary.upperBound]) + stamp + " " + zone
    }

    @ViewBuilder private func reviewLines(_ heading: String, values: [String]) -> some View {
        if !values.isEmpty {
            Section(heading) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                    Text(verbatim: value).font(.subheadline)
                }
            }
        }
    }

    @ViewBuilder private func assignment(_ state: ActivityContinuity, value: Delegation) -> some View {
        Section {
            Text(verbatim: value.objective).font(.headline)
            ForEach(Array(value.steps.enumerated()), id: \.offset) { index, step in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "\(index + 1). " + step.readableLabel)
                    Text(verbatim: ActivityItem.displayStatus(step.status)).font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: { Text("Original assignment") }
        advice(state, .assignment(id: value.id))
        if page == .replan {
            Section {
                Button("Preview next steps") { plan(.replan(value), on: state) }
                    .accessibilityIdentifier("activity.replan.preview")
            } footer: {
                Text("Review which results can be kept and which steps need fresh evidence. Earlier approvals never carry over.")
            }
        } else {
            Section {
                nameField("Routine name")
                if name.utf16.count > 200 { Text("Shorten the name to 200 characters.") }
                Button("Save routine") { send(.saveRoutine(from: value, title: name), on: state) }
                    .disabled(name.isEmpty || name.utf16.count > 200)
                    .accessibilityIdentifier("activity.routine.save")
            } footer: {
                Text("A routine saves reusable steps in this destination. Each use creates a draft for review. It never grants permission.")
            }
        }
    }
}

private extension ActivityPlanningSheet {
    @ViewBuilder func objectives(_ state: ActivityContinuity) -> some View {
        Section {
            Button(adding ? "Close editor" : "New objective", systemImage: adding ? "chevron.up" : "plus") {
                if adding { request(.closeObjective) } else { adding = true; notice = nil }
            }
            .accessibilityIdentifier("activity.objective.add")
        } footer: {
            if !adding && state.briefing.goals.isEmpty {
                Text("Set a longer-term goal and break it into milestones. Plan the next assignment whenever you’re ready.")
            }
        }
        if adding {
            planner(state, ongoing: true)
        } else {
            objectiveList(state)
        }
    }

    @ViewBuilder func objectiveList(_ state: ActivityContinuity) -> some View {
        ForEach(state.briefing.goals) { goal in
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: goal.title).font(.headline)
                    if let id = goal.insightGoalId, state.briefing.planning != nil {
                        let title = state.briefing.linkableGoals?.first { $0.id == id }?.title
                        Label(title.map { "Insights goal · " + $0 } ?? "Linked to Insights", systemImage: "link")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(goal.completed), total: Double(max(1, goal.milestones.count))) {
                        Text("\(goal.completed) of \(goal.milestones.count) complete · \(goal.status.capitalized)")
                            .font(.subheadline)
                    }
                    if let next = goal.next { Text("Next · " + next).font(.subheadline.weight(.medium)) }
                    if let target = goal.targetAt {
                        if goal.status != "completed", clock?.isCurrent(target) == false {
                            Label("Past target · " + InsightClock.display(target), systemImage: "clock.badge.exclamationmark")
                                .font(.footnote.weight(.medium))
                        } else {
                            Text("Target · " + InsightClock.display(target)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
                DisclosureGroup("Milestones") {
                    ForEach(Array(goal.milestones.enumerated()), id: \.offset) { index, value in
                        Label(value, systemImage: index < goal.completed ? "checkmark.circle.fill" : "circle")
                            .accessibilityValue(index < goal.completed ? "Completed" : "Pending")
                    }
                }
                if !goal.assignmentIds.isEmpty {
                    DisclosureGroup("Linked assignments (\(goal.assignmentIds.count))") {
                        ForEach(Array(goal.assignmentIds.enumerated()), id: \.offset) { index, id in
                            Button("Assignment \(index + 1) · " + String(id.prefix(8))) { onOpen(id) }
                        }
                    }
                }
                if goal.status == "active" {
                    Button("Plan next steps", systemImage: "list.number") { plan(.goal(id: goal.id), on: state) }
                        .accessibilityIdentifier("activity.goal.plan")
                    if let next = goal.next {
                        Button("Confirm milestone", systemImage: "checkmark.circle") {
                            confirm(.goal(.advance, id: goal.id), state, "Mark this milestone complete?",
                                    next + "\n\nThis records your confirmation and clears any draft for this objective.",
                                    "Mark complete", destructive: false)
                        }
                        .accessibilityIdentifier("activity.goal.advance")
                    }
                }
                Menu("Manage objective") {
                    if goal.status == "active" {
                        Button("Pause objective") { changeStatus(.pause, goal, state) }
                        Button("Finish objective") {
                            confirm(.goal(.finish, id: goal.id), state, "Finish this objective?",
                                    goal.title + "\n\nAll milestones will be marked complete. The linked assignments stay unchanged.",
                                    "Finish", destructive: false)
                        }
                    } else if goal.status == "paused" {
                        Button("Resume objective") { changeStatus(.resume, goal, state) }
                    }
                    Button("Delete objective", role: .destructive) {
                        confirm(.goal(.delete, id: goal.id), state, "Delete this objective?",
                                goal.title + "\n\nIts milestones and draft will be removed. Linked assignments stay in Activity.",
                                "Delete")
                    }
                }
                .accessibilityIdentifier("activity.goal.manage")
            } footer: {
                if goal.status != "completed" {
                    Text("Confirm each milestone after checking the result. Pausing the objective leaves its assignments running.")
                }
            }
        }
    }

    func changeStatus(_ change: ActivityGoalChange, _ goal: ActivityBriefing.Goal, _ state: ActivityContinuity) {
        let action = ActivityContinuityAction.goal(change, id: goal.id)
        if state.briefing.plan?.goalId == goal.id {
            confirm(action, state, "Clear the current draft?",
                    "Changing this objective also removes its draft. Linked assignments stay unchanged.", "Continue")
        } else {
            send(action, on: state)
        }
    }

    @ViewBuilder func controls(_ state: ActivityContinuity) -> some View {
        let value = state.briefing
        if savedPreferences.revision != value.revision {
            Section {
                Text("Activity changed elsewhere. Reload before saving these preferences.")
                Button("Reload preferences") { request(.reloadSettings) }
            }
        } else if let options = planning {
            ActivityPlanningControls(options: Binding(
                get: { planning ?? options },
                set: { if savedPreferences.revision == value.revision { planning = $0 } }
            ), learning: value.learning)
            Section {
                Button("Save planning controls") { send(.planning(options), on: state) }
                    .disabled(!hasUnsavedChanges)
                    .accessibilityIdentifier("activity.planning.save")
            }
        } else {
            Text("Planning controls aren’t available in this destination.")
        }
    }

    @ViewBuilder func routineEditor(_ state: ActivityContinuity) -> some View {
        if let draft = routineDraft,
           let version = draft.routine.version, state.briefing.planning != nil,
           draft.revision == state.briefing.revision,
           state.briefing.routines.contains(where: { $0.id == draft.routine.id && $0.version == version }) {
            ActivityRoutineEditor(draft: draft, clock: clock)
            advice(state, .routine(id: draft.routine.id))
            Section {
                if draft.editing {
                    Button("Save new version") {
                        let action = ActivityContinuityAction.editRoutine(
                            id: draft.routine.id, version: version, title: draft.title,
                            defaults: draft.defaults, enabled: draft.enabled
                        )
                        saveVersion(action, on: state)
                    }
                    .disabled(draft.problem != nil || !draft.hasChanges)
                    .accessibilityIdentifier("activity.routine.update")
                } else {
                    Button("Preview steps") {
                        plan(.routine(id: draft.routine.id, inputs: draft.values), on: state)
                    }
                    .disabled(draft.problem != nil)
                    .accessibilityIdentifier("activity.routine.preview")
                }
            }
        } else {
            Text("Activity changed elsewhere. Reopen the routine to review the current version.")
        }
        Button("Back to routines") { request(.closeRoutine) }
    }

    @ViewBuilder private func advice(_ state: ActivityContinuity, _ source: ActivityAdviceSource, editable: Bool = false) -> some View {
        if state.briefing.learning, state.briefing.contextualAdvice == true {
            ActivityAdviceSection(model: model, state: state, source: source,
                                  draft: editable ? steps : nil, limit: maxSteps) { check in
                guard model.canEdit, model.state?.briefing.revision == state.briefing.revision,
                      let draft = reviewedPlan, draft.id == state.briefing.plan?.id,
                      page == .preview, ActivityAdviceSection.canAppend(check, to: steps, limit: maxSteps) else { return }
                lines = (steps + [check]).joined(separator: "\n")
                notice = .added
            } dismiss: { id in
                send(.dismissAdvice(adviceId: id), on: state)
            }
            .id(state.briefing.revision)
        }
    }

    func saveVersion(_ action: ActivityContinuityAction, on state: ActivityContinuity) {
        if state.briefing.plan?.sourceId != nil {
            confirm(action, state, "Save a new version?",
                    "If the current draft uses this routine, it will be cleared on all devices. Existing assignments stay unchanged.",
                    "Save new version")
        } else {
            send(action, on: state)
        }
    }

    func openRoutine(_ routine: ActivityBriefing.Routine, revision: Int, editing: Bool) {
        notice = nil
        routineDraft = ActivityRoutineDraft(routine, revision: revision, editing: editing)
        page = editing ? .editRoutine : .useRoutine
    }

    @ViewBuilder func routineActions(_ routine: ActivityBriefing.Routine, on state: ActivityContinuity) -> some View {
        let value = state.briefing
        if routine.enabled != false {
            Button("Use routine", systemImage: "doc.on.doc") {
                if routine.version != nil, value.planning != nil, routine.parameters?.isEmpty == false {
                    openRoutine(routine, revision: value.revision, editing: false)
                } else {
                    plan(.routine(id: routine.id), on: state)
                }
            }
            .accessibilityIdentifier("activity.routine.use")
        }
        if value.planning != nil, let version = routine.version {
            Button("Edit routine", systemImage: "pencil") {
                openRoutine(routine, revision: value.revision, editing: true)
            }
            .accessibilityIdentifier("activity.routine.edit")
            ActivityRoutineHistory(routine: routine, onOpen: onOpen) { prior in
                let action = ActivityContinuityAction.restoreRoutine(
                    id: routine.id, version: version, restoreVersion: prior.version
                )
                confirm(action, state, "Restore version \(prior.version)?",
                        prior.title + "\n\nThis restores the name, availability and saved defaults as a new version. It clears this routine’s draft. Existing assignments stay unchanged.",
                        "Restore", destructive: false)
            }
        }
    }

    @ViewBuilder func routines(_ state: ActivityContinuity) -> some View {
        let value = state.briefing
        if value.routines.isEmpty {
            Section("Saved routines") {
                Text("Open a completed assignment and choose Save as a routine to reuse its steps here.")
                    .foregroundStyle(.secondary)
            }
        }
        ForEach(value.routines) { routine in
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: routine.title).font(.headline)
                    if value.planning != nil, let version = routine.version {
                        Text("Version \(version) · " + (routine.enabled == false ? "Disabled" : "Review before use"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                let stepsLabel = routine.steps.count == 1 ? "1 step" : "\(routine.steps.count) steps"
                let usage = if routine.uses == 0 {
                    "Never used"
                } else if routine.uses == 1 {
                    "Used once"
                } else {
                    "Used \(routine.uses) times"
                }
                DisclosureGroup(stepsLabel + " · " + usage) {
                    ForEach(Array(routine.steps.enumerated()), id: \.offset) { index, step in
                        Text(verbatim: "\(index + 1). " + step)
                    }
                }
                routineActions(routine, on: state)
                Button("Delete routine", role: .destructive) {
                    confirm(.deleteRoutine(id: routine.id), state, "Delete this routine?",
                            routine.title + "\n\nIts draft will also be removed. Existing assignments stay in Activity.", "Delete")
                }
            }
        }
        if !value.suggestions.isEmpty {
            Section("Suggested routines") {
                ForEach(Array(value.suggestions.enumerated()), id: \.offset) { _, suggestion in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: suggestion.title).font(.headline)
                        Text(verbatim: suggestion.detail).font(.subheadline)
                    }
                    Button("Review before saving") {
                        Task { @MainActor in
                            guard let assignment = await model.completedAssignment(suggestion.assignmentId),
                                  phase == .active else { return }
                            source = assignment
                            initialRoutineName = suggestion.title
                            title = suggestion.title
                            page = .saveRoutine
                        }
                    }
                    .accessibilityIdentifier("activity.routine.suggested")
                }
            }
        }
        Section("Outcome learning") {
            if !value.learning {
                Text("Learning is off. You can still save routines from completed assignments.")
            } else if value.lessons.isEmpty {
                Text("Outcomes from new assignments will appear here.")
            }
            if value.planning != nil, value.learning, let reliability = value.reliability {
                ActivityReliabilitySummary(counts: reliability)
            }
            Button("Assignment alerts & learning") { readSettings(value); page = .settings }
        }
        ForEach(value.lessons) { lesson in
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: lesson.title).font(.headline)
                    Text(verbatim: lesson.detail)
                    Text(InsightClock.display(lesson.createdAt)).font(.footnote).foregroundStyle(.secondary)
                }
                Button("Open assignment") { onOpen(lesson.assignmentId) }
                Button("Forget outcome", role: .destructive) {
                    confirm(.forget(lessonId: lesson.id), state, "Forget this outcome?",
                            "It will no longer guide suggestions. The assignment and any saved routine stay in Activity.", "Forget")
                }
                .accessibilityIdentifier("activity.forget")
            }
        }
    }

    @ViewBuilder func preferences(_ state: ActivityContinuity) -> some View {
        let value = state.briefing
        Section {
            if state.scope.assistantId != nil {
                LabeledContent("Assignment alerts", value: "Inbox only")
            } else {
                Picker("Assignment alerts", selection: $alerts) {
                    Text("Inbox only").tag(AssignmentAlerts.inbox)
                    Text("Decisions and problems").tag(AssignmentAlerts.important)
                    Text("Also include completions").tag(AssignmentAlerts.all)
                }
                .pickerStyle(.inline)
            }
            if let delivery, state.scope.assistantId == nil {
                NavigationLink("Insights delivery settings") {
                    InsightPreferencesView(services: delivery, deliveryFirst: true, scope: state.scope, includeAssignments: false)
                }
                .accessibilityIdentifier("activity.insights.delivery")
            }
        } footer: {
            if state.scope.assistantId != nil {
                Text("Named assistants keep updates in their own inbox. Push notifications and spoken briefings are unavailable here.")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Problems include failures and uncertain outcomes. Push requires notifications in Insights and follows your quiet hours.")
                    if state.scope.projectId != nil {
                        Text("In Insights, add this project as a source and enable it under Project alerts. Details stay in the project inbox.")
                    } else {
                        Text("For eligible personal calls, turn on voice offers in Insights and Spoken briefings in Goals, situations & learning. GAIA asks before reading details.")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        Section {
            Toggle("Learn from assignment outcomes", isOn: $learning)
                .accessibilityIdentifier("activity.learning")
        } footer: {
            Text("Use future outcomes here to guide drafts and suggest routines. Turning this off clears learned outcomes and suggestions. Saved routines stay available.")
        }
        Section {
            if savedPreferences.revision != value.revision {
                Text("Activity changed elsewhere. Reload before saving these preferences.")
                Button("Reload preferences") { request(.reloadSettings) }
            } else {
                Button("Save preferences") {
                    let level = state.scope.assistantId == nil ? alerts : .inbox
                    let action = ActivityContinuityAction.settings(alerts: level, learning: learning)
                    if !learning && value.learning {
                        confirm(action, state, "Turn off outcome learning?",
                                "This clears learned outcomes and suggestions in " + destination + ". Your routines will be kept.",
                                "Turn off")
                    } else {
                        send(action, on: state)
                    }
                }
                .disabled(alerts == value.alerts && learning == value.learning)
                .accessibilityIdentifier("activity.settings.save")
            }
        }
    }

    func readSettings(_ value: ActivityBriefing) {
        savedPreferences = Preferences(value)
        alerts = value.alerts
        learning = value.learning
        planning = value.planning
    }

    func confirm(_ action: ActivityContinuityAction, _ state: ActivityContinuity, _ title: String,
                 _ message: String, _ button: String, destructive: Bool = true) {
        decision = Decision(state: state, action: action, title: title, message: message, button: button,
                            destructive: destructive)
    }

    func plan(_ source: ActivityPlanSource, on state: ActivityContinuity) {
        if let existing = state.briefing.plan {
            confirm(.plan(source), state, "Replace your current draft?",
                    existing.title + "\n\nThis replaces your draft in " + destination + " on all devices.", "Replace draft")
        } else {
            send(.plan(source), on: state)
        }
    }

    func review(_ draft: ActivityBriefing.Plan) {
        reviewedPlan = draft
        title = draft.title
        lines = draft.steps.joined(separator: "\n")
        page = .preview
    }

    func send(_ action: ActivityContinuityAction, on state: ActivityContinuity) {
        guard phase == .active else { return }
        notice = nil
        editing = nil
        Task { @MainActor in
            guard let value = await model.save(action, on: state), phase == .active else { return }
            switch action {
            case .plan:
                if let draft = value.plan {
                    routineDraft = nil
                    review(draft)
                }
            case .propose:
                if let id = value.proposalId { onOpen(id) }
            case .discard:
                dismiss()
            case .settings, .planning:
                readSettings(value)
                notice = .preferences
            case .objective:
                insightGoalId = nil
                adding = false
                title = ""
                lines = ""
                deadline = false
                notice = .objective
            case .saveRoutine, .editRoutine, .restoreRoutine:
                routineDraft = nil
                page = .routines
                notice = .routine
            case .dismissAdvice:
                routineDraft?.acknowledgeDismissal(value)
                notice = .dismissed
            case .goal, .forget, .deleteRoutine, .seen:
                break
            }
        }
    }
}
