import GaiaSDK
import SwiftUI

/// A draft choice shared by Proactive Intelligence and the working week editor.
struct InsightTimeZoneField: View {
    @Binding var selection: String
    @Environment(\.timeZone) private var device

    var body: some View {
        NavigationLink {
            InsightTimeZonePicker(selection: $selection)
        } label: {
            GaiaDetailLabel(title: "Time zone", value: selection)
        }
        .accessibilityIdentifier("insights.zone.choose")

        if let zone = InsightTimeZone.resolve(selection) {
            TimelineView(.everyMinute) { context in
                VStack(alignment: .leading, spacing: 10) {
                    preview("Insights now", icon: "globe", date: context.date, zone: zone)
                    if device.identifier != zone.identifier {
                        preview("This device · \(device.identifier)", icon: "clock.arrow.2.circlepath",
                                date: context.date, zone: device)
                    }
                }
            }
        } else {
            Label("This device can’t use the saved time zone. Choose a supported zone for Insights.",
                  systemImage: "exclamationmark.triangle")
                .font(.footnote)
        }
        Text("Planning, quiet hours and daily briefings use this zone on all devices, even when you travel.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private func preview(_ title: String, icon: String, date: Date, zone: TimeZone) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.footnote).foregroundStyle(.secondary)
                Text(InsightClock.display(date, in: zone)).font(.subheadline).monospacedDigit()
            }
        } icon: {
            Image(systemName: icon).foregroundStyle(.tint)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct InsightTimeZonePicker: View {
    @Binding var selection: String
    @Environment(\.timeZone) private var device
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var choices: [String] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "_")
        // Native pickers omit some supported aliases. Accept an exact named identifier too.
        let zones = Set(TimeZone.knownTimeZoneIdentifiers + ["UTC", "GMT", selection, device.identifier, query])
        return zones.filter { candidate in
            (query.isEmpty || candidate.localizedCaseInsensitiveContains(query)) &&
                InsightTimeZone.resolve(candidate) != nil
        }.sorted()
    }

    var body: some View {
        List {
            if search.isEmpty, InsightTimeZone.resolve(device.identifier) != nil {
                Section {
                    Button {
                        choose(device.identifier)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Use device time zone")
                                Text(device.identifier).font(.footnote).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "iphone") }
                    }
                    .accessibilityIdentifier("insights.zone.device")
                } footer: {
                    Text("Copies this device’s current time zone once. Save on the previous screen to apply it.")
                }
            }
            let zones = choices
            if zones.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                Section("Time zones") {
                    ForEach(zones, id: \.self) { identifier in
                        Button {
                            choose(identifier)
                        } label: {
                            HStack {
                                Text(verbatim: identifier).foregroundStyle(.primary)
                                Spacer()
                                if identifier == selection {
                                    Image(systemName: "checkmark").accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(identifier == selection ? .isSelected : [])
                        .accessibilityIdentifier("insights.zone.\(identifier)")
                    }
                }
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "City or time zone")
        .scrollDismissesKeyboard(.interactively)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .navigationTitle("Time zone")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choose(_ identifier: String) {
        selection = identifier
        dismiss()
    }
}
