import Foundation

public struct EmbeddingsClient: Sendable {
    let api: GaiaClient

    public struct Embedding: Decodable, Sendable {
        public let id: String
        public let text: String
        public let createdAt: String
        public let updatedAt: String
        public let embedding: [Double]
        public let chunkIndex: Int?
        public let dimension: Double?
        public let chunkGroupId: String?
        public let userId: String?
        public let model: String?
        public let embeddingSpaceKey: String?
        public let projectionGenerationId: String?
    }

    public struct Match: Decodable, Sendable {
        public let text: String
        public let score: Double
        public let embedding: [Double]
        public let chunkIndex: Int?
        public let chunkGroupId: String?
    }

    public struct Document: Decodable, Sendable {
        public let id: String
        public let status: String
        public let createdAt: String
        public let projectId: String?
        public let sourceName: String?
        public let errorCode: String?
        public let provider: String?
        public let originalAvailable: Bool
    }

    public struct KnowledgeImport: Decodable, Sendable {
        public let id: String
        public let createdAt: String
        public let sourceName: String?
        public let chunkCount: Int
    }

    public struct Page<Item: Decodable & Sendable>: Decodable, Sendable {
        public let items: [Item]
        public let hasMore: Bool
    }

    public enum DocumentScope: Sendable { case all, personal, project(String) }

    private struct VectorRequest: Encodable {
        var text: String?
        var query: String?
        var sourceName: String?
        var profile: String?
        var model: String?
        var dimension: Int?
        var k: Int?
    }

    public func create(text: String, sourceName: String? = nil, profile: String? = nil,
                       model: String? = nil, dimension: Int? = nil) async throws -> [Embedding] {
        struct Result: Decodable { let embeddings: [Embedding] }
        let body = VectorRequest(text: text, sourceName: sourceName, profile: profile, model: model, dimension: dimension)
        let op = GaiaOperation.createEmbeddings
        let result: Result = try await api.requestJSON(op.path, method: op.method, payload: body)
        return result.embeddings
    }

    public func search(query: String, k: Int? = nil, profile: String? = nil,
                       model: String? = nil, dimension: Int? = nil) async throws -> [Match] {
        let body = VectorRequest(query: query, profile: profile, model: model, dimension: dimension, k: k)
        let op = GaiaOperation.searchEmbeddings
        return try await api.requestJSON(op.path, method: op.method, payload: body)
    }

    public func documents(offset: Int = 0, limit: Int = 20, scope: DocumentScope = .all) async throws -> Page<Document> {
        var query = pagination(offset, limit)
        switch scope {
        case .all: break
        case .personal: query.append(URLQueryItem(name: "projectId", value: "personal"))
        case .project(let id): query.append(URLQueryItem(name: "projectId", value: id))
        }
        return try await api.requestJSON(GaiaOperation.listKnowledgeDocuments.path, queryItems: query)
    }

    public func imports(offset: Int = 0, limit: Int = 20) async throws -> Page<KnowledgeImport> {
        try await api.requestJSON(GaiaOperation.listKnowledgeImports.path, queryItems: pagination(offset, limit))
    }

    private func pagination(_ offset: Int, _ limit: Int) -> [URLQueryItem] {
        [URLQueryItem(name: "offset", value: String(offset)), URLQueryItem(name: "limit", value: String(limit))]
    }

    public func deleteImport(id: String) async throws { _ = try await api.perform(.deleteKnowledgeImport(id: id)) }
    public func deleteDocument(id: String) async throws { _ = try await api.perform(.deleteKnowledgeDocument(id: id)) }
    public func retryDocument(id: String) async throws { _ = try await api.perform(.retryKnowledgeDocument(id: id)) }
    public func downloadDocument(id: String) async throws -> Data { try await api.perform(.downloadKnowledgeDocument(id: id)).0 }

    public func moveDocument(id: String, to projectId: String?) async throws {
        let body = try api.encode(["projectId": projectId.map(JSONValue.string) ?? .null])
        _ = try await api.perform(.moveKnowledgeDocument(id: id), body: body)
    }

    public func uploadDocument(_ bytes: Data, fileName: String, requestId: String? = nil, projectId: String? = nil) async throws -> String {
        struct Accepted: Decodable { let id: String }
        let data = try await upload(bytes, fileName: fileName, requestId: requestId, projectId: projectId)
        return try api.decode(Accepted.self, from: data).id
    }

    func upload(_ bytes: Data, fileName: String, requestId: String?, projectId: String?) async throws -> Data {
        let mime = try ProjectsClient.documentContentType(for: fileName)
        guard bytes.count <= ProjectsClient.maximumDocumentBytes else { throw CocoaError(.fileReadTooLarge) }
        let boundary = UUID().uuidString
        let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\"\\"))
        let name = fileName.components(separatedBy: unsafe).joined(separator: "_")
        var data = Data()
        for (key, value) in [("projectId", projectId), ("requestId", requestId)] {
            if let value {
                data.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8))
            }
        }
        data.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: \(mime)\r\n\r\n".utf8))
        data.append(bytes)
        data.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return try await api.perform(.uploadKnowledgeDocument, headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"], body: data).0
    }
}
