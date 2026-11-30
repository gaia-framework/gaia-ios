import Foundation

public struct ChatClient: Sendable {
    let api: GaiaClient

    public func getResponse(
        for message: String,
        chatId: String,
        images: [[String: String]],
        model: String,
        instructions: String?
    ) async throws -> String {
        let sessionId = UUID().uuidString
        let instructionsToUse = instructions ?? ""

        let content = [["type": "text", "text": message]] + images

        let body: [String: Any] = [
            "content": content,
            "conversationId": chatId,
            "sessionId": sessionId,
            "model": model,
            "instructions": instructionsToUse,
        ]

        let (data, response) = try await api.rawResponse(
            "/chat", method: .POST,
            body: JSONSerialization.data(withJSONObject: body))

        if let httpResponse = response as? HTTPURLResponse,
            !(200...299).contains(httpResponse.statusCode)
        {
            let errorResponse = try? JSONDecoder().decode(ErrorResponse.self, from: data)
            throw NetworkError.apiError(
                statusCode: httpResponse.statusCode,
                message: errorResponse?.error ?? errorResponse?.message,
                code: errorResponse?.code
            )
        }

        guard !data.isEmpty else {
            throw NetworkError.noData
        }

        if let jsonResponse = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
            let responseMessage = jsonResponse["content"] as? [[String: Any]]
        {

            let textResponse =
                responseMessage
                .filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }
                .joined(separator: "\n")

            return textResponse
        } else {
            throw NetworkError.invalidResponse
        }
    }
}
