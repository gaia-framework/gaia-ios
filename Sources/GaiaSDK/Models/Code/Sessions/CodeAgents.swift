import Foundation

/// The delegation mode determines how specialists coordinate. Workspace
/// permissions are negotiated separately for each target.
public enum CodeDelegation: String, Encodable, CaseIterable, Sendable {
    case standard, team
}

/// Nil represents advice only and never grants edit access.
public enum CodeAgentWorkspace: String, Encodable, Sendable {
    case shared, isolated
}

extension CodeCapabilities {
    public var supportedDelegation: [CodeDelegation] {
        guard available, canCreate, let delegationModes else { return [] }
        return CodeDelegation.allCases.filter { delegationModes.contains($0.rawValue) }
    }

    public func allowsAgentEdits(targetID: String, delegation: CodeDelegation?) -> Bool {
        guard agentEdits == true, let delegation, supportedDelegation.contains(delegation),
              !targetID.isEmpty,
              let target = targets.first(where: { $0.id.utf8.elementsEqual(targetID.utf8) }) else { return false }
        return target.local != true || localAgentEdits == true
    }

    public func agentWorkspaces(targetID: String, delegation: CodeDelegation?) -> [CodeAgentWorkspace] {
        guard allowsAgentEdits(targetID: targetID, delegation: delegation) else { return [] }
        return sharedAgentEdits == true ? [.shared, .isolated] : [.isolated]
    }

    public func defaultAgentWorkspace(targetID: String, delegation: CodeDelegation?) -> CodeAgentWorkspace? {
        agentWorkspaces(targetID: targetID, delegation: delegation).contains(.shared) ? .shared : nil
    }
}

extension CodeSession.Activity {
    public struct Agent: Identifiable, Decodable, Sendable {
        public let id: String
        public let name: String
        public let task: String
        public let model: String
        public let status: String
        public let updatedAt: String
        public let summary: String?
        public let team: String?
        public let context: Context?
        public let workspace: String?
        public let integration: String?
        public let changes: [Change]?

        public var active: Bool { status == "queued" || status == "running" }
        public var timestamp: Date? { CodeSession.Activity.date(updatedAt) }

        public struct Change: Decodable, Sendable {
            public let path: String
            public let additions: Int
            public let deletions: Int
        }
    }
}

/// Public events from one assignment, oldest first. The cursor points to
/// the preceding page in this same session, activity and agent.
public struct CodeAgentTranscript: Decodable, Sendable {
    public struct Message: Identifiable, Decodable, Sendable, Equatable {
        public enum Role: String, Decodable, Sendable {
            case lead, assistant, tool, status
        }

        public let id: String
        public let role: Role
        public let text: String
        public let at: String

        public var timestamp: Date? { CodeSession.Activity.date(at) }
    }

    public let messages: [Message]
    public let before: String?
}
