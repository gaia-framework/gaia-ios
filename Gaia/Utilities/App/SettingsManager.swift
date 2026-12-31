import GaiaSDK
import Foundation
import Combine

class SettingsManager: ObservableObject {
    private let defaults: UserDefaults

    static let preferredDefaultModel = "openai/gpt-5.4"

    @Published var selectedModel: String {
        didSet {
            defaults.set(selectedModel, forKey: "selectedModel")
        }
    }
    
    @Published var selectedVoice: String {
        didSet {
            defaults.set(selectedVoice, forKey: "selectedVoice")
        }
    }
    
    @Published var selectedVoicePlatform: String {
        didSet {
            defaults.set(selectedVoicePlatform, forKey: "selectedVoicePlatform")
        }
    }
    
    @Published var instructions: String {
        didSet {
            defaults.set(instructions, forKey: "instructions")
        }
    }

    @Published var favoriteVoiceKeys: [String] {
        didSet {
            defaults.set(favoriteVoiceKeys, forKey: "favoriteVoiceKeys")
        }
    }

    @Published var enabledTools: [String: Bool] {
        didSet {
            if let data = try? JSONEncoder().encode(enabledTools) {
                defaults.set(data, forKey: "enabledTools")
            }
        }
    }

    @Published var providerStreamingEnabled: Bool {
        didSet {
            defaults.set(providerStreamingEnabled, forKey: "providerStreamingEnabled")
        }
    }

    @Published var showIntermediateMessages: Bool {
        didSet {
            defaults.set(showIntermediateMessages, forKey: "showIntermediateMessages")
        }
    }

    @Published var showReasoningText: Bool {
        didSet {
            defaults.set(showReasoningText, forKey: "showReasoningText")
        }
    }

    @Published var showRunStatusAndDuration: Bool {
        didSet { defaults.set(showRunStatusAndDuration, forKey: "showRunStatusAndDuration") }
    }

    @Published var showToolInvocations: Bool {
        didSet {
            defaults.set(showToolInvocations, forKey: "showToolInvocations")
        }
    }

    @Published var realtimeUseCustomInstructions: Bool {
        didSet {
            defaults.set(realtimeUseCustomInstructions, forKey: "realtimeUseCustomInstructions")
        }
    }

    @Published var realtimeUseSelectedTools: Bool {
        didSet {
            defaults.set(realtimeUseSelectedTools, forKey: "realtimeUseSelectedTools")
        }
    }

    @Published var realtimeProvider: String {
        didSet {
            defaults.set(realtimeProvider, forKey: "realtimeProvider")
        }
    }

    @Published var realtimeVoice: String {
        didSet {
            defaults.set(realtimeVoice, forKey: "realtimeVoice")
        }
    }

    // Preserve the realtime preferences independently when the user temporarily chooses Live.
    @Published var preferredLiveModel: String {
        didSet { defaults.set(preferredLiveModel, forKey: "preferredLiveModel") }
    }

    @Published var preferredLiveVoice: String {
        didSet { defaults.set(preferredLiveVoice, forKey: "preferredLiveVoice") }
    }

    /// No preference follows the catalog. An explicitly saved empty ID means
    /// "Realtime provider default", including on installations predating Live.
    var callModelPreference: String? {
        if !preferredLiveModel.isEmpty { return preferredLiveModel }
        if !realtimeProvider.isEmpty || !realtimeVoice.isEmpty { return "" }
        return defaults.string(forKey: "preferredLiveModel")
    }

    @Published var realtimeVoiceInstructions: String {
        didSet {
            defaults.set(realtimeVoiceInstructions, forKey: "realtimeVoiceInstructions")
        }
    }
    
    let availableModels: [String] = [preferredDefaultModel]
    let availableVoices: [String] = ["Voice 1", "Voice 2", "Voice 3"]
    
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.selectedModel = SettingsManager.normalizeSavedModel(defaults.string(forKey: "selectedModel"))
        self.selectedVoice = defaults.string(forKey: "selectedVoice") ?? "Voice 1"
        self.selectedVoicePlatform = defaults.string(forKey: "selectedVoicePlatform") ?? "Azure"
        self.instructions = defaults.string(forKey: "instructions") ?? ""
        self.favoriteVoiceKeys = defaults.stringArray(forKey: "favoriteVoiceKeys") ?? []
        self.providerStreamingEnabled = defaults.bool(forKey: "providerStreamingEnabled")
        self.showIntermediateMessages = defaults.object(forKey: "showIntermediateMessages") as? Bool ?? true
        self.showReasoningText = defaults.object(forKey: "showReasoningText") as? Bool ?? true
        self.showRunStatusAndDuration = defaults.object(forKey: "showRunStatusAndDuration") as? Bool ?? true
        self.showToolInvocations = defaults.object(forKey: "showToolInvocations") as? Bool ?? true
        self.realtimeUseCustomInstructions = defaults.bool(forKey: "realtimeUseCustomInstructions")
        self.realtimeUseSelectedTools = defaults.bool(forKey: "realtimeUseSelectedTools")
        self.realtimeProvider = defaults.string(forKey: "realtimeProvider") ?? ""
        self.realtimeVoice = defaults.string(forKey: "realtimeVoice") ?? ""
        self.preferredLiveModel = defaults.string(forKey: "preferredLiveModel") ?? ""
        self.preferredLiveVoice = defaults.string(forKey: "preferredLiveVoice") ?? ""
        self.realtimeVoiceInstructions = defaults.string(forKey: "realtimeVoiceInstructions") ?? ""

        if let data = defaults.data(forKey: "enabledTools"),
           let decoded = try? JSONDecoder().decode([String: Bool].self, from: data) {
            self.enabledTools = decoded
        } else {
            self.enabledTools = [:]
        }

        defaults.set(selectedModel, forKey: "selectedModel")
    }

    enum AnswerMode: String {
        case off, onRequest, automatic
    }

    func answerMode(for scope: String?) -> AnswerMode {
        guard let scope else { return .off }
        return AnswerMode(rawValue: defaults.string(forKey: scope + "interactiveAnswers") ?? "") ?? .off
    }

    func setAnswerMode(_ mode: AnswerMode, for scope: String) {
        objectWillChange.send()
        defaults.set(mode.rawValue, forKey: scope + "interactiveAnswers")
    }

    static func ordinaryTool(_ name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Chat-bound repository tools require a separate, scoped opt-in.
        return !["present_ui", "interactiveAnswers", "gaiaCodeDelegation", "gaiaCodeChat"].contains(name)
            && !ChatCodeTools.names.contains(name)
    }

    static func ordinaryTools(_ tools: [ToolInfo]) -> [ToolInfo] {
        tools.compactMap { tool in
            let functions = tool.functions.filter { ordinaryTool($0.name) }
            guard ordinaryTool(tool.id), !functions.isEmpty else { return nil }
            return ToolInfo(id: tool.id, description: tool.description, provider: tool.provider, functions: functions)
        }
    }

    static func offersAnswers(_ tools: [ToolInfo]) -> Bool {
        tools.contains { tool in
            tool.provider == "gaia-framework" && tool.id == "interactiveAnswers"
                && tool.functions.contains { $0.name == "present_ui" }
        }
    }

    var selectedToolNames: [String] {
        enabledTools.compactMap { toolName, isEnabled in
            isEnabled && Self.ordinaryTool(toolName) ? toolName : nil
        }.sorted()
    }

    func seedAvailableTools(_ tools: [ToolInfo]) {
        var next = enabledTools

        for tool in Self.ordinaryTools(tools) {
            for function in tool.functions where next[function.name] == nil {
                next[function.name] = false
            }
        }

        if next != enabledTools {
            enabledTools = next
        }
    }

    func setToolEnabled(_ name: String, isEnabled: Bool) {
        enabledTools[name] = isEnabled
    }

    func reconcileRealtimeSelection(with providers: [RealtimeProviderInfo]) {
        guard !providers.isEmpty else {
            return
        }

        let enabledProviders = providers.filter(\.enabled)
        let availableProviders = enabledProviders.isEmpty ? providers : enabledProviders
        let resolvedProvider = availableProviders.first(where: { $0.name == realtimeProvider }) ?? availableProviders[0]

        if realtimeProvider != resolvedProvider.name {
            realtimeProvider = resolvedProvider.name
        }

        let availableVoiceIds = Set(resolvedProvider.voices.map(\.id))
        let fallbackVoice = resolvedProvider.voices.first(where: { $0.id == resolvedProvider.defaultVoice })?.id
            ?? resolvedProvider.voices.first?.id
            ?? ""
        let resolvedVoice = availableVoiceIds.contains(realtimeVoice) ? realtimeVoice : fallbackVoice

        if realtimeVoice != resolvedVoice {
            realtimeVoice = resolvedVoice
        }
    }

    func selectRealtimeProvider(_ providerName: String, from providers: [RealtimeProviderInfo]) {
        guard let provider = providers.first(where: { $0.name == providerName }) else {
            return
        }

        realtimeProvider = provider.name
        realtimeVoice = provider.voices.first(where: { $0.id == provider.defaultVoice })?.id
            ?? provider.voices.first?.id
            ?? ""
    }

    func resolvedRealtimeInstructions() -> String? {
        let baseInstructions = realtimeUseCustomInstructions
            ? instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        let voiceInstructions = realtimeVoiceInstructions.trimmingCharacters(in: .whitespacesAndNewlines)

        switch (baseInstructions.isEmpty, voiceInstructions.isEmpty) {
        case (true, true):
            return nil
        case (false, true):
            return baseInstructions
        case (true, false):
            return voiceInstructions
        case (false, false):
            return "\(baseInstructions)\n\nAdditional voice call instructions:\n\(voiceInstructions)"
        }
    }

    func reconcileSelectedModel(with models: [IdentifiableModel]) {
        guard !models.isEmpty else {
            return
        }

        let availableModelIds = Set(models.map(\ .model.id))
        if availableModelIds.contains(selectedModel) {
            return
        }

        if availableModelIds.contains(Self.preferredDefaultModel) {
            selectedModel = Self.preferredDefaultModel
            return
        }

        if let firstModelId = models.first?.model.id {
            selectedModel = firstModelId
        }
    }

    func isFavoriteVoice(_ voice: Voice) -> Bool {
        favoriteVoiceKeys.contains(Self.voiceFavoriteKey(for: voice))
    }

    func toggleFavoriteVoice(_ voice: Voice) {
        let key = Self.voiceFavoriteKey(for: voice)

        if favoriteVoiceKeys.contains(key) {
            favoriteVoiceKeys.removeAll { $0 == key }
        } else {
            favoriteVoiceKeys.insert(key, at: 0)
        }
    }

    static func voiceFavoriteKey(for voice: Voice) -> String {
        [voice.provider, voice.name, voice.language ?? "", voice.gender ?? ""]
            .joined(separator: "::")
    }

    private static func normalizeSavedModel(_ savedModel: String?) -> String {
        guard let savedModel, !savedModel.isEmpty else {
            return preferredDefaultModel
        }

        if savedModel.contains("/") {
            return savedModel
        }

        return preferredDefaultModel
    }
}
