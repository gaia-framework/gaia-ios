import Foundation

/// An HTTP operation relative to a discovered GAIA API endpoint.
public struct GaiaOperation: Sendable {
    public let method: HTTPMethod
    public let path: String
    public enum Access: Sendable {
        case anonymous, bearer, bearerOrKey, optionalBearer, optionalBearerOrKey

        public var requiresAuth: Bool { self == .bearer || self == .bearerOrKey }
        public var acceptsAPIKey: Bool { self == .bearerOrKey || self == .optionalBearerOrKey }
    }

    public let access: Access
    public var requiresAuth: Bool { access.requiresAuth }

    init(_ method: HTTPMethod, _ path: String, access: Access) {
        self.method = method
        self.path = path
        self.access = access
    }

    static func segment(_ value: String) throws -> String {
        guard !value.isEmpty, value != ".", value != "..",
              !value.contains("/"), !value.contains("\\"),
              let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else { throw NetworkError.invalidURL }
        return encoded
    }
}

public extension GaiaClient {
    /// Send a buffered request, preserving its response headers and content type.
    func perform(_ operation: GaiaOperation, query: [URLQueryItem] = [],
                 headers: [String: String] = [:], body: Data? = nil) async throws -> (Data, HTTPURLResponse) {
        let verify = operation.access == .anonymous ? nil : captureSession()
        let request = try operationRequest(operation, query: query, headers: headers, body: body)
        let (data, response) = try await loadData(request, verify: verify)
        return (data, try validate(response: response, data: data))
    }

    /// Open a streaming response without buffering its body.
    func stream(_ operation: GaiaOperation, query: [URLQueryItem] = [],
                headers: [String: String] = [:], body: Data? = nil) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        let verify = operation.access == .anonymous ? nil : captureSession()
        let request = try operationRequest(operation, query: query, headers: headers, body: body)
        return try await loadStream(request, verify: verify)
    }
}
