import GaiaSDK
import SwiftUI

struct ToolSettingsView: View {
    @EnvironmentObject private var settingsManager: SettingsManager
    @EnvironmentObject private var appSession: AppSessionStore
    @State private var searchText = ""

    var body: some View {
        List {
            if let account = appSession.interactiveAccount,
               searchText.isEmpty || "Interactive answers".localizedCaseInsensitiveContains(searchText) {
                Section {
                    Picker("Interactive answers", selection: Binding(
                        get: { settingsManager.answerMode(for: account) },
                        set: { settingsManager.setAnswerMode($0, for: account) }
                    )) {
                        Text("Off").tag(SettingsManager.AnswerMode.off)
                        Text("On request").tag(SettingsManager.AnswerMode.onRequest)
                        Text("Automatic").tag(SettingsManager.AnswerMode.automatic)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Label("Interactive answers", systemImage: "square.stack.3d.up")
                } footer: {
                    Text("Show charts and controls in personal chats. Choose On request to enable Interactive for just one reply. An answer may take an extra model turn. Saved answers stay available in every mode.")
                }
            }
            if appSession.availableTools.isEmpty && appSession.interactiveAccount == nil {
                ContentUnavailableView(
                    "No Tools Loaded",
                    systemImage: "hammer.circle",
                    description: Text("Available tool functions will appear here after the app loads them from the backend.")
                )
            } else {
                ForEach(filteredTools) { tool in
                    Section {
                        ForEach(tool.functions, id: \.name) { function in
                            Toggle(isOn: Binding(
                                    get: { settingsManager.enabledTools[function.name] ?? false },
                                    set: { settingsManager.setToolEnabled(function.name, isEnabled: $0) }
                                )
                            ) {
                                Text(function.name)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .toggleStyle(.switch)
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tool.id)
                            Text(tool.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text("Provider: \(tool.provider)")
                    }
                }
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Tools")
        .searchable(text: $searchText, prompt: "Search tools or functions")
        .onAppear {
            settingsManager.seedAvailableTools(appSession.availableTools)
        }
    }

    private var filteredTools: [ToolInfo] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return appSession.availableTools
        }

        return appSession.availableTools.compactMap { tool in
            let matchingFunctions = tool.functions.filter { function in
                function.name.localizedCaseInsensitiveContains(query)
                    || (function.description?.localizedCaseInsensitiveContains(query) ?? false)
            }

            let toolMatches = tool.id.localizedCaseInsensitiveContains(query)
                || tool.provider.localizedCaseInsensitiveContains(query)
                || tool.description.localizedCaseInsensitiveContains(query)

            if toolMatches {
                return tool
            }

            guard !matchingFunctions.isEmpty else {
                return nil
            }

            return ToolInfo(
                id: tool.id,
                description: tool.description,
                provider: tool.provider,
                functions: matchingFunctions
            )
        }
    }
}