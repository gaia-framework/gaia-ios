import GaiaSDK
import SwiftUI

struct VoiceSelectionView: View {
    let services: ServiceBundle
    @Binding var showingVoiceSelection: Bool
    @EnvironmentObject var settingsManager: SettingsManager
    @StateObject private var viewModel: VoiceSelectionViewModel
    @Environment(\.colorScheme) var colorScheme // Detect the current color scheme
    
    init(showingVoiceSelection: Binding<Bool>, services: ServiceBundle) {
        self._showingVoiceSelection = showingVoiceSelection
        self.services = services
        _viewModel = StateObject(wrappedValue: VoiceSelectionViewModel(services: services))
    }
    
    var body: some View {
        ZStack {
            Form {
                Section(header: Text("Select a Provider")) {
                    Picker("Provider", selection: $settingsManager.selectedVoicePlatform) {
                        Text("All").tag("All")
                        ForEach(Array(Set(viewModel.voices.map { $0.provider })).sorted(), id: \.self) { provider in
                            Text(provider).tag(provider)
                        }
                    }
                    .accessibilityIdentifier("speech.voice.provider")
                    .pickerStyle(MenuPickerStyle())
                    .tint(.secondary) // Use .tint to set the color of the selected item
                }
                
                Section(header: Text("Voices")) {
                    ForEach(filteredVoices) { voice in
                        Button(action: {
                            settingsManager.selectedVoice = voice.name
                            settingsManager.selectedVoicePlatform = voice.provider
                            showingVoiceSelection = false
                        }) {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(voice.name)
                                        .foregroundStyle(Color.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if let language = voice.language {
                                        Text(language)
                                            .font(.subheadline)
                                            .foregroundStyle(Color.secondary)
                                    }
                                    Text(voice.provider)
                                        .font(.caption)
                                        .foregroundColor(.secondary) // Explicitly set to secondary color
                                }
                                Spacer()
                                if settingsManager.selectedVoice == voice.name {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("speech.voice.\(voice.provider).\(voice.name)")
                    }
                }
                if let error = viewModel.errorMessage {
                    Section {
                        Text(error).foregroundStyle(Color.secondary)
                        Button("Retry voices") { viewModel.fetchVoices() }
                    }
                }
            }
            .gaiaReadableListContent()
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationBarTitle("Select a Voice", displayMode: .inline)
            .navigationBarItems(trailing: Button("Done") {
                showingVoiceSelection = false
            })
            .onChange(of: viewModel.voices) { _, voices in
                if !voices.isEmpty && !voices.contains(where: { $0.provider == settingsManager.selectedVoicePlatform }) {
                    settingsManager.selectedVoicePlatform = "All"
                }
            }
            .onAppear {
                viewModel.fetchVoices()
                // Ensure the selected provider is set correctly when the view appears
                if settingsManager.selectedVoicePlatform.isEmpty {
                    settingsManager.selectedVoicePlatform = "All"
                }
            }
            
            if viewModel.isLoading {
                LoadingOverlay(backgroundColor: Color(.systemGray6))
            }
        }
    }
    
    private var filteredVoices: [Voice] {
        if settingsManager.selectedVoicePlatform == "All" {
            return viewModel.voices
        } else {
            return viewModel.voices.filter { $0.provider == settingsManager.selectedVoicePlatform }
        }
    }
}

//struct VoiceSelectionView_Previews: PreviewProvider {
//    static var previews: some View {
//        VoiceSelectionView(showingVoiceSelection: .constant(true))
//            .environmentObject(SettingsManager())
//    }
//}
