import GaiaSDK
import SwiftUI

/// Read-only previews use the current authorized snapshot. Never recreate a past
/// procedure or its grants on the device, even when restoring a named version.
struct ActivityRoutineHistory: View {
    let routine: ActivityBriefing.Routine
    let onOpen: (String) -> Void
    let onRestore: (ActivityBriefing.Routine.Revision) -> Void

    var body: some View {
        if let runs = routine.executions, !runs.isEmpty {
            DisclosureGroup("Recent assignments") {
                ForEach(runs) { run in
                    Button { onOpen(run.assignmentId) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: run.title).font(.headline)
                                Text("Version \(run.version) · " + ActivityItem.displayStatus(run.status))
                                    .font(.subheadline)
                                Text(InsightClock.display(run.updatedAt))
                                    .font(.footnote).foregroundStyle(Color.secondary)
                            }
                            .foregroundStyle(Color.primary)
                            Spacer(minLength: 6)
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold)).foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                        .multilineTextAlignment(.leading)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Open assignment details")
                    .accessibilityIdentifier("activity.routine.assignment")
                }
            }
        }
        if let versions = routine.history, !versions.isEmpty {
            DisclosureGroup("Previous versions") {
                ForEach(versions) { prior in
                    if prior.enabled != nil || prior.parameters != nil {
                        DisclosureGroup("Version \(prior.version) · " + prior.title) {
                            if let enabled = prior.enabled {
                                LabeledContent("Availability", value: enabled ? "Enabled" : "Disabled")
                            }
                            if let parameters = prior.parameters { defaults(parameters) }
                            restore(prior, showTitle: false)
                        }
                    } else {
                        restore(prior, showTitle: true)
                    }
                }
            }
        }
    }

    private func restore(_ prior: ActivityBriefing.Routine.Revision, showTitle: Bool) -> some View {
        Button { onRestore(prior) } label: {
            Label("Restore version \(prior.version)" + (showTitle ? " · " + prior.title : ""),
                  systemImage: "clock.arrow.circlepath")
        }
        .accessibilityIdentifier("activity.routine.restore.\(prior.version)")
    }

    @ViewBuilder private func defaults(_ fields: [ActivityBriefing.Routine.Parameter]) -> some View {
        let saved = fields.filter { $0.value?.isEmpty == false }
        if saved.isEmpty {
            Text("No saved defaults").foregroundStyle(.secondary)
        } else {
            ForEach(saved) { field in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: field.label).font(.subheadline).foregroundStyle(.secondary)
                    if field.kind == "date", let value = field.value, let date = ActivityBriefing.Routine.Parameter.date(from: value) {
                        ActivityRoutineLocalTime(date: date)
                        Text(verbatim: value).font(.footnote).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    } else {
                        Text(verbatim: field.value ?? "").textSelection(.enabled)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
