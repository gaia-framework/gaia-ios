import Foundation

/// All copies of a paired client, including previously created session clients, share this deadline.
/// The bearer provider is synchronous, so every read and transition uses the same lock.
final class CodeAccessLease: @unchecked Sendable {
    struct Deadline {
        let expiresAt: String?
        let expiration: Date?
        var renewal: Date?
        var renewing = false

        init(expiresAt: String?, renewable: Bool, now: Date) throws {
            self.expiresAt = expiresAt
            expiration = expiresAt.flatMap(CodePairing.date)
            guard expiresAt == nil || expiration != nil else { throw NetworkError.invalidResponse }
            if let expiration, expiration > now, renewable {
                renewal = expiration.addingTimeInterval(-min(300, expiration.timeIntervalSince(now) / 2))
            }
        }

        init() {
            expiresAt = nil
            expiration = .distantPast
        }
    }

    private let lock = NSLock()
    private var deadline: Deadline
    private var trustedToken: String?
    private var inputAt: Date?

    /// Only a foreground interaction at or after the renewal boundary can authorize proof.
    /// A status read may be a POST. No request, task update or timer itself counts as input.
    func noteForegroundInteraction(now: Date = Date()) {
        lock.withLock {
            guard trustedToken != nil else { return }
            inputAt = now
        }
    }

    private func hasInput(since due: Date, now: Date) -> Bool {
        guard let inputAt, inputAt >= due else { return false }
        return (0...30).contains(now.timeIntervalSince(inputAt))
    }

    var hasRenewalInput: Bool {
        lock.withLock {
            guard let due = deadline.renewal else { return false }
            return deadline.renewing || hasInput(since: due, now: Date())
        }
    }

    var bearer: String? {
        lock.withLock { (deadline.expiration ?? .distantPast) > Date() ? trustedToken : nil }
    }

    func replace(with access: CodeDevice.Access, now: Date = Date()) throws {
        let next = try Deadline(expiresAt: access.expiresAt, renewable: true, now: now)
        try lock.withLock {
            guard deadline.expiration != .distantPast, let expiry = next.expiration, expiry > now
            else { throw NetworkError.missingBearerToken }
            inputAt = nil
            trustedToken = access.token
            deadline = next
        }
    }
    var current: Deadline { lock.withLock { deadline } }

    init(expiresAt: String?, renewable: Bool, now: Date = Date()) throws {
        deadline = try Deadline(expiresAt: expiresAt, renewable: renewable, now: now)
    }

    func beginRenewal(now: Date = Date()) -> Date? {
        lock.withLock {
            guard !deadline.renewing, let due = deadline.renewal, due <= now,
                  let expiration = deadline.expiration, now < expiration else { return nil }
            if trustedToken != nil {
                guard hasInput(since: due, now: now) else { return nil }
                inputAt = nil
            }
            // Keep the due date visible so a foreground watcher joins the
            // in-flight gate and observes denial or a revised retry deadline.
            deadline.renewing = true
            return expiration
        }
    }

    func accept(_ expiresAt: String, renewable: Bool, replacing previous: Date, now: Date = Date()) throws {
        var next = try Deadline(expiresAt: expiresAt, renewable: renewable, now: now)
        try lock.withLock {
            guard previous == deadline.expiration, previous > now else { throw NetworkError.missingBearerToken }
            // If the server reached a cap, observe the returned deadline without scheduling a loop.
            if let expiration = next.expiration, expiration <= previous { next.renewal = nil }
            deadline = next
        }
    }

    func invalidate() {
        lock.withLock {
            inputAt = nil
            trustedToken = nil
            deadline = Deadline()
        }
    }

    /// A lost reply leaves the current deadline intact. Back off before asking again.
    func retry(previous: Date, now: Date = Date()) {
        lock.withLock {
            guard deadline.expiration == previous else { return }
            deadline.renewing = false
            let delay = min(15, max(1, previous.timeIntervalSince(now) / 2))
            let next = now.addingTimeInterval(delay)
            deadline.renewal = next < previous ? next : nil
        }
    }
}

/// A foreground timer and an outgoing turn may arrive together. Both must observe a denial.
actor CodeRenewalGate {
    private var pending: Task<Void, Error>?

    func perform(_ renew: @escaping @Sendable () async throws -> Void) async throws {
        if let pending { return try await pending.value }
        let task = Task { try await renew() }
        pending = task
        defer { pending = nil }
        try await task.value
    }
}
