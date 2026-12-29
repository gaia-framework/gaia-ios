import Foundation
import GaiaSDK
import XCTest
@testable import GaiaCodeReview

@MainActor
final class CodeTurnDraftTests: XCTestCase {
    private func unexpectedAction(_ action: CodeTurnView.DraftAction) {
        XCTFail("Reading available actions must not issue a draft: \(action)")
    }

    private func turn(_ status: String? = nil, prompt: String = "  Prompt\n",
                      summary: String = "**Raw**\n\nReply") throws -> CodeTurnView {
        var row: [String: Any] = ["prompt": prompt, "summary": summary]
        if let status {
            row["activity"] = ["id": "run", "startedAt": "2026-01-01T00:00:00Z",
                               "status": status, "entries": []] as [String: Any]
        }
        let data = try JSONSerialization.data(withJSONObject: row)
        return CodeTurnView(turn: try JSONDecoder().decode(CodeSession.Turn.self, from: data))
    }

    func testHostOptInPreservesRawMessages() throws {
        let plain = try turn()
        XCTAssertNil(plain.promptAction)
        XCTAssertNil(plain.replyAction)
        for view in [plain, try turn("completed")] {
            let paired = view.draftActions(unexpectedAction)
            XCTAssertEqual(paired.promptAction, .reusePrompt("  Prompt\n"))
            XCTAssertEqual(paired.replyAction, .quoteReply("**Raw**\n\nReply"))
        }
    }

    func testOnlyFinalRepliesCanBeQuoted() throws {
        for status in ["running", "failed", "stopped"] {
            XCTAssertNil(try turn(status).draftActions(unexpectedAction).replyAction)
        }
        XCTAssertNil(try turn().draftActions(allowQuote: false, unexpectedAction).replyAction)
        let empty = try turn(prompt: " \n", summary: "Task stopped.").draftActions(unexpectedAction)
        XCTAssertNil(empty.promptAction)
        XCTAssertNil(empty.replyAction)
        XCTAssertNil(try turn(summary: "\t").draftActions(unexpectedAction).replyAction)
    }
}
