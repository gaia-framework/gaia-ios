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
        try await apiClient.requestJSON("/media/\(id)")
    }

    public func deleteMedia(id: String) async throws {
        _ = try await apiClient.request("/media/\(id)", method: .DELETE)
    }

    public func editingCapabilities() async throws -> NativeImageEditingCapabilities {
        try await apiClient.requestJSON("/images/edits/capabilities")
    }
}
