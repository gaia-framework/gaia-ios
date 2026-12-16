import GaiaSDK
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var appSession: AppSessionStore
    @Environment(\.dynamicTypeSize) private var typeSize

    let services: ServiceBundle
    let activity: ActivitySummary?
    let onOpenActivity: () -> Void
    let onOpenNewChat: () -> Void
    let onContinueConversation: (Chat) -> Void
    let onOpenChats: () -> Void
    let onOpenVoiceCall: () -> Void
    let onOpenTranslation: () -> Void
    let onOpenCreate: () -> Void
    let onOpenNotifications: () -> Void
    let onOpenSystemStatus: () -> Void

    private func greeting(at date: Date) -> String {
        let hour = Calendar.current.component(.hour, from: date)

        switch hour {
        case 5..<12:
            return "Good morning"
        case 12..<18:
            return "Good afternoon"
        default:
            return "Good evening"
        }
    }

    private var sessionStatusLabel: String {
        appSession.isSessionConnected ? "Online" : "Reconnecting"
    }

    private var sessionStatusIcon: String {
        appSession.isSessionConnected ? "waveform.path.ecg" : "arrow.triangle.2.circlepath"
    }

    private var sessionStatusTint: Color {
        appSession.isSessionConnected ? Color.gaiaAccentMint : Color.gaiaAccentAmber
    }

    private var liveThreadsMetricValue: String {
        appSession.areConversationSummariesHydrated ? "\(appSession.conversations.count)" : "..."
    }

    private var unreadAlertsMetricValue: String {
        appSession.areNotificationsHydrated ? "\(appSession.unreadNotificationCount)" : "..."
    }

    private var recentConversation: Chat? {
        appSession.conversations.first
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 760 && typeSize <= .xLarge
            ScrollView {
                VStack(spacing: 20) {
                    heroHeader
                    if let activity, activity.active > 0 || activity.needsYou > 0 {
                        Button(action: onOpenActivity) {
                            HomeFeatureRow(
                                title: "Activity",
                                subtitle: activity.needsYou > 0 ? "\(activity.needsYou) awaiting your decision"
                                    : "\(activity.active) in progress",
                                icon: "list.bullet.rectangle",
                                tint: activity.needsYou > 0 ? Color.gaiaAccentAmber : Color.gaiaAccentBlue
                            )
                        }
                        .buttonStyle(.plain)
                        .background(Color.gaiaSurfacePrimary, in: RoundedRectangle(cornerRadius: 20))
                        .accessibilityIdentifier("activity.home")
                    }
                    let layout = wide
                        ? AnyLayout(HStackLayout(alignment: .top, spacing: 20))
                        : AnyLayout(VStackLayout(spacing: 20))
                    layout {
                        actionGroup("Conversations") {
                            newChatActionCard
                            if let recentConversation {
                                rowDivider
                                continueConversationCard(recentConversation)
                            }
                            rowDivider
                            chatsActionCard
                        }
                        actionGroup("Explore") {
                            voiceCallCard
                            rowDivider
                            translationCard
                            rowDivider
                            createCard
                        }
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, wide ? 28 : 16)
                .padding(.vertical, 16)
                .gaiaReadableContent(maxWidth: 1080)
            }
        }
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: onOpenNewChat) {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("New chat")
                .help("New chat")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(UIColor.systemGroupedBackground))
    }

    private func actionGroup<Content: View>(_ title: String, @ViewBuilder rows: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: rows)
                .background(Color.gaiaSurfacePrimary, in: RoundedRectangle(cornerRadius: 20))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rowDivider: some View {
        Divider().padding(.leading, typeSize.isAccessibilitySize ? 16 : 66)
    }

    private var newChatActionCard: some View {
        Button(action: onOpenNewChat) {
            HomeFeatureRow(
                title: "New Chat",
                subtitle: "Ask GAIA anything",
                icon: "square.and.pencil",
                tint: Color.gaiaAccentBlue
            )
        }
    }

    private func continueConversationCard(_ conversation: Chat) -> some View {
        Button {
            onContinueConversation(conversation)
        } label: {
            HomeFeatureRow(
                title: "Continue",
                subtitle: conversation.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "Latest conversation" : conversation.title,
                icon: "bubble.left.and.bubble.right.fill",
                tint: Color.gaiaAccentMint
            )
        }
    }

    private var chatsActionCard: some View {
        Button(action: onOpenChats) {
            HomeFeatureRow(
                title: "Chats",
                subtitle: "Browse conversations",
                icon: "message.fill",
                tint: Color.gaiaAccentIndigo
            )
        }
    }

    private var voiceCallCard: some View {
        Button(action: onOpenVoiceCall) {
            HomeFeatureRow(
                title: "Voice Call", subtitle: "Talk with GAIA",
                icon: "headphones", tint: Color.gaiaAccentCyan
            )
        }
    }

    private var translationCard: some View {
        Button(action: onOpenTranslation) {
            HomeFeatureRow(
                title: "Live Translation", subtitle: "Translate speech to text or audio",
                icon: "translate", tint: Color.gaiaAccentMint
            )
        }
    }

    private var createCard: some View {
        Button(action: onOpenCreate) {
            HomeFeatureRow(
                title: "Create", subtitle: "Assistants, prompts and media",
                icon: "sparkles", tint: Color.gaiaAccentIndigo
            )
        }
    }

    private var heroHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            (typeSize > .xLarge
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 12))) {
                TimelineView(.everyMinute) { context in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(greeting(at: context.date))
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)
                        Text(context.date, format: .dateTime.weekday(.wide).month(.wide).day())
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if typeSize <= .xLarge { Spacer(minLength: 0) }
                Button(action: onOpenSystemStatus) {
                    Label(sessionStatusLabel, systemImage: sessionStatusIcon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(sessionStatusTint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(minHeight: 44)
                        .background(sessionStatusTint.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens system status")
                .help("Open system status")
            }

            (typeSize > .xLarge ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))) {
                Button(action: onOpenChats) {
                    statusMetric(title: liveThreadsMetricValue == "1" ? "Chat" : "Chats",
                                 value: liveThreadsMetricValue, icon: "bubble.left.and.bubble.right")
                }
                .accessibilityLabel("Open conversations")
                .accessibilityValue(liveThreadsMetricValue)
                Button(action: onOpenNotifications) {
                    statusMetric(title: "Unread", value: unreadAlertsMetricValue, icon: "bell")
                }
                .accessibilityLabel("Open notifications")
                .accessibilityValue(unreadAlertsMetricValue)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(Color.gaiaSurfacePrimary, in: RoundedRectangle(cornerRadius: 20))
    }

    private func statusMetric(title: String, value: String, icon: String) -> some View {
        HStack(spacing: 8) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: icon).foregroundStyle(.secondary)
            }
            (typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(spacing: 8))) {
                Text(value)
                    .monospacedDigit()
                    .fontWeight(.semibold)
                    .fixedSize(horizontal: true, vertical: true)
                Text(title)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if !typeSize.isAccessibilitySize {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct HomeFeatureRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let subtitle: String
    let icon: String
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: icon)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if !typeSize.isAccessibilitySize {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        .contentShape(Rectangle())
    }
}
