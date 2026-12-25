import Foundation
import XCTest

@testable import GaiaSDK

final class CodePatchPresentationTests: XCTestCase {
    private func file(_ hunk: String, status: String = "M") throws -> CodePatch.File {
        let patch = CodePatch(
            .init(
                revision: "review", diff: "diff --git a/App.swift b/App.swift\n" + hunk,
                truncated: false, checks: [], base: "base",
                files: [.init(previous: nil, path: "App.swift", status: status)]
            )
        )
        return try XCTUnwrap(patch.files.first)
    }

    private let mixed = """
        @@ -8,5 +11,6 @@
         import Foundation
        -import Helper
        -let a = 1
        -let café = "🌙"
        +import NewHelper
        +let a=1
        +let café = "🌍"
        +print(café)
         done()
        """

    func testInlinePreservesOriginalOrderAndHighlightsUnicode() throws {
        let source = try file(mixed)
        var options = CodePatch.DisplayOptions()
        let rows = source.displayRows(options: options, limit: 80)
        XCTAssertEqual(rows.map(\.id), source.lines.map(\.id))
        let highlights = rows.compactMap { row -> String? in
            guard case .single(let cell) = row, let range = cell.highlight else { return nil }
            return String(cell.line.text[range])
        }
        XCTAssertEqual(highlights, ["Helper", " = ", "\"🌙\"", "NewHelper", "=", "\"🌍\""])
        options.highlightWords = false
        for row in source.displayRows(options: options, limit: 80) {
            guard case .single(let cell) = row else { return XCTFail("Expected inline row") }
            XCTAssertNil(cell.highlight)
        }
    }

    func testFiltersKeepOriginalSourceNumbersAndCounts() throws {
        let source = try file(mixed)
        var options = CodePatch.DisplayOptions()
        options.hideImports = true
        options.hideWhitespace = true
        options.split = true
        let rows = source.displayRows(options: options, limit: 80)
        XCTAssertEqual(rows.count, 4)
        guard case .single(let header) = rows[0],
            case .pair(let old?, let new?) = rows[1],
            case .pair(nil, let inserted?) = rows[2],
            case .pair(let left?, let right?) = rows[3]
        else { return XCTFail("Expected header, replacement, addition and context") }
        XCTAssertEqual(header.line.kind, .header)
        XCTAssertEqual(old.line.before, 11)
        XCTAssertEqual(new.line.after, 14)
        XCTAssertEqual(inserted.line.after, 15)
        XCTAssertEqual(left.line.before, 12)
        XCTAssertEqual(right.line.after, 16)
        XCTAssertEqual(left.line.id, right.line.id)
        XCTAssertEqual(source.additions, 4)
        XCTAssertEqual(source.removals, 3)
        XCTAssertTrue(options.filtersActive)
        options.resetFilters()
        XCTAssertTrue(options.split)
        XCTAssertFalse(options.filtersActive)
        XCTAssertEqual(source.displayRows(options: options, limit: 80).count, 7)
    }

    func testNoPairingAcrossHunksOrOmittedPages() throws {
        let source = try file("@@ -1,1 +1,0 @@\n-a\n@@ -9,0 +10,1 @@\n+a\n@@ -25 +26 @@\n-old\n+new")
        var options = CodePatch.DisplayOptions()
        options.hideWhitespace = true
        options.split = true
        let rows = source.displayRows(options: options, limit: 6)
        XCTAssertEqual(rows.count, 6)
        guard case .pair(_?, nil) = rows[1],
            case .pair(nil, _?) = rows[3],
            case .pair(let old?, nil) = rows[5]
        else { return XCTFail("Unpaired lines must be visible") }
        XCTAssertNil(old.highlight)
        let full = source.displayRows(options: options, limit: 7)
        guard case .pair(_?, let new?) = full[5] else { return XCTFail("Replacement expected") }
        XCTAssertEqual(new.line.after, 26)
        XCTAssertTrue(source.displayRows(options: options, limit: -1).isEmpty)
    }

    func testImportFilteringKeepsStatementsAndSingleFileGutter() throws {
        let source = try file(
            """
            @@ -0,0 +1,7 @@
            +#include <iostream>
            +using Lib;
            +  from lib import helper
            +using var device = await open();
            +important()
            +import Foo
            +
            """,
            status: "A"
        )
        var options = CodePatch.DisplayOptions()
        options.hideImports = true
        options.hideWhitespace = true
        options.split = true
        let visible = source.displayRows(options: options, limit: 80)
        XCTAssertEqual(visible.count, 4)
        XCTAssertEqual(visible.map(\.id), [1, 5, 6, 8])
        guard case .single(let last) = visible.last else { return XCTFail("Use one new gutter") }
        XCTAssertEqual(last.line.after, 7)
    }

    func testLongLinesAndPartialFiltersAreLossless() throws {
        let long = String(repeating: "x", count: 5000)
        let source = try file("@@ -1,2 +1,2 @@\n-import Module\n-\(long)\n+setup()\n+\(long)y")
        var options = CodePatch.DisplayOptions()
        options.hideImports = true
        options.split = true
        let rows = source.displayRows(options: options, limit: 80)
        guard case .pair(nil, let call?) = rows[1], case .pair(let old?, let new?) = rows[2] else {
            return XCTFail("Visible additions should not shift up against unrelated removals")
        }
        XCTAssertEqual(call.line.text, "setup()")
        XCTAssertNil(old.highlight)
        XCTAssertNil(new.highlight)
        XCTAssertEqual(new.line.text, long + "y")
    }
}
