import Foundation

extension CodeDebugger {
    public enum Action: Sendable, Equatable {
        case start(
            Runtime, path: String, lines: [Int], mode: String? = nil,
            breakpointPath: String? = nil
        )
        case breakpoints([Int])
        case fileBreakpoints(path: String, lines: [Int], conditions: [String])
        case next, stepIn, stepOut, resume, pause, stop
        case restart
        case frame(Int)
        case thread(Int)
        case expand(Int)
        case watch(String)
        case exceptions(Bool)
        case capture
        case click(x: Int, y: Int)
        case startBrowser(path: String, viewport: CodeBrowserViewport? = nil)
        case browserInput(CodeBrowserInput)

        public func allowed(in shell: CodeShell) -> Bool {
            guard shell.dap == true, !shell.id.isEmpty, !shell.revision.isEmpty,
                shell.sequence >= 0, shell.sequence < Int.max
            else { return false }
            if case .startBrowser(let path, let viewport) = self {
                return (viewport == nil || shell.supportsBrowserViewport)
                    && Self.start(.browser, path: path, lines: [], mode: "run").allowed(in: shell)
            }
            if case .start(let runtime, let path, let lines, let mode, let breakpointPath) = self {
                guard let adapter = shell.debugAdapter(for: runtime) else { return false }
                if let breakpointPath {
                    guard shell.adapters != nil, !lines.isEmpty,
                        adapter.acceptsBreakpointSource(breakpointPath, entry: path)
                    else { return false }
                }
                return shell.debug?.state.active != true && adapter.supports(path)
                    && validBreakpoints(lines) && adapter.modes.contains(mode ?? "run")
                    && (mode == nil || shell.adapters != nil)
                    && (mode == nil || mode == "run" || mode == "test")
            }

            guard let debug = shell.debug else { return false }
            if self == .stop { return debug.state.active }
            guard let adapter = shell.debugAdapter(for: debug.runtime) else { return false }
            let paused = debug.state == .paused
            let running = debug.state == .running
            let interactive = paused || running
            let advanced = shell.adapters != nil
            let features = adapter.features

            switch self {
            case .start, .startBrowser, .stop:
                return false
            case .breakpoints(let lines):
                return interactive && validBreakpoints(lines)
            case .fileBreakpoints(let path, let lines, let conditions):
                return interactive && advanced && validPath(path) && validBreakpoints(lines)
                    && conditions.count == lines.count && conditions.allSatisfy(validCondition)
                    && (features.contains("conditional") || conditions.allSatisfy { $0.isEmpty })
            case .next, .stepIn, .stepOut, .resume:
                return paused
            case .pause:
                return running
            case .restart:
                return interactive && advanced
            case .frame(let id):
                return paused && advanced && debug.frames.contains { $0.id == id }
            case .thread(let id):
                return paused && features.contains("threads") && debug.threads?.contains { $0.id == id } == true
            case .expand(let reference):
                let available = debug.variables + (debug.expanded ?? []) + (debug.watches ?? [])
                return paused && features.contains("variables") && reference > 0
                    && available.contains { $0.reference == reference }
            case .watch(let expression):
                let names = debug.watches?.map(\.name) ?? []
                return paused && features.contains("watches") && validWatch(expression)
                    && (names.count < 8 || names.contains(expression))
            case .exceptions:
                return interactive && features.contains("exceptions")
            case .capture:
                return interactive && features.contains("browser")
            case .click(let x, let y):
                return running && features.contains("browser")
                    && debug.viewport?.contains(x: x, y: y) == true
            case .browserInput(let input):
                return input.allowed(in: shell)
            }
        }
    }
}

struct DebugRequest: Encodable {
    let op = "debug"
    let id: String
    let sequence: Int
    let action: String
    var runtime: CodeDebugger.Runtime?
    var path: String?
    var lines: [Int]?
    var mode: String?
    var breakpointPath: String?
    var conditions: [String]?
    var frameId: Int?
    var threadId: Int?
    var reference: Int?
    var expression: String?
    var enabled: Bool?
    var x: Int?
    var y: Int?
    var width: Int?
    var height: Int?
    var operation: String?
    var text: String?
    var key: String?
    var deltaX: Int?
    var deltaY: Int?

    init(_ choice: CodeDebugger.Action, shell: CodeShell) throws {
        guard choice.allowed(in: shell) else { throw NetworkError.invalidResponse }
        id = shell.id
        sequence = shell.sequence
        switch choice {
        case .start(let runtime, let path, let lines, let mode, let breakpointPath):
            action = "start"
            self.runtime = runtime
            self.path = path
            self.lines = lines
            self.mode = mode
            self.breakpointPath = breakpointPath
        case .startBrowser(let path, let viewport):
            action = "start"
            runtime = .browser
            self.path = path
            lines = []
            mode = "run"
            width = viewport?.width
            height = viewport?.height
        case .browserInput(let input):
            action = "browserInput"
            switch input {
            case .text(let text):
                operation = "text"
                self.text = text
            case .key(let key):
                operation = "key"
                self.key = key
            case .scroll(let x, let y, let deltaX, let deltaY):
                operation = "scroll"
                self.x = x
                self.y = y
                self.deltaX = deltaX
                self.deltaY = deltaY
            case .back: operation = "back"
            case .forward: operation = "forward"
            case .reload: operation = "reload"
            case .resize(let viewport):
                operation = "resize"
                width = viewport.width
                height = viewport.height
            }
        case .breakpoints(let lines):
            action = "breakpoints"
            self.lines = lines
        case .fileBreakpoints(let path, let lines, let conditions):
            action = "breakpoints"
            self.path = path
            self.lines = lines
            if conditions.contains(where: { !$0.isEmpty }) {
                self.conditions = conditions
            }
        case .next: action = "next"
        case .stepIn: action = "stepIn"
        case .stepOut: action = "stepOut"
        case .resume: action = "continue"
        case .pause: action = "pause"
        case .stop: action = "stop"
        case .restart: action = "restart"
        case .frame(let id):
            action = "frame"
            frameId = id
        case .thread(let id):
            action = "thread"
            threadId = id
        case .expand(let reference):
            action = "expand"
            self.reference = reference
        case .watch(let expression):
            action = "watch"
            self.expression = expression
        case .exceptions(let enabled):
            action = "exceptions"
            self.enabled = enabled
        case .capture: action = "capture"
        case .click(let x, let y):
            action = "click"
            self.x = x
            self.y = y
        }
    }
}

extension CodeWorkspaceClient {
    /// Send once. Re-read or reconnect after a lost receipt instead of replaying a step.
    public func debug(_ action: CodeDebugger.Action, in shell: CodeShell, sessionID: String) async throws -> CodeShell {
        let body = try DebugRequest(action, shell: shell)
        let result: CodeShell = try await api.requestJSON(
            "\(CodeRoute.sessions.path)/\(codeSessionSegment(sessionID))/shell",
            method: .POST, payload: body)
        guard result.id == shell.id, result.revision == shell.revision, result.sequence == shell.sequence + 1,
            result.dap == true, (shell.debugOnly == true) == (result.debugOnly == true)
        else { throw NetworkError.invalidResponse }
        return result
    }
}
