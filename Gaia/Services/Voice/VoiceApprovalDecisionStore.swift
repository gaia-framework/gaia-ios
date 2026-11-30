import GaiaSDK
import Foundation

struct VoiceApprovalDecisionScope: Equatable {
    let server: String
    let accountId: String
    let serverComponent: String
    let accountComponent: String

    init(server: String, accountId: String) throws {
        guard var url = URLComponents(string: server), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              !accountId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, accountId.utf8.count <= 128 else {
            throw VoiceProtocolError.malformed
        }
        url.scheme = scheme; url.host = host.lowercased()
        if url.port == (scheme == "https" ? 443 : 80) { url.port = nil }
        guard let canonical = url.url?.absoluteString, canonical.utf8.count <= 180 else { throw VoiceProtocolError.malformed }
        func component(_ value: String) -> String {
            Data(value.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
        }
        self.server = canonical; self.accountId = accountId
        serverComponent = component(canonical); accountComponent = component(accountId)
    }
}

struct VoiceApprovalDecisionMarker: Codable, Equatable {
    let approvalId: String
    let decision: String
    var acknowledgment: RunApprovalAcknowledgment? = nil
}

@MainActor protocol VoiceApprovalDecisionStoring {
    func pending(runId: String) throws -> VoiceApprovalDecisionMarker?
    func put(runId: String, marker: VoiceApprovalDecisionMarker) throws
    func acknowledge(runId: String, approvalId: String, tools: [RunApprovalToolIdentity]) throws
    func remove(runId: String, approvalId: String) throws
}

/// Opaque submission markers and acknowledged identities only. No token, arguments, result or media content.
@MainActor final class VoiceApprovalDecisionStore: VoiceApprovalDecisionStoring {
    private let directory: URL
    private let legacyFile: URL?
    private var file: URL { directory.appendingPathComponent("approval-decisions-v1.json") }

    init(directory: URL? = nil, scope: VoiceApprovalDecisionScope? = nil) {
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GAIA/Voice", isDirectory: true)
        self.directory = scope.map { root.appendingPathComponent("scoped-v1", isDirectory: true)
            .appendingPathComponent($0.serverComponent, isDirectory: true).appendingPathComponent($0.accountComponent, isDirectory: true) } ?? root
        legacyFile = scope == nil ? nil : root.appendingPathComponent("approval-decisions-v1.json")
    }

    func pending(runId: String) throws -> VoiceApprovalDecisionMarker? { try read()[runId] ?? legacyMarker(runId: runId) }

    private func legacyMarker(runId: String) throws -> VoiceApprovalDecisionMarker? {
        guard let legacyFile, var marker = try read(file: legacyFile)[runId] else { return nil }
        // Legacy ownership is unknown. Retain the guard without importing a receipt into another scope.
        marker.acknowledgment = nil
        return marker
    }

    func put(runId: String, marker: VoiceApprovalDecisionMarker) throws {
        var records = try read()
        guard records[runId] == nil, records.count < 512, valid(runId), valid(marker.approvalId),
              try legacyMarker(runId: runId)?.approvalId != marker.approvalId,
              validDecision(runId: runId, decision: marker.decision), validAcknowledgment(marker, runId: runId) else { throw VoiceProtocolError.uncertainCommand }
        records[runId] = marker
        try write(records)
    }

    func remove(runId: String, approvalId: String) throws {
        var records = try read()
        guard records[runId]?.approvalId == approvalId else { return }
        records.removeValue(forKey: runId)
        try write(records)
    }

    func acknowledge(runId: String, approvalId: String, tools: [RunApprovalToolIdentity]) throws {
        var records = try read()
        guard var marker = records[runId], marker.approvalId == approvalId,
              ["approving", "rejecting"].contains(marker.decision) else { throw VoiceProtocolError.uncertainCommand }
        marker.acknowledgment = RunApprovalAcknowledgment(runId: runId, approvalRequestId: approvalId,
            toolStatus: marker.decision == "approving" ? "approved" : "rejected", tools: tools)
        guard validAcknowledgment(marker, runId: runId) else { throw VoiceProtocolError.malformed }
        records[runId] = marker
        try write(records)
    }

    private func read() throws -> [String: VoiceApprovalDecisionMarker] { try read(file: file) }

    private func read(file: URL) throws -> [String: VoiceApprovalDecisionMarker] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard let size = attributes[.size] as? NSNumber, size.intValue <= 196_608 else { throw VoiceProtocolError.malformed }
        let records = try JSONDecoder().decode([String: VoiceApprovalDecisionMarker].self, from: Data(contentsOf: file))
        guard records.count <= 512, records.allSatisfy({ valid($0.key) && valid($0.value.approvalId)
            && validDecision(runId: $0.key, decision: $0.value.decision) && validAcknowledgment($0.value, runId: $0.key) }) else { throw VoiceProtocolError.malformed }
        return records
    }

    private func write(_ records: [String: VoiceApprovalDecisionMarker]) throws {
        let data = try JSONEncoder().encode(records)
        guard data.count <= 196_608 else { throw VoiceProtocolError.malformed }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        var excluded = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)
        #endif
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try data.write(to: file, options: options)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    private func validDecision(runId: String, decision: String) -> Bool {
        runId.hasPrefix("clarification:") ? decision == "answer" : ["approving", "rejecting"].contains(decision)
    }

    private func validAcknowledgment(_ marker: VoiceApprovalDecisionMarker, runId: String) -> Bool {
        guard let receipt = marker.acknowledgment else { return true }
        return !runId.hasPrefix("clarification:") && receipt.runId == runId && receipt.approvalRequestId == marker.approvalId
            && receipt.toolStatus == (marker.decision == "approving" ? "approved" : "rejected") && receipt.tools.count <= 256
            && receipt.tools.allSatisfy { identity in
                (identity.toolInvocationId != nil || identity.contentItemId != nil)
                    && identity.toolInvocationId.map(valid) != false && identity.contentItemId.map(valid) != false
            }
    }

    private func valid(_ id: String) -> Bool { !id.isEmpty && id.utf8.count <= 128 }
}
