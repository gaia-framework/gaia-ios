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

    func testClosedPreviewFollowsSpokenDraftsWithoutMovingAnEditor() throws {
        let pending = try items(voice: false)
        let voiced = try items(voice: true)
        let partial = [voiced[0], pending[1], voiced[2]]
        var draft = QuestionGroupDraft()
        XCTAssertEqual(draft.preview(in: partial).position, 1)
        XCTAssertTrue(draft.preview(in: voiced).reviewing)
        XCTAssertEqual(draft.position, 0)
        XCTAssertFalse(draft.reviewing)

        var opened = draft
        opened.open(in: partial)
        XCTAssertEqual(opened.position, 1)
        opened.select(0, in: partial)
        let data = try JSONEncoder().encode(opened)
        var restored = try JSONDecoder().decode(QuestionGroupDraft.self, from: data)
        restored.open(in: voiced)
        XCTAssertEqual(restored.position, 0)
        XCTAssertFalse(restored.reviewing)

        draft[pending[0]].draft = "Home"
        XCTAssertEqual(draft.preview(in: partial), draft)
        XCTAssertEqual(draft.preview(in: voiced), draft)
        draft.reviewing = true
        XCTAssertEqual(draft.preview(in: partial), draft)
    }

    func testReviewIndicatesOnlyDifferingSpokenRepliesWithoutChangingSubmission() throws {
        let spoken = try items(voice: true)
        let unspoken = try items(voice: false)
        var group = QuestionGroupDraft()
        XCTAssertFalse(group.differsFromVoice(spoken[0]))
        group[spoken[0]].suggestion = "UTC"
        XCTAssertFalse(group.differsFromVoice(spoken[0]))
        group[spoken[0]].suggestion = "Local"
        XCTAssertTrue(group.differsFromVoice(spoken[0]))
        XCTAssertFalse(group.differsFromVoice(unspoken[0]))
        group[spoken[1]].draft = " Team\n"
        XCTAssertFalse(group.differsFromVoice(spoken[1]))
        group[spoken[1]].skipped = true
        XCTAssertTrue(group.differsFromVoice(spoken[1]))
        group[spoken[2]].skipped = true
        XCTAssertFalse(group.differsFromVoice(spoken[2]))
        group[spoken[2]].skipped = false
        XCTAssertFalse(group.differsFromVoice(spoken[2]))
        group[spoken[2]].draft = "Yes"
        XCTAssertTrue(group.differsFromVoice(spoken[2]))
        let replies = try XCTUnwrap(group.submission(for: spoken))
        guard case .answer("Local") = replies["zone"], case .skip = replies["name"],
              case .answer("Yes") = replies["reminder"] else {
            return XCTFail("The displayed local choices must be submitted.")
        }
        group.useVoice(spoken[1])
        XCTAssertFalse(group.differsFromVoice(spoken[1]))
    }

    func testReviewShowsSpokenAlternativeWithoutReplacingTheLocalAnswer() throws {
        let spoken = try items(voice: true)
        var draft = QuestionGroupDraft()
        XCTAssertNil(draft.voiceDifference(spoken[0]))

        draft[spoken[1]].draft = "Team calendar"
        XCTAssertEqual(draft.voiceDifference(spoken[1]), "Voice draft differs · “Team”")
        XCTAssertEqual(draft[spoken[1]].text, "Team calendar")

        draft[spoken[2]].skipped = false
        draft[spoken[2]].draft = "Yes"
        XCTAssertEqual(draft.voiceDifference(spoken[2]), "Skipped by voice")

        let long = Data(#"{"id":"name","text":"Name?","options":[],"draft":"First\nSecond"}"#.utf8)
        let alternate = try JSONDecoder().decode(CodeSession.Question.Item.self, from: long)
        XCTAssertEqual(draft.voiceDifference(alternate), "Voice draft differs")
        draft.useVoice(alternate)
        XCTAssertNil(draft.voiceDifference(alternate))
        XCTAssertEqual(draft[alternate].text, "First\nSecond")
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
