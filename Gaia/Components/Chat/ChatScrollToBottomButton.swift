import SwiftUI

struct ChatScrollToBottomButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            label
        }
        .buttonStyle(.plain)
        .frame(width: 48, height: 48)
        .contentShape(Circle())
        .accessibilityLabel("Scroll to latest message")
    }

    @ViewBuilder
    private var label: some View {
        let icon = Image(systemName: "arrow.down")
            .font(.system(size: 17, weight: .semibold))
            .frame(width: 40, height: 40)

        if #available(iOS 26.0, *) {
            icon
                .glassEffect(.regular.interactive(), in: Circle())
        } else {
            icon
                .background(.regularMaterial, in: Circle())
        }
    }
}