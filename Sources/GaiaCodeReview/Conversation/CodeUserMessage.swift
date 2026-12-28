import SwiftUI

public struct CodeUserMessage: View {
    private let question: String
    private let sentModel: String?

    public init(question: String, sentModel: String? = nil) {
        self.question = question
        self.sentModel = sentModel
    }
    #if os(macOS)
    @State private var selecting = false
    #endif

    private func copy(_ value: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        #else
        UIPasteboard.general.string = value
        #endif
    }

    private var bubble: some View {
        Text(verbatim: question)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            #if os(macOS)
            // Keep the sender label on its own element. AppKit can recurse
            // resolving a custom label on a selectable text view after an append.
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            #endif
            .accessibilityLabel(Text("You: \(question)"))
    }

    public var body: some View {
        Group {
            if let sentModel, !sentModel.isEmpty {
                bubble
                    #if os(macOS)
                    // AppKit's text menu consumes right-click. Offer partial
                    // selection in a popover without losing the message menu.
                    .textSelection(.disabled)
                    .popover(isPresented: $selecting) {
                        ScrollView {
                            Text(verbatim: question)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                        }
                        .frame(width: 360)
                        .frame(maxHeight: 320)
                        .fixedSize(horizontal: false, vertical: true)
                        .privacySensitive()
                    }
                    #endif
                    .accessibilityCustomContent("Sent to", Text(verbatim: sentModel))
                    .help("Sent to \(sentModel)")
                    #if os(iOS)
                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14))
                    #endif
                    .contextMenu {
                        Section("Sent to \(sentModel)") {
                            Button("Copy message", systemImage: "doc.on.doc") { copy(question) }
                            #if os(macOS)
                            Button("Select text…", systemImage: "text.cursor") { selecting = true }
                            #endif
                            Button("Copy model ID", systemImage: "cpu") { copy(sentModel) }
                        }
                    }
            } else {
                bubble
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 24)
    }
}
