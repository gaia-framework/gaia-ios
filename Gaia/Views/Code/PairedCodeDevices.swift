import AuthenticationServices
import GaiaSDK
import SwiftUI

/// The device list belongs to the Assistant account. A successful sign-in changes
/// the authority, so no approval is replayed across that boundary.
struct PairedCodeDevices: View {
    let api: CodeSessionsClient
    let address: String?
    let services: ServiceBundle?
    let authority: UUID

    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var devices = [PairedCodeDevice]()
    @State private var account: CurrentUser?
    @State private var policy: CodeDevicePolicy?
    @State private var anchor: ASPresentationAnchor?
    @State private var busy = false
    @State private var message: String?
    @State private var generation = UUID()
    @State private var confirming: PairedCodeDevice?
    @State private var permanent = Set<String>()

    private var active: Bool {
        phase == .active && authority == OAuthCredentialState.shared.currentAuthority
    }

    var body: some View {
        NavigationStack {
            List {
                if active {
                    Section {
                        if let account {
                            Text(verbatim: account.email ?? account.name ?? account.id).privacySensitive()
                        }
                        if let address { Text(verbatim: address).font(.footnote.monospaced()).privacySensitive() }
                        if services?.authService.serverProfile != nil {
                            Button("Sign in again", systemImage: "person.badge.key") { Task { await signIn() } }
                                .disabled(account == nil || anchor == nil || busy)
                        }
                    } footer: {
                        Text("Approval and verification need a recent sign-in. After signing in, reopen Paired devices and confirm the action.")
                    }
                    if busy { ProgressView("Updating devices…") }
                    if let message { Text(message).foregroundStyle(.secondary) }
                    if devices.isEmpty && !busy && message == nil {
                        Text("No paired devices.")
                    }
                    ForEach(devices) { device in
                        deviceRow(device).disabled(busy)
                    }
                }
            }
            .navigationTitle("Paired devices")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }.disabled(busy)
                }
            }
            .refreshable { await load() }
            .background { PresentationAnchorReader { anchor = $0 } }
            .confirmationDialog("Remove \(confirming.map(displayName) ?? "this device")?", isPresented: Binding(
                get: { confirming != nil }, set: { if !$0 { confirming = nil } }
            ), titleVisibility: .visible, presenting: confirming) { device in
                Button("Remove device", role: .destructive) { Task { await update(device, removing: true) } }
            } message: { device in
                Text("This ends access for \(displayName(device)). A task already running can continue.")
            }
        }
        .task(id: phase) {
            if active { await load() }
            else {
                generation = UUID()
                busy = false
                devices = []
                confirming = nil
                permanent = []
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gaiaAuthorizationChanged)) { _ in
            if authority != OAuthCredentialState.shared.currentAuthority { dismiss() }
        }
    }

    private func displayName(_ device: PairedCodeDevice) -> String {
        if let label = device.label, !label.isEmpty { return label }
        if let expiry = device.expiration {
            return "temporary connection ending \(expiry.formatted(date: .abbreviated, time: .standard))"
        }
        return "temporary connection"
    }

    nonisolated static func platformName(_ platform: String) -> String {
        switch platform {
        case "ios": "iOS"
        case "ipados": "iPadOS"
        case "macos": "macOS"
        case "android": "Android"
        case "windows": "Windows"
        case "web": "Web"
        default: platform
        }
    }

    @ViewBuilder private func deviceRow(_ device: PairedCodeDevice) -> some View {
        Section {
            Label(device.label ?? "Temporary connection", systemImage: device.trusted ? "checkmark.shield" : "desktopcomputer")
                .font(.headline)
            if let platform = device.platform { LabeledContent("Platform", value: Self.platformName(platform)) }
            if let last = device.lastUse { LabeledContent("Last used", value: last.formatted()) }
            if let expiry = device.expiration {
                LabeledContent(device.pending ? "Approve by" : "Expires", value: expiry.formatted())
            } else if device.untilRemoved == true {
                Text("Until removed")
            }
            if device.pending, let code = device.verificationCode {
                Text("Approve only if the server, device and these six digits match your GAIA Code screen.")
                Text(verbatim: code).font(.title2.monospacedDigit()).privacySensitive()
                    .accessibilityLabel(Text(verbatim: code.map(String.init).joined(separator: " ")))
                if let policy, !permanent.contains(device.id) {
                    Text("Expires after \(policy.idleDays) days of inactivity.").font(.footnote)
                }
                if device.canStayUntilRemoved == true && device.platform != "web" {
                    Toggle("Stay signed in until removed", isOn: Binding(
                        get: { permanent.contains(device.id) }, set: { value in
                            if value { permanent.insert(device.id) } else { permanent.remove(device.id) }
                        }))
                }
                Button("Codes match, approve device") { Task { await update(device, removing: false) } }
                    .accessibilityIdentifier("code.approveDevice")
            } else if device.trusted {
                Button("Verify again") { Task { await update(device, removing: false) } }
                    .accessibilityIdentifier("code.verifyDevice")
            }
            Button("Remove \(displayName(device))", role: .destructive) { confirming = device }
        } header: {
            let approvedLabel = device.trusted ? "Trusted" : "Temporary"
            Text(device.pending ? "Awaiting approval" : approvedLabel)
        }
    }

    private func load() async {
        guard !busy, active else { return }
        let request = UUID()
        generation = request
        busy = true
        message = nil
        permanent = []
        defer { if generation == request { busy = false } }
        do {
            let entries = try await api.pairedDevices()
            guard active, generation == request, !Task.isCancelled else { return }
            devices = entries
            let user = try? await services?.userService.getMe()
            guard active, generation == request, !Task.isCancelled else { return }
            account = user
            if let address, let endpoint = URL(string: address), entries.contains(where: \.pending) {
                let result = try? await CodeWorkspaceClient.devicePolicy(endpoint: endpoint)
                guard active, generation == request, !Task.isCancelled else { return }
                policy = result
            }
        } catch {
            guard active, generation == request else { return }
            devices = []
            message = "Couldn’t load paired devices. Check your access and try again."
        }
    }

    private func update(_ device: PairedCodeDevice, removing: Bool) async {
        guard active, !busy, devices.contains(where: { $0.id == device.id }) else { return }
        let request = generation
        busy = true
        defer { if generation == request { busy = false } }
        do {
            let entries: [PairedCodeDevice]
            if removing { entries = try await api.removeDevice(device) }
            else { entries = try await api.approveDevice(device, untilRemoved: permanent.contains(device.id)) }
            guard active, generation == request else { return }
            devices = entries
            permanent.remove(device.id)
            message = removing ? "Device removed." : "Confirmed. Return to GAIA Code to reconnect."
        } catch {
            guard active, generation == request else { return }
            message = removing
                ? "Removal wasn’t confirmed. Refresh before trying again."
                : "Approval wasn’t confirmed. Check the code and sign in again, then refresh."
        }
    }

    private func signIn() async {
        guard active, !busy, let services, let anchor, let account else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await services.authService.signInWithBrowser(presentationAnchor: anchor, requiringAccount: account.id)
            dismiss()
        } catch { message = "Sign in with the same account to continue." }
    }
}
