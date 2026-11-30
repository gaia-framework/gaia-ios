import SwiftUI

struct VoiceConversationHistory: View {
    let services: ServiceBundle
    @StateObject private var model: VoiceConversationHistoryModel
    @State private var selection: VoiceHistorySelection?
    @Environment(\.dismiss) private var dismiss

    init(conversationId: String, services: ServiceBundle) {
        self.services = services
        _model = StateObject(wrappedValue: VoiceConversationHistoryModel(conversationId: conversationId, service: services.voiceService))
    }

    var body: some View {
        NavigationStack {
            List {
                if let error = model.error { Text(error).foregroundStyle(.red) }
                Button("Refresh calls") { model.load() }.disabled(model.busy)
                if model.busy { ProgressView() }
                if !model.busy && model.sessions.isEmpty { Text("No saved Live calls in this conversation.") }
                ForEach(model.sessions) { session in
                    Button {
                        selection = VoiceHistorySelection(id: session.sessionId, conversationId: session.conversationId)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(Date(timeIntervalSince1970: session.startedAt / 1000), style: .date)
                            Text(Date(timeIntervalSince1970: session.startedAt / 1000), style: .time)
                            Text(session.status).font(.caption)
                        }
                    }
                    .accessibilityIdentifier("voice.history.session.\(session.sessionId)")
                }
                if model.nextCursor != nil { Button("Older calls") { model.load(older: true) }.disabled(model.busy) }
            }
            .gaiaReadableContent()
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Call history")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .onAppear { model.load() }
        .onDisappear { model.dispose() }
        .sheet(item: $selection) { VoiceSessionHistory(selection: $0, services: services) }
        .onReceive(NotificationCenter.default.publisher(for: .gaiaSessionEnding)) { _ in model.dispose(); dismiss() }
    }
}
