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
        if typeSize.isAccessibilitySize {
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
