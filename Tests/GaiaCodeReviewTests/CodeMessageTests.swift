import Foundation
import XCTest

@testable import GaiaCodeReview

final class CodeMessageTests: XCTestCase {
    func testCopyCodePreservesExactMixedNewlinesIndentationAndBlankLines() throws {
        let source = "    let cafe\u{301} = 3  \r\n\tprint(3)\n\r\n"
        let message = "Greeting\r\n```swift\r\n\(source)\r\n```\r\nDone."
        let blocks = MessageBlock.parse(message)

        XCTAssertEqual(blocks.map(\.language), [nil, "swift", nil])
        let snippet = try XCTUnwrap(blocks.first(where: { $0.language != nil }))
        XCTAssertEqual(Data(snippet.source.utf8), Data(source.utf8))
    }

    func testIndependentSnippetsAcceptLongerClosersWithoutEndingAtInnerFences() {
        let message = "````md\n```\nz\n````\n~~~\nx\n~~~~"
        let snippets = MessageBlock.parse(message).filter { $0.language != nil }

        XCTAssertEqual(snippets.map(\.source), ["```\nz", "x"])
    }

    func testIncompleteFenceRemainsLiteralAndDoesNotOfferCopyCode() throws {
        let partial = "```swift\r\n  *literal*\r\n"
        let block = try XCTUnwrap(MessageBlock.parse("Start\n\(partial)").last)

        XCTAssertNil(block.language)
        XCTAssertEqual(block.source, partial)
        XCTAssertEqual(String(block.content.characters), partial)
    }
}
