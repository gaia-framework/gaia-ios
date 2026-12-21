import GaiaSDK
import SwiftUI

private struct OpenDeskReview: EnvironmentKey {
    static let defaultValue: ((String?) -> Void)? = nil
}

extension EnvironmentValues {
    var openDeskReview: ((String?) -> Void)? {
        get { self[OpenDeskReview.self] }
        set { self[OpenDeskReview.self] = newValue }
    }
}

/// A receipt only identifies the destination. Desk fetches the latest revision for the current owner.
struct DeskReceipt: Identifiable {
    let reviewID: String?
    let title: String
    var id: String { reviewID ?? "mail" }

    init?(_ item: MessageContentItem) {
        guard item.type == "tool_invocation", item.status == "completed",
              let raw = item.displayResult?.objectValue else { return nil }
        let legacy = item.functionName == "prepare_desk_item"
        guard let value = raw["value"]?.objectValue ?? (legacy && raw["value"] == nil ? raw : nil) else { return nil }
        if Self.isMailCheck(item.functionName, result: value) {
            reviewID = nil
            title = "Manage mail checks"
            return
        }
        let completed = item.functionName == "prepare_desk_action" && value["status"] == .string("completed")
        guard completed || value["status"] == .string("pending"),
              let key = value[legacy ? "reviewId" : "deskReviewId"]?.stringValue,
              key.utf8.count == 36, let uuid = UUID(uuidString: key) else { return nil }
        if !legacy {
            guard item.functionName == "prepare_desk_mail" || item.functionName == "prepare_desk_action",
                  case .number(let revision) = value["deskRevision"], revision > 0,
                  revision <= 9_007_199_254_740_991, revision.rounded() == revision else { return nil }
        }
        reviewID = uuid.uuidString.lowercased()
        title = completed ? "Open in Desk" : "Review in Desk"
    }

    private static func isMailCheck(_ name: String?, result: [String: JSONValue]) -> Bool {
        switch name {
        case "list_mail_tracking":
            return result["followUps"]?.arrayValue != nil && result["briefings"]?.arrayValue != nil
        case "cancel_mail_tracking":
            return result["cancelled"] == .bool(true)
        case "schedule_mail_briefing", "track_mail_reply":
            let status = name == "track_mail_reply" ? "waiting" : "scheduled"
            guard let id = result["id"]?.stringValue, UUID(uuidString: id) != nil else { return false }
            return result["status"] == .string(status)
        default:
            return false
        }
    }
}

struct DeskReviewLinks: View {
    let content: [MessageContentItem]
    @Environment(\.openDeskReview) private var open

    static func receipts(in content: [MessageContentItem]) -> [DeskReceipt] {
        var seen = Set<String>()
        return content.compactMap(DeskReceipt.init).filter { seen.insert($0.id).inserted }
    }

    static func reviewIDs(in content: [MessageContentItem]) -> [String] {
        receipts(in: content).compactMap(\.reviewID)
    }

    var body: some View {
        if let open {
            let receipts = Self.receipts(in: content)
            ForEach(Array(receipts.enumerated()), id: \.element.id) { index, receipt in
                let suffix = receipts.count == 1 ? "" : " · \(index + 1) of \(receipts.count)"
                Button(receipt.title + suffix, systemImage: receipt.reviewID == nil ? "clock" : "tray.full") {
                    open(receipt.reviewID)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityHint(receipt.reviewID == nil ? "Opens your mail settings in Desk." : "Opens the latest saved version.")
                .accessibilityIdentifier("desk.reviewLink")
            }
        }
    }
}
