import GaiaSDK
import Foundation

final class UserService: UsersClient, @unchecked Sendable {
    static var shared: UserService { UserService() }

    init(apiClient: APIClient? = nil) {
        if let apiClient {
            super.init(apiClient: apiClient)
            return
        }

        let baseURL = AppConfig.baseURL
        let apiVersion = AppConfig.apiVersion
        let apiKey = KeychainHelper.getFromKeychain(key: "API_KEY")
        ?? ""

        super.init(apiClient: APIClient(
            configuration: APIClientConfiguration(
                baseURL: baseURL,
                apiVersion: apiVersion,
                apiKey: apiKey
            )
        ))
    }
}
