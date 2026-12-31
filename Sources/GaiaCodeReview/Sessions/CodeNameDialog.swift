import GaiaSDK
import SwiftUI

struct CodeNameRequest {
    enum Kind { case project, session }

    let kind: Kind
    let initial: String?
    let save: (String) -> Void

    var title: LocalizedStringKey {
        if kind == .session { return "Rename session" }
        return initial == nil ? "New project" : "Rename project"
    }

    func accepts(_ input: String) -> Bool {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != initial else { return false }
        switch kind {
        case .session: return CodeSession.acceptsTitle(input)
        case .project: return !name.isEmpty && name.utf16.count <= 80
        }
    }
}

extension EnvironmentValues {
    @Entry var presentCodeName: Binding<CodeNameRequest?>?
}

public extension View {
    /// Attach to the list that contains SessionOrganizer. Its lazy rows can
    /// disappear when the software keyboard reduces the visible sidebar.
    func codeSessionNameDialogs() -> some View {
        modifier(CodeNameHost())
    }
}

private struct CodeNameHost: ViewModifier {
    @State private var request: CodeNameRequest?

    func body(content: Content) -> some View {
        content
            .environment(\.presentCodeName, $request)
            .modifier(CodeNameDialog(request: $request))
    }
}

struct CodeNameDialog: ViewModifier {
    @Binding var request: CodeNameRequest?
    @State private var draft: String?

    private var name: Binding<String> {
        Binding(get: { draft ?? request?.initial ?? "" }, set: { draft = $0 })
    }

    private var presented: Binding<Bool> {
        Binding(get: { request != nil }, set: { shown in
            if !shown {
                draft = nil
                request = nil
            }
        })
    }

    func body(content: Content) -> some View {
        content.alert(request?.title ?? "", isPresented: presented, presenting: request) { edit in
            TextField(edit.kind == .project ? "Name" : "Title", text: name)
            Button("Cancel", role: .cancel) { /* Dismiss without changing the session or project. */ }
            Button("Save") {
                edit.save(name.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .disabled(!edit.accepts(name.wrappedValue))
        } message: { edit in
            if edit.kind == .session { Text("Use up to 120 characters.") }
        }
    }
}
