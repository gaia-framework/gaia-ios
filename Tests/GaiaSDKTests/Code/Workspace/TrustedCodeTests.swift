import CryptoKit
import XCTest
@testable import GaiaSDK

final class TrustedCodeTests: XCTestCase {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DeviceFixture.self]
        return URLSession(configuration: configuration)
    }()
    private let id = DeviceFixture.id

    private func endpoint(_ name: String, scheme: String = "https") -> URL {
        var address = URLComponents()
        address.scheme = scheme
        address.host = name + ".invalid"
        address.path = CodeRoute.apiRoot
        return address.url!
    }
    private func identity(_ name: String) throws -> CodeDevice {
        try CodeDevice(endpoint: endpoint(name), id: id, session: session) { challenge in
            try DeviceFixture.key.signature(for: challenge).rawRepresentation
        }
    }

    func testPendingApprovalAndUntilRemovedRequireAssistantAndExactComparison() async throws {
        let client = GaiaClient(endpoint: endpoint("assistant"), session: session) { _ in "assistant" }.codeSessions
        let entries = try await client.pairedDevices()
        let pending = try XCTUnwrap(entries.first)
        XCTAssertTrue(pending.pending)
        XCTAssertEqual(pending.verificationCode, "000123")
        let approved = try await client.approveDevice(pending, untilRemoved: true)
        let trusted = try XCTUnwrap(approved.first)
        XCTAssertTrue(trusted.trusted)
        XCTAssertNil(trusted.expiration)
        _ = try await client.approveDevice(trusted)
        do {
            _ = try await client.approveDevice(trusted, untilRemoved: true)
            XCTFail("An existing approval cannot change duration")
        } catch { guard case NetworkError.invalidResponse = error else { throw error } }
        let paired = try CodeWorkspaceClient(endpoint: endpoint("assistant"), codeToken: "device")
        do { _ = try await paired.sessions.pairedDevices(); XCTFail("Code cannot manage devices") }
        catch { guard case NetworkError.invalidResponse = error else { throw error } }
        let remaining = try await client.removeDevice(trusted)
        XCTAssertTrue(remaining.isEmpty)
    }

    func testChallengeRestrictionsBeforeSigning() async throws {
        for name in ["wrongdevice", "wrongpurpose", "invalidcharacter", "long", "empty"] {
            let device = try CodeDevice(endpoint: endpoint(name), id: id, session: session) { _ in
                XCTFail("Unexpected signing operation")
                return Data()
            }
            do { _ = try await device.obtainAccess(); XCTFail("Accepted a malformed challenge") }
            catch { guard case NetworkError.invalidResponse = error else { throw error } }
        }
        XCTAssertThrowsError(try CodeDevice(endpoint: endpoint("fixture"), id: String(repeating: "A", count: 64)) { _ in Data() })
        XCTAssertThrowsError(try CodeDevice(endpoint: endpoint("fixture", scheme: "http"), id: id) { _ in Data() })
    }

    func testProofIsBoundToIdentityAndDoesNotRenewTheTemporaryLease() async throws {
        let temporary = try CodeWorkspaceClient(endpoint: endpoint("trusted"), codeToken: "temporary",
                                                expiresAt: nil, session: session)
        let enrollment = try await temporary.enrollDevice(publicKey: DeviceFixture.key.publicKey.x963Representation,
                                                          platform: "macos", label: "QA Mac")
        XCTAssertEqual(enrollment.id, id)
        let client = try await CodeWorkspaceClient.resume(device: identity("trusted"), session: session, onEvent: { _ in XCTFail("Unexpected trusted device event") })
        XCTAssertTrue(client.isTrusted)
        XCTAssertFalse(temporary.sharesLease(with: client))
        XCTAssertNotNil(client.renewalDate)
        let sessions = client.sessions
        let page = try await sessions.page()
        XCTAssertEqual(page.sessions.count, 0)
        client.invalidateLocally()
        do { _ = try await sessions.page(); XCTFail("Previous handles cannot outlive local logout") }
        catch { guard case NetworkError.missingBearerToken = error else { throw error } }
    }

    func testPendingPolicyAndRevocationAreDistinct() async throws {
        for (host, expected) in [("waiting", CodeDeviceError.pending), ("blocked", .unavailable), ("gone", .revoked)] {
            do { _ = try await identity(host).obtainAccess(); XCTFail("Expected an access failure") }
            catch let error as CodeDeviceError { XCTAssertEqual(error, expected) }
        }
    }

    func testResourceRejectionDoesNotResendTheMutation() async throws {
        let rejected = expectation(description: "Only one bearer rejection")
        rejected.assertForOverFulfill = true
        let client = try await CodeWorkspaceClient.resume(device: identity("denied"), session: session) { event in
            if case .bearerRejected = event { rejected.fulfill() } else { XCTFail("Wrong event") }
        }
        do {
            try await client.api.requestVoid(CodeRoute.sessions.path, method: .POST, payload: ["prompt": "one"])
            XCTFail("Should reject the write")
        } catch { guard case NetworkError.httpError(401, _) = error else { throw error } }
        await fulfillment(of: [rejected], timeout: 1)
        XCTAssertEqual(DeviceFixture.writes, 1)
        XCTAssertTrue(TrustedCodeClient.requiresVerification(Data(#"{"reason":"recent_login"}"#.utf8)))
        XCTAssertFalse(TrustedCodeClient.requiresVerification(Data(#"{"error":"Forbidden"}"#.utf8)))
    }

    func testOfflineRemovalIsBoundToSeparatePurposeAndContainsNoUsableCredential() async throws {
        let entry = try await identity("trusted").removal()
        let encoded = try JSONEncoder().encode(entry)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: String])
        XCTAssertEqual(Set(payload.keys), ["endpoint", "id", "signature"])
        let bytes = try DeviceFixture.decode(try XCTUnwrap(payload["signature"]))
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: bytes)
        XCTAssertTrue(DeviceFixture.key.publicKey.isValidSignature(signature, for: Data("GAIA-Code-forget-v1.\(id).offline".utf8)))
        XCTAssertFalse(DeviceFixture.key.publicKey.isValidSignature(signature, for: Data("GAIA-Code-v1.\(id).offline".utf8)))
    }

    func testIdlePollingCannotSignANewChallengeEvenForPOSTRequests() async throws {
        let endpoint = endpoint("trusted")
        let access = CodeDevice.Access(token: "trusted", expiresAt: Date().addingTimeInterval(120).ISO8601Format(), renewable: false)
        let lease = try CodeAccessLease(expiresAt: access.expiresAt, renewable: true)
        try lease.replace(with: access, now: Date().addingTimeInterval(-3480))
        let device = try CodeDevice(endpoint: endpoint, id: id, session: session) { _ in
            XCTFail("An unattended poll attempted to sign")
            throw NetworkError.invalidResponse
        }
        let api = TrustedCodeClient(device: device, lease: lease, session: session, onEvent: { _ in XCTFail("Unexpected trusted device event") })
        try await api.refreshIfDue()
        _ = try await api.request(CodeRoute.sessions.path)
        try await api.requestVoid(CodeRoute.prefix + "fixture-status", method: .POST, payload: ["op": "read"])
        XCTAssertEqual(lease.current.expiresAt, access.expiresAt)
        XCTAssertFalse(lease.hasRenewalInput)
    }

    func testTrustedProofNeedsNewInputAtTheRenewalBoundary() throws {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let access = CodeDevice.Access(token: "trusted", expiresAt: now.addingTimeInterval(3600).ISO8601Format(), renewable: false)
        let lease = try CodeAccessLease(expiresAt: access.expiresAt, renewable: true, now: now)
        try lease.replace(with: access, now: now)
        let due = try XCTUnwrap(lease.current.renewal)
        lease.noteForegroundInteraction(now: now)
        XCTAssertNil(lease.beginRenewal(now: due))
        lease.noteForegroundInteraction(now: due.addingTimeInterval(-1))
        XCTAssertNil(lease.beginRenewal(now: due))
        lease.noteForegroundInteraction(now: due)
        XCTAssertNil(lease.beginRenewal(now: due.addingTimeInterval(31)))
        let active = due.addingTimeInterval(32)
        lease.noteForegroundInteraction(now: active)
        let expiry = try XCTUnwrap(lease.beginRenewal(now: active))
        lease.retry(previous: expiry, now: active)
        XCTAssertNil(lease.beginRenewal(now: active.addingTimeInterval(15)))
        lease.noteForegroundInteraction(now: active.addingTimeInterval(16))
        XCTAssertNotNil(lease.beginRenewal(now: active.addingTimeInterval(16)))
    }

    func testNewProofCanReplaceExpiredBearerButNotInvalidatedLease() throws {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let lease = try CodeAccessLease(expiresAt: now.addingTimeInterval(-1).ISO8601Format(), renewable: true, now: now)
        for hours in [1, 8, 12, 24, 48] {
            let instant = now.addingTimeInterval(Double(hours) * 3600)
            let reply = CodeDevice.Access(token: "example", expiresAt: instant.addingTimeInterval(3600).ISO8601Format(), renewable: false)
            try lease.replace(with: reply, now: instant)
            XCTAssertEqual(lease.current.renewal, instant.addingTimeInterval(3300))
        }
        lease.invalidate()
        XCTAssertThrowsError(try lease.replace(with: .init(token: "late", expiresAt: now.addingTimeInterval(3600).ISO8601Format(), renewable: false), now: now))
    }
}

private final class DeviceFixture: URLProtocol {
    static let id = String(repeating: "a", count: 64)
    static let key = P256.Signing.PrivateKey()
    private static let lock = NSLock()
    nonisolated(unsafe) private static var mutations = 0
    static var writes: Int { lock.withLock { mutations } }
    private let expiry = "2099-12-31T10:00:00Z"

    static func decode(_ value: String) throws -> Data {
        XCTAssertFalse(value.contains("="))
        let text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return try XCTUnwrap(Data(base64Encoded: text + String(repeating: "=", count: (4 - text.count % 4) % 4)))
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".invalid") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture finishes synchronously in startLoading. */ }

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count > 0 { data = Data(buffer.prefix(count)) }
            }
            let body = data.isEmpty ? [:] : try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let (status, reply) = try route(url, body)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: reply))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }

    private func route(_ url: URL, _ body: [String: Any]) throws -> (Int, [String: Any]) {
        let id = Self.id
        let challenge = "GAIA-Code-v1.\(id).aZ-1_2"
        let auth = request.value(forHTTPHeaderField: "Authorization")
        switch url.path {
        case CodeRoute.apiRoot + CodeRoute.devices.path:
            XCTAssertEqual(auth, "Bearer assistant")
            if request.httpMethod == "POST" {
                XCTAssertEqual(body["id"] as? String, id)
                return (200, ["devices": []])
            }
            return (200, ["devices": [["id": id, "expiresAt": expiry, "state": "pending",
                                       "platform": "macos", "verificationCode": "000123", "canStayUntilRemoved": true]]])
        case CodeRoute.apiRoot + CodeRoute.approveDevice.path:
            XCTAssertEqual(auth, "Bearer assistant")
            XCTAssertEqual(body["id"] as? String, id)
            if body["verificationCode"] != nil {
                XCTAssertEqual(body["verificationCode"] as? String, "000123")
                XCTAssertEqual(body["untilRemoved"] as? Bool, true)
            } else { XCTAssertEqual(body.count, 1) }
            return (200, ["devices": [["id": id, "expiresAt": expiry, "state": "trusted", "untilRemoved": true]]])
        case CodeRoute.apiRoot + CodeRoute.enrollDevice.path:
            XCTAssertEqual(auth, "Bearer temporary")
            XCTAssertEqual(try Self.decode(XCTUnwrap(body["publicKey"] as? String)), Self.key.publicKey.x963Representation)
            return (200, ["id": id, "verificationCode": "000123", "expiresAt": expiry])
        case CodeRoute.apiRoot + CodeRoute.deviceChallenge.path:
            XCTAssertNil(auth)
            XCTAssertEqual(body["id"] as? String, id)
            switch url.host {
            case "waiting.invalid": return (409, [:])
            case "gone.invalid": return (401, [:])
            case "blocked.invalid": return (403, [:])
            case "wrongdevice.invalid": return (200, ["challenge": "GAIA-Code-v1.other.a"])
            case "wrongpurpose.invalid": return (200, ["challenge": "GAIA-Code-forget-v1.\(id).offline"])
            case "invalidcharacter.invalid": return (200, ["challenge": challenge + "/"])
            case "long.invalid": return (200, ["challenge": challenge + String(repeating: "x", count: 512)])
            case "empty.invalid": return (200, ["challenge": "GAIA-Code-v1.\(id)."])
            default: return (200, ["challenge": challenge])
            }
        case CodeRoute.apiRoot + CodeRoute.resumeDevice.path:
            XCTAssertNil(auth)
            XCTAssertEqual(body["id"] as? String, id)
            XCTAssertEqual(body["challenge"] as? String, challenge)
            let raw = try Self.decode(XCTUnwrap(body["signature"] as? String))
            XCTAssertEqual(raw.count, 64)
            let signature = try P256.Signing.ECDSASignature(rawRepresentation: raw)
            XCTAssertTrue(Self.key.publicKey.isValidSignature(signature, for: Data(challenge.utf8)))
            return (200, ["token": "trusted", "expiresAt": expiry, "renewable": false])
        case CodeRoute.pairedPrefix + "fixture-status":
            XCTAssertEqual(auth, "Bearer trusted")
            return (200, [:])
        case CodeRoute.apiRoot + CodeRoute.sessions.path:
            XCTAssertEqual(auth, "Bearer trusted")
            if request.httpMethod == "POST" {
                Self.lock.withLock { Self.mutations += 1 }
                return (401, [:])
            }
            return (200, ["sessions": []])
        default: XCTFail("Unexpected route"); return (404, [:])
        }
    }
}
