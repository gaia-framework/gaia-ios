import Foundation

public struct CodeDevicePolicy: Decodable, Sendable {
    public let enabled: Bool
    public let idleDays: Int
    public let allowUntilRemoved: Bool
}

public struct CodeDeviceEnrollment: Codable, Sendable {
    public let id: String
    public let verificationCode: String
    public let expiresAt: String
    public var expiration: Date? { CodePairing.date(expiresAt) }
}

public struct PairedCodeDevice: Decodable, Identifiable, Sendable {
    public let id: String
    public let state: String?
    public let label: String?
    public let platform: String?
    public let verificationCode: String?
    public let expiresAt: String
    public let lastUsedAt: String?
    public let untilRemoved: Bool?
    public let canStayUntilRemoved: Bool?
    public var expiration: Date? { untilRemoved == true ? nil : CodePairing.date(expiresAt) }
    public var lastUse: Date? { lastUsedAt.flatMap(CodePairing.date) }
    public var pending: Bool { state == "pending" }
    public var trusted: Bool { state == "trusted" }
}

private struct DeviceList: Decodable {
    let devices: [PairedCodeDevice]
}

private struct DeviceApproval: Encodable {
    let id: String
    let verificationCode: String?
    let untilRemoved: Bool?
}

extension CodeSessionsClient {
    public func pairedDevices() async throws -> [PairedCodeDevice] {
        try verify()
        guard !isPaired else { throw NetworkError.invalidResponse }
        let list: DeviceList = try await api.requestJSON(CodeRoute.devices.path)
        try verify()
        return list.devices
    }

    /// Only the Assistant can approve a pending device or verify an existing device again.
    public func approveDevice(_ device: PairedCodeDevice, untilRemoved: Bool = false) async throws -> [PairedCodeDevice] {
        try verify()
        guard !isPaired, CodeDevice.validID(device.id),
              device.trusted || (device.pending && CodeDevice.validCode(device.verificationCode)
                && (device.expiration ?? .distantPast) > Date()),
              !untilRemoved || (device.pending && device.canStayUntilRemoved == true && device.platform != "web")
        else { throw NetworkError.invalidResponse }
        let request = DeviceApproval(id: device.id,
                                     verificationCode: device.pending ? device.verificationCode : nil,
                                     untilRemoved: device.pending && untilRemoved ? true : nil)
        let list: DeviceList = try await api.requestJSON(CodeRoute.approveDevice.path, method: .POST, payload: request)
        try verify()
        return list.devices
    }

    public func removeDevice(_ device: PairedCodeDevice) async throws -> [PairedCodeDevice] {
        try verify()
        guard !isPaired, CodeDevice.validID(device.id) else { throw NetworkError.invalidResponse }
        let list: DeviceList = try await api.requestJSON(CodeRoute.devices.path, method: .POST, payload: ["id": device.id])
        try verify()
        return list.devices
    }
}

extension CodeWorkspaceClient {
    public static func devicePolicy(endpoint: URL) async throws -> CodeDevicePolicy {
        let api = GaiaClient(endpoint: try checkedEndpoint(endpoint), bearerToken: nil)
        return try await api.requestJSON(CodeRoute.devicePolicy.path, requiresAuth: false)
    }

    public func enrollDevice(publicKey: Data, platform: String, label: String) async throws -> CodeDeviceEnrollment {
        guard !isTrusted, publicKey.count == 65, publicKey.first == 4, (1...60).contains(label.count),
              !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              ["ios", "ipados", "macos"].contains(platform)
        else { throw NetworkError.invalidResponse }
        let entry: CodeDeviceEnrollment = try await api.requestJSON(
            CodeRoute.enrollDevice.path, method: .POST,
            payload: ["publicKey": CodeDevice.encoded(publicKey), "platform": platform, "label": label])
        guard CodeDevice.validID(entry.id), CodeDevice.validCode(entry.verificationCode),
              let expiry = entry.expiration, expiry > Date() else { throw NetworkError.invalidResponse }
        return entry
    }
}

public enum CodeDeviceError: Error, Equatable {
    case pending, revoked, unavailable
}

public enum CodeDeviceEvent: Sendable {
    case bearerRejected, verificationRequired, revoked, unavailable
}

/// The app reads a device-bound key only when signing. The SDK never accepts private key bytes.
public struct CodeDevice: Sendable {
    public let endpoint: URL
    public let id: String
    private let sign: @Sendable (Data) async throws -> Data
    private let api: GaiaClient

    public init(endpoint: URL, id: String, sign: @escaping @Sendable (Data) async throws -> Data) throws {
        try self.init(endpoint: endpoint, id: id, session: nil, sign: sign)
    }

    init(endpoint: URL, id: String, session: URLSession?, sign: @escaping @Sendable (Data) async throws -> Data) throws {
        guard Self.validID(id) else { throw NetworkError.invalidResponse }
        self.endpoint = try CodeWorkspaceClient.checkedEndpoint(endpoint)
        self.id = id
        self.sign = sign
        api = GaiaClient(endpoint: endpoint, session: session, bearerToken: nil)
    }

    static func validID(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func validCode(_ code: String?) -> Bool {
        guard let code else { return false }
        return code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func encoded(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private func signature(_ challenge: String) async throws -> String {
        try Task.checkCancellation()
        let signature = try await sign(Data(challenge.utf8))
        guard signature.count == 64 else { throw NetworkError.invalidResponse }
        try Task.checkCancellation()
        return Self.encoded(signature)
    }

    public func removal() async throws -> CodeDeviceRemoval {
        let challenge = CodeDeviceRemoval.challenge(id)
        return CodeDeviceRemoval(endpoint: endpoint, id: id, signature: try await signature(challenge))
    }

    struct Access: Decodable {
        let token: String
        let expiresAt: String
        let renewable: Bool
    }

    func obtainAccess() async throws -> Access {
        do {
            for attempt in 0...1 {
                try Task.checkCancellation()
                let proof = try await requestProof()
                do {
                    let access: Access = try await api.requestJSON(
                        CodeRoute.resumeDevice.path, method: .POST, payload: proof, requiresAuth: false)
                    guard !access.renewable, !access.token.isEmpty,
                          access.token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                          let expiry = CodePairing.date(access.expiresAt), expiry > Date()
                    else { throw NetworkError.invalidResponse }
                    return access
                } catch NetworkError.httpError(409, _), NetworkError.apiError(409, _, _) {
                    if attempt == 1 { throw NetworkError.invalidResponse }
                }
            }
            throw NetworkError.invalidResponse
        } catch NetworkError.httpError(401, _), NetworkError.apiError(401, _, _) {
            throw CodeDeviceError.revoked
        } catch NetworkError.httpError(403, _), NetworkError.apiError(403, _, _) {
            throw CodeDeviceError.unavailable
        }
    }

    private func requestProof() async throws -> [String: String] {
        struct Challenge: Decodable { let challenge: String }
        let reply: Challenge
        do {
            reply = try await api.requestJSON(CodeRoute.deviceChallenge.path, method: .POST,
                                               payload: ["id": id], requiresAuth: false)
        } catch NetworkError.httpError(409, _), NetworkError.apiError(409, _, _) {
            throw CodeDeviceError.pending
        }
        let value = reply.challenge
        let prefix = "GAIA-Code-v1.\(id)."
        guard value.hasPrefix(prefix), value.utf8.count > prefix.utf8.count, value.utf8.count <= 512,
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || [45, 46, 95].contains($0) })
        else { throw NetworkError.invalidResponse }
        return ["id": id, "challenge": value, "signature": try await signature(value)]
    }
}

/// A signed, purpose-specific removal can be delivered after the signing key has been destroyed.
public struct CodeDeviceRemoval: Codable, Sendable {
    public let endpoint: URL
    public let id: String
    fileprivate let signature: String
    fileprivate static func challenge(_ id: String) -> String { "GAIA-Code-forget-v1.\(id).offline" }

    public func deliver() async throws {
        guard CodeDevice.validID(id) else { throw NetworkError.invalidResponse }
        let api = GaiaClient(endpoint: try CodeWorkspaceClient.checkedEndpoint(endpoint), bearerToken: nil)
        do {
            try await api.requestVoid(CodeRoute.forgetDevice.path, method: .POST,
                                      payload: ["id": id, "challenge": Self.challenge(id), "signature": signature],
                                      requiresAuth: false)
        } catch NetworkError.httpError(401, _), NetworkError.apiError(401, _, _) {
            return
        }
    }
}
