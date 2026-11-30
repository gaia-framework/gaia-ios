import SwiftUI
import WidgetKit

struct GaiaQuickActionsEntry: TimelineEntry {
    let date: Date
}

struct GaiaQuickActionsProvider: TimelineProvider {
    func placeholder(in context: Context) -> GaiaQuickActionsEntry {
        GaiaQuickActionsEntry(date: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (GaiaQuickActionsEntry) -> Void) {
        completion(GaiaQuickActionsEntry(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<GaiaQuickActionsEntry>) -> Void) {
        completion(Timeline(entries: [GaiaQuickActionsEntry(date: Date())], policy: .never))
    }
}

struct GaiaQuickActionsWidgetEntryView: View {
    let entry: GaiaQuickActionsEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color(red: 0.26, green: 0.45, blue: 1.0)))

                Text("GAIA")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }

            Link(destination: URL(string: "gaiaai://new-chat")!) {
                HStack(spacing: 8) {
                    Image(systemName: "text.cursor")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Text("Ask anything")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemBackground))
                )
            }

            HStack(spacing: 10) {
                quickActionLink(
                    title: "Call",
                    icon: "headphones",
                    destination: "gaiaai://voice-call",
                    tint: Color(red: 0.04, green: 0.62, blue: 0.78)
                )

                quickActionLink(
                    title: "Camera",
                    icon: "camera.fill",
                    destination: "gaiaai://camera-chat",
                    tint: Color(red: 0.99, green: 0.61, blue: 0.16)
                )
            }
        }
        .containerBackground(Color(uiColor: .systemBackground), for: .widget)
    }

    private func quickActionLink(title: String, icon: String, destination: String, tint: Color) -> some View {
        Link(destination: URL(string: destination)!) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tint.opacity(0.14))
            )
        }
    }
}

struct GaiaQuickActionsWidget: Widget {
    // Keep the registered kind stable for existing widget configurations.
    let kind = "GaiaAIQuickActionsWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: GaiaQuickActionsProvider()) { entry in
            GaiaQuickActionsWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("GAIA")
        .description("Start a chat, voice call, or camera chat.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct GaiaWidgetsBundle: WidgetBundle {
    var body: some Widget {
        GaiaQuickActionsWidget()
    }
}
