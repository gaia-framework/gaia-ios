import Foundation
import GaiaSDK

/// The standalone sidebar owns search and status filters. Embedded lists
/// can keep their own filters and send an already selected page of sessions.
public enum CodeSessionListMode {
    case embedded
    case sidebar(search: String)

    var isSidebar: Bool {
        if case .sidebar = self { return true }
        return false
    }

    var query: String {
        guard case .sidebar(let search) = self else { return "" }
        return search.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum SessionStatusFilter {
    case active, attention
}

extension CodeProjects.Assignment {
    func archives(_ session: CodeSession) -> Bool {
        !session.isActive && archivedVersion == session.version
    }
}

extension CodeProjects {
    // The SDK validates unique assignment IDs when loading.
    fileprivate var assignmentsBySession: [String: Assignment] {
        Dictionary(uniqueKeysWithValues: items.map { ($0.sessionId, $0) })
    }

    /// Keep embedded filters in sync with the organizer, including when new work
    /// supersedes the version that was archived.
    public func unarchivedSessions(in sessions: [CodeSession]) -> [CodeSession] {
        let assignments = assignmentsBySession
        return sessions.filter { assignments[$0.id]?.archives($0) != true }
    }
}

/// Scope every section to the same page and query. The full assignment list
/// still supplies move destinations when a folder is hidden by the search.
struct SessionGroups {
    let state: CodeProjects?
    let assignments: [String: CodeProjects.Assignment]
    let folders: [String: CodeProjects.Project]
    let query: String
    private(set) var projects = [CodeProjects.Project]()
    private(set) var pinnedProjects = [CodeProjects.Project]()
    private(set) var pinned = [CodeSession]()
    private(set) var recent = [CodeSession]()
    private(set) var archived = [CodeSession]()
    private(set) var children = [String: [CodeSession]]()
    private(set) var active = [CodeSession]()
    private(set) var attention = [CodeSession]()
    private(set) var repositoryCounts = [String: Int]()

    var hasResults: Bool {
        !recent.isEmpty || !pinned.isEmpty || !archived.isEmpty || !projects.isEmpty || !pinnedProjects.isEmpty
    }

    init(items: [CodeSession], state: CodeProjects?, archive: Bool, showProjects: Bool,
         mode: CodeSessionListMode = .embedded) {
        self.state = state
        query = mode.query
        assignments = state?.assignmentsBySession ?? [:]
        folders = Dictionary(uniqueKeysWithValues: (state?.projects ?? []).map { ($0.id, $0) })
        for item in CodeSessionsClient.latestSessions(items) {
            let assignment = assignments[item.id]
            let project = assignment?.projectId.flatMap { folders[$0] }
            guard matches(item, project: project?.name) else { continue }
            if archive && assignment?.archives(item) == true {
                archived.append(item)
                continue
            }
            if assignment?.pinned == true { pinned.append(item) }
            if mode.isSidebar || assignment?.pinned != true { recent.append(item) }
            if showProjects, let project { children[project.id, default: []].append(item) }
            if mode.isSidebar { classify(item) }
        }
        if mode.isSidebar, query.isEmpty { groupDelegatedTasks() }
        if showProjects { organizeFolders(sidebar: mode.isSidebar) }
    }

    /// Only hide children of visible roots. Search, pinned items, projects and
    /// status filters retain direct access, including when a parent is archived.
    private mutating func groupDelegatedTasks() {
        let parents = Set(recent.filter { $0.parentTaskId == nil }.map { Data($0.id.utf8) })
        var counts = [String: Int]()
        recent.removeAll { item in
            guard let parent = item.parentTaskId, parents.contains(Data(parent.utf8)) else { return false }
            counts[parent, default: 1] += 1
            return !item.needsAttention
        }
        for item in recent {
            if let tasks = item.relatedTasks, !tasks.isEmpty {
                counts[item.id] = max(counts[item.id, default: 1], 1 + tasks.count)
            }
        }
        repositoryCounts = counts
    }

    private mutating func classify(_ item: CodeSession) {
        if item.isActive { active.append(item) }
        if item.needsAttention(in: assignments[item.id]) { attention.append(item) }
    }

    private mutating func organizeFolders(sidebar: Bool) {
        for folder in state?.projects ?? [] {
            guard query.isEmpty || children[folder.id] != nil || folder.name.localizedStandardContains(query)
            else { continue }
            if folder.pinned { pinnedProjects.append(folder) } else { projects.append(folder) }
        }
        if !sidebar {
            projects = pinnedProjects + projects
            pinnedProjects.removeAll()
        }
    }

    private func matches(_ item: CodeSession, project: String?) -> Bool {
        if query.isEmpty { return true }
        if query.first == "#", query.count > 1, item.id.localizedStandardContains(String(query.dropFirst())) {
            return true
        }
        return [item.title, item.repository, item.branch, item.host, item.model, project ?? ""]
            .contains { $0.localizedStandardContains(query) }
    }
}
