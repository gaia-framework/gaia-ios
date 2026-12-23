import GaiaSDK
import SwiftUI

struct ChatSections {
    let pinned: [Chat]
    let recent: [Chat]

    init(filtered chats: [Chat]) {
        pinned = chats.filter(\.isPinned).sorted {
            if $0.pinnedAt == $1.pinnedAt { return $0.id < $1.id }
            return ($0.pinnedAt ?? "") > ($1.pinnedAt ?? "")
        }
        recent = chats.filter { !$0.isPinned }
    }
}

struct ChatsView: View {
    private struct ConversationDestination: Hashable, Identifiable {
        let id: String
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var appSession: AppSessionStore
    let services: ServiceBundle
    @State private var isShowingSettings = false
    @State private var isEditing = false
    @State private var pinsExpanded = true
    @AccessibilityFocusState private var focusedChat: String?
    @State private var selectedChats = Set<String>()
    @State private var pendingDeletion: AppSessionStore.ChatDeletion?
    @State private var searchText = ""
    @State private var selectedConversation: ConversationDestination?
    @State private var isPresentingNewConversation = false
    @State private var newConversationGeneration = UUID()

    init(services: ServiceBundle) {
        self.services = services
    }

    var body: some View {
        let filteredChats = appSession.conversations(matching: searchText)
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
                    let sections = ChatSections(filtered: filteredChats)
                    if !sections.pinned.isEmpty {
                        Section {
                            if showPinned {
                                chatRows(sections.pinned)
                            }
                        } header: {
                            pinnedHeader(count: sections.pinned.count)
                        }
                    }
                    if sections.pinned.isEmpty {
                        chatRows(sections.recent)
                    } else if !sections.recent.isEmpty {
                        Section {
                            chatRows(sections.recent)
                        } header: {
                            sectionTitle("Recent", symbol: "clock")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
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
                        selectionButtons(for: filteredChats)
                    }
                    VStack(spacing: 8) {
                        selectionButtons(for: filteredChats)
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
        .disabled(appSession.deletingChats)
        .onChange(of: filteredChats.map(\.id)) { _, visible in
            selectedChats.formIntersection(visible)
        }
        .onReceive(NotificationCenter.default.publisher(for: .gaiaSessionEnding)) { _ in
            pendingDeletion = nil
            selectedChats.removeAll()
            isEditing = false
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
        .alert("Couldn’t update pin", isPresented: Binding(get: { appSession.pinNotice != nil },
            set: { if !$0 { appSession.pinNotice = nil } })) {
            Button("OK") { appSession.pinNotice = nil }
        } message: { Text(appSession.pinNotice ?? "") }
        .alert("Deletion stopped", isPresented: Binding(get: { appSession.deletionNotice != nil },
            set: { if !$0 { appSession.deletionNotice = nil } })) {
            Button("OK") { appSession.deletionNotice = nil }
        } message: { Text(appSession.deletionNotice ?? "") }
        .alert(item: $pendingDeletion) { proposal in
            deletionConfirmation(proposal)
        }
    }

    private func deletionConfirmation(_ proposal: AppSessionStore.ChatDeletion) -> Alert {
        let count = proposal.ids.count
        return Alert(
            title: count == 1 ? Text("Delete this chat?") : Text("Delete \(count) chats?"),
            message: Text("This removes the selected chats from all your devices and closes their delegated work. You can’t undo this."),
            primaryButton: .destructive(Text("Delete")) {
                guard isEditing, searchText == proposal.query, selectedChats == Set(proposal.ids) else {
                    appSession.cancelDeletion(proposal)
                    return
                }
                Task {
                    if await appSession.deleteChats(proposal, using: services.messageService) {
                        selectedChats.removeAll()
                        isEditing = false
                    }
                }
            },
            secondaryButton: .cancel { appSession.cancelDeletion(proposal) }
        )
    }

    private var showPinned: Bool {
        pinsExpanded || !searchText.isEmpty || isEditing
    }

    private func sectionTitle(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color(uiColor: .secondaryLabel))
            .textCase(nil)
    }

    @ViewBuilder
    private func pinnedHeader(count: Int) -> some View {
        let title = sectionTitle("Pinned", symbol: "pin.fill")
        if isEditing || !searchText.isEmpty {
            title
        } else {
            Button {
                pinsExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    title
                    Text(count, format: .number)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                    Spacer()
                    Image(systemName: pinsExpanded ? "chevron.down" : "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Pinned chats, \(count)")
            .accessibilityValue(pinsExpanded ? Text("Expanded") : Text("Collapsed"))
            .accessibilityIdentifier("chats.togglePins")
        }
    }

    private func chatRows(_ chats: [Chat]) -> some View {
        ForEach(chats) { chat in
            if isEditing {
                let selected = selectedChats.contains(chat.id)
                Button { toggleSelection(for: chat.id) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                            .accessibilityHidden(true)
                        ChatItem(chat: chat, title: appSession.displayTitle(for: chat))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            } else {
                Button { selectedConversation = ConversationDestination(id: chat.id) } label: {
                    HStack {
                        ChatItem(chat: chat, title: appSession.displayTitle(for: chat))
                        if appSession.pendingPins[chat.id] != nil {
                            ProgressView().accessibilityLabel("Updating pin")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chats.row." + chat.id)
                .accessibilityFocused($focusedChat, equals: chat.id)
                .contextMenu { pinAction(chat) }
                .swipeActions(edge: .leading, allowsFullSwipe: false) { pinAction(chat) }
            }
        }
    }

    @ViewBuilder
    private func pinAction(_ chat: Chat) -> some View {
        if chat.pinRevision != nil {
            Button {
                Task {
                    await appSession.setPin(chat.id, pinned: !chat.isPinned)
                    guard let saved = appSession.conversations.first(where: { $0.id == chat.id }),
                          saved.isPinned != chat.isPinned else { return }
                    if !chat.isPinned { pinsExpanded = true }
                    await Task.yield()
                    focusedChat = chat.id
                }
            } label: {
                if chat.isPinned {
                    Label("Unpin chat", systemImage: "pin.slash")
                } else {
                    Label("Pin chat", systemImage: "pin")
                }
            }
            .disabled(appSession.pendingPins[chat.id] != nil)
            .tint(.accentColor)
        }
    }

    @ViewBuilder
    private func selectionButtons(for filteredChats: [Chat]) -> some View {
        Button("Select All") {
            selectedChats = Set(filteredChats.map { $0.id })
        }
        .disabled(filteredChats.isEmpty)
        .frame(maxWidth: .infinity)
        Button(role: .destructive) {
            pendingDeletion = appSession.prepareDeletion(selected: selectedChats, matching: searchText)
        } label: {
            if appSession.deletingChats { ProgressView().accessibilityLabel("Deleting chats") }
            else { Text("Delete") }
        }
        .disabled(selectedChats.isEmpty)
        .frame(maxWidth: .infinity)
    }

    private func toggleSelection(for chatID: String) {
        if selectedChats.contains(chatID) {
            selectedChats.remove(chatID)
        } else {
            selectedChats.insert(chatID)
        }
    }
}
