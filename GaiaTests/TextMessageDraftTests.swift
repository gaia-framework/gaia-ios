import XCTest
@testable import Gaia

final class TextMessageDraftTests: XCTestCase {
    func testSingleRecipientAddress() {
        XCTAssertTrue(TextMessageDraft.isAddress("test@example.org"))
        XCTAssertTrue(TextMessageDraft.isAddress("+1 (555) 555-0100"))
        XCTAssertTrue(TextMessageDraft.isAddress("+1\u{00A0}(555) 555-0100"))
        XCTAssertFalse(TextMessageDraft.isAddress("2025550100\n2025550123"))
        XCTAssertFalse(TextMessageDraft.isAddress("2025550100\t2025550123"))
        XCTAssertFalse(TextMessageDraft.isAddress("Alex Smith"))
        XCTAssertFalse(TextMessageDraft.isAddress("a@example.org,b@example.org"))
    }
}
