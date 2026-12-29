import Foundation
import XCTest

@testable import GaiaSDK

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private let reviewJSON = """
    {"id":"task","targetId":"app","title":"Review","repository":"Clock","branch":"main","host":"QA",
     "state":"review","version":3,"model":"test","updatedAt":"2026-01-01T00:00:00Z",
     "checkpoints":["base","point"],"commitSha":"commit",
     "review":{"base":"base","revision":"current","diff":"","truncated":false,"checks":[]}}
    """

private final class ReviewProtocol: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { /* The fixture replies synchronously. */ }

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic")
        let reply: String
        let receipt = reviewJSON.replacingOccurrences(of: #""version":3"#, with: #""version":4"#)
        if request.httpMethod == "GET" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            switch url.path {
            case CodeTestServer.route("sessions/task/diff"):
                XCTAssertEqual(query, ["scope": "range", "from": "point", "to": "current"])
                reply = #"{"base":"point","revision":"current","diff":"","truncated":false,"checks":[]}"#
            case CodeTestServer.route("sessions/task/file"):
                XCTAssertEqual(query, ["path": "dir/a #1.swift", "merge": "target"])
                reply = """
                    {"path":"dir/a #1.swift","revision":"blob","base":"base","ours":"current","theirs":"next",
                     "merged":"<<<<<<< Current\\ncurrent\\n||||||| Base\\nbase\\n=======\\nnext\\n>>>>>>> Incoming","conflicts":1,"mergeRevision":"tip"}
                    """
            default:
                XCTFail("Unexpected GET")
                reply = "{}"
            }
        } else {
            XCTAssertEqual(request.httpMethod, "POST")
            var data = request.httpBody ?? Data()
            if data.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 2048)
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count > 0 { data = Data(bytes.prefix(count)) }
            }
            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            XCTAssertEqual(json["version"] as? Int, 3)
            XCTAssertNotNil(json["requestId"])
            switch url.path {
            case CodeTestServer.route("sessions/task/file"):
                XCTAssertEqual(json["path"] as? String, "dir/a #1.swift")
                XCTAssertEqual(json["content"] as? String, "resolved")
                XCTAssertEqual(json["revision"] as? String, "blob")
                XCTAssertEqual(json["mergeRevision"] as? String, "tip")
                XCTAssertNil(json["remove"])
                reply = receipt
            case CodeTestServer.route("sessions/task/terminal"):
                XCTAssertEqual(json["extensionId"] as? String, "scan")
                XCTAssertEqual(json["extensionRevision"] as? String, "approved")
                XCTAssertEqual(json["command"] as? String, "scan ./")
                XCTAssertNil(json["image"])
                reply = #"{"exitCode":0,"output":"OK","session":"# + receipt + "}"
            default:
                XCTFail("Unexpected POST")
                reply = "{}"
            }
        }
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil,
                headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class CodeAdvancedReviewTests: XCTestCase {
    private func workspace() throws -> CodeWorkspaceClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReviewProtocol.self]
        return try CodeWorkspaceClient(
            endpoint: CodeTestServer.endpoint("test"), codeToken: "synthetic",
            expiresAt: nil, session: URLSession(configuration: config))
    }

    private func catalog(_ target: String = #""interactive":true"#) throws -> CodeCapabilities {
        try JSONDecoder().decode(
            CodeCapabilities.self,
            from: Data(
                """
                {"enabled":true,"version":1,"interactive":true,"canReview":true,"canCreate":true,"ranges":true,"mergePreview":true,
                 "targets":[{"id":"app","name":"Clock","branch":"main","host":"QA",\(target)}],
                 "extensions":[{"id":"scan","targetId":"app","revision":"approved","command":"scan ./","image":"image","name":"Scan"},
                               {"id":"other","targetId":"else","revision":"rev","command":"bad","image":"image","name":"Other"}]}
                """.utf8))
    }

    private func task() throws -> CodeSession {
        try JSONDecoder().decode(CodeSession.self, from: Data(reviewJSON.utf8))
    }

    func testRangeAndTargetAuthorization() async throws {
        let api = try workspace().sessions
        let task = try task()
        let caps = try catalog()
        XCTAssertEqual(caps.revisions(in: task), ["base", "point", "commit", "current"])
        let result = try await api.range(in: task, from: "point", to: "current", capabilities: caps)
        XCTAssertEqual(result.base, "point")
        for to in ["point", "unrelated"] {
            await assertCodeFailure(.invalidResponse, "Invalid range") {
                _ = try await api.range(in: task, from: "point", to: to, capabilities: caps)
            }
        }
        for grant in [#""interactive":true,"local":true"#, #""interactive":false"#, #""shell":true"#] {
            let other = try catalog(grant)
            XCTAssertFalse(other.allowsManagedReview(task))
            XCTAssertTrue(other.extensions(for: task).isEmpty)
            XCTAssertTrue(other.revisions(in: task).isEmpty)
        }
    }

    func testPreviewAndSaveBindBothRevisions() async throws {
        let client = try workspace()
        let task = try task()
        let caps = try catalog()
        let preview = try await client.mergePreview(path: "dir/a #1.swift", in: task, capabilities: caps)
        XCTAssertFalse(preview.canSave(preview.ours))
        XCTAssertFalse(preview.canSave(preview.merged))
        XCTAssertFalse(preview.canSave("line\r\n>>>>>>> Incoming\r\n"))
        XCTAssertFalse(preview.canSave(String(repeating: "z", count: 262145)))
        XCTAssertTrue(preview.canSave("Heading\n=======\n"))
        XCTAssertTrue(preview.canSave(preview.theirs))
        let saved = try await client.saveMerge(
            preview, content: "resolved", in: task, capabilities: caps, requestId: UUID())
        XCTAssertEqual(saved.version, 4)
    }

    func testExtensionUsesApprovedRecipe() async throws {
        let client = try workspace()
        let task = try task()
        let caps = try catalog()
        XCTAssertEqual(caps.extensions(for: task).map(\.id), ["scan"])
        let item = try XCTUnwrap(caps.extensions(for: task).first)
        let result = try await client.runExtension(item, in: task, capabilities: caps, requestId: UUID())
        XCTAssertEqual(result.output, "OK")
        let bad = try XCTUnwrap(caps.extensions?.last)
        await assertCodeFailure(.invalidResponse, "Wrong target") {
            _ = try await client.runExtension(bad, in: task, capabilities: caps, requestId: UUID())
        }
    }

    func testCaptureChecksTheEncodedLengthAndJPEGSignature() {
        let image = Data([0xff, 0xd8, 0xff, 0xe0])
        let jpeg = image.base64EncodedString()
        XCTAssertEqual(CodeCapture.decodeJPEG(jpeg, maximumEncodedBytes: jpeg.count), image)
        XCTAssertNil(CodeCapture.decodeJPEG(jpeg, maximumEncodedBytes: jpeg.count - 1))
        XCTAssertNil(CodeCapture.decodeJPEG(Data([0, 0, 0]).base64EncodedString(), maximumEncodedBytes: 8))
        XCTAssertNil(CodeCapture.decodeJPEG(jpeg + "?", maximumEncodedBytes: 16))
    }

    func testBrowserReportOnlyAcceptsGuestLocalEvidence() {
        let output =
            #"{"title":"Demo","viewport":"tablet","width":800,"content":820,"missingAlt":3,"url":"file:///work/home.html"}"#
        XCTAssertEqual(CodeBrowserReport.parse(output)?.missingAlt, 3)
        XCTAssertNil(CodeBrowserReport.parse(output)?.requestedWidth)
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        let checkout = root.appendingPathComponent("work", isDirectory: true).absoluteString
        let outside = root.appendingPathComponent("else", isDirectory: true).absoluteString
        let remote = CodeTestServer.endpoint("outside").absoluteString + "/"
        for replacement in [remote, checkout + "../", outside] {
            XCTAssertNil(CodeBrowserReport.parse(output.replacingOccurrences(of: checkout, with: replacement)))
        }
        XCTAssertNil(CodeBrowserReport.parse(output.replacingOccurrences(of: "tablet", with: "other")))
    }

    func testBrowserReportKeepsRequestedAndMeasuredWidthsSeparate() throws {
        func report(_ requested: Int) -> CodeBrowserReport? {
            CodeBrowserReport.parse(
                #"{"title":"Demo","viewport":"phone","requestedWidth":\#(requested),"width":980,"content":980,"missingAlt":0,"url":"file:///work/home.html"}"#
            )
        }
        let scaled = try XCTUnwrap(report(390))
        XCTAssertEqual(scaled.requestedWidth, 390)
        XCTAssertEqual(scaled.width, 980)
        XCTAssertEqual(report(980)?.requestedWidth, 980)
        XCTAssertNil(report(0))
        XCTAssertNil(report(-1))
    }

    func testRoutineRequiresCurrentPassingReceipt() throws {
        func routine(_ extra: String) throws -> CodeRoutine {
            try JSONDecoder().decode(
                CodeRoutine.self,
                from: Data(
                    """
                    {"id":"review","name":"Review","targetId":"app","model":"test","kind":"review","prompt":"Review","revision":"ok"\(extra)}
                    """.utf8))
        }
        XCTAssertTrue(try routine("").canStart)
        XCTAssertFalse(try routine(#","requiresPassing":"check""#).canStart)
        XCTAssertFalse(try routine(#","requiresPassing":"check","prerequisiteMet":false"#).canStart)
        XCTAssertTrue(try routine(#","requiresPassing":"check","prerequisiteMet":true"#).canStart)
    }
}
