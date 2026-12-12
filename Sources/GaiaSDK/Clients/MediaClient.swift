import Foundation

open class MediaClient: @unchecked Sendable {
    private let apiClient: GaiaClient

    public init(apiClient: GaiaClient) { self.apiClient = apiClient }

    public func listMedia(cursor: String? = nil, type: MediaType? = nil, search: String? = nil, sort: String? = nil) async throws -> MediaLibraryPage {
        var query = [URLQueryItem(name: "limit", value: "50")]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        if let type { query.append(URLQueryItem(name: "type", value: type.rawValue)) }
        if let search, !search.isEmpty { query.append(URLQueryItem(name: "query", value: search)) }
        if let sort { query.append(URLQueryItem(name: "sort", value: sort)) }
        return try await apiClient.requestJSON("/media", queryItems: query)
    }

    public func getMedia(id: String) async throws -> MediaItem {
        try await apiClient.requestJSON(GaiaOperation.getMedia(id: id).path)
    }

    public func generationModels(_ kind: GenerationKind) async throws -> [GenerationModel] {
        struct Catalog: Decodable { let models: [GenerationModel] }
        let catalog: Catalog = try await apiClient.requestJSON("/models", queryItems: [.init(name: "type", value: kind.rawValue)])
        return catalog.models
    }

    public func generate(_ kind: GenerationKind, request: MediaGenerationRequest) async throws -> [MediaItem] {
        struct Response: Decodable { let media: [MediaItem] }
        let result: Response = try await providerRequest(kind == .image ? "/images" : "/videos", request)
        guard !result.media.isEmpty else {
            throw NetworkError.apiError(statusCode: 200, message: "No saved media was returned. Check the library before trying again.", code: nil)
        }
        return result.media
    }

    /// Ask the server to keep saving a library render if the client disconnects.
    /// Only an explicit server outcome permits a fallback notification.
    public func generateLibraryVideo(_ request: MediaGenerationRequest) async throws -> LibraryVideoResult {
        let (data, response) = try await providerResponse("/videos", request, query: [.init(name: "delivery", value: "library")])
        do {
            _ = try apiClient.validate(response: response, data: data)
        } catch let error as NetworkError {
            guard case .apiError(let status, _, let code) = error, status != 401, status != 403 else { throw error }
            let flags = try JSONDecoder().decode(DeliveryFlags.self, from: data)
            // A proxy can time out after the provider accepts the request. Treat a
            // gateway response without GAIA's failure contract like a lost connection.
            let mayBeGateway = status == 408 || status >= 500
            let unconfirmed = flags.uncertain ?? (mayBeGateway && code != "video_generation_failed")
            throw LibraryVideoFailure(reason: error, completionNotified: flags.completionNotified == true,
                                      uncertain: unconfirmed)
        }
        let result = try JSONDecoder().decode(LibraryVideoResult.self, from: data)
        guard let first = result.media.first, first.type == .video, !first.id.isEmpty else {
            throw NetworkError.invalidResponse
        }
        return result
    }

    private struct DeliveryFlags: Decodable {
        let completionNotified: Bool?
        let uncertain: Bool?
    }

    public func createLayerDocument(sourceMediaId: String) async throws -> String {
        struct Response: Decodable { let svg: String }
        let result: Response = try await providerRequest("/images/layer-documents", ["sourceMediaId": sourceMediaId])
        return result.svg
    }

    private func providerRequest<Input: Encodable, Output: Decodable>(_ path: String, _ input: Input) async throws -> Output {
        let (data, response) = try await providerResponse(path, input, query: [])
        _ = try apiClient.validate(response: response, data: data)
        return try JSONDecoder().decode(Output.self, from: data)
    }

    private func providerResponse<Input: Encodable>(_ path: String, _ input: Input,
                                                    query: [URLQueryItem]) async throws -> (Data, URLResponse) {
        let verify = apiClient.captureSession()
        var request = try apiClient.buildRequest(path, method: .POST, queryItems: query, body: try JSONEncoder().encode(input),
                                                 headers: [:], requiresAuth: true)
        request.timeoutInterval = 1800
        return try await apiClient.loadData(request, verify: verify)
    }

    public func uploadImage(data: Data, mimeType: String, fileName: String) async throws -> MediaItem {
        guard ["image/png", "image/jpeg", "image/webp"].contains(mimeType),
              !data.isEmpty, data.count <= 20 * 1024 * 1024 else { throw NetworkError.invalidResponse }
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\"/\\"))
        let name = fileName.components(separatedBy: forbidden).joined(separator: "_")
        let boundary = "gaia-\(UUID().uuidString)"
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"\(name)\"\r\nContent-Type: \(mimeType)\r\n\r\n".utf8)
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return try await apiClient.requestJSON("/media/images", method: .POST, body: body,
                                               headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"])
    }

    public func deleteMedia(id: String) async throws {
        _ = try await apiClient.request("/media/\(id)", method: .DELETE)
    }

    public func removeFromLibrary(id: String) async throws {
        let path = try GaiaOperation.getMedia(id: id).path + "/library"
        _ = try await apiClient.request(path, method: .DELETE)
    }

    public func editingCapabilities() async throws -> NativeImageEditingCapabilities {
        try await apiClient.requestJSON("/images/edits/capabilities")
    }

    public func uploadEditMask(sourceMediaId: String, png: Data) async throws -> String {
        struct MaskReceipt: Decodable { let mediaId: String }
        let receipt: MaskReceipt = try await apiClient.requestJSON(GaiaOperation.uploadImageEditMask.path, method: .POST,
            payload: ["maskSourceMediaId": sourceMediaId, "dataUrl": "data:image/png;base64," + png.base64EncodedString()])
        return receipt.mediaId
    }

    /// An original or a private mask can be downloaded by its owner even after its delivery URL expires.
    public func downloadImage(id: String) async throws -> Data {
        try await apiClient.perform(.downloadMediaImage(id: id)).0
    }
}
