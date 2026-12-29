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
    @State private var presentation = AnswerPresentation()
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
        let tree = AnswerTree(answer: entry.answer, inputs: choices.inputs, change: choices.change,
                              presentation: presentation) { node, reminder in
            AnyView(AnswerConnected(node: node, reminder: reminder, context: context, state: presentation.reminder(for: node.id)))
        }
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Button { expanded.toggle() } label: {
                    HStack(alignment: .firstTextBaseline) {
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: "square.stack.3d.up.fill").foregroundStyle(.tint)
                        }
                        Text(verbatim: entry.answer.title)
                            .font(.headline).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption).dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: entry.answer.title))
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("answer.expand")
                if expanded || entry.previous != nil || entry.newer != nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) { actions }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 0) { actions }
                    }
                }
            }.font(.subheadline)
            if expanded {
                Divider()
                if tree.hasFixedEstimates {
                    Label("Some estimates are fixed and won’t change with your selections.", systemImage: "info.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if plain {
                    ForEach(tree.textSections) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            if !section.title.isEmpty {
                                Text(verbatim: section.title).font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
                            }
                            ForEach(section.lines.indices, id: \.self) { i in
                                Text(verbatim: section.lines[i])
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    }
                } else {
                    if tree.nodes.contains(where: { $0.kind == .input || $0.kind == .date }) {
                        Text("Text and dates stay on this card. Avoid entering private details.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(tree.children(of: "")) { node in
                        AnswerBlock(node: node, tree: tree)
                    }
                }
                if choices.status != .local { syncFooter }
            }
        }
        .padding(typeSize.isAccessibilitySize ? 10 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).stroke(.secondary.opacity(0.22)) }
        .task(id: target) { await choices.connect(target, client: context?.client) }
        .onDisappear { Task { await choices.flush() } }
    }

    @ViewBuilder private var actions: some View {
        if expanded {
            Button { plain.toggle() } label: {
                Label(plain ? "Interactive" : "Text view", systemImage: plain ? "slider.horizontal.3" : "text.alignleft")
                    .font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityIdentifier("answer.text")
        }
        if let context {
            if let previous = entry.previous {
                Button { context.jump(previous) } label: {
                    Label("Previous version", systemImage: "arrow.up").frame(minHeight: 44).contentShape(Rectangle())
                }
            }
            if let newer = entry.newer {
                Button { context.jump(newer) } label: {
                    Label("Updated version", systemImage: "arrow.down").frame(minHeight: 44).contentShape(Rectangle())
                }
            }
        }
    }

    private var syncFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            actionLayout {
                Label(choices.status.rawValue, systemImage: choices.status == .conflict || choices.status == .failed
                          ? "exclamationmark.triangle" : "lock").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
            if choices.status == .saved {
                Text("Your choices aren’t added to the chat.").foregroundStyle(.secondary)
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
                        ChatRow(message: message, voiceName: "", platform: "", readAloudAction: { _, _, _ in /* Audio playback is disabled in this row. */ },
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
