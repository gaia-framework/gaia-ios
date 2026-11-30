import Foundation

/// Optional connection-owned renewal. Proofs are memory-only and never become API credentials.
actor WebSocketRenewalClient {
    struct Grant: Decodable, Sendable { let grant: String; let expiresAt: Double }
    enum Failure: Error { case expired, unavailable }
    struct Timing: Sendable {
        var exchangeTimeout: UInt64 = 10_000_000_000
        var retryDelay: UInt64 = 2_000_000_000
        var acknowledgmentDelay: UInt64 = 3_000_000_000
    }
    private struct Challenge: Decodable, Equatable {
        let connectionId: String; let revision: Int; let expiresAt: Double; let challenge: String
        var valid: Bool {
            !connectionId.isEmpty && connectionId.utf8.count <= 128 && revision >= 0 && revision < 9_007_199_254_740_991 &&
            expiresAt.isFinite && expiresAt > 0 && expiresAt.rounded() == expiresAt && expiresAt < 9_007_199_254_740_991 &&
            !challenge.isEmpty && challenge.utf8.count <= 12_000
        }
    }
    private struct Envelope: Decodable { let type: String; let id: String?; let payload: Challenge }
    private struct Command: Encodable {
        let type = "connection.auth.renew"; let id: String; let payload: Payload
        struct Payload: Encodable { let grant: String }
    }
    private struct Pending { let id: String; let proof: Grant; let command: Data; var deliveries = 0 }
    private let exchange: @Sendable (String) async throws -> Grant
    private let send: @Sendable (Data) async throws -> Void
    private let failed: @Sendable (Failure) async -> Void
    private let timing: Timing
    private var current: Challenge?
    private var pending: Pending?
    private var operation: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var exchangeDeadline: Task<Void, Never>?
    private var disposed = false
    private var failures = 0
    private var exchangeID: UUID?

    init(timing: Timing = Timing(), exchange: @escaping @Sendable (String) async throws -> Grant,
         send: @escaping @Sendable (Data) async throws -> Void, failed: @escaping @Sendable (Failure) async -> Void) {
        self.timing = timing; self.exchange = exchange; self.send = send; self.failed = failed
    }
    func consume(_ data: Data) async -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String,
              type == "connection.auth.challenge" || type == "connection.auth.renewed" else { return false }
        if disposed { return true }
        guard let event = try? JSONDecoder().decode(Envelope.self, from: data), event.payload.valid else {
            await fail(.unavailable); return true
        }
        if type == "connection.auth.challenge" {
            if current == nil { await accept(event.payload) }
        } else if let old = current, let pending, event.id == pending.id,
                  event.payload.connectionId == old.connectionId, event.payload.revision == old.revision + 1,
                  event.payload.expiresAt > old.expiresAt {
            self.pending = nil; failures = 0; await accept(event.payload)
        }
        return true
    }
    func credentialsRefreshed() {
        if current != nil && pending == nil { renew() }
    }
    func dispose() {
        disposed = true
        timer?.cancel(); deadline?.cancel(); operation?.cancel(); exchangeDeadline?.cancel()
        timer = nil; deadline = nil; operation = nil; exchangeDeadline = nil
        current = nil; pending = nil; exchangeID = nil
    }
    private func accept(_ challenge: Challenge) async {
        current = challenge; deadline?.cancel()
        let remaining = (challenge.expiresAt - now()) / 1_000
        guard remaining > 0, remaining < Double(UInt64.max) / 1_000_000_000 else { await fail(.expired); return }
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) } catch { return }
            await self?.expire(challenge)
        }
        schedule(UInt64(max(1, remaining - min(60, remaining * 0.2)) * 1_000_000_000))
    }
    private func expire(_ challenge: Challenge) async {
        guard !Task.isCancelled, current == challenge else { return }
        await fail(.expired)
    }

    private func renew() {
        guard !disposed, let current, pending == nil, operation == nil else { return }
        timer?.cancel(); timer = nil
        let id = UUID(); exchangeID = id
        exchangeDeadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: self?.timing.exchangeTimeout ?? 0) } catch { return }
            await self?.exchangeTimedOut(id)
        }
        operation = Task { [weak self, exchange] in
            do { let proof = try await exchange(current.challenge); await self?.received(proof, id: id, challenge: current) }
            catch { await self?.exchangeFailed(id) }
        }
    }
    private func exchangeTimedOut(_ id: UUID) async {
        guard exchangeID == id else { return }
        operation?.cancel()
        await exchangeFailed(id)
    }
    private func exchangeFailed(_ id: UUID) async {
        guard !disposed, exchangeID == id else { return }
        operation = nil; exchangeID = nil; exchangeDeadline?.cancel(); exchangeDeadline = nil
        failures += 1
        if failures >= 3 { await fail(.unavailable) } else { schedule(timing.retryDelay) }
    }
    private func received(_ proof: Grant, id: UUID, challenge: Challenge) async {
        guard !disposed, exchangeID == id, current == challenge else { return }
        operation = nil; exchangeID = nil; exchangeDeadline?.cancel(); exchangeDeadline = nil
        guard !proof.grant.isEmpty, proof.grant.utf8.count <= 12_000, proof.expiresAt.isFinite, proof.expiresAt > now() else {
            failures += 1
            if failures >= 3 { await fail(.unavailable) } else { schedule(timing.retryDelay) }
            return
        }
        let commandID = UUID().uuidString.lowercased()
        guard let command = try? JSONEncoder().encode(Command(id: commandID, payload: .init(grant: proof.grant))) else { await fail(.unavailable); return }
        pending = Pending(id: commandID, proof: proof, command: command)
        await deliver()
    }
    private func deliver() async {
        guard !disposed, var value = pending else { return }
        guard value.proof.expiresAt > now(), value.deliveries < 3 else { await fail(.unavailable); return }
        value.deliveries += 1; pending = value
        do {
            try await send(value.command)
            if !disposed, pending?.id == value.id { schedule(timing.acknowledgmentDelay) }
        } catch { await fail(.unavailable) }
    }
    private func schedule(_ nanoseconds: UInt64) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: nanoseconds) } catch { return }
            await self?.timerFired()
        }
    }
    private func timerFired() async {
        // An acknowledgment may cancel this timer after sleep returns, while it waits for the actor.
        guard !Task.isCancelled else { return }
        if pending != nil { await deliver() } else { renew() }
    }
    private func fail(_ reason: Failure) async {
        guard !disposed else { return }
        dispose(); await failed(reason)
    }
    private func now() -> Double { Date().timeIntervalSince1970 * 1_000 }
}
