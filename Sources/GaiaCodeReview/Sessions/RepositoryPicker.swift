import GaiaSDK
import SwiftUI

struct RepositoryPicker: View {
    let targets: [CodeCapabilities.Target]
    @Binding var selection: String
    var allowsChat = false
    let onPresent: () -> Void
    @State private var showing = false
    @State private var query = ""

    private var matches: [CodeCapabilities.Target] {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return targets.filter {
            filter.isEmpty || [$0.name, $0.host, $0.branch].contains { $0.localizedCaseInsensitiveContains(filter) }
        }
    }

    var body: some View {
        Button {
            onPresent()
            query = ""
            showing = true
        } label: {
            let current = targets.first { $0.id.utf8.elementsEqual(selection.utf8) }
            TaskFormLabel(title: "Repository", value: current?.name ?? (allowsChat ? "None · Chat only" : "Choose a repository"))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("code.repository")
        .sheet(isPresented: $showing) {
            NavigationStack {
                List {
                    if allowsChat && query.isEmpty {
                        Button {
                            selection = ""
                            showing = false
                        } label: {
                            Label("None · Chat only", systemImage: selection.isEmpty ? "checkmark" : "bubble.left")
                        }
                        .accessibilityIdentifier("code.repository.chat")
                    }
                    ForEach(matches) { target in
                        let current = target.id.utf8.elementsEqual(selection.utf8)
                        Button {
                            selection = target.id
                            showing = false
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: target.name).fontWeight(.medium)
                                    Text(verbatim: "\(target.host) · \(target.branch)").foregroundStyle(.secondary)
                                }
                                Spacer()
                                if current { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(current ? .isSelected : [])
                        .accessibilityIdentifier("code.repository.\(target.id)")
                    }
                }
                .overlay { if matches.isEmpty { ContentUnavailableView.search(text: query) } }
                .searchable(text: $query, prompt: "Repository, host or branch")
                .navigationTitle("Repository")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showing = false } }
                }
            }
            #if os(macOS)
            .frame(minWidth: 460, minHeight: 380)
            #else
            .presentationBackground(Color(uiColor: .systemGroupedBackground))
            #endif
        }
    }
}
