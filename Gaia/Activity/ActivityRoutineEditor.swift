import GaiaSDK
import SwiftUI

/// Edits stay local until the owner reviews a one-time draft or saves a new version.
@Observable
final class ActivityRoutineDraft {
    let routine: ActivityBriefing.Routine
    private(set) var revision: Int
    let editing: Bool
    var title: String
    var enabled: Bool
    var values: [String: String]

    init(_ routine: ActivityBriefing.Routine, revision: Int, editing: Bool) {
        self.routine = routine
        self.revision = revision
        self.editing = editing
        title = routine.title
        enabled = routine.enabled != false
        values = Self.defaults(routine)
    }

    func acknowledgeDismissal(_ value: ActivityBriefing) {
        if value.routines.contains(where: { $0.id == routine.id && $0.version == routine.version }) {
            revision = value.revision
        }
    }

    private static func defaults(_ routine: ActivityBriefing.Routine) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (routine.parameters ?? []).map { ($0.key, $0.value ?? "") })
    }

    var hasChanges: Bool {
        values != Self.defaults(routine) || enabled != (routine.enabled != false) || title != routine.title
    }

    var problem: String? {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "Give this routine a name." }
        if name.utf16.count > 200 { return "Shorten the name to 200 characters." }
        for field in routine.parameters ?? [] {
            guard let value = values[field.key] else { continue }
            if field.kind == "date", !value.trimmingCharacters(in: .whitespaces).isEmpty,
               ActivityBriefing.Routine.Parameter.date(from: value) == nil {
                return "Check \(field.label). Choose a date or enter a valid time with seconds and a time zone."
            }
            if value.utf16.count > 160 || value.contains(where: \.isNewline) {
                return "Keep \(field.label) on one line, up to 160 characters."
            }
        }
        return nil
    }

    var defaults: [String: String] {
        values.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

struct ActivityRoutineLocalTime: View {
    let date: Date

    var body: some View {
        Text(date.formatted(date: .abbreviated, time: .shortened) + " " +
             (TimeZone.current.abbreviation(for: date) ?? TimeZone.current.identifier))
            .font(.subheadline.weight(.medium))
    }
}

private struct ActivityRoutineTime: View {
    @Binding var input: String
    let clock: InsightClock?
    @State private var expanded = false
    @State private var time = Date()

    private var now: Date { clock?.now ?? Date() }

    private var selected: Date? {
        ActivityBriefing.Routine.Parameter.date(from: input)
    }

    var body: some View {
        if let selected {
            ActivityRoutineLocalTime(date: selected)
            if selected <= now {
                Label("This time has passed. Choose a future time before use.", systemImage: "clock.badge.exclamationmark")
                    .font(.footnote)
            }
        } else if !input.trimmingCharacters(in: .whitespaces).isEmpty {
            Text("Choose a date below or enter a time such as 2028-04-10T15:00:00Z.")
                .font(.footnote)
        }
        DisclosureGroup("Choose date and time", isExpanded: $expanded) {
            DatePicker("Local time", selection: $time, in: now...)
                .datePickerStyle(.compact)
                .labelsHidden()
            Button("Use selected time") {
                input = time.ISO8601Format()
                expanded = false
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("activity.routine.chooseTime")
        }
        .font(.subheadline)
        .onChange(of: expanded) {
            guard expanded else { return }
            if let selected, selected > now {
                time = selected
            } else {
                let later = now.addingTimeInterval(3600)
                time = Calendar.current.dateInterval(of: .minute, for: later)?.start ?? later
            }
        }
    }
}

struct ActivityRoutineEditor: View {
    @Bindable var draft: ActivityRoutineDraft
    let clock: InsightClock?
    private enum Field: Hashable { case name, parameter(String) }
    @FocusState private var focused: Field?

    var body: some View {
        Section {
            if draft.editing {
                TextField("Routine name", text: $draft.title)
                    .focused($focused, equals: .name)
                    .submitLabel(.done)
                    .onSubmit { focused = nil }
                    .accessibilityIdentifier("activity.routine.name")
                Toggle("Available to use", isOn: $draft.enabled)
                    .accessibilityIdentifier("activity.routine.enabled")
            } else {
                Text(verbatim: draft.title).font(.headline)
            }
            DisclosureGroup("Saved steps") {
                ForEach(Array(draft.routine.steps.enumerated()), id: \.offset) { index, step in
                    Text(verbatim: "\(index + 1). " + step)
                }
            }
        }
        .toolbar {
            if focused != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Hide keyboard", systemImage: "keyboard.chevron.compact.down") { focused = nil }
                        .accessibilityIdentifier("activity.planning.dismissKeyboard")
                }
            }
        }
        if let fields = draft.routine.parameters, !fields.isEmpty {
            Section {
                ForEach(fields) { field in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: field.label).font(.subheadline.weight(.medium))
                        let value = Binding(
                            get: { draft.values[field.key] ?? "" },
                            set: { draft.values[field.key] = $0 }
                        )
                        TextField(Self.placeholder(for: field.kind), text: value)
                            .focused($focused, equals: .parameter(field.key))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit { focused = nil }
                            .accessibilityLabel(field.label)
                            .accessibilityIdentifier("activity.routine.field." + field.key)
                        if field.kind == "date" {
                            ActivityRoutineTime(input: value, clock: clock)
                        }
                    }
                }
            } header: {
                Text(draft.editing ? "Saved defaults" : "For this draft only")
            } footer: {
                Text(draft.editing
                     ? "Clear a field to remove its saved value. Never save tokens, passwords or other secrets."
                     : "If any field is blank, the entire draft becomes a manual checklist. Nothing here changes your saved defaults.")
            }
        }
        if let problem = draft.problem { Text(problem).foregroundStyle(.secondary) }
    }

    private static func placeholder(for kind: String) -> String {
        switch kind {
        case "date": "Choose below or paste an ISO date"
        case "repository": "owner/repository"
        case "pull": "owner/repository#123"
        case "package": "package@1.2.3"
        case "commit": "40-character commit SHA"
        default: "Optional"
        }
    }
}
