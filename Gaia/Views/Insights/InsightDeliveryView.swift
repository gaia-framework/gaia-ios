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

    var body: some View {
        Section {
            LabeledContent("Status", value: stage(delivery.stage))
                .accessibilityIdentifier("insights.delivery.stage")
            if !delivery.events.isEmpty {
                DisclosureGroup {
                    ForEach(Array(delivery.events.enumerated()), id: \.offset) { _, event in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(stage(event.stage)).font(.subheadline.weight(.medium))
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
            } else if item.state == "active" {
                Button("Acknowledge", systemImage: "checkmark.circle") { respond(.acknowledge) }
                    .accessibilityHint("Stop follow-up alerts and keep this insight in your inbox")
                    .accessibilityIdentifier("insights.acknowledge")
            }
            if item.state == "active" {
                protection
                if model.learnOutcomes { outcomes }
            }
        } header: {
            Text("Alert delivery")
        } footer: {
            if item.state == "active", !delivery.acknowledged {
                Text("Acknowledge to stop follow-ups. This keeps the insight in your inbox.")
            }
        }
    }

    @ViewBuilder private var protection: some View {
        if (delivery.canProtect || delivery.protected), let hint = model.deliveryHint {
            Label(hint, systemImage: "info.circle")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if delivery.protected {
            Button("Turn off Always remind me", systemImage: "bell.slash") { respond(.unprotect) }
                .accessibilityIdentifier("insights.unprotect")
        } else if delivery.canProtect && item.assistantId == nil {
            Button("Always remind me", systemImage: "bell.badge") { confirmingProtection = true }
                .accessibilityIdentifier("insights.protect")
                .alert("Always remind me about this?", isPresented: $confirmingProtection) {
                    Button("Always remind me") { respond(.protect) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Give this deadline critical priority and request a due alert under your existing rules and daily limit. This resets acknowledgment and won’t create a task." + (model.deliveryHint.map { "\n\n" + $0 } ?? ""))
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

    private func stage(_ key: String) -> String {
        switch key {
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

    private func respond(_ action: InsightResponseAction) {
        let revision = item.revision
        Task {
            if await model.respondToDelivery(action, revision: revision) { session.invalidateInsights() }
        }
    }
}
