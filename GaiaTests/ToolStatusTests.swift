import GaiaSDK
import XCTest
#if canImport(UIKit)
import AVFoundation
import UIKit
import ImageIO
import SwiftUI
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Gaia

private let savedWebSourcesJSON = #"{"version":1,"entries":[{"sourceRef":"other","toolInvocationId":"search","url":"https://other.example/page","title":"Other page","observedKind":"search_result","observedAt":"2026-10-20T12:00:00Z","citedInAnswer":false},{"sourceRef":"cited","toolInvocationId":"open","url":"https://cited.example/page","faviconUrl":"https://icons.example.com/cited.png?v=3","title":"<script>alert(1)</script> [literal](javascript:bad)","observedKind":"extracted_page","observedAt":"2026-10-20T12:00:01Z","citedInAnswer":true}]}"#

final class ToolStatusMergeTests: XCTestCase {
    func testApprovalEnvelopeRejectsUnknownCallsAndPreservesValidGenericTools() {
        let generic = toolApproval("a").gatedToolCalls[0]
        let missingName = RunApprovalGatedToolCall(
            providerCallId: "unknown", toolName: " \n", toolArgumentsHash: nil,
            summary: "Unknown tool", approvalCategory: nil, displayArguments: nil, requestedPayloadPreview: nil)
        for calls in [[], [missingName], [generic, missingName], [generic, generic]] {
            let approval = PendingRunApproval(
                approvalRequestId: "a", checkpointId: "checkpoint", summary: "Review", status: .pending,
                createdAt: "2026-10-28T00:00:00Z", gatedToolCalls: calls, completedToolCalls: nil)
            XCTAssertNotNil(approval.envelopeError)
            XCTAssertNotNil(approval.approvalPreviewError)
        }
        XCTAssertNil(toolApproval("a").envelopeError)
        XCTAssertNil(toolApproval("a").approvalPreviewError)
        for calls in ["null", "[]", "{}", "[null]", #"[{"value":{"toolName":"gmail_send"}}]"#] {
            let payload = """
                {"approvalRequestId":"a","checkpointId":"checkpoint","summary":"Review","status":"pending",
                 "createdAt":"2026-10-28T00:00:00Z","gatedToolCalls":\(calls)}
                """
            if let decoded = try? JSONDecoder().decode(PendingRunApproval.self, from: Data(payload.utf8)) {
                XCTAssertNotNil(decoded.approvalPreviewError, calls)
            }
        }
    }

    func testMailApprovalsRequireCanonicalSHA256DigestForBothProviders() {
        var preview: [String: JSONValue] = [
            "providerAccountId": .string("account"),
            "senderAccount": .object(["providerAccountId": .string("account"), "email": .string("sender@example.test")]),
            "to": .array([.string("recipient@example.test")]), "cc": .array([]), "bcc": .array([]),
            "subject": .string("Synthetic"), "body": .string("Synthetic"), "attachments": .array([])
        ]
        for tool in ["gmail_send", "outlook_send"] {
            for digest in ["garbage", String(repeating: "a", count: 63), String(repeating: "A", count: 64),
                           String(repeating: "g", count: 64), String(repeating: "a", count: 64) + "\n"] {
                preview["digest"] = .string(digest)
                let call = RunApprovalGatedToolCall(providerCallId: "call", toolName: tool,
                    toolArgumentsHash: "arguments", summary: "Review", approvalCategory: nil,
                    displayArguments: nil, requestedPayloadPreview: .object(preview))
                XCTAssertNotNil(call.approvalPreviewError, "\(tool): \(digest)")
            }
            preview["digest"] = .string(String(repeating: "a", count: 64))
            XCTAssertNil(MailApprovalPreview.error(toolName: tool, preview: .object(preview)))
        }
    }

    func testSharedHistoryProjectionPreservesSourcesVoiceAndRunMembership() throws {
        let json = "{\"id\":\"saved\",\"role\":\"assistant\",\"content\":[],\"runId\":\"run\",\"voice\":{\"sessionId\":\"session\",\"kind\":\"task_result\"},\"webSources\":\(savedWebSourcesJSON)}"
        let saved = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        let projected = ChatMessage(apiMessage: saved)
        XCTAssertEqual(projected.webSources, saved.webSources)
        XCTAssertEqual(projected.voice, saved.voice)
        XCTAssertEqual(projected.runId, "run")
        XCTAssertTrue(ChatContentVisibility.isVisible(projected, intermediate: false, reasoning: false, tools: false))
        let roundTrip = try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(roundTrip.webSources, saved.webSources)
        XCTAssertEqual(roundTrip.voice, saved.voice)
    }

    @MainActor func testWorkerHistoryAndSourceOnlyRecoveryRetainSources() throws {
        let worker = Subagent(id: "worker", parentRunId: "parent", rootRunId: "parent",
            conversationId: "child", state: "open", revision: 1)
        let json = "{\"id\":\"saved\",\"role\":\"assistant\",\"content\":[],\"webSources\":\(savedWebSourcesJSON)}"
        let saved = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        let recoveryJSON = "{\"runId\":\"run\",\"conversationId\":\"child\",\"status\":\"running\",\"latestSequence\":4,\"partialMessage\":{\"messageId\":\"saved\",\"contentItems\":[],\"webSources\":\(savedWebSourcesJSON)}}"
        let recovery = try JSONDecoder().decode(RunRecoveryResponse.self, from: Data(recoveryJSON.utf8))
        for messages in [[saved], []] {
            let projected = SubagentWorkerModel.project(SubagentDetail(worker: worker, runs: [], messages: messages, recovery: recovery))
            XCTAssertEqual(projected.count, 1)
            XCTAssertEqual(projected.first?.webSources, saved.webSources)
            XCTAssertEqual(projected.first?.runId, "run")
        }
        var cleared = saved
        cleared.webSources = MessageWebSources(version: 1, entries: [])
        let projected = SubagentWorkerModel.project(SubagentDetail(worker: worker, runs: [], messages: [cleared], recovery: recovery))
        XCTAssertEqual(projected.first?.webSources?.entries, [], "Saved explicit clear must not be revived by stale recovery")
    }

    private func source(_ ref: String, url: String = "https://example.com/page", title: String? = nil, faviconUrl: String? = nil,
                        kind: MessageWebSource.ObservedKind = .searchResult, cited: Bool = false) -> MessageWebSource {
        MessageWebSource(sourceRef: ref, toolInvocationId: "tool-\(ref)", url: url, title: title, faviconUrl: faviconUrl,
            observedKind: kind, observedAt: "2026-10-24T12:00:00Z", citedInAnswer: cited)
    }

    func testSourceIconSelectionPrefersOpenedAndFallsBackToRecordedSearch() throws {
        let search = source("search", title: "Search headline", faviconUrl: "https://icons.example.com/search.png", cited: true)
        let opened = source("open", title: "Opened headline", faviconUrl: "https://icons.example.com/open.png", kind: .extractedPage)
        let invalid = source("bad-open", faviconUrl: "http://localhost/icon", kind: .extractedPage)

        for entries in [[search, opened, invalid], [invalid, opened, search]] {
            let saved = MessageWebSources(version: 1, entries: entries)
            let row = try XCTUnwrap(saved.viewableEntries.first)

            XCTAssertEqual(row.faviconUrl, opened.faviconUrl)
            XCTAssertEqual(row.displayTitle, "Opened headline")
            XCTAssertEqual(row.observedKind, .extractedPage)
            XCTAssertTrue(row.citedInAnswer)
            XCTAssertEqual(saved.entries, entries)
        }

        let fallback = MessageWebSources(version: 1, entries: [invalid, search]).viewableEntries.first

        XCTAssertEqual(fallback?.faviconUrl, search.faviconUrl)
        XCTAssertEqual(fallback?.observedKind, .extractedPage)
        XCTAssertNil(MessageWebSources(version: 1, entries: [invalid]).viewableEntries.first?.faviconUrl)
    }

    func testSourceIconURLPolicyRejectsUnsafeAndSensitiveDecoration() {
        let unsafe = ["http://example.com/i.png", "//example.com/i.png", "data:image/png,bad", "file:///i.png",
                      "https://user:password@example.com/i.png", "https://localhost/i.png", "https://router/i.png",
                      "https://host.local/i.png", "https://host.internal/i.png", "https://host.lan/i.png",
                      "https://127.0.0.1/i.png", "https://192.168.1.1/i.png", "https://[::1]/i.png",
                      "https://2130706433/i.png", "https://0x7f000001/i.png", "https://example.com:444/i.png",
                      "https://example.com/\nicon", "https://example.com/i?%74oken=secret",
                      "https://example.com/i?X-Amz-Signature=secret", "https://example.com/i?api_key=secret",
                      "https://example.com/i?key=secret", "https://example.com/i?sig=secret",
                      "https://example.com/" + String(repeating: "a", count: 2048)]

        for value in unsafe + ["https://127.0x1/icon", "https://0x7f.0x0.0x0.0x1/icon"] {
            XCTAssertNil(SourceIconPolicy.safeURL(value), value)
        }

        XCTAssertEqual(SourceIconPolicy.safeURL("HTTPS://ICONS.EXAMPLE.COM:443/i.png?v=3#old")?.absoluteString,
                       "https://icons.example.com/i.png?v=3")

        XCTAssertNil(SourceIconPolicy.safeURL(nil))
        XCTAssertNil(SourceIconPolicy.safeURL(""))
    }

    func testSourceIconResponsePolicyRejectsRedirectsErrorsNonImagesAndOversize() throws {
        let url = try XCTUnwrap(URL(string: "https://icons.example.com/i.png"))

        for (status, mime, length, accepted) in [(200, "image/png", "32", true), (200, "image/x-icon", "32", true),
                (302, "image/png", "32", false), (404, "image/png", "32", false),
                (200, "text/html", "32", false), (200, "image/svg+xml", "32", false),
                (200, "image/png", "262145", false)] {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                headerFields: ["Content-Type": mime, "Content-Length": length]))

            XCTAssertEqual(SourceIconPolicy.accepts(response), accepted)
        }
    }

    func testMalformedOptionalIconKeepsTheSourceAndLegacyIconsRemainAbsent() throws {
        let base = #"{"sourceRef":"saved","toolInvocationId":"tool","url":"https://example.com/page","observedKind":"search_result","observedAt":"now","citedInAnswer":true"#

        for decoration in ["", #", "faviconUrl":null"#, #", "faviconUrl":42"#, #", "faviconUrl":{"unexpected":true}"#] {
            let source = try JSONDecoder().decode(MessageWebSource.self, from: Data((base + decoration + "}").utf8))

            XCTAssertNil(source.faviconUrl)
            XCTAssertEqual(source.sourceRef, "saved")
            XCTAssertTrue(source.citedInAnswer)
            XCTAssertNotNil(source.safeURL)
        }
    }

    func testSourcePresentationGroupsSearchAndOpenedInEitherOrderWithoutChangingEvidence() throws {
        let search = source("search", title: "Search headline", cited: true)
        let opened = source("opened", title: "Opened headline", kind: .extractedPage)

        for entries in [[search, opened], [opened, search]] {
            let saved = MessageWebSources(version: 1, entries: entries)
            let before = try JSONEncoder().encode(saved)
            let row = try XCTUnwrap(saved.viewableEntries.first)

            XCTAssertEqual(saved.viewableEntries.count, 1)
            XCTAssertEqual(row.displayTitle, "Opened headline")
            XCTAssertEqual(row.observedKind, .extractedPage)
            XCTAssertTrue(row.citedInAnswer)
            XCTAssertEqual(saved.entries, entries)
            XCTAssertEqual(try JSONDecoder().decode(MessageWebSources.self, from: before), saved)
        }
    }

    func testSourcePresentationFindsLateOpenedTitleAndFallsBackToSearchTitle() throws {
        let search = source("search", title: "Search headline")
        let untitledOpened = source("empty-open", title: "   ", kind: .extractedPage)
        let titledOpened = source("titled-open", title: "  Final opened headline  ", kind: .extractedPage)

        for entries in [[search, untitledOpened, titledOpened], [titledOpened, untitledOpened, search]] {
            XCTAssertEqual(MessageWebSources(version: 1, entries: entries).viewableEntries.map(\.displayTitle), ["Final opened headline"])
        }
        let fallback = MessageWebSources(version: 1, entries: [untitledOpened, search]).viewableEntries

        XCTAssertEqual(fallback.map(\.displayTitle), ["Search headline"])
        XCTAssertEqual(fallback.first?.observedKind, .extractedPage)
    }

    func testSourcePresentationNormalizesHostDefaultPortsAndFragments() {
        let saved = MessageWebSources(version: 1, entries: [
            source("https-search", url: "HTTPS://EXAMPLE.COM:443/page#result", title: "example.com"),
            source("https-open", url: "https://example.com/page#opened", title: "Page title", kind: .extractedPage),
            source("http-search", url: "http://EXAMPLE.COM:80#result"),
            source("http-open", url: "http://example.com/#opened", kind: .extractedPage)
        ])

        XCTAssertEqual(saved.viewableEntries.count, 2)
        XCTAssertEqual(saved.viewableEntries.map(\.displayTitle), ["Page title", "example.com"])
        XCTAssertEqual(saved.viewableEntries.map(\.observedKind), [.extractedPage, .extractedPage])
        XCTAssertEqual(saved.entries.count, 4)
    }

    func testSourcePresentationKeepsQueriesPathsProtocolsAndNondefaultPortsDistinctWithStableCitedOrder() {
        let saved = MessageWebSources(version: 1, entries: [
            source("first", url: "https://example.com/page?q=1"),
            source("second", url: "https://example.com/page?q=2", cited: true),
            source("path", url: "https://example.com/Page?q=1"),
            source("protocol", url: "http://example.com/page?q=1", cited: true),
            source("port", url: "https://example.com:444/page?q=1"),
            source("first-open", url: "https://example.com/page?q=1#opened", kind: .extractedPage, cited: true),
            source("query-order", url: "https://example.com/page?b=2&a=1"),
            source("query-order-2", url: "https://example.com/page?a=1&b=2")
        ])

        XCTAssertEqual(saved.viewableEntries.map(\.sourceRef), ["first-open", "second", "protocol", "path", "port", "query-order", "query-order-2"])
    }

    func testSourcePresentationIgnoresBlankDomainAndURLPlaceholderTitles() {
        let entries = [
            source("blank", title: " \n "),
            source("domain", title: "EXAMPLE.COM", kind: .extractedPage),
            source("url", title: "https://example.com/page", kind: .extractedPage),
            source("normalized-url", title: "https://EXAMPLE.COM:443/page#title", kind: .extractedPage)
        ]

        XCTAssertEqual(MessageWebSources(version: 1, entries: entries).viewableEntries.map(\.displayTitle), ["example.com"])
        let withHeadline = entries + [source("headline", title: " Useful search title ")]

        XCTAssertEqual(MessageWebSources(version: 1, entries: withHeadline).viewableEntries.map(\.displayTitle), ["Useful search title"])
    }

    func testSourcePresentationRejectsUnsafeCapturesBeforeGrouping() {
        let unsafe = ["javascript:alert(1)", "data:text/html,bad", "file:///tmp/file", "https://user:secret@example.com/page",
                      "https://example.com/page\n", "https://example.com/\u{7f}", "https:///", "//example.com/page"]
            .enumerated().map { source("unsafe-\($0.offset)", url: $0.element, title: "Unsafe title", kind: .extractedPage, cited: true) }
        let entries = [source("safe", title: "Safe search title")] + unsafe
        let rows = MessageWebSources(version: 1, entries: entries).viewableEntries

        XCTAssertEqual(rows.map(\.sourceRef), ["safe"])
        XCTAssertEqual(rows.map(\.displayTitle), ["Safe search title"])
        XCTAssertFalse(rows[0].citedInAnswer)
        XCTAssertEqual(rows[0].observedKind, .searchResult)
    }

    func testMalformedOptionalSourceMetadataNeverBreaksRecoveryOrHistory() throws {
        let unsupported = #"{"version":2,"entries":[{"observedKind":"future_native_source"}]}"#

        for metadata in [unsupported, #"{"version":1,"entries":[{"sourceRef":"broken"}]}"#, #""unexpected""#] {
            let history = try JSONDecoder().decode(Message.self, from: Data(
                "{\"id\":\"saved\",\"role\":\"assistant\",\"content\":[],\"webSources\":\(metadata)}".utf8))
            let recovery = try JSONDecoder().decode(RunRecoveryPartialMessage.self, from: Data(
                "{\"messageId\":\"saved\",\"contentItems\":[],\"webSources\":\(metadata)}".utf8))

            XCTAssertNil(history.webSources)
            XCTAssertNil(recovery.webSources)
            XCTAssertTrue(recovery.contentItems.isEmpty)
        }
    }

    func testSavedWebSourcesDecodeAcrossHistoryResultAndRecoveryWithoutChangingText() throws {
        let messageJSON = "{\"id\":\"saved\",\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"Original **Markdown**\"}],\"webSources\":\(savedWebSourcesJSON)}"
        let message = try JSONDecoder().decode(Message.self, from: Data(messageJSON.utf8))
        let result = try JSONDecoder().decode(RunResultResponse.self, from: Data("{\"runId\":\"run\",\"status\":\"completed\",\"message\":\(messageJSON)}".utf8))
        let recovery = try JSONDecoder().decode(RunRecoveryPartialMessage.self,
            from: Data("{\"messageId\":\"saved\",\"contentItems\":[],\"webSources\":\(savedWebSourcesJSON)}".utf8))

        XCTAssertEqual(message.content.first?.text, "Original **Markdown**")
        XCTAssertEqual(message.webSources?.entries.last?.faviconUrl, "https://icons.example.com/cited.png?v=3")
        XCTAssertEqual(message.webSources, result.message?.webSources)
        XCTAssertEqual(message.webSources, recovery.webSources)
        XCTAssertEqual(try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(message)).webSources, message.webSources)
        let legacy = try JSONDecoder().decode(Message.self, from: Data(#"{"id":"old","role":"assistant","content":[]}"#.utf8))

        XCTAssertNil(legacy.webSources)
    }

    func testSavedSourcesSortCitedFirstKeepTitlesLiteralAndRejectUnsafeLinks() throws {
        let sources = try JSONDecoder().decode(MessageWebSources.self, from: Data(savedWebSourcesJSON.utf8))

        XCTAssertEqual(sources.viewableEntries.map(\.sourceRef), ["cited", "other"])
        XCTAssertEqual(sources.viewableEntries[0].displayTitle, "<script>alert(1)</script> [literal](javascript:bad)")
        let original = sources.entries[0]

        for url in ["javascript:alert(1)", "data:text/html,bad", "file:///tmp/file", "https://user:secret@example.com", "https://example.com/\nredirect"] {
            let unsafe = MessageWebSource(sourceRef: original.sourceRef, toolInvocationId: original.toolInvocationId, url: url,
                title: original.title, observedKind: original.observedKind, observedAt: original.observedAt, citedInAnswer: false)

            XCTAssertNil(unsafe.safeURL)
        }

        XCTAssertTrue(MessageWebSources(version: 2, entries: sources.entries).viewableEntries.isEmpty)
        let sourceOnly = ChatMessage(message: "", isUser: false, content: [], runId: "run", webSources: sources)

        XCTAssertFalse(sourceOnly.isEmptySettledRunRow)
    }

    func testNativeImageCompletionMergesByMediaIdentityAcrossDeliveryRefresh() {
        let streamed = MessageContentItem(type: "image", text: nil, url: "https://storage.invalid/old", contentItemId: "streamed",
            mediaId: "image-a", fileName: "original.jpeg", mimeType: "image/jpeg")
        let completed = MessageContentItem(type: "image", text: nil, url: "https://storage.invalid/fresh", contentItemId: "persisted",
            mediaId: "image-a", fileSize: 123, urlExpiresAt: "later")
        let different = MessageContentItem(type: "image", text: nil, url: nil, mediaId: "image-b")
        var message = ChatMessage(message: "", isUser: false, content: [streamed])
        message.upsertContentItem(completed)
        message.upsertContentItem(different)
        XCTAssertEqual(message.content.map(\.mediaId), ["image-a", "image-b"])
        XCTAssertEqual(message.content[0].url, completed.url)
        XCTAssertEqual(message.content[0].mimeType, "image/jpeg")
        XCTAssertEqual(message.content[0].fileName, "original.jpeg")
        XCTAssertEqual(message.content[0].fileSize, 123)
        XCTAssertEqual(message.content[0].contentItemId, "streamed")
        let history = ChatMessage.normalizedContentItems([streamed, completed, different])
        XCTAssertEqual(history, message.content)
        let settled = ChatMessage.mergeCompletedContent(existingContent: [streamed], nextContent: [streamed, completed, different])
        XCTAssertEqual(settled, history)
    }

    func testImageCatalogRetainsCustomControlsAndEditingDefault() throws {
        let json = #"{"id":"openai/gpt-image-2.5-flare","provider":"openai","type":"image","capabilities":{"qualities":["auto","low","xhigh","max"],"outputFormats":["png","jpeg","webp"],"outputCompression":true,"customSize":{"multiple":16,"maxEdge":3840,"minPixels":65536,"maxPixels":9437184,"maxAspectRatio":3},"future":true}}"#
        let model = try JSONDecoder().decode(Model.self, from: Data(json.utf8))
        XCTAssertEqual(model.type, "image")
        XCTAssertEqual(model.capabilities?.qualities, ["auto", "low", "xhigh", "max"])
        XCTAssertEqual(model.capabilities?.customSize?.maxPixels, 9437184)
        XCTAssertEqual(model.capabilities?.outputCompression, true)
        let editing = try JSONDecoder().decode(NativeImageEditingCapabilities.self, from: Data(#"{"enabled":true,"defaultModel":"sunburst","models":[],"limits":{"maxInputImages":99}}"#.utf8))
        XCTAssertEqual(editing.defaultModel, "sunburst")
        XCTAssertEqual(editing.selectionLimit, 4)
    }

    func testEveryNativeImageModelOmitsToolsEvenWhenEditingIsEnabled() {
        for id in ["google/gemini-3.1-flash-lite-image", "google/gemini-3.1-flash-image", "google/gemini-3-pro-image"] {
            let model = Model(id: id, name: id, provider: "google", supportsTools: false, supportsConversationalImageEditing: true)
            XCTAssertEqual(NativeImageToolPolicy.functions(["generate_image", "edit_image", "layerize_image", "weather"], model: model,
                                                         editingEnabled: true, discoveryFailed: false), [])
        }
    }

    func testLayerOnlyChatGuidanceDoesNotRequireThePaintedEditTool() {
        for bound in [false, true] {
            let layers = NativeImageToolPolicy.guidance(for: ["layerize_image"], assistantBound: bound)
            XCTAssertTrue(layers.contains("layers"))
            XCTAssertTrue(layers.contains("approve"))
            XCTAssertFalse(layers.contains("edit_image"))
            let both = NativeImageToolPolicy.guidance(for: ["edit_image", "layerize_image"], assistantBound: bound)
            XCTAssertTrue(both.contains("approval"))
            XCTAssertFalse(NativeImageToolPolicy.guidance(for: ["edit_image"], assistantBound: bound).contains("layers"))
        }
    }

    func testImageToolPolicyRespectsAssistantOwnershipAndFailsClosedWithoutLosingOtherTools() {
        let model = Model(id: "chat", name: "Chat", provider: "test", supportsTools: true)
        let tools = ["generate_image", "edit_image", "layerize_image", "weather", "edit_image", "layerize_image"]
        XCTAssertEqual(NativeImageToolPolicy.functions(tools, model: model, editingEnabled: true, discoveryFailed: false),
                       ["generate_image", "edit_image", "layerize_image", "weather"])
        for failed in [false, true] {
            XCTAssertEqual(NativeImageToolPolicy.functions(tools, model: model, editingEnabled: !failed, discoveryFailed: failed,
                                                         assistantBound: true), [])
        }
        XCTAssertEqual(NativeImageToolPolicy.functions(tools, model: model, editingEnabled: true, discoveryFailed: true),
                       ["generate_image", "weather"])
        XCTAssertEqual(NativeImageToolPolicy.functions(tools, model: nil, editingEnabled: true, discoveryFailed: false),
                       ["generate_image", "weather"])
    }

    func testSavedImageIdentitySurvivesCodableAndRunRecoveryMappings() throws {
        let json = #"{"type":"image","mediaId":"saved-id","url":"https://storage.invalid/temporary","urlExpiresAt":"2026-09-09T00:00:00Z","mimeType":"image/webp","fileName":"edited.webp","fileSize":1234}"#
        let message = try JSONDecoder().decode(MessageContentItem.self, from: Data(json.utf8))
        let run = try JSONDecoder().decode(RunContentItem.self, from: Data(json.utf8))
        XCTAssertEqual(MessageContentItem(runContentItem: run), message)
        XCTAssertEqual(try JSONDecoder().decode(MessageContentItem.self, from: JSONEncoder().encode(message)), message)
        let reference = try XCTUnwrap(SavedImageReference(message))
        let submitted = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(reference.runContent)) as? [String: String])
        XCTAssertEqual(submitted, ["type": "image", "mediaId": "saved-id"])
        XCTAssertNil(SavedImageReference(MessageContentItem(type: "image", text: nil, url: "https://legacy.invalid/image")))
    }

    func testImageResultsRequireCompletionAndPreserveUniqueOutputOrder() throws {
        var item = MessageContentItem(type: "tool_invocation", text: nil, url: nil, toolInvocationId: "call", functionName: "generate_image", status: "executing")
        item.displayResult = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"value":{"images":[{"mediaId":"a","mimeType":"image/png"},{"mediaId":"a"},{"mediaId":"b","fileSize":"bad"},{"url":"https://legacy.invalid/image"},null]}}"#.utf8))
        XCTAssertNil(ImageResultProjection.heading(item))
        item.status = "completed"
        XCTAssertEqual(ImageResultProjection.heading(item), "Generated images")
        XCTAssertEqual(ImageResultProjection.images(item).map(\.mediaId), ["a", "b"])
        item.functionName = "edit_image"
        XCTAssertEqual(ImageResultProjection.heading(item), "Edited images")
        item.functionName = "unrelated_tool"
        XCTAssertNil(ImageResultProjection.heading(item))
        item.functionName = "generate_image"
        item.status = "failed"
        XCTAssertTrue(ImageResultProjection.images(item).isEmpty)
    }

    func testMalformedImageResultsAndOlderDiscoveryRemainSafe() throws {
        for json in ["null", "[]", "{\"images\":null}", "{\"images\":[null,{},1,{\"mediaId\":\"x\",\"type\":\"audio\"}]}"] {
            let result = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
            let item = MessageContentItem(type: "tool_invocation", text: nil, url: nil, functionName: "edit_image", status: "completed", displayResult: result)
            XCTAssertNil(ImageResultProjection.heading(item))
        }
        let old = try JSONDecoder().decode(Model.self, from: Data(#"{"id":"chat","provider":"test"}"#.utf8))
        XCTAssertNil(old.supportsTools)
        XCTAssertNil(old.supportsConversationalImageEditing)
        let caps = try JSONDecoder().decode(NativeImageEditingCapabilities.self, from: Data(#"{"enabled":true,"limits":{"maxInputImages":2},"future":true}"#.utf8))
        XCTAssertEqual(caps.selectionLimit, 2)
    }

    func testImageProjectionStableIdentityAcrossSignedUrlRotation() throws {
        var item = MessageContentItem(type: "tool_invocation", text: nil, url: nil, toolInvocationId: "call", functionName: "edit_image", status: "completed")
        item.displayResult = .object(["images": .array([.object(["mediaId": .string("saved"), "url": .string("https://old.invalid")])])])
        let identity = ImageResultProjection.images(item).first?.id
        item.contentItemId = "persisted-content"
        item.text = "Done"
        item.displayResult = .object(["images": .array([.object(["mediaId": .string("saved"), "url": .string("https://new.invalid")])])])
        XCTAssertEqual(ImageResultProjection.images(item).first?.id, identity)
        XCTAssertEqual(ImageResultProjection.heading(item), "Edited image")
    }

    func testUncertainDecisionRequiresMatchedResolvedToolIdentities() {
        for status in ["approved", "executing", "completed", "failed", "rejected", "denied", "cancelled"] {
            var state = RunApprovalDecisionState()
            state.begin("a", runId: "run", tools: [RunApprovalToolIdentity(toolInvocationId: "tool", contentItemId: "content")])
            XCTAssertEqual(state.reconcileResolvedTools([toolItem(status)], runId: "different-run"), [])
            var conflicting = toolItem(status)
            conflicting.toolInvocationId = "other"
            XCTAssertEqual(state.reconcileResolvedTools([conflicting], runId: "run"), [])
            conflicting = toolItem(status)
            conflicting.pendingApproval = toolApproval("b")
            XCTAssertEqual(state.reconcileResolvedTools([conflicting], runId: "run"), [])
            XCTAssertEqual(state.uncertainApprovalIds(for: "run"), ["a"])
            XCTAssertEqual(state.reconcileResolvedTools([toolItem(status)], runId: "run"), ["a"])
            XCTAssertTrue(state.uncertainApprovalIds(for: "run").isEmpty)
            XCTAssertNil(state.recover(toolApproval("a"), runId: "run"))
            XCTAssertEqual(state.recover(toolApproval("b"), runId: "run")?.approvalRequestId, "b")
            XCTAssertTrue(state.receipts(for: "run").isEmpty, "Tool evidence must not fabricate a decision receipt")
        }
    }

    func testUncertainDecisionRequiresAllSubmittedToolsAndPreservesOtherRequests() {
        var state = RunApprovalDecisionState()
        let first = RunApprovalToolIdentity(toolInvocationId: "first", contentItemId: "content-first")
        let second = RunApprovalToolIdentity(toolInvocationId: "second", contentItemId: "content-second")
        state.begin("a", runId: "run", tools: [first, second], expectedToolCount: 2)
        state.begin("b", runId: "run", tools: [RunApprovalToolIdentity(toolInvocationId: "later", contentItemId: "content-later")])
        XCTAssertTrue(state.reconcileResolvedTools([cameraMessageTool("first", status: "executing")], runId: "run").isEmpty)
        XCTAssertEqual(state.uncertainApprovalIds(for: "run"), ["a", "b"])
        XCTAssertEqual(state.reconcileResolvedTools([cameraMessageTool("first", status: "completed"),
            cameraMessageTool("second", status: "approved")], runId: "run"), ["a"])
        XCTAssertEqual(state.uncertainApprovalIds(for: "run"), ["b"])
        XCTAssertNil(state.actionable(toolApproval("b"), runId: "run"))
        XCTAssertTrue(state.reconcileResolvedTools([cameraMessageTool("first", status: "completed")], runId: "run").isEmpty)
    }

    func testUncertainDecisionCannotResolveWithMissingOrUnadvancedIdentities() {
        let identity = RunApprovalToolIdentity(toolInvocationId: "tool", contentItemId: "content")
        for tools in [[], [identity]] {
            var state = RunApprovalDecisionState()
            state.begin("a", runId: "run", tools: tools, expectedToolCount: 2)
            XCTAssertTrue(state.reconcileResolvedTools([toolItem("executing")], runId: "run").isEmpty)
            XCTAssertEqual(state.uncertainApprovalIds(for: "run"), ["a"])
        }
        var state = RunApprovalDecisionState()
        state.begin("a", runId: "run", tools: [identity])
        for status in ["started", "requires_approval", "unknown"] {
            XCTAssertTrue(state.reconcileResolvedTools([toolItem(status)], runId: "run").isEmpty)
        }
        XCTAssertEqual(state.recover(toolApproval("a"), runId: "run")?.approvalRequestId, "a")
        XCTAssertTrue(state.uncertainApprovalIds(for: "run").isEmpty)
    }

    func testTruthfulLabels() {
        let labels = ["started": "Started", "requires_approval": "Needs approval", "approved": "Approved", "executing": "Running",
                      "completed": "Completed", "failed": "Failed", "rejected": "Rejected", "denied": "Denied", "cancelled": "Cancelled"]
        for (status, label) in labels { XCTAssertEqual(toolItem(status).toolStatusLabel, label) }
        XCTAssertEqual(toolItem("future_status").toolStatusLabel, "Unknown")
    }

    func testMonotonicProgressPreservesArgumentsAndOrdering() {
        let arguments = JSONValue.object(["value": .object(["safe": .bool(true)])])
        var original = toolItem("requires_approval")
        original.displayArguments = arguments
        original.pendingApproval = toolApproval("a")
        var message = ChatMessage(message: "", isUser: false, content: [textItem("before"), original, textItem("after")])
        for status in ["approved", "executing", "approved", "requires_approval", "completed", "executing", "failed"] {
            message.upsertContentItem(toolItem(status))
        }
        XCTAssertEqual(message.content.map(\.contentItemId), ["before", "content", "after"])
        XCTAssertEqual(message.content[1].status, "completed")
        XCTAssertEqual(message.content[1].displayArguments, arguments)
        XCTAssertNil(message.content[1].pendingApproval)
    }

    func testCancellationSettlesUnclaimedToolsWithoutRevivingApproval() {
        for status in ["started", "requires_approval", "approved"] {
            var original = toolItem(status)
            original.pendingApproval = toolApproval("a")
            original.displayArguments = .string("arguments")
            var message = ChatMessage(message: "", isUser: false, content: [textItem("before"), original, textItem("after")])
            message.upsertContentItem(toolItem("cancelled"))
            XCTAssertEqual(message.content.map(\.contentItemId), ["before", "content", "after"])
            XCTAssertEqual(message.content[1].status, "cancelled")
            XCTAssertEqual(message.content[1].displayArguments, original.displayArguments)
            XCTAssertNil(message.content[1].pendingApproval)
            XCTAssertTrue(message.content[1].hasTerminalToolStatus)
            for stale in ["started", "requires_approval", "approved", "executing", "completed", "failed"] {
                message.upsertContentItem(toolItem(stale))
                XCTAssertEqual(message.content[1].status, "cancelled")
                XCTAssertNil(message.content[1].pendingApproval)
            }
        }
    }

    func testCancellationCannotReplaceExecutionOrTerminalOutcome() {
        for status in ["executing", "running", "completed", "failed", "rejected", "denied"] {
            let original = toolItem(status)
            XCTAssertEqual(ChatMessage.mergedToolInvocation(existing: original, incoming: toolItem("cancelled")), original)
        }
    }

    func testStartedPrecedesApprovalAndExecution() {
        for terminal in ["completed", "failed"] {
            let chain = ["started", "requires_approval", "approved", "executing", terminal]
            var message = ChatMessage(message: "", isUser: false, content: [toolItem("started")])
            for (index, status) in chain.enumerated() {
                message.upsertContentItem(toolItem(status))
                XCTAssertEqual(message.toolInvocationItems.first?.status, status, "Full chain must allow \(status)")
                for earlier in chain.prefix(index) {
                    message.upsertContentItem(toolItem(earlier))
                    XCTAssertEqual(message.toolInvocationItems.first?.status, status, "Late \(earlier) must not replace \(status)")
                }
            }
        }
    }

    func testAllTerminalConflictsAreIgnoredAndSameStatusEnriches() {
        for terminal in ["completed", "failed", "rejected", "denied", "cancelled"] {
            let existing = toolItem(terminal)
            for conflict in ["requires_approval", "approved", "executing", "completed", "failed", "rejected", "denied", "cancelled"] where conflict != terminal {
                var incoming = toolItem(conflict)
                incoming.displayResult = .string("conflicting result")
                XCTAssertEqual(ChatMessage.mergedToolInvocation(existing: existing, incoming: incoming), existing)
            }
            var enriched = existing
            enriched.displayResult = .string("result")
            let merged = ChatMessage.mergedToolInvocation(existing: existing, incoming: enriched)
            XCTAssertEqual(merged.displayResult, .string("result"))
            XCTAssertEqual(ChatMessage.mergedToolInvocation(existing: merged, incoming: existing).displayResult, .string("result"))
        }
    }

    func testLateRejectionCannotOverwriteAcceptedExecution() {
        for status in ["approved", "executing", "running"] {
            let original = toolItem(status)
            for rejection in ["rejected", "denied"] {
                XCTAssertEqual(ChatMessage.mergedToolInvocation(existing: original, incoming: toolItem(rejection)), original)
            }
        }
        for rejection in ["rejected", "denied"] {
            XCTAssertEqual(ChatMessage.mergedToolInvocation(existing: toolItem("requires_approval"), incoming: toolItem(rejection)).status, rejection)
        }
    }

    func testIdentityFallbackDoesNotMergeConflictingInvocationIds() {
        var fallback = toolItem("approved")
        fallback.toolInvocationId = nil
        XCTAssertTrue(ChatMessage.isSameToolInvocation(toolItem("requires_approval"), fallback))
        fallback.toolInvocationId = "other"
        XCTAssertFalse(ChatMessage.isSameToolInvocation(toolItem("requires_approval"), fallback))
    }

    func testCrossMessageProgressKeepsOriginalRowAndRealtimeIsolation() {
        var messages = [ChatMessage(id: "original", message: "", isUser: false, content: [textItem("before"), toolItem("requires_approval")]),
                        ChatMessage(id: "continuation", message: "", isUser: false, content: [toolItem("approved"), textItem("after")]),
                        ChatMessage(id: "voice", message: "", isUser: false, content: [toolItem("requires_approval")], isRealtime: true)]
        XCTAssertTrue(ChatMessage.reconcileToolInvocation(toolItem("executing"), in: &messages, isRealtime: false))
        XCTAssertEqual(messages.map(\.id), ["original", "continuation", "voice"])
        XCTAssertEqual(messages[0].content.map(\.contentItemId), ["before", "content"])
        XCTAssertEqual(messages[0].toolInvocationItems.first?.status, "executing")
        XCTAssertEqual(messages[1].content, [textItem("after")])
        XCTAssertEqual(messages[2].toolInvocationItems.first?.status, "requires_approval")
    }

    func testCompletedSnapshotCannotRegressOrDropToolPayloads() {
        var original = toolItem("completed")
        original.displayResult = .string("result")
        let merged = ChatMessage.mergeCompletedContent(existingContent: [textItem("before"), original, textItem("after")],
                                                       nextContent: [textItem("before"), toolItem("approved"), textItem("after")])
        XCTAssertEqual(merged.count, 3)
        XCTAssertEqual(merged[1], original)
        let runContent = RunsService.mergeContent(existing: [RunContentItem(type: "tool_invocation", contentItemId: "content", toolInvocationId: "tool", status: "executing", displayArguments: .string("args"))],
                                                 incoming: [RunContentItem(type: "tool_invocation", contentItemId: "content", toolInvocationId: "tool", status: "approved")])
        XCTAssertEqual(runContent.first?.status, "executing")
        XCTAssertEqual(runContent.first?.displayArguments, .string("args"))
    }

    func testUncertainAndAcknowledgedApprovalPolicy() {
        var state = RunApprovalDecisionState()
        state.begin("a", runId: "run")
        XCTAssertNil(state.actionable(toolApproval("a"), runId: "run"))
        XCTAssertEqual(state.recover(toolApproval("a"), runId: "run")?.approvalRequestId, "a")
        state.acknowledge("a", runId: "run")
        XCTAssertNil(state.recover(toolApproval("a"), runId: "run"))
        XCTAssertEqual(state.recover(toolApproval("b"), runId: "run")?.approvalRequestId, "b")
        XCTAssertEqual(state.recover(toolApproval("a"), runId: "other-run")?.approvalRequestId, "a")
    }

    func testNonToolCompletionKeepsExistingReplacementSemantics() {
        let old = [MessageContentItem(type: "reasoning_text", text: "reason", url: nil), textItem("partial")]
        XCTAssertEqual(ChatMessage.mergeCompletedContent(existingContent: old, nextContent: [textItem("final")]), [old[0], textItem("final")])
        XCTAssertEqual(ChatMessage.mergeCompletedContent(existingContent: old, nextContent: []), old)
    }

    func testAcknowledgmentProjectionPreservesProgressPayloadsAndScopes() {
        var state = RunApprovalDecisionState()
        state.acknowledge("a", runId: "run", tools: [RunApprovalToolIdentity(toolInvocationId: "tool", contentItemId: "content")])
        for status in ["started", "requires_approval", "approved", "executing", "completed", "failed", "rejected", "denied", "cancelled"] {
            var tool = toolItem(status)
            tool.displayArguments = .string("args")
            tool.displayResult = .string("result")
            let message = ChatMessage(message: "", isUser: false, content: [textItem("before"), tool, textItem("after")], runId: "run")
            let projected = state.applyingAcknowledgments(to: [message])[0]
            XCTAssertEqual(projected.content.map(\.contentItemId), message.content.map(\.contentItemId))
            XCTAssertEqual(projected.toolInvocationItems[0].status, ["started", "requires_approval"].contains(status) ? "approved" : status)
            XCTAssertEqual(projected.toolInvocationItems[0].displayArguments, tool.displayArguments)
            XCTAssertEqual(projected.toolInvocationItems[0].displayResult, tool.displayResult)
        }
        var later = toolItem("requires_approval")
        later.pendingApproval = toolApproval("b")
        let isolated = [ChatMessage(message: "", isUser: false, content: [later], runId: "run"),
                        ChatMessage(message: "", isUser: false, content: [toolItem("requires_approval")], runId: "other-run"),
                        ChatMessage(message: "", isUser: false, content: [toolItem("requires_approval")], isRealtime: true)]
        XCTAssertEqual(state.applyingAcknowledgments(to: isolated), isolated)
    }

    func testFullToolApprovalIsNotPresentedForAcknowledgedOrTerminalStatus() {
        for status in ["requires_approval", "approved", "executing", "completed", "failed", "rejected", "denied", "cancelled"] {
            var item = toolItem(status)
            item.pendingApproval = populatedToolApproval("a")
            XCTAssertEqual(item.hasPendingToolApproval, status == "requires_approval")
        }
    }

    func testOnlyEmptySettledRunRowsAreExcludedFromLayout() {
        let empty = ChatMessage(message: "", isUser: false, runId: "run")
        XCTAssertTrue(empty.isEmptySettledRunRow)
        var retained: [ChatMessage] = [
            ChatMessage(message: "", isUser: true, runId: "run"),
            ChatMessage(message: "", isUser: false),
            ChatMessage(message: "", isUser: false, runId: "run", isRealtime: true)
        ]
        var pending = empty
        pending.isPending = true
        retained.append(pending)
        var approval = empty
        approval.pendingApproval = toolApproval("b")
        retained.append(approval)
        var cancelled = empty
        cancelled.isRunCancelled = true
        retained.append(cancelled)
        var incomplete = empty
        incomplete.isIncomplete = true
        retained.append(incomplete)
        var reasoning = empty
        reasoning.streamingReasoningText = "Still reasoning"
        retained.append(reasoning)
        for item in [textItem("response"), toolItem("approved"), toolItem("executing"), toolItem("completed"),
                     MessageContentItem(type: "image", text: nil, url: "https://example.com/image.png")] {
            var content = empty
            content.content = [item]
            retained.append(content)
        }
        XCTAssertTrue(retained.allSatisfy { !$0.isEmptySettledRunRow })
        let first = ChatMessage(id: "first", message: "", isUser: false, content: [toolItem("approved")], runId: "run")
        let second = ChatMessage(id: "second", message: "", isUser: false, content: [toolItem("executing")], runId: "run")
        XCTAssertEqual([first, empty, second].filter { !$0.isEmptySettledRunRow }.map(\.id), ["first", "second"])
    }
}

@MainActor
final class ToolStatusViewModelTests: ConfiguredServerTestCase {
    private let modelChoices = ["old", "new"].map { Model(id: $0, name: $0, provider: "fixture") }

    func testChatModelSelectionPersistsOnlyForWritableUnboundChats() async throws {
        let draft = ChatViewModel(runsService: ToolStatusRunStub(), id: nil, chatModels: modelChoices)
        draft.setDraftModelIfNeeded("old")
        let changedDraft = await draft.chooseChatModel("new")
        XCTAssertTrue(changedDraft)
        draft.setDraftModelIfNeeded("old")
        XCTAssertEqual(draft.selectedModel, "new")
        let unknown = await draft.chooseChatModel("not-in-discovery")
        XCTAssertFalse(unknown)

        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [ChatModelUpdateTransport.self]
        let api = GaiaClient(endpoint: URL(string: "https://model.test/api/v1")!,
                             session: URLSession(configuration: session)) { _ in "fixture" }
        let chat = ChatViewModel(runsService: ToolStatusRunStub(), id: "chat", conversations: api.conversations, chatModels: modelChoices)
        func observe(_ id: String, version: Int, assistant: String? = nil) {
            chat.observeConversationModel(.init(.init(id: "chat", title: "Chat", model: id, summaryVersion: version, assistantId: assistant)))
        }
        XCTAssertFalse(chat.canChangeChatModel)
        observe("old", version: 1)
        ChatModelUpdateTransport.beforeSuccessfulReply = { observe("old", version: 2) }
        defer { ChatModelUpdateTransport.beforeSuccessfulReply = nil }
        let saved = await chat.chooseChatModel("new")
        XCTAssertTrue(saved)
        observe("old", version: 2)
        XCTAssertEqual(chat.selectedModel, "new", "Replaying a summary observed during the write must not revert the selection.")
        observe("new", version: 3)
        observe("old", version: 1)
        XCTAssertEqual(chat.selectedModel, "new")
        observe("old", version: 3, assistant: "bound")
        XCTAssertEqual(chat.selectedModel, "old")
        XCTAssertFalse(chat.canChangeChatModel)
        let changedBound = await chat.chooseChatModel("new")
        XCTAssertFalse(changedBound)
    }

    func testDelayedModelSwitchSummariesDoNotOverrideAstraOrLaterDeviceChanges() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RunDiscoveryURLProtocol.self]
        RunDiscoveryURLProtocol.handler = { request in
            if request.httpMethod == "PATCH" { return (200, Data("{}".utf8)) }
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/conversations/chat")
            return (200, Data(#"{"id":"chat","title":"Chat","model":"claude","summaryVersion":3}"#.utf8))
        }
        defer { RunDiscoveryURLProtocol.handler = nil }
        let api = GaiaClient(endpoint: URL(string: "https://model.test/api/v1")!,
                             session: URLSession(configuration: config)) { _ in "fixture" }
        let models = ["astra", "gemini", "claude"].map { Model(id: $0, name: $0, provider: "fixture") }
        let chat = ChatViewModel(runsService: ToolStatusRunStub(), id: "chat", conversations: api.conversations, chatModels: models)
        func observe(_ model: String, version: Int) {
            chat.observeConversationModel(.init(.init(id: "chat", title: "Chat", model: model, summaryVersion: version)))
        }
        observe("astra", version: 1)
        for model in ["gemini", "claude", "astra"] {
            let changed = await chat.chooseChatModel(model)
            XCTAssertTrue(changed)
            XCTAssertEqual(chat.selectedModel, model)
        }
        observe("gemini", version: 2)
        XCTAssertEqual(chat.selectedModel, "astra")
        observe("claude", version: 3)
        XCTAssertEqual(chat.selectedModel, "astra")
        observe("gemini", version: 5)
        observe("astra", version: 4)
        XCTAssertEqual(chat.selectedModel, "gemini")
    }

    func testPhotoEncodingFailureKeepsTheDraftAndDoesNotRecordActivity() {
        let model = ChatViewModel(runsService: ToolStatusRunStub(), id: "chat")
        model.selectedImages = [UIImage()]
        var draft = "Describe this photo"
        model.sendMessage(draftText: draft, instructions: nil, settings: SettingsManager(),
                          onConsumeDraft: { draft = "" },
                          onLocalUserActivity: { _ in XCTFail("No message was submitted") })
        XCTAssertEqual(draft, "Describe this photo")
        XCTAssertEqual(model.selectedImages.count, 1)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.messages.isEmpty)
    }

    func testRejectedVideoOnlySendKeepsDraftAndDoesNotRecordActivity() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MediaDraftConversationTransport.self]
        let api = GaiaClient(endpoint: URL(string: "https://video.test/api/v1")!,
                             session: URLSession(configuration: configuration)) { _ in "fixture" }
        let videoModel = Model(id: "video", name: "Video", provider: "fixture", inputModalities: ["video"])
        let stub = ToolStatusRunStub()
        let model = ChatViewModel(runsService: stub, id: nil, conversations: api.conversations, chatModels: [videoModel])
        model.setDraftModelIfNeeded("video")
        let clip = ChatMediaAttachment(name: "sample.mp4", data: Data([0, 1]), kind: .video, mimeType: "video/mp4")
        model.mediaAttachments = [clip]
        model.sendMessage(draftText: "", instructions: nil, settings: SettingsManager(),
                          onConsumeDraft: { XCTFail("Rejected video draft was cleared") },
                          onLocalUserActivity: { _ in XCTFail("Rejected video was recorded as a sent message") })
        let settled = expectation(description: "run submission settled")
        let observation = model.$isStartingRun.first(where: { !$0 }).sink { _ in settled.fulfill() }
        await fulfillment(of: [settled], timeout: 5)
        observation.cancel()
        XCTAssertEqual(stub.newRuns, 1)
        XCTAssertEqual(model.mediaAttachments.map(\.id), [clip.id])
        XCTAssertTrue(model.canChangeChatModel)
        XCTAssertTrue(model.messages.isEmpty)
    }

    func testAudioAndVideoDraftSurvivesModelChangesAndRejectedSubmission() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MediaDraftConversationTransport.self]
        let api = GaiaClient(endpoint: URL(string: "https://media.test/api/v1")!,
                             session: URLSession(configuration: config)) { _ in "fixture" }
        let catalog = [Model(id: "unknown", name: "Unknown", provider: "fixture"),
                       Model(id: "audio", name: "Audio", provider: "fixture", inputModalities: ["audio"]),
                       Model(id: "both", name: "Both", provider: "fixture", inputModalities: ["video", "audio"])]
        let stub = ToolStatusRunStub()
        let model = ChatViewModel(runsService: stub, id: nil, conversations: api.conversations, chatModels: catalog)
        model.mediaAttachments = [
            ChatMediaAttachment(name: "sample.m4a", data: Data([1]), kind: .audio, mimeType: "audio/mp4"),
            ChatMediaAttachment(name: "sample.mp4", data: Data([2]), kind: .video, mimeType: "video/mp4"),
        ]
        let ids = model.mediaAttachments.map(\.id)
        for id in ["unknown", "audio"] {
            let chosen = await model.chooseChatModel(id)
            XCTAssertTrue(chosen)
            XCTAssertNotNil(model.mediaIssue)
            model.sendMessage(draftText: "Draft", instructions: nil, settings: SettingsManager(),
                              onConsumeDraft: { XCTFail("Incompatible draft consumed") })
            XCTAssertEqual(stub.newRuns, 0)
            XCTAssertEqual(model.mediaAttachments.map(\.id), ids)
        }
        let chosen = await model.chooseChatModel("both")
        XCTAssertTrue(chosen)
        XCTAssertNil(model.mediaIssue)
        model.sendMessage(draftText: "Draft", instructions: nil, settings: SettingsManager(),
                          onConsumeDraft: { XCTFail("Rejected draft consumed") })
        let settled = expectation(description: "rejected media submission settled")
        let observation = model.$isStartingRun.first(where: { !$0 }).sink { _ in settled.fulfill() }
        await fulfillment(of: [settled], timeout: 5)
        observation.cancel()
        XCTAssertEqual(stub.newRuns, 1)
        XCTAssertEqual(stub.lastContent.map(\.type), ["audio", "video"])
        XCTAssertEqual(stub.lastContent.compactMap(\.url), ["data:audio/mp4;base64,AQ==", "data:video/mp4;base64,Ag=="])
        XCTAssertEqual(model.mediaAttachments.map(\.id), ids)
    }

    func testSixClipsSurviveModelLimitChangesAndReachRunInOrder() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MediaDraftConversationTransport.self]
        let api = GaiaClient(endpoint: URL(string: "https://media.test/api/v1")!,
                             session: URLSession(configuration: configuration)) { _ in "fixture" }
        let models = [
            Model(id: "both", name: "Large", provider: "fixture", inputModalities: ["video", "audio"],
                  inputLimits: ModelInputLimits(maxAttachments: 8, maxVideos: 6, maxAudioFiles: 1)),
            Model(id: "small", name: "Small", provider: "fixture", inputModalities: ["video", "audio"],
                  inputLimits: ModelInputLimits(maxAttachments: 8, maxVideos: 4)),
            Model(id: "old", name: "Old", provider: "fixture", inputModalities: ["video", "audio"]),
        ]
        let stub = ToolStatusRunStub()
        let chat = ChatViewModel(runsService: stub, id: nil, conversations: api.conversations, chatModels: models)
        let clips = (0..<6).map { index in
            ChatMediaAttachment(name: "\(index).mp4", data: Data([UInt8(index)]), kind: .video, mimeType: "video/mp4")
        }
        chat.mediaAttachments = clips

        for id in ["small", "old"] {
            let selected = await chat.chooseChatModel(id)
            XCTAssertTrue(selected)
            XCTAssertNotNil(chat.mediaIssue)
            chat.sendMessage(draftText: "Draft", instructions: nil, settings: SettingsManager())
            XCTAssertEqual(stub.newRuns, 0)
            XCTAssertEqual(chat.mediaAttachments.map(\.id), clips.map(\.id))
        }

        let selected = await chat.chooseChatModel("both")
        XCTAssertTrue(selected)
        XCTAssertNil(chat.mediaIssue)
        XCTAssertEqual(chat.photoPickerLimit, 2)
        XCTAssertFalse(chat.canAttach(.video))
        XCTAssertTrue(chat.canAttach(.audio))
        XCTAssertTrue(chat.canAttach())
        chat.sendMessage(draftText: "Draft", instructions: nil, settings: SettingsManager())
        let settled = expectation(description: "submitted six clips")
        let observation = chat.$isStartingRun.first(where: { !$0 }).sink { _ in settled.fulfill() }
        await fulfillment(of: [settled], timeout: 5)
        observation.cancel()
        XCTAssertEqual(stub.newRuns, 1)
        XCTAssertEqual(stub.lastContent, clips.compactMap(\.runContent))
    }

    func testAstraModelRoundTripPreservesDraftAndSendsFullAndRangeReviews() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChatModelUpdateTransport.self]
        let api = GaiaClient(endpoint: URL(string: "https://model.test/api/v1")!,
                             session: URLSession(configuration: config)) { _ in "fixture" }
        let catalog = [
            Model(id: "astra", name: "Astra", provider: "fixture", inputModalities: ["audio", "video"],
                  inputLimits: .init(maxVideoUploadBytes: 12, maxAudioUploadBytes: 12, uploadPartBytes: 3, audioSegmentSeconds: 30),
                  videoUnderstanding: .init(allowedExecutionModes: [.client, .server], defaultExecutionMode: .client,
                                            reviewModes: [.auto, .full, .range])),
            Model(id: "claude", name: "Claude", provider: "fixture", inputModalities: ["text"]),
            Model(id: "gemini", name: "Gemini", provider: "fixture", inputModalities: ["text", "image"])
        ]
        let service = ToolStatusRunStub()
        let chat = ChatViewModel(runsService: service, id: "chat", conversations: api.conversations, chatModels: catalog,
                                 uploadMedia: { file, _, _ in file.name })
        chat.observeConversationModel(.init(.init(id: "chat", title: "Media", model: "astra")))
        for (index, execution) in [VideoExecutionMode.client, .server].enumerated() {
            let clips = [
                ChatMediaAttachment(name: "audio.m4a", data: Data([1]), kind: .audio, mimeType: "audio/mp4"),
                ChatMediaAttachment(name: "video.mp4", data: Data([2]), kind: .video, mimeType: "video/mp4")
            ]
            chat.mediaAttachments = clips
            chat.chooseVideoExecution(execution)
            chat.videoReviewDraft = .init(mode: index == 0 ? .full : .range, start: "1", end: "2.5")
            chat.audioReviewDraft = .init(mode: index == 0 ? .auto : .range, start: "3", end: "4")
            for model in ["claude", "gemini"] {
                let changed = await chat.chooseChatModel(model)
                XCTAssertTrue(changed)
                chat.observeConversationModel(.init(.init(id: "chat", title: "Media", model: model)))
                XCTAssertNotNil(chat.incompatibleMediaIssue)
                XCTAssertFalse(chat.canAttach(.audio))
                XCTAssertFalse(chat.canAttach(.video))
                chat.sendMessage(draftText: "Draft", instructions: nil, settings: SettingsManager(),
                                 onConsumeDraft: { XCTFail("Unsupported model consumed draft") })
                XCTAssertEqual(service.newRuns, index)
                XCTAssertEqual(chat.mediaAttachments.map(\.id), clips.map(\.id))
            }
            let restored = await chat.chooseChatModel("astra")
            XCTAssertTrue(restored)
            chat.observeConversationModel(.init(.init(id: "chat", title: "Media", model: "astra")))
            XCTAssertNil(chat.mediaIssue)
            var consumed = false
            service.onSend = { handlers in
                XCTAssertFalse(consumed)
                XCTAssertEqual(chat.mediaAttachments.map(\.id), clips.map(\.id))
                let runID = "run-\(index)"
                await handlers.onRunCreated?(.init(runId: runID, conversationId: "chat", triggerMessageId: "sent-\(index)", status: .running))
                XCTAssertTrue(consumed)
                XCTAssertTrue(chat.mediaAttachments.isEmpty)
                let sent = try XCTUnwrap(chat.messages.last(where: \.isUser))
                XCTAssertEqual(sent.content.compactMap(\.mediaId), ["audio.m4a", "video.mp4"])
                XCTAssertEqual(sent.backendMessageId, "sent-\(index)")
                return toolStreamResponse(content: [RunContentItem(type: "text", text: "Done")], messageId: "reply-\(index)",
                                          runID: runID, conversationID: "chat")
            }
            chat.sendMessage(draftText: "Draft", instructions: nil, settings: SettingsManager(), onConsumeDraft: { consumed = true })
            try await waitFor { !chat.isStartingRun && chat.activeRunId == nil }
            service.onSend = nil
            XCTAssertEqual(service.newRuns, index + 1)
            XCTAssertTrue(consumed)
            XCTAssertEqual(chat.messages.last?.message, "Done")
            XCTAssertEqual(service.lastVideoOptions, index == 0 ? .init(execution: .client, review: .full)
                : .init(execution: .server, review: .range, startSeconds: 1, endSeconds: 2.5))
            XCTAssertEqual(service.lastAudioOptions, index == 0 ? nil : .init(startSeconds: 3, endSeconds: 4))
            XCTAssertEqual(chat.videoReviewDraft.mode, .auto)
            XCTAssertEqual(chat.audioReviewDraft.mode, .auto)
        }
    }

    func testCancelSixUploadsKeepsDraftAndRetriesOnlyUnconfirmedFiles() async throws {
        actor Uploads {
            var names: [String] = []
            func record(_ file: PreparedMediaUpload) -> Int {
                names.append(file.name)
                return names.count
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MediaDraftConversationTransport.self]
        let api = GaiaClient(endpoint: URL(string: "https://media.test/api/v1")!,
                             session: URLSession(configuration: config)) { _ in "fixture" }
        let model = Model(id: "both", name: "Astra", provider: "fixture", inputModalities: ["video"],
                          inputLimits: .init(maxAttachments: 6, maxVideoUploadBytes: 12, uploadPartBytes: 2))
        let service = ToolStatusRunStub()
        let uploads = Uploads()
        let started = expectation(description: "second upload started")
        let chat = ChatViewModel(runsService: service, id: nil, conversations: api.conversations, chatModels: [model],
                                 uploadMedia: { file, _, report in
            if await uploads.record(file) == 2 {
                await report(.uploading(completed: 1, total: 2))
                started.fulfill()
                try await Task.sleep(for: .seconds(10))
            }
            return file.name
        })
        chat.setDraftModelIfNeeded("both")
        let clips = try (1...6).map { id in
            let upload = try PreparedMediaUpload(name: "\(id).mp4", mimeType: "video/mp4",
                                                 data: Data(repeating: UInt8(id), count: 4), maximumBytes: 12)
            return ChatMediaAttachment(name: upload.name, data: Data(), kind: .video, mimeType: "video/mp4", pendingUpload: upload)
        }
        chat.mediaAttachments = clips
        chat.sendMessage(draftText: "Draft", instructions: nil, settings: SettingsManager(),
                         onConsumeDraft: { XCTFail("Upload cancellation consumed draft") })
        await fulfillment(of: [started], timeout: 5)
        XCTAssertEqual(chat.mediaUpload?.fraction, 0.5)
        XCTAssertEqual(chat.mediaUpload?.fileCount, 6)
        chat.cancelMediaUpload()
        try await waitFor { !chat.isStartingRun }
        XCTAssertNil(chat.errorMessage)
        XCTAssertNil(chat.currentChatId)
        XCTAssertNil(chat.mediaUpload)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertEqual(chat.pausedUploadID, clips[1].id)
        XCTAssertEqual(chat.mediaAttachments.map(\.id), clips.map(\.id))
        XCTAssertEqual(chat.mediaAttachments.compactMap(\.uploadedMediaID), ["1.mp4"])
        XCTAssertNil(chat.mediaAttachments[0].pendingUpload)
        XCTAssertTrue(chat.mediaAttachments[0].playbackUpload === clips[0].pendingUpload)
        XCTAssertTrue(chat.mediaAttachments[1].playbackUpload === clips[1].pendingUpload)
        XCTAssertFalse(chat.attachmentLimits.needsUpload(chat.mediaAttachments[0]))
        XCTAssertEqual(service.newRuns, 0)

        let consumed = expectation(description: "resumed batch accepted")
        service.onSend = { handlers in
            await handlers.onRunCreated?(.init(runId: "run", conversationId: "chat", triggerMessageId: "sent", status: .running))
            return toolStreamResponse(content: [], messageId: "reply", conversationID: "chat")
        }
        chat.sendMessage(draftText: "Draft", instructions: nil, settings: SettingsManager(), onConsumeDraft: { consumed.fulfill() })
        await fulfillment(of: [consumed], timeout: 5)
        let names = await uploads.names
        XCTAssertEqual(names, ["1.mp4", "2.mp4"] + clips.dropFirst().map(\.name))
        XCTAssertEqual(service.newRuns, 1)
        XCTAssertEqual(service.lastContent.compactMap(\.mediaId), clips.map(\.name))
        XCTAssertNil(chat.pausedUploadID)
        XCTAssertTrue(chat.mediaAttachments.isEmpty)
    }

    func testVideoProcessingFollowsSessionModelHistoryAndNewAttachment() {
        let choices = ModelVideoUnderstanding(allowedExecutionModes: [.client, .server], defaultExecutionMode: .client,
                                              reviewModes: [.auto, .full, .range])
        let models = ["one", "two"].map {
            Model(id: $0, name: $0, provider: "fixture", inputModalities: ["video"], videoUnderstanding: choices)
        } + [Model(id: "legacy", name: "Legacy", provider: "fixture", inputModalities: ["video"])]
        let chat = ChatViewModel(runsService: ToolStatusRunStub(), id: nil, chatModels: models)
        chat.selectedModel = "one"
        XCTAssertNil(chat.videoReview)
        chat.mediaAttachments = [ChatMediaAttachment(name: "a.mp4", data: Data([1]), kind: .video, mimeType: "video/mp4")]
        XCTAssertEqual(chat.videoReview?.options, .init(execution: .client))
        chat.chooseVideoExecution(.server)
        chat.videoReviewDraft = MediaReviewDraft(mode: .range, start: "0,5", end: "60.25")
        XCTAssertEqual(chat.videoReview?.options, .init(execution: .server, review: .range, startSeconds: 0.5, endSeconds: 60.25))
        chat.selectedModel = "two"
        XCTAssertEqual(chat.videoReview?.execution, .client)
        chat.selectedModel = "legacy"
        XCTAssertNil(chat.videoReview)
        chat.selectedModel = "one"
        XCTAssertEqual(chat.videoReview?.execution, .server)
        chat.mediaAttachments.append(ChatMediaAttachment(name: "b.mp4", data: Data([2]), kind: .video, mimeType: "video/mp4"))
        XCTAssertEqual(chat.videoReview?.canChooseReview, false)
        XCTAssertEqual(chat.videoReview?.options, .init(execution: .server))
        chat.mediaAttachments.removeAll()
        chat.messages = [ChatMessage(message: "", isUser: true, content: [
            MessageContentItem(runContentItem: RunContentItem(type: "video", mediaId: "saved"))
        ])]
        XCTAssertEqual(chat.videoReview?.options, .init(execution: .server))
        XCTAssertEqual(chat.videoReview?.canChooseReview, false)

        let preferences = ChatModelPreferences()
        let account = UUID()
        preferences.remember(.server, for: "one", authority: account)
        XCTAssertEqual(preferences.choice(for: "one", authority: account), .server)
        XCTAssertNil(preferences.choice(for: "one", authority: UUID()))
    }

    func testDefaultVideoExecutionIsPinnedForNewClipsAndHistoryOnly() {
        for mode in [VideoExecutionMode.client, .server] {
            let capability = ModelVideoUnderstanding(allowedExecutionModes: [.client, .server],
                                                     defaultExecutionMode: mode, reviewModes: [.auto, .full])
            let model = Model(id: "video", name: "Video", provider: "fixture", inputModalities: ["video"],
                              videoUnderstanding: capability)
            let chat = ChatViewModel(runsService: ToolStatusRunStub(), id: nil, chatModels: [model])
            chat.selectedModel = "video"
            XCTAssertNil(chat.videoReview?.options)
            chat.mediaAttachments = [ChatMediaAttachment(name: "clip.mp4", data: Data([1]), kind: .video, mimeType: "video/mp4")]
            XCTAssertEqual(chat.videoReview?.options, .init(execution: mode))
            chat.videoReviewDraft.mode = .full
            XCTAssertEqual(chat.videoReview?.options, .init(execution: mode, review: .full))
            chat.mediaAttachments.removeAll()
            chat.messages = [ChatMessage(message: "Earlier", isUser: true, content: [
                MessageContentItem(runContentItem: RunContentItem(type: "video", mediaId: "saved"))
            ])]
            XCTAssertEqual(chat.videoReview?.options, .init(execution: mode))
        }
    }

    func testRangeRequiresOrderedFiniteSecondsAndHonorsAdvertisedModes() {
        for bounds in [("", "3"), ("-1", "3"), ("1", "1"), ("4", "3"), ("NaN", "3"), ("0", "86400.1")] {
            XCTAssertNotNil(MediaReviewDraft(mode: .range, start: bounds.0, end: bounds.1).rangeIssue)
        }
        XCTAssertNil(MediaReviewDraft(mode: .range, start: "0", end: "86400").rangeIssue)
        let basic = ModelVideoUnderstanding(allowedExecutionModes: [.client], defaultExecutionMode: .client,
                                            reviewModes: [.auto])
        let video = ChatVideoReview(capabilities: basic, preferredExecution: .server, newVideoCount: 1,
                                    draft: .init(mode: .full))
        XCTAssertFalse(video.canChooseExecution)
        XCTAssertFalse(video.canChooseReview)
        XCTAssertEqual(video.options, .init(execution: .client))
    }

    func testAudioAndVideoUseSeparateTimeBoundsAndSegmentedAudioBudget() {
        let draft = MediaReviewDraft(mode: .range, start: "1", end: "28800.1")
        XCTAssertNil(draft.rangeIssue)
        XCTAssertNotNil(ChatAudioReview(segmentSeconds: 900, duration: nil, draft: draft).issue)
        XCTAssertNil(ChatAudioReview(segmentSeconds: 900, duration: nil,
                                     draft: .init(mode: .range, start: "0", end: "28800")).issue)
        let capabilities = ModelVideoUnderstanding(allowedExecutionModes: [.client], defaultExecutionMode: .client,
                                                   reviewModes: [.auto, .range])
        var video = ChatVideoReview(capabilities: capabilities, preferredExecution: nil, newVideoCount: 1,
                                    draft: draft, duration: 28_800)
        XCTAssertNotNil(video.rangeIssue)
        XCTAssertNil(video.options)
        video.duration = 28_800.1
        XCTAssertNotNil(video.options)

        let limits = ChatAttachmentLimits(catalog: .init(maxAudioDurationSeconds: 60, audioSegmentSeconds: 20))
        let clip = ChatMediaAttachment(name: "a.wav", data: Data([1]), kind: .audio, mimeType: "audio/wav",
                                       durationSeconds: 30)
        XCTAssertNil(limits.clipIssue([clip, clip]))
        XCTAssertNotNil(limits.clipIssue([clip, clip, clip]))
    }

    func testVideoUploadRetriesOnlyUnconfirmedFilesAndKeepsDraftUntilRunReceipt() async throws {
        actor Uploads {
            var calls = 0
            func send() throws -> String {
                calls += 1
                if calls == 2 { throw URLError(.cannotConnectToHost) }
                return "media-\(calls)"
            }
        }
        let uploads = Uploads()
        let service = ToolStatusRunStub()
        let model = Model(
            id: "video", name: "Video", provider: "fixture", inputModalities: ["video"],
            inputLimits: ModelInputLimits(maxAttachments: 6, maxInlineBytes: 1, maxVideoUploadBytes: 12),
            videoUnderstanding: .init(allowedExecutionModes: [.client, .server], defaultExecutionMode: .client,
                                      reviewModes: [.auto, .full])
        )
        let chat = ChatViewModel(runsService: service, id: "chat", chatModels: [model],
                                 uploadVideo: { _ in try await uploads.send() })
        chat.selectedModel = "video"
        chat.mediaAttachments = try [1, 2].map { value in
            let body = try PreparedMediaUpload(name: "\(value).mp4", mimeType: "video/mp4", data: Data([UInt8(value)]), maximumBytes: 12)
            return ChatMediaAttachment(name: "\(value).mp4", data: Data(), kind: .video, mimeType: "video/mp4",
                                       pendingUpload: body)
        }
        chat.chooseVideoExecution(.server)
        XCTAssertNil(chat.mediaIssue)
        XCTAssertNil(chat.mediaAttachments.first?.runContent)

        for step in 1...2 {
            chat.sendMessage(draftText: "Review", instructions: nil, settings: SettingsManager(),
                             onConsumeDraft: { XCTFail("Unconfirmed run consumed the draft") })
            let settled = expectation(description: "Attempt \(step) settled")
            let observation = chat.$isStartingRun.first(where: { !$0 }).sink { _ in settled.fulfill() }
            await fulfillment(of: [settled], timeout: 5)
            observation.cancel()
            XCTAssertEqual(chat.mediaAttachments.count, 2)
            XCTAssertNil(chat.mediaUpload)
            XCTAssertEqual(chat.mediaAttachments[0].uploadedMediaID, "media-1")
            XCTAssertEqual(service.newRuns, step - 1)
        }
        let calls = await uploads.calls
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(service.lastContent.compactMap(\.mediaId), ["media-1", "media-3"])
        XCTAssertTrue(service.lastContent.allSatisfy { $0.type == "video" && $0.url == nil })
        XCTAssertEqual(service.lastVideoOptions, .init(execution: .server))
    }

    func testAudioUploadReviewAndFastModeRespectModelAndSession() async throws {
        let limits = ModelInputLimits(maxInlineBytes: 1, maxAudioDurationSeconds: 7_200, maxAudioUploadBytes: 24,
                                      uploadPartBytes: 8, maxAudioRecordingSeconds: 120, audioSegmentSeconds: 900)
        let models = [
            Model(id: "fast", name: "Fast", provider: "fixture", inputModalities: ["audio"],
                  inputLimits: limits, supportsFastMode: true),
            Model(id: "older", name: "Older", provider: "fixture", inputModalities: ["audio"]),
        ]
        let service = ToolStatusRunStub()
        let chat = ChatViewModel(runsService: service, id: "chat", chatModels: models, uploadMedia: { file, size, report in
            XCTAssertEqual(file.byteCount, 19)
            XCTAssertEqual(size, 8)
            await report(.uploading(completed: 2, total: 3))
            return "owned-recording"
        })
        let clip = ChatMediaAttachment(name: "Recording.m4a", data: Data(repeating: 1, count: 19),
                                       kind: .audio, mimeType: "audio/mp4", durationSeconds: 40)
        chat.selectedModel = "fast"
        XCTAssertFalse(chat.fastMode)
        XCTAssertEqual(chat.attachmentLimits.recordingSeconds, 120)
        chat.fastMode = true
        chat.mediaAttachments = [clip]
        chat.audioReviewDraft = .init(mode: .range, start: "3", end: "45")
        XCTAssertNotNil(chat.mediaIssue)
        chat.audioReviewDraft.end = "39,5"
        XCTAssertNil(chat.mediaIssue)
        chat.selectedModel = "older"
        XCTAssertFalse(chat.fastMode)
        XCTAssertNil(chat.audioReview)
        chat.selectedModel = "fast"
        XCTAssertTrue(chat.fastMode)
        chat.sendMessage(draftText: "Analyze", instructions: nil, settings: SettingsManager())
        let settled = expectation(description: "audio upload and run")
        let observation = chat.$isStartingRun.first(where: { !$0 }).sink { _ in settled.fulfill() }
        await fulfillment(of: [settled], timeout: 5)
        observation.cancel()
        XCTAssertEqual(service.lastContent, [RunContentItem(type: "audio", mediaId: "owned-recording")])
        XCTAssertEqual(service.lastAudioOptions, .init(startSeconds: 3, endSeconds: 39.5))
        XCTAssertEqual(service.lastFastMode, true)
        XCTAssertNil(service.lastVideoOptions)

        chat.mediaAttachments.append(clip)
        XCTAssertNil(chat.audioReview)
        chat.mediaAttachments.removeAll()
        chat.mediaAttachments = [clip]
        XCTAssertNil(chat.audioReview?.options)
        let preferences = ChatModelPreferences()
        let account = UUID()
        preferences.setFast(true, for: "fast", authority: account)
        XCTAssertTrue(preferences.isFast("fast", authority: account))
        XCTAssertFalse(preferences.isFast("fast", authority: UUID()))
    }

    func testHostedVideoLimitBlocksNewFilesAndWarnsOnlyAboutIncludedHistory() {
        let model = Model(id: "m", name: "Model", provider: "p", inputModalities: ["video"],
                          inputLimits: .init(maxVideos: 2, maxVideoUploadBytes: 10, uploadPartBytes: 3),
                          videoUnderstanding: .init(allowedExecutionModes: [.server, .client], defaultExecutionMode: .server,
                                                    reviewModes: [.auto], maxHostedVideoBytes: 4))
        let chat = ChatViewModel(runsService: ToolStatusRunStub(), id: "chat", chatModels: [model])
        chat.selectedModel = "m"
        func clip(_ count: Int) -> ChatMediaAttachment {
            ChatMediaAttachment(name: "a.mp4", data: Data(repeating: 0, count: count), kind: .video, mimeType: "video/mp4")
        }
        chat.mediaAttachments = [clip(4)]
        XCTAssertNil(chat.mediaIssue)
        chat.mediaAttachments = [clip(5)]
        XCTAssertEqual(chat.videoReview?.execution, .server)
        XCTAssertNotNil(chat.mediaIssue)
        XCTAssertNotNil(chat.voiceAttachmentIssue)

        chat.mediaAttachments = []
        chat.messages = [ChatMessage(message: "", isUser: true, content: [clip(5).localContent, clip(4).localContent])]
        XCTAssertNotNil(chat.videoReview?.historyNotice)
        XCTAssertNil(chat.mediaIssue)
        XCTAssertEqual(chat.videoReview?.options, .init(execution: .server))
        XCTAssertNil(chat.voiceAttachmentIssue, "A text message in an active call does not send chat video history.")
        chat.mediaAttachments = [clip(3)]
        XCTAssertNil(chat.videoReview?.historyNotice, "New clips take priority over the oldest clips in history.")
        XCTAssertNil(chat.mediaIssue)
        chat.mediaAttachments.append(clip(5))
        XCTAssertNotNil(chat.mediaIssue)
        chat.mediaAttachments = []
        chat.chooseVideoExecution(.client)
        XCTAssertNil(chat.videoReview?.historyNotice)
        XCTAssertNil(chat.mediaIssue)
        chat.mediaAttachments = [clip(11)]
        XCTAssertNotNil(chat.mediaIssue)
    }

    func testFollowUpPreservesExplicitVideoChoiceOutsideLoadedHistory() async {
        let model = Model(id: "video", name: "Video", provider: "fixture", inputModalities: ["video"],
                          videoUnderstanding: .init(allowedExecutionModes: [.server, .client], defaultExecutionMode: .server,
                                                    reviewModes: [.auto, .range]))
        let other = Model(id: "other", name: "Other", provider: "fixture", inputModalities: ["text"])

        let cases: [(String, VideoExecutionMode?, VideoUnderstandingOptions?)] = [
            ("video", nil, nil),
            ("video", .client, .init(execution: .client)),
            ("video", .server, .init(execution: .server)),
            ("other", .client, nil)
        ]
        for (selected, choice, expected) in cases {
            let service = ToolStatusRunStub()
            let chat = ChatViewModel(runsService: service, id: "existing", chatModels: [model, other])
            chat.selectedModel = "video"
            if let choice { chat.chooseVideoExecution(choice) }
            chat.selectedModel = selected
            chat.messages = [ChatMessage(message: "Earlier summary", isUser: false)]
            chat.videoReviewDraft = .init(mode: .range, start: "5", end: "9")
            XCTAssertNil(chat.videoReview)

            chat.sendMessage(draftText: "Summarize again", instructions: nil, settings: SettingsManager())
            let settled = expectation(description: "Submitted follow-up")
            let observation = chat.$isStartingRun.first(where: { !$0 }).sink { _ in settled.fulfill() }
            await fulfillment(of: [settled], timeout: 5)
            observation.cancel()
            XCTAssertEqual(service.newRuns, 1)
            XCTAssertEqual(service.lastVideoOptions, expected)
        }
    }

    func testMixedCountsDurationAndInlineBudgetFollowTheSelectedModel() {
        let limits = ModelInputLimits(maxAttachments: 7, maxImages: 3, maxVideos: 6, maxAudioFiles: 1,
                                      maxInlineBytes: 1000, maxAudioDurationSeconds: 90, maxDecodedAudioBytes: 1)
        let model = ChatViewModel(runsService: ToolStatusRunStub(), id: nil, chatModels: [
            Model(id: "mixed", name: "Mixed", provider: "fixture", inputModalities: ["audio", "video", "image"],
                  inputLimits: limits)])
        model.selectedModel = "mixed"
        let clip = ChatMediaAttachment(name: "voice.m4a", data: Data([1]), kind: .audio,
                                       mimeType: "audio/mp4", durationSeconds: 90)
        model.mediaAttachments = [clip]
        model.useImageForEdit(SavedImageReference(mediaId: "saved-image"))
        XCTAssertEqual(model.photoPickerLimit, 2)
        model.addPhotos([UIImage(), UIImage()])
        XCTAssertFalse(model.canAttach())
        XCTAssertFalse(model.canAttach(.audio))
        XCTAssertTrue(model.canAttach(.video))
        XCTAssertNil(model.mediaIssue)
        model.selectedImages.append(UIImage())
        XCTAssertNotNil(model.mediaIssue)
        model.selectedImages.removeLast()
        model.mediaAttachments.append(clip)
        XCTAssertNotNil(model.mediaIssue)
        model.mediaAttachments.removeLast()
        model.mediaAttachments[0].durationSeconds = 91
        XCTAssertNotNil(model.mediaIssue)
        model.mediaAttachments[0].durationSeconds = nil
        XCTAssertNil(model.mediaIssue, "Compressed size must not be used to estimate decoded audio.")
        let remaining = 1000 - clip.runContent!.url!.utf8.count
        XCTAssertNil(model.attachmentLimits.clipIssue([clip], imageURLBytes: remaining))
        XCTAssertNotNil(model.attachmentLimits.clipIssue([clip], imageURLBytes: remaining + 1))
    }

    func testFileBatchImportIsAtomicWhenAnItemIsInvalidOrTheCountIsExceeded() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = (0..<6).map { directory.appendingPathComponent("\($0).wav") }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]
        for url in urls {
            let file = try AVAudioFile(forWriting: url, settings: settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024))
            buffer.frameLength = 1024
            try XCTUnwrap(buffer.floatChannelData)[0].update(repeating: 0, count: 1024)
            try file.write(from: buffer)
        }
        let chat = ChatViewModel(runsService: ToolStatusRunStub(), id: nil, chatModels: [
            Model(id: "sound", name: "Audio", provider: "fixture", inputModalities: ["audio"],
                  inputLimits: ModelInputLimits(maxAttachments: 8, maxAudioFiles: 6))])
        chat.selectedModel = "sound"
        let failed = await chat.importMedia([urls[0], directory.appendingPathComponent("missing.wav")], kind: .audio)
        XCTAssertFalse(failed)
        XCTAssertTrue(chat.mediaAttachments.isEmpty)
        let imported = await chat.importMedia(urls, kind: .audio)
        XCTAssertTrue(imported)
        XCTAssertEqual(chat.mediaAttachments.map(\.name), urls.map(\.lastPathComponent))
        let overLimit = await chat.importMedia([urls[0]], kind: .audio)
        XCTAssertFalse(overLimit)
        XCTAssertEqual(chat.mediaAttachments.count, 6)
        XCTAssertFalse(chat.isImportingMedia)
    }

    func testAttachmentLimitsIncludeImagesAndBase64Headers() {
        let audio = ChatMediaAttachment(name: "a.ogg", data: Data([1]), kind: .audio, mimeType: "audio/ogg")
        let padded = audio.runContent!.url!.utf8.count
        XCTAssertTrue(ChatMediaAttachment.withinBudget([audio], imageURLBytes: ChatMediaAttachment.encodedLimit - padded))
        XCTAssertFalse(ChatMediaAttachment.withinBudget([audio], imageURLBytes: ChatMediaAttachment.encodedLimit - padded + 1))
        let model = ChatViewModel(runsService: ToolStatusRunStub(), id: nil, chatModels: [
            Model(id: "sound", name: "Audio", provider: "fixture", inputModalities: ["audio"])])
        model.selectedModel = "sound"
        model.mediaAttachments = [audio]
        model.selectedImages = Array(repeating: UIImage(), count: 4)
        XCTAssertNil(model.mediaIssue)
        model.useImageForEdit(SavedImageReference(mediaId: "saved-image"))
        XCTAssertEqual(model.attachmentCount, 6)
        XCTAssertNotNil(model.mediaIssue)
        model.mediaAttachments.removeAll()
        model.selectedImages.append(UIImage())
        XCTAssertEqual(model.attachmentCount, 6)
        XCTAssertNil(model.mediaIssue, "Photo and saved-image turns keep their existing limits.")
    }

    func testM4AFileImportPreservesOriginalBytesAndRejectsItAsVideo() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Recording.m4a")
        let pcm = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 4096))
        buffer.frameLength = buffer.frameCapacity
        try XCTUnwrap(buffer.floatChannelData)[0].update(repeating: 0, count: Int(buffer.frameLength))
        do {
            let output = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            ])
            try output.write(from: buffer)
        }
        let audio = try await ChatMediaAttachment.read(url, kind: .audio)
        XCTAssertEqual(audio.mimeType, "audio/mp4")
        XCTAssertEqual(audio.data, try Data(contentsOf: url))
        let mislabeled = directory.appendingPathComponent("Recording.mp4")
        try FileManager.default.copyItem(at: url, to: mislabeled)
        do {
            _ = try await ChatMediaAttachment.read(mislabeled, kind: .video)
            XCTFail("Audio-only MP4 imported as video")
        } catch {
            XCTAssertFalse(error is CancellationError)
        }
    }

    func testWebMAcceptsOnlyAudioTracks() {
        // EBML header, WebM DocType, open-ended Segment and a single Tracks element.
        let prefix: [UInt8] = [0x1a,0x45,0xdf,0xa3,0x87,0x42,0x82,0x84,0x77,0x65,0x62,0x6d,
                               0x18,0x53,0x80,0x67,0xff,0x16,0x54,0xae,0x6b]
        let audio: [UInt8] = [0xae,0x83,0x83,0x81,0x02]
        let video: [UInt8] = [0xae,0x83,0x83,0x81,0x01]
        XCTAssertTrue(AudioOnlyWebM.matches(Data(prefix + [0x85] + audio)))
        XCTAssertFalse(AudioOnlyWebM.matches(Data(prefix + [0x8a] + audio + video)))
        XCTAssertFalse(AudioOnlyWebM.matches(Data(prefix + [0x85] + video)))
        XCTAssertFalse(AudioOnlyWebM.matches(Data(prefix + [0x85,0xae])))
        XCTAssertFalse(AudioOnlyWebM.matches(Data("not a container".utf8)))
    }

    func testRejectedChatModelChangeKeepsThePersistedModel() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RunDiscoveryURLProtocol.self]
        RunDiscoveryURLProtocol.handler = { _ in (200, Data("{}".utf8)) }
        defer { RunDiscoveryURLProtocol.handler = nil }
        let api = GaiaClient(endpoint: URL(string: "https://model.test/api/v1")!,
                             session: URLSession(configuration: config)) { _ in "fixture" }
        let chat = ChatViewModel(runsService: ToolStatusRunStub(), id: "reject", conversations: api.conversations, chatModels: modelChoices)
        chat.observeConversationModel(.init(.init(id: "reject", title: "Chat", model: "old")))
        let first = await chat.chooseChatModel("new")
        XCTAssertTrue(first)
        RunDiscoveryURLProtocol.handler = { _ in (409, Data("{}".utf8)) }
        let saved = await chat.chooseChatModel("old")
        XCTAssertFalse(saved)
        XCTAssertEqual(chat.selectedModel, "new")
        XCTAssertTrue(chat.canChangeChatModel)
    }

    func testRealtimeCompletionWithoutSavedIdPreservesItsExistingSourceBinding() async throws {
        let sources = try JSONDecoder().decode(MessageWebSources.self, from: Data(savedWebSourcesJSON.utf8))
        let emptySources = MessageWebSources(version: 1, entries: [])

        for canonical in [false, true] {
            let model = ChatViewModel(runsService: ToolStatusRunStub(), id: "conversation", runStateDefaults: nil)
            let metadata = RealtimeTimelineMetadata(sessionId: "voice", entryId: "local-entry")
            model.messages = [ChatMessage(id: "local-entry", message: "Answer", isUser: false, isPending: true,
                backendMessageId: "saved-a", isRealtime: true, realtime: metadata.messageRealtime, webSources: sources)]
            if canonical {
                model.handleCanonicalRealtimeMessageCompleted(role: "assistant", messageId: nil, contentItems: [], metadata: metadata)
            } else {
                model.handleRealtimeMessageCompleted(messageId: nil, contentItems: [])
            }

            XCTAssertEqual(model.messages.first?.backendMessageId, "saved-a")
            XCTAssertEqual(model.messages.first?.webSources, sources)
            model.handleSavedMessageSources(messageId: "saved-a", webSources: emptySources)

            XCTAssertEqual(model.messages.first?.webSources, emptySources, "Later metadata still matches the saved identity")
        }
    }

    func testRealtimeSavedIdentityRebindingScopesSourcesAndLateCallbacks() async throws {
        let sources = try JSONDecoder().decode(MessageWebSources.self, from: Data(savedWebSourcesJSON.utf8))
        let model = ChatViewModel(runsService: ToolStatusRunStub(), id: "conversation", runStateDefaults: nil)
        let metadata = RealtimeTimelineMetadata(sessionId: "voice", entryId: "entry")
        model.handleCanonicalRealtimeMessageCompleted(role: "assistant", messageId: "saved-a", contentItems: [], metadata: metadata)
        model.handleSavedMessageSources(messageId: "saved-a", webSources: sources)
        model.handleCanonicalRealtimeMessageCompleted(role: "assistant", messageId: "saved-a", contentItems: [], metadata: metadata)

        XCTAssertEqual(model.messages.first?.webSources, sources, "Same saved identity retains omitted sources")

        model.handleCanonicalRealtimeMessageCompleted(role: "assistant", messageId: "saved-b", contentItems: [], metadata: metadata)

        XCTAssertEqual(model.messages.count, 1)
        XCTAssertEqual(model.messages.first?.backendMessageId, "saved-b")
        XCTAssertNil(model.messages.first?.webSources, "A reused timeline row cannot transfer A's sources to B")
        model.handleSavedMessageSources(messageId: "saved-a", webSources: sources)

        XCTAssertNil(model.messages.first?.webSources, "Late A metadata cannot match the row's old local id")
        model.handleSavedMessageSources(messageId: "saved-b", webSources: sources)

        XCTAssertEqual(model.messages.first?.webSources, sources)
        let history = model.mergedMessagesPreservingLiveState([
            ChatMessage(id: "saved-a", message: "Old answer", isUser: false),
            ChatMessage(id: "saved-b", message: "New answer", isUser: false)
        ])

        XCTAssertNil(history.first { $0.id == "saved-a" }?.webSources)
        XCTAssertEqual(history.first { $0.id == "saved-b" }?.webSources, sources)
    }

    func testLegacyRealtimeCompletionScopesSourcesBeforeRebinding() async throws {
        let sources = try JSONDecoder().decode(MessageWebSources.self, from: Data(savedWebSourcesJSON.utf8))

        for messageId in ["saved-a", "saved-b"] {
            let model = ChatViewModel(runsService: ToolStatusRunStub(), id: "conversation", runStateDefaults: nil)
            model.messages = [ChatMessage(id: "local", message: "", isUser: false, isPending: true,
                backendMessageId: "saved-a", isRealtime: true, webSources: sources)]
            model.handleRealtimeMessageCompleted(messageId: messageId, contentItems: [])

            XCTAssertEqual(model.messages.first?.backendMessageId, messageId)
            XCTAssertEqual(model.messages.first?.webSources, messageId == "saved-a" ? sources : nil)
        }
    }

    func testRealtimeInterruptionKeepsSavedSourceOnlyRow() async throws {
        let sources = try JSONDecoder().decode(MessageWebSources.self, from: Data(savedWebSourcesJSON.utf8))
        let emptySources = try JSONDecoder().decode(MessageWebSources.self, from: Data("{\"version\":1,\"entries\":[]}".utf8))
        let model = ChatViewModel(runsService: ToolStatusRunStub(), id: "conversation", runStateDefaults: nil)
        let metadata = RealtimeTimelineMetadata(sessionId: "voice", entryId: "entry")
        model.handleCanonicalRealtimeMessageCompleted(role: "assistant", messageId: "saved", contentItems: [], metadata: metadata)
        model.handleSavedMessageSources(messageId: "saved", webSources: sources)
        model.handleRealtimeItemInterrupted(metadata: metadata)

        let saved = try XCTUnwrap(model.messages.first { $0.backendMessageId == "saved" })

        XCTAssertEqual(saved.webSources, sources)
        XCTAssertFalse(saved.isPending)
        XCTAssertFalse(saved.isEmptySettledRunRow)
        XCTAssertEqual(model.messages.count, 1)

        model.handleSavedMessageSources(messageId: "saved", webSources: emptySources)
        model.handleRealtimeItemInterrupted(metadata: metadata)

        XCTAssertTrue(model.messages.isEmpty, "An interrupted row with no content or viewable sources is still removed")
    }

    func testFailedContinuationKeepsSavedSourceOnlyRow() async throws {
        let sources = try JSONDecoder().decode(MessageWebSources.self, from: Data(savedWebSourcesJSON.utf8))
        let service = ToolStatusRunStub()
        service.recoveries = [.success(toolSnapshot())]
        var response = toolStreamResponse(content: [], messageId: "saved", status: .failed)
        response.webSources = sources
        service.streamResponse = response
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run", runStateDefaults: nil)
        model.loadIfNeeded()
        try await waitFor { service.continuations == 1 && !model.isRecoveringRun }

        let saved = try XCTUnwrap(model.messages.first { $0.backendMessageId == "saved" })

        XCTAssertEqual(saved.webSources, sources)
        XCTAssertFalse(saved.isEmptySettledRunRow)
        XCTAssertFalse(saved.isPending)
        XCTAssertTrue(saved.isIncomplete)
        XCTAssertNil(model.activeRunId)
        XCTAssertNotNil(model.errorMessage)
    }

    func testTerminalRecoveryKeepsSourceOnlySavedMessageVisible() async throws {
        let recovery = try JSONDecoder().decode(RunRecoveryResponse.self, from: Data(
            "{\"runId\":\"run\",\"conversationId\":\"conversation\",\"status\":\"completed\",\"latestSequence\":8,\"partialMessage\":{\"messageId\":\"saved\",\"contentItems\":[],\"webSources\":\(savedWebSourcesJSON)},\"resultMessageId\":\"saved\"}".utf8))
        let service = ToolStatusRunStub()
        service.recoveries = [.success(recovery)]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run", runStateDefaults: nil)
        model.loadIfNeeded()
        try await waitFor { !model.isRecoveringRun && model.messages.contains { $0.backendMessageId == "saved" } }
        let saved = try XCTUnwrap(model.messages.first { $0.backendMessageId == "saved" })

        XCTAssertEqual(saved.webSources?.entries.count, 2)
        XCTAssertFalse(saved.isEmptySettledRunRow)
        XCTAssertFalse(saved.isPending)
    }

    func testHistoryReloadRetainsSourcesOnlyOnMatchingSavedMessage() async throws {
        let sources = try JSONDecoder().decode(MessageWebSources.self, from: Data(savedWebSourcesJSON.utf8))
        let model = ChatViewModel(runsService: ToolStatusRunStub(), id: "conversation", runStateDefaults: nil)
        model.messages = [ChatMessage(id: "saved", message: "Answer", isUser: false, backendMessageId: "saved", webSources: sources)]
        let merged = model.mergedMessagesPreservingLiveState([
            ChatMessage(id: "saved", message: "Answer", isUser: false),
            ChatMessage(id: "other", message: "Other run", isUser: false)
        ])

        XCTAssertEqual(merged[0].webSources, sources)
        XCTAssertNil(merged[1].webSources)
        model.messages = merged
        model.handleSavedMessageSources(messageId: "other", webSources: sources)
        model.handleSavedMessageSources(messageId: "saved", webSources: nil)

        XCTAssertEqual(model.messages[0].webSources, sources)
        XCTAssertEqual(model.messages[1].webSources, sources)
    }

    func testExplicitParentProgressStaysVisibleInAllLiveIntermediateHandlersWithDiagnosticsOff() {
        let model = ChatViewModel(runsService: ToolStatusRunStub(), id: "conversation")
        model.setShowIntermediateMessages(false)
        model.handleRealtimeIntermediateTextDelta("Hidden legacy", contentItemId: "legacy")
        XCTAssertTrue(model.messages.isEmpty)
        model.handleRealtimeIntermediateTextDelta("Visible live progress", contentItemId: "subagent_update_live")
        XCTAssertTrue(model.messages.flatMap(\.content).contains { $0.text == "Visible live progress" })
        model.handleRealtimeIntermediateCompleted([
            MessageContentItem(type: "intermediate_text", text: "Hidden completion", url: nil, contentItemId: "legacy"),
            MessageContentItem(type: "intermediate_text", text: "Visible completed progress", url: nil, contentItemId: "subagent_update_live")
        ])
        XCTAssertTrue(model.messages.flatMap(\.content).contains { $0.text == "Visible completed progress" })
        XCTAssertFalse(model.messages.flatMap(\.content).contains { $0.text?.hasPrefix("Hidden") == true })
        model.handleCanonicalRealtimeMessageDelta(text: "Visible canonical progress", role: "assistant", contentType: "intermediate_text",
            metadata: RealtimeTimelineMetadata(entryId: "entry", contentItemId: "subagent_update_canonical"))
        XCTAssertTrue(model.messages.flatMap(\.content).contains { $0.text == "Visible canonical progress" })
        model.suspendChatObservation()
    }

    func testInitialPresentationWaitsForSnapshotButNotResumedStream() async throws {
        let service = ToolStatusRunStub()
        service.holdRecovery = true
        let gate = ToolApprovalRefreshGate()
        service.onContinue = { _, _ in
            try await gate.wait()
            return toolStreamResponse(content: [], messageId: "assistant")
        }
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.loadIfNeeded()
        XCTAssertTrue(model.isRestoringInitialRun)
        try await waitFor { service.recoveryContinuation != nil }
        XCTAssertTrue(model.isRestoringInitialRun)
        service.recoveryContinuation?.resume(returning: toolSnapshot(
            content: [RunContentItem(type: "text", text: "Partial reply")], messageId: "assistant"))
        service.recoveryContinuation = nil
        try await waitFor { gate.waitCount == 1 }
        XCTAssertFalse(model.isRestoringInitialRun)
        XCTAssertTrue(model.isRecoveringRun, "The continuing stream must not hold the initial loading screen")
        XCTAssertTrue(model.messages.contains { $0.message.contains("Partial reply") })
        gate.release()
        try await waitFor { !model.isRecoveringRun }
        model.suspendChatObservation()
    }

    func testLateInitialDiscoveryCannotRevealANewerRestoration() async throws {
        let service = ToolStatusRunStub()
        service.holdDiscovery = true
        let model = ChatViewModel(runsService: service, id: "conversation")
        model.loadIfNeeded()
        try await waitFor { service.discoveryContinuation != nil }
        let oldDiscovery = service.discoveryContinuation
        service.discoveryContinuation = nil
        model.suspendChatObservation()
        XCTAssertFalse(model.isRestoringInitialRun)
        model.resumeChatObservation()
        model.loadIfNeeded()
        try await waitFor { service.discoveryContinuation != nil }
        oldDiscovery?.resume(returning: nil)
        try await waitFor { service.discoveryCompletions == 1 }
        XCTAssertTrue(model.isRestoringInitialRun)
        service.finishDiscovery(nil)
        try await waitFor { !model.isRecoveringRun }
        XCTAssertFalse(model.isRestoringInitialRun)
    }

    func testAcceptedClipBecomesPlayableWhileTheAssistantIsStillRunning() async throws {
        try await assertAcceptedClipBecomesPlayable(type: "video")
    }

    func testAcceptedAudioBecomesPlayableWhileTheAssistantIsStillRunning() async throws {
        try await assertAcceptedClipBecomesPlayable(type: "audio")
    }

    private func assertAcceptedClipBecomesPlayable(type: String) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RunDiscoveryURLProtocol.self]
        RunDiscoveryURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/conversations/chat/messages")
            return (200, Data(#"""
            [
              {"id":"older","role":"user","content":[{"type":"video","mediaId":"older-clip"}]},
              {"id":"trigger","role":"user","content":[{"type":"\#(type)","mediaId":"saved-clip"}]}
            ]
            """#.utf8))
        }
        defer { RunDiscoveryURLProtocol.handler = nil }
        let api = GaiaClient(endpoint: URL(string: "https://model.test/api/v1")!,
                             session: URLSession(configuration: config)) { _ in "fixture" }
        let chat = ChatViewModel(runsService: ToolStatusRunStub(), id: "chat", conversations: api.conversations)
        let pending = ChatMessage(id: "stream", message: "Working", isUser: false, isPending: true)
        chat.activeRunId = "run"
        chat.messages = [ChatMessage(id: "local", message: "", isUser: true), pending]
        chat.loadSentMediaMessage(localID: "local", receipt: .init(runId: "run", conversationId: "chat",
                                                                  triggerMessageId: "trigger", status: .running))
        let saved = expectation(description: "Received the saved media ID while the reply is streaming")
        let observation = chat.$messages.first { $0.first?.id == "trigger" }.sink { _ in saved.fulfill() }
        await fulfillment(of: [saved], timeout: 5)
        observation.cancel()
        XCTAssertEqual(chat.messages.first?.content.first?.mediaId, "saved-clip")
        XCTAssertEqual(chat.messages.count, 2)
        XCTAssertEqual(chat.messages.last, pending)
        XCTAssertEqual(chat.activeRunId, "run")
    }

    func testCombinedPhotoBudgetBlocksRunWithoutConsumingTheDraft() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let photoCost = try XCTUnwrap(ChatViewModel.imageAttachment(image)?.url).utf8.count
        let limits = ModelInputLimits(maxAttachments: 6, maxInlineBytes: photoCost * 2 - 1)
        let service = ToolStatusRunStub()
        let model = ChatViewModel(runsService: service, id: nil, chatModels: [
            Model(id: "photos", name: "Photos", provider: "fixture", inputModalities: ["image"], inputLimits: limits)
        ])
        model.selectedModel = "photos"
        model.addPhotos([image, image])
        model.sendMessage(draftText: "Describe", instructions: nil, settings: SettingsManager(),
                          onConsumeDraft: { XCTFail("Oversized photo draft consumed") })

        XCTAssertTrue(model.errorMessage?.contains("encoded limit") == true)
        XCTAssertEqual(model.selectedImages.count, 2)
        XCTAssertEqual(service.newRuns, 0)
    }

    func testPhotoPickerImageDeclaresItsEncodedFormat() throws {
        let original = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let png = try XCTUnwrap(original.pngData())
        let picked = try XCTUnwrap(UIImage(data: png))
        let attachment = try XCTUnwrap(ChatViewModel.imageAttachment(picked))
        XCTAssertEqual(attachment.type, "image")
        let parts = try XCTUnwrap(attachment.url).components(separatedBy: ",")
        XCTAssertEqual(parts.first, "data:image/jpeg;base64")
        let data = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(parts.last)))
        XCTAssertEqual(Array(data.prefix(3)), [0xff, 0xd8, 0xff])
    }

    func testSavedImageSelectionIsOrderedBoundedAndDoesNotChangeModelOrFreshPhotos() async throws {
        let service = ToolStatusRunStub()
        let model = ChatViewModel(runsService: service, id: "image-selection", runStateDefaults: nil)
        model.selectedModel = "chosen-chat"
        let reference = { (id: String) in SavedImageReference(mediaId: id) }
        for id in ["a", "b", "a", "c", "d", "e"] { model.useImageForEdit(reference(id)) }
        XCTAssertEqual(model.savedImageReferences.map(\.mediaId), ["a", "b", "c", "d"])
        XCTAssertEqual(model.selectedModel, "chosen-chat")
        XCTAssertFalse(model.isLoading)
        model.removeSavedImage(reference("b"))
        XCTAssertEqual(model.savedImageReferences.map(\.mediaId), ["a", "c", "d"])
        XCTAssertTrue(model.selectedImages.isEmpty)
    }

    func testPaintedSelectionStaysWithItsFirstImage() async throws {
        let model = ChatViewModel(runsService: ToolStatusRunStub(), id: "painted-selection", runStateDefaults: nil)
        let first = SavedImageReference(mediaId: "first")
        let other = SavedImageReference(mediaId: "reference")
        model.useImageForEdit(first)
        model.useImageForEdit(other)
        model.paintedDraft = PaintedImageDraft(selection: .init(model: "editor", maskMediaId: "mask", maskSourceMediaId: first.mediaId),
                                              strokes: [])
        XCTAssertEqual(model.composerPreview(first).editSelection?.maskMediaId, "mask")
        XCTAssertNil(model.composerPreview(other).editSelection)
        model.removeSavedImage(other)
        XCTAssertNotNil(model.paintedDraft)
        model.removeSavedImage(first)
        XCTAssertNil(model.paintedDraft)
        model.useImageForEdit(first)
        XCTAssertNil(model.composerPreview(first).editSelection)
    }

    func testPaintedEditorEligibilityUsesCurrentChatModelAndEveryInputLimit() async throws {
        var multiImage = NativeImageEditingCapabilities.Editor(id: "multi", displayName: nil, sizes: nil,
                                                         capabilities: nil, supportsMask: true)
        multiImage.maxInputImages = 4
        let single = NativeImageEditingCapabilities.Editor(id: "single", displayName: nil, sizes: nil,
                                                          capabilities: nil, supportsMask: true)
        let wholeImage = NativeImageEditingCapabilities.Editor(id: "whole", displayName: nil, sizes: nil,
                                                              capabilities: nil, supportsMask: false)
        let chat = Model(id: "chat", name: "Chat", provider: "demo", supportsTools: true)
        func editors(_ count: Int, limit: Int, model: Model?, tool: Bool = true) -> [String] {
            let capabilities = NativeImageEditingCapabilities(enabled: true, defaultModel: nil,
                models: [multiImage, single, wholeImage], limits: .init(maxInputImages: limit))
            return ChatViewModel.compatiblePaintedEditors(capabilities: capabilities, inputCount: count,
                                                          chatModel: model, toolEnabled: tool).map(\.id)
        }
        XCTAssertEqual(editors(1, limit: 4, model: chat), ["multi", "single"])
        XCTAssertEqual(editors(2, limit: 4, model: chat), ["multi"])
        XCTAssertTrue(editors(2, limit: 1, model: chat).isEmpty)
        XCTAssertTrue(editors(0, limit: 4, model: chat).isEmpty)
        XCTAssertTrue(editors(1, limit: 4, model: nil).isEmpty)
        XCTAssertTrue(editors(1, limit: 4, model: chat, tool: false).isEmpty)
        let direct = Model(id: "direct", name: "Direct", provider: "demo",
                           supportsTools: true, supportsConversationalImageEditing: true)
        XCTAssertTrue(editors(1, limit: 4, model: direct).isEmpty)
    }

    func testUnresolvedAssistantCannotInheritGlobalImageTool() async throws {
        let model = ChatViewModel(runsService: ToolStatusRunStub(), id: "conversation")
        XCTAssertTrue(model.imageEditToolSelected(["edit_image"]))
        await model.syncAssistantContext(conversationAssistantId: "unavailable")
        XCTAssertFalse(model.imageEditToolSelected(["edit_image"]))
        await model.syncAssistantContext(conversationAssistantId: nil)
        XCTAssertTrue(model.imageEditToolSelected(["edit_image"]))
    }

    func testHeldApprovalResponseCancelledAcrossNavigationClearsNoticeOnMatchingRecovery() async throws {
        let service = ToolStatusRunStub()
        service.recoveries = [.success(toolSnapshot(approval: populatedToolApproval("a"),
            content: [cameraTool("snapshot", status: "requires_approval")], messageId: "assistant"))]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.loadIfNeeded()
        try await waitFor { model.pendingApproval != nil && !model.isRecoveringRun }
        service.holdSubmission = true
        service.submitError = CancellationError()
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { service.submissionContinuations["a"] != nil }
        model.suspendChatObservation()
        service.finishSubmission("a")
        try await waitFor { service.submissionCompletions == 1 }
        service.recoveries = [.failure(ToolStatusTestError.offline)]
        model.resumeChatObservation()
        model.loadIfNeeded()
        try await waitFor { model.recoveryRunId == "run" && !model.isRecoveringRun }
        let gate = ToolApprovalRefreshGate()
        service.onContinue = { _, _ in
            try await gate.wait()
            return toolStreamResponse(content: [cameraTool("snapshot", status: "completed")], messageId: "assistant")
        }
        service.recoveries = [.success(toolSnapshot(content: [cameraTool("snapshot", status: "executing")], messageId: "assistant"))]
        model.refreshPendingRunStateIfNeeded()
        try await waitFor { gate.waitCount == 1 }
        XCTAssertNil(model.recoveryRunId)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.pendingApproval)
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).map(\.status), ["executing"])
        XCTAssertEqual(service.submissions, 1)
        gate.release()
        try await waitFor { !model.isRecoveringRun }
    }

    func testRunRunningOrUnrelatedToolEvidenceCannotClearApprovalUncertainty() async throws {
        for content in [[], [cameraTool("other-tool", status: "executing")]] {
            let service = ToolStatusRunStub()
            let model = try await uncertainApprovalModel(service)
            let gate = ToolApprovalRefreshGate()
            service.onContinue = { _, _ in
                try await gate.wait()
                return toolStreamResponse(content: [], messageId: "continuation")
            }
            service.recoveries = [.success(toolSnapshot(content: content, messageId: "assistant"))]
            model.refreshPendingRunStateIfNeeded()
            try await waitFor { gate.waitCount == 1 }
            XCTAssertEqual(model.recoveryRunId, "run", "Run-level running is not evidence about this decision")
            XCTAssertEqual(model.errorMessage, "Unable to confirm the latest run state.")
            XCTAssertNil(model.pendingApproval)
            XCTAssertEqual(service.submissions, 1)
            gate.release()
            try await waitFor { !model.isRecoveringRun }
        }
    }

    func testMatchingStreamProgressClearsOnlyItsApprovalUncertainty() async throws {
        for status in ["approved", "executing", "completed", "failed", "rejected", "denied", "cancelled"] {
            let service = ToolStatusRunStub()
            let model = try await uncertainApprovalModel(service)
            let gate = ToolApprovalRefreshGate()
            service.onContinue = { _, _ in
                try await gate.wait()
                return toolStreamResponse(content: [cameraTool("snapshot", status: status)], messageId: "assistant")
            }
            service.recoveries = [.success(toolSnapshot())]
            model.refreshPendingRunStateIfNeeded()
            try await waitFor { gate.waitCount == 1 }
            await service.handlers?.onToolInvocationUpdated?(cameraTool("snapshot", status: status))
            XCTAssertNil(model.errorMessage, status)
            XCTAssertNil(model.recoveryRunId, status)
            XCTAssertNil(model.pendingApproval, status)
            XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).map(\.status), [status])
            await service.handlers?.onApprovalRequired?(populatedToolApproval("a"))
            XCTAssertNil(model.pendingApproval, "Stale request must remain non-actionable after \(status)")
            XCTAssertEqual(service.submissions, 1)
            gate.release()
            try await waitFor { !model.isRecoveringRun }
        }
    }

    func testResolvedApprovalDoesNotClearAnUnrelatedVisibleError() async throws {
        let service = ToolStatusRunStub()
        let model = try await uncertainApprovalModel(service)
        model.errorMessage = "Image download failed."
        let gate = ToolApprovalRefreshGate()
        service.onContinue = { _, _ in
            try await gate.wait()
            return toolStreamResponse(content: [], messageId: "continuation")
        }
        service.recoveries = [.success(toolSnapshot(content: [cameraTool("snapshot", status: "executing")], messageId: "assistant"))]
        model.refreshPendingRunStateIfNeeded()
        try await waitFor { gate.waitCount == 1 }
        XCTAssertNil(model.recoveryRunId)
        XCTAssertEqual(model.errorMessage, "Image download failed.")
        gate.release()
        try await waitFor { !model.isRecoveringRun }
    }

    func testOldToolProgressDoesNotClearLaterApprovalUncertainty() async throws {
        let service = ToolStatusRunStub()
        let model = try await uncertainApprovalModel(service)
        let next = populatedToolApproval("b", toolId: "next-tool")
        service.recoveries = [.success(toolSnapshot(approval: next, content: [
            cameraTool("snapshot", status: "completed"), cameraTool("next-tool", status: "requires_approval")], messageId: "assistant"))]
        model.refreshPendingRunStateIfNeeded()
        try await waitFor { model.pendingApproval?.approvalRequestId == "b" && !model.isRecoveringRun }
        service.recoveries = [.failure(ToolStatusTestError.offline)]
        model.decidePendingApproval(.approving, approvalRequestId: "b")
        try await waitFor { model.approvalDecisionInFlight == nil && model.recoveryRunId == "run" && !model.isRecoveringRun }
        let gate = ToolApprovalRefreshGate()
        service.onContinue = { _, _ in
            try await gate.wait()
            return toolStreamResponse(content: [cameraTool("next-tool", status: "completed")], messageId: "assistant")
        }
        service.recoveries = [.success(toolSnapshot())]
        model.refreshPendingRunStateIfNeeded()
        try await waitFor { gate.waitCount == 1 }
        await service.handlers?.onToolInvocationUpdated?(cameraTool("snapshot", status: "completed"))
        XCTAssertEqual(model.recoveryRunId, "run")
        XCTAssertEqual(model.errorMessage, "Unable to confirm the latest run state.")
        await service.handlers?.onToolInvocationUpdated?(cameraTool("next-tool", status: "executing"))
        XCTAssertNil(model.recoveryRunId)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(service.submissions, 2)
        gate.release()
        try await waitFor { !model.isRecoveringRun }
    }

    func testHistoryProgressClearsOnlySameRunNonRealtimeApprovalNotice() async throws {
        let service = ToolStatusRunStub()
        let model = try await uncertainApprovalModel(service)
        let advanced = cameraMessageTool("snapshot", status: "executing")
        _ = model.mergedMessagesPreservingLiveState([
            ChatMessage(id: "foreign", message: "", isUser: false, content: [advanced], runId: "other-run"),
            ChatMessage(id: "voice", message: "", isUser: false, content: [advanced], runId: "run", isRealtime: true)
        ])
        XCTAssertEqual(model.recoveryRunId, "run")
        XCTAssertEqual(model.errorMessage, "Unable to confirm the latest run state.")
        model.messages = model.mergedMessagesPreservingLiveState([
            ChatMessage(id: "assistant", message: "", isUser: false, content: [advanced], runId: "run")
        ])
        XCTAssertNil(model.recoveryRunId)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).map(\.status), ["executing"])
        XCTAssertEqual(service.submissions, 1)
    }

    func testColdConversationDiscoversPendingRunAndRetainsOriginalToolRow() async throws {
        let service = ToolStatusRunStub()
        service.activeRuns = [.success(try toolRun())]
        service.recoveries = [.success(toolSnapshot(approval: populatedToolApproval("a"),
            content: [cameraTool("snapshot", status: "requires_approval")], messageId: "assistant"))]
        let model = ChatViewModel(runsService: service, id: "conversation")
        model.messages = [ChatMessage(id: "assistant", message: "", isUser: false,
            content: [cameraMessageTool("snapshot", status: "requires_approval")])]
        model.loadIfNeeded()
        model.refreshPendingRunStateIfNeeded()
        try await waitFor { model.pendingApproval != nil && !model.isRecoveringRun }
        XCTAssertFalse(model.isRestoringInitialRun)
        XCTAssertEqual(service.discoveryConversations, ["conversation"])
        XCTAssertEqual(service.recoveryCount, 1)
        XCTAssertEqual(model.activeRunId, "run")
        XCTAssertEqual(model.messages.map(\.id), ["assistant"])
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).count, 1)
        XCTAssertEqual(model.pendingApproval?.approvalRequestId, "a")
        XCTAssertEqual(service.submissions, 0)
        XCTAssertEqual(service.continuations, 0)
    }

    func testColdQueuedAndRunningRunsReuseRecoveryWithoutCreatingExecution() async throws {
        for status in [RunStatus.queued, .running] {
            let service = ToolStatusRunStub()
            service.activeRuns = [.success(try toolRun(status: status))]
            service.recoveries = [.success(toolSnapshot(status: status,
                content: [cameraTool("snapshot", status: "executing")], messageId: "assistant"))]
            service.streamResponse = toolStreamResponse(content: [cameraTool("snapshot", status: "completed")], messageId: "assistant")
            let model = ChatViewModel(runsService: service, id: "conversation")
            model.loadIfNeeded()
            try await waitFor { service.continuations == 1 && !model.isRecoveringRun }
            XCTAssertNil(model.activeRunId)
            XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).map(\.status), ["completed"])
            XCTAssertEqual(service.discoveryConversations, ["conversation"])
            XCTAssertEqual(service.submissions, 0)
            XCTAssertEqual(service.newRuns, 0)
        }
    }

    func testBudgetPauseRetainsSavedProgressAndCancellationWithoutSpinner() async throws {
        let service = ToolStatusRunStub()
        service.activeRuns = [.success(try toolRun())]
        service.recoveries = [.success(toolSnapshot(content: [cameraTool("saved", status: "completed")], messageId: "assistant"))]
        var response = toolStreamResponse(content: [cameraTool("saved", status: "completed")], messageId: "assistant", status: .paused)
        response.pause = RunExecutionPause(runId: "run", statusDetail: "waiting_for_budget")
        service.streamResponse = response
        let model = ChatViewModel(runsService: service, id: "conversation")
        model.loadIfNeeded()
        try await waitFor { service.continuations == 1 && !model.isRecoveringRun }
        XCTAssertEqual(model.activeRunId, "run")
        XCTAssertEqual(model.executionPause?.statusDetail, "waiting_for_budget")
        XCTAssertTrue(model.messages.allSatisfy { !$0.isPending })
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).map(\.status), ["completed"])
        service.holdRecovery = true
        model.cancelActiveRun()
        try await waitFor { service.cancellationCompletions == 1 }
        XCTAssertEqual(model.activeRunId, "run", "A cancellation acknowledgement is not a terminal outcome")
        XCTAssertEqual(model.executionPause?.statusDetail, "waiting_for_budget")
        try await waitFor { service.recoveryContinuation != nil }
        service.recoveryContinuation?.resume(returning: toolSnapshot(status: .cancelled))
        service.recoveryContinuation = nil
        try await waitFor { model.activeRunId == nil }
        XCTAssertNil(model.activeRunId)
        XCTAssertNil(model.executionPause)
        XCTAssertEqual(service.newRuns, 0)
    }

    func testColdConversationWithoutActiveRunDoesNotCreatePlaceholder() async throws {
        let service = ToolStatusRunStub()
        service.activeRuns = [.success(nil)]
        let model = ChatViewModel(runsService: service, id: "conversation")
        model.loadIfNeeded()
        try await waitFor { service.discoveryCompletions == 1 && !model.isRecoveringRun }
        XCTAssertFalse(model.isRestoringInitialRun)
        XCTAssertNil(model.activeRunId)
        XCTAssertNil(model.pendingApproval)
        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertEqual(service.recoveryCount, 0)
        XCTAssertEqual(service.newRuns, 0)
    }

    func testPausedCancellationUsesTheConfirmedCompletedOrFailedOutcome() async throws {
        for status in [RunStatus.completed, .failed] {
            let service = ToolStatusRunStub()
            let model = try await pausedModel(service)
            service.holdRecovery = true
            model.cancelActiveRun()
            try await waitFor { service.recoveryContinuation != nil }
            XCTAssertEqual(model.activeRunId, "run")
            XCTAssertNil(model.settledRunStatuses["run"])
            service.recoveryContinuation?.resume(returning: toolSnapshot(status: status))
            service.recoveryContinuation = nil
            try await waitFor { model.activeRunId == nil }
            XCTAssertEqual(model.settledRunStatuses["run"], status)
            XCTAssertNil(model.executionPause)
            XCTAssertFalse(model.messages.contains { $0.isRunCancelled })
        }
    }

    func testLatePausedCancellationRecoveryCannotSettleANewerObservation() async throws {
        let service = ToolStatusRunStub()
        let model = try await pausedModel(service)
        service.holdRecovery = true
        model.cancelActiveRun()
        try await waitFor { service.recoveryContinuation != nil }
        model.suspendChatObservation()
        model.resumeChatObservation()
        model.activeRunId = "next-run"
        let retained = model.messages
        service.recoveryContinuation?.resume(returning: toolSnapshot(status: .cancelled))
        service.recoveryContinuation = nil
        try await waitFor { service.recoveryCompletions == 2 && model.cancellingRunId == nil }
        XCTAssertEqual(model.activeRunId, "next-run")
        XCTAssertEqual(model.messages, retained)
        XCTAssertNil(model.settledRunStatuses["run"])
    }

    private func pausedModel(_ service: ToolStatusRunStub) async throws -> ChatViewModel {
        service.activeRuns = [.success(try toolRun())]
        service.recoveries = [.success(toolSnapshot())]
        var response = toolStreamResponse(content: [], messageId: "assistant", status: .paused)
        response.pause = RunExecutionPause(runId: "run", statusDetail: "waiting_for_recovery")
        service.streamResponse = response
        let model = ChatViewModel(runsService: service, id: "conversation")
        model.loadIfNeeded()
        try await waitFor { service.continuations == 1 && !model.isRecoveringRun }
        return model
    }

    func testKnownAndCachedRunIDsDoNotUseDiscovery() async throws {
        for useCache in [false, true] {
            let suite = "tool-cold-known-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            if useCache { defaults.set("run", forKey: (try XCTUnwrap(AppConfig.accountStoragePrefix)) + "pendingRun.conversation") }
            let service = ToolStatusRunStub()
            service.recoveries = [.success(toolSnapshot(approval: toolApproval("a")))]
            let model = ChatViewModel(runsService: service, id: "conversation",
                pendingRunId: useCache ? nil : "run", runStateDefaults: defaults)
            model.loadIfNeeded()
            try await waitFor { model.pendingApproval != nil && !model.isRecoveringRun }
            XCTAssertTrue(service.discoveryConversations.isEmpty)
            XCTAssertEqual(service.recoveryCount, 1)
        }
    }

    func testTerminalCachedRunDiscoversNewPendingApprovalOnReopen() async throws {
        let suite = "tool-stale-cache-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("previous", forKey: (try XCTUnwrap(AppConfig.accountStoragePrefix)) + "pendingRun.conversation")
        let service = ToolStatusRunStub()
        service.holdDiscovery = true
        service.recoveries = [
            .success(toolSnapshot(runId: "previous", status: .completed)),
            .success(toolSnapshot(approval: populatedToolApproval("new-approval"), runId: "next"))
        ]
        let model = ChatViewModel(runsService: service, id: "conversation", runStateDefaults: defaults)
        model.loadIfNeeded()

        try await waitFor { service.discoveryContinuation != nil }
        XCTAssertTrue(model.isRecoveringRun)
        service.finishDiscovery(try toolRun(id: "next"))
        try await waitFor { model.pendingApproval?.approvalRequestId == "new-approval" && !model.isRecoveringRun }
        XCTAssertEqual(model.activeRunId, "next")
        XCTAssertEqual(defaults.string(forKey: (try XCTUnwrap(AppConfig.accountStoragePrefix)) + "pendingRun.conversation"), "next")
        XCTAssertEqual(service.discoveryConversations, ["conversation"])
        XCTAssertEqual(service.recoveryCount, 2)
        XCTAssertEqual(service.submissions, 0)
        XCTAssertEqual(service.newRuns, 0)
    }

    func testColdDiscoveryFailureCanRetryWithoutCreatingOrApprovingRun() async throws {
        let service = ToolStatusRunStub()
        service.activeRuns = [.failure(ToolStatusTestError.offline)]
        let model = ChatViewModel(runsService: service, id: "conversation")
        model.loadIfNeeded()
        try await waitFor { service.discoveryCompletions == 1 && !model.isRecoveringRun }
        XCTAssertFalse(model.isRestoringInitialRun)
        XCTAssertEqual(model.errorMessage, "Unable to confirm the latest run state.")
        XCTAssertNil(model.activeRunId)
        XCTAssertNil(model.recoveryRunId)
        XCTAssertTrue(model.messages.isEmpty)
        service.activeRuns = [.success(try toolRun())]
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("a")))]
        model.refreshPendingRunStateIfNeeded()
        try await waitFor { model.pendingApproval != nil && !model.isRecoveringRun }
        XCTAssertEqual(service.discoveryConversations.count, 2)
        XCTAssertEqual(service.submissions, 0)
        XCTAssertEqual(service.newRuns, 0)
    }

    func testColdDiscoveryIsDiscardedAfterNavigationOrLogout() async throws {
        let suite = "tool-cold-suspended-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = ToolStatusRunStub()
        service.holdDiscovery = true
        let model = ChatViewModel(runsService: service, id: "conversation", runStateDefaults: defaults)
        model.loadIfNeeded()
        try await waitFor { service.discoveryContinuation != nil }
        model.suspendChatObservation()
        service.finishDiscovery(try toolRun())
        try await waitFor { service.discoveryCompletions == 1 }
        XCTAssertNil(model.activeRunId)
        XCTAssertNil(model.pendingApproval)
        XCTAssertNil(defaults.string(forKey: (try XCTUnwrap(AppConfig.accountStoragePrefix)) + "pendingRun.conversation"))
        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertEqual(service.recoveryCount, 0)
    }

    func testOldDiscoveryCannotReplaceResumedConversationRun() async throws {
        let service = ToolStatusRunStub()
        service.holdDiscovery = true
        let model = ChatViewModel(runsService: service, id: "conversation")
        model.loadIfNeeded()
        try await waitFor { service.discoveryContinuation != nil }
        model.suspendChatObservation()
        model.resumeChatObservation()
        service.holdDiscovery = false
        service.activeRuns = [.success(try toolRun(id: "new-run"))]
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("b"), runId: "new-run"))]
        model.loadIfNeeded()
        try await waitFor { model.pendingApproval?.approvalRequestId == "b" && !model.isRecoveringRun }
        service.finishDiscovery(try toolRun(id: "old-run"))
        try await waitFor { service.discoveryCompletions == 2 }
        XCTAssertEqual(model.activeRunId, "new-run")
        XCTAssertEqual(model.pendingApproval?.approvalRequestId, "b")
        XCTAssertEqual(service.recoveryCount, 1)
        XCTAssertEqual(service.submissions, 0)
    }

    func testDiscoveryRejectsWrongConversationAndTerminalRuns() async throws {
        let candidates = [try toolRun(conversationId: "different"), try toolRun(status: .completed),
                          try toolRun(status: .failed), try toolRun(status: .cancelled)]
        for candidate in candidates {
            let service = ToolStatusRunStub()
            service.activeRuns = [.success(candidate)]
            let model = ChatViewModel(runsService: service, id: "conversation")
            model.loadIfNeeded()
            try await waitFor { service.discoveryCompletions == 1 && !model.isRecoveringRun }
            XCTAssertNil(model.activeRunId)
            XCTAssertTrue(model.messages.isEmpty)
            XCTAssertEqual(service.recoveryCount, 0)
        }
    }

    func testDiscoveredRunRecoveryOutageRetainsIDForRecoveryOnlyRetry() async throws {
        let suite = "tool-cold-recovery-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = ToolStatusRunStub()
        service.activeRuns = [.success(try toolRun())]
        service.recoveries = [.failure(ToolStatusTestError.offline)]
        let model = ChatViewModel(runsService: service, id: "conversation", runStateDefaults: defaults)
        model.loadIfNeeded()
        try await waitFor { model.recoveryRunId != nil && !model.isRecoveringRun }
        XCTAssertEqual(defaults.string(forKey: (try XCTUnwrap(AppConfig.accountStoragePrefix)) + "pendingRun.conversation"), "run")
        XCTAssertNil(model.pendingApproval)
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("a")))]
        model.retryRunRecovery(runId: "run")
        try await waitFor { model.pendingApproval != nil && !model.isRecoveringRun }
        XCTAssertEqual(service.discoveryConversations.count, 1)
        XCTAssertEqual(service.recoveryCount, 2)
        XCTAssertEqual(service.submissions, 0)
    }

    func testDiscoveredRunCanFinishBeforeRecoveryWithoutReopeningExecution() async throws {
        let service = ToolStatusRunStub()
        service.activeRuns = [.success(try toolRun())]
        service.recoveries = [.success(toolSnapshot(status: .completed,
            content: [cameraTool("snapshot", status: "completed")], messageId: "assistant"))]
        let model = ChatViewModel(runsService: service, id: "conversation")
        model.loadIfNeeded()
        try await waitFor { service.recoveryCount == 1 && !model.isRecoveringRun }
        XCTAssertNil(model.activeRunId)
        XCTAssertNil(model.pendingApproval)
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).map(\.status), ["completed"])
        XCTAssertEqual(service.continuations, 0)
        XCTAssertEqual(service.submissions, 0)
        XCTAssertEqual(service.newRuns, 0)
    }

    func testColdDiscoveryBlocksNewSubmissionUntilAuthoritativeStateArrives() async throws {
        let service = ToolStatusRunStub()
        service.holdDiscovery = true
        let model = ChatViewModel(runsService: service, id: "conversation")
        model.loadIfNeeded()
        try await waitFor { service.discoveryContinuation != nil }
        model.sendMessage(draftText: "Do not submit during discovery", instructions: nil, settings: SettingsManager())
        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertEqual(service.newRuns, 0)
        service.finishDiscovery(nil)
        try await waitFor { !model.isRecoveringRun }
    }

    func testAcknowledgedApprovalRecoveryFailureNeverRestoresOldAction() async throws {
        let service = ToolStatusRunStub()
        let model = try await waitingModel(service)
        service.recoveries = [.failure(ToolStatusTestError.offline)]
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { service.submissions == 1 && model.approvalDecisionInFlight == nil }
        XCTAssertNil(model.pendingApproval)
        XCTAssertEqual(model.activeRunId, "run")
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        XCTAssertEqual(service.submissions, 1)
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("a")))]
        model.refreshPendingRunStateIfNeeded()
        try await waitFor { service.recoveries.isEmpty && !model.isRecoveringRun }
        XCTAssertNil(model.pendingApproval)
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("b")))]
        model.refreshPendingRunStateIfNeeded()
        try await waitFor { model.pendingApproval?.approvalRequestId == "b" && !model.isRecoveringRun }
    }

    func testUncertainSubmissionRecoversBeforeExplicitRetry() async throws {
        let service = ToolStatusRunStub()
        let model = try await waitingModel(service)
        service.submitError = ToolStatusTestError.offline
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("a")))]
        model.decidePendingApproval(.rejecting, approvalRequestId: "a")
        XCTAssertNil(model.pendingApproval)
        try await waitFor { model.approvalDecisionInFlight == nil && service.submissions == 1 }
        XCTAssertEqual(model.pendingApproval?.approvalRequestId, "a")
        XCTAssertEqual(service.recoveryCount, 2)
        service.submitError = nil
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("b")))]
        model.decidePendingApproval(.rejecting, approvalRequestId: "a")
        try await waitFor { model.pendingApproval?.approvalRequestId == "b" }
        XCTAssertEqual(service.submissions, 2)
    }

    func testUncertainSubmissionAndFailedRecoveryStayBlocked() async throws {
        let service = ToolStatusRunStub()
        let model = try await waitingModel(service)
        model.messages[0].content = [toolItem("requires_approval")]
        service.submitError = ToolStatusTestError.offline
        service.recoveries = [.failure(ToolStatusTestError.offline)]
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { model.approvalDecisionInFlight == nil && service.submissions == 1 }
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        XCTAssertEqual(service.submissions, 1)
        XCTAssertNil(model.pendingApproval)
        XCTAssertEqual(model.messages[0].toolInvocationItems[0].status, "requires_approval")
        XCTAssertEqual(model.recoveryRunId, "run")
        XCTAssertEqual(model.runRecoveryLabel, "Run state unavailable")
    }

    func testLaterApprovalSurvivesAnEarlierDecisionContinuationFailure() async throws {
        let service = ToolStatusRunStub()
        let model = try await waitingModel(service)
        service.recoveries = [.success(toolSnapshot())]
        service.nextStreamApproval = toolApproval("b")
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { model.approvalDecisionInFlight == nil && service.submissions == 1 }
        XCTAssertEqual(model.pendingApproval?.approvalRequestId, "b")
        XCTAssertEqual(model.messages.last?.pendingApproval?.approvalRequestId, "b")
    }

    func testMatchingApprovalIdsAndStaleNavigationCallbacks() async throws {
        let service = ToolStatusRunStub()
        service.recoveries = [.success(toolSnapshot())]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.loadIfNeeded()
        try await waitFor { service.handlers != nil }
        let handlers = try XCTUnwrap(service.handlers)
        await handlers.onApprovalRequired?(toolApproval("b"))
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        XCTAssertEqual(service.submissions, 0)
        await handlers.onApprovalApproved?("a")
        await handlers.onApprovalRejected?("unknown")
        XCTAssertEqual(model.pendingApproval?.approvalRequestId, "b")
        XCTAssertEqual(model.messages.last?.pendingApproval?.approvalRequestId, "b")
        await handlers.onApprovalApproved?("b")
        XCTAssertNil(model.pendingApproval)
        model.suspendChatObservation()
        model.resumeChatObservation()
        let before = model.messages
        await handlers.onApprovalRequired?(toolApproval("c"))
        await handlers.onToolInvocationUpdated?(RunContentItem(type: "tool_invocation", toolInvocationId: "stale", status: "executing"))
        await handlers.onRunFailed?("stale failure")
        XCTAssertNil(model.pendingApproval)
        XCTAssertEqual(model.messages, before)
        XCTAssertNotEqual(model.errorMessage, "stale failure")
    }

    func testStreamProgressReconcilesOriginalInvocation() async throws {
        let service = ToolStatusRunStub()
        service.recoveries = [.success(toolSnapshot())]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.messages = [ChatMessage(id: "original", message: "", isUser: false, content: [toolItem("requires_approval")])]
        model.loadIfNeeded()
        try await waitFor { service.handlers != nil }
        await service.handlers?.onToolInvocationUpdated?(RunContentItem(type: "tool_invocation", contentItemId: "content", toolInvocationId: "tool", status: "approved"))
        await service.handlers?.onToolInvocationUpdated?(RunContentItem(type: "tool_invocation", contentItemId: "content", toolInvocationId: "tool", status: "executing"))
        XCTAssertEqual(model.messages.first?.toolInvocationItems.first?.status, "executing")
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).count, 1)
        await service.handlers?.onMessageCompleted?("continuation", [RunContentItem(type: "tool_invocation", contentItemId: "content", toolInvocationId: "tool", status: "completed", displayResult: .string("done")), RunContentItem(type: "text", text: "Finished", contentItemId: "final")])
        XCTAssertEqual(model.messages.first?.toolInvocationItems.first?.displayResult, .string("done"))
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).count, 1)
        XCTAssertEqual(model.messages.last?.message, "Finished")
    }

    func testForegroundRecoveryRefreshesAnOpenApproval() async throws {
        let service = ToolStatusRunStub()
        let model = try await waitingModel(service)
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("b")))]
        model.refreshPendingRunStateIfNeeded()
        try await waitFor { model.pendingApproval?.approvalRequestId == "b" }
        XCTAssertEqual(service.recoveryCount, 2)
    }

    func testNavigationRecoveryReusesTheExistingRunRow() async throws {
        let service = ToolStatusRunStub()
        let model = try await waitingModel(service)
        let originalId = model.messages.last?.id
        model.suspendChatObservation()
        model.resumeChatObservation()
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("a")))]
        model.loadIfNeeded()
        try await waitFor { model.pendingApproval != nil }
        XCTAssertEqual(model.messages.count, 1)
        XCTAssertEqual(model.messages.last?.id, originalId)
    }

    func testCanonicalRealtimeProgressIsScopedAndMonotonic() {
        let model = ChatViewModel(runsService: ToolStatusRunStub(), id: "conversation")
        model.messages = [
            ChatMessage(id: "run-message", message: "", isUser: false, content: [toolItem("requires_approval")]),
            ChatMessage(id: "voice-original", message: "", isUser: false, content: [toolItem("requires_approval")], realtime: MessageRealtimeMetadata(source: MessageRealtimeSource(sessionId: "voice"))),
            ChatMessage(id: "other-session", message: "", isUser: false, content: [toolItem("requires_approval")], realtime: MessageRealtimeMetadata(source: MessageRealtimeSource(sessionId: "other")))
        ]
        let metadata = RealtimeTimelineMetadata(sessionId: "voice", entryId: "continuation")
        for status in ["approved", "executing", "requires_approval", "completed", "failed"] {
            model.handleCanonicalRealtimeContentItemUpdated(role: "tool", text: nil, contentItem: toolItem(status), metadata: metadata)
        }
        XCTAssertEqual(model.messages.count, 3)
        XCTAssertEqual(model.messages[0].toolInvocationItems.first?.status, "requires_approval")
        XCTAssertEqual(model.messages[1].toolInvocationItems.first?.status, "completed")
        XCTAssertEqual(model.messages[2].toolInvocationItems.first?.status, "requires_approval")
        model.suspendChatObservation()
        let before = model.messages
        model.handleCanonicalRealtimeContentItemUpdated(role: "tool", text: nil, contentItem: toolItem("approved"), metadata: RealtimeTimelineMetadata(sessionId: "voice", entryId: "late"))
        XCTAssertEqual(model.messages, before)
    }

    func testLateRecoveryAfterNavigationOrLogoutDoesNotRestoreApproval() async throws {
        let service = ToolStatusRunStub()
        service.holdRecovery = true
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.loadIfNeeded()
        try await waitFor { service.recoveryContinuation != nil }
        model.suspendChatObservation()
        service.recoveryContinuation?.resume(returning: toolSnapshot(approval: toolApproval("a")))
        service.recoveryContinuation = nil
        for _ in 0..<20 { await Task.yield() }
        XCTAssertNil(model.pendingApproval)
        XCTAssertTrue(model.messages.isEmpty)
    }

    func testLateAcknowledgmentWhileSuspendedSurvivesNavigation() async throws {
        for decision in [RunApprovalDecisionInFlight.approving, .rejecting] {
            let service = ToolStatusRunStub()
            let model = try await waitingModel(service)
            service.holdSubmission = true
            model.decidePendingApproval(decision, approvalRequestId: "a")
            try await waitFor { service.submissionContinuations["a"] != nil }
            model.suspendChatObservation()
            let suspendedMessages = model.messages
            service.finishSubmission("a")
            try await waitFor { service.submissionCompletions == 1 }
            XCTAssertEqual(model.messages, suspendedMessages)
            XCTAssertNil(model.pendingApproval)
            model.resumeChatObservation()
            service.recoveries = [.success(toolSnapshot(approval: toolApproval("a")))]
            model.loadIfNeeded()
            try await waitFor { service.recoveries.isEmpty }
            XCTAssertNil(model.pendingApproval)
            XCTAssertNil(model.messages.last?.pendingApproval)
            model.decidePendingApproval(decision, approvalRequestId: "a")
            XCTAssertEqual(service.submissions, 1)
        }
    }

    func testLateAcknowledgmentClearsMatchingApprovalRecoveredBeforeAck() async throws {
        let service = ToolStatusRunStub()
        let model = try await waitingModel(service)
        service.holdSubmission = true
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { service.submissionContinuations["a"] != nil }
        model.suspendChatObservation()
        model.resumeChatObservation()
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("a")))]
        model.loadIfNeeded()
        try await waitFor { model.pendingApproval != nil }
        service.finishSubmission("a")
        try await waitFor { service.submissionCompletions == 1 }
        XCTAssertNil(model.pendingApproval)
        XCTAssertNil(model.messages.last?.pendingApproval)
        XCTAssertEqual(service.recoveryCount, 2, "Retired task must not start another recovery")
    }

    func testLateAcknowledgmentPreservesLaterApprovalAndOtherRun() async throws {
        for (runId, approvalId) in [("run", "b"), ("next-run", "a")] {
            let service = ToolStatusRunStub()
            let model = try await waitingModel(service)
            service.holdSubmission = true
            model.decidePendingApproval(.approving, approvalRequestId: "a")
            try await waitFor { service.submissionContinuations["a"] != nil }
            model.suspendChatObservation()
            model.resumeChatObservation()
            model.activeRunId = runId
            service.recoveries = [.success(toolSnapshot(approval: toolApproval(approvalId), runId: runId))]
            model.loadIfNeeded()
            try await waitFor { model.pendingApproval != nil }
            service.finishSubmission("a")
            try await waitFor { service.submissionCompletions == 1 }
            XCTAssertEqual(model.pendingApproval?.approvalRequestId, approvalId)
            XCTAssertEqual(model.messages.last?.pendingApproval?.approvalRequestId, approvalId)
            XCTAssertEqual(model.activeRunId, runId)
        }
    }

    func testCancellationReleasesSubmissionLockWithoutClearingNewSubmission() async throws {
        let service = ToolStatusRunStub()
        let model = try await waitingModel(service)
        service.holdSubmission = true
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { service.submissionContinuations["a"] != nil }
        model.cancelActiveRun()
        try await waitFor { model.activeRunId == nil }
        XCTAssertNil(model.approvalDecisionInFlight)
        XCTAssertNil(model.pendingApproval)
        XCTAssertEqual(model.messages.last?.isRunCancelled, true)

        model.activeRunId = "next-run"
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("b"), runId: "next-run"))]
        model.refreshPendingRunStateIfNeeded()
        try await waitFor { model.pendingApproval?.approvalRequestId == "b" }
        model.decidePendingApproval(.rejecting, approvalRequestId: "b")
        try await waitFor { service.submissionContinuations["b"] != nil }
        service.finishSubmission("a")
        try await waitFor { service.submissionCompletions == 1 }
        XCTAssertEqual(model.approvalDecisionInFlight, .rejecting)
        XCTAssertEqual(model.activeRunId, "next-run")
        service.recoveries = [.failure(ToolStatusTestError.offline)]
        service.finishSubmission("b")
        try await waitFor { model.approvalDecisionInFlight == nil }
        XCTAssertEqual(service.submissions, 2)
        XCTAssertNil(model.pendingApproval)
    }

    func testLocalCancellationKeepsExecutingToolAndShowsIndependentOutcome() async throws {
        let service = ToolStatusRunStub()
        let model = try await waitingModel(service)
        var tool = toolItem("executing")
        tool.displayArguments = .string("sanitized args")
        tool.displayResult = .string("partial result")
        model.messages[0].content = [textItem("before"), tool, textItem("after")]
        let originalContent = model.messages[0].content
        model.cancelActiveRun()
        try await waitFor { model.activeRunId == nil }
        XCTAssertEqual(model.messages[0].content, originalContent)
        XCTAssertTrue(model.messages[0].isRunCancelled)
        XCTAssertFalse(model.messages[0].isPending)
        XCTAssertNil(model.messages[0].pendingApproval)
        XCTAssertNil(model.pendingApproval)
    }

    func testStreamCancellationPreservesContentAndOriginalToolOwner() async throws {
        let service = ToolStatusRunStub()
        service.recoveries = [.success(toolSnapshot())]
        service.streamResponse = RunChatStreamResponse(
            runId: "run", conversationId: "conversation", resultMessageId: "continuation",
            content: [RunContentItem(type: "tool_invocation", contentItemId: "content", toolInvocationId: "tool",
                                    status: "executing", displayResult: .string("partial result")),
                      RunContentItem(type: "text", text: "Partial text", contentItemId: "after")],
            text: "Partial text", intermediateMessages: [], reasoningText: "", finalStatus: .cancelled,
            result: nil, terminalPayload: nil, pendingApproval: nil)
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        var tool = toolItem("executing")
        tool.displayArguments = .string("sanitized args")
        model.messages = [ChatMessage(id: "original", message: "", isUser: false, content: [textItem("before"), tool])]
        model.loadIfNeeded()
        try await waitFor { model.messages.last?.isRunCancelled == true && !model.isRecoveringRun }
        XCTAssertEqual(model.messages.count, 2)
        XCTAssertEqual(model.messages[0].id, "original")
        XCTAssertEqual(model.messages[0].toolInvocationItems.first?.status, "executing")
        XCTAssertEqual(model.messages[0].toolInvocationItems.first?.displayArguments, .string("sanitized args"))
        XCTAssertEqual(model.messages[0].toolInvocationItems.first?.displayResult, .string("partial result"))
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).count, 1)
        XCTAssertEqual(model.messages.last?.message, "Partial text")
        XCTAssertEqual(model.messages.last?.isPending, false)
        XCTAssertNil(model.activeRunId)
    }

    func testLateCancellationResponseCannotMutateResumedConversation() async throws {
        let service = ToolStatusRunStub()
        let model = try await waitingModel(service)
        service.holdCancellation = true
        model.cancelActiveRun()
        try await waitFor { service.cancellationContinuation != nil }
        model.suspendChatObservation()
        model.resumeChatObservation()
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("b")))]
        model.loadIfNeeded()
        try await waitFor { model.pendingApproval?.approvalRequestId == "b" }
        let resumedMessages = model.messages
        service.cancellationContinuation?.resume()
        service.cancellationContinuation = nil
        try await waitFor { service.cancellationCompletions == 1 }
        XCTAssertEqual(model.messages, resumedMessages)
        XCTAssertEqual(model.pendingApproval?.approvalRequestId, "b")
        XCTAssertEqual(model.activeRunId, "run")
    }

    func testFailedCancellationDoesNotClaimOutcomeOrReleaseActiveSubmission() async throws {
        let service = ToolStatusRunStub()
        let model = try await waitingModel(service)
        service.holdSubmission = true
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { service.submissionContinuations["a"] != nil }
        service.cancelError = ToolStatusTestError.offline
        model.cancelActiveRun()
        try await waitFor { service.cancellationCompletions == 1 }
        XCTAssertEqual(model.approvalDecisionInFlight, .approving)
        XCTAssertEqual(model.activeRunId, "run")
        XCTAssertEqual(model.messages.last?.isRunCancelled, false)
        service.recoveries = [.failure(ToolStatusTestError.offline)]
        service.finishSubmission("a")
        try await waitFor { model.approvalDecisionInFlight == nil }
        XCTAssertNil(model.pendingApproval)
    }

    func testRecoveryCancellationDoesNotInferToolOutcomeOrApproval() async throws {
        let service = ToolStatusRunStub()
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("a"), status: .cancelled,
            content: [RunContentItem(type: "tool_invocation", contentItemId: "content", toolInvocationId: "tool", status: "executing")]))]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.loadIfNeeded()
        try await waitFor { model.messages.last?.isRunCancelled == true }
        XCTAssertEqual(model.messages.last?.toolInvocationItems.first?.status, "executing")
        XCTAssertEqual(model.messages.last?.isPending, false)
        XCTAssertNil(model.messages.last?.pendingApproval)
        XCTAssertNil(model.activeRunId)
        XCTAssertNil(model.pendingApproval)
    }

    func testCancellationOutcomeSurvivesRefreshInTimelineOrder() {
        let model = ChatViewModel(runsService: ToolStatusRunStub(), id: "conversation")
        let cancelled = ChatMessage(id: "local", message: "", isUser: false, content: [toolItem("executing")],
                                    isRunCancelled: true, runId: "run", backendMessageId: "persisted")
        let later = ChatMessage(id: "later", message: "Next question", isUser: true)
        model.messages = [cancelled, later]
        let missing = model.mergedMessagesPreservingLiveState([later])
        XCTAssertEqual(missing.map(\.id), ["local", "later"])
        XCTAssertEqual(missing[0], cancelled)
        let fetched = ChatMessage(id: "persisted", message: "", isUser: false, content: [toolItem("approved")])
        let persisted = model.mergedMessagesPreservingLiveState([fetched, later])
        XCTAssertEqual(persisted.map(\.id), ["persisted", "later"])
        XCTAssertTrue(persisted[0].isRunCancelled)
        XCTAssertEqual(persisted[0].toolInvocationItems.first?.status, "executing")
        XCTAssertFalse(persisted[0].isPending)

        let emptyOutcome = ChatMessage(id: "empty-cancelled", message: "", isUser: false, isRunCancelled: true, runId: "run")
        model.messages = [later, emptyOutcome]
        model.registerRealtimeMessageItem(role: "user", metadata: RealtimeTimelineMetadata(
            sessionId: "voice", entryId: "new-voice-entry", previousItemId: "unknown-previous"))
        XCTAssertEqual(Array(model.messages.prefix(2)).map(\.id), ["later", "empty-cancelled"])
        XCTAssertEqual(model.messages.count, 3)
        XCTAssertEqual(model.messages.last?.realtime?.source?.entryId, "new-voice-entry")
    }

    func testAcceptedApprovalWithFailedRecoveryAndStreamSurvivesReload() async throws {
        let suite = "ToolStatusTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = ToolStatusRunStub()
        let pending = toolApproval("a")
        let content = RunContentItem(type: "tool_invocation", contentItemId: "content", toolInvocationId: "tool",
                                    status: "requires_approval", displayArguments: .string("private args"),
                                    displayResult: .string("private result"), pendingApproval: pending)
        service.recoveries = [.success(toolSnapshot(approval: pending, content: [content]))]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run", runStateDefaults: defaults)
        model.loadIfNeeded()
        try await waitFor { model.pendingApproval != nil }
        service.recoveries = [.failure(NSError(domain: "HTTP", code: 503))]
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { model.approvalDecisionInFlight == nil && model.recoveryRunId == "run" }
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).first?.toolStatusLabel, "Approved")
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).first?.displayArguments, .string("private args"))
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).first?.displayResult, .string("private result"))
        XCTAssertEqual(model.runRecoveryLabel, "Approved")
        XCTAssertNil(model.pendingApproval)
        XCTAssertTrue(model.messages.allSatisfy { $0.pendingApproval == nil && !$0.isPending })
        XCTAssertEqual(service.continuations, 0, "Failed GET cannot seed an SSE continuation")

        service.recoveries = [.success(toolSnapshot(content: [content]))]
        service.streamError = URLError(.cannotConnectToHost)
        model.retryRunRecovery(runId: "run")
        try await waitFor { service.continuations == 1 && !model.isRecoveringRun }
        XCTAssertEqual(model.recoveryRunId, "run")
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).first?.status, "approved")
        model.suspendChatObservation()
        XCTAssertNil(model.recoveryRunId)

        let reloadedService = ToolStatusRunStub()
        reloadedService.recoveries = [.failure(NSError(domain: "HTTP", code: 503))]
        let reloaded = ChatViewModel(runsService: reloadedService, id: "conversation", runStateDefaults: defaults)
        var staleTool = toolItem("requires_approval")
        staleTool.pendingApproval = pending
        let fetched = ChatMessage(id: "persisted", message: "", isUser: false, content: [staleTool])
        reloaded.messages = [fetched]
        reloaded.loadIfNeeded()
        try await waitFor { reloaded.recoveryRunId == "run" && !reloaded.isRecoveringRun }
        reloaded.messages = reloaded.mergedMessagesPreservingLiveState([fetched])
        XCTAssertEqual(reloaded.messages[0].toolInvocationItems[0].toolStatusLabel, "Approved")
        XCTAssertEqual(reloaded.runRecoveryLabel, "Approved")
        XCTAssertNil(reloaded.pendingApproval)
        reloaded.decidePendingApproval(.approving, approvalRequestId: "a")
        XCTAssertEqual(reloadedService.submissions, 0)
        reloaded.retryRunRecovery(runId: "other-run")
        XCTAssertEqual(reloadedService.recoveryCount, 1)

        reloadedService.recoveries = [.success(toolSnapshot(approval: pending, content: [content]))]
        reloaded.retryRunRecovery(runId: "run")
        try await waitFor { reloadedService.recoveryCount == 2 && !reloaded.isRecoveringRun }
        XCTAssertNil(reloaded.pendingApproval, "A stale recovered pending approval cannot become actionable")
        XCTAssertEqual(reloaded.recoveryRunId, "run")
        XCTAssertEqual(reloaded.messages.flatMap(\.toolInvocationItems).first?.status, "approved")
        XCTAssertEqual(service.submissions, 1)
        XCTAssertEqual(reloadedService.submissions, 0, "Recover run must never resubmit approval")
        let receiptData = try XCTUnwrap(defaults.data(forKey: (try XCTUnwrap(AppConfig.accountStoragePrefix)) + "runApprovalReceipts.conversation.run"))
        let receiptText = try XCTUnwrap(String(data: receiptData, encoding: .utf8))
        XCTAssertFalse(receiptText.contains("private args"))
        XCTAssertFalse(receiptText.contains("private result"))
        XCTAssertFalse(receiptText.contains(pending.summary))

        reloadedService.recoveries = [.success(toolSnapshot(approval: toolApproval("b")))]
        reloaded.retryRunRecovery(runId: "run")
        try await waitFor { reloaded.pendingApproval?.approvalRequestId == "b" }
        XCTAssertNil(reloaded.recoveryRunId, "A later actionable approval replaces recovery-only UI")
    }

    func testKnownRunRecoveryFailureKeepsRecoveryOnlyControlWithoutMessages() async throws {
        let service = ToolStatusRunStub()
        service.recoveries = [.failure(NSError(domain: "HTTP", code: 503))]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.loadIfNeeded()
        try await waitFor { model.recoveryRunId == "run" && !model.isRecoveringRun }
        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertEqual(model.runRecoveryLabel, "Run state unavailable")
        XCTAssertNil(model.pendingApproval)
        model.suspendChatObservation()
        model.resumeChatObservation()
        service.recoveries = [.failure(NSError(domain: "HTTP", code: 503))]
        model.loadIfNeeded()
        try await waitFor { model.recoveryRunId == "run" && !model.isRecoveringRun }
        service.recoveries = [.success(toolSnapshot(status: .completed))]
        model.retryRunRecovery(runId: "run")
        try await waitFor { service.recoveryCount == 3 && !model.isRecoveringRun }
        XCTAssertNil(model.recoveryRunId)
        XCTAssertEqual(service.submissions, 0)
    }

    func testPersistedAcknowledgmentDoesNotAffectAnotherConversationOrRun() async throws {
        let suite = "ToolStatusTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let receipt = RunApprovalAcknowledgment(runId: "run", approvalRequestId: "a", toolStatus: "approved",
            tools: [RunApprovalToolIdentity(toolInvocationId: "tool", contentItemId: "content")])
        defaults.set(try JSONEncoder().encode([receipt]), forKey: (try XCTUnwrap(AppConfig.accountStoragePrefix)) + "runApprovalReceipts.conversation.run")
        for (conversationId, runId) in [("other-conversation", "run"), ("conversation", "other-run")] {
            let service = ToolStatusRunStub()
            service.recoveries = [.failure(NSError(domain: "HTTP", code: 503))]
            let model = ChatViewModel(runsService: service, id: conversationId, pendingRunId: runId, runStateDefaults: defaults)
            model.messages = [ChatMessage(message: "", isUser: false, content: [toolItem("requires_approval")])]
            model.loadIfNeeded()
            try await waitFor { model.recoveryRunId != nil && !model.isRecoveringRun }
            XCTAssertEqual(model.runRecoveryLabel, "Run state unavailable")
            XCTAssertEqual(model.messages[0].toolInvocationItems[0].status, "requires_approval")
        }
    }

    func testOtherServerAndAccountReceiptsDoNotHideAnAuthoritativePendingApproval() async throws {
        try XCTSkipUnless(ServerProfile.isSelectable)
        let first = try XCTUnwrap(ServerProfile.current)
        let token = try XCTUnwrap(KeychainHelper.getFromKeychain(key: "BEARER_TOKEN"))
        let suite = "ToolStatusTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let originalPrefix = try XCTUnwrap(AppConfig.accountStoragePrefix)
        let receipt = RunApprovalAcknowledgment(runId: "run", approvalRequestId: "a", toolStatus: "approved", tools: [])
        for prefix in ["", originalPrefix] {
            defaults.set(try JSONEncoder().encode([receipt]), forKey: prefix + "runApprovalReceipts.conversation.run")
            defaults.set("stale-run", forKey: prefix + "pendingRun.conversation")
        }
        let other = try XCTUnwrap(URL(string: "https://other-" + UUID().uuidString.lowercased() + ".invalid"))
        let second = ServerProfile(issuer: other, frontend: other, api: other.appending(path: "api/v1"))
        defer {
            try? second.save()
            KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN")
            try? first.save()
            KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: token)
        }
        let otherSubject = Data(#"{"sub":"another-account"}"#.utf8).base64EncodedString()
        for (profile, credential) in [(second, token), (first, "e30." + otherSubject + ".fixture")] {
            try profile.save()
            KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: credential)
            let service = ToolStatusRunStub()
            service.recoveries = [.success(toolSnapshot(approval: toolApproval("a")))]
            let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run", runStateDefaults: defaults)
            model.loadIfNeeded()
            try await waitFor { model.pendingApproval?.approvalRequestId == "a" }
            model.suspendChatObservation()
            XCTAssertEqual(defaults.string(forKey: originalPrefix + "pendingRun.conversation"), "stale-run")
        }
    }

    func testOpenApprovalObservesOtherClientExecutionWithoutNavigation() async throws {
        let service = ToolStatusRunStub()
        let delay = ToolApprovalRefreshGate()
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("a"), content: [
            RunContentItem(type: "tool_invocation", contentItemId: "content", toolInvocationId: "tool", status: "requires_approval")]))]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run",
                                 approvalRefreshDelay: { try await delay.wait() })
        model.loadIfNeeded()
        try await waitFor { delay.continuation != nil && model.pendingApproval != nil }
        service.recoveries = [.success(toolSnapshot(content: [
            RunContentItem(type: "tool_invocation", contentItemId: "content", toolInvocationId: "tool", status: "executing")]))]
        delay.release()
        try await waitFor { service.recoveryCount == 2 && !model.isRecoveringRun }
        XCTAssertNil(model.pendingApproval)
        XCTAssertTrue(model.messages.allSatisfy { $0.pendingApproval == nil })
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).first?.toolStatusLabel, "Running")
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        XCTAssertEqual(service.submissions, 0)
        XCTAssertEqual(delay.waitCount, 1, "No approval polling after the approval is resolved")
    }

    func testOpenApprovalObservationIsRetiredOnNavigationAndLogout() async throws {
        let service = ToolStatusRunStub()
        let delay = ToolApprovalRefreshGate()
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("a")))]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run",
                                 approvalRefreshDelay: { try await delay.wait() })
        model.loadIfNeeded()
        try await waitFor { delay.continuation != nil }
        model.suspendChatObservation()
        delay.release()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(service.recoveryCount, 1)
        XCTAssertNil(model.pendingApproval)
        XCTAssertNil(model.recoveryRunId)
        model.resumeChatObservation()
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("b")))]
        model.loadIfNeeded()
        try await waitFor { delay.waitCount == 2 && delay.continuation != nil }
        XCTAssertEqual(model.pendingApproval?.approvalRequestId, "b")
        model.suspendChatObservation()
        delay.release()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(service.recoveryCount, 2)
    }

    func testOpenApprovalObservationCannotInterruptLocalSubmission() async throws {
        let service = ToolStatusRunStub()
        let delay = ToolApprovalRefreshGate()
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("a")))]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run",
                                 approvalRefreshDelay: { try await delay.wait() })
        model.loadIfNeeded()
        try await waitFor { delay.continuation != nil }
        service.holdSubmission = true
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { service.submissionContinuations["a"] != nil }
        delay.release()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(service.recoveryCount, 1)
        XCTAssertEqual(model.approvalDecisionInFlight, .approving)
        service.recoveries = [.failure(NSError(domain: "HTTP", code: 503))]
        service.finishSubmission("a")
        try await waitFor { model.approvalDecisionInFlight == nil }
        XCTAssertEqual(service.recoveryCount, 2)
        XCTAssertEqual(service.submissions, 1)
        XCTAssertEqual(model.recoveryRunId, "run")
    }

    func testSecondApprovalDoesNotInheritFirstSubmissionWhileContinuationIsOpen() async throws {
        let service = ToolStatusRunStub()
        let gate = ToolApprovalRefreshGate()
        defer { gate.release() }
        let startPending = cameraTool("start", status: "requires_approval", approval: toolApproval("a"))
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("a"), content: [startPending], messageId: "assistant-1"))]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.loadIfNeeded()
        try await waitFor { model.pendingApproval != nil }
        service.recoveries = [.success(toolSnapshot(content: [startPending], messageId: "assistant-1"))]
        service.onContinue = { _, handlers in
            await handlers.onToolInvocationUpdated?(cameraTool("start", status: "executing"))
            await handlers.onToolInvocationUpdated?(cameraTool("start", status: "completed"))
            await handlers.onToolInvocationUpdated?(cameraTool("snapshot", status: "requires_approval", approval: toolApproval("b")))
            await handlers.onMessageCompleted?("assistant-1", [cameraTool("start", status: "completed"),
                cameraTool("snapshot", status: "requires_approval", approval: toolApproval("b"))])
            await handlers.onApprovalRequired?(toolApproval("b"))
            try await gate.wait()
            throw ToolStatusTestError.offline
        }
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { gate.continuation != nil }
        XCTAssertEqual(model.pendingApproval?.approvalRequestId, "b")
        XCTAssertNil(model.approvalDecisionInFlight, "Approval B must not inherit A's Approving state during continuation")
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).map(\.status), ["completed", "requires_approval"])
        let oldHandlers = try XCTUnwrap(service.handlers)
        service.onContinue = nil
        service.holdSubmission = true
        service.recoveries = [.failure(ToolStatusTestError.offline)]
        model.decidePendingApproval(.approving, approvalRequestId: "b")
        try await waitFor { service.submissionContinuations["b"] != nil }
        gate.release()
        await oldHandlers.onApprovalRequired?(toolApproval("a"))
        await oldHandlers.onRunFailed?("old continuation failure")
        XCTAssertEqual(model.approvalDecisionInFlight, .approving)
        XCTAssertNotEqual(model.errorMessage, "old continuation failure")
        service.finishSubmission("b")
        try await waitFor { !model.isRecoveringRun && model.approvalDecisionInFlight == nil }
        XCTAssertEqual(service.submissions, 2)
        XCTAssertNil(model.pendingApproval)
    }

    func testSameRunSecondApprovalContinuationKeepsAssistantOwnershipAfterRefresh() async throws {
        let service = ToolStatusRunStub()
        let startDone = cameraTool("start", status: "completed")
        let snapshotPending = cameraTool("snapshot", status: "requires_approval", approval: toolApproval("b"))
        let intro = RunContentItem(type: "text", text: "Starting camera", contentItemId: "intro")
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("b"), content: [intro, startDone, snapshotPending], messageId: "assistant-1"))]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        let original = ChatMessage(id: "assistant-1", message: "", isUser: false,
            content: [textItem("intro")], runId: "run", backendMessageId: "assistant-1")
        model.messages = [original]
        model.loadIfNeeded()
        try await waitFor { model.pendingApproval?.approvalRequestId == "b" }
        service.recoveries = [.success(toolSnapshot(content: [intro, startDone, snapshotPending], messageId: "assistant-1"))]
        let finalText = RunContentItem(type: "text", text: "Snapshot captured", contentItemId: "final")
        let snapshotDone = cameraTool("snapshot", status: "completed")
        service.onContinue = { _, handlers in
            await handlers.onToolInvocationUpdated?(cameraTool("snapshot", status: "executing"))
            await handlers.onToolInvocationUpdated?(snapshotDone)
            await handlers.onMessageCompleted?("assistant-2", [finalText])
            return toolStreamResponse(content: [intro, startDone, snapshotDone, finalText], messageId: "assistant-2")
        }
        model.decidePendingApproval(.approving, approvalRequestId: "b")
        try await waitFor { service.submissions == 1 && model.activeRunId == nil && !model.isRecoveringRun }
        XCTAssertEqual(model.messages.map(\.backendMessageId), ["assistant-1", "assistant-2"])
        XCTAssertEqual(model.messages[0].toolInvocationItems.map(\.toolInvocationId), ["start", "snapshot"])
        XCTAssertEqual(model.messages[0].toolInvocationItems.map(\.status), ["completed", "completed"])
        XCTAssertEqual(model.messages.flatMap(\.content).filter { $0.contentItemId == "final" }.count, 1)
        let persisted = [
            ChatMessage(id: "assistant-1", message: "", isUser: false, content: [
                MessageContentItem(type: "text", text: "Starting camera", url: nil, contentItemId: "intro"),
                cameraMessageTool("start", status: "completed"), cameraMessageTool("snapshot", status: "completed")]),
            ChatMessage(id: "assistant-2", message: "", isUser: false, content: [
                MessageContentItem(type: "text", text: "Snapshot captured", url: nil, contentItemId: "final")])
        ]
        model.messages = model.mergedMessagesPreservingLiveState(persisted)
        model.messages = model.mergedMessagesPreservingLiveState(persisted)
        XCTAssertEqual(model.messages.map(\.id), ["assistant-1", "assistant-2"])
        XCTAssertEqual(model.messages.map(\.message), ["Starting camera", "Snapshot captured"])
        XCTAssertEqual(model.messages.flatMap(\.content).filter { $0.contentItemId == "final" }.count, 1)
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).count, 2)
        XCTAssertTrue(model.messages.allSatisfy { !$0.isPending && $0.pendingApproval == nil })
    }

    func testAcknowledgedPopulatedApprovalLeavesOnlyCompactStatusAndSmallRecoveryNotice() async throws {
        let service = ToolStatusRunStub()
        let approval = populatedToolApproval("a")
        let pendingTool = cameraTool("snapshot", status: "requires_approval", approval: approval)
        let pendingSnapshot = toolSnapshot(approval: approval, content: [pendingTool], messageId: "assistant-1")
        service.recoveries = [.success(pendingSnapshot)]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.loadIfNeeded()
        try await waitFor { model.pendingApproval != nil }
        service.submitError = ToolStatusTestError.offline
        service.recoveries = [.success(pendingSnapshot)]
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { service.submissions == 1 && model.approvalDecisionInFlight == nil }
        XCTAssertEqual(model.pendingApproval?.gatedToolCalls.count, 1, "Uncertain submission may restore genuinely pending controls after recovery")
        XCTAssertTrue(model.messages.flatMap(\.toolInvocationItems).contains(where: \.hasPendingToolApproval))

        service.submitError = nil
        service.holdRecovery = true
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { service.recoveryContinuation != nil }
        XCTAssertNil(model.pendingApproval)
        XCTAssertTrue(model.messages.allSatisfy { $0.pendingApproval == nil })
        XCTAssertTrue(model.messages.flatMap(\.toolInvocationItems).allSatisfy { !$0.hasPendingToolApproval && $0.pendingApproval == nil })
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).first?.toolStatusLabel, "Approved")
        service.recoveryContinuation?.resume(throwing: NSError(domain: "HTTP", code: 503))
        service.recoveryContinuation = nil
        try await waitFor { !model.isRecoveringRun && model.approvalDecisionInFlight == nil }
        XCTAssertEqual(model.recoveryRunId, "run")
        XCTAssertEqual(model.runRecoveryLabel, "Approved")
        XCTAssertTrue(model.messages.allSatisfy { $0.pendingApproval == nil })
        XCTAssertTrue(model.messages.flatMap(\.toolInvocationItems).allSatisfy { !$0.hasPendingToolApproval })
        XCTAssertEqual(service.submissions, 2)
    }

    func testFailedContinuationDoesNotRepeatSeededAssistantContent() async throws {
        let service = ToolStatusRunStub()
        let intro = RunContentItem(type: "text", text: "Starting camera", contentItemId: "intro")
        let startDone = cameraTool("start", status: "completed")
        let partial = RunContentItem(type: "text", text: "Partial response", contentItemId: "partial")
        service.recoveries = [.success(toolSnapshot(content: [intro, startDone], messageId: "assistant-1"))]
        service.onContinue = { _, handlers in
            await handlers.onMessageDelta?("Partial response", partial)
            await handlers.onMessageCompleted?("assistant-2", [partial])
            return toolStreamResponse(content: [intro, startDone, partial], messageId: "assistant-2", status: .failed)
        }
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.loadIfNeeded()
        try await waitFor { service.continuations == 1 && !model.isRecoveringRun }
        XCTAssertEqual(model.messages.map(\.backendMessageId), ["assistant-1", "assistant-2"])
        XCTAssertEqual(model.messages.map(\.message), ["Starting camera", "Partial response"])
        XCTAssertEqual(model.messages.last?.isIncomplete, true)
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).count, 1)
        XCTAssertEqual(model.messages[0].toolInvocationItems[0].status, "completed")
    }

    func testCompletedImageSurvivesFailedContinuationAndRecoveryWithoutReplay() async throws {
        let service = ToolStatusRunStub()
        let image = RunContentItem(type: "tool_invocation", contentItemId: "image-content", toolInvocationId: "image-call",
            functionName: "edit_image", status: "completed",
            displayResult: .object(["images": .array([.object(["mediaId": .string("saved-image"), "mimeType": .string("image/webp")])])]))
        service.recoveries = [.success(toolSnapshot(content: [image], messageId: "assistant-image"))]
        service.onContinue = { _, handlers in
            await handlers.onToolInvocationUpdated?(image)
            await handlers.onRunFailed?("Synthetic continuation failure")
            return toolStreamResponse(content: [image], messageId: "assistant-image", status: .failed)
        }
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run", runStateDefaults: nil)
        model.loadIfNeeded()
        try await waitFor { service.continuations == 1 && !model.isRecoveringRun }
        XCTAssertNotNil(model.errorMessage)
        XCTAssertNil(model.activeRunId)
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).flatMap(ImageResultProjection.images).map(\.mediaId), ["saved-image"])
        XCTAssertEqual(service.newRuns, 0)
        XCTAssertEqual(service.submissions, 0)

        let reopenedService = ToolStatusRunStub()
        reopenedService.recoveries = [.success(RunRecoveryResponse(runId: "run", conversationId: "conversation", status: .failed,
            statusDetail: nil, latestSequence: 9,
            partialMessage: RunRecoveryPartialMessage(messageId: "assistant-image", contentItems: [image]),
            resultMessageId: "assistant-image", errorMessage: "Synthetic continuation failure", errorCode: nil,
            errorRetryable: false, pendingApproval: nil))]
        let reopened = ChatViewModel(runsService: reopenedService, id: "conversation", pendingRunId: "run", runStateDefaults: nil)
        reopened.loadIfNeeded()
        try await waitFor { reopenedService.recoveryCount == 1 && !reopened.isRecoveringRun }
        XCTAssertEqual(reopened.errorMessage, "Synthetic continuation failure")
        XCTAssertEqual(reopened.messages.flatMap(\.toolInvocationItems).flatMap(ImageResultProjection.images).map(\.mediaId), ["saved-image"])
        XCTAssertEqual(reopenedService.continuations, 0)
        XCTAssertEqual(reopenedService.newRuns, 0)
        XCTAssertEqual(reopenedService.submissions, 0)
    }

    func testCompletedImageWithoutAssistantTextRemainsVisible() async throws {
        let service = ToolStatusRunStub()
        let image = RunContentItem(type: "tool_invocation", toolInvocationId: "image-call", functionName: "generate_image",
            status: "completed", displayResult: .object(["images": .array([.object(["mediaId": .string("saved-image")])])]))
        service.recoveries = [.success(toolSnapshot(content: [image], messageId: "assistant-image"))]
        service.streamResponse = toolStreamResponse(content: [image], messageId: "assistant-image")
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run", runStateDefaults: nil)
        model.loadIfNeeded()
        try await waitFor { service.continuations == 1 && !model.isRecoveringRun }
        let visible = model.messages.filter { !$0.isEmptySettledRunRow }
        XCTAssertEqual(visible.count, 1)
        XCTAssertEqual(visible.first?.message, "")
        XCTAssertEqual(visible.flatMap(\.toolInvocationItems).flatMap(ImageResultProjection.images).map(\.mediaId), ["saved-image"])
        XCTAssertTrue(visible.allSatisfy { !$0.isIncomplete && !$0.isPending })
        XCTAssertEqual(service.newRuns, 0)
    }

    func testAcknowledgedFailedContinuationDoesNotRenderAnEmptyRowAndPreservesLaterApproval() async throws {
        let service = ToolStatusRunStub()
        let approval = populatedToolApproval("a")
        let pendingTool = cameraTool("snapshot", status: "requires_approval", approval: approval)
        service.recoveries = [.success(toolSnapshot(approval: approval, content: [pendingTool], messageId: "assistant-1"))]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.loadIfNeeded()
        try await waitFor { model.pendingApproval != nil }
        let originalId = try XCTUnwrap(model.messages.first?.id)
        service.recoveries = [.success(toolSnapshot(content: [cameraTool("snapshot", status: "approved")], messageId: "assistant-1"))]
        service.streamError = URLError(.cannotConnectToHost)
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { service.continuations == 1 && !model.isRecoveringRun && model.approvalDecisionInFlight == nil }
        XCTAssertEqual(model.messages.count, 2, "Keep the continuation identity available for recovery")
        let placeholderId = try XCTUnwrap(model.messages.last?.id)
        XCTAssertEqual(model.messages.last?.isEmptySettledRunRow, true)
        XCTAssertEqual(model.messages.filter { !$0.isEmptySettledRunRow }.map(\.id), [originalId])
        XCTAssertEqual(model.messages.first?.toolInvocationItems.first?.toolStatusLabel, "Approved")
        XCTAssertEqual(model.recoveryRunId, "run")
        XCTAssertEqual(model.runRecoveryLabel, "Approved")

        let laterApproval = populatedToolApproval("b")
        service.recoveries = [.success(toolSnapshot(approval: laterApproval,
            content: [cameraTool("second-snapshot", status: "requires_approval", approval: laterApproval)], messageId: "assistant-2"))]
        model.retryRunRecovery(runId: "run")
        try await waitFor { model.pendingApproval?.approvalRequestId == "b" && !model.isRecoveringRun }
        XCTAssertEqual(model.messages.filter { !$0.isEmptySettledRunRow }.map(\.id), [originalId, placeholderId])
        XCTAssertEqual(model.messages.last?.pendingApproval?.approvalRequestId, "b")
        XCTAssertNil(model.decisionInFlight(for: "b"))
        XCTAssertEqual(service.submissions, 1)
    }

    private func uncertainApprovalModel(_ service: ToolStatusRunStub) async throws -> ChatViewModel {
        service.recoveries = [.success(toolSnapshot(approval: populatedToolApproval("a"),
            content: [cameraTool("snapshot", status: "requires_approval")], messageId: "assistant"))]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.loadIfNeeded()
        try await waitFor { model.pendingApproval != nil && !model.isRecoveringRun }
        service.submitError = ToolStatusTestError.offline
        service.recoveries = [.failure(ToolStatusTestError.offline)]
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        try await waitFor { model.approvalDecisionInFlight == nil && model.recoveryRunId == "run" && !model.isRecoveringRun }
        return model
    }

    func testMalformedApprovalEnvelopeBlocksChatApprovalAndKeepsRejection() async throws {
        let generic = toolApproval("a").gatedToolCalls[0]
        let missingName = RunApprovalGatedToolCall(
            providerCallId: "unknown", toolName: "", toolArgumentsHash: nil,
            summary: "Unknown tool", approvalCategory: nil, displayArguments: nil, requestedPayloadPreview: nil)
        for calls in [[], [missingName], [generic, missingName], [generic, generic], [generic]] {
            let valid = calls == [generic]
            let service = ToolStatusRunStub()
            let approval = PendingRunApproval(
                approvalRequestId: "a", checkpointId: "checkpoint", summary: "Review", status: .pending,
                createdAt: "2026-10-28T00:00:00Z", gatedToolCalls: calls, completedToolCalls: nil)
            service.recoveries = [.success(toolSnapshot(approval: approval)), .success(toolSnapshot(status: .completed))]
            let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
            model.loadIfNeeded()
            try await waitFor { model.pendingApproval != nil }
            model.decidePendingApproval(.approving, approvalRequestId: "a")
            if valid {
                try await waitFor { service.submissions == 1 && model.approvalDecisionInFlight == nil }
            } else {
                XCTAssertEqual(service.submissions, 0)
                XCTAssertNotNil(model.pendingApproval)
                model.decidePendingApproval(.rejecting, approvalRequestId: "a")
                try await waitFor { service.submissions == 1 && model.approvalDecisionInFlight == nil }
            }
            model.suspendChatObservation()
        }
    }

    func testMissingFrozenMailPreviewBlocksChatApprovalButKeepsRejectForBothProviders() async throws {
        for tool in ["gmail_send", "outlook_send"] {
            let service = ToolStatusRunStub()
            let call = RunApprovalGatedToolCall(providerCallId: "call", toolName: tool, toolArgumentsHash: "hash", summary: "Send", approvalCategory: nil,
                displayArguments: RunApprovalDisplayArguments(value: .object(["body": .string("Shortened")]), redactions: [], collapsed: []), requestedPayloadPreview: nil)
            let approval = PendingRunApproval(approvalRequestId: "a", checkpointId: "checkpoint", summary: "Send", status: .pending,
                createdAt: "2026-10-23T00:00:00Z", gatedToolCalls: [call], completedToolCalls: nil)
            service.recoveries = [.success(toolSnapshot(approval: approval))]
            let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run", runStateDefaults: nil)
            model.loadIfNeeded()
            try await waitFor { model.pendingApproval != nil }
            model.decidePendingApproval(.approving, approvalRequestId: "a")
            XCTAssertEqual(service.submissions, 0)
            model.decidePendingApproval(.rejecting, approvalRequestId: "a")
            try await waitFor { service.submissions == 1 }
        }
    }

    func testCalendarProviderMismatchBlocksChatApprovalButAllowsRejection() async throws {
        let service = ToolStatusRunStub()
        let call = RunApprovalGatedToolCall(providerCallId: "call", toolName: "google_calendar_create", toolArgumentsHash: "hash", summary: "Calendar change", approvalCategory: nil, displayArguments: nil,
            requestedPayloadPreview: .object(["provider": .string("microsoft"), "operation": .string("create"), "providerAccountId": .string("a"), "calendarId": .string("c")]))
        let approval = PendingRunApproval(approvalRequestId: "a", checkpointId: "checkpoint", summary: "Calendar change", status: .pending, createdAt: "2026-10-23T00:00:00Z", gatedToolCalls: [call], completedToolCalls: nil)
        service.recoveries = [.success(toolSnapshot(approval: approval))]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.loadIfNeeded()
        try await waitFor { model.pendingApproval != nil }
        model.decidePendingApproval(.approving, approvalRequestId: "a")
        XCTAssertEqual(service.submissions, 0)
        XCTAssertNotNil(model.pendingApproval)
        model.decidePendingApproval(.rejecting, approvalRequestId: "a")
        try await waitFor { service.submissions == 1 }
    }

    func testOrdinaryCalendarUpdateCancelAndRespondCanBeApprovedOnceForBothProviders() async throws {
        for provider in ["google", "microsoft"] {
            for operation in ["update", "cancel", "respond"] {
                let service = ToolStatusRunStub()
                let approval = calendarScopeApproval(provider: provider, operation: operation, invalid: false)
                service.recoveries = [.success(toolSnapshot(approval: approval)), .success(toolSnapshot(status: .completed))]
                let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
                model.loadIfNeeded()
                try await waitFor { model.pendingApproval != nil }
                model.decidePendingApproval(.approving, approvalRequestId: "a")
                try await waitFor { service.submissions == 1 && model.approvalDecisionInFlight == nil }
                model.decidePendingApproval(.approving, approvalRequestId: "a")
                XCTAssertEqual(service.submissions, 1, "\(provider) \(operation)")
                model.suspendChatObservation()
            }
        }
    }

    func testMismatchedRecurringScopeBlocksApprovalButKeepsExplicitRejectionForBothProviders() async throws {
        for provider in ["google", "microsoft"] {
            let service = ToolStatusRunStub()
            let approval = calendarScopeApproval(provider: provider, operation: "update", invalid: true)
            service.recoveries = [.success(toolSnapshot(approval: approval)), .success(toolSnapshot(status: .completed))]
            let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
            model.loadIfNeeded()
            try await waitFor { model.pendingApproval != nil }
            model.decidePendingApproval(.approving, approvalRequestId: "a")
            XCTAssertEqual(service.submissions, 0)
            XCTAssertNotNil(model.pendingApproval)
            model.decidePendingApproval(.rejecting, approvalRequestId: "a")
            try await waitFor { service.submissions == 1 && model.approvalDecisionInFlight == nil }
            model.suspendChatObservation()
        }
    }

    func testImpossibleTimedCalendarDatesBlockChatApprovalAndKeepRejectionForBothProviders() async throws {
        for provider in ["google", "microsoft"] {
            let service = ToolStatusRunStub()
            var payload = CalendarPreviewFixture.make(provider: provider, operation: "create")
            var changes = payload["changes"]!.objectValue!
            changes["start"] = .object(["dateTime": .string("2026-02-30T09:00:00Z"), "timeZone": .string("UTC")])
            changes["end"] = .object(["dateTime": .string("2026-03-02T10:00:00Z"), "timeZone": .string("UTC")])
            payload["changes"] = .object(changes)
            let call = RunApprovalGatedToolCall(
                providerCallId: "call", toolName: "\(provider)_calendar_create", toolArgumentsHash: "hash",
                summary: "Review", approvalCategory: nil, displayArguments: nil,
                requestedPayloadPreview: .object(payload))
            let approval = PendingRunApproval(
                approvalRequestId: "a", checkpointId: "checkpoint", summary: "Review", status: .pending,
                createdAt: "2026-10-28T00:00:00Z", gatedToolCalls: [call], completedToolCalls: nil)
            service.recoveries = [.success(toolSnapshot(approval: approval)), .success(toolSnapshot(status: .completed))]
            let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
            model.loadIfNeeded()
            try await waitFor { model.pendingApproval != nil }

            model.decidePendingApproval(.approving, approvalRequestId: "a")
            XCTAssertEqual(service.submissions, 0)
            XCTAssertNotNil(model.pendingApproval)
            model.decidePendingApproval(.rejecting, approvalRequestId: "a")
            try await waitFor { service.submissions == 1 && model.approvalDecisionInFlight == nil }
            model.suspendChatObservation()
        }
    }

    func testMalformedTimedCalendarSyntaxBlocksChatApprovalAndKeepsRejectionForBothProviders() async throws {
        for provider in ["google", "microsoft"] {
            let service = ToolStatusRunStub()
            var payload = CalendarPreviewFixture.make(provider: provider, operation: "create")
            var changes = payload["changes"]!.objectValue!
            changes["start"] = .object(["dateTime": .string("2026-11-01T09:00:00ZjunkZ"), "timeZone": .string("UTC")])
            changes["end"] = .object(["dateTime": .string("2026-11-01T10:00:00Z"), "timeZone": .string("UTC")])
            payload["changes"] = .object(changes)
            let call = RunApprovalGatedToolCall(
                providerCallId: "call", toolName: "\(provider)_calendar_create", toolArgumentsHash: "hash",
                summary: "Review", approvalCategory: nil, displayArguments: nil,
                requestedPayloadPreview: .object(payload))
            let approval = PendingRunApproval(
                approvalRequestId: "a", checkpointId: "checkpoint", summary: "Review", status: .pending,
                createdAt: "2026-10-28T00:00:00Z", gatedToolCalls: [call], completedToolCalls: nil)
            service.recoveries = [.success(toolSnapshot(approval: approval)), .success(toolSnapshot(status: .completed))]
            let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
            model.loadIfNeeded()
            try await waitFor { model.pendingApproval != nil }

            model.decidePendingApproval(.approving, approvalRequestId: "a")
            XCTAssertEqual(service.submissions, 0)
            XCTAssertNotNil(model.pendingApproval)
            model.decidePendingApproval(.rejecting, approvalRequestId: "a")
            try await waitFor { service.submissions == 1 && model.approvalDecisionInFlight == nil }
            model.suspendChatObservation()
        }
    }

    func testIncompleteCalendarPreviewsCannotSubmitChatApprovalButCanBeRejected() async throws {
        for provider in ["google", "microsoft"] {
            for operation in ["create", "update", "cancel", "respond"] {
                let service = ToolStatusRunStub()
                var payload = CalendarPreviewFixture.make(provider: provider, operation: operation)
                payload.removeValue(forKey: "digest")
                let call = RunApprovalGatedToolCall(providerCallId: "call", toolName: "\(provider)_calendar_\(operation)", toolArgumentsHash: "hash", summary: "Review", approvalCategory: nil, displayArguments: RunApprovalDisplayArguments(value: .object(CalendarPreviewFixture.make(provider: provider, operation: operation)), redactions: [], collapsed: []), requestedPayloadPreview: .object(payload))
                let approval = PendingRunApproval(approvalRequestId: "a", checkpointId: "checkpoint", summary: "Review", status: .pending, createdAt: "2026-10-25T00:00:00Z", gatedToolCalls: [call], completedToolCalls: nil)
                service.recoveries = [.success(toolSnapshot(approval: approval)), .success(toolSnapshot(status: .completed))]
                let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
                model.loadIfNeeded()
                try await waitFor { model.pendingApproval != nil }
                model.decidePendingApproval(.approving, approvalRequestId: "a")
                XCTAssertEqual(service.submissions, 0)
                XCTAssertNotNil(model.pendingApproval)
                model.decidePendingApproval(.rejecting, approvalRequestId: "a")
                try await waitFor { service.submissions == 1 && model.approvalDecisionInFlight == nil }
                model.suspendChatObservation()
            }
        }
    }

    private func calendarScopeApproval(provider: String, operation: String, invalid: Bool) -> PendingRunApproval {
        var value = CalendarPreviewFixture.make(provider: provider, operation: operation)
        if invalid {
            var before = value["before"]!.objectValue!
            before["recurringEventId"] = .string("series-parent")
            value["before"] = .object(before)
            value["occurrenceScope"] = .string("series")
        }
        let call = RunApprovalGatedToolCall(providerCallId: "call", toolName: "\(provider)_calendar_\(operation)", toolArgumentsHash: "hash", summary: "Review", approvalCategory: nil, displayArguments: nil, requestedPayloadPreview: .object(value))
        return PendingRunApproval(approvalRequestId: "a", checkpointId: "checkpoint", summary: "Review", status: .pending, createdAt: "2026-10-25T00:00:00Z", gatedToolCalls: [call], completedToolCalls: nil)
    }

    private func waitingModel(_ service: ToolStatusRunStub) async throws -> ChatViewModel {
        service.recoveries = [.success(toolSnapshot(approval: toolApproval("a")))]
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.loadIfNeeded()
        try await waitFor { model.pendingApproval != nil }
        return model
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<1000 {
            if predicate() { return }
            await Task.yield()
        }
        XCTFail("Timed out waiting for state")
        throw ToolStatusTestError.offline
    }
}

/// Synthetic backend-shaped payloads shared by Calendar policy and admission tests.
enum CalendarPreviewFixture {
    static let start: JSONValue = .object(["dateTime": .string("2026-11-01T09:00:00-05:00"), "timeZone": .string("America/New_York")])
    static let end: JSONValue = .object(["dateTime": .string("2026-11-01T10:00:00-05:00"), "timeZone": .string("America/New_York")])
    static var before: [String: JSONValue] {
        ["id": .string("event"), "calendarId": .string("calendar"), "version": .string("version"),
         "title": .string("Original event"), "start": start, "end": end, "attendees": .array([])]
    }
    static func make(provider: String, operation: String = "update") -> [String: JSONValue] {
        var changes: [String: JSONValue] = [:]
        if operation == "create" { changes = ["summary": .string("Synthetic event"), "start": start, "end": end] }
        if operation == "update" { changes = ["summary": .string("Updated event")] }
        if operation == "respond" { changes = ["responseStatus": .string("accepted")] }
        var value: [String: JSONValue] = ["provider": .string(provider), "operation": .string(operation),
            "providerAccountId": .string("account"), "accountEmail": .string("owner@example.test"),
            "calendarId": .string("calendar"), "calendarName": .string("Synthetic calendar"),
            "digest": .string(String(repeating: "a", count: 64)), "sendUpdates": .string("all"), "changes": .object(changes)]
        if operation != "create" {
            value["eventId"] = .string("event")
            value["expectedVersion"] = .string("version")
            value["before"] = .object(before)
        }
        return value
    }
}

private final class MediaDraftConversationTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing conversation URL") }
        XCTAssertEqual(url.path, "/api/v1/conversations")
        XCTAssertEqual(request.httpMethod, "POST")
        let input = request.httpBodyStream ?? InputStream(data: request.httpBody ?? Data())
        input.open()
        defer { input.close() }
        let body = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any]
        let expectedModel = url.host == "media.test" ? "both" : "video"
        let expectedTitle = expectedModel == "both" ? "Draft" : "Video attachment"
        XCTAssertEqual(body?["title"] as? String, expectedTitle)
        XCTAssertEqual(body?["model"] as? String, expectedModel)
        let response = HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        do {
            let data = try JSONEncoder().encode(["id": "chat", "title": expectedTitle, "model": expectedModel])
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

private final class ChatModelUpdateTransport: URLProtocol {
    @MainActor static var beforeSuccessfulReply: (() -> Void)?
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return XCTFail("Missing model request URL") }
        XCTAssertEqual(request.httpMethod, "PATCH")
        let status = url.path == "/api/v1/conversations/chat/model" ? 200 : 409
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        Task { @MainActor in
            if status == 200 { Self.beforeSuccessfulReply?() }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{}".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

@MainActor
final class ToolStatusRunStub: RunServing {
    var lastTools: [String] = []
    var activeRuns: [Result<RunDTO?, Error>] = []
    var discoveryConversations: [String] = []
    var discoveryCompletions = 0
    var holdDiscovery = false
    var discoveryContinuation: CheckedContinuation<RunDTO?, Error>?
    var newRuns = 0
    var lastContent: [RunContentItem] = []
    var lastVideoOptions: VideoUnderstandingOptions?
    var lastAudioOptions: AudioUnderstandingOptions?
    var lastFastMode: Bool?
    var recoveries: [Result<RunRecoveryResponse, Error>] = []
    var recoveryCount = 0
    var recoveryCompletions = 0
    var submissions = 0
    var submitError: Error?
    var holdSubmission = false
    var submissionCompletions = 0
    var submissionContinuations: [String: CheckedContinuation<Void, Error>] = [:]
    var holdCancellation = false
    var cancelError: Error?
    var cancellationCompletions = 0
    var cancellationContinuation: CheckedContinuation<Void, Error>?
    var handlers: RunStreamHandlers?
    var continuations = 0
    var streamError: Error = ToolStatusTestError.offline
    var streamResponse: RunChatStreamResponse?
    var onSend: (@MainActor (RunStreamHandlers) async throws -> RunChatStreamResponse)?
    var onContinue: (@MainActor (RunRecoveryResponse, RunStreamHandlers) async throws -> RunChatStreamResponse)?
    var nextStreamApproval: PendingRunApproval?
    var holdRecovery = false
    var recoveryContinuation: CheckedContinuation<RunRecoveryResponse, Error>?

    func findLatestActiveRun(conversationId: String) async throws -> RunDTO? {
        discoveryConversations.append(conversationId)
        defer { discoveryCompletions += 1 }
        if holdDiscovery { return try await withCheckedThrowingContinuation { discoveryContinuation = $0 } }
        guard !activeRuns.isEmpty else { return nil }
        return try activeRuns.removeFirst().get()
    }
    func finishDiscovery(_ run: RunDTO?) {
        let continuation = discoveryContinuation
        discoveryContinuation = nil
        continuation?.resume(returning: run)
    }
    func getRunRecovery(_: String) async throws -> RunRecoveryResponse {
        recoveryCount += 1
        defer { recoveryCompletions += 1 }
        if holdRecovery { return try await withCheckedThrowingContinuation { recoveryContinuation = $0 } }
        guard !recoveries.isEmpty else { throw ToolStatusTestError.offline }
        return try recoveries.removeFirst().get()
    }
    func approveRunApproval(_: String, approvalRequestId: String) async throws {
        submissions += 1
        defer { submissionCompletions += 1 }
        if holdSubmission {
            try await withCheckedThrowingContinuation { submissionContinuations[approvalRequestId] = $0 }
        }
        if let submitError { throw submitError }
    }
    func finishSubmission(_ approvalId: String) {
        submissionContinuations.removeValue(forKey: approvalId)?.resume()
    }
    func rejectRunApproval(_ runId: String, approvalRequestId: String) async throws {
        try await approveRunApproval(runId, approvalRequestId: approvalRequestId)
    }
    func cancelRun(_: String) async throws {
        defer { cancellationCompletions += 1 }
        if holdCancellation {
            try await withCheckedThrowingContinuation { cancellationContinuation = $0 }
        }
        if let cancelError { throw cancelError }
    }
    func continueRunFromRecovery(snapshot: RunRecoveryResponse, handlers: RunStreamHandlers) async throws -> RunChatStreamResponse {
        continuations += 1
        self.handlers = handlers
        if let onContinue { return try await onContinue(snapshot, handlers) }
        if let nextStreamApproval { await handlers.onApprovalRequired?(nextStreamApproval) }
        if let streamResponse {
            if streamResponse.finalStatus == .cancelled { await handlers.onRunCancelled?() }
            return streamResponse
        }
        throw streamError
    }
    func sendMessageWithRunStream(message _: String, conversationId _: String, options: SendRunChatMessageOptions, handlers: RunStreamHandlers) async throws -> RunChatStreamResponse {
        newRuns += 1
        lastTools = options.tools
        lastContent = options.images
        lastVideoOptions = options.videoUnderstanding
        lastAudioOptions = options.audioUnderstanding
        lastFastMode = options.fastMode
        self.handlers = handlers
        if let onSend { return try await onSend(handlers) }
        throw ToolStatusTestError.offline
    }
}

private enum ToolStatusTestError: Error { case offline }

private func toolRun(id: String = "run", conversationId: String = "conversation", status: RunStatus = .running) throws -> RunDTO {
    let data = try JSONSerialization.data(withJSONObject: ["id": id, "conversationId": conversationId, "status": status.rawValue])
    return try JSONDecoder().decode(RunDTO.self, from: data)
}

final class RunDiscoveryServiceTests: ConfiguredServerTestCase {
    func testConflictingPartialRecoveryRetainsOnlyTheMatchingAccumulatedSources() async throws {
        let retainedJSON = savedWebSourcesJSON.replacingOccurrences(of: "other", with: "retained-b")
        let retained = try JSONDecoder().decode(MessageWebSources.self, from: Data(retainedJSON.utf8))

        for initialId in ["saved-a", "saved-b"] {
            let initial = try JSONDecoder().decode(RunRecoveryResponse.self, from: Data(
                "{\"runId\":\"run\",\"conversationId\":\"conversation\",\"status\":\"running\",\"latestSequence\":0,\"resultMessageId\":\"\(initialId)\",\"partialMessage\":{\"messageId\":\"\(initialId)\",\"contentItems\":[],\"webSources\":\(retainedJSON)}}".utf8))
            let recovery = "{\"runId\":\"run\",\"conversationId\":\"conversation\",\"status\":\"failed\",\"latestSequence\":9,\"resultMessageId\":\"saved-b\",\"partialMessage\":{\"messageId\":\"saved-a\",\"contentItems\":[],\"webSources\":\(savedWebSourcesJSON)}}"
            let service = makeService { request in
                if request.url?.path.hasSuffix("/events") == true { return (200, Data()) }
                return (200, Data(recovery.utf8))
            }
            let response = try await service.continueRunFromRecovery(snapshot: initial, handlers: .init())

            XCTAssertEqual(response.resultMessageId, "saved-b")
            XCTAssertEqual(response.webSources, initialId == "saved-b" ? retained : nil)
        }
    }

    func testInitialRecoverySeedsSourcesOnlyForItsMatchingSavedMessage() async throws {
        let sources = try JSONDecoder().decode(MessageWebSources.self, from: Data(savedWebSourcesJSON.utf8))

        for canonical in [false, true] {
            for partialId in ["saved-a", "saved-b"] {
                let initial = try JSONDecoder().decode(RunRecoveryResponse.self, from: Data(
                    "{\"runId\":\"run\",\"conversationId\":\"conversation\",\"status\":\"running\",\"latestSequence\":0,\"resultMessageId\":\"saved-b\",\"partialMessage\":{\"messageId\":\"\(partialId)\",\"contentItems\":[],\"webSources\":\(savedWebSourcesJSON)}}".utf8))
                let message = #"{"id":"saved-b","role":"assistant","content":[{"type":"text","text":"Answer B"}]}"#
                let completion = canonical ? ",\"message\":\(message)" : ""
                let wire = "id: 1\nevent: run.completed\ndata: {\"runId\":\"run\",\"resultMessageId\":\"saved-b\"\(completion)}\n\n"
                let service = makeService { request in
                    if request.url?.path.hasSuffix("/events") == true { return (200, Data(wire.utf8)) }
                    return (200, Data("{\"runId\":\"run\",\"status\":\"completed\",\"message\":\(message)}".utf8))
                }
                let response = try await service.continueRunFromRecovery(snapshot: initial, handlers: .init())

                XCTAssertEqual(response.resultMessageId, "saved-b")
                XCTAssertEqual(response.webSources, partialId == "saved-b" ? sources : nil)
            }
        }
    }

    func testPolledRecoveryDoesNotTransferSourcesToAnotherSavedMessage() async throws {
        let initial = try JSONDecoder().decode(RunRecoveryResponse.self, from: Data(
            "{\"runId\":\"run\",\"conversationId\":\"conversation\",\"status\":\"running\",\"latestSequence\":0,\"partialMessage\":{\"messageId\":\"previous\",\"contentItems\":[],\"webSources\":\(savedWebSourcesJSON)}}".utf8))
        let next = #"{"runId":"run","conversationId":"conversation","status":"failed","latestSequence":9,"partialMessage":{"messageId":"next","contentItems":[{"type":"text","text":"New answer"}]}}"#
        let service = makeService { request in
            if request.url?.path.hasSuffix("/events") == true { return (200, Data()) }
            return (200, Data(next.utf8))
        }

        let response = try await service.continueRunFromRecovery(snapshot: initial, handlers: .init())

        XCTAssertEqual(response.resultMessageId, "next")
        XCTAssertNil(response.webSources)
    }

    func testConversationSourcesFollowSavedAssistantIdentityAcrossStreamCompletion() async throws {
        for target in ["saved", "other"] {
            let snapshot = try JSONDecoder().decode(RunRecoveryResponse.self, from: Data(
                #"{"runId":"run","conversationId":"conversation","status":"running","latestSequence":0}"#.utf8))
            let stream = """
            id: 1
            event: message.completed
            data: {"message":{"id":"saved","role":"assistant","content":"Draft","conversationSources":[{"conversationId":"prior","messageId":"citation","title":"First"}]}}

            id: 2
            event: run.completed
            data: {"runId":"run","resultMessageId":"\(target)","message":{"id":"\(target)","role":"assistant","content":"Answer"}}


            """
            let service = makeService { request in
                XCTAssertTrue(request.url?.path.hasSuffix("/events") == true)
                return (200, Data(stream.utf8))
            }
            let response = try await service.continueRunFromRecovery(snapshot: snapshot, handlers: .init())
            XCTAssertEqual(response.conversationSources?.first?.messageId, target == "saved" ? "citation" : nil)
            XCTAssertNil(response.webSources)
        }
    }

    func testLegacyTerminalResultCannotInheritAnotherMessagesSources() async throws {
        let initial = try JSONDecoder().decode(RunRecoveryResponse.self, from: Data(
            "{\"runId\":\"run\",\"conversationId\":\"conversation\",\"status\":\"running\",\"latestSequence\":0,\"partialMessage\":{\"messageId\":\"previous\",\"contentItems\":[],\"webSources\":\(savedWebSourcesJSON)}}".utf8))
        let wire = "id: 1\nevent: run.completed\ndata: {\"runId\":\"run\",\"resultMessageId\":\"next\"}\n\n"
        let service = makeService { request in
            if request.url?.path.hasSuffix("/events") == true { return (200, Data(wire.utf8)) }
            return (200, Data(#"{"runId":"run","status":"completed","message":{"id":"next","role":"assistant","content":[{"type":"text","text":"Independent answer"}]}}"#.utf8))
        }

        let response = try await service.continueRunFromRecovery(snapshot: initial, handlers: .init())

        XCTAssertEqual(response.resultMessageId, "next")
        XCTAssertNil(response.webSources)
        XCTAssertEqual(response.text, "Independent answer")
    }

    func testSavedSourcesDoNotTransferToAnotherMessageInTheSameRun() async throws {
        let snapshot = try JSONDecoder().decode(RunRecoveryResponse.self, from: Data(
            "{\"runId\":\"run\",\"conversationId\":\"conversation\",\"status\":\"running\",\"latestSequence\":0,\"partialMessage\":{\"messageId\":\"previous\",\"contentItems\":[],\"webSources\":\(savedWebSourcesJSON)}}".utf8))
        let wire = "id: 1\nevent: run.completed\ndata: {\"runId\":\"run\",\"resultMessageId\":\"next\",\"message\":{\"id\":\"next\",\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"Independent answer\"}]}}\n\n"
        let service = makeService { request in

            XCTAssertTrue(request.url?.path.hasSuffix("/events") == true)
            return (200, Data(wire.utf8))
        }
        let response = try await service.continueRunFromRecovery(snapshot: snapshot, handlers: .init())

        XCTAssertEqual(response.resultMessageId, "next")
        XCTAssertNil(response.webSources)
    }

    func testIncompleteOrMismatchedCompletionFetchesSavedReply() async throws {
        for partial in [
            #"{"role":"assistant","content":[]}"#,
            #"{"id":"saved","role":"assistant"}"#,
            #"{"id":"another","role":"assistant","content":[]}"#,
            #"{"id":"saved","role":"user","content":[]}"#
        ] {
            let wire = "event: run.completed\ndata: {\"runId\":\"run\",\"resultMessageId\":\"saved\",\"message\":\(partial)}\n\n"
            let result = #"{"runId":"run","status":"completed","message":{"id":"saved","role":"assistant","content":"Canonical reply"}}"#
            let service = makeService { request in
                if request.url?.path.hasSuffix("/events") == true { return (200, Data(wire.utf8)) }
                XCTAssertTrue(request.url?.path.hasSuffix("/result") == true)
                return (200, Data(result.utf8))
            }
            let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(sequence: 0), handlers: .init())
            XCTAssertEqual(response.resultMessageId, "saved")
            XCTAssertEqual(response.text, "Canonical reply")
        }
    }

    func testSourceURLAndTitleSurviveSSEFieldNamesInsidePayload() async throws {
        let sources = savedWebSourcesJSON.replacingOccurrences(of: "other.example/page", with: "other.example/metadata:notes")
            .replacingOccurrences(of: "Other page", with: "Metadata: notes")
        let wire = "event: run.completed\ndata: {\"runId\":\"run\",\"message\":{\"id\":\"saved\",\"role\":\"assistant\",\"content\":[],\"webSources\":\(sources)}}\n\n"
        let service = makeService { _ in (200, Data(wire.utf8)) }
        let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(sequence: 0), handlers: .init())
        let source = try XCTUnwrap(response.webSources?.entries.first)
        XCTAssertEqual(source.url, "https://other.example/metadata:notes")
        XCTAssertEqual(source.title, "Metadata: notes")
    }

    func testAuthoritativeCompletionReplacesUnfinishedProgressAndReasoning() async throws {
        let wire = """
        id: 1
        event: message.intermediate.delta
        data: {"delta":"Searching", "contentItemId":"progress"}

        id: 2
        event: message.reasoning_text.delta
        data: {"delta":"Partial reasoning"}

        id: 3
        event: run.completed
        data: {"runId":"run","resultMessageId":"saved","message":{"id":"saved","role":"assistant","content":[{"type":"intermediate_text","contentItemId":"progress","text":"Searching complete."},{"type":"reasoning_text","text":"Saved reasoning."},{"type":"text","text":"Saved answer"}]}}

        """
        let service = makeService { request in
            XCTAssertTrue(request.url?.path.hasSuffix("/events") == true)
            return (200, Data(wire.utf8))
        }
        let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(sequence: 0), handlers: .init())

        XCTAssertEqual(response.content.filter { $0.type == "intermediate_text" }.map(\.text), ["Searching complete."])
        XCTAssertEqual(response.content.filter { $0.type == "reasoning_text" }.map(\.text), ["Saved reasoning."])
        XCTAssertTrue(response.reasoningText.isEmpty)
        XCTAssertEqual(response.text, "Saved answer")
    }

    func testAuthoritativeCompletionAdoptsSavedSourcesAfterProvisionalMessage() async throws {
        var resultRequests = 0
        let provisional = "id: 1\nevent: message.completed\ndata: {\"message\":{\"id\":\"saved\",\"content\":[{\"type\":\"text\",\"text\":\"Draft\"}]}}\n\n"
        let canonical = "id: 2\nevent: run.completed\ndata: {\"runId\":\"run\",\"resultMessageId\":\"saved\",\"message\":{\"id\":\"saved\",\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"Saved answer\"}],\"webSources\":\(savedWebSourcesJSON)}}\n\n"
        let service = makeService { request in
            if request.url?.path.hasSuffix("/events") == true { return (200, Data((provisional + canonical).utf8)) }
            resultRequests += 1
            throw ToolStatusTestError.offline
        }
        let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(sequence: 0), handlers: .init())

        XCTAssertEqual(response.text, "Saved answer")
        XCTAssertEqual(response.resultMessageId, "saved")
        XCTAssertEqual(response.webSources?.viewableEntries.map(\.sourceRef), ["cited", "other"])
        XCTAssertEqual(response.result?.message?.webSources, response.webSources)
        XCTAssertEqual(resultRequests, 0)
    }

    func testFailedRecoveryKeepsSavedSourceOnlyMetadata() async throws {
        let recoveryJSON = "{\"runId\":\"run\",\"conversationId\":\"conversation\",\"status\":\"failed\",\"latestSequence\":8,\"partialMessage\":{\"messageId\":\"saved\",\"contentItems\":[],\"webSources\":\(savedWebSourcesJSON)}}"
        let service = makeService { request in
            if request.url?.path.hasSuffix("/events") == true { return (200, Data()) }
            return (200, Data(recoveryJSON.utf8))
        }
        let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(), handlers: .init())

        XCTAssertEqual(response.finalStatus, .failed)
        XCTAssertTrue(response.content.isEmpty)
        XCTAssertEqual(response.webSources?.entries.count, 2)
    }

    func testStatusHistoryUsesAuthorizedConversationFilterAndLatest200Limit() async throws {
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/runs")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(query.first(where: { $0.name == "conversationId" })?.value, "conversation")
            XCTAssertEqual(query.first(where: { $0.name == "limit" })?.value, "200")
            let runs = [try toolRun(status: .completed), try toolRun(id: "foreign", conversationId: "other")]
            let data = try JSONSerialization.data(withJSONObject: ["runs": runs.map {
                ["id": $0.id, "conversationId": $0.conversationId, "status": $0.status.rawValue]
            }])
            return (200, data)
        }
        let runs = try await service.listConversationRuns(conversationId: "conversation")
        XCTAssertEqual(runs.map(\.id), ["run"])
    }

    #if canImport(UIKit)
    private var oldToken: String?
    override func setUp() {
        super.setUp()
        oldToken = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN")
        KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "isolated-run-discovery-token")
    }
    override func tearDown() {
        RunDiscoveryURLProtocol.handler = nil
        if let oldToken { KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: oldToken) }
        else { KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN") }
        super.tearDown()
    }
    #endif

    func testSSEMalformedApprovalCallsRemainVisibleAndCannotApprove() async throws {
        let generic: JSONValue = .object([
            "providerCallId": .string("generic"), "toolName": .string("calculator"), "summary": .string("Calculate")
        ])
        let cases: [(JSONValue?, Bool, Int)] = [
            (nil, false, 0), (.null, false, 0), (.array([]), false, 0), (.string("[]"), false, 0),
            (.object(["value": .array([generic])]), false, 0), (.array([.null]), false, 1),
            (.array([.object(["value": generic])]), false, 1),
            (.array([generic, .null]), false, 2),
            (.array([.object(["providerCallId": .string("unknown"), "summary": .string("Unknown")])]), false, 1),
            (.array([.object(["providerCallId": .string("unknown"), "toolName": .string(" \n"), "summary": .string("Unknown")])]), false, 1),
            (.array([.object(["providerCallId": .string("unknown"), "toolName": .string(" gmail_send "), "summary": .string("Unknown")])]), false, 1),
            (.array([generic, generic]), false, 2), (.array([generic]), true, 1)
        ]
        for (calls, valid, count) in cases {
            var payload: [String: JSONValue] = [
                "approvalRequestId": .string("a"), "checkpointId": .string("checkpoint"), "summary": .string("Review")
            ]
            payload["gatedToolCalls"] = calls
            let json = String(data: try JSONEncoder().encode(JSONValue.object(payload)), encoding: .utf8)!
            let service = makeService { _ in
                (200, Data("id: 6\nevent: approval.required\ndata: \(json)\n\n".utf8))
            }
            var observed: PendingRunApproval?
            let response = try await service.continueRunFromRecovery(
                snapshot: toolSnapshot(), handlers: RunStreamHandlers(onApprovalRequired: { observed = $0 }))
            XCTAssertEqual(response.finalStatus, .waitingForApproval)
            XCTAssertEqual(observed?.approvalRequestId, "a", "Malformed details must retain an identifiable Reject action")
            XCTAssertEqual(observed?.gatedToolCalls.count, count)
            XCTAssertEqual(observed?.approvalPreviewError == nil, valid)
        }
    }

    func testBudgetAndRecoveryEventsPauseWithoutFailureOrRepeatingExecution() async throws {
        for (event, detail) in [("run.waiting_for_budget", "waiting_for_budget"), ("run.recovery_required", "waiting_for_recovery")] {
            var paths: [String] = []
            let service = makeService { request in
                paths.append(request.url!.path)
                XCTAssertEqual(request.httpMethod, "GET")
                return (200, Data("id: 6\nevent: \(event)\ndata: {\"runId\":\"run\"}\n\n".utf8))
            }
            var observed: RunExecutionPause?
            var failed = false
            let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(), handlers: RunStreamHandlers(
                onRunFailed: { _ in failed = true }, onRunPaused: { observed = $0 }))
            XCTAssertEqual(response.finalStatus, .paused)
            XCTAssertEqual(response.pause?.statusDetail, detail)
            XCTAssertEqual(observed?.runId, "run")
            XCTAssertFalse(failed)
            XCTAssertEqual(paths, ["/api/v1/runs/run/events"])
        }
    }

    func testBudgetPausedRecoveryRetainsOnlyMatchingSourceSnapshot() async throws {
        let service = makeService { _ in XCTFail("Paused recovery must not dispatch network work"); return (500, Data()) }
        for messageId in ["saved", "different"] {
            let json = "{\"runId\":\"run\",\"conversationId\":\"conversation\",\"status\":\"running\",\"statusDetail\":\"waiting_for_budget\",\"latestSequence\":4,\"resultMessageId\":\"\(messageId)\",\"partialMessage\":{\"messageId\":\"saved\",\"contentItems\":[],\"webSources\":\(savedWebSourcesJSON)}}"
            let snapshot = try JSONDecoder().decode(RunRecoveryResponse.self, from: Data(json.utf8))
            let response = try await service.continueRunFromRecovery(snapshot: snapshot)
            XCTAssertEqual(response.finalStatus, .paused)
            XCTAssertEqual(response.pause?.statusDetail, "waiting_for_budget")
            XCTAssertEqual(response.webSources?.entries.count, messageId == "saved" ? 2 : nil)
        }
    }

    func testAlreadyBudgetPausedSnapshotDoesNotOpenAnotherStream() async throws {
        let service = makeService { _ in XCTFail("Paused recovery must not dispatch network work"); return (500, Data()) }
        var snapshot = toolSnapshot()
        snapshot = RunRecoveryResponse(runId: snapshot.runId, conversationId: snapshot.conversationId, status: .running,
            statusDetail: "waiting_for_budget", latestSequence: snapshot.latestSequence,
            partialMessage: snapshot.partialMessage, resultMessageId: snapshot.resultMessageId,
            errorMessage: nil, errorCode: "tool_round_limit_exceeded", errorRetryable: false, pendingApproval: nil)
        let response = try await service.continueRunFromRecovery(snapshot: snapshot)
        XCTAssertEqual(response.finalStatus, .paused)
        XCTAssertEqual(response.runId, "run")
    }

    func testExecutionExtensionEncodingPreservesExplicitUnlimitedAndOmittedDeadline() throws {
        let input = RunPolicyExtension(idempotencyKey: "same-operation", expectedRevision: 3,
            limits: ["maxToolCallRounds": .null])
        let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(input)) as! [String: Any]
        let limits = payload["limits"] as! [String: Any]
        XCTAssertTrue(limits["maxToolCallRounds"] is NSNull)
        XCTAssertNil(limits["deadlineAt"])
        XCTAssertEqual(payload["idempotencyKey"] as? String, "same-operation")
        XCTAssertEqual(payload["expectedRevision"] as? Int, 3)
    }

    func testExecutionStatusDecodesTheBackendPolicyAndBudgetContract() throws {
        let data = Data("""
            {"runId":"run","consumedToolRounds":12,"compactions":1,"recoveryRequired":false,"budgetRequired":true,
             "policyRevision":3,"uncertainToolCallIds":[],"settings":{"version":1,"durable":true,"budget":{"maxRequests":null}}}
            """.utf8)
        let value = try JSONDecoder().decode(RunExecutionStatus.self, from: data)
        XCTAssertEqual(value.consumedToolRounds, 12)
        XCTAssertEqual(value.policyRevision, 3)
        XCTAssertEqual(value.budgetRequired, true)
        XCTAssertEqual(value.settings?.budget?["maxRequests"], .null)
    }

    func testExhaustedSSEPollingForwardsProgressAndFindsLaterApproval() async throws {
        var eventRequests = 0
        var recoveryRequests = 0
        var terminalOnlyRequests = 0
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET", "Fallback may not submit approval or create execution")
            switch request.url?.path {
            case "/api/v1/runs/run/events": eventRequests += 1; return (200, Data())
            case "/api/v1/runs/run/recovery":
                recoveryRequests += 1
                if recoveryRequests <= 3 { return (200, try JSONEncoder().encode(toolSnapshot())) }
                if recoveryRequests == 4 {
                    return (200, try JSONEncoder().encode(toolSnapshot(content: [cameraTool("first", status: "executing")], sequence: 6)))
                }
                return (200, try JSONEncoder().encode(toolSnapshot(approval: populatedToolApproval("next", toolId: "second"),
                    content: [cameraTool("first", status: "completed"), cameraTool("second", status: "requires_approval")], sequence: 7)))
            case "/api/v1/runs/run":
                terminalOnlyRequests += 1
                return (200, try JSONEncoder().encode(toolRun(status: .completed)))
            case "/api/v1/runs/run/result": return (200, terminalToolResult())
            default: throw ToolStatusTestError.offline
            }
        }
        let progress = await ToolProgressRecorder()
        let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(content: [cameraTool("first", status: "approved")]),
            handlers: RunStreamHandlers(onToolInvocationUpdated: { item in progress.statuses.append(item.status ?? "") },
                onApprovalRequired: { approval in progress.approvals.append(approval.approvalRequestId) }))
        let statuses = await progress.statuses
        let approvals = await progress.approvals
        XCTAssertEqual(eventRequests, 3)
        XCTAssertEqual(recoveryRequests, 5)
        XCTAssertEqual(terminalOnlyRequests, 0)
        XCTAssertEqual(statuses, ["executing", "completed", "requires_approval"])
        XCTAssertEqual(approvals, ["next"])
        XCTAssertEqual(response.finalStatus, .waitingForApproval)
        XCTAssertEqual(response.pendingApproval?.approvalRequestId, "next")
        XCTAssertEqual(response.content.map(\.toolInvocationId), ["first", "second"])
    }

    func testExhaustedSSEPollingForwardsTerminalFailureContent() async throws {
        var recoveryRequests = 0
        var terminalOnlyRequests = 0
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET")
            switch request.url?.path {
            case "/api/v1/runs/run/events": return (200, Data())
            case "/api/v1/runs/run/recovery":
                recoveryRequests += 1
                let snapshot = recoveryRequests <= 3 ? toolSnapshot() : toolSnapshot(status: .failed,
                    content: [cameraTool("snapshot", status: "failed")], sequence: 6)
                return (200, try JSONEncoder().encode(snapshot))
            case "/api/v1/runs/run":
                terminalOnlyRequests += 1
                return (200, try JSONEncoder().encode(toolRun(status: .failed)))
            default: throw ToolStatusTestError.offline
            }
        }
        let progress = await ToolProgressRecorder()
        let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(content: [cameraTool("snapshot", status: "executing")]),
            handlers: RunStreamHandlers(onToolInvocationUpdated: { item in progress.statuses.append(item.status ?? "") },
                onRunFailed: { _ in progress.failed += 1 }))
        let statuses = await progress.statuses
        let failures = await progress.failed
        XCTAssertEqual(terminalOnlyRequests, 0)
        XCTAssertEqual(statuses, ["failed"])
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(response.finalStatus, .failed)
        XCTAssertEqual(response.content.first?.status, "failed")
    }

    func testRecoveryPollingAcceptsLowerSequencePendingApprovalWithoutLosingContent() async throws {
        for sequence in [0, 3] {
            var recoveryRequests = 0
            let service = makeService { request in
                XCTAssertEqual(request.httpMethod, "GET", "Recovery must not execute or submit approval")
                if request.url?.path == "/api/v1/runs/run/events" { return (200, Data()) }
                XCTAssertEqual(request.url?.path, "/api/v1/runs/run/recovery")
                recoveryRequests += 1
                guard recoveryRequests <= 4 else { throw ToolStatusTestError.offline }
                let snapshot = recoveryRequests <= 3 ? toolSnapshot() : toolSnapshot(
                    approval: populatedToolApproval("next", toolId: "next-tool"),
                    content: sequence == 0 ? [] : [RunContentItem(type: "text", text: "Older text", contentItemId: "text")],
                    sequence: sequence)
                return (200, try JSONEncoder().encode(snapshot))
            }
            let progress = await ToolProgressRecorder()
            let seed = [cameraTool("snapshot", status: "completed"),
                        RunContentItem(type: "text", text: "Keep streamed text", contentItemId: "text")]
            let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(content: seed),
                handlers: RunStreamHandlers(onApprovalRequired: { progress.approvals.append($0.approvalRequestId) }))
            let approvals = await progress.approvals
            XCTAssertEqual(recoveryRequests, 4)
            XCTAssertEqual(approvals, ["next"])
            XCTAssertEqual(response.finalStatus, .waitingForApproval)
            XCTAssertEqual(response.pendingApproval?.approvalRequestId, "next")
            XCTAssertEqual(response.content, seed)
        }
    }

    func testOlderRecoveryToolUpdatesKeepStreamedTextMediaAndHighestCursor() async throws {
        var recoveryRequests = 0
        let approval = populatedToolApproval("next")
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path == "/api/v1/runs/run/events" { return (200, Data()) }
            XCTAssertEqual(request.url?.path, "/api/v1/runs/run/recovery")
            recoveryRequests += 1
            guard recoveryRequests <= 5 else { throw ToolStatusTestError.offline }
            let snapshot: RunRecoveryResponse
            switch recoveryRequests {
            case 1...3: snapshot = toolSnapshot()
            case 4: snapshot = toolSnapshot(content: [cameraTool("snapshot", status: "started")], sequence: 3)
            default: snapshot = toolSnapshot(approval: approval, content: [
                RunContentItem(type: "text", text: "Older text", contentItemId: "text"),
                cameraTool("snapshot", status: "requires_approval", approval: approval)], sequence: 4)
            }
            return (200, try JSONEncoder().encode(snapshot))
        }
        let seed = [RunContentItem(type: "text", text: "Keep streamed text", contentItemId: "text"),
                    RunContentItem(type: "image", contentItemId: "image", mediaId: "saved-image")]
        let progress = await ToolProgressRecorder()
        let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(content: seed),
            handlers: RunStreamHandlers(onToolInvocationUpdated: { progress.statuses.append($0.status ?? "") },
                onApprovalRequired: { progress.approvals.append($0.approvalRequestId) }))
        let statuses = await progress.statuses
        let approvals = await progress.approvals
        XCTAssertEqual(recoveryRequests, 5)
        XCTAssertEqual(response.content.filter { $0.type != "tool_invocation" }, seed)
        XCTAssertEqual(response.text, "Keep streamed text")
        XCTAssertEqual(statuses, ["started", "requires_approval"])
        XCTAssertEqual(approvals, ["next"])
        XCTAssertEqual(response.finalStatus, .waitingForApproval)
    }

    func testRecoveryPollingAcceptsLowerSequenceTerminalStatusWithoutLosingProgress() async throws {
        for status in [RunStatus.completed, .failed, .cancelled] {
            var recoveryRequests = 0
            var terminalCallbacks = 0
            let service = makeService { request in
                XCTAssertEqual(request.httpMethod, "GET")
                switch request.url?.path {
                case "/api/v1/runs/run/events": return (200, Data())
                case "/api/v1/runs/run/recovery":
                    recoveryRequests += 1
                    guard recoveryRequests <= 4 else { throw ToolStatusTestError.offline }
                    return (200, try JSONEncoder().encode(recoveryRequests <= 3 ? toolSnapshot()
                        : toolSnapshot(approval: populatedToolApproval("obsolete"), status: status, sequence: 0)))
                case "/api/v1/runs/run/result": return (200, terminalToolResult())
                default: throw ToolStatusTestError.offline
                }
            }
            let response = try await service.continueRunFromRecovery(
                snapshot: toolSnapshot(content: [cameraTool("snapshot", status: "executing")]),
                handlers: RunStreamHandlers(onRunCompleted: { terminalCallbacks += 1 },
                    onRunCancelled: { terminalCallbacks += 1 }, onRunFailed: { _ in terminalCallbacks += 1 }))
            XCTAssertEqual(recoveryRequests, 4)
            XCTAssertEqual(terminalCallbacks, 1)
            XCTAssertEqual(response.finalStatus.rawValue, status.rawValue)
            XCTAssertNil(response.pendingApproval)
            XCTAssertEqual(response.content.first?.toolInvocationId, "snapshot")
            XCTAssertEqual(response.content.first?.status, status == .completed ? "completed" : "executing")
        }
    }

    func testRecoveryPollingIgnoresStaleApprovalAndDuplicateProgress() async throws {
        var recoveryRequests = 0
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET")
            switch request.url?.path {
            case "/api/v1/runs/run/events": return (200, Data())
            case "/api/v1/runs/run/recovery":
                recoveryRequests += 1
                let snapshot: RunRecoveryResponse
                switch recoveryRequests {
                case 1...3: snapshot = toolSnapshot()
                case 4, 6: snapshot = toolSnapshot(content: [cameraTool("snapshot", status: "executing")], sequence: 7)
                case 5: snapshot = toolSnapshot(approval: populatedToolApproval("stale"),
                    content: [cameraTool("snapshot", status: "requires_approval", approval: populatedToolApproval("stale"))], sequence: 6)
                default: snapshot = toolSnapshot(status: .completed,
                    content: [cameraTool("snapshot", status: "completed")], sequence: 8)
                }
                return (200, try JSONEncoder().encode(snapshot))
            case "/api/v1/runs/run/result": return (200, terminalToolResult())
            default: throw ToolStatusTestError.offline
            }
        }
        let progress = await ToolProgressRecorder()
        let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(), handlers: RunStreamHandlers(
            onToolInvocationUpdated: { item in progress.statuses.append(item.status ?? "") },
            onApprovalRequired: { approval in progress.approvals.append(approval.approvalRequestId) }))
        let statuses = await progress.statuses
        let approvals = await progress.approvals
        XCTAssertEqual(recoveryRequests, 7)
        XCTAssertEqual(statuses, ["executing", "completed"])
        XCTAssertTrue(approvals.isEmpty)
        XCTAssertEqual(response.finalStatus, .completed)
    }

    func testRecoveryPollingIgnoresStaleApprovalAfterToolCancellation() async throws {
        var recoveryRequests = 0
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET")
            switch request.url?.path {
            case "/api/v1/runs/run/events": return (200, Data())
            case "/api/v1/runs/run/recovery":
                recoveryRequests += 1
                let snapshot: RunRecoveryResponse
                switch recoveryRequests {
                case 1...3: snapshot = toolSnapshot()
                case 4, 6: snapshot = toolSnapshot(content: [cameraTool("snapshot", status: "cancelled")], sequence: 7)
                case 5: snapshot = toolSnapshot(approval: populatedToolApproval("stale"),
                    content: [cameraTool("snapshot", status: "requires_approval", approval: populatedToolApproval("stale"))], sequence: 6)
                default: snapshot = toolSnapshot(status: .completed,
                    content: [cameraTool("snapshot", status: "completed")], sequence: 8)
                }
                return (200, try JSONEncoder().encode(snapshot))
            case "/api/v1/runs/run/result": return (200, terminalToolResult())
            default: throw ToolStatusTestError.offline
            }
        }
        let progress = await ToolProgressRecorder()
        let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(), handlers: RunStreamHandlers(
            onToolInvocationUpdated: { item in progress.statuses.append(item.status ?? "") },
            onApprovalRequired: { approval in progress.approvals.append(approval.approvalRequestId) }))
        let statuses = await progress.statuses
        let approvals = await progress.approvals
        XCTAssertEqual(recoveryRequests, 7)
        XCTAssertEqual(statuses, ["cancelled"])
        XCTAssertTrue(approvals.isEmpty)
        XCTAssertEqual(response.finalStatus, .completed)
    }

    @MainActor
    func testRecoveryPollingCancelsAfterProgressWithoutAnotherRequest() async throws {
        var recoveryRequests = 0
        var task: Task<RunChatStreamResponse, Error>?
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path == "/api/v1/runs/run/events" { return (200, Data()) }
            XCTAssertEqual(request.url?.path, "/api/v1/runs/run/recovery")
            recoveryRequests += 1
            return (200, try JSONEncoder().encode(recoveryRequests <= 3 ? toolSnapshot()
                : toolSnapshot(content: [cameraTool("snapshot", status: "executing")], sequence: 6)))
        }
        task = Task {
            try await service.continueRunFromRecovery(snapshot: toolSnapshot(), handlers: RunStreamHandlers(
                onToolInvocationUpdated: { _ in task?.cancel() }))
        }
        do {
            _ = try await task?.value
            XCTFail("Cancelled polling must stop")
        } catch is CancellationError { /* Cancellation is the expected outcome. */ }
        XCTAssertEqual(recoveryRequests, 4)
    }

    func testRecoveryPollingRejectsAnotherRunBeforeCallbacks() async throws {
        var recoveryRequests = 0
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path == "/api/v1/runs/run/events" { return (200, Data()) }
            XCTAssertEqual(request.url?.path, "/api/v1/runs/run/recovery")
            recoveryRequests += 1
            return (200, try JSONEncoder().encode(recoveryRequests <= 3 ? toolSnapshot()
                : toolSnapshot(approval: populatedToolApproval("foreign"), runId: "other-run",
                    content: [cameraTool("snapshot", status: "executing")], sequence: 6)))
        }
        let progress = await ToolProgressRecorder()
        do {
            _ = try await service.continueRunFromRecovery(snapshot: toolSnapshot(), handlers: RunStreamHandlers(
                onToolInvocationUpdated: { item in progress.statuses.append(item.status ?? "") },
                onApprovalRequired: { approval in progress.approvals.append(approval.approvalRequestId) }))
            XCTFail("Mismatched Run recovery must fail")
        } catch let error as URLError { XCTAssertEqual(error.code, .badServerResponse) }
        let statuses = await progress.statuses
        let approvals = await progress.approvals
        XCTAssertTrue(statuses.isEmpty)
        XCTAssertTrue(approvals.isEmpty)
        XCTAssertEqual(recoveryRequests, 4)
    }

    @MainActor
    func testViewModelReceivesLaterApprovalDuringRecoveryPolling() async throws {
        var recoveryRequests = 0
        var eventRequests = 0
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET", "Observing a later approval cannot submit it")
            if request.url?.path == "/api/v1/runs/run/events" { eventRequests += 1; return (200, Data()) }
            XCTAssertEqual(request.url?.path, "/api/v1/runs/run/recovery")
            recoveryRequests += 1
            let snapshot = recoveryRequests <= 5
                ? toolSnapshot(content: [cameraTool("first", status: "executing")], messageId: "assistant")
                : toolSnapshot(approval: populatedToolApproval("next", toolId: "second"),
                    content: [cameraTool("first", status: "completed"), cameraTool("second", status: "requires_approval")],
                    messageId: "assistant", sequence: 6)
            return (200, try JSONEncoder().encode(snapshot))
        }
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.messages = [ChatMessage(id: "assistant", message: "", isUser: false,
            content: [cameraMessageTool("first", status: "executing")])]
        model.loadIfNeeded()
        let deadline = Date().addingTimeInterval(10)
        while model.isRecoveringRun && Date() < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
        defer { model.suspendChatObservation() }
        XCTAssertFalse(model.isRecoveringRun)
        XCTAssertEqual(eventRequests, 3)
        XCTAssertEqual(recoveryRequests, 6)
        XCTAssertEqual(model.pendingApproval?.approvalRequestId, "next")
        XCTAssertEqual(model.activeRunId, "run")
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).map(\.status), ["completed", "requires_approval"])
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).map(\.toolInvocationId), ["first", "second"])
        XCTAssertEqual(model.messages.first?.id, "assistant")
    }

    @MainActor
    func testColdExecutingViewModelRecoversSilentEOFToOneCompletedRow() async throws {
        var eventRequests = 0
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET", "Cold recovery cannot reexecute an approved tool")
            switch request.url?.path {
            case "/api/v1/runs/run/recovery":
                return (200, try JSONEncoder().encode(toolSnapshot(
                    content: [cameraTool("snapshot", status: "executing")], messageId: "assistant")))
            case "/api/v1/runs/run/events":
                eventRequests += 1
                if eventRequests == 1 { return (200, Data(": heartbeat\n\n".utf8)) }
                XCTAssertEqual(eventRequests, 2)
                return (200, Data((toolSSE(status: "completed", sequence: 6)
                    + "id: 7\nevent: run.completed\ndata: {\"resultMessageId\":\"assistant\"}\n\n").utf8))
            case "/api/v1/runs/run/result": return (200, terminalToolResult())
            default: throw ToolStatusTestError.offline
            }
        }
        let model = ChatViewModel(runsService: service, id: "conversation", pendingRunId: "run")
        model.messages = [ChatMessage(id: "assistant", message: "", isUser: false,
            content: [cameraMessageTool("snapshot", status: "executing")])]
        model.loadIfNeeded()
        let deadline = Date().addingTimeInterval(5)
        while model.isRecoveringRun && Date() < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
        defer { model.suspendChatObservation() }
        XCTAssertFalse(model.isRecoveringRun)
        XCTAssertEqual(eventRequests, 2)
        XCTAssertNil(model.activeRunId)
        XCTAssertEqual(model.messages.filter { !$0.isEmptySettledRunRow }.map(\.id), ["assistant"])
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).map(\.status), ["completed"])
        XCTAssertEqual(model.messages.flatMap(\.toolInvocationItems).first?.displayResult, .string("done"))
    }

    func testSilentSSEEndReconnectsFromCursorAndReceivesTerminalToolResult() async throws {
        var eventRequests = 0
        var recoveryRequests = 0
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET", "Recovery must not create a Run or repeat approval")
            switch request.url?.path {
            case "/api/v1/runs/run/events":
                eventRequests += 1
                XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
                let after = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "after" }?.value
                XCTAssertEqual(after, eventRequests == 1 ? "5" : "6")
                if eventRequests == 1 {
                    return (200, Data(toolSSE(status: "executing", sequence: 6).utf8))
                }
                XCTAssertEqual(eventRequests, 2)
                return (200, Data((toolSSE(status: "approved", sequence: 6)
                    + toolSSE(status: "completed", sequence: 7)
                    + "id: 8\nevent: run.completed\ndata: {\"resultMessageId\":\"assistant\"}\n\n").utf8))
            case "/api/v1/runs/run/recovery":
                recoveryRequests += 1
                return (200, try JSONEncoder().encode(toolSnapshot()))
            case "/api/v1/runs/run/result":
                return (200, terminalToolResult())
            default:
                XCTFail("Unexpected request")
                throw ToolStatusTestError.offline
            }
        }
        let progress = await ToolProgressRecorder()
        let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(), handlers: RunStreamHandlers(
            onToolInvocationUpdated: { item in progress.statuses.append(item.status ?? "") },
            onRunCompleted: { progress.completed += 1 }
        ))
        XCTAssertEqual(eventRequests, 2)
        XCTAssertEqual(recoveryRequests, 1)
        let statuses = await progress.statuses
        let completions = await progress.completed
        XCTAssertEqual(statuses, ["executing", "completed"], "Replayed earlier status must not regress progress")
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(response.finalStatus, .completed)
        XCTAssertEqual(response.content.filter { $0.type == "tool_invocation" }.map(\.status), ["completed"])
    }

    func testRepeatedSilentSSEEndsUseExistingTerminalFallbackWithoutMutation() async throws {
        var eventRequests = 0
        var recoveryRequests = 0
        var runRequests = 0
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET", "Fallback must not reexecute the tool")
            switch request.url?.path {
            case "/api/v1/runs/run/events":
                eventRequests += 1
                return (200, Data())
            case "/api/v1/runs/run/recovery":
                recoveryRequests += 1
                return (200, try JSONEncoder().encode(toolSnapshot(status: recoveryRequests <= 3 ? .running : .completed)))
            case "/api/v1/runs/run":
                runRequests += 1
                return (200, try JSONEncoder().encode(toolRun(status: .completed)))
            case "/api/v1/runs/run/result": return (200, terminalToolResult())
            default: throw ToolStatusTestError.offline
            }
        }
        let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot(
            content: [cameraTool("snapshot", status: "executing")], messageId: "assistant"))
        XCTAssertEqual(eventRequests, 3)
        XCTAssertEqual(runRequests, 0)
        XCTAssertEqual(recoveryRequests, 4)
        XCTAssertEqual(response.finalStatus, .completed)
        XCTAssertEqual(response.content.filter { $0.type == "tool_invocation" }.map(\.status), ["completed"])
    }

    func testSilentSSEEndRecoversNextApprovalWithoutSubmittingIt() async throws {
        var eventRequests = 0
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path == "/api/v1/runs/run/events" {
                eventRequests += 1
                return (200, Data())
            }
            XCTAssertEqual(request.url?.path, "/api/v1/runs/run/recovery")
            return (200, try JSONEncoder().encode(toolSnapshot(approval: populatedToolApproval("next"))))
        }
        let response = try await service.continueRunFromRecovery(snapshot: toolSnapshot())
        XCTAssertEqual(eventRequests, 1)
        XCTAssertEqual(response.finalStatus, .waitingForApproval)
        XCTAssertEqual(response.pendingApproval?.approvalRequestId, "next")
    }

    @MainActor
    func testSilentSSEEndRespectsCancellationBeforeResubscribing() async throws {
        var eventRequests = 0
        var cancelObservation: (() -> Void)?
        let service = makeService { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path == "/api/v1/runs/run/events" {
                eventRequests += 1
                return (200, Data())
            }
            XCTAssertEqual(request.url?.path, "/api/v1/runs/run/recovery")
            cancelObservation?()
            throw CancellationError()
        }
        let task = Task {
            try await service.continueRunFromRecovery(snapshot: toolSnapshot(), handlers: RunStreamHandlers())
        }
        cancelObservation = { task.cancel() }
        do {
            _ = try await task.value
            XCTFail("Cancelled observation must not resume streaming")
        } catch is CancellationError { /* Cancellation is the expected outcome. */ }
        XCTAssertEqual(eventRequests, 1)
    }

    func testAuthenticatedReadOnlyListContractAndOptionalRunFields() async throws {
        var requests = 0
        let conversationId = "conversation /+?"
        let service = makeService { request in
            requests += 1
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/runs")
            XCTAssertNil(request.httpBody)
            let query = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(query.count, 3)
            XCTAssertEqual(query.first { $0.name == "conversationId" }?.value, conversationId)
            XCTAssertEqual(query.first { $0.name == "limit" }?.value, "10")
            XCTAssertEqual(query.first { $0.name == "activeOnly" }?.value, "true")
            #if canImport(UIKit)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer isolated-run-discovery-token")
            #endif
            return (200, try JSONSerialization.data(withJSONObject: ["runs": [
                ["id": "run", "conversationId": conversationId, "status": "running", "statusDetail": "waiting_for_approval"]
            ]]))
        }
        let run = try await service.findLatestActiveRun(conversationId: conversationId)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(run?.id, "run")
        XCTAssertEqual(run?.statusDetail, "waiting_for_approval")
        XCTAssertNil(run?.resultMessageId)
    }

    func testDiscoveryFindsOlderPausedRunBehindTenNewerTerminalRuns() async throws {
        for detail in ["waiting_for_approval", "waiting_for_budget"] {
            var requests = 0
            let service = makeService { request in
                requests += 1
                let query = try XCTUnwrap(
                    URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems)
                var runs: [[String: Any]] = (0..<10).map { index in
                    ["id": "terminal-\(index)", "conversationId": "conversation", "status": "completed"]
                }
                runs.append([
                    "id": "older-paused", "conversationId": "conversation", "status": "running",
                    "statusDetail": detail,
                ])
                if query.first(where: { $0.name == "activeOnly" })?.value == "true" {
                    runs = runs.filter { ["queued", "running"].contains($0["status"] as? String ?? "") }
                }
                let limit = try XCTUnwrap(Int(try XCTUnwrap(query.first { $0.name == "limit" }?.value)))
                return (200, try JSONSerialization.data(withJSONObject: ["runs": Array(runs.prefix(limit))]))
            }
            let run = try await service.findLatestActiveRun(conversationId: "conversation")
            XCTAssertEqual(requests, 1)
            XCTAssertEqual(run?.id, "older-paused", detail)
            XCTAssertEqual(run?.statusDetail, detail)
        }
    }

    func testNewestActiveRunIsSelectedInBackendOrder() async throws {
        let service = makeService { _ in
            (200, Data(#"{"runs":[{"id":"done","conversationId":"conversation","status":"completed"},{"id":"newer","conversationId":"conversation","status":"running"},{"id":"older","conversationId":"conversation","status":"queued"}]}"#.utf8))
        }
        let run = try await service.findLatestActiveRun(conversationId: "conversation")
        XCTAssertEqual(run?.id, "newer")
    }

    func testQueuedRunDiscoveredAndOtherConversationExcluded() async throws {
        let service = makeService { _ in
            (200, Data(#"{"runs":[{"id":"foreign","conversationId":"different","status":"running"},{"id":"queued","conversationId":"conversation","status":"queued"}]}"#.utf8))
        }
        let run = try await service.findLatestActiveRun(conversationId: "conversation")
        XCTAssertEqual(run?.id, "queued")
    }

    func testNoActiveRunReturnsNil() async throws {
        for fixture in [#"{"runs":[]}"#,
            #"{"runs":[{"id":"done","conversationId":"conversation","status":"completed"},{"id":"failed","conversationId":"conversation","status":"failed"},{"id":"cancelled","conversationId":"conversation","status":"cancelled"}]}"#] {
            let service = makeService { _ in (200, Data(fixture.utf8)) }
            let run = try await service.findLatestActiveRun(conversationId: "conversation")
            XCTAssertNil(run)
        }
    }

    func testDiscoveryOutageIsNotTreatedAsNoActiveRun() async throws {
        let service = makeService { _ in (503, Data(#"{"error":"unavailable"}"#.utf8)) }
        do {
            _ = try await service.findLatestActiveRun(conversationId: "conversation")
            XCTFail("An outage must remain an error")
        } catch { /* This test expects the operation to fail. */ }
    }

    func testUnexpectedListShapeIsNotTreatedAsNoActiveRun() async throws {
        let service = makeService { _ in (200, Data(#"{"items":[]}"#.utf8)) }
        do {
            _ = try await service.findLatestActiveRun(conversationId: "conversation")
            XCTFail("An invalid response must remain an error")
        } catch { /* This test expects the operation to fail. */ }
    }

    private func makeService(_ handler: @escaping (URLRequest) throws -> (Int, Data)) -> RunsService {
        #if canImport(UIKit)
        RunDiscoveryURLProtocol.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RunDiscoveryURLProtocol.self]
        let client = APIClient(session: URLSession(configuration: configuration), configuration: APIClientConfiguration(
            baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: ""))
        #else
        let client = APIClient(requestHandler: handler)
        #endif
        return RunsService(apiClient: client)
    }
}

#if canImport(UIKit)
final class NativeImageOriginalFixtureTests: XCTestCase {
    @MainActor
    func testFreeZoomSurvivesTheEditorSwitchToLandscapeControls() async throws {
        let fixture = try XCTUnwrap(try fixtures().first { $0.mime == "image/png" })
        let original = try OriginalNativeImage.validated(data: XCTUnwrap(Data(base64Encoded: fixture.base64)),
                                                        mimeType: fixture.mime, fileName: nil)
        let client = APIClient(configuration: .init(baseURL: "https://fixture.invalid", apiVersion: "v1", apiKey: ""))
        let service = MediaLibraryService(apiClient: client, imageLoader: { _ in original })
        let editor = PaintedImageEditor(source: .init(mediaId: "fixture"), service: service,
                                        editorID: "fixture", limits: nil, draft: nil) { _ in /* This fixture does not observe the callback. */ }
        let host = UIHostingController(rootView: editor)
        let container = UIViewController()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = container
        window.isHidden = false
        defer { window.isHidden = true }
        container.addChild(host)
        container.view.addSubview(host.view)
        host.didMove(toParent: container)

        func canvas(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView, scroll.maximumZoomScale > 1 { return scroll }
            return view.subviews.lazy.compactMap { canvas(in: $0) }.first
        }
        func resize(to size: CGSize) async throws -> UIScrollView {
            host.view.frame = CGRect(origin: .zero, size: size)
            for _ in 0..<100 {
                host.view.layoutIfNeeded()
                if let scroll = canvas(in: host.view), scroll.bounds.height > 100,
                   (scroll.bounds.width > scroll.bounds.height) == (size.width > size.height) {
                    return scroll
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("The editor did not lay out its image canvas at \(size)")
            return try XCTUnwrap(canvas(in: host.view))
        }
        let portrait = CGSize(width: 390, height: 800)
        let scroll = try await resize(to: portrait)
        // Set a free zoom level between presets, as a pinch does.
        scroll.setZoomScale(2.65, animated: false)
        let landscapeCanvas = try await resize(to: CGSize(width: 780, height: 375))
        XCTAssertEqual(landscapeCanvas.zoomScale, 2.65, accuracy: 0.01)
        let portraitCanvas = try await resize(to: portrait)
        XCTAssertEqual(portraitCanvas.zoomScale, 2.65, accuracy: 0.01)
    }

    @MainActor
    func testSentMaskHighlightsTheUprightRegionOfAnExifRotatedJPEG() throws {
        let raw = try XCTUnwrap(CGContext(data: nil, width: 40, height: 80, bitsPerComponent: 8, bytesPerRow: 40,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        raw.setFillColor(gray: 0, alpha: 1)
        raw.fill(CGRect(x: 0, y: 0, width: 40, height: 80))
        let data = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try XCTUnwrap(raw.makeImage()), [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let original = try OriginalNativeImage.validated(data: data as Data, mimeType: "image/jpeg", fileName: nil)
        let size = try PaintedMaskRaster.displayedSize(original)
        XCTAssertEqual(size, CGSize(width: 80, height: 40))

        let dot = PaintedStroke(points: [CGPoint(x: 0.25, y: 0.25)], diameter: 0.3, erases: false)
        let png = try PaintedMaskRaster.png(strokes: [dot], size: size, pixelLimit: 3200)
        let mask = try OriginalNativeImage.validated(data: png, mimeType: "image/png", fileName: nil)
        let overlay = try SavedImageView.paintedPreview(original.preview(), mask: mask.preview())
        let rgb = try XCTUnwrap(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 80 * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        rgb.draw(overlay, in: CGRect(origin: .zero, size: size))
        let pixels = try XCTUnwrap(rgb.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertGreaterThan(pixels[(10 * 80 + 20) * 4 + 2], 32)
        XCTAssertLessThan(pixels[(30 * 80 + 20) * 4 + 2], 8)
    }

    func testPaintedMaskMatchesTopLeftCoordinatesAndErases() throws {
        let a = PaintedStroke(points: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.25)], diameter: 0.25, erases: false)
        let b = PaintedStroke(points: [CGPoint(x: 0.75, y: 0.25)], diameter: 0.3, erases: true)
        let data = try PaintedMaskRaster.png(strokes: [a,b], size: CGSize(width: 80, height: 40), pixelLimit: 3200)
        let image = try XCTUnwrap(UIImage(data: data)?.cgImage)
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 80,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 80, height: 40))
        let pixels = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertEqual(pixels[10 * 80 + 20], 255)
        XCTAssertEqual(pixels[10 * 80 + 60], 0)
        XCTAssertEqual(pixels[30 * 80 + 20], 0)
        XCTAssertThrowsError(try PaintedMaskRaster.png(strokes: [], size: CGSize(width: 80, height: 40), pixelLimit: 3200))
        XCTAssertThrowsError(try PaintedMaskRaster.png(strokes: [a], size: CGSize(width: 80, height: 40), pixelLimit: 3100))
    }

    private struct Fixtures: Decodable { let images: [Fixture] }
    private struct Fixture: Decodable {
        let format: String
        let mime: String
        let width: Int
        let height: Int
        let alpha: Bool
        let base64: String
    }
    private func fixtures() throws -> [Fixture] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("scripts/native-image-parity/image-fixtures.json"))
        return try JSONDecoder().decode(Fixtures.self, from: data).images
    }
    func testOriginalPngJpegWebpAndAlphaUsingAppleDecoders() throws {
        for fixture in try fixtures() {
            let data = try XCTUnwrap(Data(base64Encoded: fixture.base64))
            let original = try OriginalNativeImage.validated(data: data, mimeType: fixture.mime, fileName: "../result.wrong")
            XCTAssertEqual(original.data, data, "Original bytes must not be UIImage re-encodings")
            XCTAssertEqual(original.mimeType, fixture.mime)
            XCTAssertEqual((original.fileName as NSString).deletingPathExtension, "result")
            let decoded = try original.preview(maximumDimension: 2)
            XCTAssertEqual(decoded.width, fixture.width)
            XCTAssertEqual(decoded.height, fixture.height)
            var rgba = [UInt8](repeating: 0, count: 16)
            let context = try XCTUnwrap(CGContext(data: &rgba, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(decoded, in: CGRect(x: 0, y: 0, width: 2, height: 2))
            let alpha = [rgba[3], rgba[7], rgba[11], rgba[15]].sorted()
            XCTAssertEqual(alpha, fixture.alpha ? [0, 128, 255, 255] : [255, 255, 255, 255])
        }
    }
    func testMismatchedMimeMalformedAndOversizedOriginalsAreRejected() throws {
        let png = try XCTUnwrap(Data(base64Encoded: fixtures()[0].base64))
        XCTAssertThrowsError(try OriginalNativeImage.validated(data: png, mimeType: "image/jpeg", fileName: nil))
        XCTAssertThrowsError(try OriginalNativeImage.validated(data: Data("<html>private error</html>".utf8), mimeType: "image/png", fileName: nil))
        XCTAssertThrowsError(try OriginalNativeImage.validated(data: Data(repeating: 0, count: OriginalNativeImage.maximumBytes + 1), mimeType: nil, fileName: nil))
    }
    func testExplicitExportsPreserveOriginalsAndOnlyRemoveTheirOwnFiles() throws {
        let unrelated = FileManager.default.temporaryDirectory.appendingPathComponent("unrelated-\(UUID().uuidString).png")
        try Data("untouched".utf8).write(to: unrelated)
        defer { try? FileManager.default.removeItem(at: unrelated) }
        NativeImageExports.remove(unrelated)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        for fixture in try fixtures() {
            let bytes = try XCTUnwrap(Data(base64Encoded: fixture.base64))
            let image = try OriginalNativeImage.validated(data: bytes, mimeType: fixture.mime, fileName: "fixture.\(fixture.format)")
            let file = try NativeImageExports.write(image)
            defer { NativeImageExports.remove(file) }
            XCTAssertEqual(try Data(contentsOf: file), bytes)
            XCTAssertEqual(file.lastPathComponent, image.fileName)
            NativeImageExports.remove(file)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }
}

private final class RunDiscoveryURLProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let handler = try XCTUnwrap(Self.handler)
            let (status, data) = try handler(request)
            let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: status,
                httpVersion: nil, headerFields: ["Content-Type": request.url?.path.hasSuffix("/events") == true ? "text/event-stream" : "application/json"]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}
#endif

@MainActor
private final class ToolProgressRecorder {
    var statuses: [String] = []
    var approvals: [String] = []
    var completed = 0
    var failed = 0
}

private func toolSSE(status: String, sequence: Int) -> String {
    "id: \(sequence)\nevent: message.tool_invocation.updated\ndata: {\"toolInvocation\":{\"type\":\"tool_invocation\",\"toolInvocationId\":\"snapshot\",\"contentItemId\":\"content-snapshot\",\"status\":\"\(status)\"}}\n\n"
}

private func terminalToolResult() -> Data {
    Data(#"{"runId":"run","status":"completed","message":{"id":"assistant","role":"assistant","content":[{"type":"tool_invocation","toolInvocationId":"snapshot","contentItemId":"content-snapshot","status":"completed","displayResult":"done"}]}}"#.utf8)
}

@MainActor
private final class ToolApprovalRefreshGate {
    var waitCount = 0
    var continuation: CheckedContinuation<Void, Error>?
    func wait() async throws {
        waitCount += 1
        try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func release() {
        continuation?.resume()
        continuation = nil
    }
}
private func toolApproval(_ id: String) -> PendingRunApproval {
    PendingRunApproval(approvalRequestId: id, checkpointId: "checkpoint", summary: "Approve tool", status: .pending,
                       createdAt: "2026-09-07T00:00:00Z", gatedToolCalls: [
                        RunApprovalGatedToolCall(providerCallId: "generic-call", toolName: "calculator", toolArgumentsHash: nil,
                            summary: "Calculate the requested result", approvalCategory: nil, displayArguments: nil,
                            requestedPayloadPreview: nil)
                       ], completedToolCalls: nil)
}
private func populatedToolApproval(_ id: String, toolId: String = "snapshot") -> PendingRunApproval {
    PendingRunApproval(approvalRequestId: id, checkpointId: "checkpoint", summary: "Capture camera snapshot", status: .pending,
        createdAt: "2026-09-07T00:00:00Z", gatedToolCalls: [RunApprovalGatedToolCall(
            providerCallId: toolId, toolName: "camera.\(toolId)", toolArgumentsHash: nil, summary: "Capture snapshot",
            approvalCategory: "device", displayArguments: RunApprovalDisplayArguments(
                value: .object(["camera": .string("test-camera")]), redactions: [], collapsed: []), requestedPayloadPreview: nil)],
        completedToolCalls: nil)
}
private func toolItem(_ status: String) -> MessageContentItem {
    MessageContentItem(type: "tool_invocation", text: nil, url: nil, contentItemId: "content", toolInvocationId: "tool", status: status)
}
private func textItem(_ id: String) -> MessageContentItem {
    MessageContentItem(type: "text", text: id, url: nil, contentItemId: id)
}
private func toolSnapshot(approval: PendingRunApproval? = nil, runId: String = "run", status: RunStatus = .running,
                          content: [RunContentItem] = [], messageId: String? = nil, sequence: Int = 5) -> RunRecoveryResponse {
    RunRecoveryResponse(runId: runId, conversationId: "conversation", status: status, statusDetail: nil,
                        latestSequence: sequence, partialMessage: content.isEmpty ? nil : RunRecoveryPartialMessage(messageId: messageId, contentItems: content),
                        resultMessageId: nil, errorMessage: nil,
                        errorCode: nil, errorRetryable: nil, pendingApproval: approval)
}

private func cameraTool(_ id: String, status: String, approval: PendingRunApproval? = nil) -> RunContentItem {
    RunContentItem(type: "tool_invocation", contentItemId: "content-\(id)", toolInvocationId: id,
                   functionName: id, status: status, displayArguments: .string("safe \(id) arguments"),
                   displayResult: status == "completed" ? .string("\(id) result") : nil, pendingApproval: approval)
}
private func cameraMessageTool(_ id: String, status: String) -> MessageContentItem {
    MessageContentItem(type: "tool_invocation", text: nil, url: nil, contentItemId: "content-\(id)", toolInvocationId: id,
                       functionName: id, status: status, displayArguments: .string("safe \(id) arguments"),
                       displayResult: status == "completed" ? .string("\(id) result") : nil)
}
private func toolStreamResponse(content: [RunContentItem], messageId: String, status: RunStreamFinalStatus = .completed,
                                runID: String = "run", conversationID: String = "conversation") -> RunChatStreamResponse {
    RunChatStreamResponse(runId: runID, conversationId: conversationID, resultMessageId: messageId,
                          content: content, text: content.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n"),
                          intermediateMessages: [], reasoningText: "", finalStatus: status,
                          result: nil, terminalPayload: nil, pendingApproval: nil)
}

#if canImport(UIKit)
/// The real native loader is tested without reaching any external server.
final class SourceIconNativeTests: XCTestCase {
    private func load(_ path: String) async -> UIImage? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SourceIconTestProtocol.self]
        configuration.httpAdditionalHeaders = ["Authorization": "Bearer must-not-leave", "Cookie": "session=must-not-leave"]

        return await SourceIconLoader.load(URL(string: "https://icons.example.com/" + path)!, configuration: configuration)
    }

    func testRecordedImageLoadsWithoutCredentials() async {
        let image = await load("valid")

        XCTAssertNotNil(image)
        XCTAssertLessThanOrEqual(image?.size.width ?? 100, 40)
    }

    func testFailureRedirectCorruptionAndBoundsReturnGlobeState() async {
        for path in ["failed", "redirect", "corrupt", "oversize", "unknown-length", "large-pixels", "html"] {
            let image = await load(path)

            XCTAssertNil(image, path)
        }
    }

    func testCancelledIconLoadCannotReturnAnImage() async {
        let task = Task { await load("pending") }
        try? await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        let image = await task.value

        XCTAssertNil(image)
    }
}

private final class SourceIconTestProtocol: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        guard let url = request.url else { return }

        let path = url.lastPathComponent
        if path == "pending" { return }

        let size: CGFloat = path == "large-pixels" ? 1025 : 20
        var data = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        }
        if path == "corrupt" { data = Data("not an image".utf8) }
        if path == "oversize" || path == "unknown-length" { data = Data(repeating: 0, count: SourceIconPolicy.maximumBytes + 1) }
        var headers = ["Content-Type": path == "html" ? "text/html" : "image/png"]
        if path != "unknown-length" { headers["Content-Length"] = String(data.count) }
        if path == "redirect" { headers["Location"] = "http://localhost/private" }
        let status = if path == "failed" {
            404
        } else if path == "redirect" { 302 } else { 200 }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        if path == "redirect" {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: "http://localhost/private")!), redirectResponse: response)
            return
        }

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}
#endif
