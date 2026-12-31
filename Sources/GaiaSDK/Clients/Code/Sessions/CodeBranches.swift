import Foundation

/// A list of starting points from a single host. The server still checks
/// the selected ref when it inspects or creates a checkout.
public struct CodeBranches: Sendable, Equatable {
    private let targetID: String
    public let defaultBranch: String
    public let branches: [String]
    public let truncated: Bool

    fileprivate struct Response: Decodable {
        let defaultBranch: String
        let branches: [String]
        let truncated: Bool
    }

    fileprivate init(response: Response, target: CodeCapabilities.Target) throws {
        guard response.defaultBranch.utf8.elementsEqual(target.branch.utf8), !target.branch.isEmpty else {
            throw NetworkError.invalidResponse
        }
        targetID = target.id
        defaultBranch = response.defaultBranch
        truncated = response.truncated
        var seen = Set<Data>()
        branches = ([target.branch] + response.branches).filter { name in
            !name.isEmpty && name.rangeOfCharacter(from: .controlCharacters) == nil
                && seen.insert(Data(name.utf8)).inserted
        }
    }

    func permits(_ name: String, on target: CodeCapabilities.Target) -> Bool {
        target.id.utf8.elementsEqual(targetID.utf8) && target.branch.utf8.elementsEqual(defaultBranch.utf8)
            && branches.contains { $0.utf8.elementsEqual(name.utf8) }
    }
}

extension CodeSessionsClient {
    public func branches(for target: CodeCapabilities.Target) async throws -> CodeBranches {
        try verify()
        let path = "\(CodeRoute.targets.path)/\(try codeSessionSegment(target.id))/branches"
        let response: CodeBranches.Response = try await api.requestJSON(path)
        try verify()
        return try CodeBranches(response: response, target: target)
    }
}
