import GaiaSDK
import SwiftUI

/// Edits the same revision-bound draft as Sources and delivery. Only Save grants access.
struct InsightReliabilityView: View {
    @Binding var rules: InsightReliability
    let settings: InsightPreferences
    let status: InsightsStatus
    let sources: [InsightSource]
    @State private var confirmingReminders = false

    private var projects: [InsightSource] {
        selected.filter { $0.kind == "project" && $0.id.hasPrefix("project:") }
    }

    private var primary: [InsightSource] {
        selected.filter { !$0.id.hasPrefix("assistant:") && !$0.id.hasPrefix("project:") }
    }

    private var selected: [InsightSource] {
        sources.filter { $0.kind != "unavailable" && settings.sources.contains($0.id) }
    }

    var body: some View {
        Section {
            priorities
            critical
            interruptions
            retries
            if !projects.isEmpty { projectAlerts }
        } header: {
            Text("Priorities and alerts")
        } footer: {
            Text("Your daily limit applies to all alerts, including follow-ups. Focus and Preview only still silence alerts.")
        }
        Section("Planning and reminders") {
            planning
            reminders
        }
    }

    private var priorities: some View {
        DisclosureGroup {
            Text("List what matters most first, one priority per line. For example, try “Release blockers” or “Meetings”. These guide ranking without making an alert critical.")
                .font(.footnote).foregroundStyle(.secondary)
            TextField("What matters most", text: Binding(
                get: { rules.priorities.joined(separator: "\n") },
                set: { rules.priorities = $0.components(separatedBy: .newlines) }
            ), axis: .vertical)
            .lineLimit(3...12)
            .accessibilityIdentifier("insights.priorities")
            if rules.validPriorities {
                Text("\(rules.trimmedPriorities.count) of 10 priorities · 140 characters each")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Label("My priorities", systemImage: "list.number")
                if !rules.validPriorities {
                    Label("Use up to 10 different priorities, each 140 characters or fewer.", systemImage: "exclamationmark.triangle")
                        .font(.footnote.weight(.medium)).foregroundStyle(.red)
                }
            }
        }
    }

    private var critical: some View {
        DisclosureGroup {
            Text("Verified, current updates matching any selected topic or source can be critical. Suggestions are excluded.")
                .font(.footnote).foregroundStyle(.secondary)
            if !settings.categories.isEmpty {
                Text("Topics").font(.subheadline.weight(.semibold))
                ForEach(settings.categories, id: \.self) { topic in
                    Toggle(topic == "commitment" ? "Commitments" : topic.replacingOccurrences(of: "_", with: " ").capitalized,
                           isOn: selected(topic, in: $rules.criticalCategories))
                }
            }
            if !primary.isEmpty {
                Text("Sources").font(.subheadline.weight(.semibold))
                ForEach(primary) { source in
                    Toggle(source.label, isOn: selected(source.id, in: $rules.criticalSources))
                }
            }
            if primary.isEmpty && settings.categories.isEmpty {
                Text("Choose topics or sources above first.").foregroundStyle(.secondary)
            }
        } label: {
            Label("What counts as critical", systemImage: "exclamationmark.circle")
        }
    }

    private var interruptions: some View {
        let limit = min(10, settings.effectiveAlertLimit(on: status))
        let reserve = Binding<Int>(get: { min(limit, rules.reserve) }, set: { rules.reserve = $0 })
        return DisclosureGroup {
            Stepper(value: reserve, in: 0...limit) {
                Text("Reserved alerts · \(reserve.wrappedValue)")
            }
            .disabled(limit == 0)
            .accessibilityIdentifier("insights.reserve")
            Text("Keep part of your daily limit available for urgent and critical alerts.").font(.footnote).foregroundStyle(.secondary)
            Toggle("Skip the wait between urgent or critical alerts", isOn: $rules.bypassCooldown)
            Toggle("Allow important or higher alerts while busy", isOn: $rules.allowBusy)
            Toggle("Allow critical alerts during quiet hours", isOn: $rules.criticalQuiet)
                .accessibilityIdentifier("insights.critical.quiet")
        } label: {
            Label("When GAIA can interrupt", systemImage: "bell.badge")
        }
        .accessibilityIdentifier("insights.interruptions")
    }

    private var retries: some View {
        DisclosureGroup {
            Stepper(value: Binding(get: { rules.retryLimit }, set: { count in
                rules.retryLimit = count
                if count > 0, rules.retryMinutes < 5 { rules.retryMinutes = 15 }
                if count == 0 { rules.retryMinutes = 0 }
            }), in: 0...3) {
                Text("Follow-ups · \(rules.retryLimit)")
            }
            .accessibilityIdentifier("insights.retry.count")
            if rules.retryLimit > 0 {
                minutes("Wait between alerts", $rules.retryMinutes, range: 5...120)
            }
            Text("Only critical alerts can repeat. Acknowledge an insight to stop follow-ups. Opening it alone won’t stop them.")
                .font(.footnote).foregroundStyle(.secondary)
        } label: {
            Label("Critical follow-ups", systemImage: "repeat")
        }
    }

    private var projectAlerts: some View {
        DisclosureGroup {
            Text("Choose projects that may send a generic alert through your enabled channels. Details stay in the project inbox. Assistant updates stay private.")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(projects) { project in
                Toggle(project.label, isOn: selected(String(project.id.dropFirst("project:".count)), in: $rules.alertProjects))
            }
        } label: {
            Label("Project alerts", systemImage: "folder.badge.gearshape")
        }
    }

    private var planning: some View {
        DisclosureGroup {
            Toggle("Flag competing deadlines and conflicts", isOn: $rules.planning)
                .accessibilityIdentifier("insights.planning")
            Text("GAIA uses sources you’ve allowed. It estimates time needed when no duration is known and leaves room for travel.")
                .font(.footnote).foregroundStyle(.secondary)
            if rules.planning {
                minutes("Estimated effort", $rules.effortMinutes, range: 1...480)
                minutes("Travel buffer", $rules.travelMinutes, range: 0...240)
                if let predictive = Binding($rules.predictiveAlerts) {
                    Toggle("Alert me when it’s time to start", isOn: predictive)
                        .accessibilityIdentifier("insights.predictive")
                    Text("GAIA estimates the last uninterrupted time to start before a confirmed deadline. It can hold routine updates to save alert capacity. Your deadline, protected alerts and daily limit stay the same.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if predictive.wrappedValue && (!settings.toast && !settings.push || settings.level == "minimal") {
                        Text("Choose in-app alerts or push and switch off Briefing only to receive these alerts.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        } label: {
            Label("Schedule conflicts", systemImage: "calendar.badge.clock")
        }
    }

    private var reminders: some View {
        let eligible = status.supportsAutomaticReminders && settings.hasReminderAccess && settings.shadow != true &&
            !settings.paused && status.serverShadow != true
        return DisclosureGroup {
            Toggle("Create reminders automatically", isOn: Binding(
                get: { rules.autoReminders },
                set: { value in
                    if value { confirmingReminders = true } else { rules.autoReminders = false }
                }
            ))
            .disabled(!eligible && !rules.autoReminders)
            .accessibilityIdentifier("insights.auto.reminders")
            .alert("Allow automatic reminders?", isPresented: $confirmingReminders) {
                Button("Allow when I save") { if eligible { rules.autoReminders = true } }
                Button(dismissing: "Cancel", role: .cancel)
            } message: {
                Text("After you save, GAIA can schedule tasks without another prompt for new Personal commitments learned from eligible chats with a confirmed date and time. Existing tasks remain if you turn this off.")
            }
            if rules.autoReminders && eligible {
                minutes("Minutes before deadline", $rules.leadMinutes, range: 0...1440)
            }
            Text(reminderHint).font(.footnote).foregroundStyle(.secondary)
        } label: {
            Label("Personal commitments", systemImage: "alarm")
        }
        .accessibilityIdentifier("insights.personal.commitments")
    }

    private var reminderHint: String {
        if !status.actionsEnabled { return "Actions are unavailable on this server." }
        if status.automaticRemindersEnabled == false { return "Automatic reminders are unavailable on this server." }
        if settings.paused || settings.shadow == true || status.serverShadow == true {
            return "Resume checks and leave Preview only before enabling automatic reminders."
        }
        if !settings.hasReminderAccess {
            return "Choose Learned memory and Tasks and Watchers under Sources and access, plus Commitments under Topics. Removing any of these stops new reminders when you save."
        }
        return "Applies to new Personal commitments from eligible chats with a confirmed deadline. Zero minutes means at the deadline. Turning this off leaves existing tasks in place."
    }

    private func selected(_ id: String, in ids: Binding<[String]>) -> Binding<Bool> {
        Binding(get: { ids.wrappedValue.contains(id) }, set: { value in
            ids.wrappedValue.removeAll { $0 == id }
            if value { ids.wrappedValue.append(id) }
        })
    }

    private func minutes(_ title: String, _ value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        let presets = [0, 5, 10, 15, 30, 45, 60, 90, 120, 240, 480, 720, 1440].filter(range.contains)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
            HStack {
                Menu {
                    ForEach(presets, id: \.self) { preset in
                        Button("\(preset) min") { value.wrappedValue = preset }
                    }
                } label: {
                    Label("\(value.wrappedValue) min", systemImage: "chevron.up.chevron.down")
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(title), \(value.wrappedValue) minutes")
                .accessibilityHint("Choose a preset duration")
                Spacer()
                Stepper(title, value: value, in: range)
                    .labelsHidden()
                    .accessibilityValue("\(value.wrappedValue) minutes")
            }
        }
    }
}
