import Foundation
import JWTDecode

struct JWTUtility {
    
    /// Checks if a JWT token is expired.
    /// - Parameter token: The JWT token as a string.
    /// - Returns: `true` if the token is expired, `false` otherwise.
    static func isTokenExpired(_ token: String) -> Bool {
        do {
            let jwt = try decode(jwt: token)
            if let expiration = jwt.expiresAt {
                return expiration <= Date() // Check if the token is expired
            }
            return true // Assume expired if there is no `exp` claim
        } catch {
            print("Failed to decode token: \(error.localizedDescription)")
            return true // Assume expired if decoding fails
        }
    }
    
    /// Decodes a JWT token and retrieves its payload claims.
    /// - Parameter token: The JWT token as a string.
    /// - Returns: A dictionary of claims if decoding succeeds, or `nil` if it fails.
    static func decodePayload(_ token: String) -> [String: Any]? {
        do {
            let jwt = try decode(jwt: token)
            return jwt.body // Returns the payload as a dictionary
        } catch {
            print("Failed to decode token: \(error.localizedDescription)")
            return nil
        }
    }
}
