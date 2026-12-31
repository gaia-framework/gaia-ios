import GaiaSDK
import SwiftUI

/// Navigation can suspend the list's task while a situation stays on screen.
/// Let the visible destination recheck its own access and refresh the shared model.
struct InsightContinuityRefresh: ViewModifier {
    @EnvironmentObject private var session: AppSessionStore
    @Environment(\.scenePhase) private var phase
    let model: InsightContinuityModel
    let clear: @MainActor () -> Void

    private struct Refresh: Equatable {
        let phase: ScenePhase
        let change: UUID
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: phase) { if phase != .active { clear() } }
            .onChange(of: session.insightPolicyRefreshID) { clear() }
            .onChange(of: session.insightReviewRefreshID) {
                if phase == .active && !model.busy { Task { await model.load() } }
            }
            .task(id: Refresh(phase: phase, change: session.insightsRefreshID)) {
                guard phase == .active else { return }
                await model.load()
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    if !model.busy { await model.load() }
                }
            }
    }
}

struct InsightContinuityView: View {
    @Environment(\.scenePhase) private var phase
    @StateObject private var model: InsightContinuityModel
    @State private var selected: String?
    @EnvironmentObject private var router: AppRouter
    @State private var delegation: InsightGoal?
    @State private var capabilities: DelegationCapabilities?
    @State private var situationID: String?
    @State private var editor: Editor?
    @State private var hours: InsightWorkScheduleEditor.Snapshot?
    @State private var editorInvalidated = false
    @State private var removal: Removal?
    @State private var reviewingChannels = false
    private let destination: String
    private let services: ServiceBundle

    private struct Editor: Identifiable {
        let id = UUID()
        let initial: InsightGoalDraft
        let revision: Int
    }

    private struct Removal: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let button: String
        let change: InsightContinuityChange
        let revision: Int
    }

    init(services: ServiceBundle, scope: InsightScope, destination: String) {
        self.services = services
        self.destination = destination
        _model = StateObject(wrappedValue: .init(api: services.insights, scope: scope))
    }

    var body: some View {
        InsightListPane(services: services, scope: model.scope, selected: $selected,
                        hasRows: !model.linkedIDs.isEmpty) {
            List {
                if phase == .active && model.isCurrent {
                    Label(destination, systemImage: "person.crop.circle")
                        .font(.subheadline.weight(.medium))
                        .accessibilityLabel("Current inbox, " + destination)
                    if let error = model.error {
                        Label(error, systemImage: "exclamationmark.circle")
                        Button("Try again") { Task { await model.load() } }
                    } else if let page = model.page, let prefs = model.preferences {
                        if editorInvalidated {
                            Text("Your goals or settings changed elsewhere. Reopen the latest version before editing.")
                                .foregroundStyle(.secondary)
                        }
                        if let notice = model.notice { Text(notice).foregroundStyle(.secondary) }
                        if page.contextualPlanning == true {
                            InsightPlanningButton(model: model, api: services.insights, page: page, goal: nil) { selected = $0 }
                        }
                        if prefs.personalize,
                           prefs.reliability?.learnOutcomes == true || prefs.reliability?.learnBehavior == true,
                           !page.suggestions.isEmpty {
                            suggestions(page)
                        }
                        if !page.situations.isEmpty { situations(page) }
                        if page.smartCatchUp { groupedUpdates(page) }
                        goals(page)
                        settings(page, prefs)
                        if prefs.personalize, prefs.reliability?.learnOutcomes == true, let evaluation = page.evaluation {
                            InsightFeedbackReview(evaluation: evaluation, includesBehavior: prefs.reliability?.learnBehavior == true)
                        }
                        learning(page)
                    } else {
                        ProgressView("Checking goals and learning…")
                    }
                }
            }
            .gaiaReadableListContent()
            .disabled(model.busy)
            .refreshable { if !model.busy { await model.load() } }
        }
        .privacySensitive()
        .navigationTitle("Goals, situations & learning")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $reviewingChannels) {
            InsightPreferencesView(services: services, deliveryFirst: true, scope: model.scope)
        }
        .navigationDestination(item: $situationID) { id in
            InsightSituationView(services: services, model: model, id: id)
        }
        .toolbar {
            if model.busy && model.page != nil {
                ToolbarItem(placement: .primaryAction) { ProgressView() }
            }
        }
        .task(id: canDelegate) {
            capabilities = nil
            guard canDelegate else { return }
            let result = try? await services.activity.capabilities()
            guard !Task.isCancelled, canDelegate else { return }
            capabilities = result
        }
        .sheet(item: $delegation) { goal in
            if let capabilities, canDelegate, model.allowsDelegation(of: goal) {
                NavigationStack {
                    DelegationEditor(services: services, capabilities: capabilities, scope: model.scope,
                                     sources: [], goal: goal, destination: destination) { id in
                        delegation = nil
                        router.activityRequest = AppRouter.activityTarget(id: id, href: nil,
                                                                         frontend: ServerProfile.current?.frontend)
                    }
                }
            }
        }
        .sheet(item: $hours) { snapshot in
            if phase == .active, model.isCurrent, snapshot.revision == model.page?.revision {
                InsightWorkScheduleEditor(snapshot: snapshot) { schedule, zone in
                    hours = nil
                    submit(.settings(workSchedule: schedule, timeZone: zone), revision: snapshot.revision)
                }
                .disabled(model.busy)
            }
        }
        .sheet(item: $editor) { edit in
            if model.isCurrent, let page = model.page, edit.revision == page.revision, phase == .active {
                InsightGoalEditor(initial: edit.initial, destination: destination,
                                  zone: page.supportsGoalPlanning ? model.planningZone : nil,
                                  needsZone: page.supportsGoalPlanning && model.planningZone == nil,
                                  planning: model.preferences?.reliability?.planning == true,
                                  checks: page.availableChecks(excluding: edit.initial.id)) { draft in
                    editor = nil
                    submit(.saveGoal(draft), revision: edit.revision)
                }
                .disabled(model.busy)
            }
        }
        .alert(item: $removal) { action in
            Alert(title: Text(action.title), message: Text(action.message),
                  primaryButton: .destructive(Text(action.button)) {
                      submit(action.change, revision: action.revision)
                  }, secondaryButton: .cancel())
        }
        .onChange(of: model.linkedIDs) {
            if let selected, !model.linkedIDs.contains(selected) { self.selected = nil }
        }
        .onChange(of: delegation.map { model.allowsDelegation(of: $0) }) { _, allowed in
            if allowed == false { delegation = nil }
        }
        .onChange(of: model.page?.revision) {
            if let hours, model.page?.revision != hours.revision {
                editorInvalidated = model.page != nil
                self.hours = nil
            }
            if let editor, model.page?.revision != editor.revision {
                editorInvalidated = model.page != nil
                self.editor = nil
            }
            if model.page?.revision != removal?.revision { removal = nil }
        }
        .modifier(InsightContinuityRefresh(model: model, clear: clear))
    }

    private var canDelegate: Bool {
        phase == .active && model.isCurrent && model.page?.goals.contains(where: { $0.state == .active }) == true
    }

    private func clear() {
        delegation = nil
        capabilities = nil
        hours = nil
        editor = nil
        editorInvalidated = false
        removal = nil
        selected = nil
        model.clear()
    }

    private func submit(_ change: InsightContinuityChange, revision: Int) {
        editorInvalidated = false
        Task { await model.submit(change, revision: revision) }
    }

    private func situations(_ page: InsightContinuity) -> some View {
        Section {
            ForEach(page.situations) { situation in
                Button { situationID = situation.id } label: {
                    HStack {
                        InsightSituationRow(situation: situation)
                        Spacer(minLength: 6)
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("insights.situation")
                .accessibilityHint("Review the plan, change history and links to updates")
            }
        } header: {
            Label("Situations", systemImage: "point.3.connected.trianglepath.dotted")
        } footer: {
            Text("Follow a goal as new evidence arrives. Open a situation to check or correct its links.")
        }
    }

    @ViewBuilder private func groupedUpdates(_ page: InsightContinuity) -> some View {
        Section("Grouped updates") {
            if page.groups.isEmpty {
                Label("No related changes to review.", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(page.groups.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 8) {
                    if group.urgent {
                        Label("Time-sensitive", systemImage: "clock.badge.exclamationmark")
                            .foregroundStyle(.orange).font(.footnote.weight(.semibold))
                    }
                    Text(verbatim: group.title).font(.headline)
                    Text(verbatim: group.summary).font(.subheadline)
                    links(group.itemIds)
                }
                .padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder private func links(_ ids: [String]) -> some View {
        ForEach(Array(ids.enumerated()), id: \.offset) { index, id in
            Button { selected = id } label: {
                Label(model.titles[id] ?? "Review update \(index + 1)", systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("insights.continuity.link")
            .accessibilityHint("Open the current evidence in this inbox")
        }
    }

    private func goals(_ page: InsightContinuity) -> some View {
        Section {
            Button {
                editorInvalidated = false
                editor = .init(initial: .init(), revision: page.revision)
            } label: {
                Label("Add a goal", systemImage: "plus.circle")
            }
            .disabled(page.goals.count >= 12)
            .accessibilityIdentifier("insights.goal.add")
            ForEach(page.goals) { goal in
                DisclosureGroup {
                    milestones(goal, page)
                    if !page.situations.contains(where: { $0.id == goal.id }) { links(goal.matches) }
                    actions(goal, page)
                } label: {
                    let completed = goal.steps.filter(\.done).count
                    let stopped = goal.state != .active && goal.steps.contains(where: \.automatic)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(verbatim: goal.title).font(.headline)
                        if let target = goal.targetAt.flatMap(InsightClock.date),
                           let zone = model.planningZone {
                            Label("Target \(InsightClock.zoned(target, in: zone))", systemImage: "calendar")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if stopped {
                            Text("\(goal.state.rawValue.capitalized) · Tracking stopped")
                                .font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            Text("\(goal.state.rawValue.capitalized) · \(completed) of \(goal.steps.count) milestones")
                                .font(.subheadline).foregroundStyle(.secondary)
                            ProgressView(value: Double(completed), total: Double(goal.steps.count))
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .combine)
                }
            }
        } header: {
            Text("Goals in this inbox (\(page.goals.count) of 12)")
        } footer: {
            Text("Track milestones or a software release. Pausing Insights keeps your goals. Turning it off deletes them.")
        }
    }

    @ViewBuilder private func milestones(_ goal: InsightGoal, _ page: InsightContinuity) -> some View {
        ForEach(Array(goal.steps.enumerated()), id: \.offset) { index, step in
            if step.automatic {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: step.label)
                        if goal.state == .active {
                            Text(step.done ? "Verified by GAIA" : "Awaiting verification")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        if goal.state == .active && (!page.backgroundInvestigations ||
                            model.preferences?.categories.contains("dependency") != true) {
                            Text("Enable Background investigations and the Dependency topic to verify this milestone.")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else if !step.detail.isEmpty {
                            Text(verbatim: step.detail).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    let stepSymbol: String = if goal.state != .active {
                        "stop.circle"
                    } else if step.done {
                        "checkmark.seal.fill"
                    } else {
                        "arrow.triangle.2.circlepath"
                    }
                    Image(systemName: stepSymbol)
                }
                .accessibilityElement(children: .combine)
            } else {
                Button {
                    var draft = InsightGoalDraft(goal: goal)
                    draft.steps[index].done.toggle()
                    submit(.saveGoal(draft), revision: page.revision)
                } label: {
                    Label(step.label, systemImage: step.done ? "checkmark.circle.fill" : "circle")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("insights.goal.milestone")
                .accessibilityValue(step.done ? "Complete" : "Incomplete")
                .accessibilityHint("Toggle milestone completion")
                .disabled(goal.state != .active)
            }
        }
    }

    @ViewBuilder private func actions(_ goal: InsightGoal, _ page: InsightContinuity) -> some View {
        let exceedsLimit = goal.state != .active &&
            goal.steps.filter(\.automatic).count > page.availableChecks(excluding: goal.id)
        if goal.isPlannable, page.contextualPlanning == true {
            InsightPlanningButton(model: model, api: services.insights, page: page, goal: goal) { selected = $0 }
        }
        if goal.state == .active, capabilities?.permissions.isEmpty == false {
            Button("Delegate goal", systemImage: "list.bullet.rectangle") { delegation = goal }
                .accessibilityIdentifier("activity.delegateGoal")
        }
        Button("Edit goal", systemImage: "pencil") {
            editorInvalidated = false
            editor = .init(initial: .init(goal: goal), revision: page.revision)
        }
        let goalAction: LocalizedStringKey = if goal.state == .active {
            "Pause goal"
        } else if goal.state == .paused { "Resume goal" } else { "Reopen goal" }
        Button(goalAction,
               systemImage: goal.state == .active ? "pause.circle" : "play.circle") {
            var draft = InsightGoalDraft(goal: goal)
            draft.state = goal.state == .active ? .paused : .active
            submit(.saveGoal(draft), revision: page.revision)
        }
        .disabled(exceedsLimit)
        if exceedsLimit {
            Text("Pause another goal or remove a check first. Each inbox supports 12 active automatic checks.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if goal.state != .completed {
            Button("Complete goal", systemImage: "checkmark.seal") {
                var draft = InsightGoalDraft(goal: goal)
                draft.state = .completed
                submit(.saveGoal(draft), revision: page.revision)
            }
            .disabled(goal.steps.contains { $0.automatic && !$0.done })
        }
        Button(role: .destructive) {
            removal = .init(title: "Delete this goal?", message: "This removes the goal and its milestones from this inbox on all devices.",
                            button: "Delete goal", change: .deleteGoal(id: goal.id), revision: page.revision)
        } label: {
            Label("Delete goal", systemImage: "trash")
        }
    }

    private func settings(_ page: InsightContinuity, _ preferences: InsightPreferences) -> some View {
        let reflect = preferences.reflectOnFeedback == true && preferences.personalize &&
            preferences.sources.contains("identity") && preferences.sources.contains("learned")
        return Section {
            if let schedule = page.workSchedule {
                let zone = page.timeZone ?? preferences.timeZone
                Button {
                    editorInvalidated = false
                    hours = .init(initial: schedule, revision: page.revision, zone: zone, canEditZone: page.timeZone != nil)
                } label: {
                    HStack {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Working hours")
                                Text("\(schedule.count) \(schedule.count == 1 ? "day" : "days") a week · \(zone)")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "calendar.badge.clock").foregroundStyle(.tint) }
                        Spacer()
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .multilineTextAlignment(.leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("insights.hours")
            }
            option("Group related updates", id: "catchUp", enabled: page.smartCatchUp,
                   help: "Bring related changes and held updates together for a quick review.",
                   revision: page.revision) { .settings(smartCatchUp: $0) }
            option("Remember feedback", id: "feedback", enabled: page.rememberFeedback,
                   help: "Use recent feedback for up to seven days. Learn from alert outcomes has its own 30-day setting under Sources and delivery.",
                   requirement: preferences.personalize ? nil : "Turn on Learn from feedback first.",
                   revision: page.revision) { .settings(rememberFeedback: $0) }
            option("Background investigations", id: "investigate", enabled: page.backgroundInvestigations,
                   help: "GAIA can check related context and show findings with the evidence. It won’t write to connected services.",
                   requirement: preferences.investigate ? nil : "Turn on Allow investigations first.",
                   revision: page.revision) { .settings(backgroundInvestigations: $0) }
            if let limit = page.investigationLimit {
                let help = Text("Limits extra GitHub comparisons with earlier passing checks across your account in any 24-hour period. Choose None to turn off these comparisons. Other milestone checks continue.")
                Picker(selection: Binding(get: { limit }, set: { value in
                    guard value != limit else { return }
                    submit(.settings(investigationLimit: value), revision: page.revision)
                })) {
                    ForEach(InsightContinuity.investigationLimits, id: \.self) { count in
                        Text(count == 0 ? "None" : "\(count)").tag(count)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Daily investigation limit", systemImage: "gauge.with.dots.needle.50percent")
                        help.font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("insights.investigation.limit")
                .accessibilityHint(help)
            }
            if let spoken = page.spokenBriefings {
                let requirement = InsightContinuityModel.spokenRequirement(serverAllowsVoice: model.serverAllowsVoice,
                                                                           ownerAllowsVoice: preferences.voice)
                option("Spoken briefings", id: "spoken", enabled: spoken,
                       help: "When GAIA offers an update in a private call, say “Read my briefing” or tap Read aloud. Fresh calls are excluded.",
                       requirement: requirement,
                       revision: page.revision) { .settings(spokenBriefings: $0) }
                if spoken, requirement == nil, let length = page.briefingLength {
                    Picker("Spoken detail", selection: Binding(get: { length }, set: { value in
                        if value != length { submit(.settings(briefingLength: value), revision: page.revision) }
                    })) {
                        Text("Brief").tag(InsightBriefingLength.brief)
                        Text("Detailed").tag(InsightBriefingLength.detailed)
                    }
                    .accessibilityIdentifier("insights.learning.length")
                }
            }
            option("Review behavior", id: "behavior", enabled: page.reviewBehavior,
                   help: "Get periodic summaries of how GAIA responds to your feedback.",
                   requirement: reflect ? nil : "Requires Learn from feedback, Reflect on feedback, Adaptive Identity and Learned memory.",
                   revision: page.revision) { .settings(reviewBehavior: $0) }
            NavigationLink {
                InsightPreferencesView(services: services, scope: model.scope)
            } label: {
                Label("Sources and delivery", systemImage: "slider.horizontal.3")
            }
        } header: {
            Text("Across your account")
        } footer: {
            Text("These settings apply across inboxes and devices. Switches save immediately. Choose any required permissions in Sources and delivery.")
        }
    }

    private func option(_ title: String, id: String, enabled: Bool, help: String, requirement: String? = nil,
                        revision: Int, change: @escaping (Bool) -> InsightContinuityChange) -> some View {
        Toggle(isOn: Binding(get: { enabled }, set: { submit(change($0), revision: revision) })) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(requirement ?? help).font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 3)
        }
        .disabled(requirement != nil && !enabled)
        .accessibilityIdentifier("insights.learning." + id)
    }

    private func suggestions(_ page: InsightContinuity) -> some View {
        Section {
            ForEach(page.suggestions) { suggestion in
                VStack(alignment: .leading, spacing: 8) {
                    if suggestion.question == true {
                        Label("A question from GAIA", systemImage: "questionmark.bubble")
                            .font(.subheadline.weight(.semibold))
                    }
                    Text(verbatim: suggestion.text).font(.body)
                    if let evidence = suggestion.evidence, !evidence.isEmpty {
                        Text(verbatim: evidence).font(.footnote).foregroundStyle(.secondary)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 24) { reviewActions(suggestion, page) }
                        VStack(alignment: .leading) { reviewActions(suggestion, page) }
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .contain)
            }
        } header: {
            Label("Suggestions from feedback", systemImage: "lightbulb")
        } footer: {
            Text("You can undo changes to ranking and briefing timing here. Delivery channels only change when you choose them in settings and save.")
        }
    }

    @ViewBuilder private func reviewActions(_ suggestion: InsightContinuity.Suggestion, _ page: InsightContinuity) -> some View {
        if suggestion.effect == "channels" {
            Button { reviewingChannels = true } label: {
                Label("Review delivery settings", systemImage: "slider.horizontal.3").frame(minHeight: 44)
            }
            .accessibilityIdentifier("insights.suggestion.channels")
        } else if suggestion.canAccept {
            let briefing = suggestion.effect == "briefing"
            let apply = if briefing {
                "Use briefing"
            } else if suggestion.question == true { "Yes" } else { "Accept" }
            let restore = briefing ? "Undo briefing rule" : "Restore ranking"
            Button {
                submit(.reviewSuggestion(id: suggestion.id, accept: true), revision: page.revision)
            } label: {
                Label(suggestion.undo == true ? restore : apply,
                      systemImage: suggestion.undo == true ? "arrow.uturn.backward" : "checkmark").frame(minHeight: 44)
            }
            .accessibilityIdentifier("insights.suggestion.accept")
        }
        if suggestion.undo != true {
            Button {
                submit(.reviewSuggestion(id: suggestion.id, accept: false), revision: page.revision)
            } label: {
                Label("Dismiss", systemImage: "xmark").frame(minHeight: 44)
            }
            .accessibilityIdentifier("insights.suggestion.dismiss")
        }
    }

    @ViewBuilder private func learning(_ page: InsightContinuity) -> some View {
        if page.rememberFeedback || model.preferences?.reliability?.learnBehavior == true || !page.signals.isEmpty {
            Section {
                if page.signals.isEmpty {
                    Text("No remembered feedback for this inbox.").foregroundStyle(.secondary)
                }
                ForEach(page.signals) { signal in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(signal.kind.replacingOccurrences(of: "_", with: " ").capitalized)
                            .font(.headline)
                        Text(signal.reasonLabel)
                        Text("Expires \(InsightClock.display(signal.expiresAt))")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Forget this feedback", role: .destructive) {
                            removal = .init(title: "Forget this feedback?",
                                            message: "GAIA will forget this feedback in \(destination). Your original update stays intact.",
                                            button: "Forget", change: .reset(id: signal.id), revision: page.revision)
                        }
                        .buttonStyle(.borderless)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("insights.learning.forget")
                    }
                }
                if !page.signals.isEmpty {
                    Button("Reset feedback in this inbox", role: .destructive) {
                        removal = .init(title: "Reset remembered feedback?",
                                        message: "This clears remembered feedback and actions in \(destination). Other inboxes stay unchanged.",
                                        button: "Reset feedback", change: .reset(), revision: page.revision)
                    }
                    .accessibilityIdentifier("insights.learning.reset")
                }
            } header: {
                Text("Feedback in this inbox")
            }
        }
        if page.reviewBehavior || !page.reflections.isEmpty {
            Section("Behavior reviews") {
                if page.reflections.isEmpty {
                    Text("Your next review will appear here when there’s enough feedback.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(page.reflections.enumerated()), id: \.offset) { _, reflection in
                    Text(verbatim: reflection).textSelection(.enabled)
                }
            }
        }
    }
}

private struct InsightGoalEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: InsightGoalDraft
    @State private var confirmRegistry = false
    private let initial: InsightGoalDraft
    private let destination: String
    private let zone: TimeZone?
    private let needsZone: Bool
    private let planning: Bool
    private let checks: Int
    private let save: (InsightGoalDraft) -> Void

    init(initial: InsightGoalDraft, destination: String, zone: TimeZone?, needsZone: Bool, planning: Bool,
         checks: Int, save: @escaping (InsightGoalDraft) -> Void) {
        self.zone = zone
        self.needsZone = needsZone
        self.planning = planning
        self.initial = initial
        self.destination = destination
        self.checks = checks
        self.save = save
        _draft = State(initialValue: initial)
    }

    private var hasChanges: Bool { draft != initial }
    private var exceedsLimit: Bool { draft.state == .active && draft.steps.filter(\.automatic).count > checks }
    private var canComplete: Bool {
        let unchanged = initial.state == .completed &&
            initial.steps.filter(\.automatic).map(\.trimmed) == draft.steps.filter(\.automatic).map(\.trimmed)
        return unchanged || !draft.steps.contains { $0.automatic && !$0.done }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Goal title", text: $draft.title, axis: .vertical)
                        .accessibilityIdentifier("insights.goal.title")
                    if draft.id != nil {
                        Picker("Status", selection: $draft.state) {
                            ForEach(InsightGoal.State.allCases, id: \.self) { state in
                                if state != .completed || canComplete || draft.state == .completed {
                                    Text(state.rawValue.capitalized).tag(state)
                                }
                            }
                        }
                    }
                } header: {
                    Text(destination)
                } footer: {
                    Text("Use up to 100 characters. This goal belongs to this inbox.")
                    if !draft.title.isEmpty && !draft.validTitle {
                        Text("Enter a single line of up to 100 characters.").foregroundStyle(.red)
                    }
                }
                if let zone {
                    schedule(zone)
                } else if needsZone {
                    Section("Planning") {
                        Label("Choose a supported time zone under Sources and delivery before editing the target date.",
                              systemImage: "exclamationmark.triangle")
                    }
                }
                Section {
                    ForEach($draft.steps) { $step in
                        milestone($step)
                    }
                    .onMove { draft.steps.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { indexes in
                        if draft.steps.count > indexes.count { draft.steps.remove(atOffsets: indexes) }
                    }
                    if draft.steps.count < 10 {
                        Button("Add milestone", systemImage: "plus.circle") { draft.steps.append(.init()) }
                            .accessibilityIdentifier("insights.goal.addStep")
                    }
                } header: {
                    Text("Milestones (\(draft.steps.count) of 10)")
                } footer: {
                    Text("Add 1–10 distinct milestones, up to 180 characters each. Use a plain description for a manual checklist.")
                    if zone != nil {
                        Text("Drag to reorder steps. GAIA plans unfinished milestones in this order. Enter working minutes or choose an estimate.")
                    }
                    if draft.hasRepeatedSteps {
                        Text("Give each milestone a different name.").foregroundStyle(.red)
                    }
                    if exceedsLimit {
                        Text("Each inbox supports 12 automatic checks on active goals. You can use \(checks) here.")
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    DisclosureGroup("Track a software release") {
                        Text("Use one line per milestone. Keep the lowercase prefix and replace the example with your exact repository, tag, package or version.")
                            .font(.subheadline)
                        ForEach(["pr owner/repo#123", "release owner/repo v1.2.3", "npm @scope/pkg@1.2.3",
                                 "consumer owner/app @scope/pkg@1.2.3"], id: \.self) { example in
                            Text(verbatim: example).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                } footer: {
                    Text("Automatic checks need Background investigations and the Dependency topic. Select the GitHub repositories you want to check. npm checks send the package name and version to the public npm registry.")
                }
                if draft.state == .completed && !canComplete {
                    Text("Wait for automatic verification before completing this goal.")
                        .foregroundStyle(.secondary)
                }
            }
            .gaiaReadableListContent()
            .privacySensitive()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(draft.id == nil ? "New goal" : "Edit goal")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(hasChanges)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if draft.steps.contains(where: \.usesRegistry) { confirmRegistry = true }
                        else { save(draft) }
                    }
                    .disabled(!hasChanges || !draft.valid || exceedsLimit || (draft.state == .completed && !canComplete))
                    .accessibilityIdentifier("insights.goal.save")
                }
            }
            .alert("Check the public npm registry?", isPresented: $confirmRegistry) {
                Button(dismissing: "Cancel", role: .cancel)
                Button("Save goal") { save(draft) }
            } message: {
                Text("Automatic npm checks send the package name and exact version to the public registry. Only enter package information you can share publicly.")
            }
        }
    }

    private func schedule(_ zone: TimeZone) -> some View {
        Section {
            Toggle("Set a target date", isOn: Binding(get: { draft.targetAt != nil }, set: { enabled in
                var calendar = Calendar.current
                calendar.timeZone = zone
                let nextWeek = calendar.date(byAdding: .day, value: 7, to: .now) ?? .now
                draft.targetAt = enabled ? calendar.date(bySettingHour: 17, minute: 0, second: 0, of: nextWeek) : nil
            }))
            .accessibilityIdentifier("insights.goal.target")
            if let target = Binding($draft.targetAt) {
                DatePicker("Finish by", selection: target)
                    .environment(\.timeZone, zone)
                    .accessibilityIdentifier("insights.goal.finishBy")
                if zone.identifier != TimeZone.current.identifier {
                    Text("On this device · \(InsightClock.zoned(target.wrappedValue, in: .current))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Planning · \(zone.identifier == "GMT" ? "UTC" : zone.identifier)")
        } footer: {
            if !planning {
                Text("Turn on Schedule conflicts in Sources and delivery to use these estimates.")
            } else {
                Text("GAIA works back from the target or the earliest confirmed linked deadline. Changing a target won’t change a commitment or schedule an alert.")
            }
        }
    }

    private func milestone(_ step: Binding<InsightGoalDraft.Step>) -> some View {
        let entry = step.wrappedValue
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                if !entry.automatic {
                    Button { step.wrappedValue.done.toggle() } label: {
                        Image(systemName: entry.done ? "checkmark.circle.fill" : "circle")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(entry.trimmed.isEmpty ? "Milestone completed" : "Completed, " + entry.trimmed)
                    .accessibilityValue(entry.done ? "Yes" : "No")
                }
                TextField("Milestone", text: step.label, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(minHeight: 44)
                    .onChange(of: entry.label) { previous, _ in
                        if entry.automatic || InsightGoalDraft.Step(label: previous).automatic {
                            step.wrappedValue.done = false
                        }
                    }
                    .accessibilityIdentifier("insights.goal.step")
                if draft.steps.count > 1 {
                    Button(role: .destructive) {
                        draft.steps.removeAll { $0.id == entry.id }
                    } label: {
                        Image(systemName: "minus.circle")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove milestone " + entry.trimmed)
                }
            }
            if zone != nil { InsightEffortEditor(minutes: step.minutes) }
            if !entry.trimmed.isEmpty && !entry.valid && entry.minutes.map(InsightGoalDraft.effortRange.contains) != false {
                Text(entry.automatic ? "Check the release format below and use at most 180 characters." :
                    "Use one line with at most 180 characters.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if entry.automatic {
                Label(entry.usesRegistry ? "Checked via public npm" : "Checked via selected GitHub sources",
                      systemImage: "arrow.triangle.2.circlepath")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .deleteDisabled(draft.steps.count == 1)
    }
}
