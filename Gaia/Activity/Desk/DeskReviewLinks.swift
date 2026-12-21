import GaiaSDK
import SwiftUI

private struct OpenDeskReview: EnvironmentKey {
    static let defaultValue: ((String) -> Void)? = nil
}

extension EnvironmentValues {
    var openDeskReview: ((String) -> Void)? {
        get { self[OpenDeskReview.self] }
        set { self[OpenDeskReview.self] = newValue }
    }
}

/// Only tool metadata may point to a review. Ignore message text, markdown links and attachment names.
struct DeskReviewLinks: View {
    let content: [MessageContentItem]
    @Environment(\.openDeskReview) private var open

    static func reviewIDs(in content: [MessageContentItem]) -> [String] {
        var seen = Set<UUID>()
        return content.compactMap { item in
            guard item.type == "tool_invocation", item.functionName == "prepare_desk_item", item.status == "completed",
                  let raw = item.displayResult?.objectValue,
                  let value = raw["value"] == nil ? raw : raw["value"]?.objectValue,
                  value["status"]?.stringValue == "pending",
                  let id = value["reviewId"]?.stringValue, let uuid = UUID(uuidString: id),
                  seen.insert(uuid).inserted else { return nil }
            return uuid.uuidString.lowercased()
        }
    }

    var body: some View {
        if let open {
            let ids = Self.reviewIDs(in: content)
            ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                let label = ids.count == 1 ? "Review in Desk" : "Review in Desk · \(index + 1) of \(ids.count)"
                Button(label, systemImage: "tray.full") { open(id) }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens the saved request for your review.")
                    .accessibilityIdentifier("desk.reviewLink")
            }
        }
    }
}
