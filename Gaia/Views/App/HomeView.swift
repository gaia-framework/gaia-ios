import GaiaSDK
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var appSession: AppSessionStore
    @Environment(\.dynamicTypeSize) private var typeSize
    
    let services: ServiceBundle
    let onOpenNewChat: () -> Void
    let onContinueConversation: (Chat) -> Void
    let onOpenChats: () -> Void
    let onOpenVoiceCall: () -> Void
    let onOpenTranslation: () -> Void
    let onOpenCreate: () -> Void
    let onOpenNotifications: () -> Void
    let onOpenSystemStatus: () -> Void

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())

        switch hour {
        case 5..<12:
            return "Good morning"
        case 12..<18:
            return "Good afternoon"
        default:
            return "Good evening"
        }
    }

    private var headerTitle: String {
        greeting
    }

    private var headerSubtitle: String {
        appSession.isSessionConnected
            ? "Ready when you are."
            : "Reconnecting to GAIA…"
    }

    private var sessionStatusLabel: String {
        appSession.isSessionConnected ? "Online" : "Reconnecting"
    }

    private var sessionStatusIcon: String {
        appSession.isSessionConnected ? "waveform.path.ecg" : "arrow.triangle.2.circlepath"
    }

    private var sessionStatusTint: Color {
        appSession.isSessionConnected ? Color.green : Color.orange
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
        ZStack {
            Color(UIColor.systemGroupedBackground)
                .ignoresSafeArea()

            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: 24) {
                        heroHeader

                        VStack(alignment: .leading, spacing: 18) {
                            primaryActions
                            if geometry.size.width >= 1000 && !typeSize.isAccessibilitySize {
                                wideExploreActions
                            } else {
                                realtimeActions
                                createPrompt
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, geometry.size.width >= 700 ? 28 : 16)
                    .padding(.vertical, 24)
                    .gaiaReadableContent(maxWidth: 1440)
                }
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
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(UIColor.systemGroupedBackground))
    }

    private var primaryActions: some View {
        VStack(alignment: .leading, spacing: 12) {
            homeSectionHeader("Start Here")

            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack(alignment: .top, spacing: 12) {
                        newChatActionCard.frame(minWidth: 240)
                        continueConversationCard.frame(minWidth: 240)
                        chatsActionCard.frame(minWidth: 240)
                    }
                }
                VStack(spacing: 10) {
                    newChatActionCard
                    continueConversationCard
                    chatsActionCard
                }
            }
        }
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

    @ViewBuilder
    private var continueConversationCard: some View {
        if let recentConversation {
            Button {
                onContinueConversation(recentConversation)
            } label: {
                HomeFeatureRow(
                    title: "Continue",
                    subtitle: recentConversation.title,
                    icon: "bubble.left.and.bubble.right.fill",
                    tint: Color.gaiaAccentMint
                )
            }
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

    private var realtimeActions: some View {
        VStack(alignment: .leading, spacing: 12) {
            homeSectionHeader("Realtime")
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack(alignment: .top, spacing: 12) {
                        voiceCallCard.frame(minWidth: 300)
                        translationCard.frame(minWidth: 300)
                    }
                }
                VStack(spacing: 10) {
                    voiceCallCard
                    translationCard
                }
            }
        }
    }

    private var createPrompt: some View {
        VStack(alignment: .leading, spacing: 12) {
            homeSectionHeader("Create")
            createCard
        }
    }

    /// Align related destinations in three equal columns only when they fit.
    /// Compact windows and accessibility text retain the same linear reading order.
    private var wideExploreActions: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                homeSectionHeader("Realtime").gridCellColumns(2)
                homeSectionHeader("Create")
            }
            GridRow {
                voiceCallCard
                translationCard
                createCard
            }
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
                title: "Live Translation", subtitle: "Translate speech with text and audio output",
                icon: "translate", tint: Color.gaiaAccentMint
            )
        }
    }

    private var createCard: some View {
        Button(action: onOpenCreate) {
            HomeFeatureRow(
                title: "Create Library", subtitle: "Assistants, prompts, speech, and media",
                icon: "sparkles", tint: Color.gaiaAccentIndigo
            )
        }
    }

    private func homeSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.gaiaMutedText)
            .textCase(.uppercase)
    }

    private var heroHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            (typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 12))) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(headerTitle)
                        .font(.title2.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(headerSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Button(action: onOpenSystemStatus) {
                    Label(sessionStatusLabel, systemImage: sessionStatusIcon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(sessionStatusTint)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .background(sessionStatusTint.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))) {
                Button(action: onOpenChats) {
                    statusMetric(title: "Chats", value: liveThreadsMetricValue, icon: "bubble.left.and.bubble.right")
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
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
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
                    .background(Color.gaiaIconPlate, in: RoundedRectangle(cornerRadius: 12))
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
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }
}
