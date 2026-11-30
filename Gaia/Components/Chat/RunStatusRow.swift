import GaiaSDK
import SwiftUI

struct RunStatusRow: View {
    let run: RunDTO
    var context = RunStatusContext()
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false

    var body: some View {
        Group {
            if isVisible && scenePhase == .active && run.isActive && !context.isSettled(run.id)
                && RunStatusPresentation.timestamp(run.createdAt) != nil {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    status(at: timeline.date)
                }
            } else {
                status(at: .now)
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    private func status(at now: Date) -> some View {
        let label = RunStatusPresentation.label(for: run, context: context)
        let duration = RunStatusPresentation.duration(for: run, now: now, context: context)
        return HStack(alignment: .center, spacing: 4) {
            Circle()
                .fill(dotColor)
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
            Text("\(label) · \(duration)")
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        // Focus reads the current value; the one-second clock is deliberately not a live announcement.
        .accessibilityLabel("Run status: \(label), \(duration)")
        .accessibilityHint("Total time, including queued time and approval waits")
    }

    private var dotColor: Color {
        switch RunStatusPresentation.status(for: run, context: context) {
        case .completed: return .green
        case .failed: return .red
        case .cancelled: return .secondary
        case .queued: return .orange
        case .running: return .primary
        }
    }
}
