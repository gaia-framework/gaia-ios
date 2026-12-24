import Foundation
import XCTest

@testable import GaiaSDK

final class CodeDebuggerCapabilitiesTests: XCTestCase {
    private let adapter = """
        {"id":"web","label":"Web UI","extensions":[".html",".tsx"],
         "features":["conditional","variables","exceptions","threads","browser","watches","tests"],
         "modes":["run","test"]}
        """

    private func lease(state: String? = "paused", catalog: String? = nil) throws -> CodeShell {
        let debug = state.map {
            """
            ,"debug":{"state":"\($0)","runtime":"web","path":"index.html",
            "breakpoints":[1],"frames":[{"id":5,"name":"Main","path":"Clock.tsx","line":8}],
            "output":"","exception":"example","points":[{"path":"Clock.tsx","line":8,"condition":"value == 3"}],
            "threads":[{"id":3,"name":"worker"}],"threadId":3,"frameId":5,
            "variables":[{"name":"clock","value":"Object","reference":9}],
            "watches":[{"name":"clock.ticks","value":"1"}],"expanded":[{"name":"ticks","value":"1"}]}
            """
        } ?? ""
        let json = """
            {"id":"session","revision":"tree","output":"","sequence":15,"dap":true,
             "adapters":[\(catalog ?? adapter)]\(debug)}
            """
        return try JSONDecoder().decode(CodeShell.self, from: Data(json.utf8))
    }

    private func payload(_ choice: CodeDebugger.Action, in shell: CodeShell) throws -> [String: Any] {
        let data = try JSONEncoder().encode(DebugRequest(choice, shell: shell))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testRuntimeCatalogIsDataDrivenAcrossLanguageFamilies() throws {
        let examples = [
            ("node", ".mjs"), ("python", ".py"), ("typescript", ".ts"), ("browser", ".tsx"),
            ("dotnet", ".csproj"), ("go", ".go"), ("cpp", ".cpp"), ("rust", ".rs"), ("java", ".java"),
            ("future-adapter", ".other"),
        ]
        let catalog = examples.map { runtime, ext in
            """
            {"id":"\(runtime)","label":"\(runtime)","extensions":["\(ext)"],"features":[],"modes":["run"]}
            """
        }.joined(separator: ",")
        let shell = try lease(state: nil, catalog: catalog)
        XCTAssertEqual(shell.debugAdapters.map(\.id), examples.map { $0.0 })
        for (id, ext) in examples {
            let file = "src/entry" + ext
            let runtime = CodeDebugger.Runtime(rawValue: id)
            let launch = CodeDebugger.Action.start(runtime, path: file, lines: [], mode: "run")
            XCTAssertEqual(try payload(launch, in: shell)["runtime"] as? String, id)
            let test = CodeDebugger.Action.start(runtime, path: file, lines: [], mode: "test")
            XCTAssertFalse(test.allowed(in: shell))
        }
    }

    func testOnlyAdvertisedLaunchModesAndPathsCanStart() throws {
        let shell = try lease(state: nil)
        let runtime = try XCTUnwrap(shell.debugAdapters.first?.runtime)
        let action = CodeDebugger.Action.start(runtime, path: "test/Clock.tsx", lines: [3], mode: "test")
        let body = try payload(action, in: shell)
        XCTAssertEqual(body["action"] as? String, "start")
        XCTAssertEqual(body["runtime"] as? String, "web")
        XCTAssertEqual(body["mode"] as? String, "test")
        XCTAssertFalse(action.allowed(in: try lease()))
        XCTAssertFalse(action.allowed(in: try lease(state: nil, catalog: "")))
        XCTAssertFalse(action.allowed(in: try lease(state: nil, catalog: "\(adapter),\(adapter)")))
        XCTAssertFalse(CodeDebugger.Action.start(.node, path: "main.js", lines: []).allowed(in: shell))
        for path in ["../index.html", "src/.env/index.html", "main.js"] {
            XCTAssertFalse(CodeDebugger.Action.start(runtime, path: path, lines: []).allowed(in: shell))
        }
        let invalid = CodeDebugger.Action.start(runtime, path: "app.tsx", lines: [], mode: "install")
        XCTAssertFalse(invalid.allowed(in: shell))
    }

    func testInspectionOnlyUsesCurrentReferences() throws {
        let shell = try lease()
        let debug = try XCTUnwrap(shell.debug)
        XCTAssertEqual(debug.points?.first?.condition, "value == 3")
        XCTAssertEqual(debug.expanded?.first?.value, "1")
        XCTAssertEqual(debug.watches?.first?.name, "clock.ticks")
        XCTAssertEqual(debug.exception, "example")

        let requests: [(CodeDebugger.Action, String, Int)] = [
            (.frame(5), "frameId", 5), (.thread(3), "threadId", 3), (.expand(9), "reference", 9),
        ]
        for (action, field, expected) in requests {
            XCTAssertEqual(try payload(action, in: shell)[field] as? Int, expected)
            XCTAssertFalse(action.allowed(in: try lease(state: "running")))
        }
        for invalid: CodeDebugger.Action in [.thread(5), .frame(3), .expand(2), .expand(-1)] {
            XCTAssertFalse(invalid.allowed(in: shell))
        }
        XCTAssertEqual(try payload(.restart, in: shell)["action"] as? String, "restart")
        XCTAssertEqual(try payload(.exceptions(false), in: shell)["enabled"] as? Bool, false)
    }

    func testConditionsAndWatches() throws {
        let shell = try lease()
        let value = CodeDebugger.Action.fileBreakpoints(path: "Clock.tsx", lines: [2, 7], conditions: ["", "x == 1"])
        let body = try payload(value, in: shell)
        XCTAssertEqual(body["conditions"] as? [String], ["", "x == 1"])
        XCTAssertEqual(body["path"] as? String, "Clock.tsx")
        XCTAssertEqual(body["action"] as? String, "breakpoints")
        XCTAssertEqual(try payload(.watch("clock.ticks"), in: shell)["expression"] as? String, "clock.ticks")
        let incorrect = CodeDebugger.Action.fileBreakpoints(path: "Clock.tsx", lines: [2], conditions: [])
        XCTAssertFalse(incorrect.allowed(in: shell))
        for unsafe in ["x()", "x=3", "x >= call()", "x;f()", "x\n"] {
            XCTAssertFalse(CodeDebugger.validCondition(unsafe))
            XCTAssertFalse(CodeDebugger.Action.watch(unsafe).allowed(in: shell))
        }
    }

    func testBrowserClicksOnlyWhileRunningInsideViewport() throws {
        let paused = try lease()
        let running = try lease(state: "running")
        XCTAssertTrue(CodeDebugger.Action.capture.allowed(in: paused))
        XCTAssertTrue(CodeDebugger.Action.capture.allowed(in: running))
        let click = CodeDebugger.Action.click(x: 1279, y: 719)
        XCTAssertFalse(click.allowed(in: paused))
        XCTAssertEqual(try payload(click, in: running)["x"] as? Int, 1279)
        XCTAssertFalse(CodeDebugger.Action.click(x: 1280, y: 25).allowed(in: running))
        XCTAssertFalse(CodeDebugger.Action.click(x: 0, y: -1).allowed(in: running))
        XCTAssertFalse(CodeDebugger.Action.capture.allowed(in: try lease(state: "ended")))
    }
}
