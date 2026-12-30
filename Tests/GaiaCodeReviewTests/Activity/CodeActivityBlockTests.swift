import Foundation
import XCTest
@testable import GaiaCodeReview
import GaiaSDK

final class CodeActivityBlockTests: XCTestCase {
    func testAnswersAndSkipsStayBetweenTheSurroundingOperationsAfterReload() throws {
        let raw = """
        {"clarifications":[{"question":"Zone?","answer":"Local time"},{"question":"Color?"}],
         "activity":{"id":"turn","startedAt":"0","status":"completed","entries":[
           {"kind":"tool","operation":"read","at":"1","text":"Read"},
           {"kind":"clarification","id":"clarification:0","at":"2026-08-15T16:18:01.123Z","text":"Question answered"},
           {"kind":"clarification","id":"clarification:1","at":"2026-08-15T16:18:01.123Z","text":"Question skipped"},
           {"kind":"tool","operation":"edit","at":"2","text":"Edited"},
           {"kind":"clarification","id":"clarification:0","at":"2","text":"Retry"},
           {"kind":"clarification","id":"clarification:99","at":"3","text":"Unknown"}
         ]}}
        """
        let turn = try JSONDecoder().decode(CodeSession.Turn.self, from: Data(raw.utf8))
        let entries = try XCTUnwrap(turn.activity?.entries)
        let replies = try XCTUnwrap(turn.clarifications)
        let live = CodeActivityBlock.blocks(Array(entries.prefix(3)), clarifications: replies)
        let blocks = CodeActivityBlock.blocks(entries, clarifications: replies)
        XCTAssertEqual(blocks.map(\.id), ["0-1", "clarification:0", "clarification:1", "3-2"])
        XCTAssertEqual(live.map(\.id), blocks.prefix(3).map(\.id))
        XCTAssertEqual(blocks[1].clarification?.answer, "Local time")
        XCTAssertEqual(blocks[1].entries.first?.at, "2026-08-15T16:18:01.123Z")
        XCTAssertNotNil(blocks[1].resolvedAt)
        XCTAssertNil(blocks[2].resolvedAt)
        XCTAssertEqual(blocks[2].clarification?.question, "Color?")
        XCTAssertNil(blocks[2].clarification?.answer)
        XCTAssertEqual(blocks[3].summary, "Edited a file")
    }

    func testMissingMarkersPreserveRepliesOnceWithoutInventingTimes() throws {
        let events = """
        [{"kind":"progress","at":"2","text":"Working"},
         {"kind":"clarification","id":"clarification:1","at":"3","text":"Question skipped"}]
        """
        let raw = #"[{"question":"Zone?","answer":"Local time"},{"question":"Color?"}]"#
        let replies = try JSONDecoder().decode([CodeSession.Clarification].self, from: Data(raw.utf8))
        let entries = try JSONDecoder().decode([CodeSession.Activity.Entry].self, from: Data(events.utf8))
        let partial = CodeActivityBlock.blocks(entries, clarifications: replies, omitted: true)
        XCTAssertEqual(partial.map(\.id), ["clarification:0", "0-2", "clarification:1"])
        XCTAssertTrue(partial[0].entries.isEmpty)
        XCTAssertNil(partial[0].resolvedAt)
        let legacy = CodeActivityBlock.blocks([entries[0]], clarifications: replies)
        XCTAssertEqual(legacy.map(\.id), ["0-2", "clarification:0", "clarification:1"])
        let missing = CodeActivityBlock.blocks(entries)
        XCTAssertEqual(missing.map(\.id), ["0-2"])
    }

    func testOnlyVisibleSummariesAreNumberedAndEachRunStartsAtOne() throws {
        let events = [
            ["kind": "reasoning", "at": "1", "text": "First"],
            ["kind": "progress", "at": "2", "text": "Working"],
            ["kind": "reasoning", "at": "3", "text": "  "],
            ["kind": "tool", "at": "4", "text": "Read", "operation": "read"],
            ["kind": "reasoning", "at": "5", "text": "Second"]
        ]
        let data = try JSONSerialization.data(withJSONObject: events)
        let entries = try JSONDecoder().decode([CodeSession.Activity.Entry].self, from: data)
        let blocks = CodeActivityBlock.blocks(entries)
        XCTAssertEqual(blocks.map(\.reasoningPosition), [1, nil, nil, 2])
        XCTAssertEqual(blocks.map(\.reasoningCount), [2, 0, 0, 2])
        let next = CodeActivityBlock.blocks([entries[4]])
        XCTAssertEqual(next.first?.reasoningPosition, 1)
        XCTAssertEqual(next.first?.reasoningCount, 1)
    }

    func testLargeTimelinePreservesFilesAndPublicSummaryOrder() throws {
        let edits = (0..<4000).map { index in
            ["kind": "tool", "id": String(index), "operation": "edit",
             "state": "completed", "at": "0", "text": "Edited", "path": "file-\(index % 800)"]
        }
        let notices = [
            ["kind": "reasoning", "at": "1", "text": "  \n "],
            ["kind": "reasoning", "at": "2", "text": "Public summary"],
            ["kind": "compaction", "at": "3", "text": "Compacted"]
        ]
        let data = try JSONSerialization.data(withJSONObject: edits + notices)
        let events = try JSONDecoder().decode([CodeSession.Activity.Entry].self, from: data)
        let blocks = CodeActivityBlock.blocks(events)
        XCTAssertEqual(blocks.map { $0.entries.count }, [4000, 1, 1])
        XCTAssertEqual(blocks[0].summary, "Edited 800 files")
        XCTAssertEqual(blocks[1].entries.first?.text, "Public summary")
        XCTAssertEqual(blocks[2].entries.first?.kind, "compaction")
    }

    func testAdjacentToolsOnlyWithDistinctPathsAndStableIdentity() throws {
        let raw = """
        [{"kind":"progress","at":"0","text":"Starting"},
         {"kind":"tool","id":"first","at":"1","text":"Edit","operation":"edit","path":"A","state":"completed"},
         {"kind":"tool","at":"2","text":"Edit","operation":"edit","path":"A","state":"completed"},
         {"kind":"tool","at":"3","text":"Create","operation":"create","path":"B","state":"completed"},
         {"kind":"tool","at":"4","text":"Read","operation":"read","path":"C","state":"completed"},
         {"kind":"tool","at":"5","text":"Run","operation":"check","state":"failed"},
         {"kind":"tool","at":"6","text":"Run","operation":"check","state":"completed"},
         {"kind":"reasoning","at":"7","text":"Review"},
         {"kind":"tool","at":"8","text":"Run","operation":"check","state":"running"},
         {"kind":"tool","at":"9","text":"Legacy"}]
        """
        let entries = try JSONDecoder().decode([CodeSession.Activity.Entry].self, from: Data(raw.utf8))
        let blocks = CodeActivityBlock.blocks(entries)
        XCTAssertEqual(blocks.map { $0.entries.count }, [1, 6, 1, 1, 1])
        XCTAssertEqual(blocks[1].id, CodeActivityBlock.blocks(Array(entries.prefix(2)))[1].id)
        XCTAssertEqual(blocks[1].summary, "Edited 2 files, read a file, ran 2 commands")
        XCTAssertEqual(blocks[1].state, "failed")
        XCTAssertEqual(blocks[2].entries.first?.kind, "reasoning")
        XCTAssertEqual(blocks[3].state, "running")
    }
}
