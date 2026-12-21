import Foundation

extension RunApprovalGatedToolCall {
    public var isMailTracking: Bool {
        ["schedule_mail_briefing", "track_mail_reply", "cancel_mail_tracking"].contains(toolName)
    }

    /// Only the frozen preview can authorize a change. A partial or conflicting display is unsafe.
    public var mailTrackingReview: MailTrackingReview? {
        guard isMailTracking, approvalCategory == nil || approvalCategory == "automation",
              let preview = requestedPayloadPreview, let input = preview.objectValue else { return nil }
        if let displayArguments {
            guard displayArguments.redactions.isEmpty, displayArguments.collapsed.isEmpty,
                  displayArguments.value == preview else { return nil }
        }
        return MailTrackingReview(tool: toolName, input: input)
    }
}

/// Validated, read-only details shared by the chat and live voice approval surfaces.
public enum MailTrackingReview: Equatable, Sendable {
    public struct Mailbox: Equatable, Sendable {
        public let provider: DeskProvider
        public let accountID: String
        public let zone: TimeZone
        public let zoneName: String
    }

    public enum Schedule: String, Hashable, Sendable {
        case briefing, followUp
    }

    case briefing(mailbox: Mailbox, time: String, weekdaysOnly: Bool, lookbackHours: Int)
    case followUp(mailbox: Mailbox, email: String, deadline: Date, utc: String, messageID: String, version: String)
    case cancel(schedule: Schedule, id: String)

    fileprivate init?(tool: String, input: [String: JSONValue]) {
        if tool == "cancel_mail_tracking" {
            guard input.count == 2, let type = input["type"]?.stringValue, let schedule = Schedule(rawValue: type),
                  let id = Self.text(input["id"]), id.utf8.count == 36, UUID(uuidString: id) != nil else { return nil }
            self = .cancel(schedule: schedule, id: id)
            return
        }

        guard let service = input["provider"]?.stringValue, let provider = DeskProvider(rawValue: service),
              provider == .google || provider == .microsoft, let account = Self.text(input["providerAccountId"]),
              let name = Self.text(input["timeZone"], max: 80),
              let zone = InsightTimeZone.resolve(name) else { return nil }
        let mailbox = Mailbox(provider: provider, accountID: account, zone: zone, zoneName: name)

        switch tool {
        case "schedule_mail_briefing":
            guard input.count == 6, let time = Self.text(input["localTime"], max: 5),
                  time.range(of: #"^([01][0-9]|2[0-3]):[0-5][0-9]$"#, options: .regularExpression) != nil,
                  let weekdays = input["weekdaysOnly"]?.boolValue,
                  case .number(let hours) = input["lookbackHours"], hours == 12 || hours == 24 else { return nil }
            self = .briefing(mailbox: mailbox, time: time, weekdaysOnly: weekdays, lookbackHours: Int(hours))
        case "track_mail_reply":
            guard input.count == 7, let id = Self.text(input["messageId"], max: 512), id != ".", id != "..",
                  id.range(of: #"^[a-zA-Z0-9_=+@.~!-]+$"#, options: .regularExpression) != nil,
                  let version = Self.text(input["version"], max: 1024),
                  let email = Self.text(input["expectedEmail"], max: 254),
                  email.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil,
                  let utc = Self.text(input["dueAt"]), let deadline = Self.deadline(utc) else { return nil }
            self = .followUp(mailbox: mailbox, email: email, deadline: deadline, utc: utc, messageID: id, version: version)
        default:
            return nil
        }
    }

    private static func text(_ value: JSONValue?, max: Int = 200) -> String? {
        guard let value = value?.stringValue, value.utf16.count <= max,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !["[REDACTED]", "[COLLAPSED]"].contains(value.uppercased()),
              value.range(of: #"[\p{Cc}\p{Cf}]"#, options: .regularExpression) == nil else { return nil }
        return value
    }

    private static func deadline(_ value: String) -> Date? {
        // The contract accepts UTC minute precision and optional fractional seconds.
        let pattern = #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9](\.[0-9]+)?)?Z$"#
        guard value.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let instant = value.count == 17 ? String(value.prefix(16)) + ":00" : String(value.prefix(19))
        guard let date = formatter.date(from: instant), formatter.string(from: date) == instant else { return nil }
        if let dot = value.firstIndex(of: "."), let fraction = Double(value[dot...].dropLast()) {
            return date.addingTimeInterval(fraction)
        }
        return date
    }
}
