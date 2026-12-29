import GaiaSDK
import SwiftUI

struct AccountAccessView: View {
    private enum Row: Hashable { case identityVerification, error, success }

    private enum Sheet: Identifiable {
        case addPasskey
        case manageTotp
        case addEmail
        case changeAccountEmail
        case changePassword
        case editPasskey(UserAuthenticatorSummary)

        var id: String {
            switch self {
            case .addPasskey:
                return "add-passkey"
            case .manageTotp:
                return "manage-totp"
            case .addEmail:
                return "add-email"
            case .changeAccountEmail:
                return "change-account-email"
            case .changePassword:
                return "change-password"
            case .editPasskey(let authenticator):
                return "edit-passkey-\(authenticator.id)"
            }
        }
    }

    let services: ServiceBundle

    @StateObject private var viewModel: AccountAccessViewModel
    @State private var activeSheet: Sheet?
    @State private var expandedPasskeyID: UserAuthenticatorSummary.ID?
    @State private var expandedAccountID: UserIdentitySummary.ID?
    @State private var pendingUnlinkIdentity: UserIdentitySummary?
    @State private var pendingPasskeyRemoval: UserAuthenticatorSummary?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    init(services: ServiceBundle) {
        self.services = services
        _viewModel = StateObject(wrappedValue: AccountAccessViewModel(
            userService: services.userService, authService: services.authService
        ))
    }

    private var passkeys: [UserAuthenticatorSummary] {
        (viewModel.currentUser?.authenticators ?? []).filter { $0.type == "webauthn" }
    }

    private var signInMethods: [UserIdentitySummary] {
        (viewModel.currentUser?.identities ?? []).filter { isFirstPartyProvider($0.provider) }
    }

    private var externalAccounts: [UserIdentitySummary] {
        (viewModel.currentUser?.identities ?? []).filter { isExternalProvider($0.provider) }
    }

    private var auditOnlyIdentities: [UserIdentitySummary] {
        (viewModel.currentUser?.identities ?? []).filter {
            !isFirstPartyProvider($0.provider) && !isExternalProvider($0.provider)
        }
    }

    private var currentUserName: String {
        normalizedIdentityValue(viewModel.currentUser?.name, fallback: "Name not set")
    }

    private var currentUserEmail: String {
        normalizedIdentityValue(viewModel.currentUser?.email, fallback: "Email unavailable")
    }

    var body: some View {
        ScrollViewReader { proxy in
            accountList
                .onChange(of: viewModel.pendingIdentityAction != nil) { _, isPending in
                    if isPending { proxy.scrollTo(Row.identityVerification, anchor: .center) }
                }
                .onChange(of: viewModel.errorMessage) { _, message in
                    if message != nil { proxy.scrollTo(Row.error, anchor: .top) }
                }
                .onChange(of: viewModel.successMessage) { _, message in
                    if message != nil { proxy.scrollTo(Row.success, anchor: .top) }
                }
        }
    }

    private var accountList: some View {
        List {
            Section {
                summaryCard
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
            }

            if let successMessage = viewModel.successMessage {
                Section {
                    bannerCard(
                        title: "Updated",
                        message: successMessage,
                        tint: .green,
                        systemImage: "checkmark.circle.fill"
                    )
                    .id(Row.success)
                }
            }

            if let errorMessage = viewModel.errorMessage {
                Section {
                    bannerCard(
                        title: "Action required",
                        message: errorMessage,
                        tint: .orange,
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .id(Row.error)
                }
            }

            if let pending = viewModel.pendingIdentityAction, viewModel.hasPasskeys {
                let provider = pending.verifiedProvider
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(provider == nil ? "Verify your identity" : "Passkey verified")
                            .font(.headline)

                        Text(identityLinkingAssuranceMessage(for: pending))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Button {
                            Task {
                                if let url = await viewModel.continuePendingIdentityAction() {
                                    openURL(url)
                                }
                            }
                        } label: {
                            actionChip(
                                title: provider.map { "Continue with \(providerDisplayName($0.rawValue))" } ?? "Verify with Passkey",
                                systemImage: provider == nil ? "person.badge.key.fill" : "arrow.right",
                                tint: .blue,
                                isLoading: viewModel.isPasskeyVerificationInProgress
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.isPasskeyVerificationInProgress || viewModel.actionKey != nil)
                    }
                    .padding(.vertical, 6)
                    .id(Row.identityVerification)
                }
            }

            if viewModel.pendingTotpManagementAction != nil && viewModel.hasPasskeys {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Fresh verification required")
                            .font(.headline)

                        Text(totpManagementAssuranceMessage(for: viewModel.pendingTotpManagementAction))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Button {
                            Task {
                                _ = await viewModel.verifyPendingTotpManagementActionWithPasskey()
                                if viewModel.hasPendingRecoveryCodes {
                                    activeSheet = .manageTotp
                                }
                            }
                        } label: {
                            actionChip(
                                title: "Verify with Passkey",
                                systemImage: "person.badge.key.fill",
                                tint: .blue,
                                isLoading: viewModel.isTotpPasskeyVerificationInProgress
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 6)
                }
            }

            accountEmailSection
            signInMethodsSection
            passkeysSection
            totpSection
            externalAccountsSection

            if !auditOnlyIdentities.isEmpty {
                Section("SYSTEM AND AUDIT IDENTITIES") {
                    ForEach(auditOnlyIdentities) { identity in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(providerDisplayName(identity.provider))
                                .font(.headline)
                            Text(accountDisplayValue(identity))
                                .font(.subheadline)
                            Text(secondaryIdentityValue(identity))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.automatic)
        .background(
            PresentationAnchorReader { anchor in
                viewModel.setPresentationAnchor(anchor)
            }
            .frame(width: 0, height: 0)
        )
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Account Access")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.refresh()
        }
        .refreshable {
            await viewModel.refresh()
        }
        .onChange(of: scenePhase) {
            guard scenePhase == .active else {
                return
            }

            Task {
                await viewModel.refreshAfterExternalReturnIfNeeded()
            }
        }
        .sheet(item: $activeSheet) { sheet in
            NavigationStack {
                switch sheet {
                case .addPasskey:
                    AddPasskeySheet(viewModel: viewModel) {
                        activeSheet = nil
                    }
                case .manageTotp:
                    TotpSetupSheet(viewModel: viewModel) {
                        activeSheet = nil
                    }
                case .addEmail:
                    AddEmailSignInMethodSheet(viewModel: viewModel)
                case .changeAccountEmail:
                    ChangeAccountEmailSheet(viewModel: viewModel)
                case .changePassword:
                    ChangePasswordSheet(viewModel: viewModel)
                case .editPasskey(let authenticator):
                    EditPasskeyNicknameSheet(viewModel: viewModel, authenticator: authenticator, displayName: passkeyActionName(authenticator))
                }
            }
            .presentationDetents([.medium, .large])
        }
        .alert("Unlink account?", isPresented: pendingUnlinkBinding, presenting: pendingUnlinkIdentity) { identity in
            Button("Unlink", role: .destructive) {
                Task {
                    _ = await viewModel.unlink(identity)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingUnlinkIdentity = nil
            }
        } message: { identity in
            Text(unlinkConfirmationMessage(for: identity, among: viewModel.currentUser?.identities ?? []))
        }
        .alert("Remove passkey?", isPresented: pendingPasskeyRemovalBinding, presenting: pendingPasskeyRemoval) { authenticator in
            Button("Remove", role: .destructive) {
                Task {
                    await viewModel.removePasskey(authenticator)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingPasskeyRemoval = nil
            }
        } message: { authenticator in
            Text("Remove \(passkeyActionName(authenticator)) from your GAIA account? This passkey will no longer work for GAIA sign-in or protected account actions.")
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Account Access")
                .font(.title2.weight(.bold))

            Text("Manage passkeys, sign-in methods, and linked accounts for your GAIA account.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 3) {
                Text("Signed in as")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Text(currentUserName)
                    .font(.headline)
                Text(currentUserEmail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Current signed-in GAIA account, \(currentUserName), \(currentUserEmail)")

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { accountCounts }
                VStack(alignment: .leading, spacing: 6) { accountCounts }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var accountCounts: some View {
        infoChip(passkeys.count == 1 ? "1 passkey" : "\(passkeys.count) passkeys", systemImage: "person.badge.key")
        infoChip(signInMethods.count == 1 ? "1 sign-in method" : "\(signInMethods.count) sign-in methods", systemImage: "person.crop.circle.badge.checkmark")
        infoChip(externalAccounts.count == 1 ? "1 external account" : "\(externalAccounts.count) external accounts", systemImage: "link")
    }

    private func normalizedIdentityValue(_ value: String?, fallback: String) -> String {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return fallback
        }

        return value
    }

    private var accountEmailSection: some View {
        Section("ACCOUNT EMAIL") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    providerIcon(systemImage: "envelope.badge.shield.half.filled")

                    VStack(alignment: .leading, spacing: 4) {
                        Text(currentUserEmail)
                            .font(.headline)
                        Text("Your verified GAIA contact and recovery address. Linked provider emails do not change it automatically.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 0)
                }

                if viewModel.isLoading && viewModel.accountEmailChangeStatus == nil {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Checking account email options...")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else if let pending = viewModel.accountEmailChangeStatus, pending.isPending {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Waiting for confirmation", systemImage: "clock.badge.exclamationmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                        if let email = pending.email {
                            metricRow(title: "Pending address", value: maskedEmail(email))
                        }
                        if let expiresAt = pending.expiresAt {
                            metricRow(title: "Expires", value: formatLinkedDate(expiresAt))
                        }
                        Text("Open the link sent to the new mailbox. This app will update after it returns to the foreground or you pull to refresh.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        if !pending.isAvailable {
                            Text("Account email changes require outbound email delivery on this deployment. You can still cancel this pending request.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }

                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            HStack(spacing: 10) {
                                Button {
                                    Task { await viewModel.resendAccountEmailChange() }
                                } label: {
                                    actionChip(
                                        title: resendButtonTitle(pending, at: context.date),
                                        systemImage: "paperplane",
                                        tint: .blue,
                                        isLoading: viewModel.actionKey == "resend-account-email-change"
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(!pending.isAvailable || !canResend(pending, at: context.date))

                                Button {
                                    Task { await viewModel.cancelAccountEmailChange() }
                                } label: {
                                    actionChip(
                                        title: "Cancel",
                                        systemImage: "xmark",
                                        tint: .red,
                                        isLoading: viewModel.actionKey == "cancel-account-email-change"
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else if viewModel.isAccountEmailChangeAvailable {
                    Button {
                        activeSheet = .changeAccountEmail
                    } label: {
                        actionChip(
                            title: "Change Account Email",
                            systemImage: "pencil",
                            tint: .blue,
                            isLoading: false
                        )
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("Account email changes require outbound email delivery on this deployment.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 8)
        }
    }

    private func maskedEmail(_ email: String) -> String {
        let parts = email.split(separator: "@", maxSplits: 1).map(String.init)
        guard parts.count == 2, let first = parts[0].first else {
            return "Email pending"
        }
        return "\(first)***@\(parts[1])"
    }

    private func canResend(_ status: AccountEmailChangeStatus, at date: Date) -> Bool {
        guard let value = status.resendAvailableAt,
              let availableAt = accountTimestamp(value) else {
            return true
        }
        return availableAt <= date
    }

    private func resendButtonTitle(_ status: AccountEmailChangeStatus, at date: Date) -> String {
        guard let value = status.resendAvailableAt,
              let availableAt = accountTimestamp(value) else {
            return "Resend"
        }
        let remaining = max(0, Int(ceil(availableAt.timeIntervalSince(date))))
        return remaining > 0 ? "Resend in \(remaining)s" : "Resend"
    }

    private func passkeyActionName(_ passkey: UserAuthenticatorSummary) -> String {
        let name = passkeyLabel(passkey)
        guard let distinction = passkeyDistinction(passkey, among: passkeys) else { return name }
        return "\(name) (\(distinction))"
    }

    private var passkeysSection: some View {
        Section {
            ForEach(passkeys) { passkey in
                passkeyRow(passkey)
            }

            Button(passkeys.isEmpty ? "Add passkey" : "Add another passkey", systemImage: "plus") {
                activeSheet = .addPasskey
            }
            .accessibilityIdentifier("account.passkey.add")
        } header: {
            accountSectionHeader("Passkeys", status: passkeys.isEmpty ? "Not enrolled" : "\(passkeys.count) enrolled")
        } footer: {
            Text("Use passkeys to approve sensitive account actions and to sign in when your server supports it.")
        }
        .disabled(viewModel.actionKey != nil || viewModel.isPasskeyVerificationInProgress)
    }

    @ViewBuilder
    private func passkeyRow(_ passkey: UserAuthenticatorSummary) -> some View {
        let expanded = expandedPasskeyID == passkey.id
        credentialDisclosure(expanded: expanded, action: {
            expandedPasskeyID = expanded ? nil : passkey.id
        }) {
            Text(passkeyLabel(passkey))
                .font(.body.weight(.medium))
            Text(passkeyDistinction(passkey, among: passkeys)
                 ?? passkey.lastUsedAt.map { "Last used \(formatLinkedDate($0))" }
                 ?? "Not yet used")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("account.passkey." + passkey.id)

        if expanded {
            passkeyDetails(passkey)
            Button("Edit nickname", systemImage: "pencil") {
                activeSheet = .editPasskey(passkey)
            }
            .accessibilityIdentifier("account.passkey.edit." + passkey.id)
            Button(viewModel.actionKey == viewModel.removePasskeyActionKey(for: passkey) ? "Removing passkey…" : "Remove passkey", systemImage: "trash", role: .destructive) {
                pendingPasskeyRemoval = passkey
            }
            .accessibilityIdentifier("account.passkey.remove." + passkey.id)
        }
    }

    private func passkeyDetails(_ passkey: UserAuthenticatorSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            badge("Active", tint: .green)
            if let nickname = passkey.nickname?.trimmedNilIfEmpty {
                metricRow(title: "Nickname", value: nickname)
            }
            metricRow(title: "Recognized as", value: recognizedPasskeyLabel(passkey) ?? "Generic passkey")
            metricRow(title: "Storage", value: passkeyStorageLabel(passkey))
            Text(passkeyDescription(passkey))
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let transports = passkey.transports, !transports.isEmpty {
                metricRow(title: "Connection", value: transports.map(formatTransport).formatted(.list(type: .and)))
            }
            metricRow(title: "Added", value: formatLinkedDate(passkey.createdAt))
            metricRow(title: "Last used", value: passkey.lastUsedAt.map(formatLinkedDate) ?? "Not yet used")
        }
        .padding(.vertical, 4)
    }

    private var signInMethodsSection: some View {
        ForEach(SignInMethodProvider.allCases) { provider in
            signInMethodSection(provider)
        }
    }

    private var totpSection: some View {
        Section("AUTHENTICATOR APP") {
            if let status = viewModel.totpStatus {
                totpContent(status)
            } else if viewModel.isLoading {
                ProgressView("Checking authenticator app status…")
            } else {
                Text("Couldn’t check authenticator app status.")
                Button("Try Again") {
                    Task { await viewModel.refresh() }
                }
            }
        }
    }

    private func totpContent(_ status: TotpStatusResponse) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                providerIcon(systemImage: "lock.shield.fill")

                VStack(alignment: .leading, spacing: 4) {
                    Text("Authenticator App")
                        .font(.headline)
                    Text("Add time-based one-time passwords for sign-in protection, then store the recovery codes somewhere offline and safe.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                if !viewModel.isTotpEnabledOnServer {
                    badge("Unavailable", tint: .orange)
                } else {
                    badge(
                        viewModel.isTotpEnabledForUser ? "Enabled" : "Not set up",
                        tint: viewModel.isTotpEnabledForUser ? .green : .secondary
                    )
                }
            }

            let coverage: String = if !viewModel.isTotpEnabledOnServer {
                "This GAIA environment is not currently offering authenticator app verification to mobile clients."
            } else if viewModel.isTotpEnabledForUser {
                "Required after your primary sign-in when the backend challenges for authenticator verification."
            } else {
                "Finish sign-in first, then set up an authenticator app here to protect future logins on this account."
            }
            metricRow(
                title: "Coverage",
                value: coverage
            )

            let recoveryCodes: String = if !status.enrolled {
                if status.backupCodesEnabled {
                    "Available after setup"
                } else {
                    "Disabled by server"
                }
            } else if status.backupCodesEnabled {
                "\(status.backupCodesRemaining) remaining"
            } else {
                "Not available"
            }
            metricRow(
                title: "Recovery Codes",
                value: recoveryCodes
            )

            if status.enrolled, let verifiedAt = status.verifiedAt {
                metricRow(title: "Verified", value: formatLinkedDate(verifiedAt))
            } else if status.enrolled, let createdAt = status.createdAt {
                metricRow(title: "Created", value: formatLinkedDate(createdAt))
            }

            if !viewModel.isTotpEnabledOnServer {
                Text("Authenticator app setup is currently disabled by the server configuration.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if viewModel.isTotpEnabledForUser {
                HStack(spacing: 10) {
                    Button {
                        Task {
                            let regenerated = await viewModel.regenerateTotpRecoveryCodes()
                            if regenerated {
                                activeSheet = .manageTotp
                            }
                        }
                    } label: {
                        actionChip(
                            title: "Regenerate Recovery Codes",
                            systemImage: "arrow.clockwise",
                            tint: .blue,
                            isLoading: viewModel.actionKey == "regenerate-totp-recovery-codes"
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task {
                            _ = await viewModel.disableTotp()
                        }
                    } label: {
                        actionChip(
                            title: "Disable",
                            systemImage: "minus.circle.fill",
                            tint: .red,
                            isLoading: viewModel.actionKey == "disable-totp"
                        )
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Button {
                    Task {
                        let started = await viewModel.startTotpEnrollment()
                        if started {
                            activeSheet = .manageTotp
                        }
                    }
                } label: {
                    actionChip(
                        title: "Set Up Authenticator App",
                        systemImage: "plus",
                        tint: .blue,
                        isLoading: viewModel.actionKey == "start-totp-enrollment"
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 8)
    }

    private var externalAccountsSection: some View {
        ForEach(ExternalAccountProvider.allCases) { provider in
            externalAccountSection(provider)
        }
    }

    private func signInMethodSection(_ provider: SignInMethodProvider) -> some View {
        let identities = signInMethods.filter { $0.provider == provider.rawValue }

        return Section {
            linkedIdentityRows(identities)
            if provider == .email {
                Button {
                    activeSheet = identities.isEmpty ? .addEmail : .changePassword
                } label: {
                    Label(identities.isEmpty ? "Set up email sign-in" : "Change password",
                          systemImage: identities.isEmpty ? "plus" : "key")
                }
            } else if let identityProvider = provider.identityProvider {
                linkAccountButton(identityProvider, title: identities.isEmpty ? "Link \(provider.title) account" : "Link another \(provider.title) account")
            }
        } header: {
            accountSectionHeader("\(provider.title) sign-in", status: identities.isEmpty ? nil : "\(identities.count) linked")
        }
    }

    private func externalAccountSection(_ provider: ExternalAccountProvider) -> some View {
        let identities = externalAccounts.filter { $0.provider == provider.rawValue }

        return Section {
            linkedIdentityRows(identities)
            if identities.isEmpty {
                linkAccountButton(provider.identityProvider, title: "Link \(provider.title) account")
            }
        } header: {
            accountSectionHeader(provider.title, status: identities.isEmpty ? nil : "\(identities.count) linked")
        } footer: {
            Text(provider.description)
        }
    }

    private func accountSectionHeader(_ title: String, status: String?) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        return layout {
            Text(title)
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer()
            }
            if let status {
                Text(status)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func linkAccountButton(_ provider: IdentityLinkProvider, title: String) -> some View {
        Button {
            Task { _ = await viewModel.beginLinking(provider) }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                if viewModel.actionKey == viewModel.linkActionKey(for: provider) {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "plus")
                }
                Text(title)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(viewModel.actionKey != nil || viewModel.isPasskeyVerificationInProgress)
        .accessibilityIdentifier("account.link." + provider.rawValue)
    }

    private func linkedIdentityRows(_ identities: [UserIdentitySummary]) -> some View {
        ForEach(identities) { identity in
            linkedIdentityRow(identity, showAccountID: identity.needsAccountID(among: identities))
        }
    }

    @ViewBuilder
    private func linkedIdentityRow(_ identity: UserIdentitySummary, showAccountID: Bool) -> some View {
        let expanded = expandedAccountID == identity.id
        credentialDisclosure(expanded: expanded, action: {
            expandedAccountID = expanded ? nil : identity.id
        }) {
            linkedIdentityLabel(identity, showAccountID: showAccountID)
        }
        .accessibilityIdentifier("account.identity." + identity.provider + "." + identity.id)

        if expanded {
            linkedIdentityDetails(identity)
            if identity.provider != "email" {
                Button("Unlink account", role: .destructive) {
                    pendingUnlinkIdentity = identity
                }
                .accessibilityLabel("Unlink " + identity.linkedAccountLabel)
                .accessibilityIdentifier("account.unlink." + identity.id)
                .disabled(viewModel.actionKey != nil || viewModel.isPasskeyVerificationInProgress)
            }
        }
    }

    @ViewBuilder
    private func linkedIdentityLabel(_ identity: UserIdentitySummary, showAccountID: Bool) -> some View {
        Text(identity.linkedAccountLabel)
            .font(.body.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
        if let name = identity.providerDisplayName?.trimmedNilIfEmpty, name != identity.linkedAccountLabel {
            Text(name).font(.subheadline).foregroundStyle(.secondary)
        }
        if showAccountID {
            Text(identity.providerUserId).font(.caption).foregroundStyle(.secondary)
        }
        if identity.verifiedAt == nil {
            Text("Unverified").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func linkedIdentityDetails(_ identity: UserIdentitySummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let username = identity.providerUsername?.trimmedNilIfEmpty,
               username != identity.linkedAccountLabel, username != identity.providerDisplayName {
                metricRow(title: "Username", value: username)
            }
            if let email = identity.email?.trimmedNilIfEmpty, email != identity.linkedAccountLabel,
               email != identity.providerDisplayName, email != identity.providerUsername {
                metricRow(title: "Email", value: email)
            }
            metricRow(title: "Account ID", value: identity.providerUserId)
                .textSelection(.enabled)
            metricRow(title: "Added", value: formatLinkedDate(identity.createdAt))
            if let verified = identity.verifiedAt {
                metricRow(title: "Verified", value: formatLinkedDate(verified))
            } else if identity.provider == "email" {
                Text("Verify this email address before using it to sign in.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func credentialDisclosure<Content: View>(expanded: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> Content) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3, content: label)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .accessibilityHint(expanded ? "Hides details" : "Shows details")
    }

    private func bannerCard(title: String, message: String, tint: Color, systemImage: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .font(.title3)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    private func metricRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.primary)
        }
    }

    private func providerIcon(systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.secondary)
            .frame(width: 40, height: 40)
            .background(Color(UIColor.tertiarySystemFill), in: Circle())
    }

    private func infoChip(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            Text(title)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(UIColor.tertiarySystemFill), in: Capsule(style: .continuous))
    }

    private func badge(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(tint.opacity(0.14), in: Capsule(style: .continuous))
    }

    private func actionChip(title: String, systemImage: String, tint: Color, isLoading: Bool) -> some View {
        HStack(spacing: 8) {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
            }

            Text(title)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(tint.opacity(0.14), in: Capsule(style: .continuous))
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var pendingUnlinkBinding: Binding<Bool> {
        Binding(
            get: { pendingUnlinkIdentity != nil },
            set: { isPresented in
                if !isPresented {
                    pendingUnlinkIdentity = nil
                }
            }
        )
    }

    private var pendingPasskeyRemovalBinding: Binding<Bool> {
        Binding(
            get: { pendingPasskeyRemoval != nil },
            set: { isPresented in
                if !isPresented {
                    pendingPasskeyRemoval = nil
                }
            }
        )
    }
}
