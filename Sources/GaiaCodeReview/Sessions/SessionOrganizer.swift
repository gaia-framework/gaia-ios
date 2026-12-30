import GaiaSDK
import SwiftUI

/// Separate from the personal assistant project catalog. All changes are conditional
/// on the exact version of the Code organization state the user saw.
@MainActor
final class CodeOrganizationViewModel: ObservableObject {
    @Published private(set) var state: CodeProjects?
    @Published private(set) var busy = false
    @Published var failure: String?
    @Published var renameFailure: String?
    private var latest = UUID()

    func load(api: CodeSessionsClient) async {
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
            failure = "Project change unconfirmed. Check the refreshed list before trying again."
        }
    }
}

/// Build from the filtered session page, in page order. A project is another
/// way to reach a pinned or recent session. Only archived rows are exclusive.
struct SessionGroups {
    let state: CodeProjects?
    let assignments: [String: CodeProjects.Assignment]
    let folders: [String: CodeProjects.Project]
    private(set) var pinned = [CodeSession]()
    private(set) var recent = [CodeSession]()
    private(set) var archived = [CodeSession]()
    private(set) var children = [String: [CodeSession]]()

    init(items: [CodeSession], state: CodeProjects?, archive: Bool, showProjects: Bool) {
        self.state = state
        guard let state else {
            assignments = [:]
            folders = [:]
            recent = items
            return
        }
        // The SDK validates unique assignment and project IDs when loading.
        assignments = Dictionary(uniqueKeysWithValues: state.items.map { ($0.sessionId, $0) })
        folders = Dictionary(uniqueKeysWithValues: state.projects.map { ($0.id, $0) })
        for item in items {
            let assignment = assignments[item.id]
            if archive && !item.isActive && assignment?.archivedVersion == item.version {
                archived.append(item)
                continue
            }
            if assignment?.pinned == true { pinned.append(item) } else { recent.append(item) }
            if showProjects, let id = assignment?.projectId, folders[id] != nil {
                children[id, default: []].append(item)
            }
        }
    }
}

public struct SessionOrganizer: View {
    let api: CodeSessionsClient
    let items: [CodeSession]
    let projects: Bool
    let archive: Bool
    let selectedID: String?
    let showProjectSection: Bool
    let catalog: CodeCapabilities?
    let renamed: (CodeSession) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    let refreshID: UUID
    let select: (CodeSession) -> Void
    @StateObject private var model = CodeOrganizationViewModel()
    @State private var expanded = Set<String>()
    @State private var namingSession: CodeSession?
    @State private var sessionTitle = ""
    @State private var projectName = ""
    @State private var renaming: CodeProjects.Project?
    @State private var naming = false
    @State private var removing: CodeProjects.Project?
    @State private var editingVersion = 0
    @State private var showArchived = false
    @Environment(\.scenePhase) private var phase

    public init(api: CodeSessionsClient, items: [CodeSession], projects: Bool, archive: Bool, refreshID: UUID,
                selectedID: String? = nil, showProjectSection: Bool = true,
                catalog: CodeCapabilities? = nil,
                renamed: @escaping (CodeSession) -> Void = { _ in /* No parent title to update. */ },
                select: @escaping (CodeSession) -> Void) {
        self.api = api
        self.items = items
        self.projects = projects
        self.archive = archive
        self.selectedID = selectedID
        self.showProjectSection = showProjectSection
        self.refreshID = refreshID
        self.catalog = catalog
        self.renamed = renamed
        self.select = select
    }

    public var body: some View {
        Group {
            let groups = SessionGroups(items: items, state: projects ? model.state : nil,
                                       archive: archive, showProjects: showProjectSection)
            if let problem = model.renameFailure {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption)
            }
            if let problem = model.failure {
                Text(problem).font(.caption)
                Button("Reload projects") { Task { await model.load(api: api) } }
            }
            if let state = groups.state {
                if !groups.pinned.isEmpty || (showProjectSection && !groups.recent.isEmpty) {
                    Section {
                        if groups.pinned.isEmpty {
                            Label("Choose Pin from a session’s menu.", systemImage: "pin")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        } else {
                            sessionRows(groups.pinned, groups: groups, group: "pin")
                        }
                    } header: { heading("Pinned") }
                }
                if showProjectSection {
                    Section {
                        ForEach(state.projects.filter(\.pinned) + state.projects.filter { !$0.pinned }) { project in
                            projectGroup(project, state: state, groups: groups)
                        }
                        if state.projects.isEmpty {
                            Text("No projects yet").font(.callout).foregroundStyle(.secondary)
                        }
                    } header: {
                        HStack {
                            heading("Projects", inset: false)
                            Spacer()
                            Button {
                                editingVersion = state.version
                                renaming = nil
                                projectName = ""
                                naming = true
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
            }
            // Wait for the initial organization before placing sessions. Otherwise
            // archived and pinned items briefly appear in Recent and AppKit
            // remeasures rows while moving them into their final sections.
            if projects && model.state == nil && model.failure == nil {
                ProgressView("Loading projects…")
            } else if !groups.recent.isEmpty {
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
        }
        .task(id: projects && phase == .active ? refreshID : nil) {
            if projects && phase == .active { await model.load(api: api) }
        }
        .alert(renaming == nil ? "New project" : "Rename project", isPresented: $naming) {
            TextField("Name", text: $projectName)
            Button("Cancel", role: .cancel) { /* SwiftUI dismisses the alert without applying changes. */ }
            Button("Save") {
                let name = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
                apply(renaming.map { .rename(id: $0.id, name: name) } ?? .create(name), version: editingVersion)
            }
            .disabled(!validProjectName)
        }
        .alert("Rename session", isPresented: Binding(
            get: { namingSession != nil }, set: { if !$0 { namingSession = nil } }
        ), presenting: namingSession) { item in
            TextField("Title", text: $sessionTitle)
            Button("Cancel", role: .cancel) { /* SwiftUI dismisses the alert without applying changes. */ }
            Button("Save") {
                guard let catalog else { return }
                let title = sessionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                Task {
                    if let result = await model.rename(item, title: title, api: api, catalog: catalog) {
                        renamed(result)
                    }
                }
            }
            .disabled(!CodeSession.acceptsTitle(sessionTitle)
                || sessionTitle.trimmingCharacters(in: .whitespacesAndNewlines) == item.title)
        } message: { _ in
            Text("Use up to 120 characters.")
        }
        .confirmationDialog("Remove this project?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { project in
            Button("Remove project", role: .destructive) { apply(.remove(id: project.id), version: editingVersion) }
        } message: { project in Text("Remove \(project.name) from Code projects? The sessions are kept.") }
    }

    private var validProjectName: Bool {
        let name = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name.utf16.count <= 80 && name != renaming?.name
    }

    private func heading(_ title: LocalizedStringKey, inset: Bool = true) -> some View {
        Text(title)
            #if os(macOS)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, inset ? 10 : 0)
            .accessibilityAddTraits(.isHeader)
            #endif
    }

    private func projectGroup(_ project: CodeProjects.Project, state: CodeProjects, groups: SessionGroups) -> some View {
        let children = groups.children[project.id] ?? []
        return DisclosureGroup(isExpanded: Binding(
            get: { expanded.contains(project.id) }, set: { value in
                if value { expanded.insert(project.id) } else { expanded.remove(project.id) }
            })) {
                if children.isEmpty {
                    Text("Choose Move to project from a session’s menu.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                sessionRows(children, groups: groups, group: "folder-" + project.id)
            } label: {
                HStack {
                    Label(project.name, systemImage: project.pinned ? "pin.fill" : "folder")
                        .lineLimit(2).truncationMode(.middle)
                    Spacer()
                    Text("\(children.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel("\(children.count) matching sessions")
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
            editingVersion = state.version
            renaming = project
            projectName = project.name
            naming = true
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
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.item.title).font(.headline)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        Text("\(row.item.repository) · \(row.item.branch)")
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
            .background {
                if row.item.id == selectedID {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.accentColor.opacity(0.16))
                        .padding(.horizontal, -5)
                }
            }
            .padding(.leading, group.hasPrefix("folder-") || group == "archived" ? 16 : 0)
            #else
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

    @ViewBuilder
    private func sessionActions(_ item: CodeSession, state: CodeProjects?, assignment: CodeProjects.Assignment?) -> some View {
        if catalog?.renameSessions == true {
            Button("Rename", systemImage: "pencil") {
                model.renameFailure = nil
                sessionTitle = item.title
                namingSession = item
            }
        }
        if let state {
            if archive && !item.isActive {
                let archived = assignment?.archivedVersion == item.version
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
