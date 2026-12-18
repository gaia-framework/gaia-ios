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
        .gaiaLibraryTitleDisplayMode()
        .navigationDestination(isPresented: $configuring) { InsightPreferencesView(services: services, scope: model.query.scope) }
        .navigationDestination(isPresented: $continuity) {
            InsightContinuityView(services: services, scope: model.query.scope, destination: model.destinationName)
        }
        .navigationDestination(item: $review) { kind in
            InsightReviewView(services: services, kind: kind, scope: model.query.scope, destination: model.destinationName)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !needsSetup, model.status != nil || model.error != nil {
                    Button("Sources and delivery", systemImage: "slider.horizontal.3") { configuring = true }
                        .accessibilityIdentifier("insights.controls")
                }
                Menu {
                    Button("Check now", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                        .disabled(!model.canRefresh)
                    Button("Review past commitments", systemImage: "clock.arrow.circlepath") {
                        Task { await model.previewHistory() }
                    }
                    .disabled(!model.canReviewHistory)
                    if model.mayOpenGoals || model.status?.reviewEnabled == true {
                        Section("Explore") {
                            if model.mayOpenGoals {
                                Button("Goals, situations & learning", systemImage: "target") { continuity = true }
                            }
                            if model.status?.reviewEnabled == true {
                                if model.mayOpenDetail {
                                    Button(InsightReviewKind.catchUp.title, systemImage: "clock.arrow.circlepath") {
                                        review = .catchUp
                                    }
                                }
                                Button(InsightReviewKind.quiet.title, systemImage: "bell.slash") { review = .quiet }
                            }
                        }
                    }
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
        .task(id: model.preferences) {
            if phase == .active { await model.loadScopes() }
        }
        .task(id: Refresh(query: model.query, phase: phase, invalidation: session.insightsRefreshID)) {
            guard phase == .active else { return }
            await loadInbox()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                if !model.loading && model.status?.available == true { await loadInbox() }
            }
        }
    }

    private struct Refresh: Equatable {
        let query: InsightsViewModel.Query
        let phase: ScenePhase
        let invalidation: UUID
    }

    private var needsSetup: Bool {
        model.preferences?.enabled == false && model.status?.available == true
    }

    private func loadInbox() async {
        await model.load()
        guard !Task.isCancelled, phase == .active, !model.loading, model.error == nil,
              model.mayOpenDetail, let pending else { return }
        selected = pending
        self.pending = nil
    }

    private var inbox: some View {
        List {
            if phase == .active, model.isCurrent {
                if needsSetup {
                    introduction
                } else if model.preferences?.enabled == true {
                    controls
                }
                if model.reviewingHistory {
                    ProgressView("Checking past commitments…")
                } else if model.refreshing {
                    ProgressView("Requesting a check…")
                }
                if let error = model.error {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle")
                        Button("Try again") { Task { await loadInbox() } }.disabled(model.loading)
                    }
                } else if model.status?.available == false || model.status?.shadow == true || model.preferences?.shadow == true {
                    if model.status?.shadow == true || model.preferences?.shadow == true {
                        Section {
                            Label("Preview only", systemImage: "eye.slash")
                            Text(model.status?.serverShadow == false || model.status?.shadow == false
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
                } else {
                    ProgressView("Checking insights…").frame(maxWidth: .infinity, minHeight: 88)
                }
                if model.mayOpenGoals || model.status?.reviewEnabled == true {
                    explore
                }
            }
        }
        .gaiaReadableListContent()
        .refreshable {
            let previous = model.preferences
            await loadInbox()
            if previous == model.preferences { await model.loadScopes() }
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

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Menu {
                scopePickers
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: model.query.scope.projectId == nil ? "person.crop.circle" : "folder")
                    Text(verbatim: model.destinationName).multilineTextAlignment(.leading)
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.gaiaAccentBlue)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("insights.scope")
            .accessibilityHint("Switch the project or assistant shown here")
            if model.catalogUnavailable {
                Text("Some destinations couldn’t load. Pull down to retry.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if model.mayOpenDetail {
                if typeSize.isAccessibilitySize {
                    tabPicker.pickerStyle(.menu)
                } else {
                    tabPicker.pickerStyle(.segmented)
                }
            }
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
    }

    private var explore: some View {
        Section {
            if model.mayOpenGoals {
                GaiaDisclosureButton("Goals, situations & learning", icon: "target") { continuity = true }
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
            Text("Explore").foregroundStyle(Color.primary.opacity(0.72))
        } footer: {
            if model.preferences?.enabled == true {
                Label(model.query.scope == .personal
                      ? "This inbox is private. Alerts, briefings and voice offers are optional."
                      : "Switching inboxes doesn’t grant access. Manage access in Sources and delivery.",
                      systemImage: "lock")
                    .foregroundStyle(Color.primary.opacity(0.72))
            }
        }
    }

    private func reviewLink(_ kind: InsightReviewKind, icon: String) -> some View {
        GaiaDisclosureButton(kind.title, icon: icon) { review = kind }
            .accessibilityIdentifier(kind == .quiet ? "insights.quiet" : "insights.catchUp")
    }

    @ViewBuilder private var scopePickers: some View {
        Section("Project") {
            projectPicker
        }
        Section("Assistant") {
            assistantPicker
        }
        Divider()
        Button("Sources and delivery", systemImage: "slider.horizontal.3") { configuring = true }
    }

    private var projectPicker: some View {
        Picker("Project", selection: $model.query.scope.projectSelection) {
            Text("Personal").tag(String?.none)
            ForEach(model.projects) { Text($0.name).tag(Optional($0.id)) }
            if let id = model.query.scope.projectId, !model.projects.contains(where: { $0.id == id }) {
                Text("Selected project").tag(Optional(id))
            }
        }
    }

    private var assistantPicker: some View {
        Picker("Assistant", selection: $model.query.scope.assistantSelection) {
            Text("GAIA").tag(String?.none)
            ForEach(model.assistants) { Text($0.name).tag(Optional($0.id)) }
            if let id = model.query.scope.assistantId, !model.assistants.contains(where: { $0.id == id }) {
                Text("Selected assistant").tag(Optional(id))
            }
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
            if model.loading || model.historyClock == nil {
                ProgressView("Loading…").frame(maxWidth: .infinity, minHeight: 130)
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

    private var emptyState: some View {
        let message: (title: String, icon: String, detail: String)
        switch model.query.tab {
        case .inbox:
            message = ("No updates yet", "tray", "Pull down to refresh or review your sources.")
        case .briefing:
            message = ("No briefing yet", "newspaper", "Highlights from this inbox will appear here.")
        case .history:
            message = ("No past updates", "clock.arrow.circlepath", "Previous updates will appear here.")
        }
        return VStack(spacing: 8) {
            Image(systemName: message.icon).font(.title).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(message.title).font(.headline)
            Text(message.detail).font(.subheadline).foregroundStyle(Color.primary.opacity(0.72))
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 130)
        .accessibilityElement(children: .combine)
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
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: item.title).font(.headline).foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                if item.delivery?.protected == true {
                    Label("Deadline protected", systemImage: "bell.badge").font(.footnote)
                }
                if !item.summary.isEmpty, item.summary != item.title {
                    Text(verbatim: item.summary).lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                }
                if !item.why.isEmpty, item.why != item.summary {
                    Text(verbatim: item.why).font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                }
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
            .multilineTextAlignment(.leading)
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
