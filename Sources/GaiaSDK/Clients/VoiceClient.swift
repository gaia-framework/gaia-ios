import Foundation

open class VoiceClient: @unchecked Sendable {
    private let apiClient: GaiaClient

    public init(apiClient: GaiaClient) { self.apiClient = apiClient }

    public func models() async throws -> [VoiceModel] {
        do {
            let catalog: VoiceCatalog = try await apiClient.requestJSON("/voice/models")
            return catalog.models.filter(\.compatible)
        } catch NetworkError.httpError(let status, _) where status == 404 || status == 405 {
            return try await legacyModels()
        } catch NetworkError.apiError(let status, _, _) where status == 404 || status == 405 {
            return try await legacyModels()
        }
    }

    public func realtimeProviders() async throws -> GetRealtimeProvidersResponse {
        try await apiClient.requestJSON("/realtime/providers")
    }

    private func legacyModels() async throws -> [VoiceModel] {
        let catalog = try await realtimeProviders()
        return catalog.providers.flatMap(VoiceModel.legacy)
    }

    public func snapshot(_ sessionId: String) async throws -> VoiceSessionSnapshot {
        try await apiClient.requestJSON("/voice/sessions/\(try pathIdentity(sessionId))")
    }

    public func sessions(conversationId: String, before: String? = nil) async throws -> VoiceSessionPage {
        var query = [URLQueryItem(name: "conversationId", value: conversationId)]
        if let before { query.append(URLQueryItem(name: "before", value: before)) }
        do {
            return try await apiClient.requestJSON("/voice/sessions", queryItems: query)
        } catch NetworkError.httpError(let status, _) where status == 404 || status == 405 {
            return VoiceSessionPage(sessions: [], nextCursor: nil)
        } catch NetworkError.apiError(let status, _, _) where status == 404 || status == 405 {
            return VoiceSessionPage(sessions: [], nextCursor: nil)
        }
    }

    public func recordings(_ sessionId: String) async throws -> [VoiceRecording] {
        struct Response: Decodable { let recordings: [VoiceRecording] }
        let response: Response = try await apiClient.requestJSON(
            "/voice/sessions/\(try pathIdentity(sessionId))/recordings")
        return response.recordings
    }

    public func entryReplay(sessionId: String, entryId: String) async throws -> VoiceEntryReplay {
        try await apiClient.requestJSON(
            "/voice/sessions/\(try pathIdentity(sessionId))/entries/\(try pathIdentity(entryId))/replay")
    }

    public func uploadImage(_ sessionId: String, dataUrl: String) async throws -> String {
        struct Payload: Encodable { let dataUrl: String }
        struct Uploaded: Decodable { let mediaId: String }
        guard dataUrl.utf8.count <= 11_184_900 else { throw VoiceProtocolError.invalidImage }
        let result: Uploaded = try await apiClient.requestJSON(
            "/voice/sessions/\(try pathIdentity(sessionId))/images",
            method: .POST, payload: Payload(dataUrl: dataUrl))
        return result.mediaId
    }

    public func pathIdentity(_ value: String) throws -> String {
        guard !value.isEmpty, value.count <= 160,
            value.unicodeScalars.allSatisfy({
                CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_")).contains($0)
            })
        else { throw NetworkError.invalidURL }
        return value
    }
}
