/// Model and permission choices for a single direct submission. A one-turn
/// debug approval never becomes a session grant through these defaults.
public struct CodeTurnOptions: Sendable {
    public let model: String?
    public let reasoningEffort: CodeReasoning?
    public let allowDebug: Bool
    public let permissions: CodeSession.Permissions?

    public init(
        model: String? = nil, reasoningEffort: CodeReasoning? = nil,
        allowDebug: Bool = false, permissions: CodeSession.Permissions? = nil
    ) {
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.allowDebug = allowDebug
        self.permissions = permissions
    }
}

/// Checkout and delegation choices shared by new text and voice tasks.
/// Only select an agent workspace when the user has approved delegated edits.
public struct CodeTaskWorkspace: Sendable {
    public let expectedBase: String?
    public let delegation: CodeDelegation?
    public let agentWorkspace: CodeAgentWorkspace?

    public init(
        expectedBase: String? = nil, delegation: CodeDelegation? = nil, agentWorkspace: CodeAgentWorkspace? = nil
    ) {
        self.expectedBase = expectedBase
        self.delegation = delegation
        self.agentWorkspace = agentWorkspace
    }
}
