import Foundation
import GaiaSDK

typealias ProjectsService = ProjectsClient

extension ProjectEntry {
    var isProcessing: Bool {
        ["uploading", "queued", "extracting", "indexing", "deleting"].contains(status ?? "")
    }

    var canRetry: Bool {
        status == "failed" && failureGuidance == nil
    }

    var failureGuidance: String? {
        guard status == "failed" else { return nil }
        switch errorCode {
        case "document_ocr_required", "document_no_text":
            return "Upload a copy with readable text."
        case "document_invalid_pdf":
            return "Check that the PDF opens without a password, then upload it again."
        case "document_too_much_text", "document_too_many_pages":
            return "Split the document into smaller files and upload them separately."
        default:
            return nil
        }
    }
}

extension ProjectsClient {
    convenience init(apiClient: APIClient, credentials: OAuthCredentialState = .shared) {
        self.init(api: apiClient, captureAccount: {
            let snapshot = credentials.snapshot()
            return {
                guard credentials.isCurrent(snapshot) else { throw CancellationError() }
            }
        })
    }

    func upload(_ url: URL, project: GaiaProject) async throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        _ = try Self.documentContentType(for: url.lastPathComponent)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: Self.maximumDocumentBytes + 1) ?? Data()

        try await upload(bytes, fileName: url.lastPathComponent, project: project)
    }
}
