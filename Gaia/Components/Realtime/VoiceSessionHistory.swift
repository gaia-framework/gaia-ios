import SwiftUI

struct VoiceHistorySelection: Identifiable {
    let id: String
    let conversationId: String
}

struct VoiceSessionHistory: View {
    let selection: VoiceHistorySelection
    let services: ServiceBundle
    @StateObject private var session: LiveVoiceSession
    @Environment(\.dismiss) private var dismiss

    init(selection: VoiceHistorySelection, services: ServiceBundle) {
        self.selection = selection
        self.services = services
        _session = StateObject(wrappedValue: LiveVoiceSession(services: services))
    }

    var body: some View {
        NavigationStack {
            LiveCallDetails(session: session, services: services)
                .navigationTitle("Saved voice conversation")
                .toolbar { Button("Done") { dismiss() } }
        }
        .modifier(GoogleDownloadPresentation(service: services.integrationService))
        .task { session.review(sessionId: selection.id, conversationId: selection.conversationId) }
        .onDisappear { session.dispose() }
        .onReceive(NotificationCenter.default.publisher(for: .gaiaSessionEnding)) { _ in session.dispose(); dismiss() }
    }
}
