import GaiaSDK
import Combine
import SwiftUI

@MainActor final class ChatSettingsViewModel: ObservableObject {
    @Published var chatId: String?
    @Published private(set) var fresh: Bool?
    @Published private(set) var savingFresh = false
    @Published private(set) var freshError: String?
    @Published var instructions = ""
    @Published var assistant: Assistant?
    @Published private(set) var assistantId: String?
    @Published private(set) var delegation: DelegationSettings?
    @Published private(set) var delegationResolved = false
    @Published private(set) var isSavingDelegation = false
    @Published var errorMessage: String?
    @Published var isLoading = false
    private let conversations: ConversationPolicyServing
    private let assistants: AssistantPolicyServing
    private var revision = UUID()
    var effectiveDelegationEnabled: Bool { delegation?.enabled ?? assistant?.delegation?.enabled ?? false }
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
        freshError = nil
        delegationResolved = false
        errorMessage = nil
        defer { if revision == expected { isLoading = false } }
        do {
            let chat = try await conversations.fetchChat(chatId: id)
            guard chat.id == id else { throw NetworkError.invalidResponse }
            guard revision == expected, chatId == id, !Task.isCancelled else { return }
            fresh = chat.fresh
            var inherited: Assistant?
            if let assistantId = chat.assistantId, chat.delegation == nil {
                inherited = try await assistants.getAssistant(id: assistantId)
                guard inherited?.id == assistantId else { throw NetworkError.invalidResponse }
            }
            guard revision == expected, chatId == id, !Task.isCancelled else { return }
            instructions = chat.instructions ?? ""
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
        guard !savingFresh, !isLoading, !isSavingDelegation, fresh != nil, let id = chatId else { return }
        savingFresh = true
        if value { NotificationCenter.default.post(name: .gaiaInsightPolicyChanged, object: nil) }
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
        if uncertain, delegationResolved {
            errorMessage = "Save was not confirmed. The displayed current value was recovered from GAIA."
        }
    }
}
