import GaiaSDK
import Foundation

/// Catalog and read models share normal GAIA authentication and configured endpoint construction.
final class VoiceService: VoiceClient, @unchecked Sendable {
    private let apiClient: APIClient
    @MainActor lazy var companion = CompanionCenter(client: apiClient)

    init(apiClient: APIClient) {
        self.apiClient = apiClient
        super.init(apiClient: apiClient)
        Task.detached(priority: .utility) { Self.removeAbandonedExports() }
    }

    var authorizationFactory: WebSocketAuthorizationFactory { WebSocketAuthorizationFactory(api: apiClient) }

    func makeWebSocketRequest(model: VoiceModel, conversationId: String) throws -> URLRequest {
        guard model.compatible else { throw VoiceProtocolError.incompatible }
        let query = model.isLive ? [] : [URLQueryItem(name: "platform", value: model.provider),
                                         URLQueryItem(name: "conversationId", value: conversationId)]
        return try apiClient.makeWebSocketRequest(route: model.websocketRoute, queryItems: query)
    }

    func exportRecordings(_ sessionId: String, kind: String) async throws -> URL {
        guard ["full_call", "assistant"].contains(kind) else { throw VoiceProtocolError.incompatible }
        let temporary = try await apiClient.downloadFile("/voice/sessions/\(try pathIdentity(sessionId))/recordings/export",
                                                         queryItems: [URLQueryItem(name: "kind", value: kind)])
        defer { try? FileManager.default.removeItem(at: temporary) }
        var file = FileManager.default.temporaryDirectory.appendingPathComponent("gaia-voice-export-\(UUID().uuidString).zip")
        do {
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: temporary, to: file)
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try file.setResourceValues(values)
            #if canImport(Darwin)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
            #endif
            return file
        } catch { try? FileManager.default.removeItem(at: file); throw error }
    }

    /// Normal share/cancel removes immediately; a prior process crash may leave a private temporary ZIP.
    private static func removeAbandonedExports() {
        let files = FileManager.default
        let root = files.temporaryDirectory.standardizedFileURL
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) else { return }
        let cutoff = Date().addingTimeInterval(-86_400)
        var removed = 0
        for file in entries {
            guard removed < 64, file.pathExtension == "zip", file.lastPathComponent.hasPrefix("gaia-voice-export-"),
                  UUID(uuidString: String(file.deletingPathExtension().lastPathComponent.dropFirst("gaia-voice-export-".count))) != nil,
                  file.standardizedFileURL.deletingLastPathComponent() == root,
                  let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  values.isSymbolicLink != true, let modified = values.contentModificationDate, modified < cutoff else { continue }
            if (try? files.removeItem(at: file)) != nil { removed += 1 }
        }
    }
}
