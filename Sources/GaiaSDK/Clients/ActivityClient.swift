import Foundation

/// Owner-only Activity. Revision checks and request identifiers belong to the decision,
/// never to an automatic HTTP retry. A session change invalidates this client.
public struct ActivityClient: Sendable {
    let api: GaiaClient
    let verify: (@Sendable () throws -> Void)?

    public init(api: GaiaClient) {
        self.api = api
        verify = api.captureSession()
    }

    public func capabilities() async throws -> DelegationCapabilities {
        try await request(.getDelegationCapabilities)
    }

    /// Fetch only when the owner opens the personal calendar picker.
    public func appointments() async throws -> DelegationAppointments {
        let result: DelegationAppointments = try await request(.listDelegationAppointments)
        guard result.items.allSatisfy(\.validReference),
              Set(result.items.map(\.id)).count == result.items.count else { throw NetworkError.invalidResponse }
        return result
    }

    /// Passing nil explicitly restores the deployment limit. Freezing remains a separate decision.
    public func setLimits(ownerDailyLimit: Int?, contextAllowed: Bool,
                          policy: DelegationCapabilities) async throws -> DelegationCapabilities {
        struct Change: Encodable {
            let frozen: Bool
            let revision: Int
            let ownerDailyLimit: Int?
            let contextAllowed: Bool

            enum CodingKeys: String, CodingKey { case frozen, revision, ownerDailyLimit, contextAllowed }
            func encode(to encoder: Encoder) throws {
                var fields = encoder.container(keyedBy: CodingKeys.self)
                try fields.encode(frozen, forKey: .frozen)
                try fields.encode(revision, forKey: .revision)
                try fields.encode(ownerDailyLimit, forKey: .ownerDailyLimit)
                try fields.encode(contextAllowed, forKey: .contextAllowed)
            }
        }
        guard policy.enabled, let frozen = policy.frozen, let revision = policy.policyRevision,
              let limit = policy.dailyChangeLimit, limit >= 0, (0...limit).contains(ownerDailyLimit ?? limit),
              policy.contextAllowed != nil else { throw NetworkError.invalidResponse }
        let body = try api.encode(Change(frozen: frozen, revision: revision,
                                         ownerDailyLimit: ownerDailyLimit, contextAllowed: contextAllowed))
        let response: DelegationCapabilities = try await request(.setDelegationPolicy, body: body)
        guard response.frozen == frozen, response.contextAllowed == contextAllowed,
              response.ownerDailyLimit == ownerDailyLimit, (response.policyRevision ?? -1) > revision
        else { throw NetworkError.invalidResponse }
        return response
    }

    /// Freeze new approvals across devices. Monitoring and reconciliation can continue.
    public func setFrozen(_ frozen: Bool, policy: DelegationCapabilities) async throws -> DelegationCapabilities {
        struct Change: Encodable {
            let frozen: Bool
            let revision: Int
        }
        guard policy.canManagePolicy, let revision = policy.policyRevision, policy.frozen != frozen else {
            throw NetworkError.invalidResponse
        }
        let body = try api.encode(Change(frozen: frozen, revision: revision))
        let response: DelegationCapabilities = try await request(.setDelegationPolicy, body: body)
        guard response.frozen == frozen, (response.policyRevision ?? -1) > revision else {
            throw NetworkError.invalidResponse
        }
        return response
    }

    public func summary() async throws -> ActivitySummary {
        try await request(.getActivitySummary)
    }

    public func list(_ section: ActivitySection = .now, after cursor: String? = nil) async throws -> ActivityPage {
        var query = [URLQueryItem(name: "section", value: section.rawValue), .init(name: "limit", value: "30")]
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        return try await request(.listActivity, query: query)
    }

    public func detail(_ id: String) async throws -> Delegation {
        let response: Delegation = try await request(.getDelegation(id: id))
        guard response.id == id else { throw NetworkError.invalidResponse }
        return response
    }

    /// Preview only. Starting an assignment is a separate, explicit owner decision.
    public func propose(_ draft: DelegationDraft) async throws -> Delegation {
        if let cap = draft.changeLimit, !(0...16).contains(cap) { throw NetworkError.invalidResponse }
        let response: Delegation = try await request(.proposeDelegation, body: api.encode(draft))
        guard response.item.status == "proposed", response.permission == draft.permission.rawValue,
              draft.changeLimit == nil || response.changeLimit == draft.changeLimit,
              response.item.projectId == draft.projectId, response.item.assistantId == draft.assistantId,
              response.goalId == draft.goalId, response.replaces == draft.replaces
        else { throw NetworkError.invalidResponse }
        return response
    }

    /// Supply the same requestID only when resolving the exact same decision.
    public func decide(_ command: DelegationCommand, on assignment: Delegation,
                       requestID: UUID) async throws -> Delegation {
        struct Decision: Encodable {
            let proposalId: String?
            let command: DelegationCommand?
            let revision: Int
            let requestId: UUID
        }
        guard assignment.commands.contains(command) else { throw NetworkError.invalidResponse }
        let start = command == .start
        let payload = Decision(proposalId: start ? assignment.id : nil, command: start ? nil : command,
                               revision: assignment.item.revision, requestId: requestID)
        let operation: GaiaOperation = start ? .startDelegation : try .commandDelegation(id: assignment.id)
        let response: Delegation = try await request(operation, body: api.encode(payload))
        guard response.item.scope == assignment.item.scope, response.id == assignment.id else {
            throw NetworkError.invalidResponse
        }
        return response
    }

    public func handoff(_ assignment: Delegation) async throws -> ActivityHandoff {
        try await request(.shareDelegation, body: api.encode(["assignmentId": assignment.id]))
    }

    public func claim(code: String) async throws -> Delegation {
        try await request(.claimDelegation, body: api.encode(["code": code]))
    }

    public func revoke(code: String) async throws -> Bool {
        struct Response: Decodable { let revoked: Bool }
        let response: Response = try await request(.revokeDelegation, body: api.encode(["code": code]))
        return response.revoked
    }

    func request<T: Decodable>(_ operation: GaiaOperation, query: [URLQueryItem] = [],
                               body: Data? = nil) async throws -> T {
        try verify?()
        guard operation.access == .bearer else { throw NetworkError.missingBearerToken }
        let (data, _) = try await api.perform(operation, query: query, body: body)
        try verify?()
        return try api.decode(T.self, from: data)
    }
}
