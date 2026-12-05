import Foundation

public struct ModelsClient: Sendable {
    let api: GaiaClient

    public func list(type: String = "llm") async throws -> [Model] {
        struct Catalog: Decodable { let models: [Model] }
        let (data, reply) = try await api.rawResponse("/models", queryItems: [URLQueryItem(name: "type", value: type)],
            headers: type == "llm" ? ["Accept": "application/vnd.gaia.model-catalog+json, application/json;q=0.9"] : [:])
        if let http = reply as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "Server returned an error", code: http.statusCode)
        }
        let response = try JSONDecoder().decode(Catalog.self, from: data)
        return response.models.filter { $0.type == nil || $0.type == type }
    }
}
