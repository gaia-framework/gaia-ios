import Foundation
import GaiaSDK

struct ChatCodeScope: Hashable {
    let authority: UUID
    let origin: String?
}

/// These are private to a single open chat. They are never inherited from
/// global tool defaults, carried into a project, or restored for another login.
struct ChatCodeTools: Equatable {
    private static let draft = "prepare_code_task"
    private static let lists = ["list_code_targets", "list_code_tasks"]
    private static let mutations = ["start_code_task", "continue_code_task", "stop_code_task"]
    private static let results = ["get_code_task_status", "get_code_task_results"]
    // A saved confirmation-mode selection must never authorize automatic execution.
    private static let automaticMutations = mutations.map { $0 + "_automatic" }
    static let names = Set([draft] + lists + mutations + automaticMutations + results)
    private var authority: UUID?
    private var canSuggest = false
    private var canManage = false
    private var policy: String?
    var suggestions = false
    var tasks = false

    mutating func reconcile(_ catalog: CodeCapabilities?, authority: UUID) {
        if self.authority != authority || catalog?.available != true || catalog?.canCreate != true {
            self = Self()
        }
        self.authority = authority
        canSuggest = catalog?.available == true && catalog?.canCreate == true && catalog?.chatDelegation == true
        canManage = catalog?.available == true && catalog?.canCreate == true && catalog?.chatTasks == true
        if !canSuggest { suggestions = false }
        if !canManage || policy != catalog?.chatTaskPolicy { tasks = false }
        policy = catalog?.chatTaskPolicy
    }

    func enabled(for authority: UUID) -> [String] {
        guard self.authority == authority else { return [] }
        let drafts = canSuggest && suggestions ? [Self.draft] : []
        guard canManage && tasks else { return drafts }
        let actions = policy == "automatic" ? Self.automaticMutations : Self.mutations
        return drafts + Self.lists + actions + Self.results
    }
}

struct ChatCodeTask: Equatable {
    let binding: CodeChatBinding
    let text: String

    /// Scan only the most recent Assistant turn. Tool output may supply a
    /// draft, but never the destination, model, permissions or an instruction to run.
    static func latest(in messages: [ChatMessage], origin: String?) -> Self? {
        guard let origin else { return nil }
        for message in messages.reversed() {
            if message.isUser { break }
            guard message.isAssistantRole, !message.isIncomplete, !message.isRunCancelled else { continue }
            for item in message.content.reversed() {
                guard item.type == "tool_invocation", item.toolId == "gaiaCodeDelegation",
                      item.functionName == "prepare_code_task", item.status == "completed",
                      let result = item.displayResult?.objectValue?["value"]?.objectValue,
                      result["status"] == .string("draft"),
                      let id = result["id"]?.stringValue, let binding = CodeChatBinding(origin: origin, draftID: id),
                      let task = result["task"]?.stringValue, task.utf16.count <= 1500,
                      !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                return Self(binding: binding, text: task)
            }
        }
        return nil
    }
}
