import SwiftUI

struct NotificationPreferencesView: View {
    @EnvironmentObject private var appSession: AppSessionStore

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var push = PushNotificationManager.shared

    private let categories: [(id: String, title: String, subtitle: String)] = [
        ("watchers", "Watchers", "Alerts when your watcher conditions match."),
        ("workflows", "Workflows", "Notifications sent by workflow steps."),
        ("scheduled_tasks", "Scheduled Tasks", "Completions, failures, and cancellations for reminders and scheduled runs."),
        ("security", "Security", "Password changes, passkeys, and other security-sensitive account events."),
        ("account_recovery", "Account Recovery", "Account access recovery approvals and rejections."),
        ("integrations", "Integrations", "Connection, disconnect, and reconnect-required states for linked integrations."),
        ("conversation_responses", "Conversation Responses", "High-signal assistant responses that the product treats like outcome events."),
        ("tool_approvals", "Tool Approvals", "Approval requests that need your decision before a conversation can continue."),
        ("device_rules", "Device Rules", "Connected-device motion, sensor, and rule alerts.")
    ]

    var body: some View {
        List {
            if push.availability == .unavailable {
                ContentUnavailableView("Remote Push Unavailable", systemImage: "bell.slash",
                    description: Text("This server can’t send push notifications to this build of GAIA. You can still read notifications in the app."))
            } else if push.availability == .failed {
                ContentUnavailableView {
                    Label("Couldn’t Check Push Settings", systemImage: "wifi.exclamationmark")
                } actions: {
                    Button("Try Again") { Task { await appSession.refreshNotificationPreferences() } }
                }
            } else if push.availability == .loading {
                ProgressView("Checking push settings…")
            } else if let preferences = appSession.notificationPreferences {
                if push.authorizationStatus == .denied {
                    Section {
                        Button("Open Notification Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                        }
                    } header: {
                        Text("Notifications are off on this device")
                    }
                }
                ForEach(categories, id: \.id) { category in
                    Toggle(isOn: Binding(
                        get: { preferences.categories[category.id]?.push ?? false },
                        set: { enabled in
                            Task {
                                await appSession.updateNotificationChannelPreference(category: category.id, channel: "push", enabled: enabled)
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(category.title)
                            Text(category.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                ContentUnavailableView(
                    "Notification Preferences Unavailable",
                    systemImage: "bell.badge",
                    description: Text("Sign in to manage push notifications for your account.")
                )
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Push Notifications")
        .task(id: scenePhase) {
            if scenePhase == .active { await push.refreshAuthorizationStatus() }
        }
        .refreshable {
            await appSession.refreshNotificationPreferences()
        }
    }
}
