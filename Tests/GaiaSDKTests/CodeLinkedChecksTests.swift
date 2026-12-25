import Foundation
import XCTest
@testable import GaiaSDK

final class CodeLinkedChecksTests: XCTestCase {
    private let first = #"{"sessionId":"a","version":4,"revision":"rev","requestId":"11111111-1111-4111-8111-aaaaaaaaaaaa"}"#
    private let second = #"{"sessionId":"b","version":6,"revision":"rev","requestId":"22222222-2222-4222-8222-bbbbbbbbbbbb"}"#

    private func organization(_ items: [String]? = nil) throws -> CodeProjects {
        let pair = items.map { #","linkedChecks":["# + $0.joined(separator: ",") + "]" } ?? ""
        return try JSONDecoder().decode(CodeProjects.self, from: Data("""
        {"version":1,"projects":[],"items":[]\(pair)}
        """.utf8)).validated()
    }

    private func payload(_ request: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder().encode(request)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testLinkAndForgetUseOrganizationVersion() throws {
        let link = try payload(CodeProjects.Request(change: .linkChecks(first: "b", second: "a"), version: 7))
        XCTAssertEqual(link["action"] as? String, "linkChecks")
        XCTAssertEqual(link["version"] as? Int, 7)
        XCTAssertEqual(link["sessionIds"] as? [String], ["b","a"])
        let forget = try payload(CodeProjects.Request(change: .unlinkChecks, version: 8))
        XCTAssertEqual(forget["action"] as? String, "unlinkChecks")
        XCTAssertEqual(forget["version"] as? Int, 8)
        XCTAssertEqual(forget.count, 2)
        XCTAssertThrowsError(try payload(CodeProjects.Request(change: .linkChecks(first: "a", second: "a"), version: 3)))
    }

    func testRerunPreservesLowercaseIdentityAndReview() throws {
        let check = try XCTUnwrap(organization([first, second]).linkedChecks?.first)
        let request = try payload(CodeSessionsClient.LinkedCheckRequest(check))
        XCTAssertEqual(request["requestId"] as? String, "11111111-1111-4111-8111-aaaaaaaaaaaa")
        XCTAssertEqual(request["action"] as? String, "rerun")
        XCTAssertEqual(request["version"] as? Int, 4)
        XCTAssertEqual(request["revision"] as? String, "rev")
        XCTAssertEqual(request.count, 4)
    }

    func testLegacyProjectsAndInvalidSavedPairs() throws {
        XCTAssertNil(try organization().linkedChecks)
        for malformed in [
            [], [first], [first, second, second], [first, second.replacingOccurrences(of: #""b""#, with: #""a""#)],
            [first, first.replacingOccurrences(of: #""a""#, with: #""b""#)],
            [first, second.replacingOccurrences(of: "rev\"", with: "\"")],
            [first, second.replacingOccurrences(of: ":6", with: ":0")],
            [first, second.replacingOccurrences(of: "bbbbbbbbbbbb", with: "bad")],
            [first, second.replacingOccurrences(of: #""b""#, with: #""..""#)]
        ] {
            XCTAssertThrowsError(try organization(malformed))
        }
    }

    func testAssistantCannotUpdateSavedPair() async throws {
        let api = GaiaClient(endpoint: URL(string: "https://fixture.invalid/api/v1")!) { _ in "synthetic" }
        for change in [CodeProjects.Change.linkChecks(first: "a", second: "b"), .unlinkChecks, .forgetCheckBatch, .saveCheckBatch([])] {
            do {
                _ = try await api.codeSessions.updateProjects(change, version: 1)
                XCTFail("Assistant accepted an unpaired change")
            } catch NetworkError.invalidResponse {}
        }
    }

    func testSavedGroupPreservesReceiptsAndRejectsDuplicateOrInvalidReviewSets() throws {
        func batch(_ entries: [String]) throws -> CodeProjects {
            try JSONDecoder().decode(CodeProjects.self, from: Data("""
            {"version":3,"projects":[],"items":[],"checkBatch":[\(entries.joined(separator: ","))]}
            """.utf8)).validated()
        }
        let group = try XCTUnwrap(batch([second, first]).checkBatch)
        XCTAssertEqual(group.map(\.sessionId), ["b", "a"])
        XCTAssertEqual(group[1].requestId, "11111111-1111-4111-8111-aaaaaaaaaaaa")
        XCTAssertNil(try organization().checkBatch)
        let conflict = first.replacingOccurrences(of: #""a""#, with: #""c""#)
        for entries in [[], [first], [first, first], [first, conflict], [first, second, conflict]] {
            XCTAssertThrowsError(try batch(entries))
        }
        let nine = (1...9).map { id in
            first.replacingOccurrences(of: #""a""#, with: "\"s\(id)\"")
                .replacingOccurrences(of: "aaaaaaaaaaaa", with: "aaaaaaaaaaa\(id)")
        }
        XCTAssertEqual(try batch(Array(nine.prefix(8))).checkBatch?.count, 8)
        XCTAssertThrowsError(try batch(nine))
        let forget = try payload(CodeProjects.Request(change: .forgetCheckBatch, version: 4))
        XCTAssertEqual(forget["action"] as? String, "forgetCheckBatch")
        XCTAssertEqual(forget["version"] as? Int, 4)
        XCTAssertEqual(forget.count, 2)
    }
}
