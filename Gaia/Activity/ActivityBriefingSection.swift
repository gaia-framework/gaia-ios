import GaiaSDK
import SwiftUI

struct ActivityBriefingSection: View {
    enum Presentation {
        case activity(select: (InsightScope) -> Void)
        case preferences
        case assignment(Delegation)
    }

    @ObservedObject var model: ActivityContinuityModel
    let services: any ActivityServices
    let sources: [InsightSource]
    let presentation: Presentation
    let onOpen: (String) -> Void

    @EnvironmentObject private var router: AppRouter

    var body: some View {
        if model.current && (model.state != nil || model.issue != nil) {
            Section {
                if let issue = model.issue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                    Button("Refresh briefing") { Task { await model.load() } }
                    if model.scope != .personal {
                        switch presentation {
                        case .assignment: EmptyView()
                        case .activity, .preferences: Button("Show Personal") { select(.personal) }
                        }
                    }
                }
                if let state = model.state {
                    switch presentation {
                    case .activity:
                        briefing(state)
                    case .preferences:
                        destination
                        settingsButtons(state.briefing)
                    case .assignment(let source):
                        Button("Replan", systemImage: "arrow.triangle.branch") { model.page = .replan }
                            .accessibilityIdentifier("activity.planAgain")
                        if source.canSaveRoutine {
                            Button("Save as a routine", systemImage: "bookmark") { model.page = .saveRoutine }
                                .accessibilityIdentifier("activity.saveRoutine")
                        }
                    }
                }
            } header: {
                switch presentation {
                case .activity: Text("Since your last check")
                case .preferences: Text("Activity")
                case .assignment: Text("Next steps")
                }
            } footer: {
                switch presentation {
                case .activity:
                    if let value = model.state?.briefing {
                        if let since = value.since {
                            Text("Last reviewed \(InsightClock.display(since)). Pending decisions stay visible.")
                        } else {
                            Text("Marking a check updates this destination on all devices. Pending decisions stay visible.")
                        }
                    }
                case .preferences:
                    Text("Assignment preferences are saved separately for each destination.")
                case .assignment:
                    Text("Review a new draft without repeating previous changes or carrying over approvals.")
                }
            }
            .disabled(model.busy)
        }
    }

    private func select(_ scope: InsightScope) {
        if case .activity(let changed) = presentation, scope != model.scope {
            changed(scope)
        } else {
            Task { await model.load(scope) }
        }
    }

    private var destination: some View {
        let name = model.scope.activityName(sources)
        let available = sources.filter { ["project", "assistant"].contains($0.kind) }
        return Group {
            if !available.isEmpty || model.scope != .personal {
                Menu {
                    Button("Personal") { select(.personal) }
                    scopePicker("project", options: available.filter { $0.kind == "project" })
                    scopePicker("assistant", options: available.filter { $0.kind == "assistant" })
                } label: {
                    HStack {
                        Label(name, systemImage: "person.crop.circle")
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Briefing for " + name)
                .accessibilityIdentifier("activity.briefing.destination")
            } else {
                Label(name, systemImage: "person.crop.circle").foregroundStyle(.secondary)
            }
        }
    }

    private func scopePicker(_ kind: String, options: [InsightSource]) -> some View {
        let project = kind == "project"
        let selected = Binding<String?>(
            get: { project ? model.scope.projectId : model.scope.assistantId },
            set: { id in
                let scope = project ? InsightScope(projectId: id, assistantId: model.scope.assistantId)
                    : InsightScope(projectId: model.scope.projectId, assistantId: id)
                select(scope)
            })
        return Picker(kind.capitalized, selection: selected) {
            Text(project ? "No project" : "GAIA").tag(String?.none)
            ForEach(options) { option in
                Text(verbatim: option.label).tag(Optional(String(option.id.dropFirst(kind.count + 1))))
            }
        }
    }

    @ViewBuilder private func briefing(_ state: ActivityContinuity) -> some View {
        let value = state.briefing
        destination
        if !value.partial.isEmpty {
            Label("Couldn’t check " + value.partial.joined(separator: ", ") + ". Refresh before marking this reviewed.",
                  systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            Button("Refresh briefing") { Task { await model.load() } }
        }
        if value.items.isEmpty {
            Text(value.partial.isEmpty ? "You’re caught up." : "No updates from the available sources.")
                .foregroundStyle(.secondary)
        } else {
            ForEach(value.items) { item in briefingItem(item, scope: state.scope) }
            if value.total > value.items.count {
                Text("Showing the top \(value.items.count) of \(value.total) updates. Check Activity and Insights for the rest.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if value.partial.isEmpty {
                Button(value.total > value.items.count ? "Mark all \(value.total) updates reviewed" : "Mark reviewed",
                       systemImage: "checkmark.circle") {
                    Task { await model.save(.seen, on: state) }
                }
                .disabled(!model.canEdit)
                .accessibilityIdentifier("activity.briefing.seen")
            }
        }
        if value.planning != nil, let recommendations = value.recommendations, !recommendations.isEmpty {
            DisclosureGroup("Plans to review (\(recommendations.count))") {
                ForEach(recommendations) { item in
                    Button { onOpen(item.assignmentId) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: item.title).font(.headline)
                            Text(verbatim: item.reason).font(.subheadline).foregroundStyle(.secondary)
                            Label("Review assignment", systemImage: "arrow.triangle.branch")
                                .foregroundStyle(.tint)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("activity.recommendation.review")
                }
            }
        }
        if let plan = value.plan {
            Button { model.page = .preview } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Review draft", systemImage: "doc.text.magnifyingglass")
                    Text(verbatim: plan.title).font(.subheadline).foregroundStyle(.secondary)
                    if value.learning, value.contextualAdvice == true {
                        Text("Check past outcomes while reviewing this draft.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityIdentifier("activity.reviewDraft")
        }
        Button("Plan next steps", systemImage: "list.number") { model.page = .plan }
            .accessibilityIdentifier("activity.plan")
        Button { model.page = .objectives } label: {
            LabeledContent("Ongoing objectives", value: String(value.goals.filter { $0.status == "active" }.count))
        }
        .accessibilityIdentifier("activity.objectives")
        Button { model.page = .routines } label: {
            LabeledContent("Routines & outcomes", value: String(value.routines.count))
        }
        .accessibilityIdentifier("activity.routines")
        settingsButtons(value)
    }

    @ViewBuilder private func settingsButtons(_ value: ActivityBriefing) -> some View {
        if value.planning != nil {
            Button("Planning controls", systemImage: "slider.horizontal.3") { model.page = .controls }
                .accessibilityIdentifier("activity.planning.controls")
        }
        Button("Assignment alerts & learning", systemImage: "bell.badge") { model.page = .settings }
            .accessibilityIdentifier("activity.alerts")
    }

    @ViewBuilder private func briefingItem(_ item: ActivityBriefing.Item, scope: InsightScope) -> some View {
        switch item.source {
        case "delegation":
            Button { onOpen(item.sourceId) } label: { summary(item) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("activity.briefing.assignment")
        case "run":
            if let conversation = item.conversationId {
                Button {
                    router.openConversation(.init(id: conversation, runId: item.sourceId, approvalRequestId: nil))
                } label: { summary(item) }
                .buttonStyle(.plain)
            } else { summary(item) }
        case "insight":
            if let services = services as? ServiceBundle, let destination = AppRouter.InsightDestination(item.sourceId) {
                NavigationLink { InsightsView(services: services, destination: destination, scope: scope) } label: { summary(item) }
            } else { summary(item) }
        default:
            if let route = route(item, scope: scope) {
                NavigationLink(value: route) { summary(item) }
            } else { summary(item) }
        }
    }

    private func route(_ item: ActivityBriefing.Item, scope: InsightScope) -> GaiaTabShellView.MoreRoute? {
        switch item.source {
        case "watcher": return .watchers(id: item.sourceId)
        case "task": return .task(item.sourceId)
        case "workflow": return .workflows(.execution(item.sourceId))
        case "goal": return .activityGoals(scope, scope.activityName(sources))
        default: return nil
        }
    }

    private func summary(_ item: ActivityBriefing.Item) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Label(item.reason, systemImage: item.needsYou ? "hand.raised" : "clock")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.tint)
                Spacer(minLength: 4)
                if item.source == "delegation" || (item.source == "run" && item.conversationId != nil) {
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            Text(verbatim: item.title).font(.headline)
            if !item.detail.isEmpty {
                let detail = item.source == "goal" && item.detail == item.status
                    ? ActivityItem.displayStatus(item.status) : item.detail
                Text(verbatim: detail).font(.subheadline)
            }
            Text(InsightClock.display(item.updatedAt)).font(.footnote).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Keep presentation on the list owner. A recycled row must not dismiss a draft.
    @MainActor
    func activityPlanning(_ model: ActivityContinuityModel, sources: [InsightSource],
                          access: DelegationCapabilities? = nil, source: Delegation? = nil,
                          delivery: (any ActivityServices)? = nil, onOpen: @escaping (String) -> Void = { _ in }) -> some View {
        sheet(item: Binding(get: { model.page }, set: { model.page = $0 })) { page in
            if let state = model.state, model.current {
                ActivityPlanningSheet(model: model, initial: state, start: page,
                                      destination: state.scope.activityName(sources), access: access,
                                      assignment: source, delivery: delivery) { id in
                    model.page = nil
                    onOpen(id)
                }
                .id(state.scope)
            }
        }
    }
}
