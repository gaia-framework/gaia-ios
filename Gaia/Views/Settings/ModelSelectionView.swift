import GaiaSDK
import SwiftUI

struct ModelSelectionView: View {
    let services: ServiceBundle
    @Binding var showingModelSelection: Bool
    @EnvironmentObject var settingsManager: SettingsManager
    @StateObject private var viewModel: ModelSelectionViewModel
    @Environment(\.colorScheme) var colorScheme // Detect the current color scheme
    @State private var selectedProvider: String = "All"
    
    init(showingModelSelection: Binding<Bool>, services: ServiceBundle) {
        self._showingModelSelection = showingModelSelection
        self.services = services
        _viewModel = StateObject(wrappedValue: .init(services: services))
    }
    
    var body: some View {
        ZStack {
            VStack {
                Form {
                    Section(header: Text("SELECT A PROVIDER")) {
                        Picker("Provider", selection: $selectedProvider) {
                            Text("All").tag("All")
                            ForEach(Array(Set(viewModel.models.map { $0.model.provider })).sorted(), id: \.self) { provider in
                                Text(provider).tag(provider)
                            }
                        }
                        .pickerStyle(MenuPickerStyle())
                        .tint(.secondary) // Use .tint to set the color of the selected item
                    }
                    
                    Section(header: Text("MODELS")) {
                        ForEach(filteredModels) { identifiableModel in
                            Button(action: {
                                settingsManager.selectedModel = identifiableModel.model.id
                                showingModelSelection = false
                            }) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(identifiableModel.model.name)
                                            .foregroundStyle(.primary)
                                        Text(identifiableModel.model.id)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if settingsManager.selectedModel == identifiableModel.model.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .gaiaReadableListContent()
                .background(Color(uiColor: .systemGroupedBackground))
                .navigationBarTitle("Select a Model", displayMode: .inline)
                .navigationBarItems(trailing: Button("Done") {
                    showingModelSelection = false
                })
            }
            
            if viewModel.isLoading {
                LoadingOverlay(backgroundColor: Color(.systemGray6))
            }
        }
        .onAppear {
            viewModel.fetchModels()
        }
        .onChange(of: viewModel.models.map(\.id)) { _, _ in
            settingsManager.reconcileSelectedModel(with: viewModel.models)
        }
    }
    
    private var filteredModels: [IdentifiableModel] {
        if selectedProvider == "All" {
            return viewModel.models
        } else {
            return viewModel.models.filter { $0.model.provider == selectedProvider }
        }
    }
}

//struct ModelSelectionView_Previews: PreviewProvider {
//    static var previews: some View {
//        ModelSelectionView(showingModelSelection: .constant(true))
//            .environmentObject(SettingsManager())
//    }
//}
