import Foundation

open class MediaClient: @unchecked Sendable {
    private let apiClient: GaiaClient

    public init(apiClient: GaiaClient) { self.apiClient = apiClient }

    public func listMedia(cursor: String? = nil) async throws -> MediaLibraryPage {
        var query = [URLQueryItem(name: "limit", value: "50")]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await apiClient.requestJSON("/media", queryItems: query)
    }

    public func getMedia(id: String) async throws -> MediaItem {
        try await apiClient.requestJSON(GaiaOperation.getMedia(id: id).path)
    }

    public func deleteMedia(id: String) async throws {
        _ = try await apiClient.request("/media/\(id)", method: .DELETE)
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
