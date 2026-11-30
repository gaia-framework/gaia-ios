import GaiaSDK
import Foundation
import Combine

/// Supplementary metadata has its own cancellation/retry boundary and never drives chat recovery.
@MainActor
final class ConversationRunsViewModel: ObservableObject {
    @Published private(set) var runs: [RunDTO] = []

    private let service: any RunStatusServing
    private let delay: @Sendable () async throws -> Void
    private var conversationId: String?
    private var knownRuns: [String: RunDTO] = [:]
    private var unresolvedIds = Set<String>()
    private var failures: [String: Int] = [:]
    private var settledRunStatuses: [String: RunStatus] = [:]
    private var finalizationAttempts: [String: Int] = [:]
    private var latestMessageSequence: Int?
    private var hydrated = false
    private var hydrationFailures = 0
    private var observation: Task<Void, Never>?
    private var generation = UUID()

    init(service: any RunStatusServing, delay: @escaping @Sendable () async throws -> Void = {
        try await Task.sleep(nanoseconds: 2_000_000_000)
    }) {
        self.service = service
        self.delay = delay
    }

    deinit { observation?.cancel() }

    func observe(conversationId: String?, activeRunId: String?, settledRunStatuses: [String: RunStatus] = [:],
                 latestMessageSequence: Int? = nil) {
        cancelObservation()
        if self.conversationId != conversationId {
            self.conversationId = conversationId
            self.latestMessageSequence = nil
            knownRuns = [:]
            unresolvedIds = []
            hydrated = false
            finalizationAttempts = [:]
            runs = []
        }
        guard let conversationId else { return }
        // Persisted history can gain completed Runs from another client without an active Run transition.
        if self.latestMessageSequence != latestMessageSequence {
            self.latestMessageSequence = latestMessageSequence
            hydrated = false
        }
        self.settledRunStatuses = settledRunStatuses
        // A foreground/navigation/Run transition grants a fresh bounded retry budget.
        failures = [:]
        hydrationFailures = 0
        if let activeRunId, knownRuns[activeRunId] == nil { unresolvedIds.insert(activeRunId) }
        // A fast completion can arrive before observation sees its active ID.
        unresolvedIds.formUnion(settledRunStatuses.keys.filter { knownRuns[$0] == nil })
        let generation = generation
        let delay = delay
        observation = Task { [weak self] in
            while !Task.isCancelled {
                guard await self?.refresh(conversationId: conversationId, generation: generation) == true else { return }
                // Do not retain this model across the periodic wait.
                do { try await delay() } catch { return }
            }
        }
    }

    private func refresh(conversationId: String, generation: UUID) async -> Bool {
        guard isCurrent(generation) else { return false }
        if !hydrated && hydrationFailures < 3 {
            do {
                let history = try await service.listConversationRuns(conversationId: conversationId)
                guard isCurrent(generation) else { return false }
                hydrated = true
                merge(history, conversationId: conversationId)
            } catch {
                guard isCurrent(generation) else { return false }
                hydrationFailures += 1
            }
        }
        let ids = Set(knownRuns.values.filter(\.isActive).map(\.id)).union(unresolvedIds)
            .filter { shouldRefresh($0) }.sorted()
        for id in ids {
            guard isCurrent(generation) else { return false }
            if settledRunStatuses[id] != nil { finalizationAttempts[id, default: 0] += 1 }
            do {
                let run = try await service.getRun(id)
                guard isCurrent(generation) else { return false }
                guard run.id == id, run.conversationId == conversationId else {
                    failures[id, default: 0] += 1
                    continue
                }
                merge([run], conversationId: conversationId)
                failures[id] = 0
            } catch {
                guard isCurrent(generation) else { return false }
                failures[id, default: 0] += 1
            }
        }
        let needsHistory = !hydrated && hydrationFailures < 3
        let needsActive = knownRuns.values.contains { $0.isActive && shouldRefresh($0.id) }
            || unresolvedIds.contains { shouldRefresh($0) }
        return needsHistory || needsActive
    }

    func suspend() {
        cancelObservation()
        // Reconcile once on return, retaining existing rows while the request is in flight.
        // Run transitions within an uninterrupted observation do not relist finished history.
        hydrated = false
    }

    private func cancelObservation() {
        generation = UUID()
        observation?.cancel()
        observation = nil
    }

    private func isCurrent(_ generation: UUID) -> Bool {
        generation == self.generation && !Task.isCancelled
    }

    private func shouldRefresh(_ id: String) -> Bool {
        failures[id, default: 0] < 3 && (settledRunStatuses[id] == nil || finalizationAttempts[id, default: 0] < 3)
    }

    private func merge(_ updates: [RunDTO], conversationId: String) {
        for run in updates where run.conversationId == conversationId {
            // Ignore a stale active response after a persisted terminal snapshot.
            if knownRuns[run.id]?.isActive == false && run.isActive { continue }
            knownRuns[run.id] = run
            unresolvedIds.remove(run.id)
        }
        runs = knownRuns.values.sorted { ($0.createdAt ?? "", $0.id) < ($1.createdAt ?? "", $1.id) }
    }
}
