import GaiaSDK
import SwiftUI

/// External checks can finish without an owner edit or a revision change.
struct InsightPlanningInputs: Equatable {
    let revision: Int
    private let progress: [String: [Bool]]

    init(revision: Int, goals: [InsightGoal]) {
        self.revision = revision
        progress = Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0.steps.map(\.done)) })
    }
}

struct InsightPlanningButton: View {
    @ObservedObject var model: InsightContinuityModel
    let api: InsightsClient
    let page: InsightContinuity
    let goal: InsightGoal?
    let open: (String) -> Void
    @State private var request: InsightPlanningInputs?
    @Environment(\.scenePhase) private var phase

    private var inputs: InsightPlanningInputs? {
        guard let current = model.page, current.contextualPlanning == true else { return nil }
        return .init(revision: current.revision, goals: current.goals)
    }

    var body: some View {
        Button(goal == nil ? "What can I get done?" : "Explore a change",
               systemImage: goal == nil ? "clock" : "arrow.triangle.branch") {
            request = inputs
        }
        .accessibilityIdentifier(goal == nil ? "insights.next" : "insights.compare")
        .sheet(isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } })) {
            if let submitted = request, phase == .active, model.isCurrent, page.scope == model.scope,
               page.revision == submitted.revision, inputs == submitted {
                InsightPlanningSheet(api: api, page: page, initialGoal: goal, zone: model.planningZone) { id in
                    request = nil
                    open(id)
                }
            }
        }
        .onChange(of: inputs) { request = nil }
        .onChange(of: phase) { if phase != .active { request = nil } }
    }
}

/// Every result belongs to an explicitly submitted set of inputs. A new input cancels
/// the previous task. Comparing a schedule never calls a save or action-preview API.
struct InsightPlanningSheet: View {
    let api: InsightsClient
    let page: InsightContinuity
    let initialGoal: InsightGoal?
    let zone: TimeZone?
    let open: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var form = FormValues()
    @State private var request: UUID?
    @State private var result: Result?
    @FocusState private var enteringDuration: Bool

    private enum Result {
        case next(InsightNextAction)
        case comparison(InsightComparison)
        case problem(String)
    }

    private enum Change: String {
        case target = "Change the target"
        case delay = "Start later"
        case busy = "Block out time"
        case effort = "Adjust effort"
        case dependency = "Change dependency timing"
        case prioritize = "Change priority"
    }

    private struct FormValues: Equatable {
        var change: Change = .target
        var start = Date().addingTimeInterval(3600)
        var end = Date().addingTimeInterval(7200)
        var preset: Int? = 15
        var duration = ""
        var useEndTime = false
        var goal: String?
        var step: Int?
        var other: String?

        var minutes: Int? {
            if let preset { return preset }
            guard let count = Int(duration), (1...1440).contains(count) else { return nil }
            return count
        }

        var scenario: InsightScenario? {
            switch change {
            case .target: return .target(start)
            case .delay: return .delayStart(start)
            case .busy: return start < end ? .busy(start: start, end: end) : nil
            case .effort:
                guard let minutes, let step else { return nil }
                return .effort(step: step, minutes: minutes)
            case .dependency: return .dependency(availableAt: start)
            case .prioritize: return other.map { .prioritize(beforeGoalId: $0) }
            }
        }

        var availability: InsightAvailability? { useEndTime ? .until(start) : minutes.map(InsightAvailability.minutes) }
    }

    private var otherGoals: [InsightGoal] {
        page.goals.filter { $0.id != initialGoal?.id && $0.isPlannable }
    }

    private func changes(for goal: InsightGoal) -> [Change] {
        var options: [Change] = [.target, .delay, .busy, .effort]
        if goal.canCompareDependencyTiming { options.append(.dependency) }
        if !otherGoals.isEmpty { options.append(.prioritize) }
        return options
    }

    private var valid: Bool {
        if initialGoal != nil { return form.scenario?.timingIsValid(at: Date()) == true }
        if form.useEndTime { return InsightAvailability.endTimes(from: Date()).contains(form.start) }
        return form.availability != nil
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                planningForm
                    .onChange(of: result != nil) {
                        if result != nil { scroll.scrollTo("planning.result", anchor: .top) }
                    }
            }
            .gaiaReadableListContent()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(initialGoal == nil ? "What can I get done?" : "Explore a change")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                if enteringDuration {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Hide keyboard", systemImage: "keyboard.chevron.compact.down") { enteringDuration = false }
                    }
                }
            }
        }
        .privacySensitive()
        .onChange(of: form) { clear() }
        .onChange(of: phase) { if phase != .active { clear() } }
        .task(id: request) {
            guard let token = request else { return }
            let submitted = form
            defer { if token == request { request = nil } }
            let response: Result
            do {
                if let goal = initialGoal, let scenario = submitted.scenario {
                    response = .comparison(try await api.compare(scenario, goalId: goal.id, on: page))
                } else if initialGoal == nil, let availability = submitted.availability {
                    response = .next(try await api.nextAction(on: page, availability: availability, goalId: submitted.goal))
                } else { return }
            } catch {
                switch (error as? NetworkError)?.insightStatusCode {
                case 409: response = .problem("The schedule changed. Close this sheet and refresh your goals.")
                case 400, 422:
                    response = .problem(initialGoal == nil
                        ? "Choose a duration or a finish time within the next 24 hours."
                        : "Check the timing and any dependencies, then try another change.")
                default: response = .problem("Couldn’t verify this plan. Check access and try again.")
                }
            }
            guard token == request, form == submitted, phase == .active, !Task.isCancelled else { return }
            result = response
            AccessibilityNotification.Announcement(announcement(for: response)).post()
        }
    }

    private func announcement(for response: Result) -> String {
        switch response {
        case .problem(let message): message
        case .comparison(let value): value.assumption + " Review the estimated impact below."
        case .next(let answer): answer.recommendation?.title ?? windowMessage(answer.status)
        }
    }

    private var planningForm: some View {
        Form {
            if let goal = initialGoal {
                Section {
                    Text(verbatim: goal.title).font(.headline)
                    Label("This is a comparison only. Your goal, calendar and assignments stay unchanged.",
                          systemImage: "info.circle").font(.subheadline)
                }
                Section {
                    scenarioFields(goal)
                } header: {
                    Text("What if…")
                } footer: {
                    if form.change != .prioritize && form.change != .effort {
                        Text("Choose dates within the next six weeks.")
                    }
                }
            } else {
                Section("How much time do you have?") {
                    let goals = page.goals.filter { $0.isPlannable }
                    if !goals.isEmpty {
                        Picker("Goal", selection: $form.goal) {
                            Text("Any available work").tag(String?.none)
                            ForEach(goals) { goal in Text(verbatim: goal.title).tag(Optional(goal.id)) }
                        }
                        .accessibilityIdentifier("insights.planning.goal")
                    }
                    Picker("Availability", selection: $form.useEndTime) {
                        Text("Duration").tag(false)
                        Text("Until a time").tag(true)
                    }
                    .accessibilityIdentifier("insights.planning.availability")
                    if form.useEndTime {
                        DatePicker("Free until", selection: $form.start, in: InsightAvailability.endTimes(from: Date()))
                            .environment(\.timeZone, zone ?? .current)
                        Text("Choose a time within the next 24 hours.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else { minutesField }
                }
            }
            Section {
                if request != nil {
                    ProgressView("Checking the current schedule…")
                } else {
                    Button(initialGoal == nil ? "Find a next step" : "Compare forecasts") {
                        enteringDuration = false
                        result = nil
                        request = UUID()
                    }
                    .disabled(!valid)
                    .accessibilityIdentifier("insights.planning.evaluate")
                }
            } footer: {
                let name = (zone ?? .current).identifier
                Text("Times in \(name == "GMT" ? "UTC" : name). Estimates can change as new information arrives.")
            }
            if phase == .active {
                switch result {
                case .next(let answer): recommendation(answer)
                case .comparison(let answer): comparison(answer)
                case .problem(let text):
                    Label(text, systemImage: "exclamationmark.triangle").id("planning.result")
                case nil: EmptyView()
                }
            }
        }
    }

    private func clear() {
        result = nil
        request = nil
    }

    @ViewBuilder private var minutesField: some View {
        Picker("Duration", selection: $form.preset) {
            ForEach([15, 30, 60], id: \.self) { value in
                Text(InsightEffortEditor.duration(value)).tag(Optional(value))
            }
            Text("Custom").tag(Int?.none)
        }
        .onChange(of: form.preset) { enteringDuration = form.preset == nil }
        if form.preset == nil {
            LabeledContent("Minutes") {
                TextField("1–1,440", text: $form.duration)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.numberPad)
                    .focused($enteringDuration)
                    .accessibilityLabel("Minutes")
                    .accessibilityIdentifier("insights.planning.minutes")
            }
        }
        if form.minutes == nil { Text("Enter 1 to 1,440 minutes.").font(.footnote).foregroundStyle(.secondary) }
    }

    private func datePicker(_ title: String, _ selection: Binding<Date>) -> some View {
        DatePicker(title, selection: selection, in: InsightScenario.dates(from: Date()))
            .environment(\.timeZone, zone ?? .current)
    }

    @ViewBuilder private func scenarioFields(_ goal: InsightGoal) -> some View {
        Picker("Change", selection: $form.change) {
            ForEach(changes(for: goal), id: \.self) { change in
                Text(change.rawValue).tag(change)
            }
        }
        .accessibilityIdentifier("insights.planning.change")
        switch form.change {
        case .target: datePicker("New target", $form.start)
        case .delay: datePicker("Start at", $form.start)
        case .busy:
            datePicker("From", $form.start)
            datePicker("To", $form.end)
            if form.start >= form.end { Text("Choose an end after the start.") }
        case .effort:
            Picker("Milestone", selection: $form.step) {
                Text("Choose a milestone").tag(Int?.none)
                ForEach(Array(goal.steps.enumerated()), id: \.offset) { index, step in
                    if !step.done { Text(verbatim: step.label).tag(Optional(index + 1)) }
                }
            }
            minutesField
        case .dependency: datePicker("Available at", $form.start)
        case .prioritize:
            Picker("Work on this before", selection: $form.other) {
                Text("Choose a goal").tag(String?.none)
                ForEach(otherGoals) { goal in Text(verbatim: goal.title).tag(Optional(goal.id)) }
            }
            .accessibilityIdentifier("insights.planning.other")
        }
    }

    @ViewBuilder private func recommendation(_ answer: InsightNextAction) -> some View {
        Section("Current window") {
            LabeledContent("Uninterrupted time", value: "\(answer.availableMinutes) min")
                .id("planning.result")
            if let choice = answer.recommendation {
                Text(verbatim: choice.title).font(.headline).accessibilityIdentifier("insights.planning.choice")
                if let step = choice.step, step != choice.title { Text(verbatim: step) }
                LabeledContent("Estimated effort", value: InsightEffortEditor.duration(choice.estimatedMinutes))
                Text(verbatim: choice.reason)
                if let id = choice.itemId {
                    Button("Review update", systemImage: "doc.text.magnifyingglass") { open(id) }
                        .accessibilityHint("Opens the source update in Insights")
                }
                DisclosureGroup("How this was estimated") {
                    switch choice.estimateSource {
                    case .owner: Text("Based on the effort you entered.")
                    case .history: Text("Based on previous effort reports.")
                    case .default: Text("Based on the configured preparation time.")
                    }
                    if let id = choice.goalId, let goal = page.goals.first(where: { $0.id == id }) {
                        Text(verbatim: goal.title).font(.headline)
                        ForEach(Array(goal.steps.enumerated()), id: \.offset) { _, step in
                            Label(step.label, systemImage: step.done ? "checkmark.circle" : "circle")
                        }
                    }
                }
            } else {
                Text(windowMessage(answer.status))
            }
        }
        notes(answer.limitations, at: answer.asOf)
    }

    private func windowMessage(_ status: InsightNextAction.Status) -> String {
        status == .noFit
            ? "No estimated step fits this window. Try more time or another goal."
            : "There isn’t enough information to recommend a step confidently."
    }

    @ViewBuilder private func comparison(_ result: InsightComparison) -> some View {
        Section("Assumption") {
            Text(verbatim: result.assumption)
                .id("planning.result")
                .accessibilityIdentifier("insights.planning.assumption")
        }
        Section("Estimated impact") {
            forecast("Current plan", result.current)
            forecast("What if", result.proposed)
        }
        if !result.affected.isEmpty {
            Section("Other affected goals") {
                ForEach(result.affected, id: \.goalId) { effect in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: effect.title).font(.headline)
                        impact("Current", effect.before)
                        impact("What if", effect.after)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        notes(result.limitations, at: result.asOf)
        Section { Button("Try another change") { clear() } }
    }

    private func impact(_ label: String, _ description: String) -> some View {
        LabeledContent(label) {
            if let status = InsightOutlook.Status(rawValue: description) {
                InsightOutlookStatus(status: status)
            } else {
                Text(verbatim: description)
            }
        }
    }

    @ViewBuilder private func forecast(_ title: String, _ value: InsightOutlook?) -> some View {
        if let value {
            NavigationLink {
                List {
                    InsightOutlookView(outlook: value, links: page.situations.first { $0.id == initialGoal?.id }?.links ?? [],
                                       zone: zone, open: open)
                }
                .gaiaReadableListContent()
                .navigationTitle(title)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.headline)
                    InsightOutlookStatus(status: value.status)
                    if let summary = InsightOutlookView.detailSummary(value.summary, startBy: zone == nil ? nil : value.startBy) {
                        Text(verbatim: summary).font(.subheadline)
                    }
                    if let zone, let start = value.startBy.flatMap(InsightClock.date) {
                        Text("Start by \(InsightClock.display(start, in: zone))").font(.footnote)
                    }
                }
                .padding(.vertical, 4)
            }
            .accessibilityHint("Review the milestone schedule, assumptions and evidence.")
        } else {
            LabeledContent(title, value: "Forecast unavailable")
        }
    }

    private func notes(_ limitations: [String], at timestamp: String) -> some View {
        Section {
            ForEach(Array(limitations.enumerated()), id: \.offset) { _, text in
                Label(text, systemImage: "info.circle").font(.subheadline)
            }
        } footer: {
            if let date = InsightClock.date(timestamp) {
                Text("Checked \(InsightClock.zoned(date, in: zone ?? .current))")
            }
        }
    }
}
