import GaiaSDK
import Foundation
import Combine

@MainActor
final class VoiceConversationHistoryModel: ObservableObject {
    @Published private(set) var sessions: [VoiceSessionSummary] = []
    @Published private(set) var nextCursor: String?
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    private let conversationId: String
    private let service: VoiceService
    private var request: Task<Void, Never>?

    init(conversationId: String, service: VoiceService) {
        self.conversationId = conversationId
        self.service = service
    }

    func load(older: Bool = false) {
        guard !busy else { return }
        let cursor = older ? nextCursor : nil
        busy = true; error = nil
        request = Task {
            defer { busy = false }
            do {
                let page = try await service.sessions(conversationId: conversationId, before: cursor)
                try Task.checkCancellation()
                guard page.sessions.allSatisfy({ $0.conversationId == conversationId }) else {
                    throw VoiceProtocolError.incompatible
                }
                var seen = Set<String>()
                sessions = (older ? sessions + page.sessions : page.sessions).filter { seen.insert($0.sessionId).inserted }
                nextCursor = page.nextCursor
            } catch is CancellationError { /* Cancellation needs no error message. */ }
            catch { if !Task.isCancelled { self.error = "Call history is temporarily unavailable." } }
        }
    }

    func dispose() { request?.cancel(); request = nil }
}
