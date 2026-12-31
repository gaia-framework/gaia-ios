import Foundation

/// The Assistant supplies the conversation. Only a completed delegation tool
/// result may supply a draft ID. Neither value selects a repository.
public struct CodeChatBinding: Sendable, Hashable {
    public let origin: String
    public let draftID: String?

    public init?(origin: String, draftID: String? = nil) {
        guard !origin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, origin.utf16.count <= 100 else { return nil }
        if let draftID {
            guard draftID.utf8.count == 64, draftID.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { return nil }
        }
        self.origin = origin
        self.draftID = draftID
    }
}

/// Model and permission choices for a single direct submission. A one-turn
/// debug approval never becomes a session grant through these defaults.
public struct CodeTurnOptions: Sendable {
    public let model: String?
    public let reasoningEffort: CodeReasoning?
    public let allowDebug: Bool
    public let permissions: CodeSession.Permissions?
    /// Set only for a foreground send in the task composer. This identifies
    /// the reviewed snapshot, never a grant to publish.
    public let directComposer: Bool
    /// Used only to create a repository task from one personal Assistant chat.
    /// Follow-ups never inherit the origin or the draft's request identifier.
    public let newTaskChat: CodeChatBinding?

    public init(
        model: String? = nil, reasoningEffort: CodeReasoning? = nil,
        allowDebug: Bool = false, permissions: CodeSession.Permissions? = nil,
        directComposer: Bool = false, newTaskChat: CodeChatBinding? = nil
    ) {
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.allowDebug = allowDebug
        self.permissions = permissions
        self.directComposer = directComposer
        self.newTaskChat = newTaskChat
    }
}

/// Checkout and delegation choices shared by new text and voice tasks.
/// Only select an agent workspace when the user has approved delegated edits.
public struct CodeTaskWorkspace: Sendable {
    public let expectedBase: String?
    public let branchName: String?
    public let baseBranch: String?
    /// Scoped client-side validation only. Never sent on the wire.
    private(set) var branchChoices: CodeBranches?
    public let accessMode: CodeTaskAccess?
    /// nil preserves the server's eligible group. [] restricts work to this repository.
    public let additionalTargetIds: [String]?
    public let delegation: CodeDelegation?
    public let agentWorkspace: CodeAgentWorkspace?

    public init(
        expectedBase: String? = nil, branchName: String? = nil,
        delegation: CodeDelegation? = nil, agentWorkspace: CodeAgentWorkspace? = nil,
        baseBranch: String? = nil, accessMode: CodeTaskAccess = .workspace, additionalTargetIds: [String]? = nil
    ) {
        self.expectedBase = expectedBase
        self.branchName = branchName?.isEmpty == false ? branchName : nil
        self.baseBranch = baseBranch
        self.accessMode = accessMode == .workspace ? nil : accessMode
        self.additionalTargetIds = additionalTargetIds
        self.delegation = delegation
        self.agentWorkspace = agentWorkspace
    }

    /// Validate the selected starting branch against a host discovery response.
    /// The catalog is scoped to the repository and never sent with the task.
    public func usingBranchCatalog(_ catalog: CodeBranches?) -> Self {
        var copy = self
        copy.branchChoices = catalog
        return copy
    }
}
