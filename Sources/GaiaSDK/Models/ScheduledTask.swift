import Foundation

public struct ScheduledTask: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let status: String
    public let executionMode: String
    public let schedule: ScheduledTaskSchedule
    public let nextTriggerAt: String
    public let conversationRoutingPolicy: String
    public let originConversationId: String?
    public let targetConversationId: String?
    public let payload: [String: JSONValue]
    public let lastErrorMessage: String?

    public var text: String {
        (payload["content"]?.arrayValue ?? [])
            .compactMap { $0.objectValue?["text"]?.stringValue }
            .joined(separator: "\n\n")
    }

    public var supportsTextEditing: Bool {
        guard let items = payload["content"]?.arrayValue else { return false }
        return items.allSatisfy { item in
            guard let object = item.objectValue, object["text"]?.stringValue != nil,
                object["type"] == nil || object["type"] == .string("text")
            else { return false }
            return object.keys.allSatisfy { $0 == "text" || $0 == "type" }
        }
    }

    public var model: String { payload["model"]?.stringValue ?? "" }
    public var conversationId: String? {
        switch conversationRoutingPolicy {
        case "reply_to_origin": return originConversationId
        case "dedicated_conversation": return targetConversationId
        default: return nil
        }
    }
    public var editable: Bool { ["active", "paused", "failed"].contains(status) }

    public init(
        id: String,
        status: String,
        executionMode: String,
        schedule: ScheduledTaskSchedule,
        nextTriggerAt: String,
        conversationRoutingPolicy: String,
        originConversationId: String?,
        targetConversationId: String?,
        payload: [String: JSONValue],
        lastErrorMessage: String?
    ) {
        self.id = id
        self.status = status
        self.executionMode = executionMode
        self.schedule = schedule
        self.nextTriggerAt = nextTriggerAt
        self.conversationRoutingPolicy = conversationRoutingPolicy
        self.originConversationId = originConversationId
        self.targetConversationId = targetConversationId
        self.payload = payload
        self.lastErrorMessage = lastErrorMessage
    }
}

public struct ScheduledTaskSchedule: Codable, Equatable, Sendable {
    public let timezone: String
    public let dueAt: String?
    public let recurrenceRule: String?

    /// Only interpret the exact forms emitted by the native editor. Other cron expressions stay editable verbatim.
    public var preset: (rule: ScheduledTaskRepeat, time: Date)? {
        guard let recurrenceRule, let zone = TimeZone(identifier: timezone) else { return nil }
        let fields = recurrenceRule.components(separatedBy: " ")
        guard fields.count == 6, fields[0] == "0",
            let minute = Int(fields[1]), String(minute) == fields[1], (0..<60).contains(minute),
            let hour = Int(fields[2]), String(hour) == fields[2], (0..<24).contains(hour),
            fields[3] == "*", fields[4] == "*"
        else { return nil }
        var components = DateComponents(hour: hour, minute: minute)
        let rule: ScheduledTaskRepeat
        switch fields[5] {
        case "*": rule = .daily
        case "1-5": rule = .weekdays
        default:
            guard let weekday = Int(fields[5]), String(weekday) == fields[5], (0...6).contains(weekday) else {
                return nil
            }
            components.weekday = weekday + 1
            rule = .weekly
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let time = calendar.nextDate(after: Date(), matching: components, matchingPolicy: .strict) else {
            return nil
        }
        return (rule, time)
    }

    fileprivate func matches(_ edited: [String: JSONValue]) -> Bool {
        guard timezone == edited["timezone"]?.stringValue,
            recurrenceRule == edited["recurrenceRule"]?.stringValue
        else { return false }
        if let dueAt, let editedDue = edited["dueAt"]?.stringValue,
            let savedDate = ScheduledTaskFormatting.date(dueAt),
            let editedDate = ScheduledTaskFormatting.date(editedDue)
        {
            return savedDate == editedDate
        }
        return dueAt == edited["dueAt"]?.stringValue
    }

    public var displayFrequency: String {
        guard let recurrenceRule else { return "One time" }
        return preset?.rule.rawValue ?? recurrenceRule
    }

    public init(timezone: String, dueAt: String?, recurrenceRule: String?) {
        self.timezone = timezone
        self.dueAt = dueAt
        self.recurrenceRule = recurrenceRule
    }
}

public struct ScheduledTaskExecution: Codable, Identifiable, Sendable {
    public let id: String
    public let status: String
    public let runId: String?
    public let startedAt: String
    public let errorMessage: String?
    public let skipReason: String?

    public var pendingRunId: String? {
        status == "awaiting_run" ? runId : nil
    }

    public init(
        id: String,
        status: String,
        runId: String?,
        startedAt: String,
        errorMessage: String?,
        skipReason: String?
    ) {
        self.id = id
        self.status = status
        self.runId = runId
        self.startedAt = startedAt
        self.errorMessage = errorMessage
        self.skipReason = skipReason
    }
}

public enum ScheduledTaskRepeat: String, CaseIterable, Identifiable, Sendable {
    case once = "Once"
    case daily = "Every day"
    case weekdays = "Weekdays"
    case weekly = "Every week"
    case custom = "Custom cron"

    public var id: String { rawValue }
}

public struct ScheduledTaskDraft: Sendable {
    public var text = ""
    public var ai = false
    public var model = ""
    public var date = Date().addingTimeInterval(3600)
    public var timezone = TimeZone.current.identifier
    public var repeatRule = ScheduledTaskRepeat.once
    public var cron = ""
    public var existingConversation = false
    public var conversationId = ""

    public init(task: ScheduledTask? = nil) {
        guard let task else { return }
        text = task.text
        ai = task.executionMode == "run"
        model = task.model
        timezone = task.schedule.timezone
        date = task.schedule.dueAt.flatMap(ScheduledTaskFormatting.date) ?? date
        repeatRule = task.schedule.recurrenceRule == nil ? .once : .custom
        if let preset = task.schedule.preset {
            repeatRule = preset.rule
            date = preset.time
        }
        cron = task.schedule.recurrenceRule ?? ""
        existingConversation = task.conversationRoutingPolicy == "reply_to_origin"
        conversationId = task.originConversationId ?? ""
    }

    public func schedule() throws -> [String: JSONValue] {
        guard let zone = TimeZone(identifier: timezone) else {
            throw ScheduledTaskFailure.validation("Choose a valid timezone, such as America/New_York.")
        }
        var value: [String: JSONValue] = ["timezone": .string(timezone)]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone

        if repeatRule == .once {
            // An absolute date preserves the selected occurrence during a repeated DST hour.
            value["dueAt"] = .string(ScheduledTaskFormatting.timestamp(date))
        } else {
            let prefix = "0 \(calendar.component(.minute, from: date)) \(calendar.component(.hour, from: date)) * *"
            switch repeatRule {
            case .daily: value["recurrenceRule"] = .string("\(prefix) *")
            case .weekdays: value["recurrenceRule"] = .string("\(prefix) 1-5")
            case .weekly: value["recurrenceRule"] = .string("\(prefix) \(calendar.component(.weekday, from: date) - 1)")
            case .custom:
                guard !cron.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ScheduledTaskFailure.validation("Enter a cron expression.")
                }
                value["recurrenceRule"] = .string(cron.trimmingCharacters(in: .whitespacesAndNewlines))
            case .once: break
            }
        }
        return value
    }

    public func createBody() throws -> [String: JSONValue] {
        try validateText()
        guard !existingConversation || !conversationId.isEmpty else {
            throw ScheduledTaskFailure.validation("Choose an existing conversation.")
        }
        var payload: [String: JSONValue] = ["kind": .string(ai ? "run" : "message"), "content": content]
        if ai && !model.isEmpty { payload["model"] = .string(model) }
        var body: [String: JSONValue] = [
            "executionMode": .string(ai ? "run" : "message"),
            "conversationRoutingPolicy": .string(existingConversation ? "reply_to_origin" : "dedicated_conversation"),
            "deliveryChannels": .array([.string("conversation")]),
            "schedule": .object(try schedule()),
            "payload": .object(payload),
        ]
        if existingConversation { body["conversationId"] = .string(conversationId) }
        return body
    }

    public func updateBody(original: ScheduledTask, latest: ScheduledTask) throws -> [String: JSONValue] {
        guard latest.editable else { throw ScheduledTaskFailure.validation("This task is no longer editable.") }
        let before = ScheduledTaskDraft(task: original)
        let editedSchedule = try schedule()
        var body: [String: JSONValue] = [:]

        if editedSchedule != (try before.schedule()), !latest.schedule.matches(editedSchedule) {
            guard original.schedule == latest.schedule else { throw ScheduledTaskFailure.conflict("schedule") }
            body["schedule"] = .object(editedSchedule)
        }
        let editedText = text == original.text ? original.text : trimmedText
        try checkConflict("text", before: original.text, current: latest.text, edited: editedText)
        try checkConflict("model", before: original.model, current: latest.model, edited: model)

        let updateText = editedText != original.text && editedText != latest.text
        let updateModel = model != original.model && model != latest.model
        if updateText || updateModel {
            guard latest.supportsTextEditing else {
                throw ScheduledTaskFailure.validation(
                    "This task contains content the editor can’t change. Reopen it to edit its schedule.")
            }
            if updateText { try validateText() }
            var payload = latest.payload
            if updateText { payload["content"] = content }
            if updateModel { payload["model"] = model.isEmpty ? nil : .string(model) }
            body["payload"] = .object(payload)
        }
        return body
    }

    private var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var content: JSONValue {
        .array([
            .object(["type": .string("text"), "text": .string(trimmedText)])
        ])
    }

    private func validateText() throws {
        if trimmedText.isEmpty {
            throw ScheduledTaskFailure.validation("Enter a reminder or instructions.")
        }
    }

    private func checkConflict(_ field: String, before: String, current: String, edited: String) throws {
        if edited != before && current != before && current != edited { throw ScheduledTaskFailure.conflict(field) }
    }
}

public enum ScheduledTaskFailure: LocalizedError {
    case validation(String)
    case conflict(String)

    public var errorDescription: String? {
        switch self {
        case .validation(let message): return message
        case .conflict(let field): return "The task's \(field) changed elsewhere. Close and reopen Edit to review it."
        }
    }
}

public enum ScheduledTaskFormatting: Sendable {
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let wholeSeconds = ISO8601DateFormatter()

    public static func timestamp(_ date: Date) -> String {
        fractional.string(from: date)
    }

    public static func date(_ value: String) -> Date? {
        fractional.date(from: value) ?? wholeSeconds.date(from: value)
    }

    public static func time(_ value: String, timezone: String) -> String {
        guard let date = date(value) else { return value }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.timeZone = TimeZone(identifier: timezone)
        return formatter.string(from: date)
    }
}
