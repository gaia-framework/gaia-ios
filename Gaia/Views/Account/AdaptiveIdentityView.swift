import GaiaSDK
import SwiftUI

struct IdentityImpactReview: View {
    let impact: IdentityRemovalImpact
    let scope: String
    let action: String
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("What will change") {
                    Text(scope)
                    LabeledContent("Entries removed", value: String(impact.entries))
                    LabeledContent("Dependent entries affected", value: String(impact.derivedEntries))
                    LabeledContent("Shared lessons affected", value: String(impact.sharedLessons))
                }
                Section("Affected tendencies") {
                    ForEach(impact.affectedTendencies ?? []) { tendency in
                        Text(tendency.content).accessibilityIdentifier("identity.impact." + tendency.id)
                    }
                    if impact.affectedTendenciesTruncated == true {
                        Text("Additional tendencies will also be affected.").foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button(action, role: .destructive) {
                        dismiss()
                        confirm()
                    }
                }
            }
            .navigationTitle("Review impact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

private extension IdentityJournalKind {
    var symbol: String {
        switch self {
        case .experience: return "calendar"
        case .reflection: return "text.bubble"
        case .preference: return "star"
        case .lesson: return "book"
        }
    }
}

private struct IdentityMenu<Choices: View>: View {
    let title: String
    let value: String
    @ViewBuilder var choices: () -> Choices
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Menu {
            choices()
        } label: {
            HStack(alignment: .center, spacing: 8) {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.headline)
                        Text(value)
                    }
                    Spacer(minLength: 0)
                } else {
                    Text(title)
                    Spacer(minLength: 8)
                    Text(value).multilineTextAlignment(.trailing)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

struct AdaptiveIdentityView: View {
    typealias Tab = AdaptiveIdentityViewModel.Tab

    let name: String
    private let services: ServiceBundle?
    @StateObject private var model: AdaptiveIdentityViewModel
    @State private var tab = Tab.overview
    @State private var resetImpact: IdentityRemovalImpact?
    @State private var loadingImpact = false
    @State private var confirmReset = false
    @State private var reviewReset = false
    @FocusState private var searching: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    init(owner: AdaptiveIdentityOwner = .builtIn, name: String = "GAIA",
         client: AdaptiveIdentityClient, projects: ProjectsClient, services: ServiceBundle? = nil) {
        self.name = name
        self.services = services
        _model = StateObject(wrappedValue: AdaptiveIdentityViewModel(owner: owner, client: client, projects: projects))
    }

    init(owner: AdaptiveIdentityOwner = .builtIn, name: String = "GAIA", services: ServiceBundle) {
        self.init(owner: owner, name: name, client: services.adaptiveIdentity,
                  projects: services.projectsService, services: services)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Identity view", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .gaiaReadableContent(maxWidth: 852)
            identityList
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("\(name) Identity")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var identityList: some View {
        List {
            if let message = model.error ?? model.projectsError {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle")
                    Button("Retry") { Task { await reloadAll() } }
                }
            }
            if let status = model.settings {
                if tab == .overview {
                    Section {
                        IdentityMenu(title: "Adaptive identity", value: modeTitle(status.mode)) {
                            ForEach(AdaptiveIdentityMode.allCases, id: \.self) { mode in
                                Button {
                                    Task { await model.setMode(mode) }
                                } label: {
                                    if mode == status.mode {
                                        Label(modeTitle(mode), systemImage: "checkmark")
                                    } else {
                                        Text(modeTitle(mode))
                                    }
                                }
                                .accessibilityAddTraits(mode == status.mode ? .isSelected : [])
                                .disabled(!status.allows(mode))
                            }
                        }
                        .disabled(model.busy || model.loading || (!status.available && status.mode == .off))
                        .accessibilityIdentifier("identity.mode")
                    } footer: {
                        Text(modeDescription(status))
                    }
                }
                Section {
                    IdentityMenu(title: "Destination", value: destinationTitle) {
                        Picker("Destination", selection: $model.destination) {
                            Text(tab == .journal ? "All destinations" : "General profile")
                                .tag(AdaptiveIdentityViewModel.Destination.all)
                            if tab == .journal {
                                Text("Personal").tag(AdaptiveIdentityViewModel.Destination.personal)
                            }
                            ForEach(model.destinationChoices) { project in
                                Text(project.name).tag(AdaptiveIdentityViewModel.Destination.project(project.id))
                            }
                        }
                        .pickerStyle(.inline)
                    }
                    .accessibilityIdentifier("identity.destination")
                    .disabled(model.reflecting)
                    if tab == .journal {
                        DisclosureGroup {
                            Picker("Kind", selection: $model.kind) {
                                Text("All entries").tag(Optional<IdentityJournalKind>.none)
                                ForEach(IdentityJournalKind.allCases, id: \.self) { kind in
                                    Text(kind.rawValue.capitalized).tag(Optional(kind))
                                }
                            }
                            Picker("Status", selection: $model.statusFilter) {
                                Text("Any status").tag(Optional<IdentityJournalStatus>.none)
                                Text("Active").tag(Optional(IdentityJournalStatus.active))
                                Text("Retired").tag(Optional(IdentityJournalStatus.retired))
                            }
                            Picker("Written by", selection: $model.author) {
                                Text("Everyone").tag(Optional<IdentityJournalAuthor>.none)
                                Text(name).tag(Optional(IdentityJournalAuthor.identity))
                                Text("You").tag(Optional(IdentityJournalAuthor.owner))
                                Text("Shared lessons").tag(Optional(IdentityJournalAuthor.shared))
                            }
                            Toggle("Filter by date", isOn: $model.dateFilter)
                            if model.dateFilter {
                                DatePicker("From", selection: $model.firstDay, in: ...model.lastDay, displayedComponents: .date)
                                DatePicker("Through", selection: $model.lastDay, in: model.firstDay..., displayedComponents: .date)
                            }
                            if model.hasJournalFilters {
                                Button("Clear filters") { model.clearJournalFilters() }
                            }
                        } label: {
                            Label(model.hasJournalFilters ? "Filters applied" : "Filter journal", systemImage: "line.3.horizontal.decrease")
                        }
                    }
                }
                if tab == .overview {
                    if let services, case .assistant(let id) = model.owner {
                        Section {
                            NavigationLink("View or edit instructions") {
                                AssistantPersonalityEditor(id: id, service: services.assistantService)
                            }
                        } header: {
                            Text("Authored personality")
                        } footer: {
                            Text("These owner-written instructions apply in Fresh chats too.")
                        }
                    }
                    Section("Current tendencies") {
                        entryRows(model.profile, empty: "No learned tendencies in this profile yet.")
                    }
                    Section("Latest reflection in \(model.projectName(model.destination.projectId))") {
                        if let latest = model.lastReflection {
                            NavigationLink {
                                detail(latest)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(latest.content).lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                                    Text(IdentityJournalEntry.displayDate(latest.recordedAt)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } else if !model.loading {
                            Text("No recorded reflection here yet.").foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        DisclosureGroup("Voice and Fresh chats") {
                            if let routes = status.voiceRoutes {
                                voiceRoute("Live Voice", routes.managed)
                                voiceRoute("Realtime gateway", routes.gateway)
                                voiceRoute("Provider-direct", routes.direct)
                            }
                            Text("GAIA uses Live Voice or the realtime gateway. Your learning settings still apply. Fresh chats and calls keep authored instructions, skip learned identity and add nothing to the journal.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if let worker = status.worker {
                        Section("Background reflection") {
                            let workerStatus: String = if worker.status == .running {
                                "Running"
                            } else if worker.status == .stale {
                                "Last update overdue"
                            } else {
                                "Unavailable"
                            }
                            LabeledContent("Worker", value: workerStatus)
                                .accessibilityIdentifier("identity.worker")
                            if let seen = worker.lastSeenAt {
                                LabeledContent("Last check-in", value: IdentityJournalEntry.displayDate(seen))
                            }
                            if let age = worker.oldestPendingAgeMs {
                                LabeledContent("Oldest pending experience", value:
                                    Duration.seconds(Double(max(0, age)) / 1000).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)))
                            }
                        }
                    }
                    if status.mode == .learn && status.learningAvailable {
                        Section {
                            Button { Task { await model.reflect() } } label: {
                                HStack {
                                    Label("Reflect now", systemImage: "sparkles")
                                    Spacer()
                                    if model.reflecting { ProgressView() }
                                }
                            }
                            .disabled(model.busy || model.loading)
                            if let receipt = model.receipt {
                                Label(receipt, systemImage: "checkmark.circle")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        } footer: {
                            Text("Prioritizes pending experiences in \(model.projectName(model.destination.projectId)).")
                        }
                    }
                } else if tab == .journal {
                    Section {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                            TextField("Search journal", text: $model.query)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.search)
                                .focused($searching)
                                .onSubmit { searching = false }
                            if !model.query.isEmpty {
                                Button { model.query = "" } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Clear search")
                            }
                        }
                        entryRows(model.entries, empty: model.hasJournalFilters || !model.query.isEmpty
                                  ? "No matches. Try another search or change the filters." : "No entries in this destination yet.")
                        if model.hasMore {
                            Button("Load more") { Task { await model.loadMore() } }.disabled(model.busy)
                        }
                    }
                    Section {
                        Button("Reset identity journal…", systemImage: "trash", role: .destructive) {
                            Task { await previewReset() }
                        }
                        .disabled(model.busy || model.loading || loadingImpact)
                        if loadingImpact {
                            ProgressView("Checking affected entries…")
                        }
                    } footer: {
                        Text("Reset affects the entire journal, including entries outside this destination and search.")
                    }
                } else {
                    Section("Profile changes") {
                        if model.loading {
                            ProgressView("Loading changes…")
                        } else if model.changes.isEmpty && model.error == nil {
                            Text("No profile changes in this destination.").foregroundStyle(.secondary)
                        }
                        ForEach(Array(model.changes.enumerated()), id: \.offset) { _, change in
                            NavigationLink {
                                detail(change, change: change)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    let changeLabel: LocalizedStringKey = if change.retired {
                                        "Withdrawn"
                                    } else if change.previousContent == nil {
                                        "Added to profile"
                                    } else {
                                        "Updated"
                                    }
                                    Text(changeLabel)
                                        .font(.caption).foregroundStyle(.secondary)
                                    if let previous = change.previousContent, previous != change.content {
                                        IdentityWordingComparison(previous: previous, current: change.content)
                                    } else { Text(change.content) }
                                    Text([model.projectName(change.projectId), change.author == "identity" ? name : change.authorLabel,
                                          IdentityJournalEntry.displayDate(change.recordedAt)].joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        if model.hasMoreChanges {
                            Button("Load more") { Task { await model.loadChanges(more: true) } }.disabled(model.busy)
                        }
                    }
                }
            } else if model.loading {
                ProgressView("Loading identity…")
            }
        }
        .gaiaReadableListContent()
        .scrollDismissesKeyboard(.interactively)
        .contentMargins(.top, 8, for: .scrollContent)
        .task { await model.loadProjects() }
        .task(id: Filters(destination: model.destination, kind: model.kind, query: model.query, tab: tab,
                          author: model.author, status: model.statusFilter,
                          dates: model.dateFilter ? [model.firstDay, model.lastDay] : [])) {
            let isSearch = tab == .journal && !model.query.isEmpty
            if isSearch {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            await model.refresh(tab: tab, searchOnly: isSearch)
        }
        .refreshable { await reloadAll() }
        .onChange(of: tab) { _, current in
            searching = false
            if current != .journal && model.destination == .personal { model.destination = .all }
        }
        .sheet(isPresented: $reviewReset) {
            if let resetImpact {
                IdentityImpactReview(impact: resetImpact, scope: "Personal and all projects for " + name,
                                     action: "Reset all destinations") { Task { await model.reset() } }
            }
        }
        .alert("Reset \(name)’s entire identity journal?", isPresented: $confirmReset) {
            Button("Reset all destinations", role: .destructive) { Task { await model.reset() } }
            Button(dismissing: "Cancel", role: .cancel)
        } message: {
            if let resetImpact {
                Text("This forgets \(resetImpact.entries) entries across Personal and all projects for \(name). Dependent entries affected: \(resetImpact.derivedEntries). Shared lessons affected: \(resetImpact.sharedLessons).")
            }
        }
    }

    private func previewReset() async {
        guard !loadingImpact else { return }
        loadingImpact = true
        defer { loadingImpact = false }
        do {
            resetImpact = try await model.client.removalImpact(for: model.owner)
            if resetImpact?.affectedTendencies?.isEmpty == false {
                reviewReset = true
            } else {
                confirmReset = true
            }
        } catch { model.error = error.localizedDescription }
    }

    private struct Filters: Equatable {
        let destination: AdaptiveIdentityViewModel.Destination
        let kind: IdentityJournalKind?
        let query: String
        let tab: Tab
        let author: IdentityJournalAuthor?
        let status: IdentityJournalStatus?
        let dates: [Date]
    }

    private func reloadAll() async {
        await model.loadProjects()
        await refresh()
    }

    private func refresh() async {
        await model.refresh(tab: tab)
    }

    @ViewBuilder
    private func entryRows(_ entries: [IdentityJournalEntry], empty: String) -> some View {
        if model.loading {
            ProgressView()
        } else if entries.isEmpty {
            if model.error == nil { Text(empty).foregroundStyle(.secondary) }
        } else {
            ForEach(entries) { entry in
                NavigationLink {
                    detail(entry)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(entry.kind.rawValue.capitalized, systemImage: entry.kind.symbol)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                        Text(entry.content).lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                        Text([model.projectName(entry.projectId), entry.author == "identity" ? name : entry.authorLabel,
                              entry.pinned ? "Pinned" : nil, entry.retired ? "Retired" : nil]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.footnote).foregroundStyle(.secondary)
                        if tab == .overview {
                            Label("Why this tendency?", systemImage: "info.circle").font(.footnote)
                        } else {
                            Text("Occurred \(IdentityJournalEntry.displayDate(entry.occurredAt))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                    .accessibilityHint(tab == .overview ? "Shows why this tendency is in the profile" : "Shows source evidence and revision history")
                }
                .accessibilityIdentifier("identity.entry." + entry.id)
            }
        }
    }

    private func detail(_ entry: IdentityJournalEntry, change: IdentityJournalEntry? = nil) -> some View {
        IdentityEntryView(entry: entry, identityName: name, owner: model.owner, client: model.client,
                          projectName: model.projectName, services: services, change: change) {
            await refresh()
        }
    }

    private func voiceRoute(_ label: String, _ route: IdentityVoiceRoutes.Capability) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline.weight(.medium))
            Text([route.profile ? "Can use the profile" : "No profile",
                  route.selfMemoryTools ? "Can look up journal entries" : "No journal lookup",
                  route.learnsFromFinalSpeech ? "Can learn from final caller speech" : "No speech learning"].joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var destinationTitle: String {
        switch model.destination {
        case .all: return tab == .journal ? "All destinations" : "General profile"
        case .personal: return "Personal"
        case .project(let id): return model.projectName(id)
        }
    }

    private func modeTitle(_ mode: AdaptiveIdentityMode) -> String {
        switch mode {
        case .off: return "Off"
        case .use: return "Recall only"
        case .learn: return "Recall and form new memories"
        }
    }

    private func modeDescription(_ status: AdaptiveIdentitySettings) -> String {
        if !status.available {
            return status.mode == .off
                ? "Adaptive identity is unavailable on this deployment."
                : "Adaptive identity is unavailable on this deployment. You can still turn it off."
        }
        if status.mode == .off { return "GAIA won’t use or learn from this identity. You can still review its journal." }
        if status.mode == .use { return "Eligible chats and calls use this identity. New learning is paused." }
        if !status.learningAvailable || status.shadow == true {
            var reasons: [String] = []
            if status.conversationLearningEnabled == false { reasons.append("Learning from future conversations is off.") }
            if status.historyEnabled == false { reasons.append("Conversation history reference is off.") }
            if status.reflectionConfigured == false { reasons.append("The deployment has no reflection model configured.") }
            if status.shadow == true { reasons.append("This deployment previews proposals without saving them.") }
            return reasons.isEmpty ? "New reflections are unavailable. Check conversation learning and deployment settings." : reasons.joined(separator: " ")
        }
        return "Eligible chats and calls can shape this identity. Fresh chats are excluded."
    }
}
