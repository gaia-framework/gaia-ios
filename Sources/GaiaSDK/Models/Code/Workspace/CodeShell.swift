import Foundation

/// The output replaces the prior buffer. Only use the latest sequence when sending input.
public struct CodeShell: Decodable, Sendable {
    public let id: String
    public let revision: String
    public let output: String
    public let sequence: Int
    public let dap: Bool?
    public let debugOnly: Bool?
    public let idleTimeoutSeconds: Int?
    public let adapters: [CodeDebugger.Adapter]?
    public let debug: CodeDebugger?

    public static func accepts(_ line: String) -> Bool {
        line.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }
}
