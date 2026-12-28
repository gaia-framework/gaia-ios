import Foundation

public struct CodeBrowserActivity: Decodable, Equatable, Sendable {
    public let target: String
    public let controller: String
    public let title: String
    public let count: Int

    public init(_ session: CodeBrowserSession) {
        target = session.label
        controller = session.controller
        title = session.events.last?.title ?? session.label
        count = session.events.count
    }
}

extension CodeCapabilities {
    /// A shared browser can remain active while the agent is working.
    /// The workspace must grant interactive access independently of file editing.
    public func allowsBrowser(_ session: CodeSession) -> Bool {
        guard available, browserSessions == true, interactive == true, session.routine == nil,
              let id = session.targetId, !id.isEmpty else { return false }
        let matches = targets.filter { $0.id.utf8.elementsEqual(id.utf8) }
        return matches.count == 1 && matches[0].interactive == true
    }
}

public struct CodeBrowserTarget: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let kind: String
    public let origins: [String]?
    public let hint: String?

    public var supported: Bool {
        !id.isEmpty && ["workspace", "private", "chrome", "computer"].contains(kind)
    }

    public var initialAddress: String? {
        switch kind {
        case "workspace": "index.html"
        case "private": origins?.first ?? ""
        default: nil
        }
    }

    public func accepts(_ address: String) -> Bool {
        guard !address.isEmpty, address.utf16.count <= 2048, !address.contains("\\"),
              address.rangeOfCharacter(from: .controlCharacters) == nil,
              address == address.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        if kind == "workspace" {
            return !address.contains(":") && !address.contains("%") && !address.contains("?")
                && !address.contains("#") && CodeDebugger.validPath(address)
        }
        guard kind == "private" || kind == "chrome",
              let origin = Self.origin(address) else { return false }
        let allowed = origins ?? []
        return allowed.contains { Self.origin($0) == origin }
    }

    private static func origin(_ address: String) -> String? {
        guard let url = URLComponents(string: address), url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), !host.isEmpty, url.scheme?.lowercased() == "https"
        else { return nil }
        return "https://\(host):\(url.port ?? 443)"
    }
}

public struct CodeBrowserSession: Decodable, Sendable, Identifiable, Equatable {
    public struct Tab: Decodable, Identifiable, Sendable, Equatable {
        public let id: String
        public let title: String
        public let active: Bool
    }

    public struct Event: Decodable, Identifiable, Sendable, Equatable {
        public let id: String
        public let title: String
        public let at: String
        public let actor: String
    }

    public let id: String
    public let version: Int
    public let targetId: String
    public let kind: String
    public let label: String
    public let controller: String
    public let address: String
    public let width: Int
    public let height: Int
    public let jpeg: String?
    public let actions: [String]
    public let tabs: [Tab]
    public let events: [Event]
    public let agentAllowed: Bool

    public var human: Bool { controller == "human" }
    public var viewport: CodeBrowserViewport { .init(renderedWidth: width, renderedHeight: height) }

    public func allows(_ action: String) -> Bool {
        guard actions.contains(action) else { return false }
        switch action {
        case "close": return true
        case "takeover": return controller == "agent"
        case "release": return human && agentAllowed
        default: return human
        }
    }

    func validate() throws {
        guard !id.isEmpty, version >= 0, !targetId.isEmpty,
              ["agent", "human"].contains(controller), width > 0, height > 0,
              width <= 16384, height <= 16384,
              Set(tabs.map(\.id)).count == tabs.count, Set(events.map(\.id)).count == events.count,
              (jpeg?.utf8.count ?? 0) <= 16 * 1024 * 1024 else { throw NetworkError.invalidResponse }
    }
}

public struct CodeBrowserDiscovery: Decodable, Sendable {
    public let targets: [CodeBrowserTarget]
    public let session: CodeBrowserSession?
}
