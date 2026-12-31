import Foundation
import XCTest

@testable import GaiaCodeReview

final class CodeMessageTests: XCTestCase {
    private func pullRequest(_ number: Int) throws -> URL {
        var link = URLComponents()
        link.scheme = "https"
        link.host = "github.com"
        link.path = ["", "example", "calendar", "pull", String(number)].joined(separator: "/")
        return try XCTUnwrap(link.url)
    }

    func testParagraphSpacingIsIndependentOfVerifiedLinks() throws {
        let link = try pullRequest(7)
        let reply = "First **change**.\r\nStill here.\r\n \t\r\n\r\n- [#7](\(link))\n\nDone."
        let parts = MessageBlock.parse(reply, verified: [link])
        XCTAssertEqual(parts.map(\.source), ["First **change**.\nStill here.", "- [#7](\(link))", "Done."])
        XCTAssertEqual(MessageBlock.parse(reply).map(\.source), parts.map(\.source))
        XCTAssertEqual(parts.map(\.id), [0, 1, 2])
        XCTAssertEqual(parts[1].content.runs.compactMap(\.link), [link])
    }

    func testLongOutputDoesNotCreateAnUnboundedStack() {
        let output = Array(repeating: "note", count: 300).joined(separator: "\n\n")
        XCTAssertEqual(MessageBlock.parse(output).map(\.source), [output])
    }

    func testOnlyVerifiedPullRequestsBecomeLinksAndTables() throws {
        let url = try pullRequest(7)
        let table = "| Repository | PR | Status |\n|---|---|---|\n| Calendar | [#7](\(url)) | Draft |"
        XCTAssertNil(MessageBlock.parse(table).first?.summary)
        XCTAssertNil(MessageBlock.parse(table.replacingOccurrences(of: "#7", with: "#8"), verified: [url]).first?.summary)
        let output = MessageBlock.parse("Done.\n\n\(table)\n\nNo merges.", verified: [url])
        XCTAssertEqual(output.map(\.source), ["Done.", table, "No merges."])
        XCTAssertEqual(output[1].summary?.rows.first?.url, url)
        let plain = "See [#7](\(url)) or [#8](https://github.com/another/repo/pull/8)."
        XCTAssertEqual(MessageBlock.parse(plain, verified: [url]).first?.content.runs.compactMap(\.link), [url])
        XCTAssertEqual(MessageBlock.parse(plain).first?.content.runs.compactMap(\.link), [])
        let bullets = "- [example/calendar #7](\(url))\n- [wrong/project #7](\(url))"
        XCTAssertEqual(MessageBlock.parse(bullets, verified: [url]).first?.content.runs.compactMap(\.link), [url])
    }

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
