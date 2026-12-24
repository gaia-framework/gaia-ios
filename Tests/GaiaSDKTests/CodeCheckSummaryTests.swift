import Foundation
import XCTest

@testable import GaiaSDK

final class CodeCheckSummaryTests: XCTestCase {
    private func review(_ statuses: [String], truncated: Bool = false) throws -> CodeSession.Review {
        let checks = statuses.map { ["name": "Tests", "status": $0, "output": ""] }
        let object: [String: Any] = ["revision": "current", "diff": "+A", "truncated": truncated, "checks": checks]
        return try JSONDecoder().decode(CodeSession.Review.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testLatestRevisionWithoutResultsIsNeitherFailureNorSuccess() throws {
        XCTAssertEqual(try review([]).checkStatus, .noResults)
        XCTAssertFalse(try review([]).hasVerifiedChanges)
    }

    func testFailuresTakePrecedenceOverIncompleteChecks() throws {
        for values in [["failed"], ["passed", "unknown", "failed"]] {
            XCTAssertEqual(try review(values).checkStatus, .failed)
            XCTAssertFalse(try review(values).hasVerifiedChanges)
        }
    }

    func testMissingFinalReceiptIsIncomplete() throws {
        for values in [["unknown"], ["passed", "pending"], ["new-status"]] {
            XCTAssertEqual(try review(values).checkStatus, .incomplete)
            XCTAssertFalse(try review(values).hasVerifiedChanges)
        }
    }

    func testPassingChecksAndDiffCompletenessAreIndependent() throws {
        XCTAssertTrue(try review(["passed", "passed"]).hasVerifiedChanges)
        let truncated = try review(["passed"], truncated: true)
        XCTAssertEqual(truncated.checkStatus, .passed)
        XCTAssertFalse(truncated.hasVerifiedChanges)
    }
}
