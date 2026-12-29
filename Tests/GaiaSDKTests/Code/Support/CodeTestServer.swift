import Foundation

/// Keep expectations independent of the SDK's request builder so a change to
/// the production base path or API version cannot silently update the tests.
enum CodeTestServer {
    static let apiPath = ["", "api", "v1"].joined(separator: "/")

    static func route(_ resource: String) -> String {
        "\(apiPath)/code/\(resource)"
    }

    static func absolutePath(_ path: String) -> String {
        URL(fileURLWithPath: "/", isDirectory: true).appendingPathComponent(path).path
    }

    static func endpoint(_ scenario: String) -> URL {
        URL(string: "https://\(scenario).invalid\(apiPath)")!
    }
}
