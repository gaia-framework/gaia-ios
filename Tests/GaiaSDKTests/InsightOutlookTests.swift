import Foundation
@testable import GaiaSDK
import XCTest

final class InsightOutlookTests: XCTestCase {
    func testWorkScheduleValidationAndLegacyServer() throws {
        let modern = try page()
        XCTAssertEqual(modern.workSchedule, [.init(day: 1)])
        let legacy = try page(modern: false)
        XCTAssertNil(legacy.workSchedule)
        XCTAssertThrowsError(try InsightContinuityChange.settings(workSchedule: InsightWorkday.standardWeek).payload(for: legacy))
        let overnight = InsightWorkday(day: 7, start: "21:00", end: "05:30")
        let next = InsightWorkday(day: 1, start: "05:30", end: "12:45")
        let valid = try InsightContinuityChange.settings(workSchedule: [overnight, next]).payload(for: modern)
        XCTAssertEqual(valid["workSchedule"], .array([next.payload, overnight.payload]))
        for invalid in [[], [next, next], [.init(day: 0)], [.init(day: 8)],
                        [overnight, .init(day: 1, start: "05:29")],
                        [.init(day: 2, start: "18:00", end: "09:01"), .init(day: 3)]] as [[InsightWorkday]] {
            XCTAssertThrowsError(try InsightContinuityChange.settings(workSchedule: invalid).payload(for: modern))
        }
        for time in ["17:00", "5:30", "24:00", "00:60", "01-00", "04: 0", "11:02Z"] {
            XCTAssertEqual(InsightWorkday.problem(in: [.init(day: 1, start: time)]), .invalidTime(day: 1))
        }
    }

    func testOnlySupportedNamedZonesCanChangeTheAccountSchedule() throws {
        let current = try page()
        let legacy = try page(modern: false)
        XCTAssertEqual(current.timeZone, "UTC")
        XCTAssertNil(legacy.timeZone)
        XCTAssertThrowsError(try InsightContinuityChange.settings(timeZone: "Europe/Paris").payload(for: legacy))
        for zone in ["UTC", "GMT", "Europe/Paris", "America/New_York", "Etc/GMT+5", "Etc/UTC", "US/Eastern"] {
            XCTAssertNotNil(InsightTimeZone.resolve(zone), zone)
            let update = InsightContinuityChange.settings(workSchedule: InsightWorkday.standardWeek, timeZone: zone)
            let payload = try update.payload(for: current)
            XCTAssertEqual(payload["revision"], .number(12))
            XCTAssertEqual(payload["timeZone"], zone == "UTC" ? nil : .string(zone))
            XCTAssertEqual(payload["workSchedule"], .array(InsightWorkday.standardWeek.map(\.payload)))
        }
        for zone in ["", "EST", "GMT+1", "+02:00", "-0800", "UTC-4", "Mars/Colony", "america/new_york"] {
            XCTAssertNil(InsightTimeZone.resolve(zone), zone)
            XCTAssertThrowsError(try InsightContinuityChange.settings(timeZone: zone).payload(for: current))
        }
    }

    private func page(relationship: String = "confirmed", modern: Bool = true) throws -> InsightContinuity {
        let additions = modern ? #"""
        "spokenBriefings":false, "briefingLength":"brief",
        "timeZone":"UTC","workSchedule":[{"day":1,"start":"09:00","end":"17:00"}],
        "evaluation":{"days":30,"helpful":3,"rated":4,"inaccurate":1,"mistimed":0,"missed":2,
                      "dismissed":4,"previousHelpful":0,"previousRated":0,"summary":"Three helpful","advice":"Review timing"},
        "situations":[{"id":"goal","title":"Release","summary":"New due date","updatedAt":"2026-12-14T17:00:00Z",
            "outlook":{"status":"at_risk","summary":"Review may slip","next":"Check approval",
                "targetAt":"2026-12-18T17:00:00.000Z","startBy":"2026-12-15T17:00:00Z",
                "facts":["Approval pending"],"risks":["Tight schedule"],"evidenceIds":["source"],
                "milestones":[{"label":"Test","minutes":960,"startAt":"2026-12-16T09:00:00Z","finishAt":"2026-12-17T17:00:00Z"}]},
            "links":[{"itemId":"source","title":"Release PR","relationship":"\#(relationship)","reason":"Dependency"}],
            "history":[]}],
        """# : ""
        let details = modern ? #""targetAt":"2026-12-18T17:00:00.696Z","# : ""
        let minutes = modern ? #""minutes":960,"# : ""
        let raw = #"""
        {"revision":12,"smartCatchUp":true,"backgroundInvestigations":true,"reviewBehavior":false,
         "rememberFeedback":true, "signals":[], "groups":[], "reflections":[], \#(additions)
         "goals":[{"id":"goal","state":"active","title":"Release",\#(details)
                   "steps":[{"label":"Test",\#(minutes)"done":false,"detail":""}],"matches":["source"]}]}
        """#
        return try JSONDecoder().decode(InsightContinuity.Response.self, from: Data(raw.utf8))
            .bound(to: .init(projectId: "project"))
    }

    func testPlanEditsKeepDestinationEffortAndTargetUntilExplicitlyCleared() throws {
        let page = try page()
        let plan = try XCTUnwrap(page.situations.first?.outlook)
        XCTAssertEqual(plan.status, .atRisk)
        XCTAssertEqual(plan.evidenceIds, ["source"])
        XCTAssertEqual(plan.milestones.first?.minutes, 960)
        XCTAssertEqual(page.evaluation?.rated, 4)
        XCTAssertEqual(page.evaluation?.previousRated, 0)
        var draft = InsightGoalDraft(goal: page.goals.first)
        draft.steps[0].done = true
        let edited = try InsightContinuityChange.saveGoal(draft).payload(for: page)
        XCTAssertEqual(edited["targetAt"], .string("2026-12-18T17:00:00.696Z"))
        XCTAssertEqual(edited["projectId"], .string("project"))
        XCTAssertEqual(edited["revision"], .number(12))
        XCTAssertEqual(edited["steps"], .array([.object(["label": .string("Test"), "done": .bool(true), "minutes": .number(960)])]))
        for invalid in [-1, 0, 4801] {
            draft.steps[0].minutes = invalid
            XCTAssertThrowsError(try InsightContinuityChange.saveGoal(draft).payload(for: page))
        }
        draft.steps[0].minutes = nil
        draft.targetAt = nil
        let cleared = try InsightContinuityChange.saveGoal(draft).payload(for: page)
        XCTAssertEqual(cleared["targetAt"], .null)
        XCTAssertEqual(cleared["steps"], .array([.object(["label": .string("Test"), "done": .bool(true), "minutes": .null])]))
    }

    func testRejectsUnlinkedOutlookAndKeepsLegacyEditsCompatible() throws {
        for unlinked in ["suggested", "excluded", "available"] {
            XCTAssertThrowsError(try page(relationship: unlinked))
        }
        XCTAssertNoThrow(try page(relationship: "verified"))
        let old = try page(modern: false)
        let edit = InsightContinuityChange.saveGoal(.init(goal: old.goals.first))
        let request = try edit.payload(for: old)
        XCTAssertNil(request["targetAt"])
        XCTAssertEqual(request["steps"], .array([.object(["label": .string("Test"), "done": .bool(false)])]))
        let change = InsightContinuityChange.settings(spokenBriefings: true, briefingLength: .detailed)
        XCTAssertThrowsError(try change.payload(for: old))
        let enabled = try change.payload(for: page())
        XCTAssertEqual(enabled["spokenBriefings"], .bool(true))
        XCTAssertEqual(enabled["briefingLength"], .string("detailed"))
        XCTAssertNil(enabled["voice"])
    }

    func testVoiceDetailsOnlyOnAnAcceptedBoundOffer() throws {
        let id = UUID().uuidString
        let initial = InsightVoiceResponse(announcement: InsightVoiceBriefing.prompt, offerId: id, count: 3, briefing: nil)
        XCTAssertThrowsError(try initial.offer(conversationId: "c", sessionId: "s", enabled: false))
        XCTAssertThrowsError(try initial.details(for: .accept))
        for invalid in [
            InsightVoiceResponse(announcement: "Read me", offerId: id, count: 2, briefing: nil),
            InsightVoiceResponse(announcement: InsightVoiceBriefing.prompt, offerId: id, count: 6, briefing: nil),
            InsightVoiceResponse(announcement: InsightVoiceBriefing.prompt, offerId: "invalid", count: 1, briefing: nil),
            InsightVoiceResponse(announcement: InsightVoiceBriefing.prompt, offerId: id, count: 1, briefing: "Premature")
        ] {
            XCTAssertThrowsError(try invalid.offer(conversationId: "c", sessionId: "s", enabled: true))
        }
        let reply = InsightVoiceResponse(announcement: nil, offerId: nil, count: nil, briefing: "Release update")
        XCTAssertThrowsError(try reply.details(for: .decline))
        XCTAssertEqual(try reply.details(for: .accept), "Release update")
        let long = InsightVoiceResponse(announcement: nil, offerId: nil, count: nil, briefing: String(repeating: "a", count: 1201))
        XCTAssertThrowsError(try long.details(for: .accept))
        let expired = InsightVoiceResponse(announcement: nil, offerId: nil, count: nil, briefing: nil)
        XCTAssertNil(try expired.details(for: .accept))
    }
}
