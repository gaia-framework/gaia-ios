import Foundation
import CryptoKit

struct AppConfig {
    static var baseURL: String {
        ServerProfile.current?.baseURL ?? ""
    }

    static var apiVersion: String {
        ServerProfile.current?.api.lastPathComponent ?? ""
    }

    /// A user-specific namespace for local work that can survive closing a chat.
    static var accountStoragePrefix: String? {
        guard let profile = ServerProfile.current,
              let token = KeychainHelper.bearerToken(for: profile.api),
              let subject = JWTUtility.decodePayload(token)?["sub"] as? String,
              !subject.isEmpty else { return nil }
        let identity = Data((profile.issuer.absoluteString + "\u{0}" + subject).utf8)
        let digest = Data(SHA256.hash(data: identity)).base64EncodedString()
        return "gaia.account." + digest + "."
    }
}
