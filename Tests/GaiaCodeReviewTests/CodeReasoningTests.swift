import GaiaSDK
import XCTest
@testable import GaiaCodeReview

final class CodeReasoningTests: XCTestCase {
    func testChoicesStayWithTheirModelAndResetWhenSupportChanges() throws {
        let decoder = JSONDecoder()
        let session = try decoder.decode(CodeSession.self, from: Data("""
        {"id":"one","title":"Fix","repository":"Calendar","branch":"dev","host":"QA","model":"A",
         "reasoningEffort":"low","state":"review","version":1,"updatedAt":"2026-12-20T00:00:00Z"}
        """.utf8))
        func catalog(_ levels: [String]) throws -> CodeCapabilities {
            let object: [String: Any] = [
                "enabled": true, "version": 1, "canCreate": true, "canReview": true, "targets": [],
                "models": ["A", "B", "C"], "reasoningEfforts": ["A": levels, "B": ["none", "max"]]
            ]
            return try decoder.decode(CodeCapabilities.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let original = try catalog(["low", "xhigh"])
        var choices = CodeReasoningPreferences()
        XCTAssertEqual(choices.selection(for: "A", in: original, previous: session), .level("low"))
        choices.select(.level("xhigh"), for: "A")
        XCTAssertNil(choices.parameter(for: "B", in: original, previous: session))
        XCTAssertNil(choices.parameter(for: "C", in: original, previous: session))
        choices.select(.level("none"), for: "B")
        XCTAssertEqual(choices.parameter(for: "B", in: original, previous: session), .level("none"))
        XCTAssertEqual(choices.parameter(for: "A", in: original, previous: session), .level("xhigh"))
        XCTAssertEqual(choices.parameter(for: "A", in: try catalog(["low"]), previous: session), .automatic)
        choices.select(.automatic, for: "A")
        XCTAssertEqual(choices.parameter(for: "A", in: original, previous: session), .automatic)
        XCTAssertNil(choices.parameter(for: "A", in: nil, previous: session))
    }
}
