import Foundation

/// Only the current authenticated shell supplies the available adapters.
extension CodeShell {
    /// Available before launch, including when the lease has no debugger yet.
    public var supportsBrowserViewport: Bool {
        debugAdapter(for: .browser)?.supportsBrowserViewport == true
    }

    public var supportsBrowserInput: Bool {
        debug?.runtime == .browser && debug?.browserInput == true
            && debugAdapter(for: .browser)?.features.contains("browserInput") == true
    }

    public var debugAdapters: [CodeDebugger.Adapter] {
        guard dap == true else { return [] }
        guard let adapters else { return CodeDebugger.Adapter.legacy }
        guard Set(adapters.map(\.id)).count == adapters.count else { return [] }
        return adapters.filter { $0.valid }
    }

    public func debugAdapter(for runtime: CodeDebugger.Runtime) -> CodeDebugger.Adapter? {
        debugAdapters.first { $0.id == runtime.rawValue }
    }
}

/// A debugger snapshot is replaced on every shell read. Frame IDs and references
/// only identify objects while stopped.
public struct CodeDebugger: Decodable, Sendable {
    public struct Runtime: RawRepresentable, Codable, Hashable, Sendable {
        public let rawValue: String

        public init(rawValue: String) {
            self.rawValue = rawValue
        }

        public init(from decoder: Decoder) throws {
            self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.singleValueContainer()
            try box.encode(rawValue)
        }

        public static let browser = Self(rawValue: "browser")
        public static let node = Self(rawValue: "node")
        public static let python = Self(rawValue: "python")

        /// Kept for legacy callers. For dynamic adapters, check the leased descriptor instead.
        public func supports(_ path: String) -> Bool {
            Adapter.legacy.first { $0.id == rawValue }?.supports(path) == true
        }
    }

    public struct Adapter: Decodable, Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String
        public let extensions: [String]
        public let features: [String]
        public let modes: [String]

        public var runtime: Runtime { Runtime(rawValue: id) }

        public var supportsBrowserViewport: Bool {
            runtime == .browser && features.contains("browserViewport")
        }

        public func supports(_ path: String) -> Bool {
            validPath(path) && extensions.contains(where: path.hasSuffix)
        }

        public func breakpointExtensions(entry: String) -> [String] {
            guard supports(entry) else { return [] }
            if features.contains("browser"), entry.hasSuffix(".html") {
                return [".tsx", ".jsx", ".ts", ".js", ".mts", ".mjs"]
            }
            if entry.hasSuffix(".csproj") || entry.hasSuffix(".dll") { return [".cs"] }
            return []
        }

        public func acceptsBreakpointSource(_ path: String, entry: String) -> Bool {
            validPath(path) && breakpointExtensions(entry: entry).contains(where: path.hasSuffix)
        }

        fileprivate var valid: Bool {
            id.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$"#, options: .regularExpression) != nil
                && !label.isEmpty && !extensions.isEmpty
                && extensions.allSatisfy { $0.hasPrefix(".") && $0.count > 1 }
                && modes.contains(where: { $0 == "run" || $0 == "test" })
        }

        fileprivate static let legacy = [
            Adapter(id: "node", label: "Node.js", extensions: [".js", ".cjs", ".mjs"], features: [], modes: ["run"]),
            Adapter(id: "python", label: "Python", extensions: [".py"], features: [], modes: ["run"]),
        ]
    }

    public enum State: String, Decodable, Sendable {
        case starting, running, paused, ended, error

        public var active: Bool { self == .starting || self == .running || self == .paused }
    }

    public struct Frame: Decodable, Sendable {
        public let id: Int?
        public let name: String
        public let path: String
        public let line: Int
    }

    public struct Variable: Decodable, Sendable {
        public let name: String
        public let value: String
        public let reference: Int?
    }

    public struct Point: Decodable, Equatable, Sendable {
        public let path: String
        public let line: Int
        public let condition: String?
    }

    public struct Thread: Decodable, Identifiable, Sendable {
        public let id: Int
        public let name: String
    }

    public let runtime: Runtime
    public let path: String
    public let state: State
    public let line: Int?
    public let reason: String?
    public let output: String
    public let breakpoints: [Int]
    public let frames: [Frame]
    public let variables: [Variable]
    public let points: [Point]?
    public let threads: [Thread]?
    public let threadId: Int?
    public let frameId: Int?
    public let exception: String?
    public let breakOnExceptions: Bool?
    public let screenshot: String?
    public let page: String?
    public let browserInput: Bool?
    public let viewportWidth: Int?
    public let viewportHeight: Int?
    public let watches: [Variable]?
    public let expanded: [Variable]?

    /// Only legacy snapshots omit both dimensions. Never clamp a malformed
    /// acknowledgement into a different coordinate space.
    public var viewport: CodeBrowserViewport? {
        if viewportWidth == nil && viewportHeight == nil { return .legacy }
        guard let viewportWidth, let viewportHeight else { return nil }
        let value = CodeBrowserViewport(width: viewportWidth, height: viewportHeight)
        return value.width == viewportWidth && value.height == viewportHeight ? value : nil
    }

    /// Project and browser entries may stop in a separate source file.
    public var pausedLocation: Point? {
        guard state == .paused else { return nil }
        if !frames.isEmpty {
            // An unavailable frame is not evidence that execution stopped in the launch file.
            let selected = frameId.map { id in frames.first { $0.id == id } } ?? frames.first
            guard let selected, selected.line > 0, Self.validSource(selected.path) else { return nil }
            return Point(path: selected.path, line: selected.line, condition: nil)
        }
        guard frameId == nil, let line, line > 0, Self.validSource(path) else { return nil }
        return Point(path: path, line: line, condition: nil)
    }

    private static func validSource(_ path: String) -> Bool {
        validPath(path) && ![".dll", ".csproj"].contains(where: path.lowercased().hasSuffix)
    }

    public var capture: Data? {
        Self.decodeCapture(screenshot)
    }

    static func decodeCapture(_ screenshot: String?) -> Data? {
        guard let screenshot, screenshot.hasPrefix("/9j/"), screenshot.utf8.count < 500_000 else { return nil }
        return Data(base64Encoded: screenshot)
    }

    public static func validPath(_ path: String) -> Bool {
        let blocked = #"^(?:\.{1,2}|\.git|\.env(?:\..*)?|\.ssh|\.npmrc|\.netrc|id_rsa|.*\.(?:key|pem|pfx|p12))$"#
        return (1...511).contains(path.utf16.count) && !path.contains("\\") && !path.contains(":")
            && path.rangeOfCharacter(from: .controlCharacters) == nil
            && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { component in
                !component.isEmpty
                    && component.range(of: blocked, options: [.regularExpression, .caseInsensitive]) == nil
            }
    }

    public static func validBreakpoints(_ lines: [Int]) -> Bool {
        lines.count <= 64 && Set(lines).count == lines.count && lines.allSatisfy { (1...1_000_000).contains($0) }
    }

    public static func validWatch(_ expression: String) -> Bool {
        let path = #"^[A-Za-z_$][A-Za-z0-9_$]*(?:\.[A-Za-z_$][A-Za-z0-9_$]*){0,5}$"#
        return expression.utf8.count <= 120 && expression.rangeOfCharacter(from: .controlCharacters) == nil
            && expression.range(of: path, options: .regularExpression) != nil
    }

    public static func validCondition(_ condition: String) -> Bool {
        if condition.isEmpty { return true }
        let comparison = #"^[A-Za-z_$][A-Za-z0-9_$]* *(?:==|!=|<=|>=|<|>) *"#
        let literal = #"(?:-?[0-9]+(?:\.[0-9]+)?|true|false|True|False|"[A-Za-z0-9 _.-]*")$"#
        return condition.utf8.count <= 120 && condition.rangeOfCharacter(from: .controlCharacters) == nil
            && condition.range(of: comparison + literal, options: .regularExpression) != nil
    }
}

/// A session attachment. Its revision identifies the snapshot at capture time.
public struct CodeDebugEvidence: Decodable, Sendable {
    public let label: String
    public let revision: String
    public let jpeg: String

    public var capture: Data? {
        CodeDebugger.decodeCapture(jpeg)
    }
}
