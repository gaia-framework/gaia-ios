import Foundation

public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()

        switch self {
        case .string(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }
}

extension JSONValue {
    public var stringValue: String? {
        if case .string(let value) = self {
            return value
        }

        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self {
            return value
        }

        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self {
            return value
        }

        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self {
            return value
        }

        return nil
    }
}

public enum RunStatus: String, Codable, Sendable {
    case queued
    case running
    case completed
    case failed
    case cancelled
}

public enum RunApprovalStatus: String, Codable, Sendable {
    case pending
    case approved
    case rejected
    case expired
}

public enum RunToolCallExecutionStatus: String, Codable, Sendable {
    case succeeded
    case failed
    case skipped
}

public enum RunStreamFinalStatus: String, Sendable {
    case completed
    case cancelled
    case failed
    case waitingForApproval
    case paused
}

public struct RunApprovalGatedToolCall: Codable, Equatable, Sendable, Identifiable {
    public var id: String { providerCallId }

    public let providerCallId: String
    public let toolName: String
    public let toolArgumentsHash: String?
    public let summary: String
    public let approvalCategory: String?
    public let displayArguments: RunApprovalDisplayArguments?
    public let requestedPayloadPreview: JSONValue?

    public var calendarReview: CalendarApprovalReview? {
        CalendarApprovalReview.make(toolName: toolName, preview: requestedPayloadPreview)
    }

    public var mailPreviewError: String? {
        MailApprovalPreview.error(toolName: toolName, preview: requestedPayloadPreview)
    }

    public var isMCPInvocation: Bool { toolName == "user_mcp_call_tool" || toolName.hasPrefix("personal_mcp_call_") }

    public var approvalPreviewError: String? {
        if ["prepare_desk_item", "prepare_desk_mail", "prepare_desk_action", "find_desk_items", "list_mail_tracking"].contains(toolName)
            || approvalCategory == "desk" {
            return "Open Desk to review the current details. A general tool approval can’t authorize this action."
        }
        if isMailTracking && mailTrackingReview == nil {
            return "The exact mail settings are missing or invalid. Reject this request and ask GAIA to prepare it again."
        }
        if toolName == "user_mcp_call_tool" {
            guard let preview = argumentsForReview, preview.redactions.isEmpty,
                  let fields = preview.value.objectValue,
                  fields["id"]?.stringValue?.isEmpty == false, fields["name"]?.stringValue?.isEmpty == false,
                  fields["arguments"]?.objectValue != nil else {
                return "The server didn’t provide the connection, tool name, and full arguments for this request."
            }
        }
        return calendarReview?.error ?? mailPreviewError
    }

    public var requiresFullIntegrationPreview: Bool {
        isMailTracking || [
            "gmail_send", "outlook_send", "google_calendar_create", "google_calendar_update", "google_calendar_cancel",
            "google_calendar_respond", "microsoft_calendar_create", "microsoft_calendar_update",
            "microsoft_calendar_cancel", "microsoft_calendar_respond",
        ].contains(toolName)
    }

    public var argumentsForReview: RunApprovalDisplayArguments? {
        if requiresFullIntegrationPreview {
            if let frozen = requestedPayloadPreview, frozen != .null {
                return RunApprovalDisplayArguments(value: frozen, redactions: [], collapsed: [])
            }
            return nil
        }
        if let displayArguments { return displayArguments }
        if let requestedPayloadPreview {
            return RunApprovalDisplayArguments(value: requestedPayloadPreview, redactions: [], collapsed: [])
        }
        return nil
    }

    public init(
        providerCallId: String,
        toolName: String,
        toolArgumentsHash: String?,
        summary: String,
        approvalCategory: String?,
        displayArguments: RunApprovalDisplayArguments?,
        requestedPayloadPreview: JSONValue?
    ) {
        self.providerCallId = providerCallId
        self.toolName = toolName
        self.toolArgumentsHash = toolArgumentsHash
        self.summary = summary
        self.approvalCategory = approvalCategory
        self.displayArguments = displayArguments
        self.requestedPayloadPreview = requestedPayloadPreview
    }
}

public struct RunApprovalDisplayArguments: Codable, Equatable, Sendable {
    public let value: JSONValue
    public let redactions: [RunApprovalArgumentRedaction]
    public let collapsed: [RunApprovalCollapsedArgumentField]

    public init(
        value: JSONValue,
        redactions: [RunApprovalArgumentRedaction],
        collapsed: [RunApprovalCollapsedArgumentField]
    ) {
        self.value = value
        self.redactions = redactions
        self.collapsed = collapsed
    }
}

public struct RunApprovalArgumentRedaction: Codable, Equatable, Sendable {
    public let path: String
    public let reason: String

    public init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }
}

public struct RunApprovalCollapsedArgumentField: Codable, Equatable, Sendable {
    public let path: String
    public let label: String?
    public let reason: String

    public init(path: String, label: String?, reason: String) {
        self.path = path
        self.label = label
        self.reason = reason
    }
}

public enum MailApprovalPreview: Sendable {
    public static func error(toolName: String, preview: JSONValue?) -> String? {
        guard ["gmail_send", "outlook_send"].contains(toolName) else { return nil }
        guard let value = preview?.objectValue, completeSender(value), isSHA256(value["digest"]),
            value["subject"]?.stringValue != nil, value["body"]?.stringValue != nil,
            addresses(value["to"], required: true), addresses(value["cc"]), addresses(value["bcc"]),
            let attachments = value["attachments"]?.arrayValue, attachments.allSatisfy(completeAttachment)
        else {
            return
                "The complete frozen email preview is missing or invalid. Reject this request and ask for a new preview before sending."
        }
        return nil
    }

    private static func completeSender(_ value: [String: JSONValue]) -> Bool {
        guard text(value["providerAccountId"]), let sender = value["senderAccount"]?.objectValue else { return false }
        return text(sender["email"]) && sender["providerAccountId"] == value["providerAccountId"]
    }

    private static func addresses(_ value: JSONValue?, required: Bool = false) -> Bool {
        guard let addresses = value?.arrayValue else { return false }
        return (!required || !addresses.isEmpty) && addresses.allSatisfy { text($0) }
    }

    private static func completeAttachment(_ value: JSONValue) -> Bool {
        guard let attachment = value.objectValue, case .number(let size) = attachment["size"],
            size.isFinite, size >= 0, size.rounded(.towardZero) == size
        else { return false }
        return ["downloadId", "name", "mimeType"].allSatisfy { text(attachment[$0]) }
            && isSHA256(attachment["sha256"])
    }

    private static func isSHA256(_ value: JSONValue?) -> Bool {
        guard let bytes = value?.stringValue?.utf8, bytes.count == 64 else { return false }
        return bytes.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func text(_ value: JSONValue?) -> Bool {
        value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
}

/// Validates the frozen review contract before either chat or voice can approve it.
public enum CalendarApprovalPreview: Sendable {
    public static func isComplete(_ value: [String: JSONValue]?, provider: String, operation: String) -> Bool {
        guard let value, value["provider"] == .string(provider), value["operation"] == .string(operation),
            ["providerAccountId", "accountEmail", "calendarId", "calendarName"].allSatisfy({ text(value[$0]) }),
            let digest = value["digest"]?.stringValue, digest.utf8.count == 64,
            digest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
            let notifications = value["sendUpdates"]?.stringValue,
            ["all", "externalOnly", "none"].contains(notifications),
            !(provider == "microsoft" && notifications == "externalOnly"),
            let changes = value["changes"]?.objectValue,
            completeChanges(changes, provider: provider, operation: operation)
        else { return false }
        if operation == "create" {
            return ["before", "eventId", "expectedVersion", "occurrenceScope"].allSatisfy { value[$0] == nil }
                && completeRange(changes)
        }
        guard text(value["eventId"]), text(value["expectedVersion"]), let before = value["before"]?.objectValue,
            before["id"] == value["eventId"], before["calendarId"] == value["calendarId"],
            before["version"] == value["expectedVersion"],
            before["title"]?.stringValue != nil, completeRange(before), completeAttendees(before["attendees"])
        else { return false }
        if let truncated = before["truncatedFields"], truncated.arrayValue?.isEmpty != true { return false }
        if operation == "cancel", before["attendees"]?.arrayValue?.isEmpty == false,
            before["organizer"]?.objectValue?["self"] != .bool(true)
        {
            return false
        }
        return operation != "update" || completeRange(before.merging(changes) { _, changed in changed })
    }

    private static func completeChanges(_ value: [String: JSONValue], provider: String, operation: String) -> Bool {
        if operation == "cancel" { return value.isEmpty }
        if operation == "respond" {
            return value.count == 1
                && ["accepted", "declined", "tentative"].contains(value["responseStatus"]?.stringValue ?? "")
        }
        let common = ["summary", "description", "location", "start", "end", "attendees", "recurrence"]
        let allowed = common + (provider == "google" ? ["reminders"] : ["isReminderOn", "reminderMinutesBeforeStart"])
        guard !value.isEmpty, value.keys.allSatisfy({ allowed.contains($0) }) else { return false }
        if operation == "create", !text(value["summary"]) || value["start"] == nil || value["end"] == nil {
            return false
        }
        for (key, field) in value {
            switch key {
            case "summary": if !text(field) { return false }
            case "description", "location": if field.stringValue == nil { return false }
            case "start", "end": if instant(field, requireZone: true) == nil { return false }
            case "attendees": if !completeAttendees(field) { return false }
            case "recurrence":
                guard let rules = field.arrayValue, rules.count == 1, let rule = rules.first?.stringValue,
                    rule.hasPrefix("RRULE:"), rule.count > 6
                else { return false }
            case "reminders":
                guard let reminder = field.objectValue else { return false }
                if reminder["useDefault"] == .bool(true) {
                    if reminder["overrides"] != nil { return false }
                } else {
                    guard reminder["useDefault"] == .bool(false), let overrides = reminder["overrides"]?.arrayValue,
                        overrides.count <= 5,
                        overrides.allSatisfy({ item in
                            guard let item = item.objectValue else { return false }
                            return ["email", "popup"].contains(item["method"]?.stringValue ?? "")
                                && reminderMinutes(item["minutes"])
                        })
                    else { return false }
                }
            case "isReminderOn": if field.boolValue == nil { return false }
            case "reminderMinutesBeforeStart": if !reminderMinutes(field) { return false }
            default: return false
            }
        }
        return operation != "create" || value["isReminderOn"] != .bool(true)
            || reminderMinutes(value["reminderMinutesBeforeStart"])
    }

    private static func reminderMinutes(_ value: JSONValue?) -> Bool {
        guard case .number(let minutes) = value else { return false }
        return minutes.isFinite && minutes.rounded(.towardZero) == minutes && (0...40320).contains(minutes)
    }

    private static func completeAttendees(_ value: JSONValue?) -> Bool {
        guard let attendees = value?.arrayValue, attendees.count <= 100 else { return false }
        return attendees.allSatisfy { item in
            guard let attendee = item.objectValue, text(attendee["email"]) else { return false }
            return (attendee["response"] == nil || attendee["response"]?.stringValue != nil)
                && ["self", "organizer"].allSatisfy { attendee[$0] == nil || attendee[$0]?.boolValue != nil }
        }
    }

    private static func completeRange(_ value: [String: JSONValue]) -> Bool {
        guard let start = instant(value["start"], requireZone: false),
            let end = instant(value["end"], requireZone: false),
            let startTime = value["start"]?.objectValue, let endTime = value["end"]?.objectValue
        else { return false }
        return (startTime["date"] != nil) == (endTime["date"] != nil) && start < end
    }

    private static func instant(_ value: JSONValue?, requireZone: Bool) -> Date? {
        guard let time = value?.objectValue else { return nil }
        if let date = time["date"]?.stringValue {
            guard time["dateTime"] == nil else { return nil }
            return ExactDate.calendarDate(date)
        }
        guard time["date"] == nil, let dateTime = time["dateTime"]?.stringValue,
            !requireZone || text(time["timeZone"])
        else { return nil }
        if let zone = time["timeZone"], !text(zone) { return nil }
        if let originalZone = time["originalTimeZone"], !text(originalZone) { return nil }
        return ExactDate.instant(dateTime)
    }

    private static func text(_ value: JSONValue?) -> Bool {
        value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
}

public struct CalendarApprovalReview: Equatable, Sendable {
    public let text: String
    public let error: String?

    public static func make(toolName: String, preview: JSONValue?) -> CalendarApprovalReview? {
        let parts = toolName.components(separatedBy: "_")
        guard parts.count == 3, parts[1] == "calendar", ["google", "microsoft"].contains(parts[0]),
            ["create", "update", "cancel", "respond"].contains(parts[2])
        else { return nil }
        let value = preview?.objectValue
        func read(_ key: String) -> String { value?[key]?.stringValue ?? "" }
        var error: String?
        if !CalendarApprovalPreview.isComplete(value, provider: parts[0], operation: parts[2]) {
            error =
                "The complete frozen Calendar preview is missing or invalid, or does not match this tool's provider, action or identity. Reject this request and ask for a new preview."
        }
        if hasUnsupportedScope(provider: parts[0], operation: parts[2], value: value) {
            error =
                "Calendar preview has an unsupported scope for the original event. Recurring instances require occurrence and recurring series require series. Single Microsoft appointments and creation must omit scope. Reject this request and ask for a new preview."
        }
        if let truncated = value?["before"]?.objectValue?["truncatedFields"], truncated.arrayValue?.isEmpty != true {
            error = "Calendar preview omits original event fields. Reject this request and ask for a complete preview."
        }
        let before = value?["before"]?.objectValue
        let meeting = before?["attendees"]?.arrayValue?.isEmpty == false
        if parts[2] == "cancel", meeting, let organizer = before?["organizer"],
            organizer.objectValue?["self"]?.boolValue != true
        {
            error =
                "Only the organizer can cancel a meeting. Reject this request and use an invitation response to decline instead."
        }
        var lines = error.map { [$0] } ?? []
        lines += [
            "Calendar action: \(parts[0]) / \(parts[2])",
            "Account: \(safe(read("accountEmail"))) (ID: \(safe(read("providerAccountId"))))",
            "Calendar: \(safe(read("calendarName"))) (ID: \(safe(read("calendarId"))))",
            "Dates: timed values retain their offset and provider time zone; all-day end dates are exclusive.",
        ]
        if parts[2] == "cancel" { lines.append(meeting ? "Action: Cancel meeting" : "Action: Delete appointment") }
        if parts[2] == "create" {
            lines.append(
                "Creation: when recurrence is present, this creates a new series; it is not limited to one occurrence.")
        } else if value?["occurrenceScope"] == nil && error == nil {
            lines.append("Scope: single appointment before this change.")
        }
        for key in (value ?? [:]).keys.sorted()
        where !["accountEmail", "providerAccountId", "calendarName", "calendarId", "provider", "operation"].contains(
            key)
        {
            if let field = value?[key] { lines += fields(path: key, value: field) }
        }
        return CalendarApprovalReview(text: lines.joined(separator: "\n"), error: error)
    }

    private enum OriginalEventKind { case single, occurrence, series }

    private static func originalEventKind(_ value: JSONValue?) -> OriginalEventKind? {
        guard let before = value?.objectValue else { return nil }
        if let id = before["recurringEventId"], id.stringValue == nil { return nil }
        if let recurrence = before["recurrence"], recurrence.arrayValue == nil { return nil }
        if let id = before["recurringEventId"]?.stringValue, !id.isEmpty {
            return before["recurrence"] == nil ? .occurrence : nil
        }
        return before["recurrence"] == nil ? .single : .series
    }

    private static func hasUnsupportedScope(provider: String, operation: String, value: [String: JSONValue]?) -> Bool {
        guard let value else { return false }  // Missing previews already fail identity validation.
        let field = value["occurrenceScope"]
        if operation == "create" { return field != nil }
        let scope = field?.stringValue
        if field != nil && scope != "occurrence" && scope != "series" { return true }
        if scope == "occurrence", value["changes"]?.objectValue?["recurrence"] != nil { return true }
        guard let kind = originalEventKind(value["before"]) else { return true }
        switch kind {
        case .occurrence: return scope != "occurrence"
        case .series: return scope != "series"
        case .single: return provider == "microsoft" ? field != nil : scope == "occurrence"
        }
    }

    private static func fields(path: String, value: JSONValue) -> [String] {
        if case .object(let object) = value, !object.isEmpty {
            return object.keys.sorted().flatMap { fields(path: path + " / " + $0, value: object[$0]!) }
        }
        if case .array(let array) = value, !array.isEmpty {
            return array.enumerated().flatMap { fields(path: path + " [\($0.offset + 1)]", value: $0.element) }
        }
        var label = path.replacingOccurrences(of: "before / ", with: "Before / ")
            .replacingOccurrences(of: "changes / ", with: "After / ")
            .replacingOccurrences(of: "dateTime", with: "date/time (offset retained)")
            .replacingOccurrences(
                of: "originalTimeZone", with: "original provider time zone (descriptive Windows/IANA metadata)"
            )
            .replacingOccurrences(of: "timeZone", with: "time zone (canonical IANA/UTC)")
            .replacingOccurrences(of: "sendUpdates", with: "Attendee notifications")
        if path.hasSuffix("end / date") { label += " (exclusive all-day end)" }
        if path.hasSuffix("start / date") { label += " (all-day start)" }
        let rendered =
            value.stringValue.map(safe) ?? (try? JSONEncoder().encode(value)).flatMap {
                String(data: $0, encoding: .utf8)
            } ?? "null"
        return [safe(label) + ": " + rendered]
    }

    private static func safe(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    public init(text: String, error: String?) {
        self.text = text
        self.error = error
    }
}

public struct RunApprovalCompletedToolCall: Codable, Equatable, Sendable, Identifiable {
    public var id: String { providerCallId }

    public let providerCallId: String
    public let toolName: String
    public let executionStatus: RunToolCallExecutionStatus
    public let displayArguments: RunApprovalDisplayArguments?
    public let requestedPayloadPreview: JSONValue?
    public let outputPreview: JSONValue?
    public let errorPreview: JSONValue?

    public init(
        providerCallId: String,
        toolName: String,
        executionStatus: RunToolCallExecutionStatus,
        displayArguments: RunApprovalDisplayArguments?,
        requestedPayloadPreview: JSONValue?,
        outputPreview: JSONValue?,
        errorPreview: JSONValue?
    ) {
        self.providerCallId = providerCallId
        self.toolName = toolName
        self.executionStatus = executionStatus
        self.displayArguments = displayArguments
        self.requestedPayloadPreview = requestedPayloadPreview
        self.outputPreview = outputPreview
        self.errorPreview = errorPreview
    }
}

public struct PendingRunApproval: Codable, Equatable, Sendable {
    public let approvalRequestId: String
    public let checkpointId: String
    public let summary: String
    public let status: RunApprovalStatus
    public let createdAt: String
    public let gatedToolCalls: [RunApprovalGatedToolCall]
    public let completedToolCalls: [RunApprovalCompletedToolCall]?

    public var envelopeError: String? {
        let completeCalls =
            !gatedToolCalls.isEmpty
            && gatedToolCalls.allSatisfy { call in
                [call.providerCallId, call.toolName].allSatisfy { value in
                    !value.isEmpty && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        guard completeCalls, Set(gatedToolCalls.map(\.providerCallId)).count == gatedToolCalls.count else {
            return
                "The complete tool approval details are missing or invalid. Reject this request and ask for a new preview."
        }
        return nil
    }

    public var approvalPreviewError: String? {
        envelopeError ?? gatedToolCalls.lazy.compactMap(\.approvalPreviewError).first
    }

    public init(
        approvalRequestId: String,
        checkpointId: String,
        summary: String,
        status: RunApprovalStatus,
        createdAt: String,
        gatedToolCalls: [RunApprovalGatedToolCall],
        completedToolCalls: [RunApprovalCompletedToolCall]?
    ) {
        self.approvalRequestId = approvalRequestId
        self.checkpointId = checkpointId
        self.summary = summary
        self.status = status
        self.createdAt = createdAt
        self.gatedToolCalls = gatedToolCalls
        self.completedToolCalls = completedToolCalls
    }
}

public struct ToolReference: Codable, Equatable, Sendable {
    public let name: String

    public init(name: String) {
        self.name = name
    }
}

public struct RunContentItem: Codable, Equatable, Sendable {
    public let type: String
    public let text: String?
    public let url: String?
    public let mediaId: String?
    public let fileName: String?
    public let mimeType: String?
    public let fileSize: Int?
    public let urlExpiresAt: String?
    public let contentItemId: String?
    public let toolInvocationId: String?
    public let toolId: String?
    public let functionName: String?
    public let status: String?
    public let displayArguments: JSONValue?
    public let displayResult: JSONValue?
    public let pendingApproval: PendingRunApproval?

    public init(
        type: String,
        text: String? = nil,
        url: String? = nil,
        contentItemId: String? = nil,
        toolInvocationId: String? = nil,
        toolId: String? = nil,
        functionName: String? = nil,
        status: String? = nil,
        displayArguments: JSONValue? = nil,
        displayResult: JSONValue? = nil,
        pendingApproval: PendingRunApproval? = nil,
        mediaId: String? = nil, fileName: String? = nil, mimeType: String? = nil,
        fileSize: Int? = nil, urlExpiresAt: String? = nil
    ) {
        self.type = type
        self.text = text
        self.url = url
        self.mediaId = mediaId
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.urlExpiresAt = urlExpiresAt
        self.contentItemId = contentItemId
        self.toolInvocationId = toolInvocationId
        self.toolId = toolId
        self.functionName = functionName
        self.status = status
        self.displayArguments = displayArguments
        self.displayResult = displayResult
        self.pendingApproval = pendingApproval
    }
}

/// Per-run video choices. Media and messages carry GAIA identifiers independently.
public struct VideoUnderstandingOptions: Codable, Equatable, Sendable {
    public let execution: VideoExecutionMode?
    public let review: VideoReviewMode?
    public let startSeconds: Double?
    public let endSeconds: Double?

    public init(execution: VideoExecutionMode? = nil, review: VideoReviewMode? = nil,
                startSeconds: Double? = nil, endSeconds: Double? = nil) {
        self.execution = execution
        self.review = review
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

/// The default reviews all supplied audio. A range applies to one new audio attachment.
public struct AudioUnderstandingOptions: Codable, Equatable, Sendable {
    public enum Review: String, Codable, Sendable { case range }

    public let review: Review
    public let startSeconds: Double
    public let endSeconds: Double

    public init(startSeconds: Double, endSeconds: Double) {
        review = .range
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

public struct CreateRunRequest: Codable, Sendable {
    public let videoUnderstanding: VideoUnderstandingOptions?
    public let audioUnderstanding: AudioUnderstandingOptions?
    public let fastMode: Bool?
    public var imageEditSelection: ImageEditSelection?
    public let conversationId: String
    public let content: [RunContentItem]
    public let model: String?
    public let instructions: String?
    public let tools: [ToolReference]?
    public let providerStreamingEnabled: Bool?
    public var computerId: String? = nil
    public var workspaceIds: [String]? = nil
    public var execution: RunExecutionSettings? = nil

    public mutating func place(on computer: String?, retaining workspaces: [String]?) {
        guard let computer else { return }
        computerId = computer
        workspaceIds = workspaces
        execution = RunExecutionSettings(durable: true)
    }

    public init(
        conversationId: String,
        content: [RunContentItem],
        model: String?,
        instructions: String?,
        tools: [ToolReference]?,
        providerStreamingEnabled: Bool?,
        computerId: String? = nil,
        workspaceIds: [String]? = nil,
        execution: RunExecutionSettings? = nil,
        imageEditSelection: ImageEditSelection? = nil,
        videoUnderstanding: VideoUnderstandingOptions? = nil,
        audioUnderstanding: AudioUnderstandingOptions? = nil,
        fastMode: Bool? = nil
    ) {
        self.videoUnderstanding = videoUnderstanding
        self.audioUnderstanding = audioUnderstanding
        self.fastMode = fastMode == true ? true : nil
        self.conversationId = conversationId
        self.content = content
        self.model = model
        self.instructions = instructions
        self.tools = tools
        self.providerStreamingEnabled = providerStreamingEnabled
        self.computerId = computerId
        self.workspaceIds = workspaceIds
        self.execution = execution
        self.imageEditSelection = imageEditSelection
    }
}

/// A painted edit is bound to an owned mask, its first source image, and the chosen editor.
public struct ImageEditSelection: Codable, Equatable, Sendable {
    public let model: String
    public let maskMediaId: String
    public let maskSourceMediaId: String

    public init(model: String, maskMediaId: String, maskSourceMediaId: String) {
        self.model = model
        self.maskMediaId = maskMediaId
        self.maskSourceMediaId = maskSourceMediaId
    }
}

public struct SentImageSelection: Codable, Equatable, Sendable {
    public let maskMediaId: String
    public let maskUrl: String?
    public let maskUrlExpiresAt: String?

    public init(maskMediaId: String, maskUrl: String? = nil, maskUrlExpiresAt: String? = nil) {
        self.maskMediaId = maskMediaId
        self.maskUrl = maskUrl
        self.maskUrlExpiresAt = maskUrlExpiresAt
    }
}

public struct CreateRunResponse: Codable, Sendable {
    public let runId: String
    public let conversationId: String
    public let triggerMessageId: String?
    public let status: RunStatus

    public init(runId: String, conversationId: String, triggerMessageId: String?, status: RunStatus) {
        self.runId = runId
        self.conversationId = conversationId
        self.triggerMessageId = triggerMessageId
        self.status = status
    }
}

public struct RunDTO: Codable, Identifiable, Sendable {
    public var origin: String? = nil
    public var watcherId: String? = nil
    public var watcherCheckId: String? = nil
    public var workflowRunId: String? = nil
    public var workflowStepId: String? = nil
    public var workflowOperationId: String? = nil
    public var subagentId: String? = nil
    public var parentRunId: String? = nil
    public var rootRunId: String? = nil
    public let id: String
    public let conversationId: String
    public let triggerMessageId: String?
    public let userId: String?
    public let status: RunStatus
    public let statusDetail: String?
    public let phase: String?
    public let engineType: String?
    public let engineExecutionId: String?
    public let resultMessageId: String?
    public let errorMessage: String?
    public let errorCode: String?
    public let errorRetryable: Bool?
    public let createdAt: String?
    public let updatedAt: String?
    public let completedAt: String?

    public init(
        subagentId: String? = nil,
        parentRunId: String? = nil,
        rootRunId: String? = nil,
        id: String,
        conversationId: String,
        triggerMessageId: String?,
        userId: String?,
        status: RunStatus,
        statusDetail: String?,
        phase: String?,
        engineType: String?,
        engineExecutionId: String?,
        resultMessageId: String?,
        errorMessage: String?,
        errorCode: String?,
        errorRetryable: Bool?,
        createdAt: String?,
        updatedAt: String?,
        completedAt: String?
    ) {
        self.subagentId = subagentId
        self.parentRunId = parentRunId
        self.rootRunId = rootRunId
        self.id = id
        self.conversationId = conversationId
        self.triggerMessageId = triggerMessageId
        self.userId = userId
        self.status = status
        self.statusDetail = statusDetail
        self.phase = phase
        self.engineType = engineType
        self.engineExecutionId = engineExecutionId
        self.resultMessageId = resultMessageId
        self.errorMessage = errorMessage
        self.errorCode = errorCode
        self.errorRetryable = errorRetryable
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.completedAt = completedAt
    }
}

/// A GAIA-owned reference, not a provider continuation ID. Delivery metadata is ephemeral.
public struct SavedImageReference: Codable, Equatable, Identifiable, Sendable {
    public var generationModel: String?
    public var editSelection: SentImageSelection?
    public let mediaId: String
    public var url: String?
    public var fileName: String?
    public var mimeType: String?
    public var fileSize: Int?
    public var urlExpiresAt: String?
    public var id: String { mediaId }
    public var runContent: RunContentItem { RunContentItem(type: "image", mediaId: mediaId) }
    public var messageContent: MessageContentItem {
        var item = MessageContentItem(
            type: "image", text: nil, url: url, mediaId: mediaId,
            fileName: fileName, mimeType: mimeType, fileSize: fileSize, urlExpiresAt: urlExpiresAt)
        item.editSelection = editSelection
        return item
    }

    public init(
        mediaId: String, url: String? = nil, fileName: String? = nil, mimeType: String? = nil,
        fileSize: Int? = nil, urlExpiresAt: String? = nil
    ) {
        self.mediaId = mediaId
        self.url = url
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.urlExpiresAt = urlExpiresAt
    }

    public init?(_ item: MessageContentItem) {
        guard item.type == "image", let id = item.mediaId, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        self.init(
            mediaId: id, url: item.url, fileName: item.fileName, mimeType: item.mimeType,
            fileSize: item.fileSize, urlExpiresAt: item.urlExpiresAt)
        self.editSelection = item.editSelection
    }
}

public enum ImageResultProjection: Sendable {
    public static func layerDocumentId(_ item: MessageContentItem) -> String? {
        guard item.status == "completed", item.functionName == "layerize_image",
              let outer = item.displayResult?.objectValue,
              let id = (outer["value"]?.objectValue ?? outer)["layerDocumentId"]?.stringValue,
              !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return id
    }

    public static func images(_ item: MessageContentItem) -> [SavedImageReference] {
        guard item.status == "completed",
            ["generate_image", "edit_image"].contains(item.functionName) || layerDocumentId(item) != nil,
            let outer = item.displayResult?.objectValue
        else { return [] }
        let result = outer["value"]?.objectValue ?? outer
        guard let images = result["images"]?.arrayValue else { return [] }
        var seen = Set<String>()
        return Array(
            images.compactMap { value -> SavedImageReference? in
                guard let image = value.objectValue, let id = image["mediaId"]?.stringValue,
                    !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    image["type"] == nil || image["type"]?.stringValue == "image",
                    image["mimeType"] == nil || image["mimeType"]?.stringValue?.hasPrefix("image/") == true,
                    seen.insert(id).inserted
                else { return nil }
                var fileSize: Int?
                if case .number(let size) = image["fileSize"], size.isFinite, size >= 0, size < Double(Int.max) {
                    fileSize = Int(size)
                }
                var reference = SavedImageReference(
                    mediaId: id, url: image["url"]?.stringValue,
                    fileName: image["fileName"]?.stringValue, mimeType: image["mimeType"]?.stringValue,
                    fileSize: fileSize, urlExpiresAt: image["urlExpiresAt"]?.stringValue)
                reference.generationModel = image["generationModel"]?.stringValue
                return reference
            }.prefix(4))
    }

    public static func heading(_ item: MessageContentItem) -> String? {
        let count = images(item).count
        guard count > 0 else { return nil }
        if item.functionName == "layerize_image" { return "Editable layers" }
        return if item.functionName == "edit_image" {
            if count == 1 { "Edited image" } else { "Edited images" }
        } else if count == 1 { "Generated image" } else { "Generated images" }
    }
}

public struct NativeImageEditingCapabilities: Decodable, Sendable {
    public let enabled: Bool
    public let defaultModel: String?
    public let models: [Editor]?
    public let limits: Limits?
    public struct Editor: Decodable, Sendable {
        public let supportsMask: Bool?
        public var maxInputImages: Int? = nil
        public let id: String
        public let displayName: String?
        public let sizes: [String]?
        public let capabilities: NativeImageModelCapabilities?

        public init(
            id: String,
            displayName: String?,
            sizes: [String]?,
            capabilities: NativeImageModelCapabilities?, supportsMask: Bool? = nil
        ) {
            self.id = id
            self.displayName = displayName
            self.sizes = sizes
            self.capabilities = capabilities
            self.supportsMask = supportsMask
        }
    }
    public struct Limits: Decodable, Sendable {
        public var maxInputPixels: Int? = nil
        public var maxInputBytes: Int? = nil
        public let maxInputImages: Int?
        public init(maxInputImages: Int?) {
            self.maxInputImages = maxInputImages
        }
    }
    public var selectionLimit: Int { min(4, max(0, limits?.maxInputImages ?? 4)) }

    public init(enabled: Bool, defaultModel: String?, models: [Editor]?, limits: Limits?) {
        self.enabled = enabled
        self.defaultModel = defaultModel
        self.models = models
        self.limits = limits
    }
}

public struct ListRunsResponse: Decodable, Sendable {
    public let runs: [RunDTO]

    public init(runs: [RunDTO]) {
        self.runs = runs
    }
}

public struct RunResultResponse: Codable, Sendable {
    public let runId: String
    public let status: String
    public let message: Message?
    public let errorMessage: String?
    public let errorCode: String?
    public let errorRetryable: Bool?

    public init(
        runId: String,
        status: String,
        message: Message?,
        errorMessage: String?,
        errorCode: String?,
        errorRetryable: Bool?
    ) {
        self.runId = runId
        self.status = status
        self.message = message
        self.errorMessage = errorMessage
        self.errorCode = errorCode
        self.errorRetryable = errorRetryable
    }
}

public struct RunRecoveryPartialMessage: Codable, Sendable {
    public let messageId: String?
    public let contentItems: [RunContentItem]
    public var conversationSources: [ConversationSource]? = nil
    public var webSources: MessageWebSources? = nil

    private enum CodingKeys: String, CodingKey {
        case messageId, contentItems, webSources, conversationSources
    }

    public init(messageId: String?, contentItems: [RunContentItem], webSources: MessageWebSources? = nil, conversationSources: [ConversationSource]? = nil) {
        self.messageId = messageId
        self.contentItems = contentItems
        self.webSources = webSources
        self.conversationSources = conversationSources
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        messageId = try container.decodeIfPresent(String.self, forKey: .messageId)
        contentItems = try container.decode([RunContentItem].self, forKey: .contentItems)
        conversationSources = try? container.decodeIfPresent([ConversationSource].self, forKey: .conversationSources)
        webSources = try? container.decodeIfPresent(MessageWebSources.self, forKey: .webSources)
    }
}

public struct VoiceClarificationContext: Codable, Sendable, Equatable {
    public let sessionId: String
    public let taskId: String
    public let taskRevision: Int
    public let holdId: String
    public let question: String
    public var identity: String { "\(sessionId)/\(taskId)/\(taskRevision)/\(holdId)" }
    public var isValid: Bool {
        !sessionId.isEmpty && !taskId.isEmpty && taskRevision > 0 && !holdId.isEmpty && !question.isEmpty
    }

    public init(sessionId: String, taskId: String, taskRevision: Int, holdId: String, question: String) {
        self.sessionId = sessionId
        self.taskId = taskId
        self.taskRevision = taskRevision
        self.holdId = holdId
        self.question = question
    }
}

public struct RunRecoveryResponse: Codable, Sendable {
    public var voiceContext: VoiceClarificationContext? = nil
    public let runId: String
    public let conversationId: String
    public let status: RunStatus
    public let statusDetail: String?
    public let latestSequence: Int
    public let partialMessage: RunRecoveryPartialMessage?
    public let resultMessageId: String?
    public let errorMessage: String?
    public let errorCode: String?
    public let errorRetryable: Bool?
    public let pendingApproval: PendingRunApproval?

    public init(
        voiceContext: VoiceClarificationContext? = nil,
        runId: String,
        conversationId: String,
        status: RunStatus,
        statusDetail: String?,
        latestSequence: Int,
        partialMessage: RunRecoveryPartialMessage?,
        resultMessageId: String?,
        errorMessage: String?,
        errorCode: String?,
        errorRetryable: Bool?,
        pendingApproval: PendingRunApproval?
    ) {
        self.voiceContext = voiceContext
        self.runId = runId
        self.conversationId = conversationId
        self.status = status
        self.statusDetail = statusDetail
        self.latestSequence = latestSequence
        self.partialMessage = partialMessage
        self.resultMessageId = resultMessageId
        self.errorMessage = errorMessage
        self.errorCode = errorCode
        self.errorRetryable = errorRetryable
        self.pendingApproval = pendingApproval
    }
}

public struct StreamRunEventsResult: Sendable {
    public let lastSequence: Int?
    public let terminalEvent: String?
    public let terminalPayload: JSONValue?
    public let approvalRequired: PendingRunApproval?
    public let resultMessageId: String?
    public let assistantText: String
    public let content: [RunContentItem]
    public let reasoningText: String
    public var message: Message? = nil
    public var conversationSources: [ConversationSource]? = nil
    public var webSources: MessageWebSources? = nil
    public var pause: RunExecutionPause? = nil

    public init(
        lastSequence: Int?,
        terminalEvent: String?,
        terminalPayload: JSONValue?,
        approvalRequired: PendingRunApproval?,
        resultMessageId: String?,
        assistantText: String,
        content: [RunContentItem],
        reasoningText: String,
        message: Message? = nil,
        webSources: MessageWebSources? = nil,
        conversationSources: [ConversationSource]? = nil,
        pause: RunExecutionPause? = nil
    ) {
        self.lastSequence = lastSequence
        self.terminalEvent = terminalEvent
        self.terminalPayload = terminalPayload
        self.approvalRequired = approvalRequired
        self.resultMessageId = resultMessageId
        self.assistantText = assistantText
        self.content = content
        self.reasoningText = reasoningText
        self.message = message
        self.webSources = webSources
        self.conversationSources = conversationSources
        self.pause = pause
    }
}

public struct RunChatStreamResponse: Sendable {
    public let runId: String
    public let conversationId: String
    public let resultMessageId: String?
    public let content: [RunContentItem]
    public let text: String
    public let intermediateMessages: [String]
    public let reasoningText: String
    public let finalStatus: RunStreamFinalStatus
    public let result: RunResultResponse?
    public let terminalPayload: JSONValue?
    public let pendingApproval: PendingRunApproval?
    public var conversationSources: [ConversationSource]? = nil
    public var webSources: MessageWebSources? = nil
    public var pause: RunExecutionPause? = nil

    public init(
        runId: String,
        conversationId: String,
        resultMessageId: String?,
        content: [RunContentItem],
        text: String,
        intermediateMessages: [String],
        reasoningText: String,
        finalStatus: RunStreamFinalStatus,
        result: RunResultResponse?,
        terminalPayload: JSONValue?,
        pendingApproval: PendingRunApproval?,
        webSources: MessageWebSources? = nil,
        conversationSources: [ConversationSource]? = nil,
        pause: RunExecutionPause? = nil
    ) {
        self.runId = runId
        self.conversationId = conversationId
        self.resultMessageId = resultMessageId
        self.content = content
        self.text = text
        self.intermediateMessages = intermediateMessages
        self.reasoningText = reasoningText
        self.finalStatus = finalStatus
        self.result = result
        self.terminalPayload = terminalPayload
        self.pendingApproval = pendingApproval
        self.webSources = webSources
        self.conversationSources = conversationSources
        self.pause = pause
    }
}

public struct RunExecutionPause: Equatable, Sendable {
    public let runId: String
    public let statusDetail: String
    public var title: String {
        statusDetail == "waiting_for_budget" ? "Run paused for budget" : "Run paused for recovery"
    }
    public var message: String {
        statusDetail == "waiting_for_budget"
            ? "Saved work is retained. Review and extend the configured budget, then resume this Run. Reconnecting does not increase its budget."
            : "Saved work is retained. Review the saved execution state and unresolved action outcomes before resuming this Run."
    }
    public static func from(_ snapshot: RunRecoveryResponse) -> RunExecutionPause? {
        guard snapshot.status == .running, let detail = snapshot.statusDetail,
            ["waiting_for_budget", "waiting_for_recovery"].contains(detail)
        else { return nil }
        return RunExecutionPause(runId: snapshot.runId, statusDetail: detail)
    }

    public init(runId: String, statusDetail: String) {
        self.runId = runId
        self.statusDetail = statusDetail
    }
}

public struct RunExecutionSettings: Codable, Sendable {
    public var version: Int?
    public var durable: Bool?
    public var maxToolCallRounds: Int?
    public var maxDurationMs: Int?
    public var deadlineAt: String?
    public var budget: [String: JSONValue]?
    public var context: JSONValue? = nil

    public init(
        version: Int? = nil,
        durable: Bool? = nil,
        maxToolCallRounds: Int? = nil,
        maxDurationMs: Int? = nil,
        deadlineAt: String? = nil,
        budget: [String: JSONValue]? = nil,
        context: JSONValue? = nil
    ) {
        self.version = version
        self.durable = durable
        self.maxToolCallRounds = maxToolCallRounds
        self.maxDurationMs = maxDurationMs
        self.deadlineAt = deadlineAt
        self.budget = budget
        self.context = context
    }
}
public struct RunExecutionStatus: Codable, Sendable {
    public let runId: String
    public let settings: RunExecutionSettings?
    public let consumedToolRounds: Int
    public let compactions: Int
    public let recoveryRequired: Bool
    public var budgetRequired: Bool? = nil
    public var policyRevision: Int? = nil
    public let uncertainToolCallIds: [String]
    public var sharedBudget: JSONValue? = nil

    public init(
        runId: String,
        settings: RunExecutionSettings?,
        consumedToolRounds: Int,
        compactions: Int,
        recoveryRequired: Bool,
        budgetRequired: Bool? = nil,
        policyRevision: Int? = nil,
        uncertainToolCallIds: [String],
        sharedBudget: JSONValue? = nil
    ) {
        self.runId = runId
        self.settings = settings
        self.consumedToolRounds = consumedToolRounds
        self.compactions = compactions
        self.recoveryRequired = recoveryRequired
        self.budgetRequired = budgetRequired
        self.policyRevision = policyRevision
        self.uncertainToolCallIds = uncertainToolCallIds
        self.sharedBudget = sharedBudget
    }
}
public struct RunPolicyExtension: Codable, Sendable {
    public let idempotencyKey: String
    public let expectedRevision: Int
    // Explicit .null dictionary values differ from omitted limit keys.
    public let limits: [String: JSONValue]

    public init(idempotencyKey: String, expectedRevision: Int, limits: [String: JSONValue]) {
        self.idempotencyKey = idempotencyKey
        self.expectedRevision = expectedRevision
        self.limits = limits
    }
}
public struct RunPolicyRevision: Codable, Sendable {
    public let revision: Int
    public let settings: RunExecutionSettings
    public init(revision: Int, settings: RunExecutionSettings) {
        self.revision = revision
        self.settings = settings
    }
}
public struct ResumeRunResponse: Codable, Sendable {
    public let runId: String
    public let status: RunStatus
    public init(runId: String, status: RunStatus) {
        self.runId = runId
        self.status = status
    }
}

public struct ToolInfo: Codable, Identifiable, Sendable {
    public let id: String
    public let description: String
    public let provider: String
    public let functions: [ToolFunction]

    public init(id: String, description: String, provider: String, functions: [ToolFunction]) {
        self.id = id
        self.description = description
        self.provider = provider
        self.functions = functions
    }
}

public struct RealtimeVoiceInfo: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let type: String?
    public let tone: String?
    public let description: String?

    public init(id: String, displayName: String, type: String?, tone: String?, description: String?) {
        self.id = id
        self.displayName = displayName
        self.type = type
        self.tone = tone
        self.description = description
    }
}

public struct RealtimeProviderInfo: Codable, Sendable, Equatable {
    public let name: String
    public let enabled: Bool
    public let defaultModel: String
    public let models: [String]
    public let defaultVoice: String
    public let voices: [RealtimeVoiceInfo]

    public init(
        name: String, enabled: Bool, defaultModel: String, models: [String], defaultVoice: String,
        voices: [RealtimeVoiceInfo]
    ) {
        self.name = name
        self.enabled = enabled
        self.defaultModel = defaultModel
        self.models = models
        self.defaultVoice = defaultVoice
        self.voices = voices
    }

    private enum CodingKeys: String, CodingKey { case name, enabled, defaultModel, models, defaultVoice, voices }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        defaultModel = try values.decode(String.self, forKey: .defaultModel)
        defaultVoice = try values.decode(String.self, forKey: .defaultVoice)
        voices = try values.decode([RealtimeVoiceInfo].self, forKey: .voices)
        if let ids = try? values.decode([String].self, forKey: .models) {
            models = ids
        } else {
            struct Model: Decodable { let id: String }
            models = try values.decode([Model].self, forKey: .models).map(\.id)
        }
    }
}

public struct GetRealtimeProvidersResponse: Codable, Sendable {
    public let providers: [RealtimeProviderInfo]

    public init(providers: [RealtimeProviderInfo]) {
        self.providers = providers
    }
}

public struct ToolFunction: Codable, Sendable {
    public let name: String
    public let description: String?
    public let parameters: [String: JSONValue]?

    public init(name: String, description: String?, parameters: [String: JSONValue]? = nil) {
        self.parameters = parameters
        self.name = name
        self.description = description
    }
}

public struct ToolsResponse: Codable, Sendable {
    public let tools: [ToolInfo]
    public let totalResults: Int

    public init(tools: [ToolInfo], totalResults: Int) {
        self.tools = tools
        self.totalResults = totalResults
    }
}

public struct NotificationChannelPreference: Codable, Equatable, Sendable {
    public let toast: Bool
    public let push: Bool

    public init(toast: Bool, push: Bool) {
        self.toast = toast
        self.push = push
    }
}

public struct NotificationPreferences: Codable, Sendable {
    public let userId: String
    public let categories: [String: NotificationChannelPreference]
    public let createdAt: String
    public let updatedAt: String

    public init(
        userId: String,
        categories: [String: NotificationChannelPreference],
        createdAt: String,
        updatedAt: String
    ) {
        self.userId = userId
        self.categories = categories
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct UpdateNotificationPreferencesRequest: Codable, Sendable {
    public let categories: [String: PartialNotificationChannelPreference]

    public init(categories: [String: PartialNotificationChannelPreference]) {
        self.categories = categories
    }
}

public struct PartialNotificationChannelPreference: Codable, Sendable {
    public let toast: Bool?
    public let push: Bool?

    public init(toast: Bool?, push: Bool?) {
        self.toast = toast
        self.push = push
    }
}

public struct NotificationPushConfig: Codable, Sendable {
    public struct WebPushConfig: Codable, Sendable {
        public let enabled: Bool
        public let publicKey: String?
        public let serviceWorkerPath: String

        public init(enabled: Bool, publicKey: String?, serviceWorkerPath: String) {
            self.enabled = enabled
            self.publicKey = publicKey
            self.serviceWorkerPath = serviceWorkerPath
        }
    }

    public struct APNSConfig: Codable, Sendable {
        public let enabled: Bool
        public let teamId: String?
        public let bundleId: String?
        public let environment: String?

        public func supports(team: String?, topic: String?, deviceEnvironment: String?) -> Bool {
            guard let team, !team.isEmpty, let topic, !topic.isEmpty,
                let deviceEnvironment, ["sandbox", "production"].contains(deviceEnvironment)
            else { return false }
            return enabled && teamId == team && bundleId == topic && environment == deviceEnvironment
        }

        public init(enabled: Bool, teamId: String?, bundleId: String?, environment: String?) {
            self.enabled = enabled
            self.teamId = teamId
            self.bundleId = bundleId
            self.environment = environment
        }
    }

    public struct WindowsConfig: Codable, Sendable {
        public let enabled: Bool
        public let defaultNotificationType: String

        public init(enabled: Bool, defaultNotificationType: String) {
            self.enabled = enabled
            self.defaultNotificationType = defaultNotificationType
        }
    }

    public let supportedProviders: [String]
    public let webPush: WebPushConfig
    public let apns: APNSConfig
    public let windows: WindowsConfig

    public init(
        supportedProviders: [String],
        webPush: WebPushConfig,
        apns: APNSConfig,
        windows: WindowsConfig
    ) {
        self.supportedProviders = supportedProviders
        self.webPush = webPush
        self.apns = apns
        self.windows = windows
    }
}

public struct NotificationPushEndpoint: Codable, Identifiable, Sendable {
    public let id: String
    public let userId: String
    public let provider: String
    public let deviceType: String
    public let deviceId: String
    public let address: String
    public let subscription: [String: JSONValue]
    public let userAgent: String?
    public let metadata: [String: JSONValue]?
    public let status: String
    public let failureCount: Int
    public let createdAt: String
    public let updatedAt: String
    public let lastSeenAt: String
    public let lastDeliveredAt: String?
    public let lastFailureAt: String?
    public let lastFailureReason: String?

    public init(
        id: String,
        userId: String,
        provider: String,
        deviceType: String,
        deviceId: String,
        address: String,
        subscription: [String: JSONValue],
        userAgent: String?,
        metadata: [String: JSONValue]?,
        status: String,
        failureCount: Int,
        createdAt: String,
        updatedAt: String,
        lastSeenAt: String,
        lastDeliveredAt: String?,
        lastFailureAt: String?,
        lastFailureReason: String?
    ) {
        self.id = id
        self.userId = userId
        self.provider = provider
        self.deviceType = deviceType
        self.deviceId = deviceId
        self.address = address
        self.subscription = subscription
        self.userAgent = userAgent
        self.metadata = metadata
        self.status = status
        self.failureCount = failureCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastSeenAt = lastSeenAt
        self.lastDeliveredAt = lastDeliveredAt
        self.lastFailureAt = lastFailureAt
        self.lastFailureReason = lastFailureReason
    }
}

public struct RegisterPushEndpointRequest: Codable, Sendable {
    public let provider: String
    public let deviceType: String
    public let deviceId: String
    public let address: String
    public let subscription: [String: JSONValue]
    public let userAgent: String?
    public let metadata: [String: JSONValue]?

    public init(
        provider: String,
        deviceType: String,
        deviceId: String,
        address: String,
        subscription: [String: JSONValue],
        userAgent: String?,
        metadata: [String: JSONValue]?
    ) {
        self.provider = provider
        self.deviceType = deviceType
        self.deviceId = deviceId
        self.address = address
        self.subscription = subscription
        self.userAgent = userAgent
        self.metadata = metadata
    }
}

public struct NotificationAction: Codable, Sendable {
    public let type: String
    public let targetId: String?
    public let href: String?
    public let label: String?
    public let data: [String: JSONValue]?

    public init(type: String, targetId: String?, href: String?, label: String?, data: [String: JSONValue]?) {
        self.type = type
        self.targetId = targetId
        self.href = href
        self.label = label
        self.data = data
    }
}

public struct AppNotification: Codable, Identifiable, Sendable {
    public let id: String
    public let userId: String
    public let type: String
    public let title: String
    public let preview: String
    public let body: String?
    public let read: Bool
    public let archived: Bool
    public let priority: String
    public let action: NotificationAction?
    public let sourceType: String?
    public let sourceId: String?
    public let metadata: [String: JSONValue]?
    public let createdAt: String
    public let updatedAt: String
    public let readAt: String?
    public let archivedAt: String?

    public init(
        id: String,
        userId: String,
        type: String,
        title: String,
        preview: String,
        body: String?,
        read: Bool,
        archived: Bool,
        priority: String,
        action: NotificationAction?,
        sourceType: String?,
        sourceId: String?,
        metadata: [String: JSONValue]?,
        createdAt: String,
        updatedAt: String,
        readAt: String?,
        archivedAt: String?
    ) {
        self.id = id
        self.userId = userId
        self.type = type
        self.title = title
        self.preview = preview
        self.body = body
        self.read = read
        self.archived = archived
        self.priority = priority
        self.action = action
        self.sourceType = sourceType
        self.sourceId = sourceId
        self.metadata = metadata
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.readAt = readAt
        self.archivedAt = archivedAt
    }
}

public struct UserEventContinuation: Codable, Sendable {
    public let cursor: Int

    enum CodingKeys: String, CodingKey {
        case cursor
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        if let intValue = try? container.decode(Int.self, forKey: .cursor) {
            cursor = intValue
        } else if let stringValue = try? container.decode(String.self, forKey: .cursor),
            let intValue = Int(stringValue)
        {
            cursor = intValue
        } else {
            cursor = 0
        }
    }
}

public struct HydrationContinuation: Codable, Sendable {
    public let userEvents: UserEventContinuation

    public init(userEvents: UserEventContinuation) {
        self.userEvents = userEvents
    }
}

public struct UserEventCursors: Codable, Sendable {
    public var conversation: Int?
    public var notification: Int?
    public var insight: Int?

    public func maximumSequence() -> Int? {
        let values = [conversation, notification, insight].compactMap { $0 }
        return values.max()
    }

    public func updating(family: String, sequence: Int) -> UserEventCursors {
        var updated = self

        switch family {
        case "conversation":
            updated.conversation = max(updated.conversation ?? 0, sequence)
        case "notification":
            updated.notification = max(updated.notification ?? 0, sequence)
        case "insight":
            updated.insight = max(updated.insight ?? 0, sequence)
        default:
            break
        }

        return updated
    }

    public init(conversation: Int? = nil, notification: Int? = nil, insight: Int? = nil) {
        self.conversation = conversation
        self.notification = notification
        self.insight = insight
    }
}

public struct NotificationListResponse: Codable, Sendable {
    public let notifications: [AppNotification]
    public let unreadCount: Int
    public let continuation: HydrationContinuation

    public init(notifications: [AppNotification], unreadCount: Int, continuation: HydrationContinuation) {
        self.notifications = notifications
        self.unreadCount = unreadCount
        self.continuation = continuation
    }
}

public struct MarkAllNotificationsReadResponse: Codable, Sendable {
    public let updatedCount: Int
    public let unreadCount: Int
    public let updatedAt: String

    public init(updatedCount: Int, unreadCount: Int, updatedAt: String) {
        self.updatedCount = updatedCount
        self.unreadCount = unreadCount
        self.updatedAt = updatedAt
    }
}

public struct NotificationAllReadPayload: Codable, Sendable {
    public let updatedCount: Int
    public let unreadCount: Int
    public let updatedAt: String

    public init(updatedCount: Int, unreadCount: Int, updatedAt: String) {
        self.updatedCount = updatedCount
        self.unreadCount = unreadCount
        self.updatedAt = updatedAt
    }
}

public struct ConversationListResponse: Codable, Sendable {
    public let conversations: [Chat]
    public let continuation: HydrationContinuation

    public init(conversations: [Chat], continuation: HydrationContinuation) {
        self.conversations = conversations
        self.continuation = continuation
    }
}

public struct UserConversationSummaryProjection: Decodable, Sendable {
    public let id: String
    public let title: String
    public let createdAt: String?
    public let lastActivityAt: String?
    public let lastActivityType: String?
    public let summaryVersion: Int?
    public let lastReadMessageSequence: Int?
    public let latestMessageSequence: Int?
    public let hasUnread: Bool?
    public private(set) var pinRevision: Int?
    public private(set) var pinnedAt: String?
    public private(set) var messagePagingSupported: Bool?
    public let userId: String
    public let model: String
    public let instructions: String?
    public let includesInstructions: Bool
    public let assistantId: String?
    public let projectId: String?
    public let source: String?
    public let sourceConversationId: String?
    public let tools: [ToolReference]?
    public let fresh: Bool?
    public let workUpdates: WorkUpdates?
    public let delegation: DelegationSettings?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case createdAt
        case lastActivityAt
        case lastActivityType
        case summaryVersion
        case lastReadMessageSequence
        case latestMessageSequence
        case hasUnread, pinRevision, pinnedAt, messagePagingSupported
        case userId
        case model
        case instructions
        case assistantId
        case projectId
        case source
        case sourceConversationId
        case tools, fresh, workUpdates, delegation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        lastActivityAt = try container.decodeIfPresent(String.self, forKey: .lastActivityAt)
        lastActivityType = try container.decodeIfPresent(String.self, forKey: .lastActivityType)
        summaryVersion = try Self.decodeFlexibleIntIfPresent(from: container, forKey: .summaryVersion)
        lastReadMessageSequence = try Self.decodeFlexibleIntIfPresent(from: container, forKey: .lastReadMessageSequence)
        latestMessageSequence = try Self.decodeFlexibleIntIfPresent(from: container, forKey: .latestMessageSequence)
        hasUnread = try container.decodeIfPresent(Bool.self, forKey: .hasUnread)
        pinRevision = try Self.decodeFlexibleIntIfPresent(from: container, forKey: .pinRevision)
        pinnedAt = try container.decodeIfPresent(String.self, forKey: .pinnedAt)
        messagePagingSupported = try container.decodeIfPresent(Bool.self, forKey: .messagePagingSupported)
        userId = try container.decode(String.self, forKey: .userId)
        model = try container.decode(String.self, forKey: .model)
        includesInstructions = container.contains(.instructions)
        instructions = try container.decodeIfPresent(String.self, forKey: .instructions)
        assistantId = try container.decodeIfPresent(String.self, forKey: .assistantId)
        projectId = try container.decodeIfPresent(String.self, forKey: .projectId)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        sourceConversationId = try container.decodeIfPresent(String.self, forKey: .sourceConversationId)
        fresh = try container.decodeIfPresent(Bool.self, forKey: .fresh)
        workUpdates = try container.decodeIfPresent(WorkUpdates.self, forKey: .workUpdates)
        delegation = try container.decodeIfPresent(DelegationSettings.self, forKey: .delegation)
        tools = try container.decodeIfPresent([ToolReference].self, forKey: .tools)
    }

    private static func decodeFlexibleIntIfPresent(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) throws -> Int? {
        if !(container.contains(key)), true {
            return nil
        }

        if try container.decodeNil(forKey: key) {
            return nil
        }

        if let intValue = try? container.decode(Int.self, forKey: key) {
            return intValue
        }

        if let stringValue = try? container.decode(String.self, forKey: key) {
            return Int(stringValue)
        }

        return nil
    }
}

public struct UserEvent: Codable, Identifiable, Sendable {
    public let id: String
    public let userId: String
    public let sequence: Int
    public let family: String
    public let type: String
    public let aggregateType: String
    public let aggregateId: String
    public let payloadVersion: Int
    public let payload: JSONValue
    public let occurredAt: String
    public let createdAt: String

    public init(
        id: String,
        userId: String,
        sequence: Int,
        family: String,
        type: String,
        aggregateType: String,
        aggregateId: String,
        payloadVersion: Int,
        payload: JSONValue,
        occurredAt: String,
        createdAt: String
    ) {
        self.id = id
        self.userId = userId
        self.sequence = sequence
        self.family = family
        self.type = type
        self.aggregateType = aggregateType
        self.aggregateId = aggregateId
        self.payloadVersion = payloadVersion
        self.payload = payload
        self.occurredAt = occurredAt
        self.createdAt = createdAt
    }
}
