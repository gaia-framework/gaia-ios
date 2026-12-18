import GaiaSDK
import SwiftUI

struct VoiceModelPicker: View {
    @ObservedObject var manager: VoiceSessionManager
    let onRetry: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Voice model").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if let reason = manager.catalog.unavailableReason {
                Text(reason).font(.subheadline).foregroundStyle(.secondary)
                Button("Check again", systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("voice.models.retry")
            } else if manager.models.isEmpty {
                ProgressView("Checking voice models…")
            } else {
                selection
            }
        }
        .pickerStyle(.menu)
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(manager.isConnected)
    }

    @ViewBuilder private var selection: some View {
        if typeSize.isAccessibilitySize {
            Menu {
                ForEach(manager.models) { model in
                    Button { manager.selectModel(model.id) } label: {
                        if model.id == manager.model?.id {
                            Label(model.callLabel, systemImage: "checkmark")
                        } else { Text(model.callLabel) }
                    }.disabled(!model.canStartCall)
                }
            } label: { accessibleSelection(modelLabel) }
                .accessibilityLabel("Model, \(modelLabel)")
        } else {
            Picker("Model", selection: Binding(get: { manager.model?.id ?? "" }, set: manager.selectModel)) {
                if manager.model == nil { Text("Select a model").tag("") }
                ForEach(manager.models) { model in
                    Text(model.callLabel).tag(model.id).disabled(!model.canStartCall)
                }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        if let model = manager.model {
            voicePicker(for: model)
            if model.toolHandlingModes.count > 1 {
                Text("Tool handling").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Menu {
                    Picker("Tool handling", selection: $manager.toolHandling) {
                        ForEach(LiveToolHandling.allCases, id: \.self) { choice in
                            Text(choice.label).tag(choice)
                        }
                    }
                } label: { accessibleSelection(manager.toolHandling.label) }
                .accessibilityLabel("Tool handling")
                .accessibilityValue(manager.toolHandling.label)
                .accessibilityIdentifier("voice.toolHandling")
            }
            if model.supportsCamera || (model.isLive && !model.capabilities.textContext) {
                Divider()
                LiveCameraInfo(model: model)
            }
        } else {
            Text("The previous model is unavailable. Choose another model.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func voicePicker(for model: VoiceModel) -> some View {
        Text("Voice").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        if model.needsVoiceSearch {
            SearchableCallVoicePicker(model: model, selection: $manager.selectedVoice,
                                      labelInset: typeSize.isAccessibilitySize ? 0 : 12)
        } else if typeSize.isAccessibilitySize {
            Menu {
                ForEach(model.voices) { voice in
                    Button { manager.selectedVoice = voice.id } label: {
                        if voice.id == manager.selectedVoice { Label(voice.displayName, systemImage: "checkmark") }
                        else { Text(voice.displayName) }
                    }
                }
            } label: { accessibleSelection(voiceLabel) }
                .accessibilityLabel("Voice, \(voiceLabel)")
        } else {
            Picker("Voice", selection: $manager.selectedVoice) {
                ForEach(model.voices) { voice in Text(voice.displayName).tag(voice.id) }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }

    private var modelLabel: String {
        manager.model?.callLabel ?? "Select a model"
    }
    private var voiceLabel: String {
        manager.model?.voices.first { $0.id == manager.selectedVoice }?.displayName ?? "Select a voice"
    }
    private func accessibleSelection(_ title: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down").font(.caption).accessibilityHidden(true)
        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
    }
}

struct SearchableCallVoicePicker: View {
    let model: VoiceModel
    @Binding var selection: String
    var labelInset: CGFloat = 0
    @State private var showing = false
    @State private var query = ""

    var body: some View {
        Button {
            query = ""
            showing = true
        } label: {
            HStack {
                Text(model.voices.first { $0.id == selection }?.displayName ?? "Select a voice")
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
            }
            .padding(.horizontal, labelInset)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityHint("Search voices by name, language or tone")
        .sheet(isPresented: $showing) {
            NavigationStack {
                let matches = model.matchingVoices(query)
                List(matches) { voice in
                    Button {
                        selection = voice.id
                        showing = false
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(voice.displayName).foregroundStyle(Color.primary)
                                if let tone = voice.tone, !tone.isEmpty {
                                    Text(tone).font(.subheadline).foregroundStyle(Color.secondary)
                                }
                            }
                            Spacer()
                            if selection == voice.id {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == voice.id ? .isSelected : [])
                }
                .overlay {
                    if matches.isEmpty { ContentUnavailableView.search(text: query) }
                }
                .searchable(text: $query, prompt: "Name, language or tone")
                .navigationTitle("Voice")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showing = false }
                    }
                }
            }
        }
    }
}
