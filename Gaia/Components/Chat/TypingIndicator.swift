import SwiftUI

struct TypingIndicator: View {
    @State private var animate = false
    
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3) { index in
                Circle()
                    .fill(Color.gray)
                    .frame(width: 8, height: 8)
                    .scaleEffect(animate ? 1.2 : 1.0)
                    .opacity(animate ? 0.5 : 1.0)
                    .animation(
                        Animation.easeInOut(duration: 0.6)
                            .repeatForever()
                            .delay(0.2 * Double(index)),
                        value: animate
                    )
            }
        }
        .padding(.vertical, 15)
        .padding(.horizontal, 15)
        .background(Color(.systemGray6))
        .cornerRadius(15)
        .onAppear {
            animate = true
        }
    }
}

#Preview {
    TypingIndicator()
}
