import GaiaSDK
import SwiftUI

struct ActivityView: View {
    let services: any ActivityServices
    @EnvironmentObject private var session: AppSessionStore
    @EnvironmentObject private var router: AppRouter
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var model: ActivityViewModel
    @StateObject private var continuity: ActivityContinuityModel
    @State private var section: ActivitySection = .now
    @State private var filter: InsightScope?
    @State private var selected: String?
    @State private var presenting: Presentation?
    @State private var pending: String?
    @State private var reviewing: DelegationCapabilities?
    @State private var limits: PolicyDraft?

    private struct PolicyDraft: Identifiable {
        let id = UUID()
        let policy: DelegationCapabilities
    }

    private enum Presentation: String, Identifiable {
        case editor, claim
        var id: String { rawValue }
    }

    private struct Refresh: Equatable {
        let section: ActivitySection
        let signal: ActivityInvalidation
    }

    init(services: any ActivityServices, destination: AppRouter.PrivateDestination?) {
        self.services = services
        _model = StateObject(wrappedValue: ActivityViewModel(services: services))
        _pending = State(initialValue: destination?.id)
        _continuity = StateObject(wrappedValue: ActivityContinuityModel(api: services.activity))
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 800 && !typeSize.isAccessibilitySize &&
                (selected != nil || rows.contains { $0.source == "delegation" })
            HStack(spacing: 0) {
                list.frame(maxWidth: wide ? min(geometry.size.width * 0.44, 440) : .infinity)
                if wide {
                    Divider()
                    if let selected {
                        detail(selected)
                    } else {
                        ContentUnavailableView("Choose an assignment", systemImage: "list.bullet.rectangle",
                                               description: Text("Review progress, decisions and evidence."))
                    }
                }
            }
            .navigationDestination(item: Binding<String?>(
                get: { wide ? nil : selected },
                set: { if !wide { selected = $0 } }
            )) { id in
                detail(id).navigationTitle("Assignment").navigationBarTitleDisplayMode(.inline)
            }
        }
        .activityPlanning(continuity, sources: model.sources, access: model.capabilities,
                          delivery: services, onOpen: open)
        .privacySensitive()
        .navigationTitle("Activity")
        .gaiaLibraryTitleDisplayMode()
        .toolbar {
            if let access = model.capabilities, !access.permissions.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Delegate", systemImage: "plus") { presenting = .editor }
                        .accessibilityIdentifier("activity.delegate")
                        .disabled(model.issue != nil)
                }
            }
        }
        .sheet(item: $presenting) { kind in
            if let capabilities = model.capabilities {
                NavigationStack {
                    switch kind {
                    case .editor:
                        DelegationEditor(services: services, capabilities: capabilities,
                                         scope: filter ?? .personal, sources: model.sources, onOpen: open)
                    case .claim:
                        ActivityHandoffView(api: services.activity, assignment: nil, onOpen: open)
                    }
                }
            }
        }
        .onChange(of: section) {
            selected = nil
            filter = nil
            continuity.clear()
            model.clear()
        }
        .onChange(of: filter) {
            selected = nil
            if section == .now {
                continuity.clear()
            }
        }
        .onChange(of: phase) {
            if phase != .active { reviewing = nil }
            if phase == .background {
                limits = nil
                model.clear(keepingPolicy: presenting != nil)
                continuity.clear()
            }
        }
        .sheet(item: $limits) { draft in
            if model.current {
                ActivityLimitsView(policy: draft.policy) { daily, context in
                    limits = nil
                    Task { @MainActor in
                        await model.setLimits(draft.policy, daily: daily, contextAllowed: context)
                        if model.issue == nil { session.invalidateActivity() }
                    }
                }
            }
        }
        .alert("Allow new approvals?", isPresented: Binding(
            get: { reviewing != nil }, set: { if !$0 { reviewing = nil } }
        ), presenting: reviewing) { policy in
            Button("Unfreeze changes") { changePolicy(policy) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("You can approve changes again on every device. Unfreezing won’t restore earlier permissions. Review pending plans before you decide.")
        }
        .task(id: filter) {
            guard section == .now, phase == .active, model.capabilities != nil else { return }
            await continuity.load(filter ?? .personal)
        }
        .task(id: Refresh(section: section, signal: ActivityInvalidation(phase, session))) {
            guard phase == .active else { return }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            await model.load(section)
            guard !Task.isCancelled, model.capabilities != nil else { return }
            if let pending { selected = pending; self.pending = nil }
            await model.destinations()
            if section == .now && !Task.isCancelled { await continuity.load(filter ?? .personal) }
        }
    }

    private func changePolicy(_ policy: DelegationCapabilities) {
        guard phase == .active else { return }
        Task { @MainActor in
            await model.toggleFreeze(policy)
            session.invalidateActivity()
        }
    }

    private func open(_ id: String) {
        presenting = nil
        selected = id
        session.invalidateActivity()
    }

    private func detail(_ id: String) -> some View {
        DelegationDetail(services: services, id: id, sources: model.sources, onOpen: open)
            .id(id)
    }

    private var rows: [ActivityItem] {
        model.items.filter { filter == nil || filter == $0.scope }
    }

    private var list: some View {
        List {
            if phase == .active && model.current {
                Section {
                    if typeSize.isAccessibilitySize {
                        picker.pickerStyle(.menu)
                    } else {
                        picker.pickerStyle(.segmented)
                    }
                    if model.items.contains(where: { $0.scope != .personal }) || filter != nil {
                        destinationPicker
                    }
                    if let policy = model.capabilities, policy.canManagePolicy {
                        freezeControl(policy)
                    }
                    if let policy = model.capabilities, policy.metrics != nil || policy.canSetLimits {
                        Button {
                            limits = PolicyDraft(policy: policy)
                        } label: {
                            if let limit = policy.effectiveDailyLimit, let used = policy.dailyChangesUsed {
                                LabeledContent("Activity controls", value: "\(used) of \(limit) changes today")
                            } else {
                                Text("Activity controls")
                            }
                        }
                        .accessibilityIdentifier("activity.controls")
                        .disabled(model.changingPolicy || model.issue != nil)
                    }
                }
                if let issue = model.issue {
                    Section {
                        Label(issue, systemImage: "exclamationmark.circle")
                        Button("Refresh") { Task { await model.load(section) } }
                    }
                }
                if section == .now, model.capabilities != nil, model.issue == nil,
                   continuity.scope == (filter ?? .personal) {
                    ActivityBriefingSection(model: continuity, services: services, sources: model.sources,
                                            presentation: .activity(select: { filter = $0 }), onOpen: open)
                }
                if let page = model.page {
                    if !page.partial.isEmpty {
                        Label("Incomplete activity · " + page.partial.joined(separator: ", "),
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                    if rows.isEmpty && model.issue == nil && page.nextCursor == nil { empty(page) }
                    if section == .now {
                        ForEach(ActivityGroup.allCases, id: \.self) { group in
                            let matching = rows.filter { ActivityGroup($0) == group }
                            if !matching.isEmpty { Section(group.rawValue) { entries(matching) } }
                        }
                    } else {
                        entries(rows)
                    }
                    Section {
                        if page.nextCursor != nil {
                            if let notice = model.moreIssue {
                                Label(notice, systemImage: "exclamationmark.triangle").font(.footnote)
                            }
                            let more = section == .history ? "Load older activity" : "Load more"
                            Button(model.moreIssue == nil ? more : "Retry this page") {
                                Task { await model.load(section, more: true) }
                            }
                                .accessibilityIdentifier("activity.loadMore")
                                .disabled(model.loading || model.issue != nil)
                        }
                    } footer: {
                        Text("\(rows.count) shown · Last checked \(InsightClock.display(page.asOf))")
                    }
                }
                if model.loading { ProgressView("Checking activity…") }
                if model.capabilities?.context == true {
                    Section {
                        Button("Continue from another device", systemImage: "arrow.right.arrow.left") {
                            presenting = .claim
                        }
                        .accessibilityIdentifier("activity.claim")
                        .disabled(model.issue != nil)
                    } footer: {
                        Text("Enter a one-time code from another device signed in to the same account.")
                    }
                }
            }
        }
        .gaiaReadableListContent()
        .refreshable {
            await model.load(section)
            guard !Task.isCancelled, model.capabilities != nil else { return }
            await model.destinations()
            if section == .now { await continuity.load(filter ?? .personal) }
        }
    }

    private func freezeControl(_ policy: DelegationCapabilities) -> some View {
        let frozen = policy.frozen == true
        return VStack(alignment: .leading, spacing: 6) {
            Button(frozen ? "Unfreeze changes" : "Freeze changes",
                   systemImage: frozen ? "lock.open" : "lock") {
                if frozen { reviewing = policy } else { changePolicy(policy) }
            }
            .disabled(model.changingPolicy || (frozen && model.issue != nil))
            .accessibilityIdentifier("activity.freeze")
            Text(frozen
                 ? "New approvals are frozen on all devices. Monitoring and checks continue. You can still stop plans."
                 : "Block new approvals on all devices. Earlier changes aren’t undone.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var picker: some View {
        Picker("Show", selection: $section) {
            Text("Now").tag(ActivitySection.now)
            Text("Monitoring").tag(ActivitySection.monitoring)
            Text("History").tag(ActivitySection.history)
        }
    }

    private var destinationPicker: some View {
        Picker("Filter loaded work", selection: $filter) {
            Text("All destinations").tag(InsightScope?.none)
            Text("Personal").tag(InsightScope?.some(.personal))
            ForEach(distinctScopes, id: \.scope) { item in
                Text(verbatim: item.destination(model.sources)).tag(Optional(item.scope))
            }
            if let filter, filter != .personal, !distinctScopes.contains(where: { $0.scope == filter }) {
                Text(verbatim: filter.activityName(model.sources)).tag(Optional(filter))
            }
        }
    }

    private var distinctScopes: [ActivityItem] {
        var seen: Set<InsightScope> = [.personal]
        return model.items.filter { seen.insert($0.scope).inserted }
    }

    @ViewBuilder private func empty(_ page: ActivityPage) -> some View {
        if filter != nil {
            Button("Show all destinations") { filter = nil }
        } else if page.partial.isEmpty {
            Section {
                switch section {
                case .now:
                    Text("Nothing needs you right now.").font(.headline)
                    Button("View recent work") { section = .history }
                    NavigationLink("Set up a Watcher", value: GaiaTabShellView.MoreRoute.watchers())
                case .monitoring:
                    Text("No standing checks. Open Watchers to set up monitoring.")
                    NavigationLink("Open Watchers", value: GaiaTabShellView.MoreRoute.watchers())
                case .history:
                    Text("Completed and stopped work will appear here.")
                }
            }
        }
    }

    private func entries(_ items: [ActivityItem]) -> some View {
        ForEach(items) { item in
            Group {
                if item.source == "delegation" {
                    Button { selected = item.sourceId } label: {
                        row(item, action: item.needsYou ? "Review" : "Details")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("activity.assignment")
                } else if let route = sourceRoute(item) {
                    NavigationLink(value: route) { row(item) }
                } else if item.source == "run", let conversation = item.conversationId {
                    Button {
                        router.openConversation(.init(id: conversation, runId: item.sourceId, approvalRequestId: nil))
                    } label: { row(item, action: "Open run") }
                    .buttonStyle(.plain)
                } else {
                    row(item)
                }
            }
            .disabled(model.issue != nil)
        }
    }

    private func sourceRoute(_ item: ActivityItem) -> GaiaTabShellView.MoreRoute? {
        switch item.source {
        case "watcher": return .watchers(id: item.sourceId)
        case "task": return .task(item.sourceId)
        case "workflow": return .workflows(.execution(item.sourceId))
        case "goal": return .activityGoals(item.scope, item.destination(model.sources))
        default: return nil
        }
    }

    private func row(_ item: ActivityItem, action: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(verbatim: item.title).font(.headline)
            } icon: {
                Image(systemName: item.icon).foregroundStyle(.tint)
            }
            Text(verbatim: item.stateLabel + " · " + item.destination(model.sources))
                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            if !item.detail.isEmpty { Text(verbatim: item.readableDetail).foregroundStyle(.primary) }
            if let done = item.done, let total = item.total, total > 0 {
                Text("\(done) of \(total) steps complete").font(.footnote).foregroundStyle(.secondary)
            }
            if let limit = item.changeLimit, limit > 0, let used = item.changesUsed {
                Text("\(used) of \(limit) changes used").font(.footnote).foregroundStyle(.secondary)
            }
            if let date = item.nextCheckAt {
                let label = item.status == "proposed" ? "Review by " : "Next check "
                Text(label + InsightClock.display(date)).font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Updated \(InsightClock.display(item.updatedAt))").font(.footnote).foregroundStyle(.secondary)
            }
            if let action { Text(action).font(.subheadline.weight(.semibold)).foregroundStyle(.tint) }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private extension DelegationCapabilities {
    var canSetLimits: Bool {
        contextAllowed != nil && policyRevision != nil && (effectiveDailyLimit ?? -1) >= 0 && dailyChangesUsed != nil
    }
}

private struct ActivityLimitsView: View {
    let policy: DelegationCapabilities
    let save: (Int?, Bool) -> Void
    @State private var custom: Bool
    @State private var daily: Int
    @State private var context: Bool
    @Environment(\.dismiss) private var dismiss

    init(policy: DelegationCapabilities, save: @escaping (Int?, Bool) -> Void) {
        self.policy = policy
        self.save = save
        _custom = State(initialValue: policy.ownerDailyLimit != nil)
        _daily = State(initialValue: policy.effectiveDailyLimit ?? 0)
        _context = State(initialValue: policy.contextAllowed == true)
    }

    var body: some View {
        NavigationStack {
            Form {
                if policy.canSetLimits, policy.mode == "execute", let ceiling = policy.dailyChangeLimit {
                    Section {
                        LabeledContent("Used today", value: "\(policy.dailyChangesUsed ?? 0)")
                        LabeledContent("Server limit", value: "\(ceiling)")
                        Toggle("Set my own limit", isOn: $custom)
                            .accessibilityIdentifier("activity.customLimit")
                        if custom {
                            Stepper("Changes per day · \(daily)", value: $daily, in: 0...ceiling)
                        }
                    } header: {
                        Text("Daily changes")
                    } footer: {
                        Text("Applies across devices and resets at midnight UTC. Zero blocks new changes. Read-only checks continue.")
                    }
                }
                if policy.canSetLimits, policy.contextAvailable == true {
                    Section {
                        Toggle("Selected context and handoffs", isOn: $context)
                            .accessibilityIdentifier("activity.contextAllowed")
                    } footer: {
                        Text("Use references you select and one-time handoff codes for this account. Fresh chats and calls remain excluded.")
                    }
                }
                if let metrics = policy.metrics {
                    ActivityHealth(metrics: metrics)
                }
                if policy.canSetLimits {
                    Section {
                        Text("Changing these controls may require approving pending changes again.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Activity controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if policy.canSetLimits {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save(custom ? daily : nil, context) }
                            .disabled((custom ? daily : nil) == policy.ownerDailyLimit && context == policy.contextAllowed)
                            .accessibilityIdentifier("activity.saveControls")
                    }
                }
            }
        }
    }
}

private struct ActivityHealth: View {
    let metrics: DelegationMetrics

    var body: some View {
        Section {
            LabeledContent("Completed", value: "\(metrics.completed)")
            LabeledContent("Failed", value: "\(metrics.failed)")
            LabeledContent("Outcome unknown", value: "\(metrics.uncertain)")
            LabeledContent("Duplicate changes blocked", value: "\(metrics.duplicateChangesBlocked)")
        } header: {
            Text("Assignment outcomes")
        } footer: {
            if metrics.uncertain > 0 {
                Text("Check the original service before retrying a change with an unknown outcome.")
            }
        }
        Section {
            LabeledContent("Pending notifications", value: "\(metrics.pendingNotifications)")
            if metrics.pendingNotifications > 0 {
                let age = Duration.seconds(metrics.oldestPendingSeconds)
                let duration = age.formatted(.units(allowed: [.days, .hours, .minutes, .seconds],
                                                    width: .abbreviated, maximumUnitCount: 2))
                LabeledContent("Longest wait", value: duration)
            }
            LabeledContent("Retries", value: "\(metrics.retries)")
        } header: {
            Text("Notification delivery")
        } footer: {
            Text("Server activity for your account. A completed send doesn’t confirm that a device displayed the notification.")
        }
    }
}
