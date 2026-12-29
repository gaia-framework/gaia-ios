import Foundation

public struct CodeExtension: Decodable, Sendable, Identifiable, Equatable {
    public let id: String
    public let targetId: String
    public let name: String
    public let revision: String
    public let command: String
    public let image: String
}

/// An untrusted, inert report. Never follow a URL or render guest HTML.
public struct CodeBrowserReport: Decodable, Sendable {
    public let title: String
    public let viewport: String
    /// Older probes reported only the measured CSS viewport.
    public let requestedWidth: Int?
    public let width: Int
    public let content: Int
    public let missingAlt: Int
    public let url: String
    private let jpeg: String?

    // Match both the raw scheme and the normalized path. A remote file host
    // or a traversal out of the mounted checkout must never pass either test.
    private static let checkout = URL(fileURLWithPath: "/", isDirectory: true)
        .appendingPathComponent("work", isDirectory: true)

    public static func parse(_ output: String) -> Self? {
        guard output.utf8.count <= 2_000_000,
            let report = try? JSONDecoder().decode(Self.self, from: Data(output.utf8)),
            ["phone", "tablet", "desktop"].contains(report.viewport),
            report.width > 0, (report.requestedWidth ?? report.width) > 0,
            report.content >= 0, report.missingAlt >= 0,
            report.url.hasPrefix(checkout.absoluteString),
            let path = URL(string: report.url)?.standardizedFileURL.path, path.hasPrefix(checkout.path + "/")
        else { return nil }
        return report
    }

    public var capture: Data? {
        CodeCapture.decodeJPEG(jpeg, maximumEncodedBytes: 1_500_000)
    }
}

extension CodeCapabilities {
    public func extensions(for session: CodeSession) -> [CodeExtension] {
        guard allowsManagedReview(session), let id = session.targetId else { return [] }
        let options = (extensions ?? []).filter { $0.targetId.utf8.elementsEqual(id.utf8) }
        guard Set(options.map(\.id)).count == options.count else { return [] }
        return options.filter { !$0.id.isEmpty && !$0.revision.isEmpty && !$0.image.isEmpty && !$0.command.isEmpty }
    }
}

extension CodeWorkspaceClient {
    public func runExtension(
        _ item: CodeExtension, in session: CodeSession,
        capabilities: CodeCapabilities, requestId: UUID
    ) async throws -> CodeCommandResult {
        guard capabilities.extensions(for: session).contains(item) else { throw NetworkError.invalidResponse }
        let request = ExtensionRequest(
            requestId: requestId, version: session.version,
            extensionId: item.id, extensionRevision: item.revision, command: item.command)
        let result: CodeCommandResult = try await api.requestJSON(
            "\(CodeRoute.sessions.path)/\(codeSessionSegment(session.id))/terminal",
            method: .POST, payload: request)
        guard result.session.id == session.id, result.session.targetId == session.targetId,
            result.session.version >= session.version
        else { throw NetworkError.invalidResponse }
        return result
    }
}

struct ExtensionRequest: Encodable {
    let requestId: UUID
    let version: Int
    let extensionId: String
    let extensionRevision: String
    let command: String
}
