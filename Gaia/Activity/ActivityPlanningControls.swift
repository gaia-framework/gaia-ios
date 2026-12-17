import GaiaSDK
import SwiftUI

struct ActivityPlanningControls: View {
    @Binding var options: ActivityBriefing.Planning
    let learning: Bool

    var body: some View {
        Section {
            Toggle("Suggest plans for complex requests", isOn: $options.suggestPlans)
                .accessibilityIdentifier("activity.planning.suggest")
            Toggle("Suggest reusable routines", isOn: $options.suggestRoutines)
                .accessibilityIdentifier("activity.planning.suggestRoutines")
        } footer: {
            if learning {
                Text("Review a suggested routine before saving it. Saved routines never grant permission to act.")
            } else {
                Text("To get routine suggestions, also enable learning in Assignment alerts & learning.")
            }
        }
        Section {
            Toggle("Reconsider blocked plans", isOn: Binding(
                get: { options.autoReplan && options.maxReplans > 0 },
                set: { active in
                    options.autoReplan = active
                    if active && options.maxReplans == 0 { options.maxReplans = 1 }
                }
            ))
            .disabled(options.limit == 0)
            .accessibilityIdentifier("activity.planning.automatic")
            if options.limit > 0 {
                DisclosureGroup("Advanced") {
                    Stepper("Replan limit: \(options.maxReplans)",
                            value: Binding(
                                get: { options.maxReplans },
                                set: { attempts in
                                    options.maxReplans = attempts
                                    if attempts == 0 { options.autoReplan = false }
                                }
                            ), in: 0...options.limit)
                        .accessibilityIdentifier("activity.planning.limit")
                    Text("Up to \(options.limit) attempts per assignment. Set zero to turn off automatic reconsideration.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        } footer: {
            if options.limit == 0 {
                Text("Automatic reconsideration is unavailable on this server.")
            } else {
                Text("GAIA can check whether a blocked plan needs to change. New permissions and changes still require your review.")
            }
        }
    }
}

struct ActivityReliabilitySummary: View {
    let counts: ActivityBriefing.Reliability

    var body: some View {
        DisclosureGroup("Outcome history") {
            LabeledContent("Verified", value: String(counts.verified))
            LabeledContent("Confirmed by you", value: String(counts.confirmed))
            LabeledContent("Uncertain", value: String(counts.uncertain))
            LabeledContent("Failed", value: String(counts.failed))
            LabeledContent("Corrected", value: String(counts.corrected))
            LabeledContent("Reversed", value: String(counts.reversed))
            Text("Only retained outcomes from this destination are included.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("activity.outcomes.summary")
    }
}
