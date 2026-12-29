import GaiaSDK
import Foundation
import XCTest
@testable import Gaia

final class GoogleIntegrationTests: XCTestCase {
    func testDownloadReferencesRecognizeNormalReceiptsWithoutDuplicatingMarkdown() {
        for provider in ["google", "microsoft"] {
            let path = "/integrations/\(provider)/downloads/" + String(repeating: "a", count: 32)
            for value in [path, "`\(path)`", "'\(path)'", "\"\(path)\""] {
                let references = GoogleDownloadLink.unlinkedReferences(
                    in: "Download ready\nURI: \(value)\nSize: 70 bytes")
                XCTAssertEqual(references.map(\.path), [path])
                XCTAssertEqual(references.first?.provider, provider)
            }
            XCTAssertEqual(GoogleDownloadLink.unlinkedReferences(in: "\(path)\n`\(path)`").count, 1)
            XCTAssertTrue(
                GoogleDownloadLink.unlinkedReferences(in: "\(path)\n[Download report](\(path))\n`\(path)`").isEmpty)
        }
        let id = String(repeating: "a", count: 32)
        let references = GoogleDownloadLink.unlinkedReferences(
            in: "/integrations/google/downloads/\(id)\n/integrations/microsoft/downloads/\(id)")
        XCTAssertEqual(references.map(\.provider), ["google", "microsoft"])
    }

    func testDownloadReferencesNeverExtractPathsFromForeignOrMalformedTokens() {
        for provider in ["google", "microsoft"] {
            let path = "/integrations/\(provider)/downloads/" + String(repeating: "a", count: 32)
            for invalid in [
                "https://foreign.test" + path, "https://foreign.test/?next=\"\(path)\"",
                "https://foreign.test/?next=`\(path)`", "https://foreign.test/?next=\"[report](\(path))\"",
                "//foreign.test/?next=[report](\(path))", "/" + path, "prefix" + path,
                path + "?token=x", path + "#x", path + "/extra", path + "a", path + ".",
                "`" + path, "`" + path + "'", "![image](\(path))",
                path.replacingOccurrences(of: "aaaa", with: "%61aaa"),
                "https://graph.microsoft.com/v1.0/me/drive/items/file/content",
                "https://files.example.test/preauthorized?token=secret",
            ] {
                XCTAssertTrue(GoogleDownloadLink.unlinkedReferences(in: invalid).isEmpty, invalid)
            }
        }
    }

    func testGoogleDownloadMatchesOnlyExactCanonicalRelativePathsAndSanitizesNames() {
        let id = String(repeating: "a", count: 32)
        let path = "/integrations/google/downloads/\(id)"
        XCTAssertEqual(GoogleDownloadLink.id(path), id)
        for invalid in [
            "https://api.example.test" + path, "/" + path, path + "?token=x", path + "#x", path + "/extra",
            String(path.dropLast()), path.replacingOccurrences(of: "aaaa", with: "%61aaa"),
        ] {
            XCTAssertNil(GoogleDownloadLink.id(invalid), invalid)
        }
        let safe = GoogleDownloadLink.safeFileName("../private\\file\nname.txt")
        XCTAssertFalse(safe.hasPrefix("."))
        XCTAssertFalse(safe.contains("/"))
        XCTAssertFalse(safe.contains("\\"))
        XCTAssertFalse(safe.contains("\n"))
        XCTAssertLessThanOrEqual(GoogleDownloadLink.safeFileName(String(repeating: "x", count: 300)).count, 120)
        XCTAssertEqual(
            GoogleDownloadLink.fileName(
                contentDisposition: "attachment; filename*=UTF-8''report%20test.txt", suggested: "Unknown"),
            "report_test.txt")
        XCTAssertEqual(
            GoogleDownloadLink.fileName(
                contentDisposition: "attachment; filename*=UTF-8''..%2Fprivate%2Freport.txt", suggested: nil),
            "private_report.txt")
        XCTAssertEqual(
            GoogleDownloadLink.fileName(contentDisposition: "attachment; filename*=UTF-8''a+b.txt", suggested: nil),
            "a_b.txt")
        XCTAssertEqual(
            GoogleDownloadLink.fileName(
                contentDisposition: "attachment; filename=fallback.bin; filename*=UTF-8''GAIA%20r%C3%A9sum%C3%A9.txt",
                suggested: "fallback.bin"), "GAIA_r_sum_.txt")
        XCTAssertEqual(
            GoogleDownloadLink.fileName(
                contentDisposition: "attachment; filename*=UTF-8''%invalid", suggested: "report.txt"), "report.txt")
    }

    func testGoogleExportCleanupDoesNotRemoveOtherTemporaryFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("other.txt")
        try Data("other owner".utf8).write(to: file)

        GoogleDownloadExport(url: file).remove()

        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testGoogleAccountFixtureKeepsSeparateDefaultsAndMissingConsent() throws {
        let data = Data(
            #"{"accounts":[{"provider":"google","providerAccountId":"a","providerAccountUsername":"a@example.com","grantedCapabilities":["gmail.read"],"enabledCapabilities":["gmail.read","gmail.send"],"reconnectRequired":false,"isDefaultFor":["gmail"]},{"provider":"google","providerAccountId":"b","providerAccountUsername":"b@example.com","grantedCapabilities":["drive.read"],"enabledCapabilities":["drive.read"],"reconnectRequired":true,"revocationPending":true,"isDefaultFor":["drive"]}],"defaults":{"gmail":"a","drive":"b"}}"#
                .utf8)
        let result = try JSONDecoder().decode(GoogleIntegrationAccountsResponse.self, from: data)

        XCTAssertEqual(result.accounts.count, 2)
        XCTAssertEqual(result.defaults["gmail"], "a")
        XCTAssertEqual(result.defaults["drive"], "b")
        XCTAssertEqual(result.accounts[0].missingCapabilities, ["gmail.send"])
        XCTAssertTrue(result.accounts[0].canDefault(for: "gmail"))
        XCTAssertFalse(result.accounts[0].canDefault(for: "drive"))
        XCTAssertFalse(result.accounts[1].canDefault(for: "drive"))
        XCTAssertEqual(result.accounts[1].revocationPending, true)
    }

    func testGoogleCallbackRejectsLookalikesExtraPathsCredentialsAndFragments() {
        for value in [
            "https://example.invalid/integrations", "gaiaai://integrations.evil", "gaiaai://evil/integrations",
            "gaiaai://integrations/extra", "gaiaai://user@integrations", "gaiaai://integrations:123",
            "gaiaai://integrations#fragment",
        ] {
            XCTAssertFalse(GoogleIntegrationCallback.isEndpoint(URL(string: value)!), value)
        }
    }

    func testGoogleRevocationPendingPreventsDefaultsWithoutReconnectFlag() throws {
        let data = Data(
            #"{"provider":"google","providerAccountId":"a","providerAccountUsername":"a@example.com","grantedCapabilities":["gmail.read","drive.read"],"enabledCapabilities":["gmail.read","drive.read"],"reconnectRequired":false,"revocationPending":true,"isDefaultFor":[]}"#
                .utf8)
        let account = try JSONDecoder().decode(GoogleIntegrationAccount.self, from: data)
        XCTAssertFalse(account.canDefault(for: "gmail"))
        XCTAssertFalse(account.canDefault(for: "drive"))
    }

    func testGoogleCallbackRejectsDuplicateMissingAndWrongProviderFields() {
        for query in [
            "integrationTxnId=t&integrationProvider=google&integrationStatus=connected&integrationTxnId=t",
            "integrationTxnId=t&integrationProvider=github&integrationStatus=connected",
            "integrationTxnId=t&integrationProvider=google&integrationStatus=surprise",
            "integrationProvider=google&integrationStatus=connected",
        ] {
            XCTAssertNil(GoogleIntegrationCallback.transactionId(URL(string: "gaiaai://integrations?" + query)!))
        }
    }

    func testGoogleCallbackRecognizesPercentEncodedGoogleKeys() {
        let url = URL(
            string: "gaiaai://integrations?%69ntegrationTxnId=t&integrationProvider=google&integrationStatus=connected")!
        XCTAssertTrue(GoogleIntegrationCallback.hasGoogleFields(url))
        XCTAssertEqual(GoogleIntegrationCallback.transactionId(url), "t")
    }

    func testCalendarSafetyReviewRetainsRemindersIdentityTimesAndAllDayExclusiveEnd() throws {
        for provider in ["google", "microsoft"] {
            var payload = CalendarPreviewFixture.make(provider: provider)
            var before = CalendarPreviewFixture.before
            before["reminders"] = .object(["opaque": .string("provider-original"), "isReminderOn": .bool(false)])
            payload["before"] = .object(before)
            var changes: [String: JSONValue] = [
                "start": .object(["date": .string("2026-11-02")]),
                "end": .object(["date": .string("2026-11-03")]),
                "recurrence": .array([.string("RRULE:FREQ=DAILY;COUNT=2")]),
            ]
            if provider == "google" {
                changes["reminders"] = .object([
                    "useDefault": .bool(false),
                    "overrides": .array([.object(["method": .string("popup"), "minutes": .number(40320)])]),
                ])
            } else {
                changes["isReminderOn"] = .bool(true)
                changes["reminderMinutesBeforeStart"] = .number(15)
            }
            payload["changes"] = .object(changes)
            let review = try XCTUnwrap(
                CalendarApprovalReview.make(toolName: "\(provider)_calendar_update", preview: .object(payload)))
            XCTAssertNil(review.error)
            for expected in [
                "account", "owner@example.test", "calendar", "Synthetic calendar", "Before", "After", "-05:00",
                "America/New_York", "exclusive all-day end", "Attendee notifications", "opaque",
                "RRULE:FREQ=DAILY;COUNT=2",
            ] {
                XCTAssertTrue(review.text.contains(expected), "Missing \(expected)")
            }
            for expected in provider == "google"
                ? ["useDefault", "overrides", "popup", "40320"] : ["isReminderOn", "reminderMinutesBeforeStart", "15"]
            {
                XCTAssertTrue(review.text.contains(expected), "Missing \(expected)")
            }
        }
    }

    func testCalendarCompleteFrozenContractRequiredForEveryWrite() throws {
        for provider in ["google", "microsoft"] {
            for operation in ["create", "update", "cancel", "respond"] {
                let payload = CalendarPreviewFixture.make(provider: provider, operation: operation)
                let tool = "\(provider)_calendar_\(operation)"
                XCTAssertNil(CalendarApprovalReview.make(toolName: tool, preview: .object(payload))?.error)
                for key in [
                    "provider", "operation", "providerAccountId", "accountEmail", "calendarId", "calendarName",
                    "digest", "sendUpdates", "changes",
                ] {
                    for malformed: JSONValue? in [nil, .null, .number(1), .array([]), .string("")] {
                        var invalid = payload
                        invalid[key] = malformed
                        XCTAssertNotNil(
                            CalendarApprovalReview.make(toolName: tool, preview: .object(invalid))?.error,
                            "\(tool) \(key) \(String(describing: malformed))")
                    }
                }
                for digest in [
                    String(repeating: "a", count: 63), String(repeating: "A", count: 64),
                    String(repeating: "g", count: 64), String(repeating: "a", count: 64) + "\n",
                ] {
                    var invalid = payload
                    invalid["digest"] = .string(digest)
                    XCTAssertNotNil(CalendarApprovalReview.make(toolName: tool, preview: .object(invalid))?.error)
                }
                var mismatch = payload
                mismatch["provider"] = .string(provider == "google" ? "microsoft" : "google")
                XCTAssertNotNil(CalendarApprovalReview.make(toolName: tool, preview: .object(mismatch))?.error)
                mismatch = payload
                mismatch["operation"] = .string(operation == "create" ? "update" : "create")
                XCTAssertNotNil(CalendarApprovalReview.make(toolName: tool, preview: .object(mismatch))?.error)
                for notification in ["all", "none", "externalOnly", "invalid"] {
                    var changed = payload
                    changed["sendUpdates"] = .string(notification)
                    XCTAssertEqual(
                        CalendarApprovalReview.make(toolName: tool, preview: .object(changed))?.error == nil,
                        notification == "all" || notification == "none"
                            || (provider == "google" && notification == "externalOnly"))
                }
            }
        }
        XCTAssertNotNil(CalendarApprovalReview.make(toolName: "google_calendar_create", preview: nil)?.error)
        XCTAssertNil(CalendarApprovalReview.make(toolName: "gmail_send", preview: nil))
    }

    func testCalendarExistingPreviewBindsCompleteOriginalIdentityAndRange() {
        for provider in ["google", "microsoft"] {
            for operation in ["update", "cancel", "respond"] {
                let payload = CalendarPreviewFixture.make(provider: provider, operation: operation)
                let tool = "\(provider)_calendar_\(operation)"
                for key in ["before", "eventId", "expectedVersion"] {
                    var invalid = payload
                    invalid.removeValue(forKey: key)
                    XCTAssertNotNil(CalendarApprovalReview.make(toolName: tool, preview: .object(invalid))?.error, key)
                }
                for key in ["id", "calendarId", "version", "title", "start", "end", "attendees"] {
                    for replacement: JSONValue? in [nil, .null, .bool(false)] {
                        var invalid = payload
                        var before = CalendarPreviewFixture.before
                        before[key] = replacement
                        invalid["before"] = .object(before)
                        XCTAssertNotNil(
                            CalendarApprovalReview.make(toolName: tool, preview: .object(invalid))?.error, key)
                    }
                }
                for key in ["id", "calendarId", "version"] {
                    var invalid = payload
                    var before = CalendarPreviewFixture.before
                    before[key] = .string("another")
                    invalid["before"] = .object(before)
                    XCTAssertNotNil(CalendarApprovalReview.make(toolName: tool, preview: .object(invalid))?.error, key)
                }
            }
        }
    }

    func testCalendarChangesMustMatchOperationAndProvider() {
        for provider in ["google", "microsoft"] {
            for operation in ["create", "update", "cancel", "respond"] {
                let cases: [[String: JSONValue]]
                switch operation {
                case "cancel": cases = [["summary": .string("unexpected")], ["responseStatus": .string("declined")]]
                case "respond":
                    cases = [
                        [:], ["responseStatus": .string("maybe")],
                        ["responseStatus": .string("accepted"), "summary": .string("extra")],
                    ]
                default:
                    cases = [
                        [:], ["summary": .string("")], ["description": .bool(true)], ["location": .null],
                        ["unexpected": .string("field")], ["start": .string("2026-11-01")],
                        ["attendees": .array([.string("guest@example.test")])],
                        ["recurrence": .array([.string("FREQ=DAILY")])],
                        provider == "google"
                            ? ["isReminderOn": .bool(true)] : ["reminders": .object(["useDefault": .bool(true)])],
                    ]
                }
                for changes in cases {
                    var invalid = CalendarPreviewFixture.make(provider: provider, operation: operation)
                    invalid["changes"] = .object(changes)
                    XCTAssertNotNil(
                        CalendarApprovalReview.make(
                            toolName: "\(provider)_calendar_\(operation)", preview: .object(invalid))?.error,
                        "\(operation) \(changes)")
                }
            }
        }
    }

    func testCalendarCreationAndMergedUpdateRequireValidTimeRanges() {
        let invalidTimes: [JSONValue] = [
            .object(["date": .string("2026-02-30")]),
            .object(["dateTime": .string("2026-11-01T09:00:00"), "timeZone": .string("UTC")]),
            .object(["dateTime": .string("2026-11-01T09:00:00Z")]),
            .object(["date": .string("2026-11-01"), "dateTime": .string("2026-11-01T09:00:00Z")]),
        ]
        for provider in ["google", "microsoft"] {
            for operation in ["create", "update"] {
                let payload = CalendarPreviewFixture.make(provider: provider, operation: operation)
                for time in invalidTimes + [CalendarPreviewFixture.end] {
                    var invalid = payload
                    var changes = payload["changes"]!.objectValue!
                    changes["start"] = time
                    invalid["changes"] = .object(changes)
                    XCTAssertNotNil(
                        CalendarApprovalReview.make(
                            toolName: "\(provider)_calendar_\(operation)", preview: .object(invalid))?.error)
                }
            }
            for field in ["before", "eventId", "expectedVersion"] {
                var invalid = CalendarPreviewFixture.make(provider: provider, operation: "create")
                invalid[field] = .null
                XCTAssertNotNil(
                    CalendarApprovalReview.make(toolName: "\(provider)_calendar_create", preview: .object(invalid))?
                        .error)
            }
        }
    }

    func testCalendarTimedDatesRejectNormalizedDaysAndRetainValidLeapDaysForBothProviders() {
        let ranges = [
            ("2026-02-30T09:00:00Z", "2026-03-02T10:00:00Z", false),
            ("2026-02-28T09:00:00Z", "2026-02-30T10:00:00Z", false),
            ("2026-02-29T09:00:00-05:00", "2026-03-01T10:00:00-05:00", false),
            ("2026-04-31T09:00:00Z", "2026-05-01T10:00:00Z", false),
            ("2028-02-29T09:00:00Z", "2028-02-29T10:00:00Z", true),
            ("2028-02-29T23:30:00.125-05:00", "2028-03-01T00:30:00.500-05:00", true)
        ]
        for provider in ["google", "microsoft"] {
            for operation in ["create", "update", "cancel", "respond"] {
                for (start, end, valid) in ranges {
                    var payload = CalendarPreviewFixture.make(provider: provider, operation: operation)
                    let field = ["create", "update"].contains(operation) ? "changes" : "before"
                    var event = payload[field]!.objectValue!
                    event["start"] = .object(["dateTime": .string(start), "timeZone": .string("America/New_York")])
                    event["end"] = .object(["dateTime": .string(end), "timeZone": .string("America/New_York")])
                    payload[field] = .object(event)
                    let review = CalendarApprovalReview.make(
                        toolName: "\(provider)_calendar_\(operation)", preview: .object(payload))
                    XCTAssertEqual(review?.error == nil, valid, "\(provider) \(operation): \(start) / \(end)")
                }
            }
        }
    }

    func testCalendarTimedValuesRequireCompleteClockAndOffsetSyntaxForBothProviders() {
        let ranges = [
            ("2026-11-01T09:00:00ZjunkZ", "2026-11-01T10:00:00Z", false),
            ("2026-11-01T09:00:00Z", "2026-11-01T10:00:00ZjunkZ", false),
            ("2026-11-01T09:00:00+25:00", "2026-11-01T10:00:00+25:00", false),
            ("2026-11-01T09:00:00+01:60", "2026-11-01T10:00:00+01:60", false),
            ("2026-11-01T24:00:00Z", "2026-11-02T01:00:00Z", false),
            ("2026-11-01T09:00:00Z", "2026-11-01T10:00:00Z\n", false),
            ("2026-11-01T09:00:00Z", "2026-11-01T10:00:00Z", true),
            ("2026-11-01T09:00:00.125+05:30", "2026-11-01T10:00:00.500+05:30", true),
            ("2026-11-01T09:00:00-05:00", "2026-11-01T10:00:00-05:00", true),
        ]
        for provider in ["google", "microsoft"] {
            for operation in ["create", "update", "cancel", "respond"] {
                for (start, end, valid) in ranges {
                    var payload = CalendarPreviewFixture.make(provider: provider, operation: operation)
                    let field = ["create", "update"].contains(operation) ? "changes" : "before"
                    var event = payload[field]!.objectValue!
                    event["start"] = .object(["dateTime": .string(start), "timeZone": .string("UTC")])
                    event["end"] = .object(["dateTime": .string(end), "timeZone": .string("UTC")])
                    payload[field] = .object(event)
                    XCTAssertEqual(
                        CalendarApprovalReview.make(
                            toolName: "\(provider)_calendar_\(operation)", preview: .object(payload))?.error == nil,
                        valid, "\(provider) \(operation): \(start) / \(end)")
                }
            }
        }
    }

    func testCalendarProviderReminderFieldsAndInvitationResponsesAreTyped() {
        let googleInvalid: [JSONValue] = [
            .null, .object(["useDefault": .string("true")]),
            .object(["useDefault": .bool(true), "overrides": .array([])]),
            .object([
                "useDefault": .bool(false),
                "overrides": .array([.object(["method": .string("sms"), "minutes": .number(10)])]),
            ]),
            .object([
                "useDefault": .bool(false),
                "overrides": .array([.object(["method": .string("popup"), "minutes": .number(40321)])]),
            ]),
        ]
        for reminders in googleInvalid {
            var invalid = CalendarPreviewFixture.make(provider: "google")
            invalid["changes"] = .object(["reminders": reminders])
            XCTAssertNotNil(
                CalendarApprovalReview.make(toolName: "google_calendar_update", preview: .object(invalid))?.error)
        }
        for minutes in [JSONValue.string("15"), .number(-1), .number(0.5), .number(40321), .null] {
            var invalid = CalendarPreviewFixture.make(provider: "microsoft")
            invalid["changes"] = .object(["reminderMinutesBeforeStart": minutes])
            XCTAssertNotNil(
                CalendarApprovalReview.make(toolName: "microsoft_calendar_update", preview: .object(invalid))?.error)
        }
        var invalidCreate = CalendarPreviewFixture.make(provider: "microsoft", operation: "create")
        var changes = invalidCreate["changes"]!.objectValue!
        changes["isReminderOn"] = .bool(true)
        invalidCreate["changes"] = .object(changes)
        XCTAssertNotNil(
            CalendarApprovalReview.make(toolName: "microsoft_calendar_create", preview: .object(invalidCreate))?.error)
        for provider in ["google", "microsoft"] {
            for response in ["accepted", "declined", "tentative"] {
                var valid = CalendarPreviewFixture.make(provider: provider, operation: "respond")
                valid["changes"] = .object(["responseStatus": .string(response)])
                XCTAssertNil(
                    CalendarApprovalReview.make(toolName: "\(provider)_calendar_respond", preview: .object(valid))?
                        .error)
            }
        }
    }

    func testCalendarTruncatedOriginalFieldsBlockApprovalWithoutHidingTheMarker() throws {
        var payload = CalendarPreviewFixture.make(provider: "google")
        var before = CalendarPreviewFixture.before
        before["truncatedFields"] = .array([.string("description")])
        payload["before"] = .object(before)
        let review = try XCTUnwrap(
            CalendarApprovalReview.make(toolName: "google_calendar_update", preview: .object(payload)))
        XCTAssertNotNil(review.error)
        XCTAssertTrue(review.text.contains("truncatedFields"))
        XCTAssertTrue(review.text.contains("description"))
        before["truncatedFields"] = .array([])
        payload["before"] = .object(before)
        XCTAssertNil(CalendarApprovalReview.make(toolName: "google_calendar_update", preview: .object(payload))?.error)
    }

    func testCalendarMeetingCancellationRequiresExplicitOrganizerAndUsesAccurateActionLabel() throws {
        for provider in ["google", "microsoft"] {
            for organizer: JSONValue? in [nil, .object(["self": .bool(false)]), .object(["self": .bool(true)])] {
                var payload = CalendarPreviewFixture.make(provider: provider, operation: "cancel")
                var before = CalendarPreviewFixture.before
                before["attendees"] = .array([.object(["email": .string("guest@example.test")])])
                before["organizer"] = organizer
                payload["before"] = .object(before)
                let review = try XCTUnwrap(
                    CalendarApprovalReview.make(toolName: "\(provider)_calendar_cancel", preview: .object(payload)))
                XCTAssertEqual(review.error == nil, organizer == .object(["self": .bool(true)]))
                XCTAssertTrue(review.text.contains("Cancel meeting"))
            }
            let appointment = try XCTUnwrap(
                CalendarApprovalReview.make(
                    toolName: "\(provider)_calendar_cancel",
                    preview: .object(CalendarPreviewFixture.make(provider: provider, operation: "cancel"))))
            XCTAssertNil(appointment.error)
            XCTAssertTrue(appointment.text.contains("Delete appointment"))
        }
    }

    func testOriginalProviderZoneMetadataNeverReplacesCanonicalInstantsOrZones() throws {
        var payload = CalendarPreviewFixture.make(provider: "microsoft")
        var before = CalendarPreviewFixture.before
        before["recurringEventId"] = .string("series-parent")
        before["start"] = .object([
            "dateTime": .string("2026-11-01T05:30:00Z"), "timeZone": .string("UTC"),
            "originalTimeZone": .string("Eastern Standard Time"),
        ])
        payload["before"] = .object(before)
        payload["occurrenceScope"] = .string("occurrence")
        payload["changes"] = .object([
            "start": .object([
                "dateTime": .string("2026-11-01T01:30:00-05:00"), "timeZone": .string("America/New_York"),
            ])
        ])
        let review = try XCTUnwrap(
            CalendarApprovalReview.make(toolName: "microsoft_calendar_update", preview: .object(payload)))
        XCTAssertNil(review.error)
        for value in [
            "2026-11-01T05:30:00Z", "2026-11-01T01:30:00-05:00", "UTC", "America/New_York", "Eastern Standard Time",
            "descriptive Windows/IANA metadata", "canonical IANA/UTC",
        ] {
            XCTAssertTrue(review.text.contains(value), "Missing \(value)")
        }
    }

    func testCalendarReadableStringsCannotImpersonateMetadata() throws {
        var payload = CalendarPreviewFixture.make(provider: "microsoft")
        payload["calendarName"] = .string("Team\nCalendar action: google / cancel")
        let review = try XCTUnwrap(
            CalendarApprovalReview.make(toolName: "microsoft_calendar_update", preview: .object(payload)))
        XCTAssertNil(review.error)
        XCTAssertTrue(review.text.contains("Team\\nCalendar action:"))
        XCTAssertFalse(review.text.contains("Team\nCalendar action:"))
    }

    func testCalendarPreviewRetainsFullFrozenPayloadForEveryWrite() throws {
        for provider in ["google", "microsoft"] {
            for operation in ["create", "update", "cancel", "respond"] {
                let payload = JSONValue.object(CalendarPreviewFixture.make(provider: provider, operation: operation))
                let call = RunApprovalGatedToolCall(
                    providerCallId: "call", toolName: "\(provider)_calendar_\(operation)", toolArgumentsHash: "hash",
                    summary: "Calendar change", approvalCategory: nil,
                    displayArguments: RunApprovalDisplayArguments(
                        value: .string("short"), redactions: [], collapsed: []), requestedPayloadPreview: payload)
                XCTAssertNil(call.approvalPreviewError)
                XCTAssertTrue(call.requiresFullIntegrationPreview)
                XCTAssertEqual(try XCTUnwrap(call.argumentsForReview).value, payload)
                XCTAssertTrue(try XCTUnwrap(call.argumentsForReview).collapsed.isEmpty)
            }
        }
    }

    func testGmailSendReviewUsesCompleteFrozenSenderRecipientsBodyAndAttachments() throws {
        let body = String(repeating: "Exact body line\n", count: 1000)
        let payload: JSONValue = .object([
            "providerAccountId": .string("a"),
            "senderAccount": .object(["providerAccountId": .string("a"), "email": .string("sender@example.com")]),
            "to": .array([.string("first@example.com"), .string("second@example.com")]),
            "cc": .array([.string("cc@example.com")]),
            "bcc": .array([.string("private@example.com")]), "subject": .string("Exact subject"), "body": .string(body),
            "attachments": .array([
                .object([
                    "downloadId": .string("download-one"), "name": .string("report.txt"),
                    "mimeType": .string("text/plain"), "size": .number(42), "sha256": .string(String(repeating: "ab", count: 32)),
                ])
            ]), "digest": .string(String(repeating: "a", count: 64)),
        ])
        let call = RunApprovalGatedToolCall(
            providerCallId: "call", toolName: "gmail_send", toolArgumentsHash: "digest", summary: "Send email",
            approvalCategory: nil,
            displayArguments: RunApprovalDisplayArguments(
                value: .object(["body": .string("short preview")]), redactions: [], collapsed: []),
            requestedPayloadPreview: payload)

        let review = try XCTUnwrap(call.argumentsForReview)
        XCTAssertEqual(review.value, payload)
        XCTAssertEqual(review.value.objectValue?["body"], .string(body))
        XCTAssertEqual(
            review.value.objectValue?["to"], .array([.string("first@example.com"), .string("second@example.com")]))
        XCTAssertEqual(review.value.objectValue?["bcc"], .array([.string("private@example.com")]))
        XCTAssertTrue(review.collapsed.isEmpty)
    }

    func testLongDownloadNamesPreserveTheirSupportedFileExtension() {
        for ext in [".txt", ".pdf", ".docx", ".gz"] {
            let name = GoogleDownloadLink.safeFileName(String(repeating: "a", count: 300) + ext)
            XCTAssertEqual(name.count, 120)
            XCTAssertTrue(name.hasSuffix(ext))
        }
    }

    func testMailReviewRejectsMissingFrozenPreviewInsteadOfUsingDisplayArguments() throws {
        let value: JSONValue = .object(["body": .string("[REDACTED]")])
        let redactions = [RunApprovalArgumentRedaction(path: "$.body", reason: "secret_url_param")]
        for tool in ["gmail_send", "outlook_send"] {
            for preview in [nil, JSONValue.null] {
                let call = RunApprovalGatedToolCall(
                    providerCallId: "call", toolName: tool, toolArgumentsHash: "hash",
                    summary: "Send", approvalCategory: nil,
                    displayArguments: RunApprovalDisplayArguments(
                        value: value, redactions: redactions,
                        collapsed: [
                            RunApprovalCollapsedArgumentField(path: "$.body", label: "Body", reason: "display_policy")
                        ]),
                    requestedPayloadPreview: preview)
                XCTAssertNil(call.argumentsForReview)
                XCTAssertNotNil(call.approvalPreviewError)
            }
        }
    }

    func testMailReviewValidatesSenderRecipientsContentAndAttachmentsForBothProviders() throws {
        let payload: [String: JSONValue] = [
            "providerAccountId": .string("a"),
            "senderAccount": .object(["providerAccountId": .string("a"), "email": .string("owner@example.test")]),
            "to": .array([.string("recipient@example.test")]), "cc": .array([]), "bcc": .array([]),
            "subject": .string("Synthetic"), "body": .string("Synthetic"), "attachments": .array([]),
            "digest": .string(String(repeating: "a", count: 64)),
        ]
        for tool in ["gmail_send", "outlook_send"] {
            XCTAssertNil(MailApprovalPreview.error(toolName: tool, preview: .object(payload)))
            for field in payload.keys {
                var invalid = payload
                invalid.removeValue(forKey: field)
                XCTAssertNotNil(MailApprovalPreview.error(toolName: tool, preview: .object(invalid)), field)
            }
            var invalid = payload
            invalid["senderAccount"] = .object([
                "providerAccountId": .string("another-account"), "email": .string("owner@example.test"),
            ])
            XCTAssertNotNil(MailApprovalPreview.error(toolName: tool, preview: .object(invalid)))
            let checksum = String(repeating: "af", count: 32)
            for (hash, size, valid): (String, JSONValue, Bool) in [
                (checksum, .number(42), true), (checksum, .string("42"), false),
                ("hash", .number(42), false), (String(repeating: "z", count: 64), .number(42), false),
            ] {
                var preview = payload
                preview["attachments"] = .array([.object([
                    "downloadId": .string("file"), "name": .string("file.txt"), "mimeType": .string("text/plain"),
                    "sha256": .string(hash), "size": size,
                ])])
                XCTAssertEqual(MailApprovalPreview.error(toolName: tool, preview: .object(preview)) == nil, valid)
            }
        }
    }

    @MainActor func testGoogleFlowRequiresPendingTransactionAndUsesCanonicalFailure() async throws {
        let service = FakeGoogleIntegrationService()
        let flow = GoogleIntegrationFlow(service: service)
        let callback = Self.callback("known")
        let unknown = try await flow.complete(callback: callback)
        XCTAssertNil(unknown)
        XCTAssertEqual(service.lookups, 0)
        _ = try await flow.start(capabilities: ["gmail.read"])
        service.status = "failed"

        let result = try await flow.complete(callback: callback)
        XCTAssertEqual(result?.status, "failed")
        XCTAssertEqual(service.lookups, 1)
        let replay = try await flow.complete(callback: callback)
        XCTAssertNil(replay)
        XCTAssertEqual(service.lookups, 1)
    }

    @MainActor func testGoogleFlowRejectsCanonicalTransactionAndProviderMismatch() async throws {
        let service = FakeGoogleIntegrationService()
        let flow = GoogleIntegrationFlow(service: service)
        _ = try await flow.start(capabilities: ["drive.read"])
        service.responseTransaction = "another"
        let mismatch = try await flow.complete(callback: Self.callback("known"))
        XCTAssertNil(mismatch)
        service.responseTransaction = "known"
        service.provider = "github"
        let providerMismatch = try await flow.complete(callback: Self.callback("known"))
        XCTAssertNil(providerMismatch)
    }

    @MainActor func testGoogleFlowRejectsAccountChangeBeforeCanonicalLookup() async throws {
        let service = FakeGoogleIntegrationService()
        let flow = GoogleIntegrationFlow(service: service)
        _ = try await flow.start(capabilities: ["drive.read"])
        service.googleAuthorizationGeneration = UUID()

        let result = try await flow.complete(callback: Self.callback("known"))
        XCTAssertNil(result)
        XCTAssertEqual(service.lookups, 0)
    }

    @MainActor func testGoogleFlowRequiresExplicitCapabilitySubset() async {
        let service = FakeGoogleIntegrationService()
        let flow = GoogleIntegrationFlow(service: service)
        for capabilities in [[], ["gmail.delete"]] {
            do {
                _ = try await flow.start(capabilities: capabilities)
                XCTFail("Invalid capability selection accepted")
            } catch { /* This test expects the operation to fail. */ }
        }
        XCTAssertEqual(service.starts, 0)
    }

    private static func callback(_ transaction: String) -> URL {
        URL(
            string:
                "gaiaai://integrations?integrationTxnId=\(transaction)&integrationProvider=google&integrationStatus=connected"
        )!
    }
}

@MainActor private final class FakeGoogleIntegrationService: GoogleIntegrationServing {
    var googleAuthorizationGeneration = UUID()
    var starts = 0
    var lookups = 0
    var status = "connected"
    var provider = "google"
    var responseTransaction = "known"
    func startGoogle(capabilities _: [String], providerAccountId _: String?, redirectURI: String) async throws
        -> GoogleIntegrationStart
    {
        starts += 1
        XCTAssertEqual(redirectURI, "gaiaai://integrations")
        return GoogleIntegrationStart(txnId: "known", url: "https://accounts.google.com/authorize")
    }

    func googleTransaction(_: String) async throws -> GoogleIntegrationTransaction {
        lookups += 1
        return GoogleIntegrationTransaction(
            txnId: responseTransaction, provider: provider, status: status, providerAccountId: "a", error: nil)
    }
}

#if canImport(UIKit)
    final class GoogleIntegrationNetworkTests: ConfiguredServerTestCase {
        @MainActor func testProviderLookupFailureIsDistinctFromConfirmedZeroAccounts() async {
            var failing = true
            GoogleIntegrationURLProtocol.handler = { request in
                switch request.url!.path {
                case "/api/v1/integrations":
                    return Data(#"{"integrations":[{"provider":"google","enabled":true},{"provider":"microsoft","enabled":true}]}"#.utf8)
                case "/api/v1/integrations/connected":
                    return Data(#"{"integrations":[]}"#.utf8)
                case "/api/v1/integrations/google/accounts":
                    if failing { throw URLError(.cannotConnectToHost) }
                    return Data(Self.accountsFixture.utf8)
                case "/api/v1/integrations/microsoft/accounts":
                    return Data(#"{"accounts":[],"defaults":{}}"#.utf8)
                default:
                    XCTFail("Unexpected lookup")
                    throw URLError(.badURL)
                }
            }
            let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
            await model.refresh()
            XCTAssertEqual(model.accountStates["google"], .unavailable)
            XCTAssertEqual(model.accountStates["microsoft"], .loaded)
            failing = false
            await model.refresh()
            XCTAssertEqual(model.accountStates["google"], .loaded)
            XCTAssertEqual(model.googleAccounts.accounts.count, 1)
            failing = true
            await model.refresh()
            XCTAssertEqual(model.accountStates["google"], .unavailable)
            XCTAssertEqual(model.googleAccounts.accounts.count, 1, "A failed refresh must preserve cached accounts")
        }

        @MainActor func testWorkspaceRejectsRelativePathSegmentsBeforeDispatch() async {
            GoogleIntegrationURLProtocol.handler = { _ in
                XCTFail("Invalid account identifier reached the network")
                throw URLError(.badURL)
            }
            let service = IntegrationService(apiClient: client())
            for provider in ["google", "microsoft"] {
                for id in [".", ".."] {
                    do {
                        _ = try await service.calendars(provider: provider, accountId: id)
                        XCTFail("Accepted relative account ID")
                    } catch NetworkError.invalidURL { /* Invalid URLs must be rejected. */ } catch { XCTFail("Unexpected error: \(error)") }
                }
            }
        }

        @MainActor func testOAuthStartFailureRefreshesSavedPermissionsForBothProviders() async throws {
            for provider in ["google", "microsoft"] {
                var enabled = ["calendar.read", "calendar.write"]
                GoogleIntegrationURLProtocol.handler = { request in
                    switch request.url!.path {
                    case "/api/v1/integrations":
                        return try JSONSerialization.data(withJSONObject: [
                            "integrations": [["provider": provider, "enabled": true]]
                        ])
                    case "/api/v1/integrations/connected":
                        return Data(#"{"integrations":[]}"#.utf8)
                    case "/api/v1/integrations/\(provider)/accounts":
                        return try JSONSerialization.data(withJSONObject: [
                            "accounts": [
                                [
                                    "provider": provider, "providerAccountId": "a",
                                    "providerAccountUsername": "fixture@example.test",
                                    "grantedCapabilities": ["calendar.read", "calendar.write"],
                                    "enabledCapabilities": enabled,
                                    "reconnectRequired": false, "isDefaultFor": [],
                                ]
                            ], "defaults": [:],
                        ])
                    case "/api/v1/integrations/\(provider)/accounts/a":
                        let payload = try XCTUnwrap(
                            JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                        enabled = try XCTUnwrap(payload["enabledCapabilities"] as? [String])
                        return Data(#"{"success":true}"#.utf8)
                    case "/api/v1/integrations/\(provider)/oauth/start":
                        throw URLError(.cannotConnectToHost)
                    default:
                        XCTFail("Unexpected route: \(request.url!.path)")
                        throw URLError(.badURL)
                    }
                }
                let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
                await model.refresh()
                let form = model.accountForm(provider: provider, accountId: "a")
                form.select(["calendar.read"], saved: enabled)

                let url =
                    provider == "google"
                    ? await model.beginGoogle(capabilities: ["calendar.read"], accountId: "a")
                    : await model.beginMicrosoft(capabilities: ["calendar.read"], accountId: "a")

                XCTAssertNil(url)
                XCTAssertEqual(enabled, ["calendar.read"])
                let saved =
                    provider == "google"
                    ? model.googleAccounts.accounts.first?.enabledCapabilities
                    : model.microsoftAccounts.accounts.first?.enabledCapabilities
                XCTAssertEqual(saved, ["calendar.read"])
                XCTAssertEqual(form.selection(for: try XCTUnwrap(saved)), ["calendar.read"])
                XCTAssertNotNil(model.errorMessage)
                XCTAssertNil(model.actionKey)
            }
        }

        @MainActor func testCanonicalCalendarRefreshResetsOnlyChangedSavedDraftsForBothProviders() async throws {
            for provider in ["google", "microsoft"] {
                var preferredCalendar = "original"
                GoogleIntegrationURLProtocol.handler = { request in
                    switch request.url!.path {
                    case "/api/v1/integrations":
                        return try JSONSerialization.data(withJSONObject: [
                            "integrations": [["provider": provider, "enabled": true]]
                        ])
                    case "/api/v1/integrations/connected":
                        return Data(#"{"integrations":[]}"#.utf8)
                    case "/api/v1/integrations/\(provider)/accounts":
                        return try JSONSerialization.data(withJSONObject: [
                            "accounts": [
                                [
                                    "provider": provider, "providerAccountId": "a",
                                    "providerAccountUsername": "fixture@example.test",
                                    "grantedCapabilities": ["calendar.read"], "enabledCapabilities": ["calendar.read"],
                                    "reconnectRequired": false, "isDefaultFor": [],
                                    "preferredCalendarId": preferredCalendar,
                                ]
                            ], "defaults": [:],
                        ])
                    default:
                        XCTFail("Unexpected route: \(request.url!.path)")
                        throw URLError(.badURL)
                    }
                }
                let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
                await model.refresh()
                let form = model.accountForm(provider: provider, accountId: "a")
                XCTAssertEqual(form.selectedCalendar, "original")
                form.selectedCalendar = "unsaved-choice"

                await model.refresh()
                XCTAssertEqual(form.selectedCalendar, "unsaved-choice")

                preferredCalendar = "changed-elsewhere"
                await model.refresh()
                XCTAssertEqual(form.selectedCalendar, "changed-elsewhere")
                XCTAssertTrue(model.accountForm(provider: provider, accountId: "a") === form)
                XCTAssertNil(model.errorMessage)
            }
        }

        @MainActor func testProviderFormNavigationRetainsEditsAndSeparatesAccounts() {
            let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
            let google = model.accountForm(provider: "google", accountId: "same-account")
            google.select(["gmail.read"], saved: ["gmail.read", "gmail.send"])
            google.selectedCalendar = "calendar-fixture"

            let reopened = model.accountForm(provider: "google", accountId: "same-account")
            XCTAssertTrue(reopened === google)
            XCTAssertEqual(reopened.selection(for: ["gmail.read", "gmail.send"]), ["gmail.read"])
            XCTAssertEqual(reopened.selectedCalendar, "calendar-fixture")
            XCTAssertFalse(model.accountForm(provider: "microsoft", accountId: "same-account") === google)
            XCTAssertFalse(model.accountForm(provider: "google", accountId: "other-account") === google)
        }

        private var previousToken: String?
        override func setUp() {
            super.setUp()
            previousToken = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN")
            KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "isolated-google-test")
        }
        override func tearDown() {
            GoogleIntegrationURLProtocol.handler = nil
            GoogleIntegrationURLProtocol.responseHeaders = [:]
            GoogleIntegrationURLProtocol.responseStatus = 200
            if let previousToken {
                KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: previousToken)
            } else {
                KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN")
            }
            super.tearDown()
        }

        @MainActor func testGoogleCalendarsPageAndSaveAnExplicitAccountBoundSelection() async throws {
            var pages = 0
            GoogleIntegrationURLProtocol.handler = { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer isolated-google-test")
                if request.httpMethod == "PUT" {
                    XCTAssertEqual(request.url?.path, "/api/v1/integrations/google/accounts/stable/default-calendar")
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                    XCTAssertEqual(body["calendarId"] as? String, "calendar-two")
                    return Data(#"{"calendarId":"calendar-two"}"#.utf8)
                }
                XCTAssertEqual(request.url?.path, "/api/v1/integrations/google/accounts/stable/calendars")
                pages += 1
                if pages == 1 {
                    return Data(
                        #"{"calendars":[{"id":"calendar-one","name":"Personal","primary":true,"canWrite":true}],"nextPageToken":"opaque/a"}"#
                            .utf8)
                }
                XCTAssertEqual(
                    URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                    "opaque/a")
                return Data(
                    #"{"calendars":[{"id":"calendar-two","name":"Team","timeZone":"America/New_York","primary":false,"canWrite":false}]}"#
                        .utf8)
            }
            let service = IntegrationService(apiClient: client())
            let calendars = try await service.calendars(provider: "google", accountId: "stable")
            XCTAssertEqual(calendars.map(\.id), ["calendar-one", "calendar-two"])
            XCTAssertTrue(calendars[1].label.contains("Read only"))
            try await service.setDefaultCalendar(provider: "google", accountId: "stable", calendarId: "calendar-two")
        }

        @MainActor func testGoogleStartUsesExplicitCapabilitiesAndCanonicalAccount() async throws {
            GoogleIntegrationURLProtocol.handler = { request in
                XCTAssertEqual(request.url?.path, "/api/v1/integrations/google/oauth/start")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer isolated-google-test")
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                XCTAssertEqual(payload["capabilities"] as? [String], ["drive.read"])
                XCTAssertEqual(payload["providerAccountId"] as? String, "a")
                XCTAssertEqual(payload["redirectUri"] as? String, "gaiaai://integrations")
                XCTAssertNil(payload["token"])
                return Data(#"{"txnId":"known","url":"https://accounts.google.com/authorize"}"#.utf8)
            }
            let result = try await IntegrationService(apiClient: client()).startGoogle(
                capabilities: ["drive.read"], providerAccountId: "a", redirectURI: "gaiaai://integrations")
            XCTAssertEqual(result.txnId, "known")
        }

        @MainActor func testGoogleDownloadUsesAuthenticatedAPIAndExportsSafeNamedBytes() async throws {
            let id = String(repeating: "a", count: 32)
            GoogleIntegrationURLProtocol.responseHeaders = [
                "Content-Disposition": "attachment; filename*=UTF-8''report%20test.txt", "Content-Type": "text/plain",
            ]
            GoogleIntegrationURLProtocol.handler = { request in
                XCTAssertEqual(
                    request.url?.absoluteString, "https://example.invalid/api/v1/integrations/google/downloads/" + id)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer isolated-google-test")
                return Data("private report".utf8)
            }

            let file = try await client().downloadGoogleFile(id)
            defer { file.remove() }

            XCTAssertEqual(file.url.lastPathComponent, "report_test.txt")
            XCTAssertEqual(try Data(contentsOf: file.url), Data("private report".utf8))
        }

        @MainActor func testGoogleDownloadRejectsInvalidIDsBeforeAnyRequest() async {
            GoogleIntegrationURLProtocol.handler = { _ in
                XCTFail("Invalid download sent a request")
                throw URLError(.badURL)
            }
            for id in ["https://other.example/", String(repeating: "a", count: 32) + "?x=1", "../private"] {
                do {
                    _ = try await client().downloadGoogleFile(id)
                    XCTFail("Invalid ID accepted")
                } catch { /* This test expects the operation to fail. */ }
            }
        }

        @MainActor func testGoogleDownloadRejectsExpiredRedirectedAndOversizedResponses() async {
            let id = String(repeating: "a", count: 32)
            for status in [403, 410, 302, 200] {
                GoogleIntegrationURLProtocol.responseStatus = status
                GoogleIntegrationURLProtocol.responseHeaders =
                    status == 302
                    ? ["Location": "https://other.example/private"]
                    : ["Content-Length": String(GoogleDownloadLink.maximumBytes + 1)]
                GoogleIntegrationURLProtocol.handler = { _ in Data("small".utf8) }
                do {
                    _ = try await client().downloadGoogleFile(id)
                    XCTFail("Invalid response accepted")
                } catch { /* This test expects the operation to fail. */ }
            }
            GoogleIntegrationURLProtocol.responseHeaders = [:]
            GoogleIntegrationURLProtocol.responseStatus = 200
            GoogleIntegrationURLProtocol.handler = { _ in
                Data(repeating: 120, count: GoogleDownloadLink.maximumBytes + 1)
            }
            do {
                _ = try await client().downloadGoogleFile(id)
                XCTFail("Unbounded stream accepted")
            } catch { /* This test expects the operation to fail. */ }
        }

        @MainActor func testGoogleDefaultsUseIndependentCanonicalServiceRoutes() async throws {
            var seen: [String] = []
            GoogleIntegrationURLProtocol.handler = { request in
                seen.append(request.url!.path)
                XCTAssertEqual(request.httpMethod, "PUT")
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                XCTAssertNotNil(payload["providerAccountId"])
                return Data(#"{"success":true}"#.utf8)
            }
            let service = IntegrationService(apiClient: client())
            try await service.setGoogleDefault(service: "gmail", accountId: "a")
            try await service.setGoogleDefault(service: "drive", accountId: "b")
            XCTAssertEqual(
                seen, ["/api/v1/integrations/google/defaults/gmail", "/api/v1/integrations/google/defaults/drive"])
        }

        @MainActor func testReconnectSavesFullSelectionBeforeConsentAndCallbackKeepsDisabledAccess() async throws {
            var enabled = ["gmail.read", "gmail.send"]
            var events: [String] = []
            GoogleIntegrationURLProtocol.handler = { request in
                switch request.url!.path {
                case "/api/v1/integrations":
                    return Data(#"{"integrations":[{"provider":"google","enabled":true}]}"#.utf8)
                case "/api/v1/integrations/connected":
                    return Data(#"{"integrations":[{"provider":"google","providerAccountId":"a"}]}"#.utf8)
                case "/api/v1/integrations/google/accounts":
                    return try JSONSerialization.data(withJSONObject: [
                        "accounts": [
                            [
                                "provider": "google", "providerAccountId": "a",
                                "providerAccountUsername": "a@example.test",
                                "grantedCapabilities": ["gmail.read", "gmail.send", "drive.read"],
                                "enabledCapabilities": enabled, "reconnectRequired": false, "isDefaultFor": [],
                            ]
                        ], "defaults": [:],
                    ])
                case "/api/v1/integrations/google/accounts/a":
                    XCTAssertEqual(request.httpMethod, "PATCH")
                    let payload = try XCTUnwrap(
                        JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                    enabled = try XCTUnwrap(payload["enabledCapabilities"] as? [String])
                    XCTAssertEqual(enabled, ["drive.read", "gmail.read"])
                    events.append("save")
                    return Data(#"{"success":true}"#.utf8)
                case "/api/v1/integrations/google/oauth/start":
                    XCTAssertEqual(events, ["save"])
                    XCTAssertFalse(enabled.contains("gmail.send"))
                    let payload = try XCTUnwrap(
                        JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                    XCTAssertEqual(payload["capabilities"] as? [String], enabled)
                    XCTAssertEqual(payload["providerAccountId"] as? String, "a")
                    events.append("consent")
                    return Data(#"{"txnId":"known","url":"https://accounts.google.com/authorize"}"#.utf8)
                case "/api/v1/integrations/google/oauth/transactions/known":
                    return Data(
                        #"{"txnId":"known","provider":"google","status":"connected","providerAccountId":"a"}"#.utf8)
                default:
                    XCTFail("Unexpected route")
                    throw URLError(.badURL)
                }
            }
            let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
            await model.refresh()

            let url = await model.beginGoogle(capabilities: ["gmail.read", "drive.read"], accountId: "a")

            XCTAssertNotNil(url)
            XCTAssertEqual(events, ["save", "consent"])
            await model.completeGoogleCallback(
                URL(
                    string:
                        "gaiaai://integrations?integrationTxnId=known&integrationProvider=google&integrationStatus=connected"
                )!)
            XCTAssertEqual(model.googleAccounts.accounts.first?.enabledCapabilities, ["drive.read", "gmail.read"])
            XCTAssertFalse(model.googleAccounts.accounts.first!.enabledCapabilities.contains("gmail.send"))
            XCTAssertNil(model.errorMessage)
        }

        @MainActor func testSaveAndReconnectExcludeOutOfOrderGoogleWritesAcrossViewModels() async throws {
            try await assertIntegrationMutationExclusion(provider: "google", saveFirst: true)
            try await assertIntegrationMutationExclusion(provider: "google", saveFirst: false)
        }

        @MainActor func testReconnectSaveFailurePreventsConsent() async {
            var starts = 0
            GoogleIntegrationURLProtocol.handler = { request in
                switch request.url!.path {
                case "/api/v1/integrations":
                    return Data(#"{"integrations":[{"provider":"google","enabled":true}]}"#.utf8)
                case "/api/v1/integrations/connected": return Data(#"{"integrations":[]}"#.utf8)
                case "/api/v1/integrations/google/accounts": return Data(Self.accountsFixture.utf8)
                case "/api/v1/integrations/google/accounts/a": throw URLError(.cannotConnectToHost)
                case "/api/v1/integrations/google/oauth/start":
                    starts += 1
                    throw URLError(.badURL)
                default:
                    XCTFail("Unexpected route")
                    throw URLError(.badURL)
                }
            }
            let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
            await model.refresh()

            let url = await model.beginGoogle(capabilities: ["drive.read"], accountId: "a")

            XCTAssertNil(url)
            XCTAssertEqual(starts, 0)
            XCTAssertFalse(model.awaitingExternalReturn)
            XCTAssertNotNil(model.errorMessage)
            XCTAssertNil(model.actionKey)
        }

        @MainActor func testConnectedGoogleAccountsRemainVisibleWhenProviderUnavailable() async throws {
            for available in [#"{"integrations":[]}"#, #"{"integrations":[{"provider":"google","enabled":false}]}"#] {
                GoogleIntegrationURLProtocol.handler = { request in
                    switch request.url!.path {
                    case "/api/v1/integrations": return Data(available.utf8)
                    case "/api/v1/integrations/connected":
                        return Data(#"{"integrations":[{"provider":"google","providerAccountId":"a"}]}"#.utf8)
                    case "/api/v1/integrations/google/accounts": return Data(Self.accountsFixture.utf8)
                    default:
                        XCTFail("Unexpected route")
                        throw URLError(.badURL)
                    }
                }
                let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
                await model.refresh()
                XCTAssertEqual(model.googleAccounts.accounts.map(\.id), ["a"])
                XCTAssertNil(model.errorMessage)
                let account = try XCTUnwrap(model.googleAccounts.accounts.first)
                let connection = await model.beginGoogle(capabilities: ["drive.read"], accountId: account.id)
                XCTAssertNil(connection)
                await model.updateGoogle(account, capabilities: ["drive.read"])
                await model.setGoogleDefault("drive", account: account)
            }
        }

        @MainActor func testFailedDisconnectAndFailedRefreshKeepAccountBlockedUntilCanonicalReload() async throws {
            var failAccounts = false
            var mutationRequests = 0
            GoogleIntegrationURLProtocol.handler = { request in
                switch request.url!.path {
                case "/api/v1/integrations":
                    return Data(
                        (failAccounts
                            ? #"{"integrations":[]}"# : #"{"integrations":[{"provider":"google","enabled":true}]}"#)
                            .utf8)
                case "/api/v1/integrations/connected":
                    return Data(
                        (failAccounts
                            ? #"{"integrations":[]}"#
                            : #"{"integrations":[{"provider":"google","providerAccountId":"a"}]}"#).utf8)
                case "/api/v1/integrations/google/accounts":
                    if failAccounts { throw URLError(.cannotConnectToHost) }
                    return Data(Self.accountsFixture.utf8)
                case "/api/v1/integrations/google/accounts/a":
                    mutationRequests += 1
                    failAccounts = true
                    throw URLError(.cannotConnectToHost)
                default:
                    mutationRequests += 1
                    XCTFail("Blocked account action escaped")
                    throw URLError(.badURL)
                }
            }
            let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
            await model.refresh()
            let account = try XCTUnwrap(model.googleAccounts.accounts.first)
            await model.disconnectGoogle(account)

            XCTAssertTrue(model.isGoogleRevocationPending(account))
            XCTAssertTrue(model.unresolvedGoogleDisconnects.contains(account.id))
            XCTAssertTrue(model.availableIntegrations.isEmpty)
            XCTAssertTrue(model.connectedIntegrations.isEmpty)
            XCTAssertEqual(model.googleAccounts.accounts.map(\.id), ["a"])
            XCTAssertEqual(model.providerOrder, ["google"])
            XCTAssertNil(model.actionKey)
            let reconnect = await model.beginGoogle(capabilities: ["drive.read"], accountId: account.id)
            XCTAssertNil(reconnect)
            await model.updateGoogle(account, capabilities: ["drive.read"])
            await model.setGoogleDefault("drive", account: account)
            XCTAssertEqual(mutationRequests, 1)

            failAccounts = false
            await model.refresh()
            XCTAssertTrue(model.unresolvedGoogleDisconnects.isEmpty)
            XCTAssertFalse(model.isGoogleRevocationPending(account))
        }

        @MainActor func testGoogleLookupFailureDoesNotHideOtherConnectedProviders() async {
            GoogleIntegrationURLProtocol.handler = { request in
                switch request.url!.path {
                case "/api/v1/integrations":
                    return Data(
                        #"{"integrations":[{"provider":"google","enabled":true},{"provider":"spotify","enabled":true}]}"#
                            .utf8)
                case "/api/v1/integrations/connected":
                    return Data(#"{"integrations":[{"provider":"spotify","providerAccountId":"music"}]}"#.utf8)
                case "/api/v1/integrations/google/accounts": throw URLError(.cannotConnectToHost)
                default:
                    XCTFail("Unexpected route")
                    throw URLError(.badURL)
                }
            }
            let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
            await model.refresh()

            XCTAssertTrue(model.availableIntegrations.contains { $0.provider == "spotify" })
            XCTAssertEqual(model.connectedIntegrations.map(\.provider), ["spotify"])
            XCTAssertTrue(model.providerOrder.contains("spotify"))
            XCTAssertEqual(model.accountStates["google"], .unavailable)
            XCTAssertNil(model.errorMessage, "A single provider failure should not interrupt other settings")
            XCTAssertFalse(model.isLoading)
        }

        private static let accountsFixture =
            #"{"accounts":[{"provider":"google","providerAccountId":"a","providerAccountUsername":"a@example.com","grantedCapabilities":["drive.read"],"enabledCapabilities":["drive.read"],"reconnectRequired":false,"isDefaultFor":[]}],"defaults":{"drive":"a"}}"#

        private func client() -> APIClient {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [GoogleIntegrationURLProtocol.self]
            return APIClient(
                session: URLSession(configuration: configuration),
                configuration: APIClientConfiguration(
                    baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: ""))
        }

        private static func body(_ request: URLRequest) -> Data {
            if let data = request.httpBody { return data }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var result = Data()
            var buffer = [UInt8](repeating: 0, count: 512)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                result.append(contentsOf: buffer.prefix(count))
            }
            return result
        }
    }

    private final class GoogleIntegrationURLProtocol: URLProtocol, @unchecked Sendable {
        static var handler: ((URLRequest) throws -> Data)?
        static var responseHeaders: [String: String] = [:]
        static var responseStatus = 200
        override class func canInit(with _: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            do {
                let data = try Self.handler!(request)
                client?.urlProtocol(
                    self,
                    didReceive: HTTPURLResponse(
                        url: request.url!, statusCode: Self.responseStatus, httpVersion: nil,
                        headerFields: Self.responseHeaders)!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch { client?.urlProtocol(self, didFailWithError: error) }
        }
        override func stopLoading() { /* The fixture owns no transport to cancel. */ }
    }
#endif

final class MicrosoftIntegrationTests: XCTestCase {
    func testMicrosoftDownloadMatchesOnlyExactCanonicalRelativePathsAndSanitizesNames() {
        let id = String(repeating: "a", count: 32)
        let path = "/integrations/microsoft/downloads/\(id)"
        XCTAssertEqual(GoogleDownloadLink.id(path), id)
        for invalid in [
            "https://api.example.test" + path, "/" + path, path + "?token=x", path + "#x", path + "/extra",
            String(path.dropLast()), path.replacingOccurrences(of: "aaaa", with: "%61aaa"),
        ] {
            XCTAssertNil(GoogleDownloadLink.id(invalid), invalid)
        }
        let safe = GoogleDownloadLink.safeFileName("../private\\file\nname.txt")
        XCTAssertFalse(safe.hasPrefix("."))
        XCTAssertFalse(safe.contains("/"))
        XCTAssertFalse(safe.contains("\\"))
        XCTAssertFalse(safe.contains("\n"))
        XCTAssertLessThanOrEqual(GoogleDownloadLink.safeFileName(String(repeating: "x", count: 300)).count, 120)
        XCTAssertEqual(
            GoogleDownloadLink.fileName(
                contentDisposition: "attachment; filename*=UTF-8''report%20test.txt", suggested: "Unknown"),
            "report_test.txt")
        XCTAssertEqual(
            GoogleDownloadLink.fileName(
                contentDisposition: "attachment; filename*=UTF-8''..%2Fprivate%2Freport.txt", suggested: nil),
            "private_report.txt")
        XCTAssertEqual(
            GoogleDownloadLink.fileName(contentDisposition: "attachment; filename*=UTF-8''a+b.txt", suggested: nil),
            "a_b.txt")
        XCTAssertEqual(
            GoogleDownloadLink.fileName(
                contentDisposition: "attachment; filename*=UTF-8''%invalid", suggested: "report.txt"), "report.txt")
    }

    func testMicrosoftExportCleanupDoesNotRemoveOtherTemporaryFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("other.txt")
        try Data("other owner".utf8).write(to: file)

        GoogleDownloadExport(url: file).remove()

        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testMicrosoftAccountFixtureKeepsSeparateDefaultsAndMissingConsent() throws {
        let data = Data(
            #"{"accounts":[{"provider":"microsoft","providerAccountId":"a","providerAccountUsername":"a@example.com","grantedCapabilities":["outlook.read"],"enabledCapabilities":["outlook.read","outlook.send"],"reconnectRequired":false,"isDefaultFor":["outlook"]},{"provider":"microsoft","providerAccountId":"b","providerAccountUsername":"b@example.com","grantedCapabilities":["onedrive.read"],"enabledCapabilities":["onedrive.read"],"reconnectRequired":true,"revocationPending":true,"isDefaultFor":["onedrive"]}],"defaults":{"outlook":"a","onedrive":"b"}}"#
                .utf8)
        let result = try JSONDecoder().decode(MicrosoftIntegrationAccountsResponse.self, from: data)

        XCTAssertEqual(result.accounts.count, 2)
        XCTAssertEqual(result.defaults["outlook"], "a")
        XCTAssertEqual(result.defaults["onedrive"], "b")
        XCTAssertEqual(result.accounts[0].missingCapabilities, ["outlook.send"])
        XCTAssertTrue(result.accounts[0].canDefault(for: "outlook"))
        XCTAssertFalse(result.accounts[0].canDefault(for: "onedrive"))
        XCTAssertFalse(result.accounts[1].canDefault(for: "onedrive"))
        XCTAssertEqual(result.accounts[1].revocationPending, true)
    }

    func testMicrosoftCallbackRejectsLookalikesExtraPathsCredentialsAndFragments() {
        for value in [
            "https://example.invalid/integrations", "gaiaai://integrations.evil", "gaiaai://evil/integrations",
            "gaiaai://integrations/extra", "gaiaai://user@integrations", "gaiaai://integrations:123",
            "gaiaai://integrations#fragment",
        ] {
            XCTAssertFalse(MicrosoftIntegrationCallback.isEndpoint(URL(string: value)!), value)
        }
    }

    func testMicrosoftRevocationPendingPreventsDefaultsWithoutReconnectFlag() throws {
        let data = Data(
            #"{"provider":"microsoft","providerAccountId":"a","providerAccountUsername":"a@example.com","grantedCapabilities":["outlook.read","onedrive.read"],"enabledCapabilities":["outlook.read","onedrive.read"],"reconnectRequired":false,"revocationPending":true,"isDefaultFor":[]}"#
                .utf8)
        let account = try JSONDecoder().decode(MicrosoftIntegrationAccount.self, from: data)
        XCTAssertFalse(account.canDefault(for: "outlook"))
        XCTAssertFalse(account.canDefault(for: "onedrive"))
    }

    func testMicrosoftCallbackRejectsDuplicateMissingAndWrongProviderFields() {
        for query in [
            "integrationTxnId=t&integrationProvider=microsoft&integrationStatus=connected&integrationTxnId=t",
            "integrationTxnId=t&integrationProvider=github&integrationStatus=connected",
            "integrationTxnId=t&integrationProvider=microsoft&integrationStatus=surprise",
            "integrationProvider=microsoft&integrationStatus=connected",
        ] {
            XCTAssertNil(MicrosoftIntegrationCallback.transactionId(URL(string: "gaiaai://integrations?" + query)!))
        }
    }

    func testMicrosoftCallbackRecognizesPercentEncodedMicrosoftKeys() {
        let url = URL(
            string:
                "gaiaai://integrations?%69ntegrationTxnId=t&integrationProvider=microsoft&integrationStatus=connected")!
        XCTAssertTrue(MicrosoftIntegrationCallback.hasMicrosoftFields(url))
        XCTAssertEqual(MicrosoftIntegrationCallback.transactionId(url), "t")
    }

    func testOutlookSendReviewUsesCompleteFrozenSenderRecipientsBodyAndAttachments() throws {
        let body = String(repeating: "Exact body line\n", count: 1000)
        let payload: JSONValue = .object([
            "providerAccountId": .string("a"),
            "senderAccount": .object(["providerAccountId": .string("a"), "email": .string("sender@example.com")]),
            "to": .array([.string("first@example.com"), .string("second@example.com")]),
            "cc": .array([.string("cc@example.com")]),
            "bcc": .array([.string("private@example.com")]), "subject": .string("Exact subject"), "body": .string(body),
            "attachments": .array([
                .object([
                    "downloadId": .string("download-one"), "name": .string("report.txt"),
                    "mimeType": .string("text/plain"), "size": .number(42), "sha256": .string(String(repeating: "ab", count: 32)),
                ])
            ]), "digest": .string(String(repeating: "a", count: 64)),
        ])
        let call = RunApprovalGatedToolCall(
            providerCallId: "call", toolName: "outlook_send", toolArgumentsHash: "digest", summary: "Send email",
            approvalCategory: nil,
            displayArguments: RunApprovalDisplayArguments(
                value: .object(["body": .string("short preview")]), redactions: [], collapsed: []),
            requestedPayloadPreview: payload)

        let review = try XCTUnwrap(call.argumentsForReview)
        XCTAssertEqual(review.value, payload)
        XCTAssertEqual(review.value.objectValue?["body"], .string(body))
        XCTAssertEqual(
            review.value.objectValue?["to"], .array([.string("first@example.com"), .string("second@example.com")]))
        XCTAssertEqual(review.value.objectValue?["bcc"], .array([.string("private@example.com")]))
        XCTAssertTrue(review.collapsed.isEmpty)
    }

    func testOutlookReviewRejectsNullFrozenPreviewDespiteDisplayArguments() {
        let value: JSONValue = .object(["body": .string("[REDACTED]")])
        let redactions = [RunApprovalArgumentRedaction(path: "$.body", reason: "secret_url_param")]
        for preview in [nil, JSONValue.null] {
            let call = RunApprovalGatedToolCall(
                providerCallId: "call", toolName: "outlook_send", toolArgumentsHash: "hash",
                summary: "Send", approvalCategory: nil,
                displayArguments: RunApprovalDisplayArguments(
                    value: value, redactions: redactions,
                    collapsed: [
                        RunApprovalCollapsedArgumentField(path: "$.body", label: "Body", reason: "display_policy")
                    ]),
                requestedPayloadPreview: preview)
            XCTAssertNil(call.argumentsForReview)
            XCTAssertNotNil(call.approvalPreviewError)
        }
    }

    @MainActor func testMicrosoftFlowRequiresPendingTransactionAndUsesCanonicalFailure() async throws {
        let service = FakeMicrosoftIntegrationService()
        let flow = MicrosoftIntegrationFlow(service: service)
        let callback = Self.callback("known")
        let unknown = try await flow.complete(callback: callback)
        XCTAssertNil(unknown)
        XCTAssertEqual(service.lookups, 0)
        _ = try await flow.start(capabilities: ["outlook.read"])
        service.status = "failed"

        let result = try await flow.complete(callback: callback)
        XCTAssertEqual(result?.status, "failed")
        XCTAssertEqual(service.lookups, 1)
        let replay = try await flow.complete(callback: callback)
        XCTAssertNil(replay)
        XCTAssertEqual(service.lookups, 1)
    }

    @MainActor func testMicrosoftFlowRejectsCanonicalTransactionAndProviderMismatch() async throws {
        let service = FakeMicrosoftIntegrationService()
        let flow = MicrosoftIntegrationFlow(service: service)
        _ = try await flow.start(capabilities: ["onedrive.read"])
        service.responseTransaction = "another"
        let mismatch = try await flow.complete(callback: Self.callback("known"))
        XCTAssertNil(mismatch)
        service.responseTransaction = "known"
        service.provider = "github"
        let providerMismatch = try await flow.complete(callback: Self.callback("known"))
        XCTAssertNil(providerMismatch)
    }

    @MainActor func testMicrosoftFlowRejectsAccountChangeBeforeCanonicalLookup() async throws {
        let service = FakeMicrosoftIntegrationService()
        let flow = MicrosoftIntegrationFlow(service: service)
        _ = try await flow.start(capabilities: ["onedrive.read"])
        service.microsoftAuthorizationGeneration = UUID()

        let result = try await flow.complete(callback: Self.callback("known"))
        XCTAssertNil(result)
        XCTAssertEqual(service.lookups, 0)
    }

    @MainActor func testMicrosoftFlowRequiresExplicitCapabilitySubset() async {
        let service = FakeMicrosoftIntegrationService()
        let flow = MicrosoftIntegrationFlow(service: service)
        for capabilities in [[], ["outlook.delete"]] {
            do {
                _ = try await flow.start(capabilities: capabilities)
                XCTFail("Invalid capability selection accepted")
            } catch { /* This test expects the operation to fail. */ }
        }
        XCTAssertEqual(service.starts, 0)
    }

    private static func callback(_ transaction: String) -> URL {
        URL(
            string:
                "gaiaai://integrations?integrationTxnId=\(transaction)&integrationProvider=microsoft&integrationStatus=connected"
        )!
    }
}

@MainActor private final class FakeMicrosoftIntegrationService: MicrosoftIntegrationServing {
    var microsoftAuthorizationGeneration = UUID()
    var starts = 0
    var lookups = 0
    var status = "connected"
    var provider = "microsoft"
    var responseTransaction = "known"
    func startMicrosoft(capabilities _: [String], providerAccountId _: String?, redirectURI: String) async throws
        -> MicrosoftIntegrationStart
    {
        starts += 1
        XCTAssertEqual(redirectURI, "gaiaai://integrations")
        return MicrosoftIntegrationStart(txnId: "known", url: "https://accounts.microsoft.com/authorize")
    }

    func microsoftTransaction(_: String) async throws -> MicrosoftIntegrationTransaction {
        lookups += 1
        return MicrosoftIntegrationTransaction(
            txnId: responseTransaction, provider: provider, status: status, providerAccountId: "a", error: nil)
    }
}

#if canImport(UIKit)
    final class MicrosoftIntegrationNetworkTests: ConfiguredServerTestCase {
        private var previousToken: String?
        override func setUp() {
            super.setUp()
            previousToken = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN")
            KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "isolated-microsoft-test")
        }
        override func tearDown() {
            MicrosoftIntegrationURLProtocol.handler = nil
            MicrosoftIntegrationURLProtocol.responseHeaders = [:]
            MicrosoftIntegrationURLProtocol.responseStatus = 200
            if let previousToken {
                KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: previousToken)
            } else {
                KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN")
            }
            super.tearDown()
        }

        @MainActor func testMicrosoftCalendarsPageAndSaveAnExplicitAccountBoundSelection() async throws {
            var pages = 0
            MicrosoftIntegrationURLProtocol.handler = { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer isolated-microsoft-test")
                if request.httpMethod == "PUT" {
                    XCTAssertEqual(request.url?.path, "/api/v1/integrations/microsoft/accounts/stable/default-calendar")
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                    XCTAssertEqual(body["calendarId"] as? String, "calendar-two")
                    return Data(#"{"calendarId":"calendar-two"}"#.utf8)
                }
                XCTAssertEqual(request.url?.path, "/api/v1/integrations/microsoft/accounts/stable/calendars")
                pages += 1
                if pages == 1 {
                    return Data(
                        #"{"calendars":[{"id":"calendar-one","name":"Personal","primary":true,"canWrite":true}],"nextPageToken":"opaque/a"}"#
                            .utf8)
                }
                XCTAssertEqual(
                    URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                    "opaque/a")
                return Data(
                    #"{"calendars":[{"id":"calendar-two","name":"Team","timeZone":"America/New_York","primary":false,"canWrite":false}]}"#
                        .utf8)
            }
            let service = IntegrationService(apiClient: client())
            let calendars = try await service.calendars(provider: "microsoft", accountId: "stable")
            XCTAssertEqual(calendars.map(\.id), ["calendar-one", "calendar-two"])
            XCTAssertTrue(calendars[1].label.contains("Read only"))
            try await service.setDefaultCalendar(provider: "microsoft", accountId: "stable", calendarId: "calendar-two")
        }

        @MainActor func testMicrosoftStartUsesExplicitCapabilitiesAndCanonicalAccount() async throws {
            MicrosoftIntegrationURLProtocol.handler = { request in
                XCTAssertEqual(request.url?.path, "/api/v1/integrations/microsoft/oauth/start")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer isolated-microsoft-test")
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                XCTAssertEqual(payload["capabilities"] as? [String], ["onedrive.read"])
                XCTAssertEqual(payload["providerAccountId"] as? String, "a")
                XCTAssertEqual(payload["redirectUri"] as? String, "gaiaai://integrations")
                XCTAssertNil(payload["token"])
                return Data(#"{"txnId":"known","url":"https://accounts.microsoft.com/authorize"}"#.utf8)
            }
            let result = try await IntegrationService(apiClient: client()).startMicrosoft(
                capabilities: ["onedrive.read"], providerAccountId: "a", redirectURI: "gaiaai://integrations")
            XCTAssertEqual(result.txnId, "known")
        }

        @MainActor func testMicrosoftDownloadUsesAuthenticatedAPIAndExportsSafeNamedBytes() async throws {
            let id = String(repeating: "a", count: 32)
            MicrosoftIntegrationURLProtocol.responseHeaders = [
                "Content-Disposition": "attachment; filename*=UTF-8''report%20test.txt", "Content-Type": "text/plain",
            ]
            MicrosoftIntegrationURLProtocol.handler = { request in
                XCTAssertEqual(
                    request.url?.absoluteString, "https://example.invalid/api/v1/integrations/microsoft/downloads/" + id
                )
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer isolated-microsoft-test")
                return Data("private report".utf8)
            }

            let file = try await client().downloadGoogleFile(id, provider: "microsoft")
            defer { file.remove() }

            XCTAssertEqual(file.url.lastPathComponent, "report_test.txt")
            XCTAssertEqual(try Data(contentsOf: file.url), Data("private report".utf8))
        }

        @MainActor func testMicrosoftDownloadRejectsInvalidIDsBeforeAnyRequest() async {
            MicrosoftIntegrationURLProtocol.handler = { _ in
                XCTFail("Invalid download sent a request")
                throw URLError(.badURL)
            }
            for id in ["https://other.example/", String(repeating: "a", count: 32) + "?x=1", "../private"] {
                do {
                    _ = try await client().downloadGoogleFile(id, provider: "microsoft")
                    XCTFail("Invalid ID accepted")
                } catch { /* This test expects the operation to fail. */ }
            }
        }

        @MainActor func testMicrosoftDownloadRejectsExpiredRedirectedAndOversizedResponses() async {
            let id = String(repeating: "a", count: 32)
            for status in [403, 410, 302, 200] {
                MicrosoftIntegrationURLProtocol.responseStatus = status
                MicrosoftIntegrationURLProtocol.responseHeaders =
                    status == 302
                    ? ["Location": "https://other.example/private"]
                    : ["Content-Length": String(GoogleDownloadLink.maximumBytes + 1)]
                MicrosoftIntegrationURLProtocol.handler = { _ in Data("small".utf8) }
                do {
                    _ = try await client().downloadGoogleFile(id, provider: "microsoft")

                    XCTFail("Invalid response accepted")
                } catch { /* This test expects the operation to fail. */ }
            }
            MicrosoftIntegrationURLProtocol.responseHeaders = [:]
            MicrosoftIntegrationURLProtocol.responseStatus = 200
            MicrosoftIntegrationURLProtocol.handler = { _ in
                Data(repeating: 120, count: GoogleDownloadLink.maximumBytes + 1)
            }
            do {
                _ = try await client().downloadGoogleFile(id, provider: "microsoft")

                XCTFail("Unbounded stream accepted")
            } catch { /* This test expects the operation to fail. */ }
        }

        @MainActor func testMicrosoftDefaultsUseIndependentCanonicalServiceRoutes() async throws {
            var seen: [String] = []
            MicrosoftIntegrationURLProtocol.handler = { request in
                seen.append(request.url!.path)
                XCTAssertEqual(request.httpMethod, "PUT")
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                XCTAssertNotNil(payload["providerAccountId"])
                return Data(#"{"success":true}"#.utf8)
            }
            let service = IntegrationService(apiClient: client())
            try await service.setMicrosoftDefault(service: "outlook", accountId: "a")
            try await service.setMicrosoftDefault(service: "onedrive", accountId: "b")
            XCTAssertEqual(
                seen,
                ["/api/v1/integrations/microsoft/defaults/outlook", "/api/v1/integrations/microsoft/defaults/onedrive"])
        }

        @MainActor func testReconnectSavesFullSelectionBeforeConsentAndCallbackKeepsDisabledAccess() async throws {
            var enabled = ["outlook.read", "outlook.send"]
            var events: [String] = []
            MicrosoftIntegrationURLProtocol.handler = { request in
                switch request.url!.path {
                case "/api/v1/integrations":
                    return Data(#"{"integrations":[{"provider":"microsoft","enabled":true}]}"#.utf8)
                case "/api/v1/integrations/connected":
                    return Data(#"{"integrations":[{"provider":"microsoft","providerAccountId":"a"}]}"#.utf8)
                case "/api/v1/integrations/microsoft/accounts":
                    return try JSONSerialization.data(withJSONObject: [
                        "accounts": [
                            [
                                "provider": "microsoft", "providerAccountId": "a",
                                "providerAccountUsername": "a@example.test",
                                "grantedCapabilities": ["outlook.read", "outlook.send", "onedrive.read"],
                                "enabledCapabilities": enabled, "reconnectRequired": false, "isDefaultFor": [],
                            ]
                        ], "defaults": [:],
                    ])
                case "/api/v1/integrations/microsoft/accounts/a":
                    XCTAssertEqual(request.httpMethod, "PATCH")
                    let payload = try XCTUnwrap(
                        JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                    enabled = try XCTUnwrap(payload["enabledCapabilities"] as? [String])
                    XCTAssertEqual(enabled, ["onedrive.read", "outlook.read"])
                    events.append("save")
                    return Data(#"{"success":true}"#.utf8)
                case "/api/v1/integrations/microsoft/oauth/start":
                    XCTAssertEqual(events, ["save"])
                    XCTAssertFalse(enabled.contains("outlook.send"))
                    let payload = try XCTUnwrap(
                        JSONSerialization.jsonObject(with: Self.body(request)) as? [String: Any])
                    XCTAssertEqual(payload["capabilities"] as? [String], enabled)
                    XCTAssertEqual(payload["providerAccountId"] as? String, "a")
                    events.append("consent")
                    return Data(#"{"txnId":"known","url":"https://accounts.microsoft.com/authorize"}"#.utf8)
                case "/api/v1/integrations/microsoft/oauth/transactions/known":
                    return Data(
                        #"{"txnId":"known","provider":"microsoft","status":"connected","providerAccountId":"a"}"#.utf8)
                default:
                    XCTFail("Unexpected route")
                    throw URLError(.badURL)
                }
            }
            let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
            await model.refresh()

            let url = await model.beginMicrosoft(capabilities: ["outlook.read", "onedrive.read"], accountId: "a")

            XCTAssertNotNil(url)
            XCTAssertEqual(events, ["save", "consent"])
            await model.completeMicrosoftCallback(
                URL(
                    string:
                        "gaiaai://integrations?integrationTxnId=known&integrationProvider=microsoft&integrationStatus=connected"
                )!)
            XCTAssertEqual(
                model.microsoftAccounts.accounts.first?.enabledCapabilities, ["onedrive.read", "outlook.read"])
            XCTAssertFalse(model.microsoftAccounts.accounts.first!.enabledCapabilities.contains("outlook.send"))
            XCTAssertNil(model.errorMessage)
        }

        @MainActor func testReconnectSaveFailurePreventsConsent() async {
            var starts = 0
            MicrosoftIntegrationURLProtocol.handler = { request in
                switch request.url!.path {
                case "/api/v1/integrations":
                    return Data(#"{"integrations":[{"provider":"microsoft","enabled":true}]}"#.utf8)
                case "/api/v1/integrations/connected": return Data(#"{"integrations":[]}"#.utf8)
                case "/api/v1/integrations/microsoft/accounts": return Data(Self.accountsFixture.utf8)
                case "/api/v1/integrations/microsoft/accounts/a": throw URLError(.cannotConnectToHost)
                case "/api/v1/integrations/microsoft/oauth/start":
                    starts += 1
                    throw URLError(.badURL)
                default:
                    XCTFail("Unexpected route")
                    throw URLError(.badURL)
                }
            }
            let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
            await model.refresh()

            let url = await model.beginMicrosoft(capabilities: ["onedrive.read"], accountId: "a")

            XCTAssertNil(url)
            XCTAssertEqual(starts, 0)
            XCTAssertFalse(model.awaitingExternalReturn)
            XCTAssertNotNil(model.errorMessage)
            XCTAssertNil(model.actionKey)
        }

        @MainActor func testConnectedMicrosoftAccountsRemainVisibleWhenProviderUnavailable() async throws {
            for available in [#"{"integrations":[]}"#, #"{"integrations":[{"provider":"microsoft","enabled":false}]}"#]
            {
                MicrosoftIntegrationURLProtocol.handler = { request in
                    switch request.url!.path {
                    case "/api/v1/integrations": return Data(available.utf8)
                    case "/api/v1/integrations/connected":
                        return Data(#"{"integrations":[{"provider":"microsoft","providerAccountId":"a"}]}"#.utf8)
                    case "/api/v1/integrations/microsoft/accounts": return Data(Self.accountsFixture.utf8)
                    default:
                        XCTFail("Unexpected route")
                        throw URLError(.badURL)
                    }
                }
                let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
                await model.refresh()
                XCTAssertEqual(model.microsoftAccounts.accounts.map(\.id), ["a"])
                XCTAssertNil(model.errorMessage)
                let account = try XCTUnwrap(model.microsoftAccounts.accounts.first)
                let connection = await model.beginMicrosoft(capabilities: ["onedrive.read"], accountId: account.id)
                XCTAssertNil(connection)
                await model.updateMicrosoft(account, capabilities: ["onedrive.read"])
                await model.setMicrosoftDefault("onedrive", account: account)
            }
        }

        @MainActor func testFailedDisconnectAndFailedRefreshKeepAccountBlockedUntilCanonicalReload() async throws {
            var failAccounts = false
            var mutationRequests = 0
            MicrosoftIntegrationURLProtocol.handler = { request in
                switch request.url!.path {
                case "/api/v1/integrations":
                    return Data(
                        (failAccounts
                            ? #"{"integrations":[]}"# : #"{"integrations":[{"provider":"microsoft","enabled":true}]}"#)
                            .utf8)
                case "/api/v1/integrations/connected":
                    return Data(
                        (failAccounts
                            ? #"{"integrations":[]}"#
                            : #"{"integrations":[{"provider":"microsoft","providerAccountId":"a"}]}"#).utf8)
                case "/api/v1/integrations/microsoft/accounts":
                    if failAccounts { throw URLError(.cannotConnectToHost) }
                    return Data(Self.accountsFixture.utf8)
                case "/api/v1/integrations/microsoft/accounts/a":
                    mutationRequests += 1
                    failAccounts = true
                    throw URLError(.cannotConnectToHost)
                default:
                    mutationRequests += 1
                    XCTFail("Blocked account action escaped")
                    throw URLError(.badURL)
                }
            }
            let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
            await model.refresh()
            let account = try XCTUnwrap(model.microsoftAccounts.accounts.first)
            await model.disconnectMicrosoft(account)

            XCTAssertTrue(model.isMicrosoftRevocationPending(account))
            XCTAssertTrue(model.unresolvedMicrosoftDisconnects.contains(account.id))
            XCTAssertTrue(model.availableIntegrations.isEmpty)
            XCTAssertTrue(model.connectedIntegrations.isEmpty)
            XCTAssertEqual(model.microsoftAccounts.accounts.map(\.id), ["a"])
            XCTAssertEqual(model.providerOrder, ["microsoft"])
            XCTAssertNil(model.actionKey)
            let reconnect = await model.beginMicrosoft(capabilities: ["onedrive.read"], accountId: account.id)
            XCTAssertNil(reconnect)
            await model.updateMicrosoft(account, capabilities: ["onedrive.read"])
            await model.setMicrosoftDefault("onedrive", account: account)
            XCTAssertEqual(mutationRequests, 1)

            failAccounts = false
            await model.refresh()
            XCTAssertTrue(model.unresolvedMicrosoftDisconnects.isEmpty)
            XCTAssertFalse(model.isMicrosoftRevocationPending(account))
        }

        @MainActor func testSaveAndReconnectExcludeOutOfOrderMicrosoftWritesAcrossViewModels() async throws {
            try await assertIntegrationMutationExclusion(provider: "microsoft", saveFirst: true)
            try await assertIntegrationMutationExclusion(provider: "microsoft", saveFirst: false)
        }

        @MainActor func testMicrosoftLookupFailureDoesNotHideOtherConnectedProviders() async {
            MicrosoftIntegrationURLProtocol.handler = { request in
                switch request.url!.path {
                case "/api/v1/integrations":
                    return Data(
                        #"{"integrations":[{"provider":"microsoft","enabled":true},{"provider":"spotify","enabled":true}]}"#
                            .utf8)
                case "/api/v1/integrations/connected":
                    return Data(#"{"integrations":[{"provider":"spotify","providerAccountId":"music"}]}"#.utf8)
                case "/api/v1/integrations/microsoft/accounts": throw URLError(.cannotConnectToHost)
                default:
                    XCTFail("Unexpected route")
                    throw URLError(.badURL)
                }
            }
            let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: client()))
            await model.refresh()

            XCTAssertTrue(model.availableIntegrations.contains { $0.provider == "spotify" })
            XCTAssertEqual(model.connectedIntegrations.map(\.provider), ["spotify"])
            XCTAssertTrue(model.providerOrder.contains("spotify"))
            XCTAssertEqual(model.accountStates["microsoft"], .unavailable)
            XCTAssertNil(model.errorMessage, "A single provider failure should not interrupt other settings")
            XCTAssertFalse(model.isLoading)
        }

        private static let accountsFixture =
            #"{"accounts":[{"provider":"microsoft","providerAccountId":"a","providerAccountUsername":"a@example.com","grantedCapabilities":["onedrive.read"],"enabledCapabilities":["onedrive.read"],"reconnectRequired":false,"isDefaultFor":[]}],"defaults":{"onedrive":"a"}}"#

        private func client() -> APIClient {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [MicrosoftIntegrationURLProtocol.self]
            return APIClient(
                session: URLSession(configuration: configuration),
                configuration: APIClientConfiguration(
                    baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: ""))
        }

        private static func body(_ request: URLRequest) -> Data {
            if let data = request.httpBody { return data }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var result = Data()
            var buffer = [UInt8](repeating: 0, count: 512)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                result.append(contentsOf: buffer.prefix(count))
            }
            return result
        }
    }

    private final class MicrosoftIntegrationURLProtocol: URLProtocol, @unchecked Sendable {
        static var handler: ((URLRequest) throws -> Data)?
        static var responseHeaders: [String: String] = [:]
        static var responseStatus = 200
        override class func canInit(with _: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            do {
                let data = try Self.handler!(request)
                client?.urlProtocol(
                    self,
                    didReceive: HTTPURLResponse(
                        url: request.url!, statusCode: Self.responseStatus, httpVersion: nil,
                        headerFields: Self.responseHeaders)!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch { client?.urlProtocol(self, didFailWithError: error) }
        }
        override func stopLoading() { /* The fixture owns no transport to cancel. */ }
    }
#endif

@MainActor
final class IntegrationAccountOperationTests: ConfiguredServerTestCase {
    #if canImport(UIKit)
    func testDeskContactCaptionOmitsRepeatedAddressesAndDatesButKeepsMessageDetails() {
        let contact = DeskEntry(id: "entry", title: "Sam", detail: "S · a@example.test · b@example.test · Friend · 2000-03-02",
                                email: "a@example.test", kind: "contact", alias: "S", otherEmails: ["b@example.test"],
                                importantDate: "2000-03-02", relationship: "Friend")
        XCTAssertEqual(contact.deskCaption, "S · Friend")
        XCTAssertTrue(contact.matchesContact("b@example.test"))
        XCTAssertTrue(contact.matchesContact("2000-03-02"))
        let message = DeskEntry(id: "message", title: "Subject", detail: "From a@example.test", kind: "mail")
        XCTAssertEqual(message.deskCaption, message.detail)
    }

    func testDeskPublishesPrivateSnapshotAndMicrosoftWhileGoogleIsPending() async throws {
        let fixture = IntegrationMutationRaceFixture(provider: "google")
        fixture.holdGoogleRead = true
        IntegrationMutationURLProtocol.fixture = fixture
        defer { IntegrationMutationURLProtocol.fixture = nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IntegrationMutationURLProtocol.self]
        let client = GaiaClient(endpoint: try XCTUnwrap(URL(string: "https://example.invalid/api/v1")),
                                session: URLSession(configuration: configuration)) { _ in "fixture" }
        let model = DeskModel(client: client)
        let refresh = Task { await model.load() }
        for _ in 0..<1000 {
            if fixture.heldGoogle != nil, model.snapshot != nil, !model.accounts.isEmpty { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertNotNil(fixture.heldGoogle)
        XCTAssertNotNil(model.snapshot)
        XCTAssertTrue(model.loading)
        XCTAssertEqual(model.accounts.map(\.provider), [.microsoft])
        fixture.heldGoogle?.respond([:], status: 503)
        await refresh.value
        XCTAssertTrue(model.partial)
        XCTAssertFalse(model.loading)
        XCTAssertEqual(model.accounts.map(\.provider), [.microsoft])
    }

    @MainActor
    func testSlowGoogleAccountsCannotBlockMicrosoft() async throws {
        let fixture = IntegrationMutationRaceFixture(provider: "google")
        fixture.holdGoogleRead = true
        IntegrationMutationURLProtocol.fixture = fixture
        defer { IntegrationMutationURLProtocol.fixture = nil }
        let model = IntegrationsViewModel(integrationService: IntegrationService(apiClient: fixture.client()))
        let refresh = Task { await model.refresh() }
        for _ in 0..<1000 {
            if fixture.heldGoogle != nil && model.accountStates["microsoft"] == .loaded { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertNotNil(fixture.heldGoogle)
        XCTAssertEqual(model.accountStates["microsoft"], .loaded)
        XCTAssertEqual(model.accountStates["google"], .loading)
        fixture.heldGoogle?.respond([:], status: 503)
        await refresh.value
        XCTAssertEqual(model.accountStates["google"], .unavailable)
        XCTAssertEqual(model.accountStates["microsoft"], .loaded)
    }
    #endif

    func testAccountWritesExcludeReplacementOwnersAndReleaseForExplicitRetry() async {
        let operations = IntegrationAccountOperations()
        for provider in ["google", "microsoft"] {
            let key = IntegrationAccountOperations.Key(
                server: "https://example.invalid/api/v1", authorization: UUID(), provider: provider,
                accountId: "account")
            XCTAssertTrue(operations.begin(key))
            XCTAssertTrue(operations.contains(key))
            XCTAssertFalse(operations.begin(key), "A replacement owner must not overlap a pending write")
            operations.end(key)
            XCTAssertFalse(operations.contains(key))
            XCTAssertTrue(operations.begin(key), "A new explicit attempt may proceed after completion")
            operations.end(key)
        }
    }

    func testAccountWriteExclusionSeparatesProvidersAccountsServersAndAuthorization() async {
        let operations = IntegrationAccountOperations()
        let authority = UUID()
        let keys = [
            IntegrationAccountOperations.Key(
                server: "server-one", authorization: authority, provider: "google", accountId: "account"),
            .init(server: "server-one", authorization: authority, provider: "microsoft", accountId: "account"),
            .init(server: "server-one", authorization: authority, provider: "google", accountId: "other"),
            .init(server: "server-two", authorization: authority, provider: "google", accountId: "account"),
            .init(server: "server-one", authorization: UUID(), provider: "google", accountId: "account"),
        ]
        for key in keys { XCTAssertTrue(operations.begin(key)) }
        for key in keys { XCTAssertTrue(operations.contains(key)) }
        operations.end(keys[0])
        XCTAssertFalse(operations.contains(keys[0]))
        for key in keys.dropFirst() {
            XCTAssertTrue(operations.contains(key))
            operations.end(key)
        }
    }
}

#if canImport(UIKit)
    @MainActor
    private func assertIntegrationMutationExclusion(provider: String, saveFirst: Bool) async throws {
        let fixture = IntegrationMutationRaceFixture(provider: provider)
        IntegrationMutationURLProtocol.fixture = fixture
        defer {
            fixture.release()
            IntegrationMutationURLProtocol.fixture = nil
        }
        let original = IntegrationsViewModel(integrationService: IntegrationService(apiClient: fixture.client()))
        await original.refresh()
        let first = Task {
            if saveFirst {
                await fixture.save(original, capabilities: [fixture.readCapability, fixture.sendCapability])
            } else {
                _ = await fixture.reconnect(original, capabilities: [fixture.readCapability])
            }
        }
        for _ in 0..<1000 {
            if fixture.pending != nil { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertNotNil(fixture.pending)
        guard fixture.pending != nil else {
            await first.value
            return
        }
        let replacement = IntegrationsViewModel(integrationService: IntegrationService(apiClient: fixture.client()))
        await replacement.refresh()
        let key = replacement.accountOperationKey(provider: provider, accountId: "a")
        XCTAssertTrue(replacement.accountOperations.contains(key))
        for contender in [original, replacement] {
            if saveFirst {
                let url = await fixture.reconnect(contender, capabilities: [fixture.readCapability])
                XCTAssertNil(url)
            } else {
                await fixture.save(contender, capabilities: [fixture.readCapability, fixture.sendCapability])
            }
            XCTAssertTrue(contender.errorMessage?.contains("in progress") == true)
        }
        // Account lifecycle mutations use the same exclusion, including after view replacement.
        if provider == "google", let account = replacement.googleAccounts.accounts.first {
            await replacement.disconnectGoogle(account)
            XCTAssertTrue(replacement.unresolvedGoogleDisconnects.isEmpty)
        } else if let account = replacement.microsoftAccounts.accounts.first {
            await replacement.disconnectMicrosoft(account)
            XCTAssertTrue(replacement.unresolvedMicrosoftDisconnects.isEmpty)
        }
        XCTAssertEqual(fixture.writes, 1)
        XCTAssertEqual(fixture.consentStarts, 0)
        XCTAssertNil(replacement.actionKey)
        XCTAssertNotNil(original.actionKey)
        fixture.release()
        await first.value
        XCTAssertEqual(fixture.writes, 1, "Blocked changes must never be queued automatically")
        XCTAssertFalse(replacement.accountOperations.contains(key))
        XCTAssertEqual(
            fixture.enabled,
            saveFirst ? [fixture.readCapability, fixture.sendCapability].sorted() : [fixture.readCapability])
        XCTAssertTrue(replacement.accountStatusRequiresRefresh(provider: provider, accountId: "a"))
        await fixture.save(replacement, capabilities: [fixture.readCapability, fixture.sendCapability])
        XCTAssertEqual(fixture.writes, 1, "A replacement cannot save a stale permission snapshot after unlocking")
        fixture.failAccountReads = true
        await replacement.refreshAccountIfNeeded(provider: provider, accountId: "a")
        XCTAssertTrue(replacement.accountStatusRequiresRefresh(provider: provider, accountId: "a"))
        let staleReconnect = await fixture.reconnect(replacement, capabilities: [fixture.readCapability])
        XCTAssertNil(staleReconnect)
        XCTAssertEqual(fixture.writes, 1, "Failed canonical refresh must retain the mutation blocker")
        fixture.failAccountReads = false
        await replacement.refreshAccountIfNeeded(provider: provider, accountId: "a")
        XCTAssertFalse(replacement.accountStatusRequiresRefresh(provider: provider, accountId: "a"))
        // Only a new explicit action may change access after the first operation finishes.
        if saveFirst {
            let url = await fixture.reconnect(replacement, capabilities: [fixture.readCapability])
            XCTAssertNotNil(url)
            XCTAssertEqual(fixture.enabled, [fixture.readCapability])
        } else {
            await fixture.save(replacement, capabilities: [fixture.readCapability, fixture.sendCapability])
            XCTAssertEqual(fixture.enabled, [fixture.readCapability, fixture.sendCapability].sorted())
        }
        XCTAssertEqual(fixture.writes, 2)
        XCTAssertEqual(fixture.consentStarts, 1)
        XCTAssertNil(replacement.actionKey)
    }

    @MainActor
    private final class IntegrationMutationRaceFixture {
        let provider: String
        var readCapability: String { provider == "google" ? "gmail.read" : "outlook.read" }
        var sendCapability: String { provider == "google" ? "gmail.send" : "outlook.send" }
        var enabled: [String]
        var writes = 0
        var consentStarts = 0
        var failAccountReads = false
        var holdGoogleRead = false
        var heldGoogle: IntegrationMutationURLProtocol?
        var pending: (IntegrationMutationURLProtocol, [String])?
        private var holdNextWrite = true

        init(provider: String) {
            self.provider = provider
            enabled = provider == "google" ? ["gmail.read", "gmail.send"] : ["outlook.read", "outlook.send"]
        }

        func client() -> APIClient {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [IntegrationMutationURLProtocol.self]
            return APIClient(
                session: URLSession(configuration: configuration),
                configuration: .init(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: ""))
        }

        func save(_ model: IntegrationsViewModel, capabilities: Set<String>) async {
            if provider == "google", let account = model.googleAccounts.accounts.first {
                await model.updateGoogle(account, capabilities: capabilities)
            } else if let account = model.microsoftAccounts.accounts.first {
                await model.updateMicrosoft(account, capabilities: capabilities)
            } else {
                XCTFail("Missing fixture account")
            }
        }

        func reconnect(_ model: IntegrationsViewModel, capabilities: Set<String>) async -> URL? {
            if provider == "google" { return await model.beginGoogle(capabilities: capabilities, accountId: "a") }
            return await model.beginMicrosoft(capabilities: capabilities, accountId: "a")
        }

        func release() {
            guard let (request, capabilities) = pending else { return }
            pending = nil
            enabled = capabilities
            request.respond(["success": true])
        }

        func handle(_ request: URLRequest, transport: IntegrationMutationURLProtocol) {
            switch request.url!.path {
            case "/api/v1/integrations":
                let providers = holdGoogleRead ? ["google", "microsoft"] : [provider]
                transport.respond(["integrations": providers.map { ["provider": $0, "enabled": true] as [String: Any] }])
            case "/api/v1/integrations/connected":
                transport.respond(["integrations": [["provider": provider, "providerAccountId": "a"]]])
            case "/api/v1/integrations/desk":
                transport.respond(["items": [], "contacts": []])
            case "/api/v1/integrations/google/accounts" where holdGoogleRead:
                heldGoogle = transport
            case "/api/v1/integrations/microsoft/accounts" where holdGoogleRead:
                let mailbox: [String: Any] = [
                    "provider": "microsoft", "providerAccountId": "b", "providerAccountUsername": "b@example.test",
                    "grantedCapabilities": ["outlook.read"], "enabledCapabilities": ["outlook.read"],
                    "reconnectRequired": false, "isDefaultFor": [],
                ]
                transport.respond(["accounts": [mailbox], "defaults": [:]])
            case "/api/v1/integrations/\(provider)/accounts":
                if failAccountReads {
                    transport.respond([:], status: 503)
                    return
                }
                transport.respond([
                    "accounts": [
                        [
                            "provider": provider, "providerAccountId": "a", "providerAccountUsername": "a@example.test",
                            "grantedCapabilities": [readCapability, sendCapability], "enabledCapabilities": enabled,
                            "reconnectRequired": false, "isDefaultFor": [],
                        ]
                    ], "defaults": [:],
                ])
            case "/api/v1/integrations/\(provider)/accounts/a":
                guard request.httpMethod == "PATCH" else {
                    XCTFail("A disconnect overlapped the pending write")
                    transport.respond([:])
                    return
                }
                writes += 1
                do {
                    let data: Data
                    if let body = request.httpBody {
                        data = body
                    } else if let stream = request.httpBodyStream {
                        stream.open()
                        defer { stream.close() }
                        var result = Data()
                        var buffer = [UInt8](repeating: 0, count: 1024)
                        while stream.hasBytesAvailable {
                            let count = stream.read(&buffer, maxLength: buffer.count)
                            guard count > 0 else { break }
                            result.append(contentsOf: buffer.prefix(count))
                        }
                        data = result
                    } else {
                        throw URLError(.cannotParseResponse)
                    }
                    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                    let capabilities = try XCTUnwrap(payload["enabledCapabilities"] as? [String])
                    if holdNextWrite {
                        holdNextWrite = false
                        pending = (transport, capabilities)
                    } else {
                        enabled = capabilities
                        transport.respond(["success": true])
                    }
                } catch {
                    XCTFail("Invalid permission write: \(error)")
                    transport.respond([:])
                }
            case "/api/v1/integrations/\(provider)/oauth/start":
                consentStarts += 1
                transport.respond([
                    "txnId": "known",
                    "url": provider == "google"
                        ? "https://accounts.google.com/authorize" : "https://login.microsoftonline.com/authorize",
                ])
            default:
                XCTFail("Unexpected integration request: \(request.url!.path)")
                transport.respond([:])
            }
        }
    }

    private final class IntegrationMutationURLProtocol: URLProtocol, @unchecked Sendable {
        @MainActor static var fixture: IntegrationMutationRaceFixture?
        override class func canInit(with _: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Task { @MainActor in Self.fixture?.handle(self.request, transport: self) }
        }
        override func stopLoading() { /* The fixture owns no transport to cancel. */ }
        func respond(_ value: [String: Any], status: Int = 200) {
            do {
                let data = try JSONSerialization.data(withJSONObject: value)
                client?.urlProtocol(
                    self,
                    didReceive: HTTPURLResponse(
                        url: request.url!, statusCode: status, httpVersion: nil, headerFields: [:])!,
                    cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch { client?.urlProtocol(self, didFailWithError: error) }
        }
    }
#endif

final class CalendarApprovalScopeTests: ConfiguredServerTestCase {
    func testOrdinaryUpdatesCancelsAndResponsesOmitScopeForBothProviders() throws {
        for provider in ["google", "microsoft"] {
            for operation in ["update", "cancel", "respond"] {
                let frozen = preview(provider: provider, operation: operation)
                let call = RunApprovalGatedToolCall(
                    providerCallId: "call", toolName: "\(provider)_calendar_\(operation)", toolArgumentsHash: "hash",
                    summary: "Review", approvalCategory: nil, displayArguments: nil, requestedPayloadPreview: frozen)
                let review = try XCTUnwrap(call.calendarReview)
                XCTAssertNil(review.error, "\(provider) \(operation)")
                XCTAssertTrue(review.text.contains("single appointment before this change"))
                XCTAssertEqual(try XCTUnwrap(call.argumentsForReview).value, frozen)
            }
        }
    }

    func testOrdinaryProviderScopeOptionsAndEmptyInstanceID() throws {
        for provider in ["google", "microsoft"] {
            for before in [JSONValue.object([:]), .object(["recurringEventId": .string("")])] {
                for scope: JSONValue? in [
                    nil, .string("series"), .string("occurrence"), .null, .string("future"), .string(""), .number(1),
                ] {
                    let review = try XCTUnwrap(
                        CalendarApprovalReview.make(
                            toolName: "\(provider)_calendar_update",
                            preview: preview(provider: provider, before: before, scope: scope)))
                    let allowed = scope == nil || (provider == "google" && scope == .string("series"))
                    XCTAssertEqual(review.error == nil, allowed, "\(provider) \(String(describing: scope))")
                }
            }
        }
    }

    func testInstancesRequireOccurrenceAndSeriesRequireSeriesIncludingEmptyRecurrence() throws {
        let originals: [(JSONValue, String)] = [
            (.object(["recurringEventId": .string("series-parent")]), "occurrence"),
            (.object(["recurringEventId": .string(" ")]), "occurrence"),
            (.object(["recurrence": .array([])]), "series"),
            (.object(["recurrence": .array([.string("RRULE:FREQ=DAILY")])]), "series"),
            (.object(["recurringEventId": .string(""), "recurrence": .array([])]), "series"),
        ]
        for provider in ["google", "microsoft"] {
            for (before, expected) in originals {
                for scope: JSONValue? in [nil, .string("occurrence"), .string("series")] {
                    let review = try XCTUnwrap(
                        CalendarApprovalReview.make(
                            toolName: "\(provider)_calendar_update",
                            preview: preview(provider: provider, before: before, scope: scope)))
                    XCTAssertEqual(
                        review.error == nil, scope == .string(expected),
                        "\(provider) \(before) \(String(describing: scope))")
                }
            }
        }
    }

    func testMissingMalformedAndConflictingOriginalsNeverBecomeOrdinaryEvents() throws {
        var originals: [JSONValue?] = [
            nil, .null, .array([]), .string("event"), .number(1), .bool(false),
            .object(["recurringEventId": .string("series-parent"), "recurrence": .array([])]),
        ]
        for marker in ["recurringEventId", "recurrence"] {
            let malformed: [JSONValue] =
                marker == "recurrence"
                ? [.null, .string("RRULE:FREQ=DAILY"), .number(1), .bool(false), .object([:])]
                : [.null, .array([]), .number(1), .bool(false), .object([:])]
            originals += malformed.map { .object([marker: $0]) }
        }
        for provider in ["google", "microsoft"] {
            for before in originals {
                for scope: JSONValue? in [nil, .string("occurrence"), .string("series")] {
                    XCTAssertNotNil(
                        CalendarApprovalReview.make(
                            toolName: "\(provider)_calendar_update",
                            preview: preview(provider: provider, before: before, scope: scope))?.error,
                        "\(provider) \(String(describing: before))")
                }
            }
        }
    }

    func testOccurrenceCannotChangeRecurrenceEvenWhenTheFieldIsNull() {
        for provider in ["google", "microsoft"] {
            for recurrence in [JSONValue.array([.string("RRULE:FREQ=DAILY")]), .array([]), .null] {
                let frozen = preview(
                    provider: provider, before: .object(["recurringEventId": .string("series-parent")]),
                    scope: .string("occurrence"), changes: ["recurrence": recurrence])
                XCTAssertNotNil(
                    CalendarApprovalReview.make(toolName: "\(provider)_calendar_update", preview: frozen)?.error)
            }
        }
    }

    func testConvertingOrdinaryEventToSeriesUsesBeforeRatherThanChangedRecurrence() throws {
        for provider in ["google", "microsoft"] {
            let frozen = preview(
                provider: provider, changes: ["recurrence": .array([.string("RRULE:FREQ=DAILY;COUNT=2")])])
            let review = try XCTUnwrap(
                CalendarApprovalReview.make(toolName: "\(provider)_calendar_update", preview: frozen))
            XCTAssertNil(review.error)
            XCTAssertTrue(review.text.contains("single appointment before this change"))
            XCTAssertTrue(review.text.contains("RRULE:FREQ=DAILY;COUNT=2"))
        }
    }

    func testCreationAlwaysOmitsTargetScopeIncludingRecurringCreation() {
        for provider in ["google", "microsoft"] {
            for scope: JSONValue? in [nil, .string("occurrence"), .string("series"), .null, .string("future")] {
                let frozen = preview(
                    provider: provider, operation: "create", before: nil, scope: scope,
                    changes: ["recurrence": .array([.string("RRULE:FREQ=DAILY")])])
                let review = CalendarApprovalReview.make(toolName: "\(provider)_calendar_create", preview: frozen)
                XCTAssertEqual(review?.error == nil, scope == nil)
                XCTAssertTrue(review?.text.contains("new series") == true)
            }
        }
    }

    private func preview(
        provider: String, operation: String = "update", before: JSONValue? = .object([:]), scope: JSONValue? = nil,
        changes: [String: JSONValue] = [:]
    ) -> JSONValue {
        var value = CalendarPreviewFixture.make(provider: provider, operation: operation)
        value["changes"] = .object(value["changes"]!.objectValue!.merging(changes) { _, changed in changed })
        if let fields = before?.objectValue {
            value["before"] = .object(CalendarPreviewFixture.before.merging(fields) { _, changed in changed })
        } else {
            value["before"] = before
        }
        value["occurrenceScope"] = scope
        return .object(value)
    }
}

@MainActor
final class IntegrationAccountFormTests: XCTestCase {
    func testCalendarDraftSurvivesAnUnchangedCanonicalRefresh() {
        let form = IntegrationAccountForm()
        form.synchronizeCalendar(saved: "original")
        form.selectedCalendar = "unsaved-choice"

        form.synchronizeCalendar(saved: "original")

        XCTAssertEqual(form.selectedCalendar, "unsaved-choice")
    }

    func testCalendarOptionsPreserveExistingDraftAndDropRemovedDraft() {
        let form = IntegrationAccountForm()
        form.synchronizeCalendar(saved: "primary")
        form.selectedCalendar = "team"
        let team = IntegrationCalendar(id: "team", name: "Renamed", timeZone: nil, primary: false, canWrite: true)
        form.updateCalendars([team])
        XCTAssertEqual(form.selectedCalendar, "team")
        form.updateCalendars([])
        XCTAssertEqual(form.selectedCalendar, "primary")
    }

    func testChangedSavedCalendarDiscardsOldDraftPermanently() {
        let form = IntegrationAccountForm()
        form.synchronizeCalendar(saved: "original")
        form.selectedCalendar = "unsaved-choice"

        form.synchronizeCalendar(saved: "changed-elsewhere")
        XCTAssertEqual(form.selectedCalendar, "changed-elsewhere")
        form.synchronizeCalendar(saved: "original")
        XCTAssertEqual(form.selectedCalendar, "original")
        form.synchronizeCalendar(saved: nil)
        XCTAssertEqual(form.selectedCalendar, "")
    }

    func testPermissionDraftSurvivesAnUnchangedCanonicalRefresh() {
        let form = IntegrationAccountForm()
        let saved = ["gmail.read", "gmail.send"]
        form.select(["gmail.read"], saved: saved)

        form.synchronize(saved: Array(saved.reversed()))

        XCTAssertEqual(form.selection(for: saved), ["gmail.read"])
    }

    func testChangedSavedPermissionsDiscardOldDraftPermanently() {
        let form = IntegrationAccountForm()
        form.select(["gmail.read"], saved: ["gmail.read", "gmail.send"])

        form.synchronize(saved: ["drive.read"])
        XCTAssertEqual(form.selection(for: ["drive.read"]), ["drive.read"])
        form.synchronize(saved: ["gmail.read", "gmail.send"])
        XCTAssertEqual(form.selection(for: ["gmail.read", "gmail.send"]), ["gmail.read", "gmail.send"])
    }

    func testNewCanonicalBaselineDoesNotExposeStalePermissionSelection() {
        let form = IntegrationAccountForm()
        form.select(["calendar.write"], saved: ["calendar.read", "calendar.write"])

        XCTAssertEqual(form.selection(for: ["calendar.read"]), ["calendar.read"])
        form.select([], saved: ["calendar.read"])
        XCTAssertEqual(form.selection(for: ["calendar.read"]), [])
    }
}

final class DeskEditorReviewTests: XCTestCase {
    private let google = DeskAccount(provider: .google, accountId: "one", label: "Team",
                                     grants: ["contacts.read", "contacts.write", "gmail.read", "gmail.drafts"])
    private let outlook = DeskAccount(provider: .microsoft, accountId: "two", label: "Team",
                                      grants: ["contacts.write", "outlook.drafts"])

    func testRemovingContactOrSwitchingProviderCannotCreateAnUnlinkedCopy() {
        var contact = DeskInput(kind: .contact, provider: .google, title: "Alex")
        contact.providerAccountId = google.accountId
        contact.resourceId = "person"
        contact.version = "v1"
        contact.email = "alex@example.test"
        contact.phone = "555-0123"
        XCTAssertTrue(contact.canPrepare)

        var detached = contact
        detached.removeDeskSource()
        XCTAssertFalse(detached.canPrepare)
        XCTAssertNil(detached.email)
        XCTAssertNil(detached.phone)
        contact.changeDeskAccount(to: outlook)
        XCTAssertEqual(contact.providerAccountId, outlook.accountId)
        XCTAssertNil(contact.resourceId)
        XCTAssertNil(contact.version)
        XCTAssertEqual(contact.title, "")
        XCTAssertNil(contact.email)
        XCTAssertNil(contact.phone)
        XCTAssertFalse(contact.canPrepare)
    }

    func testReenteringARecipientAfterRemovingAThreadRestoresOnlyThisRevisionsContact() throws {
        let person = DeskEntry(id: "person", title: "Sam", detail: "", email: "Sam@example.test", version: "v1")
        let proof = try XCTUnwrap(DeskRecipientSource(contact: person, provider: .google, accountID: "contacts"))
        var original = DeskInput(kind: .draft, provider: .google, title: "Plan")
        original.id = UUID().uuidString
        original.revision = 3
        original.providerAccountId = google.accountId
        original.resourceId = "message"
        original.version = "v2"
        original.addRecipient(proof)

        var edit = original
        edit.removeDeskSource()
        XCTAssertNil(edit.restoringRevisionContacts(from: original).recipientSources)
        edit.cc = ["Sam@EXAMPLE.TEST"]
        let restored = edit.restoringRevisionContacts(from: original)
        XCTAssertEqual(restored.cc, [proof.email])
        XCTAssertNil(restored.to)
        XCTAssertEqual(restored.recipientSources, [proof])

        var reselected = edit
        let updated = try XCTUnwrap(DeskRecipientSource(contact: person, provider: .google, accountID: "other"))
        reselected.addRecipient(updated)
        XCTAssertEqual(reselected.restoringRevisionContacts(from: original).recipientSources, [updated])
        edit.revision = 4
        XCTAssertNil(edit.restoringRevisionContacts(from: original).recipientSources)
        edit.revision = original.revision
        edit.changeDeskAccount(to: outlook)
        XCTAssertNil(edit.restoringRevisionContacts(from: original).recipientSources)
    }

    func testChangingMailboxClearsThreadAndRecipientsButKeepsDraftBodyAndAttachment() {
        var reply = DeskInput(kind: .draft, provider: .google, title: "Thread subject")
        reply.providerAccountId = google.accountId
        reply.resourceId = "mail"
        reply.version = "v1"
        reply.body = "Written here"
        reply.attachmentId = UUID().uuidString
        reply.to = ["alex@example.test"]
        reply.cc = ["cc@example.test"]
        reply.bcc = ["hidden@example.test"]
        XCTAssertTrue(reply.canPrepare)
        let original = reply
        reply.changeDeskAccount(to: google)
        XCTAssertEqual(reply, original)
        reply.changeDeskAccount(to: outlook)
        XCTAssertNil(reply.to)
        XCTAssertNil(reply.cc)
        XCTAssertNil(reply.bcc)
        XCTAssertNil(reply.resourceId)
        XCTAssertNil(reply.version)
        XCTAssertEqual(reply.title, "")
        XCTAssertEqual(reply.attachmentId, original.attachmentId)
        XCTAssertEqual(reply.body, original.body)
        XCTAssertFalse(reply.canPrepare)
    }

    func testChangingDriveClearsOnlyAccountBoundFileSelections() {
        var compare = DeskInput(kind: .compare, provider: .google, title: "Compare")
        compare.providerAccountId = google.accountId
        compare.ids = ["original", "revised"]
        XCTAssertTrue(compare.canPrepare)
        compare.changeDeskAccount(to: nil)
        XCTAssertNil(compare.ids)
        XCTAssertFalse(compare.canPrepare)

        var document = DeskInput(kind: .document, provider: .google, title: "Notes")
        document.providerAccountId = google.accountId
        document.body = "Private notes"
        document.format = .googleDoc
        document.destinationId = "work"
        document.changeDeskAccount(to: nil)
        XCTAssertNil(document.destinationId)
        XCTAssertEqual(document.format, .text)
        XCTAssertEqual(document.title, "Notes")
        XCTAssertEqual(document.body, "Private notes")
    }

    func testLookupRejectsPreviousSearchAndRevokedReadGrant() {
        let token = DeskLookupRequest(source: .contacts, account: google, query: "Alex")
        let repeated = DeskLookupRequest(source: .contacts, account: google, query: "Alex")
        XCTAssertNotEqual(token, repeated)
        XCTAssertTrue(token.matches(source: .contacts, account: google, query: "Alex"))
        XCTAssertFalse(token.matches(source: .contacts, account: google, query: "Sam"))
        XCTAssertFalse(token.matches(source: .contacts, account: outlook, query: "Alex"))
        XCTAssertFalse(token.matches(source: .mail, account: google, query: "Alex"))
        XCTAssertFalse(token.matches(source: .contacts, account: nil, query: "Alex"))
        let noRead = DeskAccount(provider: google.provider, accountId: google.accountId, label: google.label,
                                 grants: ["contacts.write"])
        XCTAssertFalse(token.matches(source: .contacts, account: noRead, query: "Alex"))
        let noAccess = DeskLookupRequest(source: .contacts, account: noRead, query: "Alex")
        XCTAssertFalse(noAccess.matches(source: .contacts, account: noRead, query: "Alex"))
    }
}
