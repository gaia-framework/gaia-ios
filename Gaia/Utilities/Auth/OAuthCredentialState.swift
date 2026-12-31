import GaiaSDK
import Foundation

/// Serializes existing credential storage. No grants or new credential database are persisted here.
final class OAuthCredentialState: @unchecked Sendable {
    struct Snapshot: Sendable, CustomStringConvertible {
        let authority: UUID
        let revision: UInt64
        let accessToken: String?
        let refreshToken: String?
        var description: String { "OAuthCredentialSnapshot(redacted)" }
    }
    enum Failure: Error { case obsolete, persistence, missingCredential }
    private let lock = NSLock()
    private let read: (String) -> String?
    private let write: (String, String) -> Bool
    private let remove: (String) -> Void
    private let changed: () -> Void
    private var authority = UUID()
    private var revision: UInt64 = 0
    private var signIn = UUID()

    init(read: @escaping (String) -> String?, write: @escaping (String, String) -> Bool,
         remove: @escaping (String) -> Void, changed: @escaping () -> Void = { /* The fixture has no persistent credentials. */ }) {
        self.read = read; self.write = write; self.remove = remove; self.changed = changed
    }
    var currentAuthority: UUID { locked { authority } }

    func snapshot() -> Snapshot {
        locked { Snapshot(authority: authority, revision: revision, accessToken: read("BEARER_TOKEN"), refreshToken: read("REFRESH_TOKEN")) }
    }
    func isCurrent(_ snapshot: Snapshot) -> Bool { locked { authority == snapshot.authority } }
    func beginSignIn() -> UUID { locked { signIn = UUID(); return signIn } }
    func cancelSignIn() { locked { signIn = UUID() } }

    func commitSignIn(_ response: TokenResponse, attempt: UUID, requiringAccount accountID: String? = nil) throws {
        var mutated = false
        defer { if mutated { changed() } }
        try locked {
            guard attempt == signIn else { throw Failure.obsolete }
            if let accountID {
                guard !accountID.isEmpty, let current = read("BEARER_TOKEN"),
                      JWTUtility.decodePayload(current)?["sub"] as? String == accountID,
                      JWTUtility.decodePayload(response.accessToken)?["sub"] as? String == accountID else {
                    signIn = UUID()
                    throw NetworkError.reauthenticationAccountMismatch
                }
            }
            authority = UUID(); revision &+= 1; signIn = UUID(); mutated = true
            try store(response)
        }
    }
    func commitRefresh(_ response: TokenResponse, expected: Snapshot) throws -> String {
        var mutated = false
        defer { if mutated { changed() } }
        return try locked {
            guard authority == expected.authority else { throw Failure.obsolete }
            if revision != expected.revision {
                guard let current = read("BEARER_TOKEN") else { throw Failure.missingCredential }
                return current
            }
            guard read("REFRESH_TOKEN") == expected.refreshToken else { throw Failure.obsolete }
            revision &+= 1; mutated = true
            try store(response)
            return response.accessToken
        }
    }
    @discardableResult func clear(expected: Snapshot? = nil) -> Bool {
        let cleared = locked {
            if let expected, authority != expected.authority || revision != expected.revision { return false }
            clearLocked(); return true
        }
        if cleared { changed() }
        return cleared
    }
    private func store(_ response: TokenResponse) throws {
        guard !response.refreshToken.isEmpty, !response.accessToken.isEmpty, response.expiresIn > 0,
              write("REFRESH_TOKEN", response.refreshToken),
              write("BEARER_TOKEN_EXPIRY", Date().addingTimeInterval(TimeInterval(response.expiresIn)).ISO8601Format()),
              write("BEARER_TOKEN", response.accessToken) else {
            clearLocked(); throw Failure.persistence
        }
    }
    private func clearLocked() {
        authority = UUID(); revision &+= 1; signIn = UUID()
        remove("BEARER_TOKEN"); remove("BEARER_TOKEN_EXPIRY"); remove("REFRESH_TOKEN")
    }
    private func locked<T>(_ operation: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }; return try operation()
    }
}
