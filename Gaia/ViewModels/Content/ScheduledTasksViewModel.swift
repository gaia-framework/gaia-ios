import GaiaSDK
import Combine
import Foundation

@MainActor
final class ScheduledTasksViewModel: ObservableObject {
    @Published private(set) var tasks: [ScheduledTask] = []
    private(set) var upcoming: [ScheduledTask] = []
    @Published private(set) var loading = true
    @Published private(set) var busy = false
    @Published var error: String?
    @Published private(set) var loadError: String?
    @Published private(set) var conversations: [Chat]?
    @Published private(set) var conversationError: String?
    private let service: ScheduledTasksService
    private let conversationService: ConversationService
    private var listGeneration = 0
    private let credentials: OAuthCredentialState
    private let authority: UUID

    init(service: ScheduledTasksService, conversations: ConversationService, credentials: OAuthCredentialState = .shared) {
        self.service = service
        conversationService = conversations
        self.credentials = credentials
        authority = credentials.snapshot().authority
    }

    func refresh() async {
        guard isCurrent else { return }
        listGeneration += 1
        let generation = listGeneration
        do {
            let values = try await service.list()
            guard isCurrent, generation == listGeneration, !Task.isCancelled else { return }
            upcoming = Self.upcomingTasks(in: values)
            tasks = values
            loading = false
            loadError = nil
        } catch {
            guard isCurrent, generation == listGeneration, !Task.isCancelled else { return }
            loading = false
            loadError = "Couldn't load tasks. Pull to refresh and try again."
        }
    }

    static func upcomingTasks(in tasks: [ScheduledTask]) -> [ScheduledTask] {
        tasks.filter { $0.status == "active" }
            .map { (task: $0, date: ScheduledTaskFormatting.date($0.nextTriggerAt) ?? .distantFuture) }
            .sorted { $0.date < $1.date }
            .map(\.task)
    }

    func loadConversations() async {
        guard isCurrent else { return }
        conversationError = nil
        do {
            let values = try await conversationService.fetchChats()
            guard isCurrent, !Task.isCancelled else { return }
            conversations = values
        } catch {
            guard isCurrent, !Task.isCancelled else { return }
            conversationError = "Couldn’t load conversations."
        }
    }

    func save(original: ScheduledTask?, draft: ScheduledTaskDraft) async -> Bool {
        guard !busy, isCurrent else { return false }
        busy = true
        error = nil
        defer { busy = false }

        do {
            _ = try await service.save(original: original, draft: draft)
            guard isCurrent, !Task.isCancelled else { return false }
            await refresh()
            return true
        } catch {
            showMutationError(error)
            return false
        }
    }

    func operate(_ task: ScheduledTask, action: ScheduledTaskOperation) async {
        guard !busy, isCurrent else { return }
        busy = true
        error = nil
        defer { busy = false }

        do {
            try await service.operate(id: task.id, action: action)
            guard isCurrent, !Task.isCancelled else { return }
            await refresh()
        } catch {
            showMutationError(error)
        }
    }

    func history(id: String) async throws -> [ScheduledTaskExecution] {
        guard isCurrent else { throw CancellationError() }
        let values = try await service.executions(id: id)
        guard isCurrent else { throw CancellationError() }
        return values
    }

    private var isCurrent: Bool { credentials.snapshot().authority == authority }

    private func showMutationError(_ error: Error) {
        guard isCurrent, !Task.isCancelled else { return }
        switch error {
        case let validation as ScheduledTaskFailure:
            self.error = validation.localizedDescription
        case let network as NetworkError:
            switch network {
            case .missingBearerToken,
                 .apiError(statusCode: 400..<500, message: _, code: _),
                 .httpError(statusCode: 400..<500, message: _):
                self.error = network.localizedDescription
            default:
                self.error = "Couldn’t confirm the change. Refresh Tasks before trying again."
            }
        default:
            self.error = "Couldn’t confirm the change. Refresh Tasks before trying again."
        }
    }
}
