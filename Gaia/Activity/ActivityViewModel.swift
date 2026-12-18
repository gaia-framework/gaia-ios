import GaiaSDK
import SwiftUI

@MainActor
final class ActivityViewModel: ObservableObject {
    @Published private(set) var capabilities: DelegationCapabilities?
    @Published private(set) var items: [ActivityItem] = []
    @Published private(set) var page: ActivityPage?
    @Published private(set) var sources: [InsightSource] = []
    @Published private(set) var loading = false
    @Published private(set) var changingPolicy = false
    @Published private(set) var issue: String?
    @Published private(set) var moreIssue: String?
    private var seenCursors = Set<String>()
    private var sectionShown: ActivitySection?
    private var generation = UUID()
    private var destinationRequest = UUID()
    private let services: any ActivityServices
    private let authority = OAuthCredentialState.shared.currentAuthority
    private let profile = ServerProfile.current

    init(services: any ActivityServices) {
        self.services = services
    }

    var current: Bool { authority == OAuthCredentialState.shared.currentAuthority && profile == ServerProfile.current }

    func clear(keepingPolicy: Bool = false) {
        generation = UUID()
        destinationRequest = UUID()
        items = []
        page = nil
        sources = []
        if !keepingPolicy || !current { capabilities = nil }
        issue = nil
        moreIssue = nil
        sectionShown = nil
        seenCursors.removeAll()
        loading = false
    }

    func toggleFreeze(_ reviewed: DelegationCapabilities) async {
        guard reviewed.canManagePolicy, let frozen = reviewed.frozen else { return }
        await updatePolicy(reviewed) {
            try await services.activity.setFrozen(!frozen, policy: reviewed)
        }
    }

    func setLimits(_ reviewed: DelegationCapabilities, daily: Int?, contextAllowed: Bool) async {
        await updatePolicy(reviewed) {
            try await services.activity.setLimits(ownerDailyLimit: daily, contextAllowed: contextAllowed, policy: reviewed)
        }
    }

    private func updatePolicy(_ reviewed: DelegationCapabilities,
                              change: () async throws -> DelegationCapabilities) async {
        guard current, !changingPolicy else { return }
        guard reviewed.policyRevision == capabilities?.policyRevision else {
            issue = "Your controls changed on another device. Review them again."
            return
        }
        let token = generation
        changingPolicy = true
        defer { changingPolicy = false }
        do {
            let updated = try await change()
            guard current else { clear(); return }
            guard generation == token else { return }
            capabilities = updated
            issue = nil
        } catch {
            guard current else { clear(); return }
            guard generation == token else { return }
            if ActivityProblem.denied(error) { clear() }
            issue = ActivityProblem.message(error, writing: true)
        }
    }

    func load(_ section: ActivitySection, more: Bool = false) async {
        guard current else { clear(); return }
        guard !changingPolicy, !Task.isCancelled else { return }
        let cursor = more ? page?.nextCursor : nil
        guard !more || (!loading && cursor != nil && section == sectionShown) else { return }
        let token = UUID()
        generation = token
        loading = true
        defer { if token == generation { loading = false } }
        do {
            if !more {
                let access = try await services.activity.capabilities()
                guard current, !Task.isCancelled, token == generation else { return }
                guard access.enabled else {
                    clear()
                    issue = "Activity isn’t available on this server."
                    return
                }
                if (access.policyRevision ?? 0) >= (capabilities?.policyRevision ?? 0) || !access.canManagePolicy {
                    capabilities = access
                }
            }
            let response = try await services.activity.list(section, after: cursor)
            guard current, !Task.isCancelled, token == generation else { return }
            var consumed = more ? seenCursors : []
            if let cursor { consumed.insert(cursor) }
            if let next = response.nextCursor, next.isEmpty || consumed.contains(next) {
                // A bad continuation should not disable already verified rows or the controls.
                let message = "The server repeated a page. Refresh to check for newer activity."
                if more { moreIssue = message } else { issue = message }
                return
            }
            items = Self.combine(more ? items : [], response.items)
            page = response
            sectionShown = section
            seenCursors = consumed
            moreIssue = nil
            issue = nil
        } catch {
            guard current, !Task.isCancelled, token == generation else { return }
            if ActivityProblem.denied(error) {
                clear()
            } else if more {
                moreIssue = ActivityProblem.message(error)
                return
            }
            issue = ActivityProblem.message(error)
        }
    }

    /// A row can move between pages as the worker records a newer revision.
    static func combine(_ current: [ActivityItem], _ next: [ActivityItem]) -> [ActivityItem] {
        var result = current
        var positions = Dictionary(uniqueKeysWithValues: current.enumerated().map { ($0.element.id, $0.offset) })
        for item in next {
            if let index = positions[item.id] {
                if item.revision > result[index].revision { result[index] = item }
            } else {
                positions[item.id] = result.count
                result.append(item)
            }
        }
        return result
    }

    func destinations() async {
        guard current, capabilities != nil, !Task.isCancelled else { return }
        // Page requests can overlap this catalog. Only a newer catalog or clear invalidates it.
        let token = UUID()
        destinationRequest = token
        let list = try? await services.activity.destinations()
        guard current, token == destinationRequest, !Task.isCancelled else { return }
        sources = list ?? []
    }
}
