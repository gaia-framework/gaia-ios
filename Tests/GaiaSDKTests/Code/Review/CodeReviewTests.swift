import Foundation
import XCTest
@testable import GaiaSDK

final class CodeReviewTests: XCTestCase {
    func testNativeHandoffCarriesOneOpaqueSessionID() throws {
        let scheme = "gaia-code"
        let link = try XCTUnwrap(CodeHandoff("Code_A-b123"))
        let native = try XCTUnwrap(link.nativeURL)
        XCTAssertEqual(native.absoluteString, "\(scheme)://session/Code_A-b123")
        XCTAssertEqual(CodeHandoff(nativeURL: native), link)
        for path in ["session/", "person@session/abc", "session:5000/abc", "session/abc?q=x",
                     "session/abc#", "session/abc/", "session/%41", "session/../id", "other/id",
                     "session/..", "session/" + String(repeating: "a", count: 129)] {
            XCTAssertNil(CodeHandoff(nativeURL: try XCTUnwrap(URL(string: "\(scheme)://\(path)"))), path)
        }
        let site = "code.example"
        let origin = "https://\(site):8443"
        let nested = try XCTUnwrap(URL(string: origin)).appendingPathComponent("nested").absoluteString
        XCTAssertEqual(link.webURL(origin: origin)?.absoluteString, "\(origin)/?session=Code_A-b123")
        XCTAssertEqual(link.webURL(origin: origin + "/"), link.webURL(origin: origin))
        for invalid in [nil, "", "http://\(site)", "https://bad@\(site)", origin + "#", origin + "?id=x",
                        nested, "https://\(site):65536", "https://\(site):"] {
            XCTAssertNil(link.webURL(origin: invalid))
        }
    }

    func testHandoffUsesOnlyAnOpaqueIdentifier() {
        XCTAssertEqual(CodeHandoff("  code_A-b123 ")?.id, "code_A-b123")
        let host = "code.example"
        let origin = "https://\(host)"
        let local = "127.0.0.1:24564"
        XCTAssertEqual(CodeHandoff("\(origin)/?session=code_A-b123")?.id, "code_A-b123")
        XCTAssertEqual(CodeHandoff("http://\(local)/?session=s")?.id, "s")
        let rejected = [
            "", "../api", "a?token=b", "https://u:p@\(host)/?session=s",
            "\(origin)/?session=a&token=t", "\(origin)/?session=a%2Fb",
            "\(origin)/?session=s#t", "http://\(host)/?session=s",
            "\(origin)/login?session=s", "\(origin)/?session=x&session=y"
        ]
        for invalid in rejected {
            XCTAssertNil(CodeHandoff(invalid), invalid)
        }
    }

    func testLocalAndManagedTargetsRemainDistinct() throws {
        let data = Data("""
        {"enabled":true,"version":1,"canCreate":true,"canReview":true,"model":"dev","targets":[
        {"id":"managed","name":"Example","branch":"develop","host":"Managed Docker"},
        {"id":"local","name":"Example","branch":"develop","host":"Local Agent · Studio Mac"}]}
        """.utf8)
        let catalog = try JSONDecoder().decode(CodeCapabilities.self, from: data)
        XCTAssertEqual(catalog.targets.map(\.id), ["managed","local"])
        XCTAssertEqual(catalog.targets.last?.host, "Local Agent · Studio Mac")
        XCTAssertEqual(catalog.targets.last?.branch, "develop")
        XCTAssertEqual(catalog.model, "dev")
    }

    #if os(macOS)
    func testLocalStatusRejectsUnexpectedContent() {
        XCTAssertEqual(LocalAgentStatusClient.message(version: "1.0.0", state: "registered"),
                       "GAIA Local Agent 1.0.0 · Registered")
        XCTAssertNil(LocalAgentStatusClient.message(version: "1.0.0", state: "signed URLs"))
        XCTAssertNil(LocalAgentStatusClient.message(version: "not a version", state: "connected"))
        XCTAssertNotNil(LocalAgentStatusClient.message(version: "", state: "unsupported"))
    }
    #endif

    private func patch(_ diff: String) throws -> CodePatch {
        let changes = [["path":"renamed.swift","status":"R","previous":"old.swift"], ["path":"second","status":"A"]]
        let json: [String: Any] = ["diff": diff,"revision":"a","truncated":false,"checks":[],"files":changes]
        return try CodePatch(JSONDecoder().decode(CodeSession.Review.self, from: JSONSerialization.data(withJSONObject: json)))
    }

    func testFileBoundariesAndSourceLines() throws {
        let result = try patch("""
        diff --git a/old.swift b/renamed.swift
        --- a/old.swift
        +++ b/renamed.swift
        @@ -20,2 +25,3 @@
         context
        -removed
        +++ b/not-a-path
        +added
        @@ -100 +110 @@
        -before
        +after
        diff --git a/second b/second
        --- /dev/null
        +++ b/second
        @@ -0,0 +1 @@
        +line 1
        """)
        XCTAssertEqual(result.files.map(\.path), ["renamed.swift","second"])
        let file = try XCTUnwrap(result.files.first)
        XCTAssertEqual(file.previous, "old.swift")
        XCTAssertEqual(file.additions, 3)
        XCTAssertEqual(file.removals, 2)
        XCTAssertEqual(file.lines.compactMap(\.before), [20,21,100])
        XCTAssertEqual(file.lines.compactMap(\.after), [25,26,27,110])
        XCTAssertEqual(result.files.last?.lines.compactMap(\.after), [1])
    }

    func testInvalidHunksDoNotInventLineNumbers() throws {
        let invalid = try patch("@@ -0 +\(Int.max),2 @@\n+change")
        XCTAssertFalse(invalid.files[0].verifiedPath)
        XCTAssertTrue(invalid.files[0].lines.allSatisfy { $0.after == nil && $0.before == nil })
    }

    func testOmittedPatchRetainsKnownFilesWithoutActionableLines() throws {
        let missing = try patch("")
        XCTAssertEqual(missing.files.map(\.path), ["renamed.swift", "second"])
        XCTAssertEqual(missing.files.first?.previous, "old.swift")
        XCTAssertTrue(missing.files.allSatisfy { $0.lines.isEmpty && !$0.verifiedPath })
        let clean = Data(#"{"revision":"a","checks":[],"diff":"","truncated":false,"files":[]}"#.utf8)
        XCTAssertTrue(try CodePatch(JSONDecoder().decode(CodeSession.Review.self, from: clean)).files.isEmpty)
    }

    func testSingleGuttersForWholeFilesAndBothForMixedChanges() throws {
        let result = try patch("""
        diff --git a/second b/second
        --- /dev/null
        +++ b/second
        @@ -0,0 +1,2 @@
        +alpha
        +beta
        diff --git a/gone b/gone
        --- a/gone
        +++ /dev/null
        @@ -1,2 +0,0 @@
        -alpha
        -beta
        diff --git a/other b/other
        --- a/other
        +++ b/other
        @@ -20,0 +21 @@
        +extra
        @@ -38,2 +39 @@
         context
        -removed
        """)
        XCTAssertEqual(result.files.map(\.gutters), [.new, .old, .both])
        XCTAssertEqual(result.files[0].lines.compactMap(\.after), [1, 2])
        XCTAssertEqual(result.files[1].lines.compactMap(\.before), [1, 2])
        XCTAssertEqual(result.files[2].lines.compactMap(\.before), [38, 39])
        XCTAssertEqual(result.files[2].lines.compactMap(\.after), [21, 39])
    }

    func testMixedHunksOverrideUntrustedAdditionFlag() throws {
        let result = try patch("diff --git a/second b/second\n@@ -14 +14 @@\n-original\n+replacement")
        XCTAssertEqual(result.files.first?.gutters, .both)
    }

    func testWindowsPatchRetainsSourceAndDiffPositions() throws {
        let parsed = try patch("diff --git a/second b/second\r\n@@ -1 +3 @@\r\n-old\r\n+new\r\n")
        let file = try XCTUnwrap(parsed.files.first)
        XCTAssertEqual(file.lines.compactMap(\.before), [1])
        XCTAssertEqual(file.lines.compactMap(\.after), [3])
        XCTAssertEqual(file.lines.last?.id, 3)
        XCTAssertEqual(file.lines.last?.text, "new")
    }

    func testFileTreeOmitsUnsafeAndDuplicatePaths() {
        let nodes = CodePathNode.tree(paths:["a", "src/z", "../a", "src/z", CodeTestServer.absolutePath("etc/a"), "src/sub/b"])
        XCTAssertEqual(nodes.map(\.name), ["src","a"])
        XCTAssertEqual(nodes[0].children?.map(\.path), ["src/sub","src/z"])
    }

    func testMoveOutOfProjectSendsExplicitNull() throws {
        let request = CodeProjects.Request(change:.assign(session:"s",to:nil),version:4)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String:Any])
        XCTAssertTrue(json["projectId"] is NSNull)
        XCTAssertEqual(json["version"] as? Int, 4)
    }

    func testArchivePreservesTaskAndOrganizationVersions() throws {
        let request = CodeProjects.Request(change: .archive(session:"s",sessionVersion:7,archived:false), version:3)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String:Any])
        XCTAssertEqual(json["sessionId"] as? String, "s")
        XCTAssertEqual(json["sessionVersion"] as? Int, 7)
        XCTAssertEqual(json["version"] as? Int, 3)
        XCTAssertEqual(json["archived"] as? Bool, false)
        XCTAssertEqual(json["action"] as? String, "archive")
    }
}
