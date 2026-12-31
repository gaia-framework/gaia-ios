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

    func testUnifiedNumbersKeepSourceSpacingAndBothCoordinates() throws {
        let patch = try file("@@ -99999,3 +4,3 @@\n keep\n-    old\n+    new\n tail")
        XCTAssertEqual(patch.lines.map(\.unifiedNumber), [nil, 4, 100000, 5, 6])
        XCTAssertEqual(patch.lines.map(\.before), [nil, 99999, 100000, nil, 100001])
        XCTAssertEqual(patch.lines.map(\.after), [nil, 4, nil, 5, 6])
        XCTAssertEqual(patch.lines[2].text, "    old")
        XCTAssertEqual(patch.lines[3].text, "    new")
        XCTAssertEqual(patch.numberDigits, 6)
    }

    func testUnifiedNumbersSupportSingleSidedPatches() throws {
        let addition = try file("@@ -0,0 +1,2 @@\n+one\n+two", status: "A")
        let deletion = try file("@@ -1,2 +0,0 @@\n-one\n-two", status: "D")
        XCTAssertEqual(addition.lines.map(\.unifiedNumber), [nil, 1, 2])
        XCTAssertEqual(deletion.lines.map(\.unifiedNumber), [nil, 1, 2])
        let context = CodePatch.Line(id: 9, kind: .context, before: 22, after: nil, text: "fallback")
        XCTAssertEqual(context.unifiedNumber, 22)
    }

    private let composed = "caf\u{E9}.txt"
    private let decomposed = "cafe\u{301}.txt"

    private func unicodePatch(_ diff: String, paths: [String], truncated: Bool = false) -> CodePatch {
        CodePatch(.init(
            revision: "compared", diff: diff, truncated: truncated, checks: [], base: "index",
            files: paths.map { .init(previous: nil, path: $0, status: "M") }
        ))
    }

    private func block(_ path: String) -> String {
        """
        diff --git a/\(path) b/\(path)
        --- a/\(path)
        +++ b/\(path)
        @@ -1 +1 @@
        -old
        +new
        """
    }

    func testDiffMetadataUsesExactPathsForCanonicallyEquivalentFiles() {
        let paths = [composed, decomposed]
        let expected = paths.reversed().map { Data($0.utf8) }
        let reversed = paths.reversed().map { block($0) }.joined(separator: "\n")
        let patch = unicodePatch(reversed, paths: paths)
        XCTAssertEqual(patch.files.map { Data($0.path.utf8) }, expected)
        XCTAssertTrue(patch.files.allSatisfy(\.verifiedPath))

        let unlisted = unicodePatch(block(decomposed), paths: [composed])
        XCTAssertEqual(unlisted.files.first?.verifiedPath, false)
    }

    func testMissingAndTruncatedDiffPreserveBothUnicodePaths() {
        let paths = [composed, decomposed]
        let expected = paths.map { Data($0.utf8) }
        let missing = unicodePatch("", paths: paths)
        XCTAssertEqual(missing.files.map { Data($0.path.utf8) }, expected)
        XCTAssertTrue(missing.files.allSatisfy { !$0.verifiedPath })
        let partial = unicodePatch(block(composed), paths: paths, truncated: true)
        XCTAssertEqual(partial.files.map { Data($0.path.utf8) }, expected)
        XCTAssertEqual(partial.files.map(\.verifiedPath), [true, false])
    }

    func testCopyPathUsesExactMetadataEvenWhenTheBodyIsOmitted() {
        let path = "Source files/\(decomposed)"
        let partial = unicodePatch(block(composed), paths: [composed, path], truncated: true)
        let bytes = partial.files.compactMap(\.repositoryPath).map { Data($0.utf8) }

        XCTAssertEqual(bytes, [Data(composed.utf8), Data(path.utf8)])
        XCTAssertFalse(partial.files[1].verifiedPath)

        let headerOnly = unicodePatch("diff --git a/test b/test", paths: [])
        XCTAssertNil(headerOnly.files.first?.repositoryPath)
    }

    func testHunksCannotCrossCanonicallyEquivalentPaths() throws {
        let task = try JSONDecoder().decode(CodeSession.self, from: Data("""
        {"id":"task","version":4,"title":"Demo","state":"review","repository":"Repo",
        "host":"test","branch":"develop","model":"a","updatedAt":"2026-01-01T00:00:00Z",
        "review":{"revision":"working","checks":[],"diff":"","truncated":false}}
        """.utf8))
        let catalog = try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
        {"enabled":true,"canCreate":true,"canReview":true,"version":1,"targets":[],
        "interactive":true,"reviewScopes":true,"actions":["stage","unstage","stageHunk","unstageHunk"]}
        """.utf8))
        let paths = [composed, decomposed]
        let diff = paths.map { block($0) }.joined(separator: "\n")
        let patch = unicodePatch(diff, paths: paths)
        let hunks = patch.stageableHunks(scope: .unstaged, in: task, capabilities: catalog)
        XCTAssertEqual(hunks.count, 2)
        let hunk = try XCTUnwrap(hunks[3])
        XCTAssertTrue(hunk.path.utf8.elementsEqual(composed.utf8))
        XCTAssertThrowsError(try CodeStagingMutation(true, path: decomposed, in: task,
                                                     capabilities: catalog, requestId: UUID(), hunk: hunk))

        let mismatch = block(composed).replacingOccurrences(of: "--- a/\(composed)", with: "--- a/\(decomposed)")
        let invalid = unicodePatch(mismatch, paths: [composed])
        XCTAssertTrue(invalid.stageableHunks(scope: .unstaged, in: task, capabilities: catalog).isEmpty)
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
