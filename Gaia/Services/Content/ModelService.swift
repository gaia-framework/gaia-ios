import GaiaSDK
import Foundation

final class ModelService {
    private let catalog: ModelsClient

    init(baseURL: String, apiVersion: String, apiKey _: String, bearerToken _: String) {
        catalog = APIClient(configuration: .init(baseURL: baseURL, apiVersion: apiVersion, apiKey: "")).models
    }

    func fetchModels() async throws -> [IdentifiableModel] {
        try await catalog.list().map(IdentifiableModel.init(model:))
    }

    func fetchImageModels() async throws -> [IdentifiableModel] {
        try await catalog.list(type: "image").map(IdentifiableModel.init(model:))
    }
}
