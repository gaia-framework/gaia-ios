import Foundation
import XCTest

@testable import GaiaSDK

final class CodeMergeConflictTests: XCTestCase {
    private let block = "<<<<<<< Current\nours\n||||||| Base\nbase\n=======\ntheirs\n>>>>>>> Incoming\n"

    func testResolveOneBlockAtATimeWithoutLosingManualEdits() throws {
        let draft = "Manual edit\n" + block + "Context\n" + block + "Footer"
        let first = try XCTUnwrap(CodeMergeConflict(in: draft))
        XCTAssertEqual(first.line, 2)
        XCTAssertEqual(first.base, "base\n")
        XCTAssertEqual(first.current, "ours\n")
        XCTAssertEqual(first.incoming, "theirs\n")
        let next = try XCTUnwrap(first.resolving(.current, in: draft))
        XCTAssertEqual(next, "Manual edit\nours\nContext\n" + block + "Footer")
        let second = try XCTUnwrap(CodeMergeConflict(in: next))
        XCTAssertEqual(second.line, 4)
        let result = try XCTUnwrap(second.resolving(.incoming, in: next))
        XCTAssertEqual(result, "Manual edit\nours\nContext\ntheirs\nFooter")
        XCTAssertNil(CodeMergeConflict(in: result))
    }

    func testPreservesCRLFAndEmptyDeletions() throws {
        let draft = "Heading\r\n=======\r\n" + block
            .replacingOccurrences(of: "ours\n", with: "")
            .replacingOccurrences(of: "\n", with: "\r\n")
        let conflict = try XCTUnwrap(CodeMergeConflict(in: draft))
        XCTAssertEqual(conflict.line, 3)
        XCTAssertEqual(conflict.resolving(.current, in: draft), "Heading\r\n=======\r\n")
        XCTAssertEqual(conflict.resolving(.incoming, in: draft), "Heading\r\n=======\r\ntheirs\r\n")
    }

    func testRejectsStaleChoiceEvenIfUnicodeIsCanonicallyEquivalent() throws {
        let draft = "café\n" + block
        let conflict = try XCTUnwrap(CodeMergeConflict(in: draft))
        XCTAssertNil(conflict.resolving(.current, in: draft + "x"))
        XCTAssertNil(conflict.resolving(.incoming, in: draft.decomposedStringWithCanonicalMapping))
    }

    func testRejectsIncompleteNestedAndAmbiguousBlocks() {
        XCTAssertNil(CodeMergeConflict(in: "Heading\n=======\n"))
        XCTAssertNil(CodeMergeConflict(in: String(block.dropLast(5))))
        XCTAssertNil(CodeMergeConflict(in: "<<<<<<< Current\n" + block))
        XCTAssertNil(CodeMergeConflict(in: block.replacingOccurrences(of: "base\n", with: "base\n=======\n")))
        XCTAssertNil(CodeMergeConflict(in: block.replacingOccurrences(of: "||||||| Base\n", with: "")))
        XCTAssertNil(CodeMergeConflict(in: String(repeating: "a", count: 256 * 1024) + "\n" + block))
    }
}
