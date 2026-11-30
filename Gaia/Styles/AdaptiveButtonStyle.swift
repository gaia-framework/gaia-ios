import SwiftUI

struct AdaptiveButtonStyle: ViewModifier {
    @Environment(\.colorScheme) var colorScheme

    func body(content: Content) -> some View {
        content
            .background(colorScheme == .dark ? Color.white : Color.black) // Adaptive background
            .foregroundColor(colorScheme == .dark ? Color.black : Color.white) // Adaptive text
            .cornerRadius(10)
            .shadow(color: Color.black.opacity(0.2), radius: 4, x: 0, y: 2)
            .padding(.horizontal, 40)
    }
}
