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
        .navigationDestination(isPresented: $configuring) { InsightPreferencesView(services: services) }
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
                        rows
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
                Label("Fresh chats and calls stay private.", systemImage: "lock")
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
            Button { configuring = true } label: {
                Label("Sources and delivery", systemImage: "slider.horizontal.3")
            }
            .accessibilityIdentifier("insights.controls")
            if model.status?.continuityEnabled == true && model.mayOpenDetail {
                Button { continuity = true } label: {
                    Label("Goals, situations & learning", systemImage: "target")
                }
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
            if !typeSize.isAccessibilitySize {
                Text(model.query.scope == .personal
                     ? "Updates appear here without starting a new chat. Bell alerts, push, briefings and voice offers are optional."
                     : "Details stay in this inbox. Projects can send generic alerts if you opt in. Assistant updates stay here. GAIA won’t start a chat.")
            }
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
        Button {
            review = kind
        } label: {
            HStack {
                if typeSize.isAccessibilitySize {
                    Text(kind.title).font(.subheadline)
                } else {
                    Label(kind.title, systemImage: icon)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier(kind == .quiet ? "insights.quiet" : "insights.catchUp")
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
                ContentUnavailableView("No items to show", systemImage: "tray",
                                       description: Text("This view is empty for \(model.destinationName). Check source status in Sources and delivery."))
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
                HStack(alignment: .firstTextBaseline) {
                    if !item.read {
                        Image(systemName: "circle.fill").font(.system(size: 8)).accessibilityLabel("Unread")
                    }
                    Text(item.kindLabel)
                    if let priority = item.highlightedPriority {
                        Label(priority, systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    }
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.gaiaAccentBlue)
                Text(item.title).font(.headline).foregroundStyle(.primary)
                if item.delivery?.protected == true {
                    Label("Always remind me", systemImage: "bell.badge").font(.footnote)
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
