import GaiaSDK
import XCTest
@testable import Gaia

final class DeskSectionsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testEveryOperationHasOneHome() {
        XCTAssertEqual(DeskKind.allCases.filter { DeskPage(kind: $0) == .people }, [.contact])
        XCTAssertEqual(DeskKind.allCases.filter { DeskPage(kind: $0) == .mail }, [.draft, .send, .organize, .summary])
        XCTAssertEqual(DeskKind.allCases.filter { DeskPage(kind: $0) == .files },
                       [.document, .folder, .rename, .copy, .move, .edit, .compare])
    }

    func testActiveExpiredSavedAndUncertainRecordsStayDistinct() throws {
        let items = try [
            item("review", .send), item("checking", .send, "dispatching"), item("recover", .send, "unknown"),
            item("old", .draft, expired: true), item("kept", .draft, "completed"), item("sent", .send, "completed"),
            item("discard", .draft, "cancelled"), item("failure", .organize, "failed"), item("other", .folder),
            item("saved", .document, "completed"), item("contact", .contact)
        ]
        let mail = DeskSections(items, page: .mail, filter: "", now: now)
        XCTAssertEqual(mail.pending.map(\.id), ["review"])
        XCTAssertEqual(mail.unresolved.map(\.id), ["checking", "recover"])
        XCTAssertEqual(mail.saved.map(\.id), ["kept"])
        XCTAssertEqual(mail.recent.map(\.id), ["old", "sent", "discard", "failure"])
        let files = DeskSections(items, page: .files, filter: "", now: now)
        XCTAssertEqual(files.pending.map(\.id), ["other"])
        XCTAssertEqual(files.saved.map(\.id), ["saved"])
        XCTAssertEqual(DeskSections(items, page: .people, filter: "", now: now).pending.map(\.id), ["contact"])
    }

    func testSearchFindsRecipientsAndStatusWithoutMatchingPrivateBody() throws {
        let items = [try item("budget", .draft, "completed")]
        for query in ["BUDGET", "recipient@", "Completed"] {
            XCTAssertEqual(DeskSections(items, page: .mail, filter: query, now: now).saved.count, 1)
        }
        XCTAssertTrue(DeskSections(items, page: .mail, filter: "private detail", now: now).isEmpty)
    }

    func testThreadedDraftKeepsTheSenderWhileExtraRecipientsChange() {
        var reply = DeskInput(kind: .draft, provider: .google, title: "Re: Status")
        reply.providerAccountId = "inbox"
        reply.resourceId = "message"
        reply.version = "1"
        XCTAssertFalse(reply.canPrepare)
        reply.setReplyRecipient("Team@example.test")
        reply.additionalRecipients = ["second@example.test"]
        XCTAssertEqual(reply.to, ["Team@example.test", "second@example.test"])
        XCTAssertTrue(reply.canPrepare)
        reply.additionalRecipients = nil
        XCTAssertEqual(reply.to, ["Team@example.test"])
        let duplicate = DeskEntry(id: "address", title: "Team", detail: "Device",
                                  email: "team@example.test", kind: "device")
        XCTAssertFalse(reply.addSelectedRecipient(duplicate, provider: .local, accountID: nil))
        XCTAssertEqual(reply.to, ["Team@example.test"])
    }

    func testPrivateDraftStillRequiresTheLinkedAddressBook() throws {
        let contact = DeskEntry(id: "c1", title: "Team", detail: "", email: "team@example.test", version: "v1")
        var draft = DeskInput(kind: .draft, provider: .local, title: "Review")
        draft.addRecipient(try XCTUnwrap(DeskRecipientSource(contact: contact, provider: .google, accountID: "g")))
        let book = DeskAccount(provider: .google, accountId: "g", label: "Team", grants: ["contacts.read"])
        let other = DeskAccount(provider: .microsoft, accountId: "g", label: "Team", grants: ["contacts.read"])
        XCTAssertTrue(DeskAccount.permitsReview(draft, account: nil, connected: [book]))
        XCTAssertFalse(DeskAccount.permitsReview(draft, account: nil, connected: [other]))
        XCTAssertFalse(DeskAccount.permitsReview(draft, account: nil, connected: []))
    }

    private func item(_ id: String, _ kind: DeskKind, _ status: String = "pending",
                      expired: Bool = false) throws -> DeskItem {
        let payload: [String: Any] = [
            "id": id, "revision": 1, "status": status, "createdAt": "2026-01-01T00:00:00Z",
            "expiresAt": expired ? "2026-01-02T00:00:00Z" : "2030-01-01T00:00:00Z",
            "input": ["title": id, "kind": kind.rawValue, "provider": "local",
                      "to": ["recipient@example.test"], "body": "private detail"] as [String: Any],
            "details": [], "digest": "test"
        ]
        return try JSONDecoder().decode(DeskItem.self, from: JSONSerialization.data(withJSONObject: payload))
    }
}
