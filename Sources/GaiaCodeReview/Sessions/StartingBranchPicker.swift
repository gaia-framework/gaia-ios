import GaiaSDK
import SwiftUI

/// The picker lists existing Git refs. The separate task branch field always
/// names a new branch and never changes which ref we inspect.
struct StartingBranchPicker: View {
    let api: CodeSessionsClient
    let target: CodeCapabilities.Target
    @Binding var choices: TaskWorkspaceSelection
    let onPresent: () -> Void
    @State private var presented = false

    var body: some View {
        Button {
            onPresent()
            presented = true
        } label: {
            TaskFormLabel(title: "Starting branch", value: choices.base ?? target.branch)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("code.task.base")
        .accessibilityHint("Search existing branches on this host.")
        #if os(macOS)
        .popover(isPresented: $presented) { picker.frame(width: 430, height: 420) }
        #else
        .sheet(isPresented: $presented) { picker }
        #endif
    }

    private var picker: some View {
        BranchList(api: api, target: target, selected: choices.base ?? target.branch) { name, list in
            let isDefault = name.utf8.elementsEqual(target.branch.utf8)
            choices.base = isDefault ? nil : name
            choices.branchChoices = isDefault ? nil : list
            presented = false
        }
    }
}

private struct BranchList: View {
    let api: CodeSessionsClient
    let target: CodeCapabilities.Target
    let selected: String
    let choose: (String, CodeBranches?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var list: CodeBranches?
    @State private var loading = true
    @State private var retry = UUID()
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var height
    #endif

    private var compact: Bool {
        #if os(iOS)
        return typeSize >= .xxLarge || height == .compact
        #else
        return false
        #endif
    }

    private var visible: [String] {
        let names = list?.branches ?? target.startingBranches
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return filter.isEmpty ? names : names.filter { $0.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                if !compact {
                    Label("\(target.name) · \(target.host)", systemImage: "folder")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle)
                    Text("GAIA creates a separate task branch from your selection.").font(.callout)
                }
                search
                if loading {
                    ProgressView("Loading branches…").controlSize(.small)
                } else {
                    if list == nil {
                        HStack {
                            Text("Showing configured branches. Live branches are unavailable.").font(.callout)
                            Spacer()
                            Button("Retry") { retry = UUID() }
                        }
                    } else if list?.truncated == true {
                        Text("The host returned a partial list. Search applies to the branches shown.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    let filtered = visible
                    List(filtered, id: \.utf8Identity) { name in
                        row(name)
                            #if os(iOS)
                            .listRowInsets(.init(top: 3, leading: 6, bottom: 3, trailing: 8))
                            #endif
                    }
                    .listStyle(.plain)
                    #if os(iOS)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    #endif
                    .overlay {
                        if filtered.isEmpty {
                            Text("No matching branches").foregroundStyle(.secondary)
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .padding([.top, .horizontal])
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationTitle("Starting branch")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        #if os(iOS)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
        #endif
        .task(id: retry) {
            loading = true
            let fresh = try? await api.branches(for: target)
            guard !Task.isCancelled else { return }
            list = fresh
            loading = false
        }
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search branches", text: $query)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .accessibilityIdentifier("code.task.branchSearch")
                .onSubmit {
                    let matches = visible
                    if !loading, !query.isEmpty, matches.count == 1, let match = matches.first {
                        choose(match, list)
                    }
                }
            if !loading, !typeSize.isAccessibilitySize {
                Text("\(visible.count)").monospacedDigit().font(.caption).foregroundStyle(.secondary)
                    .accessibilityLabel("\(visible.count) branches")
            }
            if !query.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        #if os(iOS)
        .frame(minHeight: 44)
        #else
        .frame(minHeight: 30)
        #endif
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func row(_ name: String) -> some View {
        let current = selected.utf8.elementsEqual(name.utf8)
        return Button {
            choose(name, list)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                    .opacity(current ? 1 : 0).accessibilityHidden(true)
                Text(verbatim: name).font(.body.monospaced()).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if name.utf8.elementsEqual(target.branch.utf8) {
                    Text("Default").font(.caption).foregroundStyle(.secondary)
                }
            }
            #if os(iOS)
            .frame(minHeight: 44)
            #else
            .frame(minHeight: 28)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("code.task.start.\(name)")
    }
}

private extension String {
    var utf8Identity: Data { Data(utf8) }
}
