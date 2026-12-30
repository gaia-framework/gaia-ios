import GaiaSDK
import SwiftUI

/// Editing happens in a bounded list. Cancel and interactive dismissal preserve
/// the previous scope, including the distinction between none and all eligible.
struct AdditionalRepositories: View {
    let targets: [CodeCapabilities.Target]
    let primary: String
    @State var selected: [String]?
    let save: ([String]?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""
    private let limit = CodeCapabilities.maximumAdditionalRepositories

    private var matches: [CodeCapabilities.Target] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return targets.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || $0.host.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("All eligible repositories", isOn: Binding(
                        get: { selected == nil },
                        set: { selected = $0 ? nil : [] }
                    ))
                    .accessibilityIdentifier("code.task.allEligible")
                } footer: {
                    if selected == nil {
                        Text("GAIA can work in these repositories when you ask. Each keeps its own branch and permissions.")
                    } else {
                        Text("Select up to \(limit) other repositories or leave all off to work only in \(primary).")
                    }
                }
                if let ids = selected {
                    Section("\(ids.count) selected") {
                        if targets.count > 6 {
                            TextField("Search repositories", text: $filter)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                .accessibilityIdentifier("code.task.additionalSearch")
                        }
                        if matches.isEmpty { Text("No matching repositories").foregroundStyle(.secondary) }
                        ForEach(matches) { candidate in
                            toggle(candidate, ids: ids)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Additional repositories")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        save(selected)
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(width: 450, height: 420)
        #else
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
        #endif
    }

    private func toggle(_ target: CodeCapabilities.Target, ids: [String]) -> some View {
        let included = ids.contains { $0.utf8.elementsEqual(target.id.utf8) }
        return Toggle(isOn: Binding(
            get: { included },
            set: { include in
                guard var next = selected else { return }
                next.removeAll { $0.utf8.elementsEqual(target.id.utf8) }
                if include, next.count < limit { next.append(target.id) }
                selected = next
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: target.name)
                Text("\(target.host) · \(target.branch)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(!included && ids.count >= limit)
        .accessibilityIdentifier("code.task.additional.\(target.id)")
    }
}
