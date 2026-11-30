import GaiaSDK
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

struct AddPasskeySheet: View {
    @ObservedObject var viewModel: AccountAccessViewModel
    let onEnrollSuccess: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var nickname = ""
    @State private var enrollmentError: String?

    var body: some View {
        Form {
            Section {
                Text("Add an optional nickname so this passkey is easy to recognize later.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Section("Nickname") {
                TextField("MacBook Pro", text: $nickname)
                    .autocapitalization(.words)
                    .disableAutocorrection(true)
            }
            if let enrollmentError {
                Section {
                    Label(enrollmentError, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                }
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Add Passkey")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
            }

            ToolbarItem(placement: .confirmationAction) {
                Button(viewModel.actionKey == "enroll-passkey" ? "Enrolling…" : "Continue") {
                    Task {
                        enrollmentError = nil
                        viewModel.clearMessages()
                        let enrolled = await viewModel.enrollPasskey(nickname: nickname.trimmedNilIfEmpty)
                        if enrolled {
                            await MainActor.run {
                                onEnrollSuccess()
                            }
                        } else {
                            enrollmentError = viewModel.errorMessage
                        }
                    }
                }
                .disabled(viewModel.actionKey == "enroll-passkey")
            }
        }
    }
}

struct EditPasskeyNicknameSheet: View {
    @ObservedObject var viewModel: AccountAccessViewModel
    let authenticator: UserAuthenticatorSummary
    let displayName: String

    @Environment(\.dismiss) private var dismiss
    @State private var nickname: String
    @State private var saveError: String?

    init(viewModel: AccountAccessViewModel, authenticator: UserAuthenticatorSummary, displayName: String) {
        self.viewModel = viewModel
        self.authenticator = authenticator
        self.displayName = displayName
        _nickname = State(initialValue: authenticator.nickname ?? "")
    }

    var body: some View {
        Form {
            Section {
                Text("Choose a nickname for \(displayName).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Section("Nickname") {
                TextField("Nickname", text: $nickname)
                    .autocapitalization(.words)
                    .disableAutocorrection(true)
            }
            if let saveError {
                Section {
                    Label(saveError, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                }
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Edit Nickname")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
            }

            ToolbarItem(placement: .confirmationAction) {
                Button(viewModel.actionKey == viewModel.editPasskeyActionKey(for: authenticator) ? "Saving…" : "Save") {
                    Task {
                        saveError = nil
                        viewModel.clearMessages()
                        let saved = await viewModel.updatePasskeyNickname(authenticator, nickname: nickname.trimmedNilIfEmpty)
                        if saved {
                            dismiss()
                        } else {
                            saveError = viewModel.errorMessage
                        }
                    }
                }
                .disabled(viewModel.actionKey != nil || nickname.trimmedNilIfEmpty == authenticator.nickname?.trimmedNilIfEmpty)
            }
        }
    }
}

struct TotpSetupSheet: View {
    @ObservedObject var viewModel: AccountAccessViewModel
    let onDismiss: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var verificationCode = ""
    @State private var copiedSecret = false
    @State private var copiedRecoveryCodes = false
    @State private var handoffMessage: String?

    private var isShowingRecoveryCodes: Bool {
        !viewModel.recoveryCodes.isEmpty
    }

    private var isVerifying: Bool {
        viewModel.actionKey == "complete-totp-enrollment"
    }

    var body: some View {
        Form {
            if isShowingRecoveryCodes {
                Section {
                    Label("These recovery codes are only shown once. Save them in a password manager or another offline location before leaving this screen.", systemImage: "exclamationmark.shield.fill")
                        .font(.subheadline)
                }

                Section("Recovery Codes") {
                    ForEach(viewModel.recoveryCodes, id: \.self) { code in
                        Text(code)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                    }

                    Button {
                        UIPasteboard.general.string = viewModel.recoveryCodes.joined(separator: "\n")
                        showCopyFeedback(for: .recoveryCodes)
                    } label: {
                        Label(copiedRecoveryCodes ? "Recovery Codes Copied" : "Copy Recovery Codes", systemImage: copiedRecoveryCodes ? "checkmark.circle.fill" : "doc.on.doc")
                    }
                    .tint(copiedRecoveryCodes ? .green : .accentColor)
                }
            } else if let enrollment = viewModel.totpEnrollment {
                Section {
                    Text("Scan this QR code with the authenticator app you want to use for GAIA, then enter the current 6-digit code to finish setup.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Section("Scan QR Code") {
                    TotpQRCodeCard(payload: enrollment.otpauthUri)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0))

                    Button {
                        openAuthenticatorApp(using: enrollment.otpauthUri)
                    } label: {
                        Label("Open in Authenticator App", systemImage: "arrow.up.forward.app")
                    }

                    Text("Use this on the same phone when you already have an authenticator app installed. If no app opens, copy the secret below or scan the QR code from another device.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    if let handoffMessage {
                        Text(handoffMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Manual Setup") {
                    LabeledContent("Issuer", value: enrollment.issuer)
                    LabeledContent("Account", value: enrollment.accountName)
                    LabeledContent("Secret") {
                        Text(enrollment.secret)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    LabeledContent("Algorithm", value: enrollment.algorithm)
                    LabeledContent("Digits", value: String(enrollment.digits))
                    LabeledContent("Interval", value: "\(enrollment.periodSeconds)s")

                    Button {
                        UIPasteboard.general.string = enrollment.secret
                        showCopyFeedback(for: .secret)
                    } label: {
                        Label(copiedSecret ? "Secret Copied" : "Copy Secret", systemImage: copiedSecret ? "checkmark.circle.fill" : "doc.on.doc")
                    }
                    .tint(copiedSecret ? .green : .accentColor)

                    if copiedSecret {
                        Text("Secret copied. Paste it into any authenticator app that supports manual key entry.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Verify Setup") {
                    TextField("123456 or backup code", text: $verificationCode)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.characters)
                        .disableAutocorrection(true)
                }
            } else {
                Section {
                    Text("Start authenticator app setup again to continue.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(isShowingRecoveryCodes ? "Recovery Codes" : "Authenticator App")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isShowingRecoveryCodes)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(isShowingRecoveryCodes ? "Done" : "Cancel") {
                    closeSheet()
                }
            }

            if !isShowingRecoveryCodes {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Verify") {
                        Task {
                            viewModel.clearMessages()
                            let verified = await viewModel.completeTotpEnrollment(
                                code: verificationCode.trimmingCharacters(in: .whitespacesAndNewlines)
                            )
                            if verified {
                                verificationCode = ""
                            }
                        }
                    }
                    .disabled(isVerifying || verificationCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func closeSheet() {
        viewModel.clearTotpFlow()
        onDismiss()
        dismiss()
    }

    private func openAuthenticatorApp(using otpauthUri: String) {
        guard let url = URL(string: otpauthUri) else {
            handoffMessage = "This authenticator link is invalid. Copy the secret below and add it manually instead."
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }

        openURL(url) { accepted in
            if accepted {
                handoffMessage = "Authenticator app opened. After it saves the entry, come back here and enter the current code to finish setup."
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else {
                handoffMessage = "No installed authenticator app accepted this setup link. Copy the secret below or scan the QR code from another device instead."
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
        }
    }

    private func showCopyFeedback(for target: CopyTarget) {
        handoffMessage = nil
        UINotificationFeedbackGenerator().notificationOccurred(.success)

        switch target {
        case .secret:
            copiedSecret = true
        case .recoveryCodes:
            copiedRecoveryCodes = true
        }

        Task {
            try? await Task.sleep(for: .seconds(2))
            await MainActor.run {
                switch target {
                case .secret:
                    copiedSecret = false
                case .recoveryCodes:
                    copiedRecoveryCodes = false
                }
            }
        }
    }

    private enum CopyTarget {
        case secret
        case recoveryCodes
    }
}

struct AddEmailSignInMethodSheet: View {
    @ObservedObject var viewModel: AccountAccessViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var localError: String?

    var body: some View {
        Form {
            Section {
                Text("Add a GAIA-managed email/password credential to this same account. It must be verified before it becomes usable.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let localError {
                Section {
                    Text(localError)
                        .foregroundStyle(.red)
                }
            }

            Section("Email") {
                TextField("name@example.com", text: $email)
                    .keyboardType(.emailAddress)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
            }

            Section("Password") {
                SecureField("Password", text: $password)
                SecureField("Confirm Password", text: $confirmPassword)
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Add Email Sign-In")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
            }

            ToolbarItem(placement: .confirmationAction) {
                Button("Add") {
                    guard validate() else { return }
                    Task {
                        viewModel.clearMessages()
                        let added = await viewModel.addEmailSignInMethod(email: email, password: password)
                        if added {
                            dismiss()
                        }
                    }
                }
                .disabled(viewModel.actionKey == "add-email-sign-in")
            }
        }
    }

    private func validate() -> Bool {
        guard !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            localError = "Enter an email address."
            return false
        }

        guard password.count >= 8 else {
            localError = "Password must be at least 8 characters long."
            return false
        }

        guard password == confirmPassword else {
            localError = "Passwords must match."
            return false
        }

        localError = nil
        return true
    }
}

struct ChangePasswordSheet: View {
    @ObservedObject var viewModel: AccountAccessViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var localError: String?

    var body: some View {
        Form {
            Section {
                Text("Change the password for your GAIA-managed email sign-in method. Microsoft and Apple passwords remain managed by those identity providers.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let localError {
                Section {
                    Text(localError)
                        .foregroundStyle(.red)
                }
            }

            Section("Current Password") {
                SecureField("Current Password", text: $currentPassword)
            }

            Section("New Password") {
                SecureField("New Password", text: $newPassword)
                SecureField("Confirm New Password", text: $confirmPassword)
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Change Password")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
            }

            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    guard validate() else { return }
                    Task {
                        viewModel.clearMessages()
                        let changed = await viewModel.changePassword(currentPassword: currentPassword, newPassword: newPassword)
                        if changed {
                            dismiss()
                        }
                    }
                }
                .disabled(viewModel.actionKey == "change-password")
            }
        }
    }

    private func validate() -> Bool {
        guard !currentPassword.isEmpty else {
            localError = "Enter your current password."
            return false
        }

        guard newPassword.count >= 8 else {
            localError = "New password must be at least 8 characters long."
            return false
        }

        guard newPassword == confirmPassword else {
            localError = "New password and confirmation must match."
            return false
        }

        localError = nil
        return true
    }
}

struct ChangeAccountEmailSheet: View {
    @ObservedObject var viewModel: AccountAccessViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedEmail = ""
    @State private var currentPassword = ""
    @State private var localError: String?

    var body: some View {
        Form {
            if !viewModel.isAccountEmailChangeAvailable {
                Section {
                    Text("Account email changes require outbound email delivery on this deployment.")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Text("Choose a verified email already linked to this GAIA account. GAIA keeps the current account email until the selected mailbox confirms the change.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let localError {
                Section {
                    Text(localError)
                        .foregroundStyle(.red)
                }
            }

            Section("Verified Linked Email") {
                if eligibleEmails.isEmpty {
                    Text("Link and verify another email-based sign-in method in Account Access first.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Account email", selection: $selectedEmail) {
                        ForEach(eligibleEmails) { candidate in
                            Text(candidate.displayLabel).tag(candidate.email)
                        }
                    }
                    .pickerStyle(.navigationLink)
                }
            }

            Section("Recent Verification") {
                Text("GAIA will first use your recent sign-in. If it is no longer recent, verify with one of the options below.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if selectedCanUsePassword {
                    SecureField("GAIA password (optional)", text: $currentPassword)
                        .textContentType(.password)
                    Text("Use only the password for GAIA email sign-in. Never enter a Google, Microsoft, or Apple password here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("This account does not have a GAIA email password. GAIA will never ask for your Google, Microsoft, or Apple password.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if viewModel.hasPasskeys {
                    Button {
                        viewModel.pendingAccountEmailChangeAddress = normalizedEmail
                        Task {
                            let requested = await viewModel.verifyAccountEmailChangeWithPasskey()
                            if requested {
                                dismiss()
                            }
                        }
                    } label: {
                        Label("Verify with Passkey", systemImage: "person.badge.key.fill")
                    }
                    .disabled(eligibleEmails.isEmpty || viewModel.isAccountEmailPasskeyVerificationInProgress)
                }

                Button {
                    Task {
                        _ = await viewModel.reauthenticateForAccountEmailChange()
                    }
                } label: {
                    Label("Sign In to GAIA Again", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(viewModel.actionKey == "reauthenticate-account-email-change")
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Change Account Email")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
            }

            ToolbarItem(placement: .confirmationAction) {
                Button("Send") {
                    guard validate() else { return }
                    Task {
                        viewModel.clearMessages()
                        let requested = await viewModel.requestAccountEmailChange(
                            newEmail: normalizedEmail,
                            currentPassword: selectedCanUsePassword && !currentPassword.isEmpty
                                ? currentPassword
                                : nil
                        )
                        if requested {
                            dismiss()
                        }
                    }
                }
                .accessibilityLabel("Send Confirmation")
                .disabled(!viewModel.isAccountEmailChangeAvailable || eligibleEmails.isEmpty || viewModel.actionKey == "request-account-email-change")
            }
        }
        .onAppear {
            if !eligibleEmails.contains(where: { $0.email == selectedEmail }) {
                selectedEmail = eligibleEmails.first?.email ?? ""
            }
        }
        .onChange(of: selectedEmail) { _, _ in
            if !selectedCanUsePassword {
                currentPassword = ""
            }
        }
    }

    private var eligibleEmails: [AccountEmailChangeEligibleEmail] {
        viewModel.accountEmailChangeStatus?.eligibleEmails ?? []
    }

    private var normalizedEmail: String {
        selectedEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var selectedCanUsePassword: Bool {
        viewModel.hasVerifiedEmailSignIn
            && eligibleEmails.first(where: { $0.email == normalizedEmail })?.providers.contains("email") == true
    }

    private func validate() -> Bool {
        guard eligibleEmails.contains(where: { $0.email == normalizedEmail }) else {
            localError = "Choose a verified email linked to this account."
            return false
        }
        localError = nil
        return true
    }
}

private struct TotpQRCodeCard: View {
    let payload: String

    var body: some View {
        VStack(spacing: 12) {
            if let image = qrImage {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 220, maxHeight: 220)
                    .padding(16)
                    .background(Color(UIColor.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            } else {
                ContentUnavailableView("QR code unavailable", systemImage: "qrcode")
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var qrImage: UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"

        guard let outputImage = filter.outputImage else {
            return nil
        }

        let scaledImage = outputImage.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = context.createCGImage(scaledImage, from: scaledImage.extent) else {
            return nil
        }

        return UIImage(cgImage: cgImage)
    }
}
