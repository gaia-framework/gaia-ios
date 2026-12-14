import GaiaSDK
import SwiftUI

struct CompanionSettings: View {
    @ObservedObject var center: CompanionCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ready = false
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                Toggle("AI Companion", isOn: $center.prefs.enabled)
                    .accessibilityIdentifier("companion.enabled")
            } footer: {
                Text("Turn off to hide the companion everywhere and stop reaction requests. Your choices are saved on this device.")
            }
            if center.prefs.enabled {
                Section {
                    CompanionScene(frame: CompanionFrame(style: center.prefs.style, preview: true),
                                   still: center.prefs.still, ready: $ready)
                        .frame(height: 160)
                        .frame(maxWidth: .infinity)
                    Picker("Motion style", selection: $center.prefs.style) {
                        Text("Calm").tag(CompanionDirection.Style.calm)
                        Text("Balanced").tag(CompanionDirection.Style.balanced)
                        Text("Lively").tag(CompanionDirection.Style.lively)
                    }
                    .pickerStyle(.segmented)
                    .disabled(reduceMotion || center.prefs.still)
                    Toggle("Always show a still image", isOn: $center.prefs.still)
                } header: {
                    Text("Preview")
                } footer: {
                    Text(reduceMotion ? "Reduce Motion is on. The companion will stay still." :
                         "This preview runs locally. Still images use no AI reactions.")
                }
                Section {
                    Toggle("Show in new voice calls", isOn: $center.prefs.auto)
                    Picker("Text chats", selection: $center.prefs.chat) {
                        Text("Off").tag(CompanionPreferences.Chat.off)
                        Text("Activity").tag(CompanionPreferences.Chat.activity)
                        Text("Expressive").tag(CompanionPreferences.Chat.expressive)
                    }
                    Picker("Background tasks", selection: $center.prefs.background) {
                        Text("Off").tag(CompanionPreferences.Background.off)
                        Text("Key updates").tag(CompanionPreferences.Background.important)
                        Text("All activity").tag(CompanionPreferences.Background.all)
                    }
                } header: {
                    Text("Where to show")
                } footer: {
                    Text("Activity follows progress locally. Expressive adds AI reactions for new messages. Background tasks follow work when you leave a chat in GAIA. Key updates show approvals and results.")
                }
                Section {
                    Toggle("Personalize AI reactions", isOn: $center.prefs.personalize)
                } header: {
                    Text("AI reactions")
                } footer: {
                    Text("Animated Live calls can share up to four recent captions with GAIA, up to 480 characters each. Expressive chats use the current run. Personalization lets GAIA use available identity and memory context. AI reactions may incur model costs.")
                }
            }
            Section {
                Button("Reset companion settings") { confirmReset = true }
                    .confirmationDialog("Reset companion settings?", isPresented: $confirmReset) {
                        Button("Reset settings", role: .destructive) { center.prefs = CompanionPreferences() }
                    }
            }
        }
        .navigationTitle("AI Companion")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { center.previewing = true }
        .onDisappear { center.previewing = false }
    }
}

#Preview("AI Companion") {
    NavigationStack {
        CompanionSettings(center: CompanionCenter(
            client: GaiaClient(endpoint: URL(fileURLWithPath: "/"), apiKey: ""), persistent: false))
    }
}
