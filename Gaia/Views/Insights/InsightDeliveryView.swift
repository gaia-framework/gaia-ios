import GaiaSDK
import SwiftUI

extension Insight {
    var highlightedPriority: String? {
        switch priority {
        case "important": "Important"
        case "urgent": "Urgent"
        case "critical": "Critical"
        default: urgent ? "Time-sensitive" : nil
        }
    }
}

struct InsightDeliveryView: View {
    let item: Insight
    let delivery: InsightDelivery
    @ObservedObject var model: InsightDetailModel
    @EnvironmentObject private var session: AppSessionStore
    @State private var confirmingProtection = false
    @State private var confirmingSilence = false

    var body: some View {
        Section {
            LabeledContent("Status", value: delivery.statusLabel)
                .accessibilityIdentifier("insights.delivery.stage")
            if !delivery.events.isEmpty {
                DisclosureGroup {
                    ForEach(Array(delivery.timeline.enumerated()), id: \.offset) { _, event in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(InsightDelivery.stageLabel(event.stage)).font(.subheadline.weight(.medium))
                            if !event.detail.isEmpty { Text(verbatim: event.detail).font(.subheadline) }
                            Text(InsightClock.display(event.at)).font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                        .accessibilityElement(children: .combine)
                    }
                } label: {
                    Label(delivery.attempts == 1 ? "Delivery history · 1 attempt" : "Delivery history · \(delivery.attempts) attempts",
                          systemImage: "clock.arrow.circlepath")
                }
                .accessibilityIdentifier("insights.delivery.history")
            } else {
                LabeledContent("Attempts", value: String(delivery.attempts))
            }
            if delivery.acknowledged {
                Label("Acknowledged", systemImage: "checkmark.circle.fill")
            } else if item.state == "active" && delivery.attempts == 0 {
                Button("Stop alerts for this update", systemImage: "bell.slash") { confirmingSilence = true }
                    .accessibilityIdentifier("insights.acknowledge")
                    .alert("Stop alerts for this update?", isPresented: $confirmingSilence) {
                        Button("Stop alerts", role: .destructive) { respond(.acknowledge) }
                        Button(dismissing: "Cancel", role: .cancel)
                    } message: {
                        Text("This marks the update acknowledged across your devices. It stays in your inbox. Any scheduled task stays active.")
                    }
            } else if item.state == "active" {
                Button("Acknowledge", systemImage: "checkmark.circle") { respond(.acknowledge) }
                    .accessibilityHint("Stop follow-up alerts across your devices and keep this insight in your inbox")
                    .accessibilityIdentifier("insights.acknowledge")
            }
            if item.state == "active" {
                protection
                if model.learnOutcomes { outcomes }
            }
        } header: {
            Text("Alert delivery")
        } footer: {
            if item.state == "active", !delivery.acknowledged, delivery.attempts > 0 {
                Text("Acknowledging stops follow-ups across your devices and keeps this update in your inbox.")
            }
        }
    }

    @ViewBuilder private var protection: some View {
        if (delivery.canProtect || delivery.protected), let hint = model.deliveryHint {
            Label(hint, systemImage: "info.circle")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if delivery.protected {
            Button("Remove deadline protection", systemImage: "bell.slash") { respond(.unprotect) }
                .accessibilityIdentifier("insights.unprotect")
        } else if delivery.canProtect && item.assistantId == nil {
            Button("Protect this deadline", systemImage: "bell.badge") { confirmingProtection = true }
                .accessibilityIdentifier("insights.protect")
                .alert("Protect this deadline?", isPresented: $confirmingProtection) {
                    Button("Protect deadline") { respond(.protect) }
                    Button(dismissing: "Cancel", role: .cancel)
                } message: {
                    Text("GAIA can alert you as the deadline approaches, even if you’ve read the update. Quiet hours and alert limits still apply. This won’t create a task." + (model.deliveryHint.map { "\n\n" + $0 } ?? ""))
                }
        }
    }

    private var outcomes: some View {
        Menu {
            Section("Usefulness") {
                feedback(.useful)
                feedback(.alreadyDone)
                feedback(.badTiming)
                feedback(.missed)
            }
            Section("Accuracy") {
                feedback(.accurate)
                feedback(.incorrect)
            }
            Section("Preferred channel") {
                feedback(.preferPush)
                feedback(.preferVoice)
            }
            if delivery.outcome != nil {
                Button("Clear feedback", role: .destructive) { respond(.clearOutcome) }
            }
        } label: {
            LabeledContent("Alert feedback", value: delivery.outcome.map(outcomeLabel) ?? "Rate alert")
        }
        .accessibilityHint("Help GAIA rank future updates. Feedback can’t change permissions.")
        .accessibilityIdentifier("insights.delivery.feedback")
    }

    private func feedback(_ action: InsightResponseAction) -> some View {
        Button(outcomeLabel(action.rawValue)) { respond(action) }
            .disabled(delivery.outcome == action.rawValue)
    }

    private func outcomeLabel(_ key: String) -> String {
        switch InsightResponseAction(rawValue: key) {
        case .useful: "Useful"
        case .alreadyDone: "Already handled"
        case .badTiming: "Bad timing"
        case .missed: "Missed this alert"
        case .accurate: "Accurate"
        case .incorrect: "Incorrect"
        case .preferPush: "Prefer push"
        case .preferVoice: "Prefer voice"
        default: "Feedback saved"
        }
    }

    private func respond(_ action: InsightResponseAction) {
        let revision = item.revision
        Task {
            if await model.respondToDelivery(action, revision: revision) { session.invalidateInsights() }
        }
    }
}

extension InsightDelivery {
    var statusLabel: String { Self.stageLabel(stage) }

    // Rechecking a source can move its timestamp past actions already in the history.
    var timeline: [Event] {
        events.sorted {
            (InsightClock.date($0.at) ?? .distantFuture) < (InsightClock.date($1.at) ?? .distantFuture)
        }
    }

    static func stageLabel(_ key: String) -> String {
        switch key {
        case "detected": "Added to inbox"
        case "verified": "Source checked"
        case "protected": "Deadline protected"
        case "unprotected": "Protection removed"
        case "pending": "Preparing reminder"
        case "scheduled": "Reminder scheduled"
        case "completed": "Reminder completed"
        case "uncertain": "Check Scheduled Tasks"
        case "received": "Received on a device"
        case "accepted": "Accepted by push provider"
        case "created": "In-app notification created"
        case "unavailable": "No active endpoint"
        case "failed": "Push failed"
        case "suppressed": "Push withheld"
        case "voice_offered": "Offered during a call"
        case "acknowledged": "Acknowledged"
        default: key.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
