import SwiftUI

struct WhiteButtonStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color.white) // Always white background
            .foregroundColor(.black) // Always black text
            .cornerRadius(10)
            .shadow(color: Color.black.opacity(0.2), radius: 4, x: 0, y: 2)
            .padding(.horizontal, 40)
    }
}
