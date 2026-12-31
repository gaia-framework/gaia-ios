import GaiaSDK
import SwiftUI

enum WorkspaceProvider: String {
    case google, microsoft

    var name: String { self == .google ? "Google" : "Microsoft" }
    func defaultSummary(_ defaults: [String: String], accountID: String) -> String {
        let mail = self == .google ? ("gmail", "Gmail") : ("outlook", "Outlook")
        let drive = self == .google ? ("drive", "Drive") : ("onedrive", "OneDrive")
        let names = [mail, drive, ("calendar", "Calendar"), ("contacts", "Contacts")].compactMap { key, name in
            defaults[key] == accountID ? name : nil
        }
        return names.isEmpty ? "No services use this account by default" : "Default for " + names.formatted(.list(type: .and))
    }

    var services: String { self == .google ? "Gmail, Drive, Contacts and Google Calendar" : "Outlook, OneDrive, Contacts and Outlook Calendar" }
}

struct WorkspaceAccountStatus: View {
    let provider: WorkspaceProvider
    let state: WorkspaceLoadState?
    let hasAccounts: Bool
    let retry: () async -> Void

    var body: some View {
        switch state {
        case .unavailable:
            Label("Couldn’t refresh \(provider.name) accounts.", systemImage: "exclamationmark.circle")
            Button("Retry account lookup") { Task { await retry() } }
        case .loaded where !hasAccounts:
            Label("No \(provider.name) accounts connected", systemImage: "person.crop.circle")
                .foregroundStyle(.secondary)
        case .loading:
            ProgressView("Loading accounts…")
        default:
            EmptyView()
        }
    }
}

struct WorkspacePrivacySection: View {
    let provider: WorkspaceProvider

    var body: some View {
        Section {
            Text("Manage GAIA’s access to \(provider.services). Review email, calendar, contact and file changes before they take effect.")
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Privacy and data use") {
                Text("Your \(provider.name) credentials stay on GAIA’s server. Disconnecting removes access. Previous chats and saved memories remain.")
                if provider == .google {
                    Text("Disconnecting Google may also revoke access for other apps in the same Google project.")
                } else {
                    Text("Personal and work or school accounts are supported. Your organization may require administrator consent.")
                }
            }
        } footer: {
            Text("Requested content goes to your selected AI provider and chat history. Your memory settings also apply.")
        }
    }
}

struct WorkspaceAddAccountSection: View {
    let provider: WorkspaceProvider
    let hasAccounts: Bool
    let capabilities: [GoogleIntegrationCapability]
    @Binding var selected: Set<String>
    let connect: () -> Void
    @State private var expanded = false

    var body: some View {
        Section {
            if hasAccounts {
                DisclosureGroup(isExpanded: $expanded) { choices } label: {
                    Label("Add another account", systemImage: "person.crop.circle.badge.plus")
                }
            } else {
                choices
            }
        } header: {
            if !hasAccounts { Text("Connect an account") }
        }
    }

    @ViewBuilder private var choices: some View {
        Text("You’re signed in to GAIA. Choose the access you want to allow when you link your \(provider.name) account.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        ForEach(capabilities) { capability in
            Toggle(isOn: Binding(
                get: { selected.contains(capability.id) },
                set: { enabled in
                    if enabled { selected.insert(capability.id) } else { selected.remove(capability.id) }
                }
            )) {
                WorkspaceCapabilityLabel(capability: capability)
            }
        }
        Button(action: connect) {
            Label("Connect \(provider.name) account", systemImage: "person.crop.circle.badge.plus")
        }
        .disabled(selected.isEmpty)
        Text("Select at least one permission. You’ll continue to \(provider.name) to confirm.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}

struct WorkspaceCapabilityLabel: View {
    let capability: GoogleIntegrationCapability

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(capability.name)
            Text(capability.description)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct WorkspaceSettingsLabel: View {
    let title: String
    let detail: String
    let systemImage: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(.secondary)
        }
    }
}

struct WorkspaceCalendarPicker: View {
    @ObservedObject var form: IntegrationAccountForm
    let savedID: String?
    let canEdit: Bool
    let load: () async throws -> [IntegrationCalendar]
    let save: (String) async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                WorkspaceCalendarChoices(form: form, load: load)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Preferred calendar")
                    Text(selectedCalendarName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("integrations.calendar.picker")
            if !form.selectedCalendar.isEmpty, form.selectedCalendar != savedID {
                Button("Save preferred calendar") { Task { await save(form.selectedCalendar) } }
                Button("Discard calendar change") { form.selectedCalendar = savedID ?? "" }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(!canEdit)
    }

    private var selectedCalendarName: String {
        if form.selectedCalendar.isEmpty { return "Not set" }
        return form.calendars.first { $0.id == form.selectedCalendar }?.name ?? (form.calendars.isEmpty ? "Saved" : "Calendar unavailable")
    }
}

private struct WorkspaceCalendarChoices: View {
    @ObservedObject var form: IntegrationAccountForm
    let load: () async throws -> [IntegrationCalendar]
    @State private var state: WorkspaceLoadState = .loading
    @State private var requestID = UUID()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if state == .loading {
                ProgressView("Loading calendars…")
            } else if state == .unavailable {
                ContentUnavailableView {
                    Label("Couldn’t load calendars", systemImage: "calendar")
                } actions: {
                    Button("Try again") { requestID = UUID() }
                }
            } else if form.calendars.isEmpty {
                ContentUnavailableView("No calendars available", systemImage: "calendar",
                    description: Text("There are no calendars to choose from for this account."))
            } else {
                ForEach(form.calendars) { calendar in
                    Button {
                        form.selectedCalendar = calendar.id
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: calendar.name)
                                    .foregroundStyle(.primary)
                                Text([calendar.primary ? "Primary" : nil, calendar.canWrite ? "Can edit" : "Read only", calendar.timeZone]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if calendar.id == form.selectedCalendar {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(calendar.id == form.selectedCalendar ? .isSelected : [])
                    .accessibilityIdentifier("integrations.calendar.option")
                }
            }
        }
        .task(id: requestID) {
            state = .loading
            do {
                let options = try await load()
                try Task.checkCancellation()
                form.updateCalendars(options)
                state = .loaded
            } catch {
                if !Task.isCancelled { state = .unavailable }
            }
        }
        .navigationTitle("Preferred calendar")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct WorkspaceDefaultRow: View {
    let service: String
    let isDefault: Bool
    let hasDefault: Bool
    let eligible: Bool
    let canChange: Bool
    let select: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let defaultAccount: String = if isDefault {
                "This account"
            } else if hasDefault { "Another account" } else { "Not set" }
            LabeledContent(service, value: defaultAccount)
            if !isDefault {
                Button("Use this account for \(service)", action: select)
                    .disabled(!canChange || !eligible)
                if !eligible {
                    Text("Enable and grant \(service) access to use this account.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
