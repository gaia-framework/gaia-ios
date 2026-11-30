import Foundation
import Security

class KeychainHelper {
    private static let volatileKeys = Set(["BEARER_TOKEN", "BEARER_TOKEN_EXPIRY"])
    private static let volatileLock = NSLock()
    private static var volatileValues: [String: String] = [:]

    private static var serviceName: String { serviceName(for: ServerProfile.current) }

    private static func serviceName(for profile: ServerProfile?) -> String {
        let bundle = Bundle.main.bundleIdentifier ?? "com.example.app"
        guard ServerProfile.isSelectable else { return bundle }
        return bundle + ".server." + (profile?.issuer.absoluteString ?? "unconfigured")
    }

    /// Stores a string value in the Keychain for the given key.
    ///
    /// - Parameters:
    ///   - key: The unique identifier (account name) for this key/value pair.
    ///   - value: The string value you want to store.
    /// - Returns: `true` if successful, otherwise `false`.
    @discardableResult
    static func storeInKeychain(key: String, value: String) -> Bool {
        if volatileKeys.contains(key) {
            volatileLock.lock()
            volatileValues[serviceName + key] = value
            volatileLock.unlock()
            return true
        }

        guard let data = value.data(using: .utf8) else {
            return false
        }

        let query: [String: Any] = [
            kSecClass as String:            kSecClassGenericPassword,
            kSecAttrAccount as String:      key,
            kSecAttrService as String:      serviceName
        ]

        let updatedAttributes: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, updatedAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }

        if updateStatus != errSecItemNotFound {
            return false
        }

        let attributes: [String: Any] = [
            kSecClass as String:            kSecClassGenericPassword,
            kSecAttrAccount as String:      key,
            kSecAttrService as String:      serviceName,
            kSecValueData as String:        data
        ]
        
        let status = SecItemAdd(attributes as CFDictionary, nil)
        return status == errSecSuccess
    }
    
    static func bearerToken(for address: URL?) -> String? {
        guard ServerProfile.isSelectable else { return getFromKeychain(key: "BEARER_TOKEN") }
        guard let profile = ServerProfile.current, let address, profile.ownsRequest(address) else { return nil }
        return getFromKeychain(key: "BEARER_TOKEN", service: serviceName(for: profile))
    }

    static func getFromKeychain(key: String) -> String? {
        getFromKeychain(key: key, service: serviceName)
    }

    private static func getFromKeychain(key: String, service: String) -> String? {
        if volatileKeys.contains(key) {
            volatileLock.lock()
            defer { volatileLock.unlock() }
            return volatileValues[service + key]
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        
        guard let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    
    static func deleteFromKeychain(key: String) {
        if volatileKeys.contains(key) {
            volatileLock.lock()
            volatileValues.removeValue(forKey: serviceName + key)
            volatileLock.unlock()
            return
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: serviceName
        ]
        
        SecItemDelete(query as CFDictionary)
    }
}
