import Foundation
import XCTest
@testable import GaiaSDK

final class CodeHunkTests: XCTestCase {
    private let diff = """
    diff --git a/demo.swift b/demo.swift
    index abcd..dcba 100644
    --- a/demo.swift
    +++ b/demo.swift
    @@ -1 +1 @@ context about the first line
    -old
    +new
    @@ -14,2 +14,3 @@ func demo()
     begin
    +more
     end
    """

    private func item(version: Int = 4, revision: String = "working", id: String = "task") throws -> CodeSession {
        try JSONDecoder().decode(CodeSession.self, from: Data("""
        {"id":"\(id)","version":\(version),"title":"Demo","state":"review","repository":"Repo",
        "host":"test","branch":"develop","model":"a","updatedAt":"2026-01-01T00:00:00Z",
        "review":{"revision":"\(revision)","checks":[],"diff":"","truncated":false}}
        """.utf8))
    }

    private func catalog(interactive: Bool = true, scopes: Bool = true,
                         both: Bool = true) throws -> CodeCapabilities {
        let other = both ? "unstageHunk" : "other"
        return try JSONDecoder().decode(CodeCapabilities.self, from: Data("""
        {"enabled":true,"canCreate":true,"canReview":true,"version":1,"targets":[],
        "interactive":\(interactive),"reviewScopes":\(scopes),"actions":["stage","unstage","stageHunk","\(other)"]}
        """.utf8))
    }

    private func patch(_ text: String? = nil, base: String? = "index", truncated: Bool = false,
                       status: String = "M") -> CodePatch {
        CodePatch(.init(revision: "compared", diff: text ?? diff, truncated: truncated, checks: [], base: base,
                        files: [.init(previous: nil, path: "demo.swift", status: status)]))
    }

    func testSelectSecondRangeInBothDirections() throws {
        let session = try item()
        let capabilities = try catalog()
        for scope in [CodeDiffScope.unstaged, .staged] {
            let selections = patch().stageableHunks(scope: scope, in: session, capabilities: capabilities)
            XCTAssertEqual(selections.count, 2)
            let selected = try XCTUnwrap(selections[7])
            XCTAssertEqual(selected.range, "@@ -14,2 +14,3 @@")
            XCTAssertEqual(selected.lastLineIndex, 6)
            let requestID = UUID()
            let mutation = try CodeStagingMutation(scope == .unstaged, path: "demo.swift", in: session,
                                                   capabilities: capabilities, requestId: requestID, hunk: selected)
            let data = try JSONEncoder().encode(mutation)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(Set(fields.keys), ["path","version","revision","hunk","action","requestId"])
            XCTAssertEqual(fields["revision"] as? String, "working")
            XCTAssertEqual(fields["hunk"] as? String, "index:compared:@@ -14,2 +14,3 @@")
            XCTAssertEqual(fields["action"] as? String, scope == .unstaged ? "stageHunk" : "unstageHunk")
            XCTAssertEqual(fields["requestId"] as? String, requestID.uuidString)
            XCTAssertEqual(fields["version"] as? Int, 4)
        }
    }

    func testWeakOrMissingEvidenceBlocksHunks() throws {
        let session = try item()
        let capabilities = try catalog()
        for source in [patch(base: nil), patch(truncated: true), patch(status: "A"), patch(status: "D"),
            patch(diff.replacingOccurrences(of: "index ", with: "old mode ")), patch(diff + "\n@@ -14 +14 @@"),
            patch(diff.replacingOccurrences(of: "new", with: "\u{fffd}")),
            patch(diff.replacingOccurrences(of: "+++ b/demo.swift", with: "+++ b/other.swift")),
            patch(diff.replacingOccurrences(of: "14,3", with: "14,4")), patch(diff + "\n@@ -1 +1 @@\n-x\n+y")] {
            XCTAssertTrue(source.stageableHunks(scope: .unstaged, in: session, capabilities: capabilities).isEmpty)
        }
        for caps in try [catalog(scopes: false), catalog(interactive: false), catalog(both: false)] {
            XCTAssertTrue(patch().stageableHunks(scope: .unstaged, in: session, capabilities: caps).isEmpty)
        }
        for scope in [CodeDiffScope.branch, .uncommitted, .last, .committed] {
            XCTAssertTrue(patch().stageableHunks(scope: scope, in: session, capabilities: capabilities).isEmpty)
        }
    }

    func testSelectionCannotCrossTaskVersionPathScopeOrReview() throws {
        let session = try item()
        let caps = try catalog()
        let hunk = try XCTUnwrap(patch().stageableHunks(scope: .unstaged, in: session, capabilities: caps)[4])
        for stale in try [item(version: 5), item(id: "other"), item(revision: "changed")] {
            XCTAssertThrowsError(try CodeStagingMutation(true, path: hunk.path, in: stale,
                                                         capabilities: caps, requestId: UUID(), hunk: hunk))
        }
        XCTAssertThrowsError(try CodeStagingMutation(false, path: hunk.path, in: session,
                                                     capabilities: caps, requestId: UUID(), hunk: hunk))
        XCTAssertThrowsError(try CodeStagingMutation(true, path: "other", in: session,
                                                     capabilities: caps, requestId: UUID(), hunk: hunk))
        let whole = try CodeStagingMutation(true, path: hunk.path, in: session,
                                            capabilities: caps, requestId: UUID(), hunk: nil)
        XCTAssertEqual(whole.action, "stage")
        XCTAssertNil(whole.hunk)
    }
}
