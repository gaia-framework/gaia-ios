import Foundation
import XCTest
@testable import GaiaCodeReview
import GaiaSDK

final class QuestionGroupDraftTests: XCTestCase {
    private func items(voice: Bool) throws -> [CodeSession.Question.Item] {
        let value = """
        [{"id":"zone","text":"Zone?","options":["Local","UTC"]\(voice ? ",\"draft\":\"UTC\"" : "")},
         {"id":"name","text":"Name?","options":[]\(voice ? ",\"draft\":\"Team\"" : "")},
         {"id":"reminder","text":"Remind?","options":[]\(voice ? ",\"skipped\":true" : "")}]
        """
        return try JSONDecoder().decode([CodeSession.Question.Item].self, from: Data(value.utf8))
    }

    func testVoiceUpdatesDoNotTakeOverLocalEditsOrChangePages() throws {
        let first = try items(voice: false)
        let incoming = try items(voice: true)
        var draft = QuestionGroupDraft()
        draft[first[0]].draft = "Home"
        draft[first[0]].suggestion = "Local"
        draft.select(2, in: first)
        XCTAssertNil(draft.submission(for: first))
        XCTAssertEqual(draft.current(in: incoming)?.id, "reminder")
        XCTAssertEqual(draft[incoming[0]].text, "Local")
        XCTAssertEqual(draft[incoming[1]].text, "Team")
        XCTAssertTrue(draft[incoming[2]].skipped)
        XCTAssertEqual(draft.submission(for: incoming)?.count, 3)
        draft.select(0, in: incoming)
        draft[incoming[0]].suggestion = nil
        XCTAssertEqual(draft[incoming[0]].text, "Home")
        draft.useVoice(incoming[0])
        XCTAssertEqual(draft[incoming[0]].text, "UTC")
        draft[incoming[1]].draft = ""
        XCTAssertNil(draft.submission(for: incoming))
    }

    func testSkipCanBeUndoneAndReviewCanBeEdited() throws {
        let items = try items(voice: false)
        var group = QuestionGroupDraft()
        group[items[0]].suggestion = "Local"
        group[items[1]].draft = "Team"
        group[items[2]].skipped = true
        group.reviewing = true
        XCTAssertEqual(group.completed(in: items), 3)
        group.select(1, in: items)
        XCTAssertFalse(group.reviewing)
        group[items[1]].skipped = true
        group[items[1]].skipped = false
        XCTAssertEqual(group[items[1]].text, "Team")
        group[items[2]].skipped = false
        XCTAssertNil(group.submission(for: items))
        group.select(9, in: items)
        XCTAssertEqual(group.position, 1)
    }
}
