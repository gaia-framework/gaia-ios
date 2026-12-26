import Foundation
import XCTest
@testable import GaiaCodeReview
import GaiaSDK

final class CodeActivityBlockTests: XCTestCase {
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
