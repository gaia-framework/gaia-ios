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

    private var ids: [String] {
        var seen = Set<String>()
        return content.compactMap { item in
            guard item.functionName == "prepare_desk_item", item.status == "completed",
                  let raw = item.displayResult?.objectValue,
                  let value = raw["value"]?.objectValue ?? item.displayResult?.objectValue,
                  value["status"]?.stringValue == "pending",
                  let id = value["reviewId"]?.stringValue, UUID(uuidString: id) != nil,
                  seen.insert(id).inserted else { return nil }
            return id
        }
    }

    var body: some View {
        if let open {
            ForEach(ids, id: \.self) { id in
                Button("Review in Desk", systemImage: "tray.full") { open(id) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("desk.reviewLink")
            }
        }
    }
}
