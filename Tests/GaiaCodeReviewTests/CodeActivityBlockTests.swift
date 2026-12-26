import Foundation
import XCTest
@testable import GaiaCodeReview
import GaiaSDK

final class CodeActivityBlockTests: XCTestCase {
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
        XCTAssertEqual(blocks.map { $0.entries.count }, [1, 6, 1, 1])
        XCTAssertEqual(blocks[1].id, CodeActivityBlock.blocks(Array(entries.prefix(2)))[1].id)
        XCTAssertEqual(blocks[1].summary, "Edited 2 files, read a file, ran 2 commands")
        XCTAssertEqual(blocks[1].state, "failed")
        XCTAssertEqual(blocks[2].state, "running")
    }
}
