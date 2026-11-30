import SwiftUI

struct SplashView: View {
    let restoreFailed: Bool
    let retry: () -> Void
    let changeServer: (() -> Void)?

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color.gaiaCanvasTop,
                    Color.gaiaCanvasBottom
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 18) {
                Text("GAIA")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)

                if restoreFailed {
                    Text("Couldn’t restore your session. Check your connection and try again.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Try again", action: retry)
                        .buttonStyle(.bordered)
                    if let changeServer { SignOutToChangeServerButton(action: changeServer) }
                } else {
                    ProgressView()
                    Text("Restoring your session")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(32)
        }
    }
}
