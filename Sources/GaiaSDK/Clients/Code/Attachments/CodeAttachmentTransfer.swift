import Foundation

private let chunkBytes = 196_608

private struct UploadPart: Encodable {
    let id: String
    let name: String
    let mimeType: String
    let size: Int
    let offset: Int
    let data: String
}

private struct UploadReceipt: Decodable {
    let offset: Int
    let attachment: CodeAttachment?
}

private struct DownloadPart: Decodable {
    let offset: Int
    let data: String
    let done: Bool
}

extension CodeSessionsClient {
    /// Only task creation and follow-ups use this path. A text-only request
    /// keeps its original wire shape, including on servers without media support.
    func uploadAttachments(
        _ files: [CodeAttachmentFile], prompt: String, model: String?, catalog: CodeCapabilities?
    ) async throws -> [String]? {
        guard !files.isEmpty else { return nil }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt.utf16.count <= 4000 else {
            throw NetworkError.invalidResponse
        }
        try CodeAttachment.validate(files.map(\.metadata), supported: catalog?.attachmentKinds(for: model) ?? [])

        do {
            for file in files {
                try await upload(file)
            }
        } catch let error as NetworkError {
            switch error {
            case .missingBearerToken, .apiError(401, _, _), .httpError(401, _),
                 .apiError(403, _, _), .httpError(403, _):
                throw error
            case .apiError(400...499, _, _), .httpError(400...499, _):
                throw CodeAttachmentError.refused
            default:
                throw CodeAttachmentError.uploadFailed
            }
        } catch {
            try Task.checkCancellation()
            throw CodeAttachmentError.uploadFailed
        }
        return files.map(\.id)
    }

    private func upload(_ file: CodeAttachmentFile) async throws {
        let handle = try FileHandle(forReadingFrom: file.previewURL)
        defer { try? handle.close() }

        let item = file.metadata
        var sent = 0
        while sent < item.size {
            try await prepareAttachmentRequest()
            let length = min(chunkBytes, item.size - sent)
            guard let bytes = try handle.read(upToCount: length), bytes.count == length else {
                throw CodeAttachmentError.invalidFile
            }
            let part = UploadPart(id: item.id, name: item.name, mimeType: item.mimeType, size: item.size,
                                  offset: sent, data: bytes.base64EncodedString())
            let receipt: UploadReceipt = try await api.requestJSON(CodeRoute.attachments.path, method: .POST, payload: part)
            try verify()
            try Task.checkCancellation()

            sent += length
            guard receipt.offset == sent, receipt.attachment == (sent == item.size ? item : nil) else {
                throw NetworkError.invalidResponse
            }
        }
    }

    /// Download on demand. No URL from task data is ever used as a network or filesystem path.
    public func attachment(_ item: CodeAttachment, sessionID: String) async throws -> CodeAttachmentFile {
        try item.validate()
        let path = "\(CodeRoute.sessions.path)/\(try codeSessionSegment(sessionID))/attachments/\(item.id)"
        let file = try CodeAttachmentFile(empty: item)
        let output = try FileHandle(forWritingTo: file.previewURL)
        defer { try? output.close() }

        var offset = 0
        var preparationRetries = 0
        while offset < item.size {
            try await prepareAttachmentRequest()
            let part: DownloadPart
            do {
                part = try await api.requestJSON(
                    path, queryItems: [URLQueryItem(name: "offset", value: String(offset))]
                )
            } catch let issue as NetworkError {
                // A task may be visible before Media finishes persisting its bytes.
                // A read is safe to retry. Never repeat the task or upload here.
                switch issue {
                case .apiError(409, _, _), .httpError(409, _):
                    guard offset == 0, preparationRetries < 6 else { throw issue }
                    try await Task.sleep(for: .milliseconds(200 << preparationRetries))
                    preparationRetries += 1
                    continue
                default: throw issue
                }
            }
            try verify()
            try Task.checkCancellation()
            guard part.offset > offset, part.offset <= item.size, part.done == (part.offset == item.size),
                  part.offset - offset <= chunkBytes, part.data.utf8.count <= chunkBytes * 4 / 3,
                  let bytes = Data(base64Encoded: part.data), bytes.count == part.offset - offset else {
                throw NetworkError.invalidResponse
            }
            try output.write(contentsOf: bytes)
            offset = part.offset
        }
        return file
    }

    private func prepareAttachmentRequest() async throws {
        try Task.checkCancellation()
        try verify()
        try await prepareWrite()
        try Task.checkCancellation()
        try verify()
    }
}
