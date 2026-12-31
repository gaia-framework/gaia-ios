import AuthenticationServices
import SwiftUI

struct LoginView: View {
    @ObservedObject var viewModel: LoginViewModel
    @State private var anchor: UIWindow?
    @Binding var showServerPicker: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { geometry in
            // Balance asymmetric reserved regions (for example Duo's inner
            // display) so the sign-in group stays visually centered without
            // placing controls underneath the system's bars.
            ScrollView {
                signInContent
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .padding(.leading, max(0, geometry.safeAreaInsets.trailing - geometry.safeAreaInsets.leading))
            .padding(.trailing, max(0, geometry.safeAreaInsets.leading - geometry.safeAreaInsets.trailing))
        }
        .background(Color(uiColor: .systemBackground))
        .background(
            PresentationAnchorReader { anchor in
                self.anchor = anchor
            }
            .frame(width: 0, height: 0)
        )
        .sheet(isPresented: $showServerPicker) {
            if ProcessInfo.processInfo.isiOSAppOnMac && !dynamicTypeSize.isAccessibilitySize {
                ServerConnectionForm(viewModel: viewModel, fitsMacWindow: true)
                    .presentationSizing(.form.fitted(horizontal: false, vertical: true))
            } else if horizontalSizeClass == .compact {
                ServerConnectionForm(viewModel: viewModel)
                    .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
            } else if dynamicTypeSize.isAccessibilitySize {
                ServerConnectionForm(viewModel: viewModel)
                    .presentationSizing(.page)
            } else {
                ServerConnectionForm(viewModel: viewModel)
                    .presentationSizing(.form)
            }
        }
        .alert("Sign-in unavailable", isPresented: $viewModel.showAlert) {
            Button(dismissing: "OK", role: .cancel)
        } message: {
            Text(viewModel.errorMessage ?? "GAIA sign-in could not be completed.")
        }
    }

    private var signInContent: some View {
        VStack(spacing: 24) {
            VStack(spacing: 8) {
                Text("GAIA")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)

                if ServerProfile.isSelectable {
                    if let server = viewModel.selectedServer {
                        VStack(spacing: 3) {
                            Text("Selected server")
                                .font(.caption)
                            Text(verbatim: server.websiteDisplayAddress)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Selected server")
                        .accessibilityValue(Text(verbatim: server.frontend.absoluteString))
                        .accessibilityIdentifier("login.selectedServer")
                    } else {
                        Text("You’ll need the web address for your GAIA server.")
                    }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 360)
            .padding(.horizontal, 24)

            if ServerProfile.isSelectable && viewModel.selectedServer == nil {
                primaryButton("Connect to a server", systemImage: "server.rack") { showServerPicker = true }
                    .accessibilityIdentifier("login.server")
            } else {
                signInButton
            }
            if viewModel.isBrowserSignInInProgress {
                Button("Cancel sign-in", role: .cancel) { viewModel.cancelBrowserSignIn() }
            } else if ServerProfile.isSelectable && viewModel.selectedServer != nil {
                Button { showServerPicker = true } label: {
                    Text("Change server").frame(minHeight: 44)
                }
                .accessibilityIdentifier("login.server")
            }
        }
    }

    private var signInButton: some View {
        primaryButton(
            viewModel.isBrowserSignInInProgress ? "Signing in…" : "Sign in to GAIA",
            systemImage: "person.crop.circle.badge.checkmark",
            showsProgress: viewModel.isBrowserSignInInProgress
        ) {
            viewModel.signInWithBrowser(from: anchor)
        }
        .disabled(viewModel.isBrowserSignInInProgress)
    }

    private func primaryButton(
        _ title: LocalizedStringKey,
        systemImage: String,
        showsProgress: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                if showsProgress {
                    ProgressView().accessibilityHidden(true)
                }
                Label(title, systemImage: systemImage)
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
    }
}

private struct ServerConnectionForm: View {
    @ObservedObject var viewModel: LoginViewModel
    var fitsMacWindow = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var addressFocused: Bool
    @State private var address = ""
    @State private var candidate: ServerProfile?
    @State private var error: String?
    @State private var working = false
    @State private var operation: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                if let candidate {
                    Section {
                        addressRow("GAIA website", url: candidate.frontend, identifier: "server.website")
                        if !candidate.websiteHandlesSignIn {
                            addressRow("Account server", url: candidate.issuer, identifier: "server.issuer")
                        }
                        Button("Edit address") {
                            self.candidate = nil
                            error = nil
                            addressFocused = true
                        }
                        .disabled(working)
                    } footer: {
                        if candidate.websiteHandlesSignIn {
                            Text("This website also handles sign-in.")
                                .accessibilityIdentifier("server.sharedSignIn")
                        } else {
                            Text("You use GAIA at the website. The account server signs you in to the app.")
                        }
                    }
                } else {
                    Section {
                        TextField("https://chat.example.org", text: $address)
                            .focused($addressFocused)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.continue)
                            .accessibilityLabel("Server address")
                            .onSubmit(submit)
                            .onChange(of: address) { _, _ in error = nil }
                            .onAppear { addressFocused = true }
                    } header: {
                        Text("Server address")
                    } footer: {
                        if let error {
                            Label(error, systemImage: "exclamationmark.circle")
                                .foregroundStyle(.red)
                        } else {
                            Text("Enter the address you use to open GAIA in your browser.")
                        }
                    }
                    .disabled(working)
                }
                if working {
                    ProgressView(candidate == nil ? "Finding server…" : "Verifying server…")
                }
            }
            .id(candidate != nil)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        operation?.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(candidate == nil ? "Continue" : "Connect", action: submit)
                        .disabled(working || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .frame(idealHeight: fitsMacWindow ? macSheetHeight : nil)
        .onDisappear { operation?.cancel() }
    }

    private var macSheetHeight: CGFloat {
        guard let candidate else { return 280 }
        return candidate.websiteHandlesSignIn ? 330 : 420
    }

    private var navigationTitle: LocalizedStringKey {
        if dynamicTypeSize.isAccessibilitySize { return candidate == nil ? "Connect" : "Review" }
        return candidate == nil ? "Connect to GAIA" : "Review server"
    }

    private func addressRow(_ title: LocalizedStringKey, url: URL, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(verbatim: url.absoluteString)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: url.absoluteString))
        .accessibilityIdentifier(identifier)
    }

    private func submit() {
        guard !working, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        addressFocused = false
        working = true
        error = nil
        operation = Task {
            defer { working = false }
            do {
                if let candidate {
                    try await candidate.verifyIssuer()
                    try Task.checkCancellation()
                    try viewModel.selectServer(candidate)
                    dismiss()
                } else {
                    let profile = try await ServerProfile.discoveryCandidate(address)
                    try Task.checkCancellation()
                    candidate = profile
                }
            } catch where !Task.isCancelled {
                if error is DecodingError {
                    self.error = "This address didn’t return GAIA connection settings. Check that it opens your GAIA website."
                } else {
                    self.error = error.localizedDescription
                }
                candidate = nil
            } catch { /* A cancelled lookup must not replace the current server choice. */ }
        }
    }
}
