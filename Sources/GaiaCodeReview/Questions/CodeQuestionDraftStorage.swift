import Foundation

/// The host binds storage to its authorized account and session. A missing
/// store keeps the draft local to the open screen (e.g. Assistant preview).
public struct CodeQuestionDraftStorage: Sendable {
    let read: @Sendable () async throws -> Data?
    let write: @Sendable (Data) async throws -> Void
    let clear: @Sendable () async -> Void

    public init(
        read: @escaping @Sendable () async throws -> Data?,
        write: @escaping @Sendable (Data) async throws -> Void,
        clear: @escaping @Sendable () async -> Void
    ) {
        self.read = read
        self.write = write
        self.clear = clear
    }
}
