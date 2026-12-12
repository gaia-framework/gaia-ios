import GaiaSDK
import SwiftUI

struct ChatSettingsView: View {
    @Environment(\.presentationMode) var presentationMode
    @ObservedObject var chat: ChatViewModel
    @State private var showingInstructionsEditor = false
    @StateObject var viewModel: ChatSettingsViewModel
    @EnvironmentObject var settingsManager: SettingsManager
    
    let services: ServiceBundle
    var openSubagents: (() -> Void)? = nil

    var body: some View {
        NavigationStack {
            Form {
                ChatModelSettingsSection(chat: chat)

                if let assistant = viewModel.assistant {
                    Section(header: Text("ASSISTANT"), footer: Text("This conversation is linked to an assistant, so runs inherit that assistant's defaults unless explicitly overridden.")) {
                        detailRow(title: "Name", value: assistant.name)
                        detailRow(title: "Model", value: assistant.model)
                        detailRow(title: "Tools", value: "\(assistant.tools?.count ?? 0)")

                        if !assistant.description.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Description")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(assistant.description)
                            }
                            .padding(.vertical, 4)
                        }

                        if !assistant.instructions.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Instructions")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(assistant.instructions)
                            }
                            .padding(.vertical, 4)
                        }

                        if let tools = assistant.tools, !tools.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Enabled Tools")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                ForEach(tools, id: \.name) { tool in
                                    Text(tool.name)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                
                Section {
                    if let fresh = viewModel.fresh {
                        Toggle(isOn: Binding(
                            get: { fresh }, set: { value in Task { await viewModel.saveFresh(value) } }
                        )) {
                            HStack {
                                Text("Fresh chat")
                                if viewModel.savingFresh { ProgressView().controlSize(.small) }
                            }
                        }
                        .disabled(viewModel.isLoading || viewModel.savingFresh || viewModel.isSavingDelegation)
                    } else if viewModel.isLoading {
                        ProgressView(viewModel.savingFresh ? "Updating memory setting…" : "Checking memory…")
                    } else {
                        Text("Fresh setting unavailable").foregroundStyle(.secondary)
                        Button("Refresh memory setting") { viewModel.fetchChatSettings() }
                    }
                    if viewModel.delegationResolved {
                        let identityName = viewModel.assistant?.name ?? (viewModel.assistantId == nil ? "GAIA" : "Assistant")
                        NavigationLink("View \(identityName)’s identity") {
                            AdaptiveIdentityView(
                                owner: viewModel.assistantId.map(AdaptiveIdentityOwner.assistant) ?? .builtIn,
                                name: identityName, services: services)
                        }
                    }
                    if let error = viewModel.freshError { Text(error).font(.footnote).foregroundStyle(.secondary) }
                } header: {
                    Text("Memory")
                } footer: {
                    Text("Fresh chats keep their history and the personality you set. GAIA won’t use memories or a learned identity, save new memories, or add journal entries. Turn Fresh off to allow recall again.")
                }

                Section("Subagents") {
                    if let openSubagents {
                        Button(action: openSubagents) {
                            HStack(spacing: 12) {
                                Label("View subagents", systemImage: "person.2")
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .foregroundStyle(.primary)
                        }
                        .accessibilityHint("View workers across all requests in this conversation")
                        .accessibilityIdentifier("chat.subagents")
                    }

                    if viewModel.delegationResolved {
                        Toggle("Allow subagents", isOn: Binding(
                            get: { viewModel.effectiveDelegationEnabled },
                            set: { enabled in Task { await viewModel.saveDelegation(DelegationSettings(enabled: enabled)) } }))
                            .accessibilityIdentifier("chat.delegation")
                            .disabled(!viewModel.canEditDelegation)
                        if viewModel.assistantId != nil {
                            Text(viewModel.delegation == nil ? "Inherits the assistant setting." : "Overrides the assistant setting.")
                                .font(.footnote).foregroundStyle(.secondary)
                            if viewModel.delegation != nil {
                                Button("Use assistant setting") { Task { await viewModel.saveDelegation(nil) } }
                                    .disabled(!viewModel.canEditDelegation)
                            }
                        }
                    } else {
                        Text("Subagent setting unavailable. Refresh before changing it or sending.")
                        Button("Refresh setting") { viewModel.fetchChatSettings() }.disabled(viewModel.isLoading || viewModel.isSavingDelegation)
                    }
                    if let error = viewModel.errorMessage { Text(error).foregroundStyle(.red) }
                }

                Section(header: Text("INSTRUCTIONS")) {
                    SettingsItemView(
                        title: "INSTRUCTIONS",
                        selectedValue: "Edit Instructions",
                        action: {
                            showingInstructionsEditor.toggle()
                        }
                    )
                }

                if let chatId = viewModel.chatId, !chatId.isEmpty {
                    Section {
                        DisclosureGroup("Technical Details") {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Conversation ID")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(chatId)
                                    .font(.footnote.monospaced())
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .gaiaReadableListContent()
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationBarTitle("Chat Settings", displayMode: .inline)
            .sheet(isPresented: $showingInstructionsEditor) {
                NavigationStack {
                    InstructionsEditorView(
                        showingInstructionsEditor: $showingInstructionsEditor,
                        initialInstructions: viewModel.instructions
                    )
                    .environmentObject(settingsManager)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }

    }

    private func detailRow(title: String, value: String) -> some View {
        GaiaDetailLabel(title: title, value: value)
    }
}
//
//struct ChatSettingsView_Previews: PreviewProvider {
//    static var previews: some View {
//        ChatSettingsView(viewModel: ChatSettingsViewModel(chatId: "1"))
//    }
//}


struct ChatModelSettingsSection: View {
    @ObservedObject var chat: ChatViewModel
    @State private var choosingModel = false

    var body: some View {
        Section("Model") {
            if chat.canChangeChatModel {
                Button { choosingModel = true } label: {
                    HStack {
                        Text(chat.selectedModel)
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("Choose model")
                .accessibilityValue(chat.selectedModel)
            } else {
                Text(chat.selectedModel).foregroundStyle(.secondary)
            }
            if chat.supportsFastMode {
                Toggle(isOn: $chat.fastMode) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Fast mode", systemImage: "bolt")
                        Text("Faster responses cost more. Applies to this model until you sign out.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(chat.isStartingRun || chat.isChangingChatModel)
            }
        }
        .sheet(isPresented: $choosingModel) { ChatModelPicker(chat: chat) }

        if let video = chat.videoProcessing {
            ChatVideoProcessingSection(chat: chat, video: video)
                .disabled(chat.isStartingRun || chat.isChangingChatModel)
        }
    }
}
