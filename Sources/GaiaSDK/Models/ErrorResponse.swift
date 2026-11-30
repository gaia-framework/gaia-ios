import Foundation

public struct ErrorResponse: Codable, Error {
    public let error: String
    public let message: String?
    public let code: String?
    public let status: Int?
    public let details: [String: JSONValue]?

    public init(
        error: String, message: String? = nil, code: String? = nil, status: Int? = nil,
        details: [String: JSONValue]? = nil
    ) {
        self.error = error
        self.message = message
        self.code = code
        self.status = status
        self.details = details
    }
}
