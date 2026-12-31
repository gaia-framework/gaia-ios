import Foundation

public struct CodeFile: Decodable, Sendable {
    public let path: String
    public let revision: String
    public let content: String
}

public struct CodeCommandResult: Decodable, Sendable {
    public let output: String
    public let exitCode: Int
    public let session: CodeSession
}
