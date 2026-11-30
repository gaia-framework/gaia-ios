import SwiftUI

struct SpeechToolsView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let services: ServiceBundle
    var body: some View {
        List {
            Section {
                NavigationLink { SpeechView(services: services) } label: {
                    tool("Create Speech", detail: "Turn text into spoken audio", icon: "speaker.wave.2.fill", color: .orange)
                }
                NavigationLink { TranscriptionView(service: services.speechService.transcription) } label: {
                    tool("Transcribe", detail: "Audio to text · File or live", icon: "text.bubble.fill", color: .blue)
                }
                NavigationLink { TranslationView(services: services) } label: {
                    tool("Translate", detail: "Live speech in another language", icon: "translate", color: .green)
                }
            } footer: {
                Text("Transcription keeps the spoken language. Translation changes it.")
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Speech")
        .navigationBarTitleDisplayMode(.inline)
    }
    private func tool(_ title: String, detail: String, icon: String, color: Color) -> some View {
        HStack(spacing: 14) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: icon).font(.title2).foregroundStyle(color)
                    .frame(width: 44, height: 44)
                    .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(.vertical, 12)
        }
    }
}
