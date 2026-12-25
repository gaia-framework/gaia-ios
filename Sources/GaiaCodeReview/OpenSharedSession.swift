import GaiaSDK
import SwiftUI

/// A pasted web link only supplies the task ID. Do not switch deployments
/// or forward a bearer credential to a host supplied by the link.
public struct OpenSharedSession: View {
    let api: CodeSessionsClient
    let onOpen: (CodeSession) -> Void
    @State private var showing = false
    @State private var input = ""
    @State private var busy = false
    @State private var failed = false
    @FocusState private var editing: Bool

    public init(api: CodeSessionsClient, onOpen: @escaping (CodeSession) -> Void) {
        self.api = api
        self.onOpen = onOpen
    }

    public var body: some View {
        Button {
            input = ""
            failed = false
            showing = true
        } label: {
            Label("Open shared session", systemImage: "link")
                #if os(macOS)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                #endif
        }
        .keyboardShortcut("o", modifiers: [.command, .shift])
        .sheet(isPresented: $showing) {
            NavigationStack {
                Form {
                    Section {
                        TextField("Session ID or Code web link", text: $input, axis: .vertical)
                            .lineLimit(1...4).autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .focused($editing)
                            .onChange(of: input) { failed = false }
                    } footer: {
                        Text("Only the session ID is used. Open it on the server you’re signed in to. Links never change your server.")
                    }
                    if failed {
                        Text("Couldn’t open this session. Check your server, access and session ID.")
                    }
                }
                .disabled(busy)
                .navigationTitle("Open shared session")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showing = false }.disabled(busy)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button { busy = true } label: {
                            if busy { ProgressView() } else { Text("Open") }
                        }.disabled(busy || CodeHandoff(input) == nil)
                    }
                }
                .interactiveDismissDisabled(busy)
                #if os(macOS)
                .formStyle(.grouped)
                .frame(minWidth: 450, minHeight: 280)
                #else
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .onAppear { editing = true }
                .task(id: busy) {
                    guard busy, let request = CodeHandoff(input) else { return }
                    defer { busy = false }
                    do {
                        let task = try await api.detail(id: request.id)
                        guard !Task.isCancelled else { return }
                        showing = false
                        onOpen(task)
                    } catch { if !Task.isCancelled { failed = true } }
                }
            }
        }
    }
}
