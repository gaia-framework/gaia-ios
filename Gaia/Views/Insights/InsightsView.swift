import GaiaSDK
import SwiftUI

struct InsightsView: View {
    @EnvironmentObject private var session: AppSessionStore
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var model: InsightsViewModel
    @State private var selected: String?
    @State private var pending: String?
    @State private var configuring = false
    @State private var continuity = false
    @State private var review: InsightReviewKind?
    private let services: ServiceBundle

    init(services: ServiceBundle, destination: AppRouter.InsightDestination? = nil, scope: InsightScope = .personal) {
        self.services = services
        _pending = State(initialValue: destination?.id)
        let resolved = destination?.projectID.map { InsightScope(projectId: $0) } ?? scope
        _model = StateObject(wrappedValue: .init(services: services, scope: resolved,
                                                 briefing: destination != nil && destination?.id == nil))
    }

    var body: some View {
        InsightListPane(services: services, scope: model.query.scope, selected: $selected,
                        hasRows: !model.items.isEmpty) {
            inbox
        }
        .privacySensitive()
        .navigationTitle("Insights")
        .navigationDestination(isPresented: $configuring) { InsightPreferencesView(services: services, scope: model.query.scope) }
        .navigationDestination(isPresented: $continuity) {
            InsightContinuityView(services: services, scope: model.query.scope, destination: model.destinationName)
        }
        .navigationDestination(item: $review) { kind in
            InsightReviewView(services: services, kind: kind, scope: model.query.scope, destination: model.destinationName)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Check now", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                        .disabled(!model.canRefresh)
                    Button("Review past commitments", systemImage: "clock.arrow.circlepath") {
                        Task { await model.previewHistory() }
                    }
                    .disabled(!model.canReviewHistory)
                    Button("Proactive Intelligence", systemImage: "gearshape") { configuring = true }
                } label: { Label("Insight options", systemImage: "ellipsis.circle") }
                .accessibilityIdentifier("insights.options")
            }
        }
        .onChange(of: model.query) { selected = nil; pending = nil }
        .sheet(item: $model.historyPreview) { preview in
            InsightHistoryReview(preview: preview, model: model)
        }
        .onChange(of: phase) { if phase != .active { model.clear() } }
        .onChange(of: session.insightsRefreshID) { model.invalidate() }
        .task(id: model.preferences?.revision) {
            if phase == .active { await model.loadScopes() }
        }
        .task(id: Refresh(query: model.query, phase: phase, invalidation: session.insightsRefreshID)) {
            guard phase == .active else { return }
            await model.load()
            guard !Task.isCancelled else { return }
            if let pending {
                self.pending = nil
                if model.mayOpenDetail { selected = pending }
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                if !model.loading && model.status?.available == true { await model.load() }
            }
        }
    }

    private struct Refresh: Equatable {
        let query: InsightsViewModel.Query
        let phase: ScenePhase
        let invalidation: UUID
    }

    private var inbox: some View {
        List {
            if phase == .active, model.isCurrent {
                if model.preferences?.enabled == false && model.status?.available == true {
                    introduction
                    if model.status?.reviewEnabled == true {
                        reviewLink(.quiet, icon: "bell.slash")
                    }
                } else if model.status != nil || model.error != nil {
                    controls
                }
                if model.reviewingHistory { ProgressView("Checking past commitments…") }
                if let error = model.error {
                    Section {
                        Text(error)
                        Button("Try again") { Task { await model.load() } }
                    }
                } else if model.status?.available == false || model.status?.shadow == true {
                    if model.status?.shadow == true {
                        Section {
                            Label("Preview only", systemImage: "eye.slash")
                            Text(model.status?.serverShadow == false
                                 ? "GAIA checks your selected sources privately. Turn off Preview only in Sources and delivery to see your inbox, use actions and receive eligible alerts."
                                 : "Your server is evaluating Insights privately. The inbox, actions and alerts are unavailable.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Insights is unavailable on this server.")
                    }
                } else if let prefs = model.preferences {
                    if prefs.enabled { policy(prefs) }
                    if model.mayOpenDetail {
                        Section { rows }
                    }
                } else if model.loading {
                    ProgressView("Checking insights…")
                }
            }
        }
        .gaiaReadableListContent()
        .refreshable {
            await model.load()
            await model.loadScopes()
        }
    }

    private var introduction: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Label("A private inbox for updates", systemImage: "lightbulb")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Text("Keep track of commitments, upcoming deadlines and changes to your projects. GAIA checks only the sources you choose.")
                    .font(.subheadline)
                Label("GAIA excludes Fresh chats and Fresh calls.", systemImage: "lock")
                Label("Alerts and voice offers are optional.", systemImage: "bell")
                Label("You decide when to start a chat.", systemImage: "bubble.left")
            }
            .font(.subheadline)
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
            Button { configuring = true } label: {
                Label("Set up Insights", systemImage: "slider.horizontal.3")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("insights.controls")
            .accessibilityHint("Choose sources and delivery before saving")
        } footer: {
            Text("Insights is off. Opening setup changes nothing until you save.")
        }
    }

    @ViewBuilder private var controls: some View {
        Section {
            DisclosureGroup {
                scopePickers
                Text("Switching inboxes doesn’t grant access. Choose projects and assistants in Sources and delivery.")
                    .font(.footnote).foregroundStyle(.secondary)
            } label: {
                Group {
                    if typeSize.isAccessibilitySize {
                        Text(model.destinationName).font(.subheadline)
                    } else {
                        Label(model.destinationName, systemImage: "person.crop.circle")
                    }
                }
                .foregroundStyle(.primary)
                .accessibilityHint("Switch the project or assistant shown here")
            }
            .accessibilityIdentifier("insights.scope")
            destinationRow("Sources and delivery", icon: "slider.horizontal.3") { configuring = true }
                .accessibilityIdentifier("insights.controls")
            if model.mayOpenGoals {
                destinationRow("Goals, situations & learning", icon: "target") { continuity = true }
                    .accessibilityIdentifier("insights.continuity")
                    .accessibilityHint("Review progress, linked evidence, plans and feedback preferences")
            }
            if model.status?.reviewEnabled == true {
                if model.mayOpenDetail {
                    reviewLink(.catchUp, icon: "clock.arrow.circlepath")
                }
                reviewLink(.quiet, icon: "bell.slash")
            }
        } header: {
            Text("Private inbox")
        } footer: {
            Text(model.query.scope == .personal
                 ? "You decide when to start a chat. Alerts, briefings and voice offers are optional."
                 : "Details stay in this inbox. Project alerts are optional and hide details. Assistant updates stay here.")
        }
        if model.mayOpenDetail {
            if typeSize.isAccessibilitySize {
                tabPicker.pickerStyle(.menu)
            } else {
                tabPicker.pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
        }
    }

    private func reviewLink(_ kind: InsightReviewKind, icon: String) -> some View {
        destinationRow(kind.title, icon: icon) { review = kind }
            .accessibilityIdentifier(kind == .quiet ? "insights.quiet" : "insights.catchUp")
    }

    private func destinationRow(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Label {
                    Text(title).foregroundStyle(.primary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    if !typeSize.isAccessibilitySize {
                        Image(systemName: icon).foregroundStyle(.tint).accessibilityHidden(true)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 5, leading: 20, bottom: 5, trailing: 20))
    }

    @ViewBuilder private var scopePickers: some View {
        Picker("Project", selection: $model.query.scope.projectSelection) {
            Text("Personal").tag(String?.none)
            ForEach(model.projects) { Text($0.name).tag(Optional($0.id)) }
            if let id = model.query.scope.projectId, !model.projects.contains(where: { $0.id == id }) {
                Text("Selected project").tag(Optional(id))
            }
        }
        Picker("Assistant", selection: $model.query.scope.assistantSelection) {
            Text("GAIA").tag(String?.none)
            ForEach(model.assistants) { Text($0.name).tag(Optional($0.id)) }
            if let id = model.query.scope.assistantId, !model.assistants.contains(where: { $0.id == id }) {
                Text("Selected assistant").tag(Optional(id))
            }
        }
        if model.catalogUnavailable {
            Text("Some destinations couldn’t load. Pull down to retry.").font(.footnote)
        }
    }

    private var tabPicker: some View {
        Picker("View", selection: $model.query.tab) {
            Text("Inbox").tag(InsightsClient.List.inbox)
            Text("Briefing").tag(InsightsClient.List.briefing)
            Text("History").tag(InsightsClient.List.history)
        }
    }

    @ViewBuilder private func policy(_ prefs: InsightPreferences) -> some View {
        if prefs.sources.isEmpty || prefs.paused || !model.scopeGranted || prefs.categories.isEmpty {
            Section {
                Text(prefs.paused ? "Checks and alerts are paused. Your choices are saved." :
                        !model.scopeGranted ? "This project or assistant doesn’t have Insights access." :
                        prefs.sources.isEmpty && model.mayOpenGoals ? "You can plan personal goals now. Choose sources to receive updates." :
                        prefs.categories.isEmpty ? "Select at least one topic for updates to appear." :
                        "Choose sources for GAIA to check.")
                Button(prefs.paused ? "Review pause settings" : "Manage access") { configuring = true }
            }
        } else if model.status?.running == false {
            Label("Checks are delayed. Review verification times before acting.", systemImage: "clock")
        }
        if let notice = model.notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var rows: some View {
        if model.items.isEmpty {
            if model.loading {
                ProgressView("Loading…")
            } else {
                emptyState.accessibilityIdentifier("insights.empty")
            }
        } else {
            ForEach(model.items) { item in
                InsightRow(item: item, selected: $selected)
            }
        }
        if model.next != nil {
            Button("Load more") { Task { await model.load(more: true) } }.disabled(model.loading)
        }
    }

    @ViewBuilder private var emptyState: some View {
        switch model.query.tab {
        case .inbox:
            ContentUnavailableView("No updates yet", systemImage: "tray",
                                   description: Text("Review your sources or pull down to refresh \(model.destinationName)."))
        case .briefing:
            ContentUnavailableView("No briefing yet", systemImage: "newspaper",
                                   description: Text("Highlights from \(model.destinationName) appear here when available."))
        case .history:
            ContentUnavailableView("No past updates", systemImage: "clock.arrow.circlepath",
                                   description: Text("Review previous updates for \(model.destinationName) here."))
        }
    }
}

/// Keeps navigation and selection consistent across the inbox and the catch-up list.
struct InsightListPane<Content: View>: View {
    let services: ServiceBundle
    let scope: InsightScope
    @Binding var selected: String?
    let hasRows: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { bounds in
            // An empty list has nothing to select. Keep an existing deep-linked detail open.
            let wide = bounds.size.width >= 780 && !typeSize.isAccessibilitySize && (hasRows || selected != nil)
            HStack(spacing: 0) {
                content().frame(maxWidth: wide ? min(bounds.size.width * 0.44, 440) : .infinity)
                if wide {
                    Divider()
                    if let selected {
                        detail(selected)
                    } else {
                        ContentUnavailableView("Choose an insight", systemImage: "lightbulb",
                                               description: Text("Review its evidence and decide what to do."))
                    }
                }
            }
            .navigationDestination(item: Binding<String?>(
                get: { wide ? nil : selected },
                set: { if !wide { selected = $0 } }
            )) { id in
                detail(id).navigationTitle("Insight").navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    private func detail(_ id: String) -> some View {
        InsightDetailView(services: services, id: id, scope: scope).id(id)
    }
}

struct InsightRow: View {
    let item: Insight
    @Binding var selected: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button { selected = item.id } label: {
            VStack(alignment: .leading, spacing: 7) {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                layout {
                    HStack(alignment: .firstTextBaseline) {
                        if !item.read {
                            Image(systemName: "circle.fill").font(.system(size: 8)).accessibilityLabel("Unread")
                        }
                        Text(item.kindLabel)
                    }
                    if let priority = item.highlightedPriority {
                        Label(priority, systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    }
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.gaiaAccentBlue)
                Text(item.title).font(.headline).foregroundStyle(.primary)
                if item.delivery?.protected == true {
                    Label("Deadline protected", systemImage: "bell.badge").font(.footnote)
                }
                Text(item.summary).lineLimit(typeSize.isAccessibilitySize ? nil : 3).foregroundStyle(.secondary)
                Text(item.why).font(.subheadline).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                if let label = item.evidence.first?.label {
                    Label(label, systemImage: "doc.text").font(.footnote).foregroundStyle(.secondary)
                }
                if let investigation = item.investigation, !investigation.isEmpty {
                    Label {
                        Text(verbatim: investigation)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    } icon: { Image(systemName: "text.magnifyingglass") }
                    .font(.footnote)
                    .accessibilityLabel("Background investigation. " + investigation)
                }
                Text("\(item.confidence) · \(item.state.capitalized) · Checked \(InsightClock.display(item.verifiedAt))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("insights.card")
        .accessibilityHint("Review evidence and available actions")
        .accessibilityAddTraits(selected == item.id ? .isSelected : [])
        .listRowBackground(selected == item.id ? Color.gaiaAccentBlue.opacity(0.12) : Color(uiColor: .secondarySystemGroupedBackground))
    }
}

private struct InsightHistoryReview: View {
    let preview: InsightHistoryPreview
    @ObservedObject var model: InsightsViewModel
    @State private var selection: Set<String> = []
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            List {
                if phase == .active && model.isCurrent {
                    Section {
                        Text("Select open commitments from the last 30 days to add to this inbox. These won’t trigger alerts.")
                        Text("Review expires \(InsightClock.display(preview.expiresAt))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(preview.items) { item in
                        Toggle(isOn: Binding(
                            get: { selection.contains(item.id) },
                            set: { enabled in
                                if enabled { selection.insert(item.id) } else { selection.remove(item.id) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.title).font(.headline)
                                Text(item.summary)
                                Text("\(item.source == "learned" ? "Learned" : "Saved") · \(InsightClock.display(item.observedAt))")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        if model.historyClock?.isCurrent(preview.expiresAt) == true {
                            Button("Add selected to inbox (\(selection.count))") {
                                Task { await model.importHistory(preview, selected: selection) }
                            }
                            .disabled(selection.isEmpty || !model.canReviewHistory)
                        } else {
                            Text("This review expired. Cancel and review again.")
                        }
                    }
                }
            }
            .privacySensitive()
            .navigationTitle("Past commitments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.historyPreview = nil }
                }
            }
        }
    }
}

private extension InsightScope {
    var projectSelection: String? {
        get { projectId }
        set { self = Self(projectId: newValue, assistantId: assistantId) }
    }

    var assistantSelection: String? {
        get { assistantId }
        set { self = Self(projectId: projectId, assistantId: newValue) }
    }
}
