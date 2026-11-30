import GaiaSDK
import SwiftUI

struct ChatsView: View {
    private struct ConversationDestination: Hashable, Identifiable {
        let id: String
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var appSession: AppSessionStore
    let services: ServiceBundle
    @State private var isShowingSettings = false
    @State private var isEditing = false
    @State private var selectedChats = Set<String>()
    @State private var isShowingDeleteConfirmation = false
    @State private var searchText = ""
    @State private var selectedConversation: ConversationDestination?
    @State private var isPresentingNewConversation = false
    @State private var newConversationGeneration = UUID()

    init(services: ServiceBundle) {
        self.services = services
    }

    var body: some View {
        ZStack {
            // Main content
            List {
                if filteredChats.isEmpty && searchText.isEmpty {
                    ContentUnavailableView(
                        "No Chats Yet",
                        systemImage: "message",
                        description: Text("Start a new conversation to see it appear here with unread and activity updates.")
                    )
                } else if filteredChats.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(filteredChats) { chat in
                        if isEditing {
                            ChatItem(
                                chat: chat,
                                isEditing: true,
                                isSelected: selectedChats.contains(chat.id),
                                toggleSelection: { toggleSelection(for: chat.id) }
                            )
                            .listRowBackground(Color.clear)
                        } else {
                            Button(action: {
                                selectedConversation = ConversationDestination(id: chat.id)
                            }) {
                                ChatItem(
                                    chat: chat,
                                    isEditing: false,
                                    isSelected: false,
                                    toggleSelection: {}
                                )
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .gaiaReadableListContent()
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Chats")
            .gaiaLibraryTitleDisplayMode()
            .searchable(text: $searchText, placement: .gaiaLibrary(horizontalSizeClass: horizontalSizeClass))
            .refreshable {
                await appSession.refreshConversations()
            }
            .onAppear {
                Task {
                    await appSession.refreshConversations()
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if isEditing {
                        Button(action: {
                            isEditing.toggle()
                            selectedChats.removeAll()
                        }) {
                            Text("Done")
                        }
                    } else {
                        Menu {
                            Button(action: {
                                isEditing.toggle()
                            }) {
                                Text("Select Chats")
                                Image(systemName: "checkmark.circle")
                            }
                            Button(action: {
                                isShowingSettings = true
                            }) {
                                Text("Settings")
                                Image(systemName: "gear")
                            }
                        } label: {
                            Text("Edit")
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: {
                        newConversationGeneration = UUID()
                        isPresentingNewConversation = true
                    }) {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("New chat")
                }
            }
            // Bottom toolbar for editing mode
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isEditing {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        selectionButtons
                    }
                    VStack(spacing: 8) {
                        selectionButtons
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .gaiaReadableContent()
                .background(.bar)
            }
        }
        .sheet(isPresented: $isShowingSettings) {
            NavigationStack {
                SettingsView(services: services)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { isShowingSettings = false }
                        }
                    }
            }
        }
        .navigationDestination(item: $selectedConversation) { destination in
            ChatView(viewModel: ChatViewModel(services: services, id: destination.id), services: services)
        }
        .navigationDestination(isPresented: $isPresentingNewConversation) {
            ChatView(viewModel: ChatViewModel(services: services, id: nil), services: services).id(newConversationGeneration)
        }
        .alert(isPresented: $isShowingDeleteConfirmation) {
            Alert(
                title: Text("Delete Chats"),
                message: Text("Are you sure you want to delete the selected chats?"),
                primaryButton: .destructive(Text("Delete")) {
                    selectedChats.removeAll()
                    isEditing.toggle()
                },
                secondaryButton: .cancel()
            )
        }
    }

    @ViewBuilder
    private var selectionButtons: some View {
        Button("Select All") {
            selectedChats = Set(filteredChats.map { $0.id })
        }
        .frame(maxWidth: .infinity)
        Button("Delete", role: .destructive) {
            isShowingDeleteConfirmation = true
        }
        .frame(maxWidth: .infinity)
    }

    private func toggleSelection(for chatID: String) {
        if selectedChats.contains(chatID) {
            selectedChats.remove(chatID)
        } else {
            selectedChats.insert(chatID)
        }
    }

    private var filteredChats: [Chat] {
        if searchText.isEmpty {
            return appSession.conversations
        } else {
            return appSession.conversations.filter { chat in
                chat.title.localizedCaseInsensitiveContains(searchText)
            }
        }
    }
}
