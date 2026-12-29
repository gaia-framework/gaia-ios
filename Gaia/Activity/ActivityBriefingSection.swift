import GaiaSDK
import SwiftUI

struct ActivityBriefingSection: View {
    enum Presentation {
        case activity(hasWork: Bool, select: (InsightScope) -> Void)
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
        if model.current, model.busy, model.state == nil, case .activity = presentation {
            ProgressView("Checking for updates…").frame(maxWidth: .infinity, minHeight: 88)
        } else if model.current && (model.state != nil || model.issue != nil) {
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
                    case .activity(let hasWork, _):
                        briefing(state, hasWork: hasWork)
                    case .preferences:
                        destination
                        ActivityPreferenceLinks(model: model, briefing: state.briefing)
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
                case .activity: Text("Since your last check").foregroundStyle(Color.primary.opacity(0.72))
                case .preferences: Text("Activity")
                case .assignment: Text("Next steps")
                }
            } footer: {
                switch presentation {
                case .activity:
                    if let value = model.state?.briefing {
                        if let since = value.since {
                            Text("Last reviewed \(InsightClock.display(since)). Pending decisions stay visible.")
                        } else if !value.items.isEmpty {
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
        if case .activity(_, let changed) = presentation, scope != model.scope {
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
                    HStack(spacing: 12) {
                        Image(systemName: model.scope.projectId == nil ? "person.crop.circle" : "folder")
                            .accessibilityHidden(true)
                        Text(verbatim: name)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(Color.gaiaAccentBlue)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Briefing for " + name)
                .accessibilityHint("Choose a project or assistant for this briefing")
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
            if let id = selected.wrappedValue, !options.contains(where: { $0.id == kind + ":" + id }) {
                Text(project ? "Selected project" : "Selected assistant").tag(Optional(id))
            }
        }
    }

    @ViewBuilder private func briefing(_ state: ActivityContinuity, hasWork: Bool) -> some View {
        let value = state.briefing
        destination
        if !value.partial.isEmpty {
            Label("Couldn’t check " + value.partial.joined(separator: ", ") + ". Refresh before marking this reviewed.",
                  systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            if model.issue == nil {
                Button("Refresh briefing") { Task { await model.load() } }
            }
        }
        // A failed refresh cannot prove that this destination is caught up.
        if value.items.isEmpty && model.issue == nil {
            if !value.partial.isEmpty {
                Text("No updates from the available sources.").foregroundStyle(.secondary)
            } else if value.plan == nil && value.recommendations?.isEmpty != false {
                if hasWork {
                    Text("No new updates in this briefing.").foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.gaiaAccentMint)
                            .accessibilityHidden(true)
                        Text("You’re caught up.").font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
            }
        } else if !value.items.isEmpty {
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
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("Review draft", systemImage: "doc.text.magnifyingglass")
                            .font(.subheadline.weight(.medium)).foregroundStyle(.tint)
                        Spacer()
                        Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    Text(verbatim: plan.title).font(.headline)
                    if value.learning, value.contextualAdvice == true {
                        Text("Check past outcomes while reviewing this draft.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("activity.reviewDraft")
        }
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

struct ActivityPlanningLinks: View {
    @ObservedObject var model: ActivityContinuityModel
    let briefing: ActivityBriefing

    var body: some View {
        Section {
            GaiaDisclosureButton("Plan next steps", icon: "list.number") { model.page = .plan }
                .accessibilityIdentifier("activity.plan")
            GaiaDisclosureButton("Ongoing objectives", icon: "target",
                         count: briefing.goals.filter { $0.status == "active" }.count) { model.page = .objectives }
                .accessibilityIdentifier("activity.objectives")
            GaiaDisclosureButton("Routines & outcomes", icon: "repeat", count: briefing.routines.count) { model.page = .routines }
                .accessibilityIdentifier("activity.routines")
        } header: {
            Text("Planning").foregroundStyle(Color.primary.opacity(0.72))
        }
        .disabled(model.busy)
        Section {
            ActivityPreferenceLinks(model: model, briefing: briefing)
        } header: {
            Text("Preferences").foregroundStyle(Color.primary.opacity(0.72))
        }
        .disabled(model.busy)
    }
}

private struct ActivityPreferenceLinks: View {
    @ObservedObject var model: ActivityContinuityModel
    let briefing: ActivityBriefing

    var body: some View {
        if briefing.planning != nil {
            GaiaDisclosureButton("Planning controls", icon: "slider.horizontal.3") { model.page = .controls }
                .accessibilityIdentifier("activity.planning.controls")
        }
        GaiaDisclosureButton("Assignment alerts & learning", icon: "bell.badge") { model.page = .settings }
            .accessibilityIdentifier("activity.alerts")
    }
}

extension View {
    /// Keep presentation on the list owner. A recycled row must not dismiss a draft.
    @MainActor
    func activityPlanning(_ model: ActivityContinuityModel, sources: [InsightSource],
                          access: DelegationCapabilities? = nil, source: Delegation? = nil,
                          delivery: (any ActivityServices)? = nil, onOpen: @escaping (String) -> Void = { _ in /* No observer is required. */ }) -> some View {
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
