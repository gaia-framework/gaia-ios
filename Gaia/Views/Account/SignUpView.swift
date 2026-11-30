import SwiftUI

struct SignUpView: View {
    @ObservedObject var viewModel: LoginViewModel
    @State private var anchor: UIWindow?
    var onDismiss: (() -> Void)?

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            VStack(spacing: 8) {
                Text("Create Account")
                    .font(.title.bold())

                Text("Use GAIA in your browser to create or sign in to your account.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            Button(action: { viewModel.signInWithBrowser(from: anchor) }) {
                HStack {
                    if viewModel.isBrowserSignInInProgress {
                        ProgressView()
                    }

                    Label(
                        viewModel.isBrowserSignInInProgress ? "Opening GAIA..." : "Continue with GAIA",
                        systemImage: "person.crop.circle.badge.plus"
                    )
                }
                .font(.headline)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 24)

            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 16))
            .controlSize(.large)
            .frame(maxWidth: 360)
            .padding(.horizontal, 24)
            .disabled(viewModel.isBrowserSignInInProgress)

            if viewModel.isBrowserSignInInProgress {
                Button("Cancel sign-in", role: .cancel) {
                    viewModel.cancelBrowserSignIn()
                }
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
        .background(
            PresentationAnchorReader { anchor in
                self.anchor = anchor
            }
            .frame(width: 0, height: 0)
        )
        .alert("Sign-in unavailable", isPresented: $viewModel.showAlert) {
            Button("OK") {
                onDismiss?()
            }
        } message: {
            Text(viewModel.errorMessage ?? "GAIA sign-in could not be completed.")
        }
    }
}
