import GaiaSDK
import SwiftUI

private struct MailTrackingServiceKey: EnvironmentKey {
    static let defaultValue: IntegrationService? = nil
}

extension EnvironmentValues {
    var mailTrackingService: IntegrationService? {
        get { self[MailTrackingServiceKey.self] }
        set { self[MailTrackingServiceKey.self] = newValue }
    }
}

/// A cancellation contains just a type and ID. Match it to the signed-in owner's current schedule
/// before allowing either the chat button or the fixed voice controls to submit the decision.
struct VerifiedMailSchedule: Hashable, Sendable {
    let serviceID: ObjectIdentifier
    let authority: UUID
    let approvalID: String
    let callID: String
    let type: MailTrackingReview.Schedule
    let id: String

    init(service: IntegrationService, approvalID: String, callID: String, type: MailTrackingReview.Schedule, id: String) {
        serviceID = ObjectIdentifier(service)
        authority = service.apiClient.authorizationGeneration
        self.approvalID = approvalID
        self.callID = callID
        self.type = type
        self.id = id
    }
}

struct VerifiedMailSchedules: PreferenceKey {
    static let defaultValue = Set<VerifiedMailSchedule>()
    static func reduce(value: inout Set<VerifiedMailSchedule>, nextValue: () -> Set<VerifiedMailSchedule>) {
        value.formUnion(nextValue())
    }
}

extension PendingRunApproval {
    func canApprove(verified: Set<VerifiedMailSchedule>, service: IntegrationService?) -> Bool {
        guard status == .pending, approvalPreviewError == nil else { return false }
        return gatedToolCalls.allSatisfy { call in
            guard case .cancel(let type, let id) = call.mailTrackingReview else { return true }
            guard let service else { return false }
            return verified.contains(.init(service: service, approvalID: approvalRequestId,
                                           callID: call.id, type: type, id: id))
        }
    }

    var mailTrackingButtonTitle: String? {
        guard gatedToolCalls.count == 1, let review = gatedToolCalls.first?.mailTrackingReview else { return nil }
        switch review {
        case .briefing: return "Schedule briefing"
        case .followUp: return "Track reply"
        case .cancel(let type, _): return type == .briefing ? "Stop briefing" : "Stop follow-up"
        }
    }
}

struct MailSchedulePreview: View {
    let approvalID: String
    let callID: String
    let review: MailTrackingReview
    @Environment(\.mailTrackingService) private var service

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch review {
            case .briefing(let account, let time, let weekdays, let hours):
                field("Mailbox", mailbox(account.provider, account.accountID))
                field("Check at", DeskMailTime.clock(time) + " · " + account.zoneName)
                field("Repeat", weekdays ? "Weekdays" : "Every day")
                field("Count unread messages", "Last \(hours) hours")
            case .followUp(let account, let email, let deadline, let utc, let messageID, let version):
                field("Mailbox", mailbox(account.provider, account.accountID))
                field("Waiting for", email)
                field("Deadline", DeskMailTime.timestamp(deadline, in: account.zone))
                field("Exact time (UTC)", utc)
                field("Sent message ID", messageID)
                field("Message version", version)
            case .cancel(let type, let id):
                field("Stop checking", type == .briefing ? "Inbox briefing" : "Reply follow-up")
                if let service {
                    let target = VerifiedMailSchedule(service: service, approvalID: approvalID,
                                                      callID: callID, type: type, id: id)
                    ScheduleLookup(target: target, client: service.apiClient.desk).id(target)
                } else {
                    Text("Open Desk to check this schedule.").foregroundStyle(.secondary)
                }
                field("Schedule ID", id)
            }
            Label("This changes your private checks. No email will be sent.", systemImage: "lock")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

private func mailbox(_ provider: DeskProvider, _ id: String) -> String {
    (provider == .google ? "Gmail" : "Outlook") + " · " + id
}

private struct ScheduleLookup: View {
    let target: VerifiedMailSchedule
    let client: DeskClient
    @State private var detail: String?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let detail {
                Text(verbatim: detail)
                    .preference(key: VerifiedMailSchedules.self, value: [target])
            } else if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                Button("Check again") { attempt += 1 }.buttonStyle(.bordered)
            } else {
                ProgressView("Checking your current schedule…")
            }
        }
        .task(id: attempt) {
            error = nil
            detail = nil
            do {
                let match = try await lookup()
                guard !Task.isCancelled else { return }
                if let match {
                    detail = match
                } else {
                    error = "This schedule is no longer available. Reject this request and review your schedules in Desk."
                }
            } catch {
                if !Task.isCancelled { self.error = "Couldn’t verify this schedule. Check your connection and try again." }
            }
        }
    }

    private func lookup() async throws -> String? {
        switch target.type {
        case .briefing:
            let items = try await client.mailBriefings()
            guard let item = items.first(where: { $0.id == target.id }) else { return nil }
            return [mailbox(item.provider, item.providerAccountId), item.weekdaysOnly ? "Weekdays" : "Every day",
                    DeskMailTime.clock(item.localTime), item.timeZone, "Last \(item.lookbackHours) hours"].joined(separator: " · ")
        case .followUp:
            let items = try await client.mailFollowUps()
            guard let item = items.first(where: { $0.id == target.id }) else { return nil }
            return [mailbox(item.provider, item.providerAccountId), item.expectedEmail,
                    DeskMailTime.timestamp(item.dueAt, in: item.timeZone), item.dueAt].joined(separator: " · ")
        }
    }
}
