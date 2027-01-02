import GaiaSDK
import SwiftUI

/// Separate from the personal assistant project catalog. All changes are conditional
/// on the exact version of the Code organization state the user saw.
@MainActor
public final class CodeOrganizationViewModel: ObservableObject {
    @Published public private(set) var state: CodeProjects?
    @Published public private(set) var refreshNeeded: UUID?
    @Published private(set) var busy = false
    @Published var failure: String?
    @Published var renameFailure: String?
    private var latest = UUID()

    public init() {}

    public func load(api: CodeSessionsClient) async {
        let token = UUID()
        latest = token
        do {
            let current = try await api.projects()
            guard latest == token, !Task.isCancelled else { return }
            if current.version >= (state?.version ?? 0) { state = current }
            failure = nil
        } catch {
            guard latest == token, !Task.isCancelled else { return }
            failure = "Couldn’t load Code projects."
            if codeDenied(error) { state = nil }
        }
    }

    func rename(
        _ session: CodeSession, title: String, api: CodeSessionsClient, catalog: CodeCapabilities
    ) async -> CodeSession? {
        guard !busy else { return nil }
        busy = true
        defer { busy = false }
        let result: CodeSession?
        do {
            result = try await api.rename(session, to: title, capabilities: catalog)
        } catch {
            // A lost response or another editor's rename must not trigger a second write.
            result = try? await api.detail(id: session.id)
            if result?.title != title {
                renameFailure = "Rename unconfirmed. Check the current title before trying again."
            }
        }
        // Renaming an archived session advances its archive marker in the same transaction.
        if state?.items.contains(where: { $0.sessionId == session.id && $0.archivedVersion != nil }) == true {
            await load(api: api)
        }
        return result
    }

    func apply(_ change: CodeProjects.Change, api: CodeSessionsClient, version: Int) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        latest = UUID()
        do {
            let updated = try await api.updateProjects(change, version: version)
            if updated.version >= (state?.version ?? 0) { state = updated }
            failure = nil
        } catch {
            await load(api: api)
            if case .acknowledgeFailure = change {
                failure = "Couldn’t confirm the acknowledgment. Check the refreshed task."
                refreshNeeded = UUID()
            } else {
                failure = "Project change unconfirmed. Check the refreshed list before trying again."
            }
        }
    }
}

#if os(iOS)
/// Same task identity and status on the Code page and in the conversation sheet.
public struct CodeSessionSummary: View {
    let item: CodeSession
    let project: String?
    @Environment(\.dynamicTypeSize) private var size

    public init(item: CodeSession, project: String? = nil) {
        self.item = item
        self.project = project
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                identity.fixedSize(horizontal: true, vertical: true)
                Spacer(minLength: 0)
                CodeState(item: item).fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                identity
                CodeState(item: item)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .multilineTextAlignment(.leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: item.title).font(.headline).foregroundStyle(Color.primary)
                .lineLimit(size.isAccessibilitySize ? nil : 2)
            Text(verbatim: item.isChat ? "Chat · No repository" : "\(item.repository) · \(item.branch)")
                .lineLimit(size.isAccessibilitySize ? nil : 2).truncationMode(.middle)
                .font(.subheadline).foregroundStyle(Color.primary.opacity(0.72))
            if let project {
                Label(project, systemImage: "folder").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}
#endif

public struct SessionOrganizer: View {
    let api: CodeSessionsClient
    let items: [CodeSession]
    let projects: Bool
    let archive: Bool
    let selectedID: String?
    let showProjectSection: Bool
    let mode: CodeSessionListMode
    let catalog: CodeCapabilities?
    let renamed: (CodeSession) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    #endif
    let refreshID: UUID
    let select: (CodeSession) -> Void
    private let loadsProjects: Bool
    @StateObject private var model: CodeOrganizationViewModel
    @State private var expanded = Set<String>()
    @State private var collapsed = Set<String>()
    @State private var filter: SessionStatusFilter?
    @Environment(\.presentCodeName) private var presentName
    @State private var removing: CodeProjects.Project?
    @State private var editingVersion = 0
    @State private var showArchived = false
    @Environment(\.scenePhase) private var phase

    /// Embedded lists can supply their own stable organization model and load it
    /// with the page, even when there are no organizer rows on screen.
    public init(api: CodeSessionsClient, items: [CodeSession], projects: Bool, archive: Bool, refreshID: UUID,
                selectedID: String? = nil, showProjectSection: Bool = true,
                mode: CodeSessionListMode = .embedded, catalog: CodeCapabilities? = nil,
                organization: CodeOrganizationViewModel? = nil,
                renamed: @escaping (CodeSession) -> Void = { _ in /* No parent title to update. */ },
                select: @escaping (CodeSession) -> Void) {
        loadsProjects = projects && (organization == nil || mode.isSidebar)
        _model = StateObject(wrappedValue: organization ?? CodeOrganizationViewModel())
        self.api = api
        self.items = items
        self.projects = projects
        self.archive = archive
        self.selectedID = selectedID
        self.showProjectSection = showProjectSection
        self.refreshID = refreshID
        self.mode = mode
        self.catalog = catalog
        self.renamed = renamed
        self.select = select
    }

    @State private var localName: CodeNameRequest?

    public var body: some View {
        Group {
            let groups = SessionGroups(items: items, state: projects ? model.state : nil,
                                       archive: archive, showProjects: showProjectSection, mode: mode)
            if let problem = model.renameFailure {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption)
            }
            if let problem = model.failure {
                Text(problem).font(.caption)
                Button("Reload projects") { Task { await model.load(api: api) } }
            }
            if projects && model.state == nil {
                if model.failure == nil { ProgressView("Loading projects…") }
            } else {
                if mode.isSidebar { statusFilters(groups) }
                if let filter {
                    filteredRows(groups, filter: filter)
                } else {
                    organizedRows(groups)
                }
            }
        }
        .task(id: loadsProjects && phase == .active ? refreshID : nil) {
            if loadsProjects && phase == .active { await model.load(api: api) }
        }
        .onChange(of: mode.query) { collapsed.removeAll() }
        .modifier(CodeNameDialog(request: $localName))
        .confirmationDialog("Remove this project?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { project in
            Button("Remove project", role: .destructive) { apply(.remove(id: project.id), version: editingVersion) }
        } message: { project in Text("Remove \(project.name) from Code projects? The sessions are kept.") }
    }

    @ViewBuilder
    private func organizedRows(_ groups: SessionGroups) -> some View {
        if let state = groups.state {
            if !groups.pinned.isEmpty || !groups.pinnedProjects.isEmpty
                || (mode.isSidebar && showProjectSection && groups.query.isEmpty) {
                Section {
                    ForEach(groups.pinnedProjects) { projectGroup($0, state: state, groups: groups) }
                    if groups.pinned.isEmpty && groups.pinnedProjects.isEmpty {
                        Label("Choose Pin from a session’s menu.", systemImage: "pin")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    sessionRows(groups.pinned, groups: groups, group: "pin")
                } header: { heading("Pinned") }
            }
            if showProjectSection && !mode.isSidebar && groups.projects.isEmpty {
                Section {
                    Button("New project", systemImage: "folder.badge.plus") {
                        editProject(nil, version: state.version)
                    }
                    .disabled(model.busy)
                }
            } else if showProjectSection && (groups.query.isEmpty || !groups.projects.isEmpty) {
                projectSection(state, groups: groups)
            }
        }
        if !groups.recent.isEmpty {
            Section {
                sessionRows(groups.recent, groups: groups, group: "recent")
            } header: { heading("Recent") }
        }
        if !groups.archived.isEmpty {
            Section {
                DisclosureGroup("Archived (\(groups.archived.count))", isExpanded: $showArchived) {
                    sessionRows(groups.archived, groups: groups, group: "archived")
                }
            }
        }
        if !groups.query.isEmpty && !groups.hasResults {
            ContentUnavailableView.search(text: groups.query)
        }
    }

    @ViewBuilder
    private func statusFilters(_ groups: SessionGroups) -> some View {
        if !groups.active.isEmpty || !groups.attention.isEmpty || filter != nil {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                filterButton(.active, count: groups.active.count)
                filterButton(.attention, count: groups.attention.count)
            }
            .font(.subheadline.weight(.medium))
        }
    }

    @ViewBuilder
    private func filterButton(_ kind: SessionStatusFilter, count: Int) -> some View {
        if count > 0 || filter == kind {
            Button {
                filter = filter == kind ? nil : kind
            } label: {
                HStack(spacing: 5) {
                    Text(kind == .active ? "Active" : "Needs you")
                    Text("\(count)").monospacedDigit()
                }
                .foregroundStyle(filter == kind ? Color.accentColor : .primary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(filter == kind ? Color.accentColor.opacity(0.14) : .secondary.opacity(0.09), in: Capsule())
                #if os(iOS)
                .frame(minHeight: 44)
                #endif
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(kind == .active ? "sessions.active" : "sessions.attention")
            .accessibilityAddTraits(filter == kind ? .isSelected : [])
        }
    }

    private func filteredRows(_ groups: SessionGroups, filter: SessionStatusFilter) -> some View {
        let rows = filter == .active ? groups.active : groups.attention
        return Section {
            if rows.isEmpty {
                Text(filter == .active ? "No active sessions" : "No sessions need you")
                    .font(.callout).foregroundStyle(.secondary)
            }
            sessionRows(rows, groups: groups, group: "filtered")
        } header: {
            HStack {
                heading("Filtered sessions", inset: false)
                Spacer()
                Button("Clear filter") { self.filter = nil }
                    .buttonStyle(.borderless)
            }
        }
    }

    private func projectSection(_ state: CodeProjects, groups: SessionGroups) -> some View {
        Section {
            ForEach(groups.projects) { project in
                projectGroup(project, state: state, groups: groups)
            }
            if groups.projects.isEmpty {
                Text(groups.pinnedProjects.isEmpty ? "No projects yet" : "All projects are pinned.").font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                heading("Projects", inset: false)
                Spacer()
                Button {
                    editProject(nil, version: state.version)
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.medium))
                        #if os(macOS)
                        .frame(width: 24, height: 24)
                        #else
                        .frame(minWidth: 44, minHeight: 44)
                        #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("New project")
                .help("New project")
                .disabled(model.busy)
            }
            #if os(macOS)
            .padding(.top, 6)
            #endif
        }
    }

    private func editProject(_ project: CodeProjects.Project?, version: Int) {
        let request = CodeNameRequest(kind: .project, initial: project?.name) { name in
            apply(project.map { .rename(id: $0.id, name: name) } ?? .create(name), version: version)
        }
        (presentName ?? $localName).wrappedValue = request
    }

    private func editSession(_ item: CodeSession, catalog: CodeCapabilities) {
        model.renameFailure = nil
        let request = CodeNameRequest(kind: .session, initial: item.title) { title in
            Task {
                if let result = await model.rename(item, title: title, api: api, catalog: catalog) {
                    renamed(result)
                }
            }
        }
        (presentName ?? $localName).wrappedValue = request
    }

    private func heading(_ title: LocalizedStringKey, inset: Bool = true) -> some View {
        Text(title)
            #if os(macOS)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, inset ? 10 : 0)
            .accessibilityAddTraits(.isHeader)
            #else
            // Match the Add button’s hit area without changing Dynamic Type.
            .font(mode.isSidebar ? nil : .headline)
            .foregroundStyle(mode.isSidebar ? Color.secondary : Color.primary)
            .frame(minHeight: mode.isSidebar ? 44 : nil)
            #endif
    }

    private func projectGroup(_ project: CodeProjects.Project, state: CodeProjects, groups: SessionGroups) -> some View {
        let children = groups.children[project.id] ?? []
        let reveal = !groups.query.isEmpty || children.contains { $0.id == selectedID }
        let open = Binding(
            get: { expanded.contains(project.id) || (reveal && !collapsed.contains(project.id)) },
            set: { value in
                if value {
                    expanded.insert(project.id)
                    collapsed.remove(project.id)
                } else {
                    expanded.remove(project.id)
                    collapsed.insert(project.id)
                }
            })
        return DisclosureGroup(isExpanded: open) {
            if children.isEmpty {
                Text("Choose Move to project from a session’s menu.")
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            sessionRows(children, groups: groups, group: "folder-" + project.id)
        } label: {
            HStack {
                HStack {
                    Label(project.name, systemImage: project.pinned ? "pin.fill" : "folder")
                        .lineLimit(2).truncationMode(.middle)
                    Spacer()
                    Text("\(children.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel("\(children.count) matching sessions")
                }
                #if os(macOS)
                .contentShape(Rectangle())
                .onTapGesture { open.wrappedValue.toggle() }
                #endif
                Menu {
                    projectActions(project, state: state)
                } label: { menuIcon("ellipsis") }
                .menuStyle(.borderlessButton)
                #if os(macOS)
                .menuIndicator(.hidden)
                #endif
                .fixedSize().disabled(model.busy).accessibilityLabel("Manage \(project.name)")
            }
            .contextMenu {
                if !model.busy { projectActions(project, state: state) }
            }
        }
        #if os(macOS)
        // AppKit otherwise reuses the disabled menu when a pin moves
        // the folder across sections. Expansion lives in the parent.
        .id("\(project.id)-\(state.version)-\(model.busy)")
        #endif
    }

    private func menuIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            #if os(iOS)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            #endif
    }

    @ViewBuilder
    private func projectActions(_ project: CodeProjects.Project, state: CodeProjects) -> some View {
        Button(project.pinned ? "Unpin project" : "Pin project") {
            apply(.pinProject(id: project.id, value: !project.pinned), version: state.version)
        }
        Button("Rename", systemImage: "pencil") {
            editProject(project, version: state.version)
        }
        Button("Remove", role: .destructive) {
            editingVersion = state.version
            removing = project
        }
    }

    private struct Row: Identifiable {
        let item: CodeSession
        let id: String
    }

    private func sessionRows(_ items: [CodeSession], groups: SessionGroups, group: String) -> some View {
        ForEach(items.map { Row(item: $0, id: group + ":" + $0.id) }) { row in
            let assignment = groups.assignments[row.item.id]
            HStack {
                Button { select(row.item) } label: {
                    #if os(iOS)
                    if !mode.isSidebar {
                        CodeSessionSummary(item: row.item, project: group.hasPrefix("folder-") ? nil
                            : assignment?.projectId.flatMap { groups.folders[$0]?.name })
                    } else {
                        sidebarLabel(row, group: group, groups: groups, assignment: assignment)
                    }
                    #else
                    sidebarLabel(row, group: group, groups: groups, assignment: assignment)
                    #endif
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(row.item.id == selectedID ? .isSelected : [])
                if groups.state != nil || catalog?.renameSessions == true {
                    Menu {
                        sessionActions(row.item, state: groups.state, assignment: assignment)
                    } label: { menuIcon("ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    #if os(macOS)
                    .menuIndicator(.hidden)
                    #endif
                    .fixedSize().disabled(model.busy)
                    .accessibilityLabel("Manage \(row.item.title)")
                }
            }
            .contextMenu {
                if !model.busy { sessionActions(row.item, state: groups.state, assignment: assignment) }
            }
            #if os(macOS)
            // A disclosure group clips backgrounds outside its content bounds.
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background {
                if row.item.id == selectedID {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.accentColor.opacity(0.16))
                }
            }
            .padding(.leading, group.hasPrefix("folder-") || group == "archived" ? 16 : 0)
            #else
            .padding(.leading, mode.isSidebar && width == .regular ? 6 : 0)
            .listRowBackground(
                row.item.id == selectedID
                    ? RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.14))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                    : nil
            )
            #endif
        }
    }

    private func sidebarLabel(_ row: Row, group: String, groups: SessionGroups,
                              assignment: CodeProjects.Assignment?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.item.title).font(.headline)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            Text(groups.repositoryCounts[row.item.id].map { "\($0) repositories · \(row.item.repository)" }
                 ?? (row.item.isChat ? "Chat · No repository" : "\(row.item.repository) · \(row.item.branch)"))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .font(.subheadline).foregroundStyle(.secondary)
            if !group.hasPrefix("folder-"), let id = assignment?.projectId, let folder = groups.folders[id] {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        CodeState(item: row.item)
                        Text("·").foregroundStyle(.tertiary)
                        Text(folder.name).font(.caption).foregroundStyle(.secondary)
                    }
                    .fixedSize()
                    VStack(alignment: .leading, spacing: 3) {
                        CodeState(item: row.item)
                        Label(folder.name, systemImage: "folder")
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.middle)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                CodeState(item: row.item)
            }
        }
        .multilineTextAlignment(.leading)
        .labelStyle(.titleAndIcon)
        .padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    @ViewBuilder
    private func sessionActions(_ item: CodeSession, state: CodeProjects?, assignment: CodeProjects.Assignment?) -> some View {
        if let catalog, catalog.renameSessions == true {
            Button("Rename", systemImage: "pencil") {
                editSession(item, catalog: catalog)
            }
        }
        if let state {
            if catalog?.failureRecovery == true, let failure = item.currentFailure {
                let acknowledged = item.acknowledged(in: assignment)
                Button(acknowledged ? "Undo acknowledgment" : "Acknowledge failure",
                       systemImage: acknowledged ? "bell" : "bell.slash") {
                    apply(.acknowledgeFailure(session: item.id, failureId: failure.id,
                                              acknowledged: !acknowledged), version: state.version)
                }
                .accessibilityHint("Changes only your failure alert. The task and its history stay available.")
            }
            if archive && !item.isActive {
                let archived = assignment?.archives(item) == true
                Button(archived ? "Restore to Recent" : "Archive", systemImage: archived ? "tray.and.arrow.up" : "archivebox") {
                    apply(.archive(session: item.id, sessionVersion: item.version, archived: !archived), version: state.version)
                }
            }
            let pinned = assignment?.pinned == true
            Button(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") {
                apply(.pin(session: item.id, value: !pinned), version: state.version)
            }
            if !state.projects.isEmpty {
                Menu("Move to project", systemImage: "folder") {
                    ForEach(state.projects) { folder in
                        Button(folder.name) {
                            apply(.assign(session: item.id, to: folder.id), version: state.version)
                        }.disabled(folder.id == assignment?.projectId)
                    }
                    if assignment?.projectId != nil {
                        Button("Remove from project") { apply(.assign(session: item.id, to: nil), version: state.version) }
                    }
                }
            }
        }
    }

    private func apply(_ change: CodeProjects.Change, version: Int) {
        Task { await model.apply(change, api: api, version: version) }
    }
}

public struct OlderSessions: View {
    let api: CodeSessionsClient
    @Binding var items: [CodeSession]
    @Binding var cursor: String?
    @State private var pending = false
    @State private var failed = false
    @State private var requested = Set<String>()

    public init(api: CodeSessionsClient, items: Binding<[CodeSession]>, cursor: Binding<String?>) {
        self.api = api
        _items = items
        _cursor = cursor
    }

    public var body: some View {
        if let cursor {
            if requested.contains(cursor) {
                Text("Refresh sessions to continue.").font(.caption).foregroundStyle(.secondary)
            } else {
                Button {
                    pending = true
                } label: {
                    if pending { ProgressView() }
                    else { Label(failed ? "Retry loading older sessions" : "Load older sessions", systemImage: "clock.arrow.circlepath") }
                }
                .disabled(pending)
                .task(id: pending) { if pending { await fetch(cursor) } }
            }
        }
    }

    private func fetch(_ next: String) async {
        defer { pending = false }
        do {
            let page = try await api.page(after: next)
            guard !Task.isCancelled, next == cursor else { return }
            requested.insert(next)
            items = page.appending(to: items)
            cursor = page.next
            failed = false
        } catch { failed = !Task.isCancelled }
    }
}
