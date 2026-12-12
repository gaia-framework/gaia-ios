import GaiaSDK
import XCTest
@testable import Gaia

final class MediaGenerationPromptTests: XCTestCase {
    func testHiddenOperationsNeverSubmitTheDraftAndSwitchingBackRestoresIt() {
        let draft = "  The green sail\n"
        let model = "ideogram/ideogram-4-6"
        let cutout = MediaGenerationPrompt(modelId: model, operation: "cutout")
        XCTAssertFalse(cutout.isEditable)
        XCTAssertEqual(cutout.value(for: draft), "")

        let upscale = MediaGenerationPrompt(modelId: model, operation: "upscale")
        XCTAssertFalse(upscale.isEditable)
        XCTAssertEqual(upscale.value(for: draft), "Upscale image")

        for prompt in [MediaGenerationPrompt(modelId: model, operation: ""),
                       MediaGenerationPrompt(modelId: "other/model", operation: "cutout"),
                       MediaGenerationPrompt(modelId: "other/model", operation: "layers")] {
            XCTAssertTrue(prompt.isEditable)
            XCTAssertEqual(prompt.value(for: draft), "The green sail")
        }
    }
}

final class VideoReferencePlanTests: XCTestCase {
    private typealias Plan = VideoReferencePlan

    private func model(_ capabilities: String, id: String = "fixture") throws -> GenerationModel {
        let data = Data(#"{"id":"\#(id)","provider":"sample","displayName":"Model","capabilities":\#(capabilities)}"#.utf8)
        return try JSONDecoder().decode(GenerationModel.self, from: data)
    }

    private func media(_ id: String, _ mime: String = "image/png", bytes: Int = 128, seconds: Int = 0) throws -> MediaItem {
        let data = try JSONSerialization.data(withJSONObject: [
            "id": id, "origin": "uploaded", "type": String(mime.prefix { $0 != "/" }),
            "mimeType": mime, "fileSize": bytes, "duration": seconds, "createdAt": "2026-01-01T00:00:00Z"
        ])
        return try JSONDecoder().decode(MediaItem.self, from: data)
    }

    private func multimediaModel() throws -> GenerationModel {
        try model("""
        {"referenceImages":true,"maxReferences":6,"firstLastFrames":true,"videoEditing":true,
         "videoExtension":true,"extensionVideoOnly":true,
         "referenceLimits":{"maxImages":2,"maxVideos":2,"maxAudio":2,"maxClipSeconds":15}}
        """)
    }

    func testRemovingLastReferenceKeepsExplicitDurationVisibleButBlocksInvalidRender() throws {
        let video = try model("""
        {"referenceImages":true,"maxReferences":1,"durationControl":true,"durationSeconds":{
          "imageToVideo":{"min":5,"max":16,"default":5},"textToVideo":{"min":5,"max":10,"default":5}}}
        """)
        let empty = Plan(model: video, operation: "", selections: [])
        let reference = try XCTUnwrap(empty.addition(for: media("guide")))
        let guided = Plan(model: video, operation: "", selections: [reference])
        XCTAssertFalse(guided.durationUnavailable(16))
        XCTAssertEqual(empty.selectedDuration(16), 16)
        XCTAssertTrue(empty.durationUnavailable(16))
        XCTAssertEqual(empty.selectedDuration(nil), 5)
        XCTAssertFalse(empty.durationUnavailable(5))
    }

    func testShortcutSkipsUnavailableModelsAndPicksGuideBeforeFrames() throws {
        let image = try media("saved")
        let frames = try model(#"{"imageToVideo":true,"maxReferences":1}"#, id: "frames")
        let guides = try model(#"{"referenceImages":true,"maxReferences":4}"#, id: "guides")
        let unavailable = try [
            model("null"), model(#"{"referenceImages":true,"maxReferences":0}"#),
            model(#"{"referenceImages":true,"maxReferences":2,"referenceLimits":{"maxImages":0,"maxVideos":2,"maxAudio":0}}"#)
        ]
        XCTAssertFalse(Plan.canUseInVideo(image, models: unavailable))
        XCTAssertFalse(Plan.canUseInVideo(try media("oversized", bytes: 21 * 1024 * 1024), models: [guides]))
        XCTAssertFalse(Plan.canUseInVideo(try media(" "), models: [guides]))
        for mime in ["image/gif", "image/tiff", "video/mp4"] {
            XCTAssertFalse(Plan.canUseInVideo(try media("unsupported", mime), models: [guides, frames]))
        }
        let first = try XCTUnwrap(Plan.initialSelection(image, models: unavailable + [frames]))
        XCTAssertEqual(first.operation, "frames")
        XCTAssertEqual(first.selection.request.role, "firstFrame")
        let preferred = try XCTUnwrap(Plan.initialSelection(image, models: [frames, guides]))
        XCTAssertEqual(preferred.model.id, guides.id)
        XCTAssertEqual(preferred.operation, "")
        XCTAssertEqual(preferred.selection.request.mediaId, image.id)
        XCTAssertEqual(preferred.selection.request.role, "reference")
    }

    func testModelSwitchPreservesOrderedFramesAndRejectsLowerLimit() throws {
        let frames = try model(#"{"firstLastFrames":true,"maxReferences":2}"#)
        let video = try multimediaModel()
        let single = try model(#"{"imageToVideo":true,"maxReferences":1}"#)
        let entries = [
            Plan.Selection(item: try media("sky", "image/webp"), role: .lastFrame),
            Plan.Selection(item: try media("forest", "image/jpeg"), role: .firstFrame)
        ]
        for current in [frames, video] {
            let plan = Plan(model: current, operation: "frames", selections: entries)
            XCTAssertNil(plan.problem)
            XCTAssertEqual(plan.selections.map(\.request.mediaId), ["sky", "forest"])
            XCTAssertEqual(plan.selections.map(\.request.role), ["lastFrame", "firstFrame"])
            XCTAssertEqual(plan.remaining(.image), 0)
        }
        let limited = Plan(model: single, operation: "frames", selections: entries)
        XCTAssertNotNil(limited.problem)
        XCTAssertEqual(limited.selections.map(\.id), entries.map(\.id))
        XCTAssertNotNil(Plan(model: single, operation: "frames", selections: [entries[0]]).problem)
        XCTAssertNotNil(Plan(model: video, operation: "", selections: entries).problem)
        XCTAssertNotNil(Plan(model: video, operation: "frames", selections: [entries[0]]).problem)
        XCTAssertNotNil(Plan(model: video, operation: "frames", selections: [entries[1], entries[1]]).problem)
    }

    func testOperationSwitchRetainsGuidesAndBlocksInvalidCombinations() throws {
        let model = try multimediaModel()
        let image = Plan.Selection(item: try media("flower"), role: .reference)
        let clip = Plan.Selection(item: try media("clip", "video/mp4"), role: .reference)
        let entries = [image, clip]
        for operation in ["", "edit"] {
            let plan = Plan(model: model, operation: operation, selections: entries)
            XCTAssertNil(plan.problem)
            XCTAssertEqual(plan.selections.map(\.request.mediaId), ["flower", "clip"])
            XCTAssertNil(plan.addition(for: image.item))
        }
        let restricted = Plan(model: model, operation: "extend", selections: entries)
        XCTAssertEqual(restricted.types, [.video])
        XCTAssertNotNil(restricted.problem)
        XCTAssertNil(Plan(model: model, operation: "extend", selections: [clip]).problem)
        XCTAssertNotNil(Plan(model: model, operation: "edit", selections: [image]).problem)
        XCTAssertNotNil(Plan(model: model, operation: "frames", selections: [image]).problem)
        XCTAssertNotNil(Plan(model: model, operation: "frames", selections: entries).problem)
        let textOnly = try self.model("null")
        XCTAssertNotNil(Plan(model: textOnly, operation: "", selections: entries).problem)
        XCTAssertNotNil(Plan(model: textOnly, operation: "edit", selections: entries).problem)
        XCTAssertNil(Plan(model: textOnly, operation: "", selections: []).problem)
    }

    func testFrameAllocationAndStandaloneEndFrame() throws {
        let frames = try model("""
        {"firstLastFrames":true,"maxReferences":2,
         "referenceLimits":{"maxImages":2,"maxVideos":0,"maxAudio":0,"standaloneLastFrame":true}}
        """)
        let image = try media("loop")
        let empty = Plan(model: frames, operation: "frames", selections: [])
        let start = try XCTUnwrap(empty.addition(for: image))
        let end = try XCTUnwrap(Plan(model: frames, operation: "frames", selections: [start]).addition(for: image))
        XCTAssertEqual(start.role, .firstFrame)
        XCTAssertEqual(end.role, .lastFrame)
        XCTAssertNil(Plan(model: frames, operation: "frames", selections: [end]).problem)
        XCTAssertNil(Plan(model: frames, operation: "frames", selections: [start, end]).problem)
    }

    func testEnforcesSeparateMediaCountsDurationsAndByteBudgets() throws {
        let model = try multimediaModel()
        let first = Plan.Selection(item: try media("first", "video/mp4", seconds: 11), role: .reference)
        let sound = Plan.Selection(item: try media("sound", "audio/mpeg", seconds: 10), role: .reference)
        let second = Plan.Selection(item: try media("second", "video/mp4", seconds: 5), role: .reference)
        let mixed = Plan(model: model, operation: "", selections: [first, sound])
        XCTAssertNil(mixed.problem)
        XCTAssertEqual(mixed.remaining(.video), 1)
        XCTAssertNotNil(Plan(model: model, operation: "", selections: [first, sound, second]).problem)
        let images = try ["a", "b", "c"].map { Plan.Selection(item: try media($0), role: .reference) }
        XCTAssertNotNil(Plan(model: model, operation: "", selections: images).problem)
        let large = Plan.Selection(item: try media("large", bytes: 20 * 1024 * 1024), role: .reference)
        XCTAssertNotNil(Plan(model: model, operation: "", selections: [large, images[0]]).problem)
    }
}
