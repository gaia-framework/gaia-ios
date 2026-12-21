import GaiaSDK
import SwiftUI

/// All review fields come from the same frozen payload as the approval decision.
struct WorkspaceApprovalPreview: View {
    let approvalID: String
    let call: RunApprovalGatedToolCall
    let arguments: RunApprovalDisplayArguments

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let error = call.approvalPreviewError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            } else if let value = arguments.value.objectValue {
                if let review = call.mailTrackingReview {
                    MailSchedulePreview(approvalID: approvalID, callID: call.id, review: review)
                } else if call.calendarReview != nil {
                    calendar(value)
                } else {
                    mail(value)
                }
            }
            DisclosureGroup("Full request details") {
                VStack(alignment: .leading, spacing: 10) {
                    field("Request", call.summary)
                    field("Tool", call.toolName)
                    field("Request hash", call.toolArgumentsHash)
                    if let review = call.calendarReview {
                        Text(verbatim: review.text)
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                    ApprovalArgumentsView(
                        displayArguments: arguments,
                        title: "Exact request",
                        copyAccessibilityLabel: "Copy exact request as JSON",
                        showFullValues: true
                    )
                }
                .padding(.top, 8)
            }
        }
        .font(.subheadline)
    }

    @ViewBuilder private func mail(_ value: [String: JSONValue]) -> some View {
        field("From", value["senderAccount"]?.objectValue?["email"]?.stringValue)
        ForEach(["to", "cc", "bcc"], id: \.self) { key in
            let addresses = value[key]?.arrayValue?.compactMap(\.stringValue) ?? []
            if !addresses.isEmpty {
                field(key == "to" ? "To" : key.capitalized, addresses.joined(separator: "\n"))
            }
        }
        field("Subject", value["subject"]?.stringValue, empty: "No subject")
        field("Message", value["body"]?.stringValue, empty: "Empty message")
        if let attachments = value["attachments"]?.arrayValue, !attachments.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Attachments (\(attachments.count))").font(.caption).foregroundStyle(.secondary)
                ForEach(attachments.indices, id: \.self) { index in
                    if let attachment = attachments[index].objectValue {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: attachment["name"]?.stringValue ?? "")
                                if case .number(let size) = attachment["size"] {
                                    Text(verbatim: "\(attachment["mimeType"]?.stringValue ?? "") · \(size.formatted()) bytes")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: "paperclip").foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func calendar(_ value: [String: JSONValue]) -> some View {
        let before = value["before"]?.objectValue ?? [:]
        let changes = value["changes"]?.objectValue ?? [:]
        let isRSVP = value["operation"]?.stringValue == "respond"
        field("Event", before["title"]?.stringValue ?? changes["summary"]?.stringValue)
        if isRSVP, let response = changes["responseStatus"]?.stringValue {
            field("Your response", Self.responseLabel(response))
        }
        field("Account", value["accountEmail"]?.stringValue)
        field("Calendar", value["calendarName"]?.stringValue)
        if let scope = value["occurrenceScope"]?.stringValue {
            field("Applies to", scope == "series" ? "Entire series" : "This occurrence")
        } else if changes["recurrence"] != nil {
            field("Applies to", "New recurring series")
        } else if !before.isEmpty {
            field("Applies to", "Single appointment")
        }
        if let start = before["start"], let end = before["end"] {
            field("Original start", readable(start, key: "start"))
            field("Original end", readable(end, key: "end"))
        }
        if let people = before["attendees"], changes["attendees"] == nil, people.arrayValue?.isEmpty == false {
            field("Attendees", readable(people, key: "attendees"))
        }
        if let policy = value["sendUpdates"]?.stringValue {
            if isRSVP {
                field("Notify organizer", ["all": "Yes", "none": "No", "externalOnly": "Only if external"][policy])
            } else {
                field("Send updates to", ["all": "All attendees", "externalOnly": "External attendees only", "none": "Nobody"][policy])
            }
        }
        let order = ["summary", "start", "end", "location", "attendees", "description", "recurrence",
                     "reminders", "isReminderOn", "reminderMinutesBeforeStart", "comment"]
        ForEach(order.filter { changes[$0] != nil && ($0 != "summary" || !before.isEmpty) }, id: \.self) { key in
            if let change = changes[key] { field(changeLabel(key), readable(change, key: key), empty: "Cleared") }
        }
        if !before.isEmpty {
            DisclosureGroup("Original event") {
                ApprovalArgumentsView(displayArguments: .init(value: .object(before), redactions: [], collapsed: []), title: "Before", showFullValues: true)
            }
        }
    }

    private func changeLabel(_ key: String) -> String {
        switch key {
        case "summary": "New event title"
        case "isReminderOn": "Reminder enabled"
        case "reminderMinutesBeforeStart": "Reminder (minutes before)"
        default: key.capitalized
        }
    }

    private func readable(_ value: JSONValue, key: String) -> String {
        if let text = value.stringValue { return text }
        if ["start", "end"].contains(key), let fields = value.objectValue {
            if let day = fields["date"]?.stringValue { return key == "end" ? "\(day) (exclusive)" : "\(day) (all day)" }
            if let time = fields["dateTime"]?.stringValue {
                var lines = [displayTime(time)]
                if let zone = fields["timeZone"]?.stringValue { lines.append("Time zone: " + zone) }
                if let original = fields["originalTimeZone"]?.stringValue { lines.append("Original provider time zone: " + original) }
                return lines.joined(separator: "\n")
            }
        }
        if key == "reminders", let reminder = value.objectValue {
            if reminder["useDefault"]?.boolValue == true { return "Use calendar defaults" }
            if let overrides = reminder["overrides"]?.arrayValue {
                if overrides.isEmpty { return "None" }
                return overrides.map { item in
                    guard let reminder = item.objectValue,
                          let method = reminder["method"]?.stringValue,
                          case .number(let minutes) = reminder["minutes"] else { return item.inlineDescription }
                    return "\(method == "email" ? "Email" : "Notification") · \(minutes.formatted()) min before"
                }.joined(separator: "\n")
            }
        }
        if key == "attendees", let attendees = value.arrayValue {
            if attendees.isEmpty { return "None" }
            return attendees.map { entry in
                guard let details = entry.objectValue, let email = details["email"]?.stringValue else {
                    return entry.stringValue ?? entry.inlineDescription
                }
                var parts = [email]
                if details["optional"]?.boolValue == true { parts.append("Optional") }
                if details["organizer"]?.boolValue == true { parts.append("Organizer") }
                if details["self"]?.boolValue == true { parts.append("You") }
                if let response = (details["response"] ?? details["responseStatus"])?.stringValue, response != "organizer" {
                    parts.append(Self.responseLabel(response))
                }
                return parts.joined(separator: " · ")
            }.joined(separator: "\n")
        }
        return value.prettyPrintedDescription ?? value.inlineDescription
    }

    private static func responseLabel(_ value: String) -> String {
        switch value {
        case "accepted": "Accepted"
        case "tentative", "tentativelyAccepted": "Tentative"
        case "declined": "Declined"
        case "needsAction", "notResponded", "none": "Awaiting response"
        default: value
        }
    }

    private func displayTime(_ source: String) -> String {
        // Format in the supplied offset, including during a daylight-saving fold.
        // Keep fractional precision verbatim when the provider supplied it.
        guard !source.contains("."), let instant = ISO8601DateFormatter().date(from: source) else { return source }
        let offset = source.hasSuffix("Z") ? "+00:00" : String(source.suffix(6))
        let parts = offset.dropFirst().split(separator: ":")
        guard parts.count == 2, let hours = Int(parts[0]), let minutes = Int(parts[1]),
              let zone = TimeZone(secondsFromGMT: (offset.hasPrefix("-") ? -1 : 1) * (hours * 3600 + minutes * 60))
        else { return source }
        var format = Date.FormatStyle(date: .abbreviated, time: .standard)
        format.timeZone = zone
        let local = instant.formatted(format)
        return local + " (UTC" + offset + ")"
    }

    @ViewBuilder private func field(_ title: String, _ value: String?, empty: String? = nil) -> some View {
        if let value, !value.isEmpty || empty != nil {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value.isEmpty ? (empty ?? "") : value)
                    .textSelection(.enabled)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
