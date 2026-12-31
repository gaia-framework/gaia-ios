import GaiaSDK
import Foundation

extension NetworkError {
    var definitivelyRejectedComputerOperation: Bool {
        switch self {
        case .apiError(400, _, "computer_invalid_request"), .apiError(404, _, "computer_not_found"):
            return true
        case .apiError(409, _, let code):
            switch code {
            case "computer_conflict", "computer_operation_conflict", "computer_has_workspaces",
                 "workspace_profile_invalid", "workspace_profile_unavailable", "workspace_profile_disabled", "workspace_profile_changed":
                return true
            default:
                return false
            }
        default:
            return false
        }
    }
}

enum DesktopBindingError: LocalizedError {
    case inactive, replaced

    var errorDescription: String? {
        switch self {
        case .inactive: return "This workspace has no active desktop."
        case .replaced: return "This workspace has changed. Reopen its current desktop from Computers."
        }
    }
}

final class ComputersService: ComputersClient, @unchecked Sendable {
    let api: APIClient
    let authority: UUID
    private let credentials: OAuthCredentialState
    init(api: APIClient, credentials: OAuthCredentialState = .shared) {
        self.api = api
        self.credentials = credentials
        let expected = credentials.currentAuthority
        authority = expected
        super.init(client: api) {
            guard credentials.currentAuthority == expected else { throw OAuthCredentialState.Failure.obsolete }
        }
    }
    var authorizationLost: Bool { credentials.currentAuthority != authority }


    func desktopBinding(workspace: String, viewId: String, parent: String?, generation: Int?) async throws -> DesktopViewBinding {
        try checkAuthority()
        let info = try await self.workspace(workspace)
        guard info.canWatch, info.gui == true else { throw DesktopBindingError.inactive }
        guard let currentGeneration = info.generation, currentGeneration > 0,
              let currentParent = info.parentRunId, !currentParent.isEmpty else { throw NetworkError.invalidResponse }
        guard parent == nil || currentParent == parent, generation == nil || generation == currentGeneration else {
            throw DesktopBindingError.replaced
        }
        return DesktopViewBinding(viewId: viewId, generation: currentGeneration, parentRunId: currentParent)
    }

    private func operationPrefix(owner: String) -> String {
        "gaia.computer.operation.\(api.apiRoot).\(owner)."
    }

    struct DeletedRecord: Identifiable {
        let id: String
        let owner: String
        let operation: Operation
    }

    @MainActor func pendingDeletions(outside computers: [ExecutionComputer]) async throws -> [DeletedRecord] {
        let keys = UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasPrefix("gaia.computer.operation."+api.apiRoot+".") }
        guard !keys.isEmpty else { return [] }
        let owner = try await api.users.currentAccountID()
        try checkAuthority()
        let prefix = operationPrefix(owner: owner)
        let visible = Set(computers.map(\.id))
        return try keys.filter { $0.hasPrefix(prefix) }.compactMap { key in
            let id = String(key.dropFirst(prefix.count))
            guard !visible.contains(id), let op = try pending(key: key), op.action == "delete" else { return nil }
            return DeletedRecord(id: id, owner: owner, operation: op)
        }
    }

    func pending(_ computer: ExecutionComputer) throws -> Operation? {
        try pending(key: operationPrefix(owner: computer.userId) + computer.id)
    }

    private func pending(key: String) throws -> Operation? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try JSONDecoder().decode(Operation.self, from: data)
    }

    @MainActor func operate(_ action: String, on computer: ExecutionComputer) async throws {
        try checkAuthority()
        let original = try pending(computer) ?? Operation(action: action, operationId: UUID().uuidString.lowercased())
        guard original.action == action else { throw NetworkError.invalidResponse }
        let key = operationPrefix(owner: computer.userId) + computer.id
        UserDefaults.standard.set(try JSONEncoder().encode(original), forKey: key)
        try await submit(original, id: computer.id, owner: computer.userId)
    }

    @MainActor func retryDeletion(_ record: DeletedRecord) async throws {
        try checkAuthority()
        let key = operationPrefix(owner: record.owner) + record.id
        guard let saved = try pending(key: key), saved.action == "delete", saved.operationId == record.operation.operationId else {
            throw NetworkError.invalidResponse
        }
        try await submit(saved, id: record.id, owner: record.owner)
    }

    @MainActor private func submit(_ original: Operation, id: String, owner: String) async throws {
        let key = operationPrefix(owner: owner) + id
        do {
            try await submitOperation(original, computerId: id, owner: owner)
        } catch let error as NetworkError where error.definitivelyRejectedComputerOperation {
            try clearPending(original, key: key)
            throw error
        }
        try clearPending(original, key: key)
    }

    @MainActor private func clearPending(_ original: Operation, key: String) throws {
        guard try pending(key: key)?.operationId == original.operationId else { return }
        UserDefaults.standard.removeObject(forKey: key)
    }
}
