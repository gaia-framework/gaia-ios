import Foundation

/// A stable client keeps workspace handles and drafts alive as only the short-lived token changes.
final class TrustedCodeClient: GaiaClient, @unchecked Sendable {
    private let lease: CodeAccessLease
    private let device: CodeDevice
    private let gate = CodeRenewalGate()
    private let onEvent: @Sendable (CodeDeviceEvent) -> Void

    init(device: CodeDevice, lease: CodeAccessLease, session: URLSession?,
         onEvent: @escaping @Sendable (CodeDeviceEvent) -> Void) {
        self.lease = lease
        self.device = device
        self.onEvent = onEvent
        super.init(endpoint: device.endpoint, session: session,
                   allowsRequest: { $0.path.hasPrefix(CodeRoute.pairedPrefix) },
                   captureSession: {
                       { guard lease.bearer != nil else { throw NetworkError.missingBearerToken } }
                   }, bearerToken: { _ in lease.bearer })
    }

    func refreshIfDue() async throws {
        try await gate.perform { [self] in
            guard let previous = lease.beginRenewal() else { return }
            do {
                try await lease.replace(with: device.obtainAccess())
            } catch CodeDeviceError.revoked {
                lease.invalidate()
                onEvent(.revoked)
                throw NetworkError.missingBearerToken
            } catch CodeDeviceError.unavailable {
                lease.invalidate()
                onEvent(.unavailable)
                throw NetworkError.missingBearerToken
            } catch {
                lease.retry(previous: previous)
                throw error
            }
        }
    }

    override func loadData(_ original: URLRequest, verify: (@Sendable () throws -> Void)?) async throws -> (Data, URLResponse) {
        var request = original
        if request.httpMethod != "GET", request.url?.path != CodeRoute.apiRoot + CodeRoute.logout.path {
            try await refreshIfDue()
            try Task.checkCancellation()
            guard let bearer = lease.bearer else { throw NetworkError.missingBearerToken }
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        // Every outgoing operation is sent once. Only a new session read can follow a denial.
        let (data, response) = try await super.loadData(request, verify: verify)
        if let status = (response as? HTTPURLResponse)?.statusCode, let bearer = lease.bearer,
           request.value(forHTTPHeaderField: "Authorization") == "Bearer \(bearer)" {
            if status == 401 {
                lease.invalidate()
                onEvent(.bearerRejected)
            } else if status == 403, Self.requiresVerification(data) {
                onEvent(.verificationRequired)
            }
        }
        return (data, response)
    }

    static func requiresVerification(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let reasons = ["recent_login", "stronger_authentication", "phishing_resistant", "assurance_required"]
        return [object["reason"], object["code"]].contains { reasons.contains($0 as? String ?? "") }
    }
}
