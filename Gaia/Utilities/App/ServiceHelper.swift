import GaiaSDK
import Foundation

struct ServiceBundle {
    let chatService: ChatService
    let runsService: RunsService
    let subagentsService: SubagentsService
    let authService: AuthService
    let userService: UserService
    let modelService: ModelService
    let speechService: SpeechService
    let conversationService: ConversationService
    let messageService: MessageService
    let assistantService: AssistantService
    let toolService: ToolService
    let realtimeService: RealtimeService
    let voiceService: VoiceService
    let notificationService: NotificationService
    let userEventsService: UserEventsService
    let integrationService: IntegrationService
    let computers: ComputersService
    let connectedDeviceService: ConnectedDeviceService
    let realtimeMediaService: RealtimeMediaService
    let memoryService: MemoryService
    let adaptiveIdentity: AdaptiveIdentityClient
    let activity: ActivityClient
    let insights: InsightsClient
    let promptsService: PromptsService
    let projectsService: ProjectsService
    let watchersService: WatchersService
    let workflowsService: WorkflowsService
    let scheduledTasksService: ScheduledTasksService
    let mediaLibraryService: MediaLibraryService
}

class ServiceHelper {
    static func setupServices() throws -> ServiceBundle {
        let apiBaseUrl = AppConfig.baseURL
        
        let apiVersion = AppConfig.apiVersion
        
        let apiKey = KeychainHelper.getFromKeychain(key: "API_KEY") ?? ""
        
        let bearerToken = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN")
        
        guard let bearerToken, !bearerToken.isEmpty else {
            throw NetworkError.missingBearerToken
        }

        let apiClient = APIClient(
            configuration: APIClientConfiguration(
                baseURL: apiBaseUrl,
                apiVersion: apiVersion,
                apiKey: apiKey
            )
        )
        
        let chatAPI = APIClient(configuration: .init(baseURL: apiBaseUrl, apiVersion: apiVersion, apiKey: ""))
        let chatService = chatAPI.chat
        let authService = AuthService(baseURL: apiBaseUrl, apiVersion: apiVersion, apiKey: apiKey)
        let userService = UserService(apiClient: apiClient)
        let modelService = ModelService(baseURL: apiBaseUrl, apiVersion: apiVersion, apiKey: apiKey, bearerToken: bearerToken)
        let speechService = SpeechService(baseURL: apiBaseUrl, apiVersion: apiVersion, bearerToken: bearerToken, apiClient: apiClient)
        let conversationService = ConversationService(baseURL: apiBaseUrl, apiVersion: apiVersion, apiKey: apiKey, bearerToken: bearerToken)
        let messageService = chatAPI.conversations
        let assistantService = AssistantService(baseURL: apiBaseUrl, apiVersion: apiVersion, apiKey: apiKey, bearerToken: bearerToken)
        let runsService = RunsService(apiClient: apiClient)
        let toolService = ToolService(apiClient: apiClient)
        let realtimeService = RealtimeService(apiClient: apiClient)
        let notificationService = NotificationService(apiClient: apiClient)
        let userEventsService = UserEventsService(apiClient: apiClient)
        let integrationService = IntegrationService(apiClient: apiClient)
        let connectedDeviceService = ConnectedDeviceService(apiClient: apiClient)
        let memoryService = MemoryService(apiClient: apiClient)
        let promptsService = PromptsService(apiClient: apiClient)
        let mediaLibraryService = MediaLibraryService(apiClient: apiClient)
        
        return ServiceBundle(
            chatService: chatService,
            runsService: runsService,
            subagentsService: SubagentsService(apiClient: apiClient, runs: runsService),
            authService: authService,
            userService: userService,
            modelService: modelService,
            speechService: speechService,
            conversationService: conversationService,
            messageService: messageService,
            assistantService: assistantService,
            toolService: toolService,
            realtimeService: realtimeService,
            voiceService: VoiceService(apiClient: apiClient),
            notificationService: notificationService,
            userEventsService: userEventsService,
            integrationService: integrationService,
            computers: ComputersService(api: apiClient),
            connectedDeviceService: connectedDeviceService,
            realtimeMediaService: RealtimeMediaService(apiClient: apiClient),
            memoryService: memoryService,
            adaptiveIdentity: apiClient.adaptiveIdentity,
            activity: chatAPI.activity,
            insights: chatAPI.insights,
            promptsService: promptsService,
            projectsService: ProjectsService(apiClient: apiClient),
            watchersService: WatchersService(apiClient: apiClient),
            workflowsService: WorkflowsService(api: apiClient),
            scheduledTasksService: ScheduledTasksService(apiClient: apiClient),
            mediaLibraryService: mediaLibraryService
        )
    }
}

final class IntegrationService: IntegrationsClient, @unchecked Sendable {
    let apiClient: APIClient

    init(apiClient: APIClient) {
        self.apiClient = apiClient
        super.init(apiClient: apiClient)
    }
}
