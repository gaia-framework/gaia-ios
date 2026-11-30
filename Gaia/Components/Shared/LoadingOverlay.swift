import SwiftUI

struct LoadingOverlay: View {
    var backgroundColor: Color = Color.black.opacity(0.4)

    var body: some View {
        backgroundColor
            .edgesIgnoringSafeArea(.all)
        VStack {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle())
                .scaleEffect(2.0)
        }
    }
}

#Preview {
    LoadingOverlay()
}
