import GaiaSDK
import SwiftUI

/// The caller supplies trusted navigation and services. Labels and values never
/// become destinations, symbols, event names or arbitrary SwiftUI modifiers.
struct AnswerContext {
    let conversation: String
    let client: ConversationsClient
    let services: AnswerServices?
    let insertDraft: (String) -> Bool
    let jump: (AnswerEntry.Link) -> Void
    let authority = OAuthCredentialState.shared.currentAuthority
    let profile = ServerProfile.current

    var current: Bool { authority == OAuthCredentialState.shared.currentAuthority && profile == ServerProfile.current }
}

struct AnswerSurface: View {
    let entry: AnswerEntry
    let context: AnswerContext?
    @StateObject private var choices = AnswerChoices()
    @State private var expanded = true
    @State private var plain = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var actionLayout: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
    }

    private var target: AnswerChoices.Target? {
        guard let context, context.current else { return nil }
        return .init(conversation: context.conversation, parts: entry.parts, earlier: entry.earlier,
                     authority: context.authority, profile: context.profile)
    }

    var body: some View {
        let tree = AnswerTree(answer: entry.answer, inputs: choices.inputs, change: choices.change) { node, reminder in
            AnyView(AnswerConnected(node: node, reminder: reminder, context: context))
        }
        VStack(alignment: .leading, spacing: 14) {
            actionLayout {
                Button { expanded.toggle() } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: "square.stack.3d.up.fill").foregroundStyle(.tint)
                        Text(verbatim: entry.answer.title).font(.headline).multilineTextAlignment(.leading)
                        Spacer(minLength: 2)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: entry.answer.title))
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("answer.expand")
                if expanded {
                    Button { plain.toggle() } label: {
                        Text(plain ? "Interactive" : "Text view").font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.tint.opacity(0.1), in: Capsule())
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.layoutPriority(1).accessibilityIdentifier("answer.text")
                }
            }
            if let context {
                if let previous = entry.previous {
                    Button("Previous version", systemImage: "arrow.up") { context.jump(previous) }.font(.subheadline)
                }
                if let newer = entry.newer {
                    Button("Updated version", systemImage: "arrow.down") { context.jump(newer) }.font(.subheadline)
                }
            }
            if expanded {
                Divider()
                if plain {
                    ForEach(tree.nodes.filter { $0.kind != .divider }) { node in
                        VStack(alignment: .leading, spacing: 4) {
                            if !node.label.isEmpty { Text(verbatim: node.label).bold() }
                            if !node.value.isEmpty && node.kind != .button { Text(verbatim: node.value) }
                            ForEach(node.items.indices, id: \.self) { index in
                                Text(verbatim: "• " + node.items[index].line)
                            }
                        }.textSelection(.enabled)
                    }
                } else {
                    if tree.nodes.contains(where: { $0.kind == .input || $0.kind == .date }) {
                        Label("AI-generated fields. Keep private information out of them. Text and dates stay in this view.",
                              systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(tree.children(of: "")) { node in
                        AnswerBlock(node: node, tree: tree)
                    }
                    if choices.status != .local { syncFooter }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).stroke(.secondary.opacity(0.22)) }
        .task(id: target) { await choices.connect(target, client: context?.client) }
        .onDisappear { Task { await choices.flush() } }
    }

    private var syncFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            actionLayout {
                Label(choices.status.rawValue, systemImage: "lock").foregroundStyle(.secondary)
                if !typeSize.isAccessibilitySize { Spacer() }
                if choices.status == .failed || choices.status == .conflict {
                    Button { Task { await choices.retry() } } label: {
                        Text(choices.status == .failed ? "Retry" : "Load latest")
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                } else if choices.status != .loading && entry.answer.controls.contains(where: { choices.inputs[$0.id] != nil }) {
                    Button { choices.reset() } label: {
                        Text("Reset choices").frame(minHeight: 44).contentShape(Rectangle())
                    }
                }
            }
            if choices.status == .conflict {
                Text("Load latest replaces your unsaved choices with the saved version.").foregroundStyle(.secondary)
            }
            if choices.status == .saved && entry.answer.nodes.contains(where: { $0.kind == .metric }) {
                Text("Changes update this card only.").foregroundStyle(.secondary)
            }
        }.font(.footnote)
    }
}

#if DEBUG
/// A disposable, simulator-only loopback session. Never read the app's bearer token.
struct AnswerAcceptanceView: View {
    let client: GaiaClient
    let conversation: String
    @State private var messages: [ChatMessage] = []
    @State private var history = AnswerHistory()
    @State private var failed = false
    @State private var draft = ""

    var body: some View {
        let answers = history.index(messages[...])
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 18) {
                    if failed { Text("Couldn’t load fixture") }
                    ForEach(messages) { message in
                        ChatRow(message: message, voiceName: "", platform: "", readAloudAction: { _, _, _ in },
                                approvalDecisionInFlight: nil, approveAction: nil, rejectAction: nil,
                                realtimeToolApprovalDecisionAction: nil, answers: answers[message.id],
                                answerContext: AnswerContext(conversation: conversation, client: client.conversations,
                                    services: AnswerServices(client), insertDraft: { text in
                                        guard draft.isEmpty else { return false }
                                        draft = text
                                        return true
                                    }, jump: { proxy.scrollTo($0, anchor: .top) }))
                    }
                }.padding().frame(maxWidth: 720)
            }
            .safeAreaInset(edge: .bottom) {
                if !draft.isEmpty { Text(verbatim: draft).padding().background(.regularMaterial) }
            }
        }.task {
            do {
                let records = try await client.conversations.fetchMessages(chatId: conversation)
                messages = records.filter { $0.role == "assistant" && $0.content.contains(where: \.isCompletedAnswer) }
                    .map { ChatMessage(apiMessage: $0) }
            } catch { failed = true }
        }
    }
}
#endif
