//
//  ConversationService.swift
//  Gaia
//
//  Created by GAIA Framework on 7/14/24.
//

import GaiaSDK
import Foundation

protocol ConversationPolicyServing {
    func fetchChat(chatId: String) async throws -> Chat
    func updateWorkUpdates(chatId: String, workUpdates: WorkUpdates) async throws
    func updateFresh(chatId: String, fresh: Bool) async throws
    func updateDelegation(chatId: String, delegation: DelegationSettings?) async throws
}

class ConversationService: ConversationsClient, ConversationPolicyServing, @unchecked Sendable {

    
    #if DEBUG && targetEnvironment(simulator)
    init(continuityFixture: APIClient) { super.init(apiClient: continuityFixture) }
    #endif

    init(baseURL: String, apiVersion: String, apiKey: String, bearerToken _: String) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = [
            "Cache-Control": "no-cache, no-store, max-age=0",
            "Pragma": "no-cache"
        ]

        let apiClient = APIClient(
            session: ServerProfile.isSelectable ? GaiaNetworkSession.isolated : URLSession(configuration: configuration),
            configuration: APIClientConfiguration(
                baseURL: baseURL,
                apiVersion: apiVersion,
                apiKey: apiKey
            )
        )
        super.init(apiClient: apiClient)
    }
}
