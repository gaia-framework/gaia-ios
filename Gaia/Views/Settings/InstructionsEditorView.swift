import SwiftUI

struct InstructionsEditorView: View {
    @Binding var showingInstructionsEditor: Bool
    @EnvironmentObject var settingsManager: SettingsManager
    @State private var instructions: String
    
    init(showingInstructionsEditor: Binding<Bool>, initialInstructions: String? = nil) {
        self._showingInstructionsEditor = showingInstructionsEditor
        self._instructions = State(initialValue: initialInstructions ?? "")
    }

    var body: some View {
        VStack {
            TextEditor(text: $instructions)
                .padding()

        }
        .gaiaReadableContent()
        .navigationBarTitle("Instructions", displayMode: .inline)
        .navigationBarItems(
            leading: Button("Cancel") {
                showingInstructionsEditor = false
            },
            trailing: Button("Save") {
                settingsManager.instructions = instructions
                showingInstructionsEditor = false
            }
        )
    }
}

#Preview {
    NavigationView {
        InstructionsEditorView(showingInstructionsEditor: .constant(true))
            .environmentObject(SettingsManager())
    }
}
