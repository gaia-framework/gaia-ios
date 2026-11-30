import SwiftUI
import UserNotifications

struct SystemStatusView: View {
    @EnvironmentObject private var appSession: AppSessionStore
    @ObservedObject private var pushNotificationManager = PushNotificationManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    private var sessionTint: Color { appSession.isSessionConnected ? .green : .orange }

    // Recovered connection errors should not hide a separate notification registration error.
    private var sessionIssue: String? {
        guard let message = appSession.lastErrorMessage else { return nil }
        let normalized = message.lowercased()
        let transient = ["socket is not connected", "network connection was lost", "operation could not be completed"]
            .contains { normalized.contains($0) }
        return appSession.isSessionConnected && transient ? nil : message
    }

    private var pushStatusTitle: String {
        if pushNotificationManager.availability == .unavailable { return "Remote push unavailable" }
        switch pushNotificationManager.authorizationStatus {
        case .authorized: return "Allowed"
        case .provisional: return "Quiet notifications allowed"
        case .denied: return "Disabled in Settings"
        case .ephemeral: return "Temporarily allowed"
        case .notDetermined: return "Not set up"
        @unknown default: return "Unknown"
        }
    }

    private var pushStatusDetail: String {
        if pushNotificationManager.availability == .unavailable { return "You can still read notifications from this server in GAIA." }
        switch pushNotificationManager.authorizationStatus {
        case .notDetermined: return "Choose which alerts you want in Notification Preferences."
        case .denied: return "Allow notifications in Settings to receive alerts outside the app."
        default: return "System permission allows alerts. Notification Preferences controls which alerts GAIA sends."
        }
    }

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: appSession.isSessionConnected ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                        .font(.title2).foregroundStyle(sessionTint)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(appSession.isSessionConnected ? "Connected to GAIA" : "Reconnecting to GAIA")
                            .font(.headline)
                        Text(appSession.isSessionConnected
                            ? "This app is connected for account and conversation updates."
                            : "Trying to restore your connection. Check your internet connection if this continues.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 8)
            } footer: {
                Text("Connection status reflects this app's connection, not the health of every GAIA service.")
            }

            if sessionIssue != nil || pushNotificationManager.lastErrorMessage != nil {
                Section("Needs Attention") {
                    if let message = sessionIssue {
                        issueRow("Account updates", message: message)
                    }
                    if let message = pushNotificationManager.lastErrorMessage {
                        issueRow("Notification delivery", message: message)
                    }
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label(pushStatusTitle, systemImage: "bell.badge")
                        .font(.subheadline.weight(.medium))
                    Text(pushStatusDetail).font(.subheadline).foregroundStyle(.secondary)
                }.padding(.vertical, 4)
                LabeledContent("Unread alerts", value: appSession.areNotificationsHydrated ? "\(appSession.unreadNotificationCount)" : "Loading…")
                NavigationLink { NotificationPreferencesView() } label: {
                    Label("Notification Preferences", systemImage: "slider.horizontal.3")
                }
                if pushNotificationManager.availability == .available, pushNotificationManager.authorizationStatus == .denied {
                    Button {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    } label: { Label("Open Settings", systemImage: "arrow.up.forward.app") }
                }
            } header: { Text("Notifications") }

            Section {
                DisclosureGroup("Technical Details") {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Connection diagnostics for troubleshooting.")
                            .font(.caption).foregroundStyle(.secondary)
                        diagnostic("Event sequence", value: appSession.lastSessionSequence.map(String.init) ?? "Not received")
                        diagnostic("Last session event received", value: appSession.lastSessionEventAt?.formatted(date: .abbreviated, time: .shortened) ?? "None received this session")
                        diagnostic("APNs registration", value: pushNotificationManager.deviceTokenHex == nil ? "No device token received" : "Device token received")
                        diagnostic("API address", value: AppConfig.baseURL)
                        if !AppConfig.apiVersion.isEmpty {
                            diagnostic("API version", value: AppConfig.apiVersion)
                        }
                        diagnostic("Installation ID", value: pushNotificationManager.installationId)
                    }.padding(.vertical, 12)
                }
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("System Status")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) {
            if scenePhase == .active { await pushNotificationManager.refreshAuthorizationStatus() }
        }
    }

    private func diagnostic(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func issueRow(_ title: String, message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "exclamationmark.triangle").font(.subheadline.weight(.medium)).foregroundStyle(.orange)
            Text(message).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 4)
    }
}

#Preview {
    NavigationStack {
        SystemStatusView().environmentObject(AppSessionStore())
    }
}
