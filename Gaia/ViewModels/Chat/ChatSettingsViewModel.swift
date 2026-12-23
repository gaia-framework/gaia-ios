import GaiaSDK
import Combine
import SwiftUI

@MainActor final class ChatSettingsViewModel: ObservableObject {
    @Published var chatId: String?
    @Published private(set) var fresh: Bool?
    @Published private(set) var workUpdates: WorkUpdates?
    @Published private(set) var savingFresh = false
    @Published private(set) var freshError: String?
    @Published var instructions = ""
    @Published var assistant: Assistant?
    @Published private(set) var assistantId: String?
    @Published private(set) var projectId: String?
    @Published private(set) var delegation: DelegationSettings?
    @Published private(set) var delegationResolved = false
    @Published private(set) var isSavingDelegation = false
    @Published var errorMessage: String?
    @Published var isLoading = false
    private let conversations: ConversationPolicyServing
    private let assistants: AssistantPolicyServing
    private var revision = UUID()
    var effectiveDelegationEnabled: Bool { delegation?.enabled ?? assistant?.delegation?.enabled ?? false }
    var canEditMemory: Bool { fresh != nil && !isLoading && !isSavingDelegation && !savingFresh }
    var canEditDelegation: Bool { delegationResolved && !isLoading && !isSavingDelegation && !savingFresh }

    convenience init(
        services: ServiceBundle, chatId: String?, initialChat: Chat? = nil, initialAssistant: Assistant? = nil
    ) {
        self.init(
            conversations: services.conversationService, assistants: services.assistantService,
            chatId: chatId, initialChat: initialChat, initialAssistant: initialAssistant)
    }
    init(
        conversations: ConversationPolicyServing, assistants: AssistantPolicyServing, chatId: String?,
        initialChat: Chat? = nil, initialAssistant: Assistant? = nil, loadImmediately: Bool = true
    ) {
        self.chatId = chatId
        self.conversations = conversations
        self.assistants = assistants
        instructions = initialChat?.instructions ?? ""
        assistant = initialAssistant
        projectId = initialChat?.projectId
        delegation = initialChat?.delegation
        assistantId = initialChat?.assistantId ?? initialAssistant?.id
        if loadImmediately { fetchChatSettings() }
    }
    func fetchChatSettings() { Task { await reload() } }
    func reload() async {
        guard let id = chatId, !id.isEmpty else {
            errorMessage = "Chat unavailable"
            return
        }
        revision = UUID()
        let expected = revision
        isLoading = true
        fresh = nil
        workUpdates = nil
        freshError = nil
        delegationResolved = false
        errorMessage = nil
        defer { if revision == expected { isLoading = false } }
        do {
            let chat = try await conversations.fetchChat(chatId: id)
            guard chat.id == id else { throw NetworkError.invalidResponse }
            guard revision == expected, chatId == id, !Task.isCancelled else { return }
            fresh = chat.fresh
            workUpdates = chat.workUpdates
            var inherited: Assistant?
            if let assistantId = chat.assistantId, chat.delegation == nil {
                inherited = try await assistants.getAssistant(id: assistantId)
                guard inherited?.id == assistantId else { throw NetworkError.invalidResponse }
            }
            guard revision == expected, chatId == id, !Task.isCancelled else { return }
            instructions = chat.instructions ?? ""
            projectId = chat.projectId
            delegation = chat.delegation
            assistantId = chat.assistantId
            if let inherited {
                assistant = inherited
            } else if assistant?.id != chat.assistantId {
                assistant = nil
            }
            delegationResolved = true
            DelegationWriteState.clear(chatId: id)
        } catch {
            if revision == expected {
                errorMessage = "The current setting is unavailable. Refresh before changing it or sending."
            }
        }
    }
    func saveFresh(_ value: Bool) async {
        guard canEditMemory, let id = chatId else { return }
        savingFresh = true
        VoiceSessionManager.policyChanging(in: id)
        defer { savingFresh = false }
        var uncertain = false
        do { try await conversations.updateFresh(chatId: id, fresh: value) }
        catch { uncertain = true }
        guard chatId == id else { return }
        await reload()
        guard chatId == id else { return }
        if fresh == nil {
            freshError = "Couldn’t check this chat’s memory setting. Refresh to try again."
        } else if fresh != value {
            freshError = "The change didn’t take effect. Try again."
        } else if uncertain {
            freshError = "The save was interrupted. GAIA confirmed the setting shown here."
        }
    }

    func saveWorkUpdates(_ value: WorkUpdates) async {
        guard canEditMemory, fresh == false, let workUpdates, value != workUpdates, let id = chatId else { return }
        savingFresh = true
        VoiceSessionManager.policyChanging(in: id)
        defer { savingFresh = false }
        // A lost write acknowledgement must never cause a second change. Read the canonical value once.
        do { try await conversations.updateWorkUpdates(chatId: id, workUpdates: value) }
        catch { /* Resolve the outcome with the read below. */ }
        guard chatId == id else { return }
        await reload()
        guard chatId == id else { return }
        if self.workUpdates != value {
            freshError = "Couldn’t confirm this chat’s work updates. Refresh and check the setting."
        }
    }

    func saveDelegation(_ value: DelegationSettings?) async {
        guard canEditDelegation, let id = chatId else { return }
        isSavingDelegation = true
        delegationResolved = false
        revision = UUID()
        DelegationWriteState.mark(chatId: id)
        var uncertain = false
        defer { isSavingDelegation = false }
        do { try await conversations.updateDelegation(chatId: id, delegation: value) } catch {
            uncertain = true
        }
        guard chatId == id else { return }
        // Recover after both acknowledgement and uncertainty; never blindly restore the old toggle.
        await reload()
        guard chatId == id, delegationResolved else { return }
        if value?.usesTeam == true && delegation != value {
            errorMessage = "The selected team wasn’t saved. Check the current delegation setting."
        } else if uncertain {
            errorMessage = "Save was not confirmed. The displayed current value was recovered from GAIA."
        }
    }
}
