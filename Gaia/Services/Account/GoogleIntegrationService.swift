import GaiaSDK
import Foundation

enum GoogleDownloadLink {
    static let maximumBytes = 10 * 1024 * 1024

    struct Reference: Identifiable, Equatable, Sendable {
        let path: String
        let provider: String
        var id: String { path }
        var label: String { provider == "google" ? "Download Google file" : "Download Microsoft file" }
    }

    private static let markdownLinks = try? NSRegularExpression(pattern: #"(?<!!)\[[^\]\r\n]*\]\(([^\s)]+)\)"#)

    /// Markdown already supplies an action. Add actions only for whole, otherwise unlinked references.
    static func unlinkedReferences(in text: String) -> [Reference] {
        var seen = Set<String>()
        guard let markdownLinks else { return [] }
        for match in markdownLinks.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let targetRange = Range(match.range(at: 1), in: text) else {
                continue
            }
            let prefix = String(text[..<range.lowerBound].reversed().prefix(while: { !$0.isWhitespace }).reversed())
            let target = String(text[targetRange])
            if !prefix.contains("://"), !prefix.hasPrefix("//"), id(target) != nil { seen.insert(target) }
        }
        return text.split(whereSeparator: { $0.isWhitespace }).compactMap { token in
            var target = String(token)
            if target.count > 1, let first = target.first, ["`", "'", "\""].contains(first), target.last == first {
                target = String(target.dropFirst().dropLast())
            }
            guard id(target) != nil, let provider = provider(target), seen.insert(target).inserted else { return nil }
            return Reference(path: target, provider: provider)
        }
    }

    static func id(_ value: String) -> String? {
        guard let provider = provider(value) else { return nil }
        let prefix = "/integrations/\(provider)/downloads/"
        guard value.hasPrefix(prefix) else { return nil }
        let id = String(value.dropFirst(prefix.count))
        guard id.utf8.count == 32,
            id.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45
            })
        else { return nil }
        return id
    }

    static func provider(_ value: String) -> String? {
        ["google", "microsoft"].first { value.hasPrefix("/integrations/\($0)/downloads/") }
    }

    static func safeFileName(_ value: String?) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let name = String((value ?? "").map { allowed.contains($0) ? $0 : "_" })
            .trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
        guard !name.isEmpty else { return "google-download.bin" }
        guard name.count > 120 else { return name }

        let ext = (name as NSString).pathExtension
        if !ext.isEmpty, ext.count <= 11, ext.allSatisfy({ $0.isLetter || $0.isNumber }) {
            return String(name.prefix(120 - ext.count - 1)) + "." + ext
        }
        return String(name.prefix(120))
    }

    static func fileName(contentDisposition: String?, suggested: String?) -> String {
        for parameter in (contentDisposition ?? "").split(separator: ";") {
            let pair = parameter.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces).lowercased() == "filename*" else {
                continue
            }
            let value = pair[1].trimmingCharacters(in: .whitespaces)
            guard value.lowercased().hasPrefix("utf-8''"),
                let decoded = String(value.dropFirst(7)).removingPercentEncoding
            else { continue }
            return safeFileName(decoded)
        }
        return safeFileName(suggested)
    }
}

struct GoogleDownloadExport: Identifiable {
    let id = UUID()
    let url: URL
    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("gaia-google-downloads", isDirectory: true)
    }

    func remove() {
        let parent = url.deletingLastPathComponent()
        guard parent.deletingLastPathComponent().standardizedFileURL == Self.directory.standardizedFileURL,
            UUID(uuidString: parent.lastPathComponent) != nil
        else { return }
        try? FileManager.default.removeItem(at: parent)
    }

    static func cleanupExpired(all: Bool = false) {
        for entry
            in (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        {
            guard UUID(uuidString: entry.lastPathComponent) != nil else { continue }
            let created = try? entry.resourceValues(forKeys: [.creationDateKey]).creationDate
            if all || created.map({ Date().timeIntervalSince($0) >= 600 }) == true {
                GoogleDownloadExport(url: entry.appendingPathComponent("file")).remove()
            }
        }
    }
}

@MainActor protocol GoogleIntegrationServing {
    var googleAuthorizationGeneration: UUID { get }
    func startGoogle(capabilities: [String], providerAccountId: String?, redirectURI: String) async throws
        -> GoogleIntegrationStart
    func googleTransaction(_ id: String) async throws -> GoogleIntegrationTransaction
}

extension IntegrationService: GoogleIntegrationServing {
    var googleAuthorizationGeneration: UUID { apiClient.authorizationGeneration }

    func downloadGoogleFile(_ id: String) async throws -> GoogleDownloadExport {
        try await apiClient.downloadGoogleFile(id)
    }


}

/// Google callbacks are status hints only; pending local state and an authenticated GET are authoritative.
enum GoogleIntegrationCallback {
    static let redirectURI = "gaiaai://integrations"

    static func isEndpoint(_ url: URL) -> Bool {
        url.scheme == "gaiaai" && url.host == "integrations" && (url.path.isEmpty || url.path == "/")
            && url.port == nil && url.user == nil && url.password == nil && url.fragment == nil
    }

    static func hasGoogleFields(_ url: URL) -> Bool {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains {
            $0.name.lowercased().hasPrefix("integration")
        } == true
    }

    static func transactionId(_ url: URL) -> String? {
        guard isEndpoint(url), let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
            return nil
        }
        var fields: [String: String] = [:]
        for item in items {
            guard fields[item.name] == nil, let value = item.value else { return nil }
            fields[item.name] = value
        }
        guard fields["integrationProvider"] == "google", let status = fields["integrationStatus"],
            ["pending", "connected", "failed"].contains(status), let id = fields["integrationTxnId"],
            !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id.utf8.count <= 256
        else { return nil }
        return id
    }
}

@MainActor final class GoogleIntegrationFlow {
    private struct Pending: Equatable {
        let authorization: UUID
        let expires: Date
    }
    private var pending: [String: Pending] = [:]
    private var verifying: Set<String> = []
    private let service: GoogleIntegrationServing

    init(service: GoogleIntegrationServing) { self.service = service }

    func start(capabilities: [String], providerAccountId: String? = nil) async throws -> URL {
        guard !capabilities.isEmpty, Set(capabilities).isSubset(of: GoogleIntegrationCapability.allowed) else {
            throw NetworkError.invalidResponse
        }
        let authorization = service.googleAuthorizationGeneration
        let result = try await service.startGoogle(
            capabilities: capabilities, providerAccountId: providerAccountId,
            redirectURI: GoogleIntegrationCallback.redirectURI)
        guard service.googleAuthorizationGeneration == authorization, !result.txnId.isEmpty,
            result.txnId.utf8.count <= 256,
            let url = URL(string: result.url), url.scheme == "https", url.host != nil, url.user == nil,
            url.password == nil
        else { throw NetworkError.invalidResponse }
        pending = pending.filter { $0.value.expires > Date() && $0.value.authorization == authorization }
        pending[result.txnId] = Pending(authorization: authorization, expires: Date().addingTimeInterval(600))
        return url
    }

    func complete(callback: URL) async throws -> GoogleIntegrationTransaction? {
        guard let id = GoogleIntegrationCallback.transactionId(callback), let expected = pending[id],
            expected.expires > Date(), expected.authorization == service.googleAuthorizationGeneration,
            verifying.insert(id).inserted
        else { return nil }
        defer { verifying.remove(id) }
        let result = try await service.googleTransaction(id)
        guard !Task.isCancelled, pending[id] == expected,
            service.googleAuthorizationGeneration == expected.authorization,
            result.txnId == id, result.provider == "google", ["pending", "connected", "failed"].contains(result.status)
        else { return nil }
        if result.status != "pending" { pending[id] = nil }
        return result
    }
}

@MainActor protocol MicrosoftIntegrationServing {
    var microsoftAuthorizationGeneration: UUID { get }
    func startMicrosoft(capabilities: [String], providerAccountId: String?, redirectURI: String) async throws
        -> MicrosoftIntegrationStart
    func microsoftTransaction(_ id: String) async throws -> MicrosoftIntegrationTransaction
}

extension IntegrationService: MicrosoftIntegrationServing {
    var microsoftAuthorizationGeneration: UUID { apiClient.authorizationGeneration }

    func downloadMicrosoftFile(_ id: String) async throws -> GoogleDownloadExport {
        try await apiClient.downloadGoogleFile(id, provider: "microsoft")
    }


}

/// Microsoft callbacks are status hints only; pending local state and an authenticated GET are authoritative.
enum MicrosoftIntegrationCallback {
    static let redirectURI = "gaiaai://integrations"

    static func isEndpoint(_ url: URL) -> Bool {
        url.scheme == "gaiaai" && url.host == "integrations" && (url.path.isEmpty || url.path == "/")
            && url.port == nil && url.user == nil && url.password == nil && url.fragment == nil
    }

    static func hasMicrosoftFields(_ url: URL) -> Bool {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains {
            $0.name.lowercased().hasPrefix("integration")
        } == true
    }

    static func transactionId(_ url: URL) -> String? {
        guard isEndpoint(url), let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
            return nil
        }
        var fields: [String: String] = [:]
        for item in items {
            guard fields[item.name] == nil, let value = item.value else { return nil }
            fields[item.name] = value
        }
        guard fields["integrationProvider"] == "microsoft", let status = fields["integrationStatus"],
            ["pending", "connected", "failed"].contains(status), let id = fields["integrationTxnId"],
            !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id.utf8.count <= 256
        else { return nil }
        return id
    }
}

@MainActor final class MicrosoftIntegrationFlow {
    private struct Pending: Equatable {
        let authorization: UUID
        let expires: Date
    }
    private var pending: [String: Pending] = [:]
    private var verifying: Set<String> = []
    private let service: MicrosoftIntegrationServing

    init(service: MicrosoftIntegrationServing) { self.service = service }

    func start(capabilities: [String], providerAccountId: String? = nil) async throws -> URL {
        guard !capabilities.isEmpty, Set(capabilities).isSubset(of: MicrosoftIntegrationCapability.allowed) else {
            throw NetworkError.invalidResponse
        }
        let authorization = service.microsoftAuthorizationGeneration
        let result = try await service.startMicrosoft(
            capabilities: capabilities, providerAccountId: providerAccountId,
            redirectURI: MicrosoftIntegrationCallback.redirectURI)
        guard service.microsoftAuthorizationGeneration == authorization, !result.txnId.isEmpty,
            result.txnId.utf8.count <= 256,
            let url = URL(string: result.url), url.scheme == "https", url.host != nil, url.user == nil,
            url.password == nil
        else { throw NetworkError.invalidResponse }
        pending = pending.filter { $0.value.expires > Date() && $0.value.authorization == authorization }
        pending[result.txnId] = Pending(authorization: authorization, expires: Date().addingTimeInterval(600))
        return url
    }

    func complete(callback: URL) async throws -> MicrosoftIntegrationTransaction? {
        guard let id = MicrosoftIntegrationCallback.transactionId(callback), let expected = pending[id],
            expected.expires > Date(), expected.authorization == service.microsoftAuthorizationGeneration,
            verifying.insert(id).inserted
        else { return nil }
        defer { verifying.remove(id) }
        let result = try await service.microsoftTransaction(id)
        guard !Task.isCancelled, pending[id] == expected,
            service.microsoftAuthorizationGeneration == expected.authorization,
            result.txnId == id, result.provider == "microsoft",
            ["pending", "connected", "failed"].contains(result.status)
        else { return nil }
        if result.status != "pending" { pending[id] = nil }
        return result
    }
}

extension IntegrationService {
    func downloadProviderFile(_ id: String, provider: String) async throws -> GoogleDownloadExport {
        try await apiClient.downloadGoogleFile(id, provider: provider)
    }


}
