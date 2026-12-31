import Foundation

public struct CodePairing: Decodable, Sendable {
    public let code: String
    public let expiresAt: String
    public var expiration: Date? { Self.date(expiresAt) }

    static func date(_ source: String) -> Date? {
        let precise = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? precise.parse(source)) ?? (try? Date.ISO8601FormatStyle().parse(source))
    }
}
