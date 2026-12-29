import GaiaSDK
import XCTest
import SwiftUI
import AVFoundation
import Combine
import WebKit
@testable import Gaia

final class DirectPushConfigurationTests: XCTestCase {
    func testDirectPushRequiresCompleteMatchingServerConfiguration() throws {
        typealias Config = NotificationPushConfig.APNSConfig
        let legacy = try JSONDecoder().decode(Config.self, from: Data(#"{"enabled":true}"#.utf8))
        XCTAssertFalse(legacy.supports(team: "QA", topic: "org.example.fork", deviceEnvironment: "sandbox"))
        for environment in ["production", "sandbox"] {
            let config = Config(enabled: true, teamId: "QA", bundleId: "org.example.fork", environment: environment)
            XCTAssertTrue(config.supports(team: "QA", topic: "org.example.fork", deviceEnvironment: environment))
            XCTAssertFalse(config.supports(team: "Other", topic: "org.example.fork", deviceEnvironment: environment))
            XCTAssertFalse(config.supports(team: "QA", topic: "org.example.official", deviceEnvironment: environment))
            XCTAssertFalse(config.supports(team: "QA", topic: "org.example.fork", deviceEnvironment: nil))
            XCTAssertFalse(config.supports(team: "QA", topic: "org.example.fork",
                                           deviceEnvironment: environment == "sandbox" ? "production" : "sandbox"))
        }
    }

    @MainActor
    func testChangingServerDiscardsOldPushConfigAndIgnoresLateResponses() throws {
        func service(_ address: String) -> NotificationService {
            NotificationService(apiClient: APIClient(configuration: .init(baseURL: address, apiVersion: "", apiKey: "")))
        }
        let first = service("https://first.example")
        let second = service("https://second.example")
        let manager = PushNotificationManager()
        let team = Bundle.main.object(forInfoDictionaryKey: "GAIA_SIGNING_TEAM") as? String ?? ""
        let matching = NotificationPushConfig.APNSConfig(enabled: true, teamId: team,
            bundleId: Bundle.main.bundleIdentifier, environment: PushNotificationManager.deviceEnvironment)
        manager.bind(first)
        manager.apply(matching, for: first)
        XCTAssertEqual(manager.availability, team.isEmpty ? .unavailable : .available)
        manager.bind(second)
        manager.apply(matching, for: first)
        XCTAssertEqual(manager.availability, .loading)
        manager.apply(.init(enabled: false, teamId: nil, bundleId: nil, environment: nil), for: second)
        XCTAssertEqual(manager.availability, .unavailable)
        manager.apply(nil, for: second)
        XCTAssertEqual(manager.availability, .failed)
        manager.bind(nil)
        manager.apply(matching, for: second)
        XCTAssertEqual(manager.availability, .loading)
    }

    @MainActor
    func testSignedProvisioningEnvironment() throws {
        for (value, expected) in [("development", "sandbox"), ("production", "production"), ("unknown", nil)] {
            let xml = try PropertyListSerialization.data(fromPropertyList: ["Entitlements": ["aps-environment": value]],
                                                        format: .xml, options: 0)
            XCTAssertEqual(PushNotificationManager.environment(inProvisioningProfile: Data([0xff]) + xml + Data([0xfe])), expected)
        }
        XCTAssertNil(PushNotificationManager.environment(inProvisioningProfile: Data()))
    }
}

@MainActor
final class LibraryLayerCanvasTests: XCTestCase {
    func testCustomImageDimensionsUseAdvertisedLimits() {
        let limits = NativeImageModelCapabilities.CustomSize(multiple: 16, maxEdge: 5792, minPixels: 262144,
                                                            maxPixels: 4194304, maxAspectRatio: 8)
        XCTAssertEqual(NativeImageModelCapabilities.CustomSize.normalized(" 1024 × 512 "), "1024x512")
        XCTAssertNil(limits.validationMessage(for: "1024 × 512"))
        for dimensions in ["", "1024x", "0x0", "1025x512", "8192x1024", "16x16", "4096x4096", "4096x128"] {
            XCTAssertNotNil(limits.validationMessage(for: dimensions), dimensions)
        }
    }

    func testMediaProgressEndsWithTheToolAndRun() {
        var item = MessageContentItem(type: "tool_invocation", text: nil, url: nil,
                                      functionName: "generate_image", status: "running")
        XCTAssertEqual(ChatContentVisibility.generationProgress(item), "Generating image…")
        item.functionName = "layerize_image"
        XCTAssertEqual(ChatContentVisibility.generationProgress(item), "Preparing editable layers…")
        item.functionName = "generate_video"
        XCTAssertEqual(ChatContentVisibility.generationProgress(item), "Generating video…")
        item.functionName = "generate_music"
        XCTAssertEqual(ChatContentVisibility.generationProgress(item), "Generating music…")
        item.status = "completed"
        XCTAssertNil(ChatContentVisibility.generationProgress(item))
        item.status = "executing"
        item.terminalRunStatus = .cancelled
        XCTAssertNil(ChatContentVisibility.generationProgress(item))
    }

    func testPaidPreparationStaysProtectedThroughSanitizationAndLocalRetries() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("draft.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        var session = LayerEditingSession()
        XCTAssertFalse(session.beginPreparation())
        try session.restore(from: file)
        XCTAssertTrue(session.beginPreparation())
        XCTAssertTrue(session.blocksClose)
        XCTAssertFalse(session.beginPreparation())
        try session.prepared("<svg><script/></svg>")
        XCTAssertTrue(session.blocksClose)
        XCTAssertTrue(session.needsInitialSave)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        session.openingFailed()
        XCTAssertTrue(session.needsInitialSave)
        XCTAssertFalse(session.beginPreparation())
        session.retryOpening()
        XCTAssertTrue(session.blocksClose)
        XCTAssertEqual(session.draft?.svg, "<svg><script/></svg>")

        // An unwritable destination should leave a usable, sanitized in-memory document.
        let snapshot = try LayerDraft(svg: "<svg><rect/></svg>", edits: [:])
        XCTAssertThrowsError(try session.saveSnapshot(snapshot))
        XCTAssertEqual(session.phase, .editing)
        XCTAssertEqual(session.draft?.svg, snapshot.svg)
        XCTAssertTrue(session.needsInitialSave)
        XCTAssertFalse(session.beginPreparation())
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try session.saveSnapshot(snapshot)
        XCTAssertFalse(session.blocksClose)
        XCTAssertFalse(session.needsInitialSave)

        var restored = LayerEditingSession()
        try restored.restore(from: file)
        XCTAssertEqual(restored.draft?.svg, snapshot.svg)
        XCTAssertFalse(restored.beginPreparation())
        XCTAssertFalse(restored.needsInitialSave)
        restored.openedStoredDraft()
        XCTAssertEqual(restored.phase, .editing)
    }

    func testLayerChoicesRespectSourceModelMimeAndCatalogCapabilities() throws {
        let catalog = #"""
        [
            {"id":"other","displayName":"Other","provider":"ideogram","capabilities":{"supportsLayerEditor":true}},
            {"id":"text","displayName":"Text only","provider":"ideogram","capabilities":{"layerization":"text"}},
            {"id":"design","displayName":"Design","provider":"ideogram","capabilities":{"layerization":"design"}},
            {"id":"native","displayName":"Nano Banana 3","provider":"google","capabilities":{"supportsLayerEditor":true}},
            {"id":"unknown","displayName":"Future","provider":"ideogram","capabilities":{"layerization":"other"}}
        ]
        """#
        let models = try JSONDecoder().decode([GenerationModel].self, from: Data(catalog.utf8))
        let image = #"{"id":"image","type":"image","mimeType":"image/webp","origin":"uploaded","createdAt":"2026-12-01T12:00:00Z"}"#
        let upload = try JSONDecoder().decode(MediaItem.self, from: Data(image.utf8))
        let choices = LayerChoice.available(for: upload, models: models)
        XCTAssertEqual(choices.map(\.kind), [.design, .text])
        XCTAssertEqual(choices.first?.request(prompt: "Boat", editableText: false),
                       .design(model: "design", prompt: "Boat", editableText: false))
        XCTAssertEqual(choices.last?.request(prompt: "Boat", editableText: false), .text(model: "text"))

        var reference = SavedImageReference(mediaId: "image", mimeType: "image/jpeg")
        reference.generationModel = "native"
        let generated = LayerChoice.available(for: reference, models: models)
        XCTAssertEqual(generated.map(\.kind), [.original, .design, .text])
        XCTAssertEqual(generated.first?.request(prompt: "Boat", editableText: true), .original)
        reference.generationModel = "other"
        XCTAssertEqual(LayerChoice.available(for: reference, models: models).map(\.kind), [.design, .text])
        XCTAssertEqual(LayerChoice.available(for: reference, models: [models[0]]).map(\.kind), [.original])
        reference.generationModel = nil
        reference.mimeType = "image/gif"
        XCTAssertTrue(LayerChoice.available(for: reference, models: models).isEmpty)
        reference.mimeType = "image/svg+xml"
        XCTAssertTrue(LayerChoice.available(for: reference, models: models).isEmpty)
        XCTAssertTrue(LayerChoice.available(for: upload, models: []).isEmpty)
    }

    func testLayerDraftLocationSeparatesServerAccountAndMedia() throws {
        let base = ["https://one.example/api", "account", "image"]
        let url = try LayerDraft.location(base)
        let prepared = try LayerDraft.location(base, documentId: "one")
        XCTAssertNotEqual(prepared, url)
        XCTAssertNotEqual(prepared, try LayerDraft.location(base, documentId: "two"))
        XCTAssertEqual(prepared, try LayerDraft.location(base, documentId: "one"))
        XCTAssertThrowsError(try LayerDraft.location(base, documentId: " "))
        XCTAssertThrowsError(try LayerDraft.location(["https://one.example/api", " ", "image"]))
        for index in base.indices {
            var other = base
            other[index] += "-other"
            XCTAssertNotEqual(try LayerDraft.location(other), url)
        }
    }

    func testDeferredEditorRoutesEndWithTheSignedInSession() {
        let router = AppRouter()
        router.libraryRequest = .init(mediaId: "launch")
        router.navigateToLogin()
        XCTAssertEqual(router.libraryRequest?.mediaId, "launch")
        router.navigateToHome()
        router.libraryRequest = .init(mediaId: "pending")
        router.activeConversationDestination = .init(id: "chat", runId: nil, approvalRequestId: nil)
        router.newChatRequest = .init(id: UUID(), opensCamera: true)
        router.navigateToLogin()
        XCTAssertNil(router.libraryRequest)
        XCTAssertNil(router.activeConversationDestination)
        XCTAssertNil(router.newChatRequest)
    }

    func testLayerEditExcludesDuplicatePreparationAndDefersNavigationOnlyInItsWindow() async throws {
        let registry = LayerEditorRegistry()
        let window = UUID()
        let other = UUID()
        let file = try LayerDraft.location(["server", "account", "same-media"])
        var lease = registry.acquire(file, in: window)
        XCTAssertEqual(lease?.file, file)
        XCTAssertTrue(registry.isEditing(in: window))
        XCTAssertFalse(registry.isEditing(in: other))
        XCTAssertNil(registry.acquire(file, in: other))
        let second = try LayerDraft.location(["server", "other", "same-media"])
        let otherLease = try XCTUnwrap(registry.acquire(second, in: other))
        lease = nil
        for _ in 0..<100 where registry.isEditing(in: window) { await Task.yield() }
        XCTAssertFalse(registry.isEditing(in: window))
        XCTAssertTrue(registry.isEditing(in: other))
        XCTAssertNotNil(registry.acquire(file, in: window))
        withExtendedLifetime(otherLease) { /* Keep the resource alive through this point. */ }
    }

    func testClosingRetainedEditorImmediatelyReleasesOnlyItsOwnLease() async throws {
        let registry = LayerEditorRegistry()
        let file = try LayerDraft.location(["server", "account", "reopen"])
        let first = try XCTUnwrap(registry.acquire(file, in: UUID()))
        first.close()
        let reopened = try XCTUnwrap(registry.acquire(file, in: UUID()))
        first.close()
        XCTAssertNil(registry.acquire(file, in: UUID()))
        withExtendedLifetime(reopened) { /* Keep the resource alive through this point. */ }
    }

    func testUnreadableLayerDraftDoesNotOfferPaidReplacement() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("corrupt".utf8).write(to: file)
        var session = LayerEditingSession()
        XCTAssertThrowsError(try session.restore(from: file))
        session.restoreFailed()
        XCTAssertFalse(session.beginPreparation())
        XCTAssertEqual(try Data(contentsOf: file), Data("corrupt".utf8))
    }

    func testCanvasReportsRejectedLayerDocumentInsteadOfWaitingForASave() async throws {
        let rejected = expectation(description: "WebKit rejected the unsupported document")
        let view = LayerCanvas(draft: try LayerDraft(svg: "<svg/>", edits: [:]), onMessage: { _, _ in
            XCTFail("A rejected document cannot be saved")
        }, onError: { message in
            XCTAssertTrue(message.contains("supported layer document"))
            rejected.fulfill()
        })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let previous = scene.keyWindow
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        await fulfillment(of: [rejected], timeout: 30)
    }

    func testInspectorAcceptsOnlyValidColorAndPositionEdits() throws {
        XCTAssertEqual(LayerInspector.hexColor("#ab010c"), "#AB010C")
        XCTAssertEqual(LayerInspector.hexColor("0088FF"), "#0088FF")
        XCTAssertNil(LayerInspector.hexColor("#aabbccff"))
        XCTAssertNil(LayerInspector.hexColor("#000"))
        XCTAssertNil(LayerInspector.hexColor("#ＡＢＣＤＥＦ"))
        XCTAssertNil(LayerInspector.hexColor("url(#bad)"))

        let update: [String: Any] = [
            "dirty": false, "canUndo": false,
            "fields": ["id": 1, "x": 0, "y": 1.2, "canMove": true, "linking": false,
                       "companions": ["Sun"], "color": "#123456", "text": "Boat"]
        ]
        let inspector = LayerInspector()
        try inspector.apply(update)
        XCTAssertEqual(inspector.fields?.companions, ["Sun"])
        XCTAssertEqual(inspector.selectedLabel, "Boat")
        XCTAssertNil(inspector.problem)
        inspector.x = "nan"
        XCTAssertNotNil(inspector.problem)
        inspector.x = "-4,5"
        XCTAssertNil(inspector.problem)
        inspector.hex = "#ABC"
        XCTAssertNotNil(inspector.problem)
        inspector.hex = "345678"
        inspector.text = String(repeating: "a", count: 4001)
        XCTAssertNotNil(inspector.problem)
        inspector.text = "Harbor"
        try inspector.apply(["dirty": true, "canUndo": true])
        XCTAssertEqual(inspector.text, "Harbor")
        XCTAssertEqual(inspector.x, "-4,5")
        XCTAssertTrue(inspector.canUndo)
        XCTAssertTrue(inspector.dirty)
        XCTAssertNil(inspector.problem)
    }

    func testNativeInspectorProtectsCloseAndSnapshotPreservesInheritedPaint() async throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="9999" fill="none"
             style="stroke:#004488;stroke-width:3" onload="unexpected()">
          <rect width="100" height="100" fill="#fafafa"/>
          <text x="4" y="40" textLength="80" lengthAdjust="spacingAndGlyphs">Draft</text>
          <path d="M5 5L95 95"/>
        </svg>
        """
        let opened = expectation(description: "Restored existing draft")
        let ready = expectation(description: "Native inspector received the editable title")
        let inspector = LayerInspector()
        var browser: WKWebView?
        let draft = try LayerDraft(svg: svg, edits: ["1": ["x": 3.45678]])
        let view = LayerCanvas(draft: draft, saveOnOpen: false, onMessage: { message, web in
            if message["type"] as? String == "opened" {
                browser = web
                opened.fulfill()
            } else if message["type"] as? String == "inspector" {
                do { try inspector.receive(message, from: web) }
                catch { XCTFail("Unexpected inspector state") }
                if !inspector.dirty { ready.fulfill() }
            }
        }, onError: { XCTFail($0) })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let previous = scene.keyWindow
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        await fulfillment(of: [opened, ready], timeout: 30)
        let web = try XCTUnwrap(browser)
        XCTAssertEqual(inspector.text, "Draft")
        XCTAssertEqual(inspector.x, "3.46")
        XCTAssertNil(inspector.problem)
        inspector.editText("Work in progress")
        let result = try await web.callAsyncJavaScript("""
            if (gaiaLayers.snapshot().edits[1].x !== 3.45678) throw Error('The stored offset lost precision');
            if (gaiaLayers.snapshot().edits[1].text !== 'Work in progress') throw Error('Native text was lost');
            const widthAfterEdit = value => {
                gaiaLayers.command('text', value, 1);
                const xml = new DOMParser().parseFromString(gaiaLayers.exportSVG(), 'image/svg+xml');
                return xml.querySelector('text').getAttribute('textLength');
            };
            if (widthAfterEdit('Q🎨') !== '32') throw Error('A short replacement was stretched');
            if (widthAfterEdit('Longer title') !== '80') throw Error('A long replacement overflowed');
            if (widthAfterEdit('') !== null) throw Error('An empty label retained its width');
            if (document.querySelector('input, select, aside, footer')) throw Error('Unexpected HTML controls');
            const svg = gaiaLayers.snapshot().svg;
            const root = new DOMParser().parseFromString(svg, 'image/svg+xml').documentElement;
            const title = root.querySelector('text');
            return ['fill','stroke','stroke-width','width','onload'].map(k => root.getAttribute(k) || '')
                .concat(['textLength', 'lengthAdjust'].map(k => title.getAttribute(k) || ''));
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(result as? [String], ["none", "#004488", "3", "100", "", "80", "spacingAndGlyphs"])
        XCTAssertTrue(inspector.dirty)
    }

    func testNativeCanvasOpensPassiveLayersLinksAndExports() async throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 160 100">
          <defs>
            <g id="subject-lamp"><circle cx="22" cy="22" r="9" fill="#ffffff"/></g>
            <text id="title" x="65" y="60" fill="#111111">Studio</text>
            <filter id="soft"><feGaussianBlur stdDeviation="3"/></filter>
          </defs>
          <rect id="glow" x="10" y="10" width="25" height="25" fill="#ffa500" filter="url(#soft)"/>
          <g id="pendant-lamp"><use href="#subject-lamp"/></g>
          <use href="#title"/>
          <script>throw Error("untrusted")</script>
        </svg>
        """
        let opened = expectation(description: "Native bridge receives sanitized scene")
        let exported = expectation(description: "Native bridge receives edited SVG")
        let pngExported = expectation(description: "Edited scene exported as PNG")
        var browser: WKWebView?
        // Older editors could save a movement on the definition at DOM index 1.
        let draft = try LayerDraft(svg: svg, edits: ["1": ["x": 3]])
        let view = LayerCanvas(draft: draft, onMessage: { message, web in
            switch message["type"] as? String {
            case "save":
                XCTAssertFalse((message["svg"] as? String)?.contains("<script") ?? true)
                browser = web
                opened.fulfill()
            case "export" where message["format"] as? String == "png":
                let data = Data(base64Encoded: message["data"] as? String ?? "")
                XCTAssertNotNil(data.flatMap { UIImage(data: $0) })
                pngExported.fulfill()
            case "export":
                let xml = message["data"] as? String ?? ""
                XCTAssertTrue(xml.contains("feGaussianBlur"))
                XCTAssertTrue(xml.contains("data-gaia-link"))
                XCTAssertTrue(xml.contains("translate(3 0)"))
                XCTAssertTrue(xml.contains(">Edited title</text>"))
                XCTAssertEqual(xml.components(separatedBy: "translate(9 0)").count - 1, 2)
                exported.fulfill()
            default: break
            }
        }, onError: { XCTFail($0) })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let previous = scene.keyWindow
        let controller = UIHostingController(rootView: view)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        await fulfillment(of: [opened], timeout: 30)
        let web = try XCTUnwrap(browser)
        _ = try await web.evaluateJavaScript("""
            const options = gaiaLayers.choices();
            const selectLabel = label => {
              const item = options.find(item => item.label.includes(label));
              if (!item) throw Error('Missing layer: ' + label);
              gaiaLayers.command('select', item.id);
            };
            if (options.some(item => item.label === 'subject lamp')) throw Error('Template group is selectable');
            if (gaiaLayers.inspector().id < 6) throw Error('A definition was selected on open');
            selectLabel('Studio');
            gaiaLayers.command('text', 'Edited title', gaiaLayers.inspector().id);
            selectLabel('glow');
            gaiaLayers.command('link');
            selectLabel('pendant lamp');
            gaiaLayers.command('x', 8, gaiaLayers.inspector().id);
            document.getElementById('surface').dispatchEvent(new KeyboardEvent('keydown', {key:'ArrowRight', bubbles:true}));
            gaiaLayers.command('svg');
            """)
        await fulfillment(of: [exported], timeout: 10)
        // Select the text layer, edit its wording and fill, and undo only the color.
        let restoredText = try await web.callAsyncJavaScript("""
            const title = gaiaLayers.choices().find(item => item.label.includes('Studio'));
            gaiaLayers.command('select', title.id);
            gaiaLayers.command('text', 'Evening light', title.id);
            gaiaLayers.command('color', '#00ffaa', title.id);
            gaiaLayers.command('color', '#00bbff', title.id);
            gaiaLayers.command('undo');
            const snapshot = gaiaLayers.snapshot();
            if (!gaiaLayers.open(snapshot)) return null;
            gaiaLayers.command('select', title.id);
            return [gaiaLayers.inspector().text, gaiaLayers.inspector().color];
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(restoredText as? [String], ["Evening light", "#111111"])
        _ = try await web.evaluateJavaScript("gaiaLayers.command('png')")
        await fulfillment(of: [pngExported], timeout: 12)

        _ = try await web.callAsyncJavaScript("""
            await document.getElementById('picture').decode();
            await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
            return document.getElementById('picture').naturalWidth;
            """, arguments: [:], in: nil, contentWorld: .page)
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        let image = try await web.takeSnapshot(configuration: configuration)
        let attachment = XCTAttachment(image: image)
        attachment.name = "Linked lamp and glow in iOS WebKit"
        attachment.lifetime = .keepAlways
        add(attachment)

        // Full-frame cutouts should move without rebuilding the image on each frame.
        let reused = try await web.callAsyncJavaScript("""
            const canvas = document.createElement('canvas');
            canvas.width = canvas.height = 100;
            canvas.getContext('2d').fillRect(10,10,40,40);
            const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">
              <defs><g id="subject"><image width="100" height="100" href="${canvas.toDataURL()}"/></g></defs>
              <g id="glow"><use href="#subject"/></g><g id="lamp"><use href="#subject"/></g>
            </svg>`;
            if (!gaiaLayers.open({svg, edits:{1:{x:2},3:{link:3},5:{link:3}}})) return false;
            const layers = [...document.querySelectorAll('#surface > .bitmap')];
            if (layers.length !== 2) return false;
            await Promise.all(layers.map(image => image.decode()));
            const surface = document.getElementById('surface');
            for (let attempt = 0; attempt < 60 && !surface.hasAttribute('data-bounds'); attempt++)
                await new Promise(resolve => setTimeout(resolve, 30));
            const measured = Number.parseFloat(surface.style.getPropertyValue('--w'));
            if (!Number.isFinite(measured) || Math.abs(measured - 40) > 1) return false;
            if (gaiaLayers.exportSVG().includes('data-bounds')) return false;
            const offsets = () => layers.map(image => image.style.transform).join('|');
            const before = offsets();
            // Let the real async bitmap hit test resolve after the pointer has
            // already moved away. Synthetic pointers have no system capture.
            const picture = document.getElementById('picture');
            surface.setPointerCapture = () => {};
            picture.getBoundingClientRect = () => new DOMRect(0, 0, 100, 100);
            try {
                const point = {pointerId:9, clientX:20, clientY:20, isPrimary:true, button:0};
                const picking = surface.onpointerdown(point);
                surface.onpointerup({...point, type:'pointerup', clientX:25});
                surface.onpointermove({...point, type:'pointermove', clientX:85});
                await picking;
                const final = gaiaLayers.snapshot().edits;
                if (final[3].x !== 5 || final[5].x !== 5) return false;
                gaiaLayers.command('undo');
                if (before !== offsets()) return false;
            } finally {
                delete picture.getBoundingClientRect;
                delete surface.setPointerCapture;
            }
            gaiaLayers.nudge(5,0);
            if (!layers.every(image => image.isConnected && image.style.transform.includes('7%'))) return false;
            gaiaLayers.command('undo');
            if (before !== offsets()) return false;
            // Opacity needs the full SVG renderer, including when reopening from a bitmap stack.
            gaiaLayers.open({svg:svg.replace('id="lamp"', 'id="lamp" opacity="0.5"'), edits:{}});
            await document.getElementById('picture').decode();
            return layers.every(image => !image.isConnected);
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(reused as? Bool, true)
    }

    func testLibraryMediaNotificationResolvesOnlyOnSelectedServer() throws {
        let server = URL(string: "https://preview.example")!
        XCTAssertEqual(AppRouter.libraryDestination("/library?video=clip-1&notificationId=saved", frontend: server)?.mediaId, "clip-1")
        XCTAssertEqual(AppRouter.libraryDestination("/library?music=song-1", frontend: server)?.mediaId, "song-1")
        XCTAssertNil(AppRouter.libraryDestination("https://other.example/library?music=song-1", frontend: server))
        XCTAssertNil(AppRouter.libraryDestination("/library?video=a&music=b", frontend: server))
        XCTAssertNotNil(AppRouter.libraryDestination("/library", frontend: server))
        XCTAssertNil(AppRouter.libraryDestination("https://other.example/library?video=clip-1", frontend: server))
        XCTAssertNil(AppRouter.libraryDestination("/library?video=a&video=b", frontend: server))
    }
}

final class VoiceConversationPresenceTests: XCTestCase {
    @MainActor
    func testDismissedDeskChatRestoresItsPresenterWithoutReplacingAnotherChatOrCall() {
        let session = AppSessionStore()
        let defaults = UserDefaults.standard
        let key = PushNotificationManager.activeConversationIdDefaultsKey
        let previous = defaults.string(forKey: key)
        defer { defaults.set(previous, forKey: key) }

        session.setActiveConversation("desk-chat")
        session.restoreActiveConversationIfVacant("presenter")
        XCTAssertEqual(session.activeConversationId, "desk-chat")

        let call = UUID()
        session.setPresentedVoiceConversation("call", owner: call)
        session.setActiveConversation(nil)
        session.restoreActiveConversationIfVacant("presenter")
        XCTAssertEqual(session.activeConversationId, "presenter")
        XCTAssertEqual(defaults.string(forKey: key), "call")
        session.setPresentedVoiceConversation(nil, owner: call)
        XCTAssertEqual(defaults.string(forKey: key), "presenter")
    }

    @MainActor
    func testStandaloneCallTakesPrecedenceOverChatUntilItEnds() {
        let session = AppSessionStore()
        let defaults = UserDefaults.standard
        let key = PushNotificationManager.activeConversationIdDefaultsKey
        let previous = defaults.string(forKey: key)
        defer { defaults.set(previous, forKey: key) }

        let firstCall = UUID()
        let secondCall = UUID()
        session.setActiveConversation("chat")
        XCTAssertEqual(defaults.string(forKey: key), "chat")

        session.setPresentedVoiceConversation("voice-1", owner: firstCall)
        XCTAssertEqual(defaults.string(forKey: key), "voice-1")
        session.setActiveConversation("other-chat")
        XCTAssertEqual(defaults.string(forKey: key), "voice-1")

        session.setPresentedVoiceConversation("voice-2", owner: secondCall)
        session.setPresentedVoiceConversation(nil, owner: firstCall)
        XCTAssertEqual(defaults.string(forKey: key), "voice-2")

        session.setPresentedVoiceConversation(nil, owner: secondCall)
        XCTAssertEqual(defaults.string(forKey: key), "other-chat")
        session.setActiveConversation(nil)
        XCTAssertNil(defaults.string(forKey: key))
    }
}

final class ActivityNavigationTests: XCTestCase {
    func testWaitDetailKeepsAdditionalEvidenceAndAvoidsRepeatingTheSameTime() throws {
        let instant = "2027-01-04T19:00:00.000Z"
        func wait(_ detail: String) throws -> Delegation.Step {
            let input = ["kind": "wait", "status": "pending", "label": "wait " + instant, "detail": detail]
            return try JSONDecoder().decode(Delegation.Step.self, from: JSONSerialization.data(withJSONObject: input))
        }
        XCTAssertTrue(try wait("Wait until " + instant).repeatsWaitTime)
        XCTAssertFalse(try wait("Wait until " + instant + " for the next release").repeatsWaitTime)
    }

    func testReleaseReferencesAreScopedToTheEarlierRepositoryTagAndDraft() {
        let steps = [
            "merge team/sdk#3 HEAD main BASE",
            "merge team/app#7 OTHER develop BEFORE",
            "tag team/sdk v1.2.3 @1",
            "draft-release team/sdk v1.2.3 @1",
            "dispatch team/sdk 123 v1.2.3 @1",
            "publish team/sdk @4 v1.2.3 @1",
            "after 1,6: published team/sdk v1.2.3 @1",
            "provenance team/sdk @team/sdk@1.2.3 latest @1",
            "build team/app @2 Integration tests",
            "sync team/app @2 develop"
        ]
        let plan = ReleasePlan(steps)
        XCTAssertEqual(plan.writes, 6)
        XCTAssertNil(plan.problem)
        XCTAssertEqual(plan.outputs.map(\.token), ["@1", "@2", "@3", "@4"])
        for line in ["publish team/sdk @3 v1.2.3 @1", "published team/sdk v1.2.3 @2",
                     "draft-release team/sdk v1.2.4 @1", "dispatch team/sdk 123 v1.2.3 @2",
                     "publish team/sdk @4 v1.2.4 @1", "tag team/app v1.2.3 @12",
                     "provenance team/app @team/sdk@1.2.3 latest @1", "build team/sdk @0 Tests"] {
            XCTAssertNotNil(ReleasePlan(steps + [line]).problem, line)
        }
        XCTAssertNil(ReleasePlan(["npm @scope/name@1.2.3", "Check with @team"]).problem)
    }

    func testExplicitDependenciesRequireEarlierStepsAndTheReferencedMerge() {
        let steps = ["merge team/sdk#3 HEAD main BASE", "after 1: build team/sdk @1 CI: Run tests"]
        let plan = ReleasePlan(steps)
        XCTAssertNil(plan.problem)
        XCTAssertEqual(plan.kinds, ["merge", "build"])
        XCTAssertEqual(ReleasePlan.split(steps[1]).command, "build team/sdk @1 CI: Run tests")
        XCTAssertNil(ReleasePlan(steps + ["after none: npm @team/sdk@1.2.3"]).problem)
        XCTAssertNil(ReleasePlan(["After lunch: Call the team"]).problem)
        for invalid in ["after none: merge team/app#7 OTHER develop BEFORE", "after 2: published team/sdk v1.2.3 @1",
                        "after none: build team/sdk @1 Tests", "after 1: wait 2027-01-01T00:00:00Z",
                        "after 1,1: build team/sdk @1 Tests", "after 3: npm @team/sdk@1.2.3"] {
            XCTAssertNotNil(ReleasePlan(steps + [invalid]).problem, invalid)
        }
    }

    @MainActor
    func testOverlappingActivityPagesUseNewestRevisionInOriginalPosition() throws {
        func item(_ id: String, _ revision: Int) throws -> ActivityItem {
            let payload: [String: Any] = ["id": id, "sourceId": id, "title": "Task", "source": "task",
                                          "detail": "Ready", "needsYou": false, "status": "completed",
                                          "updatedAt": "2027-01-01T00:00:00Z", "revision": revision, "actions": []]
            return try JSONDecoder().decode(ActivityItem.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        let first = try [item("a", 2), item("b", 2)]
        let second = try [item("b", 4), item("c", 1), item("a", 1)]
        let visible = ActivityViewModel.combine(first, second)
        XCTAssertEqual(visible.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(visible.map(\.revision), [2, 4, 1])
    }

    func testDependencyPinsAreExactAndBoundedByResolverSupport() {
        let pins = "@demo/core@1.2.3  tools@2.0.0-rc.1"
        XCTAssertEqual(DependencyPins.parse(pins, fullResolver: true), "@demo/core@1.2.3 tools@2.0.0-rc.1")
        XCTAssertNil(DependencyPins.parse(pins, fullResolver: false))
        XCTAssertEqual(DependencyPins.parse("abc@1.2.3", fullResolver: false), "abc@1.2.3")
        for invalid in ["", "a@^1.0.0", "a@latest", "a@1.0.0 a@2.0.0", "a@1.2.3\nb@2.3.4",
                        (0...6).map({ "dep\($0)@1.2.3" }).joined(separator: " ")] {
            XCTAssertNil(DependencyPins.parse(invalid, fullResolver: true))
        }
    }

    func testPreparedPatchRequiresABoundedNewBranch() {
        let source = "gaia/review-1.0"
        XCTAssertTrue(PatchProposal.valid(branch: source))
        XCTAssertTrue(PatchProposal.valid(target: "develop", from: source))
        for invalid in ["", source, "branch/../dev", "main\nmerge", "other//test", "not a branch"] {
            XCTAssertFalse(PatchProposal.valid(target: invalid, from: source))
        }
        for bad in ["main", "gaia/", "gaia/.foo", "gaia/bar/", "gaia/../secret", "gaia/b.lock",
                    "gaia/one two", "gaia/x\npublish repo", "gaia/a/b/c/d/e"] {
            XCTAssertFalse(PatchProposal.valid(branch: bad), bad)
        }
    }

    func testReleaseOperationLabelsCoverEverySDKAction() {
        XCTAssertEqual(Set(ReleaseOperation.allCases.map(\.rawValue)), Set(Delegation.releaseOperations))
        for action in ReleaseOperation.allCases {
            XCTAssertTrue(action.example.hasPrefix(action.rawValue + " "))
            XCTAssertFalse(action.risk.isEmpty)
        }
    }

    func testReminderReviewUsesThePinnedInstantAndPreservesMessage() throws {
        let raw = #"{"kind":"remind","status":"pending","detail":"","label":"remind 2027-11-07T01:30:00-05:00 Check the meeting time"}"#
        let step = try JSONDecoder().decode(Delegation.Step.self, from: Data(raw.utf8))
        let date = try XCTUnwrap(InsightClock.date("2027-11-07T06:30:00Z"))
        XCTAssertTrue(step.readableLabel.contains(date.formatted(date: .abbreviated, time: .standard)))
        XCTAssertTrue(step.readableLabel.hasSuffix("Check the meeting time"))
    }

    @MainActor func testAdviceCanOnlyAppendOneUniqueReadCheckWithinTheDraftLimit() {
        let pin = String(repeating: "a", count: 40)
        let other = String(repeating: "b", count: 40)
        let existing = ["sync owner/repo \(pin) main"]
        let valid = "build owner/repo \(pin) Check iOS"
        XCTAssertTrue(ActivityAdviceSection.canAppend(valid, to: existing, limit: 2))
        XCTAssertTrue(ActivityAdviceSection.canAppend(valid, to: ["after none: published owner/repo v1 \(pin)"], limit: 2))
        for check in ["", "npm @example/sdk@1.0.0", "release owner/repo v1", "after none: \(valid)",
                      "wait 5", "merge owner/repo#4", "remind 2027-01-01", "build owner/repo @1 Check",
                      "build owner/repo abcdef Check", "build owner/repo \(pin.uppercased()) Check",
                      "build owner/repo \(pin)", "build owner/repo \(pin)  Check", "build owner/repo \(other) Check",
                      "build owner/other \(pin) Check", valid + "\n", valid + "\rpublish", valid + "\u{2028}next",
                      valid + "\u{2029}", valid + "\u{85}", valid + "\u{0}", valid + "\tcommand"] {
            XCTAssertFalse(ActivityAdviceSection.canAppend(check, to: existing, limit: 2), check)
        }
        XCTAssertFalse(ActivityAdviceSection.canAppend(valid, to: existing, limit: 1))
        XCTAssertFalse(ActivityAdviceSection.canAppend(valid, to: ["after none: \(valid)"], limit: 2))
        XCTAssertFalse(ActivityAdviceSection.canAppend(valid, to: existing + ["sync owner/repo \(other) main"], limit: 3))
    }

    func testFreshAndUnverifiedVoiceCallsExcludeSelectedPrivateTools() {
        let tools = ["delegation", "get_delegation", "list_activity", "find_work", "propose_delegation",
                     "control_tracking", "request_delegation_change", "explain_outcome", "get_briefing",
                     "plan_next_steps", "use_routine", "propose_routine", "review_situations", "search"]
        XCTAssertEqual(ActivityCallPolicy.selected(tools, fresh: true), ["search"])
        XCTAssertEqual(ActivityCallPolicy.selected(tools, fresh: nil), ["search"])
        XCTAssertEqual(ActivityCallPolicy.selected(tools, fresh: false), tools)
        XCTAssertNil(ActivityCallPolicy.selected(nil, fresh: true))
    }

    func testPushRequiresStrictSameOriginAndMatchingTarget() throws {
        let front = try XCTUnwrap(URL(string: "https://owner.example"))
        let link = "https://owner.example/activity/plan-12"
        let valid = try XCTUnwrap(AppRouter.activityTarget(id: "plan-12", href: link, frontend: front))
        XCTAssertTrue(valid.activity)
        XCTAssertEqual(valid.id, "plan-12")
        XCTAssertNil(AppRouter.activityTarget(id: "plan-13", href: link, frontend: front))
        XCTAssertNil(AppRouter.insightDestination(link, frontend: front))
        for malformed in ["//other.example/activity/id", "https://other.example/activity/id",
                          "/activity/id?approve=1", "/activity/../admin", "/activity/a%2Fb",
                          "/activity/id#extra", "https://name@owner.example/activity/id"] {
            XCTAssertNil(AppRouter.activityDestination(malformed, frontend: front))
        }
    }

    func testAssignmentAlertKeepsOnlyItsOwnRoutingFields() throws {
        let id = UUID().uuidString
        let assignment = UUID().uuidString
        let path = "/activity/" + assignment
        let data = ["notificationId": id, "notificationType": "activity.updated", "url": path]
        let info = AppNotificationDelegate.normalizedUserInfo(from: [
            "aps": ["alert": ["title": "GAIA Activity"]], "data": data
        ])
        XCTAssertEqual(info.count, 2)
        for key in ["notificationType", "notificationId", "url"] {
            let conflict: [AnyHashable: Any] = ["data": data, key: "other"]
            XCTAssertTrue(AppNotificationDelegate.normalizedUserInfo(from: conflict).isEmpty)
        }
        let handoff = InsightPushHandoff()
        let site = URL(string: "https://owner.example")
        let request = try XCTUnwrap(handoff.capture(info, frontend: site))
        let tapped = try XCTUnwrap(handoff.take(request))
        XCTAssertEqual(tapped.id, assignment)
        XCTAssertEqual(tapped.pushNotificationID, id)
        for key in ["notificationId", "url"] {
            var incomplete = data
            incomplete.removeValue(forKey: key)
            let info = AppNotificationDelegate.normalizedUserInfo(from: [
                "data": incomplete, "notificationId": id, "url": path
            ])
            XCTAssertTrue(info.isEmpty)
        }
        var mismatched = data
        mismatched["url"] = "/conversations/other"
        XCTAssertTrue(AppNotificationDelegate.normalizedUserInfo(from: mismatched).isEmpty)
    }

    func testMalformedActivityNotificationsCannotUseAnUnrelatedPushRoute() {
        let id = UUID().uuidString
        let path = "/activity/" + UUID().uuidString
        for link in ["/activity", "/activity/abc", path + "?open=1", path + "#other",
                     path + "/conversations/other", "/conversations/other"] {
            let info = ["notificationId": id, "notificationType": "activity.updated", "url": link]
            XCTAssertTrue(AppNotificationDelegate.normalizedUserInfo(from: info).isEmpty, link)
        }
        let payload = ["notificationId": id, "notificationType": "task.completed", "url": path]
        for outer: [AnyHashable: Any] in [
            ["data": payload], ["data": payload, "notificationType": "activity.updated"],
            ["notificationId": id, "url": path, "data": ["url": "/conversations/other"]],
            ["data": ["notificationId": id, "url": path]]
        ] {
            XCTAssertTrue(AppNotificationDelegate.normalizedUserInfo(from: outer).isEmpty)
        }
    }

    func testAssignmentInboxRequiresConsistentActionAndTarget() {
        let site = URL(string: "https://owner.example")
        let assignment = UUID().uuidString
        func notice(_ type: String = "activity.updated", _ action: String = "open_activity",
                    archived: Bool = false, detail: String? = nil, invalidID: Bool = false,
                    missingTarget: Bool = false) -> AppNotification {
            AppNotification(id: invalidID ? "../" : UUID().uuidString, userId: "owner", type: type, title: "", preview: "", body: nil,
                read: false, archived: archived, priority: "normal",
                action: .init(type: action, targetId: missingTarget ? nil : assignment, href: "/activity/" + assignment, label: nil,
                              data: ["assignmentId": .string(detail ?? assignment)]),
                sourceType: nil, sourceId: nil, metadata: nil, createdAt: "", updatedAt: "", readAt: nil, archivedAt: nil)
        }
        XCTAssertEqual(AppRouter.activityTarget(notice(), frontend: site)?.id, assignment)
        XCTAssertNil(AppRouter.activityTarget(notice("insight.available"), frontend: site))
        XCTAssertNil(AppRouter.activityTarget(notice("activity.updated", "open_conversation"), frontend: site))
        XCTAssertNil(AppRouter.activityTarget(notice(archived: true), frontend: site))
        XCTAssertNil(AppRouter.activityTarget(notice(invalidID: true), frontend: site))
        XCTAssertNil(AppRouter.activityTarget(notice(missingTarget: true), frontend: site))
        XCTAssertNil(AppRouter.activityTarget(notice(detail: UUID().uuidString), frontend: site))
    }

    private struct ActivityFixture: ActivityServices {
        let client: GaiaClient
        var activity: ActivityClient { client.activity }
        var insights: InsightsClient { client.insights }
        var workflowsService: WorkflowsService { client.workflows }
    }

    @MainActor private func activityFixture() -> ActivityFixture {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubDeviceURLProtocol.self]
        return ActivityFixture(client: GaiaClient(endpoint: URL(string: "https://review.example.test/api/v1")!,
                                                   session: URLSession(configuration: config)) { _ in "fixture" })
    }

    @MainActor private func activityAPI() -> ActivityClient { activityFixture().activity }

    private static let activityAccess = Data(#"{"enabled":true,"mode":"execute","context":false,"maxSteps":4,"frozen":false,"policyRevision":1}"#.utf8)
    private static let activityPage = Data(#"""
    {"nextCursor":"next","needsYou":0,"active":1,"partial":[],"asOf":"2027-01-01T00:00:00Z",
     "items":[{"id":"a","sourceId":"a","title":"Task","source":"task","detail":"Ready","needsYou":false,
               "status":"running","updatedAt":"2027-01-01T00:00:00Z","revision":1,"actions":[]}]}
    """#.utf8)

    @MainActor func testActivityPaginationKeepsDestinationLabelsAndRowsWhenCursorRepeats() async {
        let blocked = expectation(description: "Project catalog loading")
        let resume = DispatchSemaphore(value: 0)
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            switch request.url?.lastPathComponent {
            case "capabilities": return (200, Self.activityAccess)
            case "activity": return (200, Self.activityPage)
            case "projects":
                blocked.fulfill()
                XCTAssertEqual(resume.wait(timeout: .now() + 8), .success)
                return (200, Data(#"[{"id":"70d95451-26d8-4f1a-a0b4-3c9011803041","name":"Observatory"}]"#.utf8))
            case "assistants": return (200, Data(#"{"assistants":[]}"#.utf8))
            default: return (404, Data())
            }
        }
        let model = ActivityViewModel(services: activityFixture())
        await model.load(.now)
        let labels = Task { await model.destinations() }
        await fulfillment(of: [blocked], timeout: 4)
        // The main actor releases the catalog when the second page's load suspends.
        Task { @MainActor in resume.signal() }
        await model.load(.now, more: true)
        await labels.value
        XCTAssertEqual(model.sources.map(\.label), ["Observatory"])
        XCTAssertEqual(model.items.map(\.id), ["a"])
        XCTAssertNil(model.issue)
        XCTAssertNotNil(model.moreIssue)
        XCTAssertFalse(model.loading)
    }

    @MainActor func testLatePolicyResponseCannotRepopulateClearedActivity() async throws {
        let blocked = expectation(description: "Policy update in flight")
        let resume = DispatchSemaphore(value: 0)
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            switch request.url?.lastPathComponent {
            case "capabilities": return (200, Self.activityAccess)
            case "activity": return (200, Self.activityPage)
            case "policy":
                blocked.fulfill()
                XCTAssertEqual(resume.wait(timeout: .now() + 8), .success)
                return (200, Data(#"{"enabled":true,"mode":"execute","context":false,"maxSteps":4,"frozen":true,"policyRevision":2}"#.utf8))
            default: return (404, Data())
            }
        }
        let model = ActivityViewModel(services: activityFixture())
        await model.load(.now)
        let access = try XCTUnwrap(model.capabilities)
        let save = Task { await model.toggleFreeze(access) }
        await fulfillment(of: [blocked], timeout: 4)
        model.clear()
        resume.signal()
        await save.value
        XCTAssertNil(model.capabilities)
        XCTAssertNil(model.issue)
        XCTAssertFalse(model.changingPolicy)
    }

    private static func snapshot(_ revision: Int, completed: Int = 0) -> Data {
        Data(#"""
        {"revision":\#(revision),"asOf":"2026-12-31T23:59:59Z","partial":[],"total":0,"items":[],
         "alerts":"inbox","learning":false,"routines":[],"lessons":[],"suggestions":[],
         "goals":[{"id":"70d95451-26d8-4f1a-a0b4-3c9011803041","title":"Meeting",
                   "milestones":["Check notes","Send agenda"],"completed":\#(completed),
                   "status":"active","assignmentIds":[]}]}
        """#.utf8)
    }

    @MainActor func testActivityPollInvalidatesEarlierConfirmationWithoutWriting() async throws {
        let reads = RequestCounter()
        let writes = RequestCounter()
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            if request.httpMethod == "POST" { writes.increment() }
            reads.increment()
            return (200, Self.snapshot(reads.value, completed: reads.value == 1 ? 0 : 1))
        }
        let model = ActivityContinuityModel(api: activityAPI())
        await model.load()
        let before = try XCTUnwrap(model.state)
        let goal = try XCTUnwrap(before.briefing.goals.first)
        await model.load()
        XCTAssertEqual(model.state?.briefing.goals.first?.completed, 1)
        let result = await model.save(.goal(.advance, id: goal.id), on: before)
        XCTAssertNil(result)
        XCTAssertNotNil(model.issue)
        XCTAssertEqual(writes.value, 0)
    }

    @MainActor func testScopeChangeDuringConflictCannotRestoreOldStateOrRepeatTheWrite() async throws {
        let blocked = expectation(description: "Conflict reload started")
        let resume = DispatchSemaphore(value: 0)
        let writes = RequestCounter()
        let project = InsightScope(projectId: UUID().uuidString)
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            if request.httpMethod == "POST" {
                writes.increment()
                return (409, Data())
            }
            if request.url?.query != nil { return (200, Self.snapshot(1)) }
            if writes.value > 0 {
                blocked.fulfill()
                XCTAssertEqual(resume.wait(timeout: .now() + 8), .success)
                return (200, Self.snapshot(2, completed: 1))
            }
            return (200, Self.snapshot(1))
        }
        let model = ActivityContinuityModel(api: activityAPI())
        await model.load()
        let personal = try XCTUnwrap(model.state)
        let write = Task { await model.save(.seen, on: personal) }
        await fulfillment(of: [blocked], timeout: 4)
        model.page = .objectives
        await model.load(project)
        XCTAssertNil(model.state)
        XCTAssertNil(model.page)
        resume.signal()
        let result = await write.value
        XCTAssertNil(result)
        for _ in 0..<100 where model.state == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.state?.scope, project)
        XCTAssertNil(model.issue)
        XCTAssertTrue(model.canEdit)
        let stale = await model.save(.seen, on: personal)
        XCTAssertNil(stale)
        XCTAssertEqual(writes.value, 1)
    }

    @MainActor func testActivityAndNotificationTapsExpireWhenOnlyTheAPIChanges() throws {
        let previous = UserDefaults.standard.data(forKey: ServerProfile.storageKey)
        defer { UserDefaults.standard.set(previous, forKey: ServerProfile.storageKey) }
        let root = try XCTUnwrap(URL(string: "https://review.example.test"))
        try ServerProfile(issuer: root, frontend: root, api: root.appending(path: "api/v1")).save()
        let route = try XCTUnwrap(AppRouter.activityDestination("/activity/" + UUID().uuidString, frontend: root))
        let model = ActivityContinuityModel(api: activityAPI())
        let detail = DelegationReviewModel(UUID().uuidString, api: activityAPI())
        XCTAssertTrue(model.current && detail.current && route.isCurrent)
        try ServerProfile(issuer: root, frontend: root, api: root.appending(path: "api/v2")).save()
        XCTAssertFalse(model.current)
        XCTAssertFalse(detail.current)
        XCTAssertFalse(route.isCurrent)
    }

    func testColdActivityTapCanOnlyBeConsumedOnce() throws {
        let relay = InsightPushHandoff()
        let data = [PushNotificationManager.notificationURLUserInfoKey: "/activity/plan-3",
                    PushNotificationManager.notificationIdUserInfoKey: "notice-2"]
        let start = ContinuousClock.now
        let front = URL(string: "https://owner.example")
        let key = try XCTUnwrap(relay.capture(data, frontend: front, now: start))
        let tap = try XCTUnwrap(relay.take(key, now: start.advanced(by: .seconds(1))))
        XCTAssertTrue(tap.activity)
        XCTAssertEqual(tap.id, "plan-3")
        XCTAssertEqual(tap.pushNotificationID, "notice-2")
        XCTAssertNil(relay.take(key))
        XCTAssertNotNil(relay.capture(data, frontend: front, now: start))
        XCTAssertNil(relay.take(now: start.advanced(by: .seconds(121))))
    }
}

final class InsightNavigationTests: XCTestCase {
    func testPlanningInputsNoticeTrackedProgressAtTheSameRevision() throws {
        func goal(_ id: String, verified: Bool) throws -> InsightGoal {
            let data = Data(#"""
            {"id":"\#(id)","title":"Release","state":"active","matches":[],"steps":[
              {"label":"pr owner/repo#42","done":\#(verified),"detail":""},
              {"label":"Review notes","done":false,"detail":""}]}
            """#.utf8)
            return try JSONDecoder().decode(InsightGoal.self, from: data)
        }
        let pending = try goal("release", verified: false)
        let verified = try goal("release", verified: true)
        let other = try goal("other", verified: true)
        let inputs = InsightPlanningInputs(revision: 12, goals: [pending, other])
        XCTAssertEqual(inputs, InsightPlanningInputs(revision: 12, goals: [other, pending]))
        XCTAssertNotEqual(inputs, InsightPlanningInputs(revision: 12, goals: [verified, other]))
        XCTAssertNotEqual(inputs, InsightPlanningInputs(revision: 13, goals: [pending, other]))
        XCTAssertTrue(pending.canCompareDependencyTiming)
        XCTAssertFalse(verified.canCompareDependencyTiming)
    }

    @MainActor
    func testSpokenBriefingsRequireBothVoicePermissions() {
        XCTAssertNotNil(InsightContinuityModel.spokenRequirement(serverAllowsVoice: false, ownerAllowsVoice: true))
        XCTAssertNotNil(InsightContinuityModel.spokenRequirement(serverAllowsVoice: false, ownerAllowsVoice: false))
        XCTAssertNotNil(InsightContinuityModel.spokenRequirement(serverAllowsVoice: true, ownerAllowsVoice: false))
        XCTAssertNil(InsightContinuityModel.spokenRequirement(serverAllowsVoice: true, ownerAllowsVoice: true))
    }

    @MainActor
    func testOutlookDetailShowsOneLocalizedStartTime() {
        let start = "2026-12-23T14:00:00Z"
        for summary in ["Estimated latest start · Dec 23, 2:00 PM UTC.", "Start by Dec 23, 2:00 PM UTC to finish on time."] {
            XCTAssertNil(InsightOutlookView.detailSummary(summary, startBy: start))
            XCTAssertEqual(InsightOutlookView.detailSummary(summary, startBy: nil), summary)
        }
        let risk = "Review is still waiting on approval."
        XCTAssertEqual(InsightOutlookView.detailSummary(risk, startBy: start), risk)
    }

    func testConfirmationNamesTheTypeOfChatBeforeCreatingIt() {
        for action in ["create_reminder", "create_watcher", "create_workflow_draft"] {
            let confirmation = InsightConfirmation(action: action)
            XCTAssertEqual(confirmation, .approval)
            XCTAssertTrue(confirmation.explanation?.contains("regular chat") == true)
        }
        XCTAssertEqual(InsightConfirmation(action: "delegate_checklist"), .checklist)
        XCTAssertNil(InsightConfirmation(action: "draft").explanation)
    }

    func testActivityResumesOnlyOutstandingRuns() throws {
        for status in ["review_requested", "queued", "running", "created", "uncertain", "completed"] {
            let data = Data(#"{"status":"\#(status)","action":"create_watcher","at":"2026-01-01T00:00:00Z","conversationId":"chat","runId":"run"}"#.utf8)
            let activity = try JSONDecoder().decode(InsightActivity.self, from: data)
            let pending = ["review_requested", "queued", "running"].contains(status)
            XCTAssertEqual(activity.pendingRunID, pending ? "run" : nil)
        }
    }

    func testBehaviorLabelsDescribeActionsWithoutInferringPreferences() throws {
        let reasons = [
            "behavior_snoozed": "You snoozed this update",
            "behavior_dismissed": "You dismissed this update",
            "behavior_resolved_early": "You resolved this before an alert",
            "behavior_investigated": "You asked GAIA to investigate",
        ]
        for (reason, expected) in reasons {
            let data = Data(#"{"id":"action","reason":"\#(reason)","kind":"meeting","expiresAt":"2027-01-01T00:00:00Z"}"#.utf8)
            let signal = try JSONDecoder().decode(InsightContinuity.Signal.self, from: data)
            XCTAssertEqual(signal.reasonLabel, expected)
        }
    }

    private func reviewAPI() -> InsightsClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubDeviceURLProtocol.self]
        return GaiaClient(endpoint: URL(string: "https://review.example.test/api/v1")!,
                          session: URLSession(configuration: config)) { _ in "fixture" }.insights
    }

    @MainActor func testSwitchingServersInvalidatesPrivateViewsEvenBeforeCredentialRotation() throws {
        let previous = UserDefaults.standard.data(forKey: ServerProfile.storageKey)
        defer { UserDefaults.standard.set(previous, forKey: ServerProfile.storageKey) }
        let client = reviewAPI()
        let first = try XCTUnwrap(URL(string: "https://review.example.test"))
        try ServerProfile(issuer: first, frontend: first, api: first.appending(path: "api/v1")).save()
        let settings = InsightPreferencesModel(api: client)
        let review = InsightReviewModel(api: client, scope: .personal, kind: .catchUp)
        XCTAssertTrue(settings.isCurrent)
        XCTAssertTrue(review.isCurrent)
        let second = try XCTUnwrap(URL(string: "https://other.example.test"))
        try ServerProfile(issuer: second, frontend: second, api: second.appending(path: "api/v1")).save()
        XCTAssertFalse(settings.isCurrent)
        XCTAssertFalse(review.isCurrent)
    }

    @MainActor func testDeliveryResponsesRequireTheDisplayedRevisionScopeAndConsent() async throws {
        let writes = RequestCounter()
        let learned = RequestCounter()
        let revoked = RequestCounter()
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            switch request.url?.lastPathComponent {
            case "status":
                return (200, Data(#"{"available":true,"running":true,"shadow":false,"actionsEnabled":true,"modelEnabled":false,"reliabilityEnabled":true,"serverTime":"2026-01-01T00:00:00Z"}"#.utf8))
            case "preferences":
                var rules = InsightReliability()
                rules.learnOutcomes = learned.value > 0
                let policy = String(decoding: try JSONEncoder().encode(rules), as: UTF8.self)
                return (200, Data(#"{"revision":1,"enabled":true,"paused":false,"level":"balanced","categories":["commitment"],"sources":["memory","project:p"],"timeZone":"UTC","quietStart":"22:00","quietEnd":"08:00","dailyLimit":3,"voice":false,"personalize":true,"model":false,"investigate":false,"toast":false,"push":false,"reliability":\#(policy)}"#.utf8))
            case "card", "response":
                if request.httpMethod == "POST" { writes.increment() }
                let project = revoked.value == 0 ? "p" : "other"
                return (200, Data(#"""
                {"id":"card","revision":3,"projectId":"\#(project)","title":"Check deadline","summary":"Tomorrow",
                "why":"Deadline approaching","kind":"commitment","classification":"verified","state":"active",
                "urgent":false,"read":false,"createdAt":"2026-01-01T00:00:00Z","verifiedAt":"2026-01-01T00:00:00Z",
                "expiresAt":"2026-01-02T00:00:00Z","actions":[],"evidence":[],"priority":"critical",
                "delivery":{"stage":"verified","events":[],"attempts":0,"acknowledged":false,"protected":false,"canProtect":true}}
                """#.utf8))
            default: XCTFail("Unexpected delivery request"); return (404, Data())
            }
        }
        let model = InsightDetailModel(api: reviewAPI(), id: "card", scope: .init(projectId: "p"))
        await model.load()
        XCTAssertEqual(model.item?.highlightedPriority, "Critical")
        XCTAssertTrue(model.deliveryHint?.contains("Project alerts") == true)
        XCTAssertFalse(model.learnOutcomes)
        let declined = await model.respondToDelivery(.useful, revision: 3)
        XCTAssertFalse(declined)
        learned.increment()
        await model.load()
        XCTAssertTrue(model.learnOutcomes)
        let stale = await model.respondToDelivery(.protect, revision: 2)
        XCTAssertFalse(stale)
        XCTAssertEqual(writes.value, 0)
        let accepted = await model.respondToDelivery(.useful, revision: 3)
        XCTAssertTrue(accepted)
        XCTAssertEqual(writes.value, 1)
        revoked.increment()
        await model.load()
        XCTAssertNil(model.item)
        XCTAssertFalse(model.learnOutcomes)
        XCTAssertNil(model.deliveryHint)
    }

    @MainActor func testContinuityConflictReplacesOldGoalsAndWithdrawalClearsContent() async throws {
        let writes = RequestCounter()
        let blocked = RequestCounter()
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            switch request.url?.lastPathComponent {
            case "status":
                return (200, Data(#"{"available":true,"running":true,"shadow":false,"actionsEnabled":true,"modelEnabled":false,"continuityEnabled":true,"serverTime":"2026-01-01T00:00:00Z"}"#.utf8))
            case "preferences":
                return (200, Data(#"{"revision":1,"enabled":true,"paused":false,"level":"balanced","categories":["dependency"],"sources":["memory","project:p"],"timeZone":"UTC","quietStart":"22:00","quietEnd":"08:00","dailyLimit":3,"voice":false,"personalize":false,"model":false,"investigate":false,"toast":false,"push":false}"#.utf8))
            case "continuity":
                if request.httpMethod == "POST" {
                    writes.increment()
                    return (409, Data())
                }
                XCTAssertEqual(request.url?.query, "projectId=p")
                if blocked.value > 0 { return (404, Data()) }
                let title = writes.value == 0 ? "Previous" : "Updated"
                let revision = writes.value == 0 ? 1 : 2
                return (200, Data(#"""
                {"revision":\#(revision),"rememberFeedback":false,"smartCatchUp":true,
                 "backgroundInvestigations":false,"reviewBehavior":false,"investigationLimit":6,
                 "goals":[{"id":"g","state":"active","title":"\#(title)",
                           "steps":[{"label":"Step","done":false,"detail":""}],"matches":["card"]}],
                 "situations":[{"id":"g","title":"\#(title)","summary":"Check the schedule",
                                "updatedAt":"2026-12-14T10:00:00Z","history":[],
                                "links":[{"itemId":"card","title":"\#(title)",
                                          "reason":"Similar topic","relationship":"suggested"}]}],
                 "groups":[],"signals":[],"reflections":[]}
                """#.utf8))
            default: XCTFail("Unexpected request"); return (404, Data())
            }
        }
        let model = InsightContinuityModel(api: reviewAPI(), scope: .init(projectId: "p"))
        await model.load()
        XCTAssertEqual(model.page?.goals.first?.title, "Previous")
        XCTAssertEqual(model.page?.situations.first?.links.first?.title, "Previous")
        XCTAssertTrue(model.linkedIDs.isEmpty, "A possible link appeared as verified evidence in the goal.")
        await model.submit(.situationLink(id: "g", itemId: "card", decision: .confirm), revision: 1)
        XCTAssertEqual(model.page?.revision, 2)
        XCTAssertEqual(model.page?.goals.first?.title, "Updated")
        XCTAssertEqual(model.page?.situations.first?.links.first?.title, "Updated")
        XCTAssertNotNil(model.notice)
        await model.submit(.deleteGoal(id: "g"), revision: 1)
        XCTAssertEqual(writes.value, 1)
        blocked.increment()
        await model.load()
        XCTAssertNil(model.page)
        XCTAssertTrue(model.linkedIDs.isEmpty)
        XCTAssertNil(model.preferences)
        XCTAssertTrue(model.titles.isEmpty)
        XCTAssertNotNil(model.error)
    }

    @MainActor func testContinuityUnavailableOnLegacyOrPreviewServer() async throws {
        defer { StubDeviceURLProtocol.handler = nil }
        for capability in ["", #","continuityEnabled":true"#] {
            StubDeviceURLProtocol.handler = { request in
                XCTAssertEqual(request.url?.lastPathComponent, "status")
                let shadow = !capability.isEmpty
                return (200, Data(#"{"available":true,"running":true,"shadow":\#(shadow),"actionsEnabled":true,"modelEnabled":false,"serverTime":"2026-01-01T00:00:00Z"\#(capability)}"#.utf8))
            }
            let model = InsightContinuityModel(api: reviewAPI(), scope: .personal)
            await model.load()
            XCTAssertNil(model.page)
            XCTAssertNotNil(model.error)
        }
    }

    @MainActor func testPersonalGoalsWithoutSourcesDoNotGrantInboxOrOtherScopeAccess() async throws {
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            switch request.url?.lastPathComponent {
            case "status":
                return (200, Data(#"{"available":true,"running":true,"shadow":false,"actionsEnabled":true,"modelEnabled":false,"continuityEnabled":true,"serverTime":"2026-01-01T00:00:00Z"}"#.utf8))
            case "preferences":
                return (200, Data(#"{"revision":1,"enabled":true,"paused":false,"level":"balanced","categories":[],"sources":[],"timeZone":"UTC","quietStart":"22:00","quietEnd":"08:00","dailyLimit":3,"voice":false,"personalize":false,"model":false,"investigate":false,"toast":false,"push":false}"#.utf8))
            case "continuity":
                return (200, Data(#"""
                {"revision":12,"contextualPlanning":true,"timeZone":"UTC","smartCatchUp":true,"backgroundInvestigations":false,
                 "reviewBehavior":false,"rememberFeedback":true,"signals":[],"groups":[],"reflections":[],
                 "goals":[{"id":"release","state":"active","title":"Orchid release","matches":[],
                           "steps":[{"label":"Review Android changes","done":false,"detail":"","minutes":12}]}]}
                """#.utf8))
            default:
                XCTFail("No connected sources were granted")
                return (404, Data())
            }
        }

        let model = InsightContinuityModel(api: reviewAPI(), scope: .personal)
        await model.load()
        XCTAssertNil(model.error)
        XCTAssertEqual(model.page?.goals.first?.title, "Orchid release")
        XCTAssertEqual(model.page?.contextualPlanning, true)
        let prefs = try XCTUnwrap(model.preferences)
        XCTAssertTrue(prefs.allowsGoals(in: .personal))
        XCTAssertFalse(prefs.allowsGoals(in: .init(projectId: "other")))
        XCTAssertFalse(prefs.allowsGoals(in: .init(assistantId: "other")))
    }

    @MainActor func testContinuitySkipsGoalsWhenDisabledPausedOrOutsideGrantedScope() async throws {
        defer { StubDeviceURLProtocol.handler = nil }
        for (enabled, paused, scope) in [(false, false, InsightScope.personal), (true, true, .personal),
                                         (true, false, .init(projectId: "other")), (true, false, .init(assistantId: "other"))] {
            StubDeviceURLProtocol.handler = { request in
                switch request.url?.lastPathComponent {
                case "status":
                    return (200, Data(#"{"available":true,"running":true,"shadow":false,"actionsEnabled":true,"modelEnabled":false,"continuityEnabled":true,"serverTime":"2026-01-01T00:00:00Z"}"#.utf8))
                case "preferences":
                    return (200, Data(#"{"revision":1,"enabled":\#(enabled),"paused":\#(paused),"level":"balanced","categories":["dependency"],"sources":["memory","project:p"],"timeZone":"UTC","quietStart":"22:00","quietEnd":"08:00","dailyLimit":3,"voice":false,"personalize":false,"model":false,"investigate":false,"toast":false,"push":false}"#.utf8))
                default: XCTFail("Continuity must remain private"); return (404, Data())
                }
            }
            let model = InsightContinuityModel(api: reviewAPI(), scope: scope)
            await model.load()
            XCTAssertNil(model.page)
            XCTAssertNil(model.preferences)
            XCTAssertTrue(model.linkedIDs.isEmpty)
            XCTAssertNotNil(model.error)
        }
    }

    @MainActor func testQuietRemainsAvailableWhenTheDeploymentIsOff() async throws {
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            switch request.url?.lastPathComponent {
            case "status":
                return (200, Data(#"{"available":false,"reviewEnabled":true,"running":false,"shadow":true,"actionsEnabled":false,"modelEnabled":false,"serverTime":"2026-01-01T00:00:00Z"}"#.utf8))
            case "quiet":
                return (200, Data(#"{"asOf":"2026-01-01T00:00:00Z","eligible":0,"reasons":[{"code":"off","label":"Checks are off","count":0}],"preview":null}"#.utf8))
            case "preferences":
                return (403, Data())
            default: XCTFail("Unexpected access"); return (404, Data())
            }
        }
        let model = InsightReviewModel(api: reviewAPI(), scope: .personal, kind: .quiet)
        await model.load()
        XCTAssertEqual(model.report?.reasons.first?.code, "off")
        XCTAssertFalse(model.canCompare)
        XCTAssertNil(model.draft)
        model.clear()
        XCTAssertNil(model.report)
    }

    @MainActor func testReviewConflictRehydratesWithoutReplayingTheAcknowledgement() async throws {
        let writes = RequestCounter()
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            switch request.url?.lastPathComponent {
            case "status":
                return (200, Data(#"{"available":true,"reviewEnabled":true,"running":true,"shadow":false,"actionsEnabled":false,"modelEnabled":false,"serverTime":"2026-01-01T00:00:00Z"}"#.utf8))
            case "catch-up":
                let checkpoint = writes.value == 0 ? "before" : "after"
                let item = #"{"id":"a","revision":1,"kind":"commitment","title":"Example","summary":"Current","why":"Date","classification":"supported","state":"active","urgent":false,"read":false,"createdAt":"2026-01-01T00:00:00Z","verifiedAt":"2026-01-01T00:00:00Z","expiresAt":"2026-01-03T00:00:00Z","evidence":[],"actions":[]}"#
                return (200, Data(#"{"asOf":"2026-01-01T00:00:00Z","items":[\#(item)],"checkpoint":"\#(checkpoint)","remaining":0}"#.utf8))
            case "acknowledge":
                writes.increment()
                return (409, Data())
            default: XCTFail("Unexpected access"); return (404, Data())
            }
        }
        let model = InsightReviewModel(api: reviewAPI(), scope: .personal, kind: .catchUp)
        await model.load()
        let first = try XCTUnwrap(model.batch)
        XCTAssertEqual(InsightReviewGroup(try XCTUnwrap(first.items.first)), .review)
        await model.acknowledge(first)
        XCTAssertEqual(model.batch?.checkpoint, "after")
        XCTAssertTrue(model.notice?.contains("changed") == true)
        await model.acknowledge(first)
        XCTAssertEqual(writes.value, 1)
        model.clear()
        XCTAssertNil(model.batch)
        XCTAssertFalse(model.canReview)
    }

    func testInsightTargetDoesNotTrustConflictingOrCrossServerNotificationFields() {
        let site = URL(string: "https://gaia.example.test")!
        XCTAssertEqual(AppRouter.insightTarget(id: "abc", href: nil, frontend: site)?.id, "abc")
        XCTAssertEqual(AppRouter.insightTarget(id: nil, href: "/insights/abc", frontend: site)?.id, "abc")
        XCTAssertNil(AppRouter.insightTarget(id: "abc", href: "/insights/other", frontend: site))
        XCTAssertNil(AppRouter.insightTarget(id: "abc", href: "https://other.example/insights/abc", frontend: site))
        XCTAssertNil(AppRouter.insightTarget(id: "a/b", href: "/insights/abc", frontend: site))
        XCTAssertNil(AppRouter.insightTarget(id: "abc", href: nil, frontend: nil))
        for path in ["//gaia.example.test/insights/abc", "/foo/../insights/abc", "insights/abc",
                     "/insights/abc/conversations/xyz"] {
            XCTAssertNil(AppRouter.insightDestination(path, frontend: site))
        }
        XCTAssertTrue(AppRouter.isInsightLink("/insights/abc/conversations/xyz"))
    }

    @MainActor func testInsightEventsOnlyRefreshTheIntendedViewsAndDoNotReplay() {
        let store = AppSessionStore()
        func changed(_ reason: String, replay: Bool = false) {
            let event = UserEvent(id: "change", userId: "owner", sequence: 3, family: "insight",
                                  type: "insight.changed", aggregateType: "account", aggregateId: "opaque",
                                  payloadVersion: 1, payload: .object(["reason": .string(reason)]),
                                  occurredAt: "", createdAt: "")
            store.applyInsightChange(event, replayed: replay)
        }
        let review = store.insightReviewRefreshID
        let data = store.insightsRefreshID
        let policy = store.insightPolicyRefreshID
        changed("withdrawal", replay: true)
        XCTAssertEqual(policy, store.insightPolicyRefreshID)
        changed("review")
        XCTAssertNotEqual(review, store.insightReviewRefreshID)
        XCTAssertEqual(data, store.insightsRefreshID)
        changed("items")
        XCTAssertNotEqual(data, store.insightsRefreshID)
        XCTAssertEqual(policy, store.insightPolicyRefreshID)
        changed("withdrawal")
        XCTAssertNotEqual(policy, store.insightPolicyRefreshID)
        let updated = store.insightPolicyRefreshID
        changed("preferences")
        XCTAssertNotEqual(updated, store.insightPolicyRefreshID)
    }

    func testSubscriptionOptsInFromZeroAndLegacyReplayPreservesCursor() throws {
        let start = UserEventCursors(conversation: 7, notification: 13).subscription
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(start))
        XCTAssertEqual(object as? [String: Int], ["conversation": 7, "notification": 13, "insight": 0])
        let next = start.updating(family: "insight", sequence: 9)
        let replay = next.merging(.init(conversation: 15, notification: 12)).subscription
        XCTAssertEqual(replay.insight, 9)
        XCTAssertEqual(replay.notification, 13)
        XCTAssertEqual(replay.conversation, 15)
        XCTAssertEqual(replay.merging(.init(insight: 21)).subscription.insight, 21)
    }

    func testAPNsNestedInsightAndBriefingTargetsKeepTheNotificationID() throws {
        let frontend = URL(string: "https://gaia.example.test")!
        for path in ["/insights", "/insights/abc-123"] {
            let input: [AnyHashable: Any] = [
                "aps": ["alert": ["title": "GAIA Insights"]],
                "data": ["notificationId": "alert-1", "url": path],
            ]
            let info = AppNotificationDelegate.normalizedUserInfo(from: input)
            XCTAssertEqual(info[PushNotificationManager.notificationIdUserInfoKey] as? String, "alert-1")
            let link = try XCTUnwrap(info[PushNotificationManager.notificationURLUserInfoKey] as? String)
            let destination = try XCTUnwrap(AppRouter.insightDestination(link, frontend: frontend))
            XCTAssertEqual(destination.id, path == "/insights" ? nil : "abc-123")
        }
    }

    func testInsightTapBeforeLaunchIsConsumedOnceAndExpires() throws {
        let buffer = InsightPushHandoff()
        let now = ContinuousClock.now
        let site = URL(string: "https://gaia.example.test")!
        let input = AppNotificationDelegate.normalizedUserInfo(from: [
            "data": ["notificationId": "n1", "url": "/insights/early"]
        ])
        let first = try XCTUnwrap(buffer.capture(input, frontend: site, now: now))
        let target = try XCTUnwrap(buffer.take(now: now.advanced(by: .seconds(2))))
        XCTAssertEqual(target.id, "early")
        XCTAssertEqual(target.pushNotificationID, "n1")
        XCTAssertEqual(target.request, first)
        XCTAssertNil(buffer.take(first))
        _ = buffer.capture(input, frontend: site, now: now)
        XCTAssertNil(buffer.take(now: now.advanced(by: .seconds(121))))
        XCTAssertNil(buffer.take())
    }

    @MainActor func testColdLaunchRouterConsumesOnlyOriginalServerTap() throws {
        let previous = UserDefaults.standard.data(forKey: ServerProfile.storageKey)
        defer {
            UserDefaults.standard.set(previous, forKey: ServerProfile.storageKey)
            _ = InsightPushHandoff.shared.take()
        }
        let root = URL(string: "https://gaia.example.test")!
        try ServerProfile(issuer: root, frontend: root, api: root.appending(path: "api/v1")).save()
        let input = ["notificationId": "n1", "url": "/insights/early"]
        let request = try XCTUnwrap(InsightPushHandoff.shared.capture(input, frontend: root))
        let router = AppRouter()
        XCTAssertEqual(router.insightRequest?.request, request)
        XCTAssertEqual(router.insightRequest?.pushNotificationID, "n1")
        XCTAssertNil(AppRouter().insightRequest)

        XCTAssertNotNil(InsightPushHandoff.shared.capture(input, frontend: root))
        let other = URL(string: "https://other.example.test")!
        try ServerProfile(issuer: other, frontend: other, api: other.appending(path: "api/v1")).save()
        XCTAssertNil(AppRouter().insightRequest)
    }

    func testInsightTapWhileRunningAcceptsOnlyLatestValidRequest() throws {
        let buffer = InsightPushHandoff()
        let site = URL(string: "https://gaia.example.test")!
        let first = try XCTUnwrap(buffer.capture(["notificationId": "n1", "url": "/insights/x"], frontend: site))
        let latest = try XCTUnwrap(buffer.capture(["notificationId": "n2", "url": "/insights"], frontend: site))
        XCTAssertNil(buffer.capture(["notificationId": "n3", "url": "https://other.test/insights"], frontend: site))
        XCTAssertNil(buffer.capture(["url": "/insights/x"], frontend: site))
        XCTAssertNil(buffer.take(first))
        let tap = try XCTUnwrap(buffer.take(latest))
        XCTAssertEqual(tap.pushNotificationID, "n2")
        XCTAssertNil(tap.id)
        XCTAssertNil(buffer.take())
    }

    func testOnlyTrustedPrivateTargetsOpenAndRepeatedTapsReopen() throws {
        let frontend = URL(string: "https://gaia.example.test")!
        let first = try XCTUnwrap(AppRouter.insightDestination("/insights/abc-123", frontend: frontend))
        let next = try XCTUnwrap(AppRouter.insightDestination("https://gaia.example.test/insights/abc-123", frontend: frontend))
        XCTAssertEqual(first.id, next.id)
        XCTAssertNotEqual(first.request, next.request)
        let briefing = try XCTUnwrap(AppRouter.insightDestination("/insights", frontend: frontend))
        XCTAssertNil(briefing.id)
        for target in ["/insights/", "/insights/../admin", "/insights/c%2Fd", "/insights/a?projectId=b",
                       "/insights/a#x", "https://other.example.test/insights/abc", "http://gaia.example.test/insights/abc"] {
            XCTAssertNil(AppRouter.insightDestination(target, frontend: frontend))
        }
        XCTAssertNil(AppRouter.insightDestination("/insights/a", frontend: nil))
    }

    func testDeliveryTimelineSeparatesEvidenceChecksFromReceiptAndSortsActualInstants() throws {
        let data = Data(#"""
        {"stage":"verified","attempts":0,"acknowledged":false,"protected":false,"canProtect":true,
         "events":[{"stage":"verified","at":"2026-12-15T17:00:00.000Z","detail":"Source checked"},
                   {"stage":"detected","at":"2026-12-15T18:30:00+02:00","detail":"Added to inbox"}]}
        """#.utf8)
        let delivery = try JSONDecoder().decode(InsightDelivery.self, from: data)
        XCTAssertEqual(delivery.timeline.map(\.stage), ["detected", "verified"])
        XCTAssertEqual(delivery.statusLabel, "Source checked")
        XCTAssertNotEqual(InsightDelivery.stageLabel("accepted"), InsightDelivery.stageLabel("received"))
        let due = try XCTUnwrap(InsightClock.date(delivery.events[0].at))
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let eastern = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        XCTAssertTrue(InsightClock.zoned(due, in: utc).hasSuffix(" · UTC"))
        XCTAssertTrue(InsightClock.zoned(due, in: eastern).hasSuffix(" · America/New_York"))
    }

    func testExpiryUsesServerTimeAndRejectsUnknownTimestamps() throws {
        let clock = try InsightClock(serverTime: "2035-01-01T00:00:00.000Z")
        XCTAssertFalse(clock.isCurrent("2034-12-31T23:59:59Z"))
        XCTAssertTrue(clock.isCurrent("2035-01-01T01:00:00.000Z"))
        XCTAssertFalse(clock.isCurrent("missing"))
    }

    @MainActor func testVoiceRequiresIdleAuthenticatedManagedState() {
        var state = LiveVoiceState(connection: .active, sessionId: "session", conversationId: "chat")
        XCTAssertTrue(InsightVoiceOffer.idle(state))
        state.inputLevel = 0.1
        XCTAssertFalse(InsightVoiceOffer.idle(state))
        state.inputLevel = 0
        state.outputMuted = true
        XCTAssertFalse(InsightVoiceOffer.idle(state))
        state.outputMuted = false
        state.sessionId = nil
        XCTAssertFalse(InsightVoiceOffer.idle(state))
    }
}

final class WatcherNotificationRouteTests: XCTestCase {
    func testWorkflowDestinationsRequireTheSelectedServerAndOneIdentifier() throws {
        let website = try XCTUnwrap(URL(string: "https://gaia.example.test"))
        XCTAssertEqual(AppRouter.workflowDestination("/workflows/w", frontend: website), .definition("w"))
        XCTAssertEqual(AppRouter.workflowDestination("/workflow-executions/e", frontend: website), .execution("e"))
        for invalid in ["https://other.example.test/workflows/w", "//other.example.test/workflows/w",
                        "/workflow-executions/", "/workflows/a/b", "/workflows/w?override=1", "/workflows/w#fragment"] {
            XCTAssertNil(AppRouter.workflowDestination(invalid, frontend: website))
        }
    }

    func testOpensOnlyWatcherLinksForTheSelectedWebsite() throws {
        let website = try XCTUnwrap(URL(string: "https://gaia.example.test"))
        XCTAssertEqual(AppRouter.watcherID(from: "/watchers?watcher=bench", frontend: website), "bench")
        XCTAssertEqual(AppRouter.watcherID(from: "https://gaia.example.test/watchers?watcher=bench", frontend: website), "bench")
        for link in [
            "https://other.example.test/watchers?watcher=bench",
            "//other.example.test/watchers?watcher=bench",
            "/api/watchers?watcher=bench",
            "/watchers?watcher=bench&watcher=ambient",
            "/watchers?watcher="
        ] {
            XCTAssertNil(AppRouter.watcherID(from: link, frontend: website))
        }
    }
}

final class SignedOutShortcutTests: XCTestCase {
    @MainActor
    func testShortcutWaitsForHomeWithoutHidingSignInOrRecovery() throws {
        let key = AppRouter.pendingShortcutActionKey
        let previous = UserDefaults.standard.string(forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }
        UserDefaults.standard.set("cameraChat", forKey: key)
        let router = AppRouter()
        XCTAssertFalse(router.consumePendingShortcutAction())
        router.handleDeepLink(url: try XCTUnwrap(URL(string: "gaiaai://voice-call")))
        XCTAssertEqual(router.currentScreen, .launching)
        XCTAssertNotNil(router.voiceCallRequestId)
        router.navigateToLogin()
        router.openConversation(.init(id: "pending", runId: nil, approvalRequestId: nil))
        XCTAssertEqual(router.currentScreen, .login)
        XCTAssertFalse(router.consumePendingShortcutAction())
        XCTAssertNil(router.newChatRequest)
        router.navigateToHome()
        XCTAssertTrue(router.consumePendingShortcutAction())
        XCTAssertEqual(router.newChatRequest?.opensCamera, true)
        XCTAssertEqual(router.consumeActiveConversationDestination()?.id, "pending")
        XCTAssertFalse(router.consumePendingShortcutAction())
    }
}

final class CurrentUserPasskeyTests: XCTestCase {
    func testSameTypePasskeysUseNamesAndStableRegistrationDetails() throws {
        func key(_ id: String, _ day: Int = 10, nickname: String = "Work") throws -> UserAuthenticatorSummary {
            let fields = ["id": id, "type": "webauthn", "nickname": nickname, "authenticatorName": "Password Manager",
                          "createdAt": "2026-11-\(day)T15:30:00.123Z"]
            return try JSONDecoder().decode(UserAuthenticatorSummary.self, from: JSONEncoder().encode(fields))
        }
        let first = try key("a-000001")
        let second = try key("b-000002")
        let third = try key("c-000001")
        let later = try key("d-000003", 12)
        let other = try key("e-000004", nickname: "Home")
        XCTAssertNil(passkeyDistinction(first, among: [first, other]))
        XCTAssertEqual(passkeyDistinction(first, among: [later, first]), "Added " + formatLinkedDate(first.createdAt))
        let keys = [first, second, third, later]
        let labels = try keys.map { try XCTUnwrap(passkeyDistinction($0, among: keys)) }
        XCTAssertEqual(Set(labels).count, keys.count)
        XCTAssertTrue(labels[0].hasSuffix(first.id))
        XCTAssertEqual(passkeyDistinction(second, among: keys.reversed()), labels[1])
        XCTAssertNotNil(accountTimestamp(first.createdAt))
        XCTAssertNotNil(accountTimestamp("2026-11-10T15:30:00Z"))
        XCTAssertNil(accountTimestamp("unavailable"))
    }

    func testUnlinkConfirmationDistinguishesMatchingAccountsWithinAProvider() {
        func identity(_ id: String, provider: String) -> UserIdentitySummary {
            .init(id: id, userId: "user", provider: provider, providerUserId: "provider-" + id,
                  providerUsername: nil, providerDisplayName: "Work", email: nil,
                  verifiedAt: nil, createdAt: "", updatedAt: "")
        }
        let first = identity("first", provider: "msentra")
        let second = identity("second", provider: "msentra")
        let google = identity("third", provider: "google")
        XCTAssertFalse(first.needsAccountID(among: [first, google]))
        let message = unlinkConfirmationMessage(for: second, among: [first, second, google])
        XCTAssertTrue(message.contains("Work (provider-second)"))
        XCTAssertFalse(message.contains(first.providerUserId))
    }

    func testAccountReturnRequiresAnExplicitLinkOutcome() throws {
        func validate(_ query: String) throws {
            let url = try XCTUnwrap(URL(string: "https://example.test/account-access/native/ios/callback" + query))
            try AccountLinkCallback(url).validate(for: .msentra)
        }
        XCTAssertThrowsError(try validate(""))
        XCTAssertThrowsError(try validate("?linkProvider=msentra&linkStatus=pending"))
        XCTAssertNoThrow(try validate("?linkProvider=msentra&linkStatus=success"))
        XCTAssertThrowsError(try validate("?linkProvider=apple&linkStatus=success"))
    }

    func testEquivalentHTTPSOriginsForDiscoveryAndHostedLinks() throws {
        let site = try XCTUnwrap(URL(string: "https://example.test"))
        func sameOrigin(_ value: String) throws -> Bool {
            ServerProfile.sharesHTTPSOrigin(site, try XCTUnwrap(URL(string: value)))
        }
        XCTAssertTrue(try sameOrigin("https://EXAMPLE.test:443/path"))
        XCTAssertFalse(try sameOrigin("https://example.test:8443"))
        XCTAssertFalse(try sameOrigin("https://other.test/path"))
        XCTAssertFalse(try sameOrigin("http://example.test"))
    }

    func testBackupFlagSupportsBooleanAndSQLiteResponses() throws {
        func decode(_ flag: Any?) throws -> UserAuthenticatorSummary {
            var authenticator: [String: Any] = ["id": "key", "type": "webauthn", "createdAt": "2026-01-01T00:00:00Z"]
            authenticator["backedUp"] = flag
            let account: [String: Any] = [
                "id": "user", "type": "user", "role": "user", "status": "active",
                "identities": [], "authenticators": [authenticator]
            ]
            let data = try JSONSerialization.data(withJSONObject: account)
            let user = try JSONDecoder().decode(CurrentUser.self, from: data)
            return try XCTUnwrap(user.authenticators.first)
        }

        for (flag, expected): (Any, Bool) in [(0, false), (1, true), (false, false), (true, true)] {
            XCTAssertEqual(try decode(flag).isBackedUp, expected)
        }
        XCTAssertNil(try decode(nil).isBackedUp)
        XCTAssertNil(try decode(NSNull()).isBackedUp)
        XCTAssertThrowsError(try decode(2))
        XCTAssertThrowsError(try decode("1"))
    }
}

/// Installs a synthetic server and account only for tests that exercise scoped APIs or storage.
class ConfiguredServerTestCase: XCTestCase {
    var fixtureHost: String { "example.invalid" }
    private var previousProfile: Data?
    private var previousFixtureToken: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard ServerProfile.isSelectable else { return }
        previousProfile = UserDefaults.standard.data(forKey: ServerProfile.storageKey)
        let origin = try XCTUnwrap(URL(string: "https://" + fixtureHost))
        try ServerProfile(issuer: origin, frontend: origin, api: origin.appending(path: "api/v1")).save()
        previousFixtureToken = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN")
        let claims = Data(#"{"sub":"fixture-account"}"#.utf8).base64EncodedString()
        KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "e30." + claims + ".fixture")
    }

    override func tearDownWithError() throws {
        if ServerProfile.isSelectable {
            if let previousFixtureToken {
                KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: previousFixtureToken)
            } else {
                KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN")
            }
            UserDefaults.standard.set(previousProfile, forKey: ServerProfile.storageKey)
        }
        try super.tearDownWithError()
    }
}

final class SelfHostedRecoveryTests: ConfiguredServerTestCase {
    override var fixtureHost: String { "127.0.0.1:1" }

    @MainActor
    func testVerifiedIdentityLinkCannotContinueAfterTheSessionChanges() async throws {
        try XCTSkipUnless(ServerProfile.isSelectable)
        let services = try ServiceHelper.setupServices()
        let model = AccountAccessViewModel(userService: services.userService, authService: services.authService)
        model.pendingIdentityAction = .verifiedLink(.google, token: "test-proof", authority: UUID())
        model.successMessage = "Earlier action"
        let result = await model.continuePendingIdentityAction()
        XCTAssertNil(result)
        XCTAssertNil(model.pendingIdentityAction)
        XCTAssertNil(model.successMessage)
        XCTAssertEqual(model.errorMessage, "Your sign-in session changed. Start linking again to continue.")
    }

    @MainActor
    func testBrowserFlowsHaveOneOwnerAcrossWindowsAndReleaseAfterFailure() async throws {
        let first = AuthService(baseURL: "https://example.invalid", apiVersion: "v1", apiKey: "")
        let second = AuthService(baseURL: "https://example.invalid", apiVersion: "v1", apiKey: "")
        do {
            try await first.withExclusiveBrowserFlow {
                for contender in [first, second] {
                    do {
                        try await contender.withExclusiveBrowserFlow { XCTFail("A browser is already in use") }
                    } catch NetworkError.browserAuthenticationInProgress {
                        // The first window still owns the flow after another window tries to start.
                    }
                }
                second.cancelBrowserSignIn()
                throw CancellationError()
            }
            XCTFail("Expected cancellation")
        } catch is CancellationError { /* Cancellation is the expected outcome. */ }
        let result = try await second.withExclusiveBrowserFlow { "available" }
        XCTAssertEqual(result, "available")
    }

    @MainActor
    func testDisconnectInAnotherWindowReleasesOnlyTheDepartingBrowserFlow() async throws {
        try XCTSkipUnless(ServerProfile.isSelectable)
        let original = try XCTUnwrap(ServerProfile.current)
        defer { try? original.save() }
        let login = LoginViewModel(appRouter: AppRouter())
        let accountAccess = AuthService(baseURL: original.baseURL, apiVersion: "v1", apiKey: "")
        let (gate, release) = AsyncStream<Void>.makeStream()
        let started = expectation(description: "Account Access owns the browser")
        let oldWindow = Task {
            try await accountAccess.withExclusiveBrowserFlow {
                started.fulfill()
                for await _ in gate { break }
            }
        }
        await fulfillment(of: [started], timeout: 3)
        login.disconnectForServerChange()
        let origin = try XCTUnwrap(URL(string: "https://another.example.invalid"))
        try login.selectServer(ServerProfile(issuer: origin, frontend: origin, api: origin.appending(path: "api/v1")))
        try await login.authService.withExclusiveBrowserFlow {
            release.finish()
            do {
                try await oldWindow.value
                XCTFail("The first window's result is obsolete after disconnect")
            } catch OAuthCredentialState.Failure.obsolete { /* The old session must be rejected. */ }
            do {
                try await login.authService.withExclusiveBrowserFlow { XCTFail("The new window still owns the browser") }
            } catch NetworkError.browserAuthenticationInProgress { /* This test expects the operation to fail. */ }
        }
        try await login.authService.withExclusiveBrowserFlow { /* Only acquisition of the browser lock is under test. */ }
    }

    func testSavedWebsiteFollowsMovedAPIMountOnlyWhenBothOriginsAgree() async throws {
        let issuer = try XCTUnwrap(URL(string: "https://api.example.test"))
        let website = try XCTUnwrap(URL(string: "https://chat.example.test"))
        let frontend = website.appending(path: "workspace")
        let saved = ServerProfile(issuer: issuer, frontend: frontend, api: issuer.appending(path: "api/v1"))
        let moved = ServerProfile(issuer: issuer, frontend: frontend, api: issuer.appending(path: "v1"))
        var requests: [URL] = []
        let refreshed = try await saved.refreshedAPIMount { origin in
            requests.append(origin)
            return moved
        }
        XCTAssertEqual(requests, [issuer, website])
        XCTAssertEqual(refreshed, moved)
        do {
            _ = try await saved.refreshedAPIMount { $0 == issuer ? moved : saved }
            XCTFail("Conflicting discovery must leave the saved address in place")
        } catch ServerProfile.DiscoveryError.mismatch { /* This test expects the operation to fail. */ }
        let unchanged = try await saved.refreshedAPIMount { origin in
            XCTAssertEqual(origin, issuer)
            return saved
        }
        XCTAssertEqual(unchanged, saved)
    }

    func testSavedSessionCanFollowOnlyANewAPIMountOnTheSameDeployment() throws {
        let issuer = try XCTUnwrap(URL(string: "https://api.example.test"))
        let website = try XCTUnwrap(URL(string: "https://chat.example.test"))
        let saved = ServerProfile(issuer: issuer, frontend: website, api: issuer.appending(path: "api/v1"))
        let newAPI = issuer.appending(path: "v1")
        XCTAssertTrue(ServerProfile(issuer: issuer, frontend: website, api: newAPI).isNewAPIMount(for: saved))
        XCTAssertFalse(saved.isNewAPIMount(for: saved))
        XCTAssertFalse(ServerProfile(issuer: website, frontend: website, api: newAPI).isNewAPIMount(for: saved))
        XCTAssertFalse(ServerProfile(issuer: issuer, frontend: issuer, api: newAPI).isNewAPIMount(for: saved))
        XCTAssertFalse(ServerProfile(issuer: issuer, frontend: website, api: website.appending(path: "v1")).isNewAPIMount(for: saved))
    }

    @MainActor
    func testServiceSetupCanRecoverWhenTheSelectedServerHasNoBearer() throws {
        try XCTSkipUnless(ServerProfile.isSelectable)
        KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN")
        XCTAssertThrowsError(try ServiceHelper.setupServices()) { error in
            guard case NetworkError.missingBearerToken = error else {
                return XCTFail("Expected a missing bearer credential")
            }
        }
    }

    @MainActor
    func testDiscoveredAPIRoutesAtTheOriginAndUnderVersionedPrefixes() async throws {
        let origin = "https://" + fixtureHost
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubDeviceURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubDeviceURLProtocol.handler = nil }

        func metadata(api: String, endpointRoot: String, schemeVersion: String = "app_scheme_v1") throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "issuer": origin,
                "gaia_mobile": ["version": 1, "apple_login": schemeVersion, "frontend_url": origin, "api_base_url": api],
                "authorization_endpoint": endpointRoot + "/oauth/authorize",
                "token_endpoint": endpointRoot + "/oauth/token",
                "revocation_endpoint": endpointRoot + "/oauth/revoke",
                "code_challenge_methods_supported": ["S256"]
            ])
        }

        XCTAssertThrowsError(try ServerProfile.decodeMetadata(metadata(api: origin, endpointRoot: origin, schemeVersion: "")))
        XCTAssertEqual(ServerProfile.loginReturn, "com.gaiaframework.gaia:/oauth/callback")
        XCTAssertEqual(ServerProfile.accountReturn, "com.gaiaframework.gaia:/account-access/callback")
        let types = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        XCTAssertTrue(types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains(ServerProfile.callbackScheme) == true })

        for mount in ["", "/", "/api/v1", "/service/v2"] {
            let root = mount == "/" ? origin : origin + mount
            let profile = try ServerProfile.decodeMetadata(metadata(api: origin + mount, endpointRoot: root))
            if ServerProfile.isSelectable { try profile.save() }
            let api = APIClient(session: session, configuration: .init(
                baseURL: profile.baseURL, apiVersion: profile.api.lastPathComponent, apiKey: ""
            ))
            XCTAssertEqual(api.apiRoot, root)
            StubDeviceURLProtocol.handler = { request in
                XCTAssertEqual(request.url?.absoluteString, root + "/auth/capabilities")
                return (200, Data())
            }
            _ = try await api.request("/auth/capabilities", requiresAuth: false)
        }

        for invalid in [origin + "//api", origin + "/api/../v1", "https://different.invalid"] {
            XCTAssertThrowsError(try ServerProfile.decodeMetadata(metadata(api: invalid, endpointRoot: origin)))
        }
        XCTAssertThrowsError(try ServerProfile.decodeMetadata(metadata(api: origin, endpointRoot: origin + "/other")))
    }

    func testWebSocketRoutesUseIssuerRootWithCustomRESTPrefix() throws {
        try XCTSkipUnless(ServerProfile.isSelectable)
        let fixture = try XCTUnwrap(ServerProfile.current)
        defer { try? fixture.save() }
        let profile = ServerProfile(issuer: fixture.issuer, frontend: fixture.frontend, api: fixture.issuer.appending(path: "service/v2"))
        try profile.save()
        let client = APIClient(configuration: .init(baseURL: profile.baseURL, apiVersion: "v2", apiKey: ""))
        for route in ["session", "realtime/transcriptions"] {
            let request = try client.makeWebSocketRequest(route: route, queryItems: [URLQueryItem(name: "platform", value: "ios")])
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.scheme, "wss")
            XCTAssertEqual(url.host, profile.issuer.host)
            XCTAssertEqual(url.port, profile.issuer.port)
            XCTAssertEqual(url.path, "/" + route)
            XCTAssertEqual(url.query, "platform=ios")
            XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
        }
    }

    func testAuthenticatedTransportUsesOnlySelectedServerAndNoAmbientCredentials() async throws {
        try XCTSkipUnless(ServerProfile.isSelectable)
        let configuration = GaiaNetworkSession.current.configuration
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertNil(configuration.urlCache)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        let other = APIClient(configuration: .init(baseURL: "https://other.invalid", apiVersion: "api/v1", apiKey: ""))
        XCTAssertThrowsError(try other.buildRequest("/models", method: .GET, queryItems: [],
                                                    body: nil, headers: [:], requiresAuth: true)) {
            guard case NetworkError.invalidURL = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
    }

    @MainActor
    func testExpiredSessionReleasesServicesAndAllowsServerSelection() async throws {
        try XCTSkipUnless(ServerProfile.isSelectable)
        let fixture = try XCTUnwrap(ServerProfile.current)
        let keys = ["REFRESH_TOKEN", "BEARER_TOKEN_EXPIRY"]
        let previous = keys.map { KeychainHelper.getFromKeychain(key: $0) }
        defer {
            try? fixture.save()
            for (key, value) in zip(keys, previous) {
                if let value { KeychainHelper.storeInKeychain(key: key, value: value) }
                else { KeychainHelper.deleteFromKeychain(key: key) }
            }
        }
        KeychainHelper.storeInKeychain(key: "REFRESH_TOKEN", value: "fixture-refresh")
        KeychainHelper.storeInKeychain(key: "BEARER_TOKEN_EXPIRY", value: Date().addingTimeInterval(3600).ISO8601Format())
        let router = AppRouter()
        let model = LoginViewModel(appRouter: router)
        let restored = expectation(description: "Restored session")
        let restoreObserver = router.$currentScreen.filter { $0 == .home }.prefix(1).sink { _ in restored.fulfill() }
        model.bootstrapSessionIfNeeded()
        await fulfillment(of: [restored], timeout: 5)
        XCTAssertNotNil(model.services)

        KeychainHelper.deleteFromKeychain(key: "REFRESH_TOKEN")
        let loggedOut = expectation(description: "Expired session returned to sign-in")
        let endObserver = router.$currentScreen.filter { $0 == .login }.prefix(1).sink { _ in loggedOut.fulfill() }
        model.checkAndRefreshToken()
        await fulfillment(of: [loggedOut], timeout: 5)
        XCTAssertNil(model.services)
        let next = try XCTUnwrap(URL(string: "https://replacement.invalid"))
        try model.selectServer(ServerProfile(issuer: next, frontend: next, api: next.appending(path: "api/v1")))
        XCTAssertEqual(model.selectedServer?.issuer, next)
        withExtendedLifetime((restoreObserver, endObserver)) { /* Keep the resource alive through this point. */ }
    }

    @MainActor
    func testUnavailableServerCanBeDisconnectedAndReplaced() async throws {
        try XCTSkipUnless(ServerProfile.isSelectable)
        let fixture = try XCTUnwrap(ServerProfile.current)
        let keys = ["REFRESH_TOKEN", "BEARER_TOKEN_EXPIRY"]
        let previous = keys.map { KeychainHelper.getFromKeychain(key: $0) }
        defer {
            try? fixture.save()
            for (key, value) in zip(keys, previous) {
                if let value { KeychainHelper.storeInKeychain(key: key, value: value) }
                else { KeychainHelper.deleteFromKeychain(key: key) }
            }
        }
        XCTAssertTrue(KeychainHelper.storeInKeychain(key: "REFRESH_TOKEN", value: "fixture-refresh"))
        KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN_EXPIRY")
        let model = LoginViewModel(appRouter: AppRouter())
        let failed = expectation(description: "Restoring the offline server offers recovery")
        let observer = model.$sessionRestoreFailed.filter { $0 }.prefix(1).sink { _ in failed.fulfill() }
        defer { observer.cancel() }
        model.bootstrapSessionIfNeeded()
        await fulfillment(of: [failed], timeout: 12)
        model.disconnectForServerChange()
        XCTAssertNil(model.services)
        XCTAssertNil(KeychainHelper.getFromKeychain(key: "REFRESH_TOKEN"))
        XCTAssertEqual(model.appRouter.currentScreen, .login)
        let origin = try XCTUnwrap(URL(string: "https://replacement.invalid"))
        let replacement = ServerProfile(issuer: origin, frontend: origin, api: origin.appending(path: "api/v1"))
        try model.selectServer(replacement)
        XCTAssertEqual(model.selectedServer, replacement)
    }
}

final class ConnectedDeviceContractTests: XCTestCase {
    func testOrderedEffectsReplaceLegacyActionAndPreserveFields() throws {
        let rule = try decode(ConnectedDeviceEventRule.self, ruleJSON)
        XCTAssertEqual(rule.effects.map(\.type), DeviceRuleEffect.types)
        var effect = rule.effects[4]
        effect.fields["label"] = .string("New label")
        let wire = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(effect))
        XCTAssertEqual(wire.objectValue?["futureField"], .string("preserved"))
        XCTAssertEqual(wire.objectValue?["id"], .string("effect-camera"))
        let request = UpdateConnectedDeviceEventRuleRequest(name: "Changed", enabled: true, deviceId: nil,
            eventType: "sensor.motion.detected", condition: rule.condition, cooldownSeconds: 300,
            failureBackoffSeconds: 60, hourlyAttemptLimit: 12, effects: rule.effects, originConversationId: nil)
        let body = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(request)).objectValue!
        XCTAssertNil(body["action"])
        XCTAssertEqual(body["effects"]?.arrayValue?.count, 5)
        XCTAssertEqual(body["deviceId"], .null)
    }

    func testUnknownConditionRoundTrips() throws {
        let wire = #"{"operator":"future_condition","config":{"keep":true}}"#
        let condition = try decode(ConnectedDeviceEventRuleCondition.self, wire)
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(condition)), try decode(JSONValue.self, wire))
    }

    func testTypedActionParameterValidation() throws {
        let parameter = try decode(DeviceActionParameterDescriptor.self, #"{"name":"angle","label":"Angle","type":"integer","required":true,"min":0,"max":180}"#)
        XCTAssertNoThrow(try parameter.validate(.number(90)))
        XCTAssertThrowsError(try parameter.validate(.number(180.1)))
        XCTAssertThrowsError(try parameter.validate(.string("90")))
        XCTAssertThrowsError(try parameter.validate(nil))
    }

    func testCameraLimitsAndProfiles() throws {
        let device = try decode(ConnectedDevice.self, deviceJSON)
        var effect = DeviceRuleEffect(type: "realtime_media")
        effect.fields["sourceId"] = .string("camera"); effect.fields["profileId"] = .string("720p15")
        XCTAssertEqual(effect.number("maximumSeconds"), 300)
        XCTAssertEqual(effect.number("frameCount"), 1)
        XCTAssertFalse(effect.flag("retainEvidence"))
        XCTAssertNoThrow(try effect.validate(devices: [device], eventDeviceId: "pi"))
        for seconds in [29.0, 1801.0] {
            effect.fields["maximumSeconds"] = .number(seconds)
            XCTAssertThrowsError(try effect.validate(devices: [device], eventDeviceId: "pi"))
        }
        effect.fields["maximumSeconds"] = .number(300)
        effect.fields["profileId"] = .string("bad")
        XCTAssertThrowsError(try effect.validate(devices: [device], eventDeviceId: "pi"))
        effect.fields["profileId"] = .string("720p15"); effect.fields["operation"] = .string("analyze_stream")
        effect.fields["prompt"] = .string(String(repeating: "x", count: 8001))
        XCTAssertThrowsError(try effect.validate(devices: [device], eventDeviceId: "pi"))
        effect.fields["prompt"] = .string("Describe"); effect.fields["frameCount"] = .number(6)
        XCTAssertThrowsError(try effect.validate(devices: [device], eventDeviceId: "pi"))
    }

    func testCustomEnrollmentAndTransport() throws {
        var form = DeviceEnrollmentForm()
        form.runtimeName = "pi"; form.transport = "mqtt"; form.label = "Trixie"
        XCTAssertEqual(try form.request(catalog: []).label, "Trixie")
        XCTAssertTrue(form.command(code: "ABCD", backend: "https://example.invalid/api/v1").contains("--transport 'mqtt'"))
        form.runtimeName = "pi; shell"
        XCTAssertThrowsError(try form.request(catalog: []))
        form.runtimeName = "pi"; form.expiresInMinutes = 61
        XCTAssertThrowsError(try form.request(catalog: []))
        form.expiresInMinutes = 10; form.transport = "unknown"
        XCTAssertThrowsError(try form.request(catalog: []))
    }

    func testDisabledCameraEffectsStillValidateAndPreserveFields() throws {
        let device = try decode(ConnectedDevice.self, deviceJSON)
        var effect = DeviceRuleEffect(type: "realtime_media")
        effect.fields.merge(["enabled": .bool(false), "sourceId": .string("camera"),
            "profileId": .string("720p15"), "operation": .string("analyze_stream"),
            "prompt": .string("Describe"), "id": .string("stable"), "future": .bool(true)]) { _, new in new }
        XCTAssertNoThrow(try effect.validate(devices: [device], eventDeviceId: "pi"))
        let roundTrip = try JSONDecoder().decode(DeviceRuleEffect.self, from: JSONEncoder().encode(effect))
        XCTAssertEqual(roundTrip.fields, effect.fields)
        for (key, value) in [("maximumSeconds", JSONValue.number(0)), ("frameCount", .number(6)), ("prompt", .string(" "))] {
            var invalid = effect
            invalid.fields[key] = value
            XCTAssertThrowsError(try invalid.validate(devices: [device], eventDeviceId: "pi"))
        }
    }

    func testEventDeviceTargetsUseAdvertisedEventAndKeepExplicitTargets() throws {
        let pi = try decode(ConnectedDevice.self, deviceJSON.replacingOccurrences(of: "\"supportedActions\":", with: "\"supportedEvents\":[\"sensor.motion.detected\"],\"supportedActions\":"))
        let unrelated = try decode(ConnectedDevice.self, deviceJSON.replacingOccurrences(of: "\"id\":\"pi\"", with: "\"id\":\"other\""))
        var effect = DeviceRuleEffect(type: "realtime_media")
        effect.fields["sourceId"] = .string("camera"); effect.fields["profileId"] = .string("720p15")
        XCTAssertEqual(effect.targetCandidates(devices: [pi, unrelated], eventDeviceId: "", eventType: "sensor.motion.detected").map(\.id), ["pi"])
        XCTAssertNoThrow(try effect.validate(devices: [pi, unrelated], eventDeviceId: "", eventType: "sensor.motion.detected"))
        effect.targetDeviceId = "other"
        XCTAssertEqual(effect.targetCandidates(devices: [pi, unrelated], eventDeviceId: "", eventType: "sensor.motion.detected").map(\.id), ["other"])
    }

    func testHealthSourcesAndAnalysisDecode() throws {
        let device = try decode(ConnectedDevice.self, deviceJSON)
        XCTAssertEqual(device.deviceKind, "raspberry_pi")
        XCTAssertEqual(device.mediaSources.first?.profiles.first?.title, "1280x720 - 15 FPS")
        XCTAssertEqual(device.health?.artifactPendingCount, 2)
        let analysis = try decode(RealtimeMediaAnalysis.self, analysisJSON)
        XCTAssertEqual(analysis.conversationId, "conversation")
        XCTAssertNil(analysis.runId)
        XCTAssertTrue(analysis.active)
        for state in ["stopped", "failed", "expired"] {
            XCTAssertFalse(try decode(RealtimeMediaSession.self, sessionJSON.replacingOccurrences(of: "\"live\"", with: "\"\(state)\"")).active)
        }
    }
}

@MainActor
final class RealtimeMediaStateTests: XCTestCase {
    func testHistoryLoadsOnlyWhenRequested() async throws {
        let fake = FakeRealtimeMediaService()
        let current = try decode(RealtimeMediaSession.self, sessionJSON)
        let earlier = try decode(RealtimeMediaSession.self, sessionJSON.replacingOccurrences(of: "\"id\":\"session\"", with: "\"id\":\"earlier\"").replacingOccurrences(of: "\"state\":\"live\"", with: "\"state\":\"stopped\"").replacingOccurrences(of: "2026-09-06", with: "2026-09-05"))
        fake.sessionList = [current, earlier]
        let model = RealtimeMediaFleetViewModel(service: fake)
        await model.refresh()
        XCTAssertTrue(model.restored)
        XCTAssertNil(model.recordings["earlier"], "Old sessions must not delay camera readiness")
        await model.loadHistory("earlier")
        XCTAssertNotNil(model.recordings["earlier"])
        XCTAssertNotNil(model.analyses["earlier"])
    }

    func testStopRemainsAvailableDuringSnapshot() async throws {
        let fake = FakeRealtimeMediaService()
        fake.delaySnapshot = true
        let model = RealtimeMediaFleetViewModel(service: fake)
        await model.refresh()
        let session = try decode(RealtimeMediaSession.self, sessionJSON)
        model.snapshot(session)
        await Task.yield()
        model.stop(session)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(fake.stops, 1, "A pending capture must not block Stop")
        model.suspend()
    }

    func testFinishRemainsAvailableDuringSnapshot() async throws {
        let fake = FakeRealtimeMediaService()
        fake.delaySnapshot = true
        let model = RealtimeMediaFleetViewModel(service: fake)
        await model.refresh()
        let session = try decode(RealtimeMediaSession.self, sessionJSON)
        let recording = try decode(RealtimeMediaRecording.self, recordingJSON)
        model.snapshot(session)
        await Task.yield()
        model.finish(recording, session: session)
        model.finish(recording, session: session)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(fake.finishes, 1, "Finish stays available but prevents duplicate requests")
        model.suspend()
    }

    func testRecoveredRefreshClearsOnlyRefreshError() async throws {
        let fake = FakeRealtimeMediaService()
        let model = RealtimeMediaFleetViewModel(service: fake)
        fake.failRecordings = true
        await model.refresh()
        XCTAssertNotNil(model.error)
        fake.failRecordings = false
        await model.refresh()
        XCTAssertNil(model.error)
        XCTAssertTrue(model.restored)
        XCTAssertEqual(fake.starts, 0)
    }

    func testRefreshCannotHideUncertainMutationError() async throws {
        let fake = FakeRealtimeMediaService()
        let device = try decode(ConnectedDevice.self, deviceJSON)
        fake.emptySessions = true; fake.failStart = true
        let model = RealtimeMediaFleetViewModel(service: fake)
        await model.refresh()
        model.start(device: device, source: device.mediaSources[0], profileId: "720p15")
        try await waitUntilIdle(model)
        let uncertain = try XCTUnwrap(model.error)
        fake.emptySessions = false; fake.failRecordings = true
        await model.refresh()
        XCTAssertEqual(model.error, uncertain)
        fake.failRecordings = false
        await model.refresh()
        XCTAssertEqual(model.error, uncertain)
        XCTAssertEqual(fake.starts, 1)
    }

    func testLogoutClearsCameraPreferencesAndErrors() async throws {
        let model = RealtimeMediaFleetViewModel(service: FakeRealtimeMediaService())
        model.prompt = "Private prompt"; model.frameCount = 5; model.retainEvidence = true
        model.selectedProfiles = ["pi:camera": "720p15"]
        await model.refresh()
        model.suspend(clear: true)
        XCTAssertTrue(model.sessions.isEmpty)
        XCTAssertTrue(model.selectedProfiles.isEmpty)
        XCTAssertEqual(model.frameCount, 3)
        XCTAssertFalse(model.retainEvidence)
        XCTAssertNil(model.error)
    }

    func testAcquisitionWaitsForRecordingRestoration() async throws {
        let fake = FakeRealtimeMediaService()
        fake.delayRecordings = true
        let model = RealtimeMediaFleetViewModel(service: fake)
        let session = try decode(RealtimeMediaSession.self, sessionJSON)
        let refresh = Task { await model.refresh() }
        for _ in 0..<100 where !fake.loadingRecordings { await Task.yield() }
        XCTAssertTrue(fake.loadingRecordings)
        XCTAssertFalse(model.canAcquire(session))
        model.record(session)
        XCTAssertEqual(fake.recordingsStarted, 0)
        await refresh.value
        XCTAssertTrue(model.restored)
        model.record(session)
        await Task.yield()
        XCTAssertEqual(fake.recordingsStarted, 0, "Restored active recording prevents duplicate acquisition")
    }

    func testRestorationDoesNotStartAgain() async throws {
        let fake = FakeRealtimeMediaService()
        let device = try decode(ConnectedDevice.self, deviceJSON)
        let model = RealtimeMediaFleetViewModel(service: fake)
        await model.refresh()
        model.start(device: device, source: device.mediaSources[0], profileId: "720p15")
        await Task.yield()
        XCTAssertEqual(fake.starts, 0)
        XCTAssertEqual(model.pollingSeconds, 5)
        XCTAssertEqual(model.recordings["session"]?.first?.id, "recording")
        XCTAssertEqual(model.analyses["session"]?.first?.conversationId, "conversation")
    }

    func testFinishSingleFlightAndSuspendNeverStopsPublisher() async throws {
        let fake = FakeRealtimeMediaService()
        let model = RealtimeMediaFleetViewModel(service: FakeRealtimeMediaService())
        let tested = RealtimeMediaFleetViewModel(service: fake)
        await tested.refresh()
        let session = try decode(RealtimeMediaSession.self, sessionJSON)
        let recording = try decode(RealtimeMediaRecording.self, recordingJSON)
        tested.finish(recording, session: session); tested.finish(recording, session: session)
        for _ in 0..<100 where !tested.busy.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(fake.finishes, 1)
        tested.suspend(clear: true)
        XCTAssertEqual(fake.stops, 0); XCTAssertTrue(tested.sessions.isEmpty)
        XCTAssertFalse(tested.restored); XCTAssertEqual(model.pollingSeconds, 30)
    }

    func testLateMutationAndUnsupportedProfile() async throws {
        let fake = FakeRealtimeMediaService()
        fake.emptySessions = true; fake.delayStart = true
        let model = RealtimeMediaFleetViewModel(service: fake)
        let device = try decode(ConnectedDevice.self, deviceJSON)
        await model.refresh()
        model.start(device: device, source: device.mediaSources[0], profileId: "bad")
        await Task.yield(); XCTAssertEqual(fake.starts, 0)
        model.start(device: device, source: device.mediaSources[0], profileId: "720p15")
        await Task.yield(); model.suspend(clear: true)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(model.sessions.isEmpty); XCTAssertTrue(model.busy.isEmpty)
    }

    func testUncertainStartReusesKeyAndCannotChangeProfileAcrossSuspend() async throws {
        let fake = FakeRealtimeMediaService()
        let device = try decode(ConnectedDevice.self, deviceJSON)
        fake.emptySessions = true; fake.failStart = true
        let model = RealtimeMediaFleetViewModel(service: fake)
        let source = try sourceWithAlternativeProfile(device)
        await model.refresh()
        model.start(device: device, source: source, profileId: "720p15")
        try await waitUntilIdle(model)
        let first = try XCTUnwrap(fake.startInputs.first)
        model.start(device: device, source: source, profileId: "480p15")
        try await waitUntilIdle(model)
        XCTAssertEqual(fake.starts, 1, "A supported profile change cannot bypass an uncertain start")
        XCTAssertNotNil(model.error)
        model.suspend()
        await model.refresh()
        model.start(device: device, source: source, profileId: "480p15")
        try await waitUntilIdle(model)
        XCTAssertEqual(fake.starts, 1, "Background/foreground does not discard the pending intent")
        model.start(device: device, source: source, profileId: "720p15")
        try await waitUntilIdle(model)
        XCTAssertEqual(fake.startInputs.count, 2)
        XCTAssertEqual(fake.startInputs.last?.idempotencyKey, first.idempotencyKey)
        XCTAssertEqual(fake.startInputs.last?.profileId, first.profileId)
    }

    func testRecoveredActiveStartClearsKeyEvenWhenRecordingRefreshFails() async throws {
        let fake = FakeRealtimeMediaService()
        let device = try decode(ConnectedDevice.self, deviceJSON)
        fake.emptySessions = true; fake.failStart = true
        let model = RealtimeMediaFleetViewModel(service: fake)
        await model.refresh()
        model.start(device: device, source: device.mediaSources[0], profileId: "720p15")
        try await waitUntilIdle(model)
        let firstKey = try XCTUnwrap(fake.startInputs.first?.idempotencyKey)
        fake.emptySessions = false; fake.failRecordings = true
        await model.refresh()
        XCTAssertTrue(model.sessions.first?.active == true)
        model.start(device: device, source: device.mediaSources[0], profileId: "720p15")
        try await waitUntilIdle(model)
        XCTAssertEqual(fake.starts, 1, "Recovered active sessions must not be started again")
        fake.failRecordings = false
        fake.sessionList = [try decode(RealtimeMediaSession.self, sessionJSON.replacingOccurrences(of: "\"live\"", with: "\"stopped\""))]
        await model.refresh()
        model.start(device: device, source: device.mediaSources[0], profileId: "720p15")
        try await waitUntilIdle(model)
        XCTAssertEqual(fake.starts, 2)
        XCTAssertNotEqual(fake.startInputs.last?.idempotencyKey, firstKey, "A new stream must not replay the recovered start")
    }

    func testUnmatchedOrTerminalSessionDoesNotClearUncertainStart() async throws {
        let fake = FakeRealtimeMediaService()
        let device = try decode(ConnectedDevice.self, deviceJSON)
        fake.emptySessions = true; fake.failStart = true
        let model = RealtimeMediaFleetViewModel(service: fake)
        await model.refresh()
        model.start(device: device, source: device.mediaSources[0], profileId: "720p15")
        try await waitUntilIdle(model)
        let firstKey = try XCTUnwrap(fake.startInputs.first?.idempotencyKey)
        for (original, replacement) in [("\"deviceId\":\"pi\"", "\"deviceId\":\"other\""),
                                        ("\"sourceId\":\"camera\"", "\"sourceId\":\"other\""),
                                        ("\"profileId\":\"720p15\"", "\"profileId\":\"480p15\""),
                                        ("\"live\"", "\"stopped\"")] {
            fake.sessionList = [try decode(RealtimeMediaSession.self, sessionJSON.replacingOccurrences(of: original, with: replacement))]
            await model.refresh()
            fake.sessionList = []
            await model.refresh()
            model.start(device: device, source: device.mediaSources[0], profileId: "720p15")
            try await waitUntilIdle(model)
            XCTAssertEqual(fake.startInputs.last?.idempotencyKey, firstKey)
        }
        XCTAssertEqual(fake.starts, 5)
    }

    func testInFlightProfileTapDoesNotCreatePendingIntent() async throws {
        let fake = FakeRealtimeMediaService()
        let device = try decode(ConnectedDevice.self, deviceJSON)
        fake.emptySessions = true; fake.delayStart = true
        let model = RealtimeMediaFleetViewModel(service: fake)
        let source = try sourceWithAlternativeProfile(device)
        await model.refresh()
        model.start(device: device, source: source, profileId: "720p15")
        model.start(device: device, source: source, profileId: "480p15")
        try await waitUntilIdle(model)
        XCTAssertEqual(fake.starts, 1)
        model.start(device: device, source: source, profileId: "480p15")
        try await waitUntilIdle(model)
        XCTAssertEqual(fake.startInputs.map(\.profileId), ["720p15", "480p15"])
        XCTAssertNotEqual(fake.startInputs.first?.idempotencyKey, fake.startInputs.last?.idempotencyKey)
    }

    func testViewerSubscribesBeforeConnectResolvesAndCancelsPolling() async throws {
        var subscribed = false
        var calls = 0
        try await RealtimeMediaViewerConnection.connect(timeoutNanoseconds: 500_000_000) {
            while !subscribed { try await Task.sleep(nanoseconds: 1_000_000) }
        } subscribe: {
            calls += 1; subscribed = true
        }
        XCTAssertTrue(subscribed)
        let completedCalls = calls
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(calls, completedCalls, "Connection completion must drain its subscription task")
    }

    func testViewerConnectionTimeoutCancelsEstablishment() async throws {
        var cancelled = false
        do {
            try await RealtimeMediaViewerConnection.connect(timeoutNanoseconds: 20_000_000) {
                defer { cancelled = Task.isCancelled }
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } subscribe: { /* The test does not need a live subscription. */ }
            XCTFail("Expected bounded connection timeout")
        } catch { XCTAssertTrue(error is DeviceFormError) }
        XCTAssertTrue(cancelled)
    }

    func testViewerSubscriptionFailureCancelsEstablishment() async throws {
        var cancelled = false
        do {
            try await RealtimeMediaViewerConnection.connect {
                defer { cancelled = Task.isCancelled }
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } subscribe: { throw DeviceFormError("Subscription failed") }
            XCTFail("Expected subscription failure")
        } catch { XCTAssertTrue(error is DeviceFormError) }
        XCTAssertTrue(cancelled)
    }

    func testViewerCancellationDrainsConnectionChildren() async throws {
        var subscribed = false
        var cancelled = false
        let task = Task {
            try await RealtimeMediaViewerConnection.connect {
                defer { cancelled = Task.isCancelled }
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } subscribe: { subscribed = true }
        }
        for _ in 0..<100 where !subscribed { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(subscribed)
        task.cancel()
        do { try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(cancelled)
    }

    func testViewerMissingVideoHasBoundedRetries() async throws {
        var recovery = RealtimeMediaViewerRecovery()
        for attempt in 0..<4 {
            let now = Double(attempt * 100)
            recovery.beginAttempt(now: now)
            XCTAssertNoThrow(try recovery.observe(rendering: false, now: now + 29))
            XCTAssertThrowsError(try recovery.observe(rendering: false, now: now + 30))
            XCTAssertEqual(recovery.retryAfterFailure(), attempt < 3)
            if attempt < 3 { XCTAssertEqual(recovery.retryDelayNanoseconds, UInt64(1 << (attempt + 1)) * 1_000_000_000) }
        }
    }

    func testViewerFrozenFramesRequireSustainedRenderingToResetRetries() async throws {
        var recovery = RealtimeMediaViewerRecovery()
        XCTAssertTrue(recovery.retryAfterFailure())
        recovery.beginAttempt(now: 100)
        try recovery.observe(rendering: true, now: 101)
        try recovery.observe(rendering: false, now: 129)
        try recovery.observe(rendering: true, now: 130)
        try recovery.observe(rendering: true, now: 159)
        XCTAssertEqual(recovery.failures, 1, "Intermittent frames do not reset the retry budget")
        try recovery.observe(rendering: true, now: 160)
        XCTAssertEqual(recovery.failures, 0)
        XCTAssertNoThrow(try recovery.observe(rendering: false, now: 189))
        XCTAssertThrowsError(try recovery.observe(rendering: false, now: 190))
    }

    private func waitUntilIdle(_ model: RealtimeMediaFleetViewModel) async throws {
        for _ in 0..<200 where !model.busy.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(model.busy.isEmpty, "Media mutation did not settle")
    }

    private func sourceWithAlternativeProfile(_ device: ConnectedDevice) throws -> RealtimeMediaSource {
        let source = device.mediaSources[0]
        let alternate = try decode(RealtimeMediaProfile.self, #"{"id":"480p15","kind":"video","codec":"h264"}"#)
        return RealtimeMediaSource(sourceId: source.sourceId, label: source.label, kinds: source.kinds,
            profiles: source.profiles + [alternate], publisherModes: source.publisherModes, interactive: source.interactive)
    }
}

final class AccountDeleteHTTPTests: ConfiguredServerTestCase {
    private var oldToken: String?

    override func setUp() {
        super.setUp()
        oldToken = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN")
        KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "isolated-test-token")
    }

    override func tearDown() {
        StubDeviceURLProtocol.handler = nil
        if let oldToken {
            KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: oldToken)
        } else {
            KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN")
        }
        super.tearDown()
    }

    @MainActor
    func testTotpUsesTheSelectedServerAndClearsStaleStatusOnFailure() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDeviceURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = APIClient(session: session, configuration: APIClientConfiguration(
            baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: ""
        ))
        let auth = AuthService(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: "", apiClient: client)
        let model = AccountAccessViewModel(userService: UserService(apiClient: client), authService: auth)

        for (status, enabled, enrolled) in [(200, true, true), (503, false, false), (200, false, false), (200, true, false)] {
            StubDeviceURLProtocol.handler = { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/v1/auth/totp/status")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer isolated-test-token")
                let body = #"{"enabled":\#(enabled),"enrolled":\#(enrolled),"backupCodesEnabled":true,"backupCodesRemaining":0}"#
                return (status, Data(body.utf8))
            }
            await model.refreshTotpStatus()
            XCTAssertEqual(model.totpStatus == nil, status != 200)
            XCTAssertEqual(model.isTotpEnabledOnServer, enabled)
            XCTAssertEqual(model.isTotpEnabledForUser, enrolled)
        }
    }

    func testDeletesSendVerificationInHeadersWithoutBodies() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDeviceURLProtocol.self]
        let client = APIClient(
            session: URLSession(configuration: configuration),
            configuration: APIClientConfiguration(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: "")
        )
        let users = UserService(apiClient: client)
        let auth = AuthService(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: "", apiClient: client)

        for proof in ["verification-proof", nil] as [String?] {
            StubDeviceURLProtocol.handler = { request in
                XCTAssertEqual(request.httpMethod, "DELETE")
                XCTAssertEqual(request.url?.path, "/api/v1/users/me/identities/identity")
                XCTAssertTrue(requestBody(request).isEmpty)
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Passkey-Verification-Token"), proof)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer isolated-test-token")
                return (204, Data())
            }
            try await users.unlinkIdentity("identity", passkeyVerificationToken: proof)

            StubDeviceURLProtocol.handler = { request in
                XCTAssertEqual(request.httpMethod, "DELETE")
                XCTAssertEqual(request.url?.path, "/api/v1/auth/totp")
                XCTAssertTrue(requestBody(request).isEmpty)
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Passkey-Verification-Token"), proof)
                return (204, Data())
            }
            try await auth.accountAccess.disableTotp(passkeyVerificationToken: proof)
        }
    }
}

@MainActor
final class MemoryManagementTests: XCTestCase {
    private func model() throws -> MemoryManagementViewModel {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubDeviceURLProtocol.self]
        let endpoint = try XCTUnwrap(URL(string: "https://example.invalid/api/v1"))
        let client = GaiaClient(endpoint: endpoint, session: URLSession(configuration: config)) { _ in "fixture" }
        return MemoryManagementViewModel(memoryService: MemoryService(apiClient: client), projects: ProjectsClient(api: client))
    }

    func testSavedMemoriesSharesInitialLoadWhenOverviewDisappears() async throws {
        let model = try model()
        let started = expectation(description: "Saved memories request started")
        let finish = DispatchSemaphore(value: 0)
        let pages = RequestCounter()
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            let body: String
            switch request.url?.lastPathComponent {
            case "chat-default": body = #"{"fresh":false}"#
            case "learning": body = #"{"enabled":false,"available":true}"#
            case "learned": body = #"{"memories":[]}"#
            case "memories":
                pages.increment()
                started.fulfill()
                _ = finish.wait(timeout: .now() + 8)
                body = #"{"memories":[{"id":"a","content":"Original","userId":"qa"}],"total":1}"#
            default: return (404, Data())
            }
            return (200, Data(body.utf8))
        }
        let overview = Task { await model.loadIfNeeded() }
        await fulfillment(of: [started], timeout: 5)
        overview.cancel()
        finish.signal()
        await model.loadIfNeeded()
        await overview.value
        XCTAssertEqual(pages.value, 1)
        XCTAssertNil(model.pageErrorMessage)
        XCTAssertEqual(model.memories.map(\.id), ["a"])
        XCTAssertTrue(model.hasLoadedLearning)
    }

    func testDeletingLastVisibleMemoryKeepsNextPageAvailable() async throws {
        let model = try model()
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            if request.httpMethod == "DELETE" { return (204, Data()) }
            if request.url?.query?.contains("cursor=more") == true {
                return (200, Data(#"{"memories":[{"id":"b","content":"Older","userId":"qa"}],"total":1}"#.utf8))
            }
            return (200, Data(#"{"memories":[{"id":"a","content":"Latest","userId":"qa"}],"total":2,"nextCursor":"more"}"#.utf8))
        }
        await model.loadFirstPage()
        let first = try XCTUnwrap(model.memories.first)
        await model.deleteMemory(first)
        XCTAssertTrue(model.memories.isEmpty)
        XCTAssertTrue(model.hasSavedResults)
        XCTAssertTrue(model.hasMoreSaved)
        await model.loadMore()
        XCTAssertEqual(model.memories.map(\.id), ["b"])
        XCTAssertFalse(model.hasMoreSaved)
    }

    func testFailedSearchDoesNotRetainActionsOrCursorFromPreviousResults() async throws {
        let model = try model()
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.query?.contains("query=") == true { return (500, Data()) }
            return (200, Data(#"{"memories":[{"id":"a","content":"Original","userId":"qa"}],"total":2,"nextCursor":"more"}"#.utf8))
        }
        await model.loadFirstPage()
        XCTAssertTrue(model.canClearSaved)
        model.searchText = "new"
        XCTAssertTrue(model.searchPending)
        XCTAssertFalse(model.canClearSaved)
        await model.loadMore()
        await model.clearAllMemories()
        await model.applySearch()
        XCTAssertNotNil(model.pageErrorMessage)
        XCTAssertNil(model.nextCursor)
        XCTAssertTrue(model.memories.isEmpty)
        XCTAssertEqual(model.total, 0)
        XCTAssertEqual(model.allTotal, 2)
        XCTAssertFalse(model.canClearSaved)
        await model.clearSearch()
        XCTAssertEqual(model.memories.map(\.id), ["a"])
        XCTAssertTrue(model.canClearSaved)
    }

    func testLearnedFailureDoesNotHideSavedMemoriesOrInvalidatePreferences() async throws {
        let model = try model()
        let loads = RequestCounter()
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            let body: String
            switch request.url?.lastPathComponent {
            case "chat-default": body = #"{"fresh":true}"#
            case "learning": body = #"{"enabled":false,"available":true}"#
            case "memories": body = #"{"memories":[{"id":"a","content":"Example","userId":"qa"}],"total":1}"#
            case "learned":
                loads.increment()
                if loads.value == 1 { return (400, Data()) }
                body = #"{"memories":[],"nextCursor":""}"#
            default: return (404, Data())
            }
            return (200, Data(body.utf8))
        }
        await model.loadIfNeeded()
        XCTAssertNotNil(model.learnedError)
        XCTAssertFalse(model.hasLoadedLearning)
        XCTAssertNil(model.learningError)
        XCTAssertEqual(model.freshDefault, true)
        XCTAssertTrue(model.hasLoadedSaved)
        XCTAssertEqual(model.allTotal, 1)
        await model.refresh()
        XCTAssertNil(model.learnedError)
        XCTAssertTrue(model.hasLoadedLearning)
        XCTAssertNil(model.learnedCursor)
        XCTAssertEqual(model.memories.map(\.id), ["a"])
    }

    func testOverlappingSavedPagesDoNotRepeatRowsOrOfferAStuckCursor() async throws {
        let model = try model()
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            let first = #"{"id":"a","content":"Latest","userId":"qa"}"#
            let older = #"{"id":"b","content":"Older","userId":"qa"}"#
            let rows = request.url?.query?.contains("cursor=more") == true ? [first, older, older] : [first]
            return (200, Data(#"{"memories":[\#(rows.joined(separator: ","))],"total":2,"nextCursor":"more"}"#.utf8))
        }
        await model.loadFirstPage()
        await model.loadMore()
        XCTAssertEqual(model.memories.map(\.id), ["a", "b"])
        XCTAssertFalse(model.hasMoreSaved)
    }

    func testOrganizingScopeOnlyAffectsItsOwnReceipt() async throws {
        let model = try model()
        defer { StubDeviceURLProtocol.handler = nil }
        StubDeviceURLProtocol.handler = { request in
            let body: String
            switch request.url?.lastPathComponent {
            case "chat-default": body = #"{"fresh":false}"#
            case "learning": body = #"{"enabled":true,"available":true}"#
            case "projects": body = #"[{"id":"sky","name":"Orchid","revision":1,"pinned":false,"memoryMode":"default"}]"#
            case "learned", "memories": body = #"{"memories":[],"total":0}"#
            case "organize": body = #"{"queued":1}"#
            default: return (404, Data())
            }
            return (200, Data(body.utf8))
        }
        await model.refresh()
        XCTAssertEqual(model.organizeScope, "Personal")
        await model.organize()
        XCTAssertEqual(model.organizeReceipt, "Personal · 1 pending memory prioritized.")
        model.organizeProject = "sky"
        XCTAssertNil(model.organizeReceipt)
        XCTAssertEqual(model.organizeScope, "Orchid")
        await model.organize()
        XCTAssertEqual(model.organizeReceipt, "Orchid · 1 pending memory prioritized.")
        XCTAssertEqual(model.freshDefault, false)
        XCTAssertEqual(model.learningPreference?.enabled, true)
    }
}

final class ConnectedDeviceHTTPTests: ConfiguredServerTestCase {
    private var oldToken: String?
    override func setUp() {
        super.setUp(); oldToken = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN")
        KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "isolated-test-token")
    }
    override func tearDown() {
        StubDeviceURLProtocol.handler = nil
        if let oldToken { KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: oldToken) }
        else { KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN") }
        super.tearDown()
    }

    @MainActor
    func testRetiredLayerModelStillFindsOnlyThisAccountsLocalDraft() async throws {
        let api = client()
        let service = MediaLibraryService(apiClient: api)
        let lookups = RequestCounter()
        StubDeviceURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path == "/api/v1/models" { return (200, Data(#"{"models":[]}"#.utf8)) }
            XCTAssertEqual(request.url?.path, "/api/v1/users/me")
            lookups.increment()
            return (200, Data(#"{"id":"owner"}"#.utf8))
        }
        let id = UUID().uuidString
        let other = UUID().uuidString
        let files = try [
            LayerDraft.location([api.apiRoot, "owner", id]),
            LayerDraft.location([api.apiRoot, "other", other]),
            LayerDraft.location(["https://another.invalid/api/v1", "owner", other])
        ]
        defer { for file in files { try? FileManager.default.removeItem(at: file) } }
        let draft = try LayerDraft(svg: "<svg><rect/></svg>", edits: [:])
        for file in files { try JSONSerialization.data(withJSONObject: draft.dictionary).write(to: file) }

        let catalog = await service.layerModels()
        XCTAssertTrue(catalog.isEmpty)
        async let mine = service.hasLayerDraft(for: id)
        async let unrelated = service.hasLayerDraft(for: other)
        let matches = await (mine, unrelated)
        XCTAssertTrue(matches.0)
        XCTAssertFalse(matches.1)
        let scope = try await service.layerDraftScope()
        XCTAssertEqual(scope, [api.apiRoot, "owner"])
        XCTAssertEqual(lookups.value, 1)
    }

    @MainActor
    func testCompletedRenderCannotBeCancelledWhileNotificationIsPending() async throws {
        let notifying = expectation(description: "Saved video is being announced")
        let finish = DispatchSemaphore(value: 0)
        defer { finish.signal() }
        StubDeviceURLProtocol.handler = { request in
            if request.url?.path == "/api/v1/videos" {
                return (200, Data(#"{"media":[{"id":"clip","type":"video","origin":"generated","createdAt":"2026-12-01T12:00:00Z"}]}"#.utf8))
            }
            XCTAssertEqual(request.url?.path, "/api/v1/notifications")
            notifying.fulfill()
            _ = finish.wait(timeout: .now() + 8)
            return (204, Data())
        }
        let api = client()
        let service = MediaLibraryService(apiClient: api)
        let renders = service.renders
        let id = renders.start(.init(model: "fixture", prompt: "Test clip"), notifications: NotificationService(apiClient: api))
        await fulfillment(of: [notifying], timeout: 5)
        XCTAssertTrue(renders.pending.isEmpty)
        renders.cancel(id)
        XCTAssertEqual(renders.lastSaved?.id, "clip")
        XCTAssertEqual(renders.notice, "Video saved to your library.")
    }

    @MainActor
    func testLibrarySearchRetainsServerMatchesAndPageOrder() async {
        let library = MediaLibraryViewModel(service: MediaLibraryService(apiClient: client()))
        StubDeviceURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(params.first { $0.name == "query" }?.value, "video/mp4")
            XCTAssertEqual(params.first { $0.name == "sort" }?.value, "oldest")
            let page = params.contains { $0.name == "cursor" } ? ["a", "b", "b"] : ["z", "a", "z"]
            let records = page.map { #"{"id":"\#($0)","type":"video","mimeType":"video/mp4","createdAt":"2026-12-01T12:00:00Z","origin":"generated"}"# }
            return (200, Data(#"{"items":[\#(records.joined(separator: ","))],"nextCursor":"second"}"#.utf8))
        }
        await library.fetchMedia(.init(search: "video/mp4", sort: "oldest"))
        XCTAssertEqual(library.items.map(\.id), ["z", "a"])
        await library.loadMore()
        XCTAssertEqual(library.items.map(\.id), ["z", "a", "b"])
        XCTAssertNil(library.nextCursor)
        await library.fetchMedia()
        XCTAssertEqual(library.items.map(\.id), ["z", "a"])
        StubDeviceURLProtocol.handler = { _ in (200, Data(#"{"items":[]}"#.utf8)) }
        await library.fetchMedia(.init(type: .image))
        XCTAssertTrue(library.items.isEmpty)
        XCTAssertNil(library.nextCursor)
        XCTAssertNil(library.errorMessage)
    }

    @MainActor
    func testLibraryFilterChangeSupersedesPendingSearch() async {
        let library = MediaLibraryViewModel(service: MediaLibraryService(apiClient: client()))
        StubDeviceURLProtocol.handler = { request in
            XCTAssertFalse(request.url?.query?.contains("obsolete") == true)
            return (200, Data(#"{"items":[{"id":"new","type":"image","createdAt":"2026-12-01T12:00:00Z","origin":"uploaded"}]}"#.utf8))
        }
        let old = Task { await library.fetchMedia(.init(search: "obsolete"), debounceSearch: true) }
        for _ in 0..<100 where !library.isLoading { await Task.yield() }
        XCTAssertTrue(library.isLoading)
        await library.fetchMedia(.init(type: .image))
        await old.value
        XCTAssertEqual(library.items.map(\.id), ["new"])
        XCTAssertFalse(library.isLoading)
    }

    @MainActor
    func testLibraryDeliveryDoesNotDuplicateNotificationsOrAnnounceUncertainResults() async throws {
        let api = client()
        let service = MediaLibraryService(apiClient: api)
        let store = service.renders
        let replies = [
            (200, #"{"media":[{"id":"movie","type":"video","createdAt":"2026-12-01T12:00:00Z","origin":"generated"}],"completionNotified":true}"#),
            (400, #"{"error":"Invalid prompt","completionNotified":true}"#),
            (502, #"{"error":"Still processing","uncertain":true}"#),
            (504, #"{"error":"Gateway timed out"}"#),
            (0, "")
        ]
        for (status, body) in replies {
            let requests = RequestCounter()
            StubDeviceURLProtocol.handler = { request in
                requests.increment()
                XCTAssertEqual(request.url?.path, "/api/v1/videos")
                XCTAssertEqual(request.url?.query, "delivery=library")
                if status == 0 { throw URLError(.networkConnectionLost) }
                return (status, Data(body.utf8))
            }
            let id = store.start(.init(model: "fixture", prompt: "Test clip"), notifications: NotificationService(apiClient: api))
            await store.waitForCompletion(id)
            XCTAssertEqual(requests.value, 1)
            XCTAssertTrue(store.pending.isEmpty)
            XCTAssertEqual(store.lastSaved?.id, status == 200 ? "movie" : nil)
            if status >= 500 || status == 0 {
                XCTAssertTrue(store.notice?.contains("before generating again") == true)
            }
            if status == 400 { XCTAssertFalse(store.notice?.contains("before generating again") == true) }
        }
    }

    @MainActor
    func testMusicInstrumentalImportAndUploadPreserveTheSavedAudioID() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64_000))
            buffer.frameLength = buffer.frameCapacity
            let samples = try XCTUnwrap(buffer.int16ChannelData?[0])
            samples.initialize(repeating: 0, count: Int(buffer.frameLength))
            let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: false)
            try file.write(from: buffer)
        }

        let clip = try await ChatMediaAttachment.read(url, kind: .audio, uploadLimit: 1_000_000)
        XCTAssertEqual(clip.mimeType, "audio/wav")
        XCTAssertEqual(try XCTUnwrap(clip.durationSeconds), 4, accuracy: 0.05)
        XCTAssertTrue(clip.data.isEmpty)
        let prepared = try await clip.preparedUpload(maximumBytes: 1_000_000)
        let requests = RequestCounter()
        StubDeviceURLProtocol.handler = { request in
            requests.increment()
            switch request.url?.path {
            case "/api/v1/media/uploads":
                XCTAssertEqual(request.httpMethod, "POST")
                return (200, Data(#"{"uploadId":"instrumental","missingParts":[0]}"#.utf8))
            case "/api/v1/media/uploads/instrumental/parts/0":
                XCTAssertEqual(request.httpMethod, "PUT")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/octet-stream")
                return (204, Data())
            case "/api/v1/media/uploads/instrumental/complete":
                return (200, Data(#"{"id":"clip","type":"audio","mimeType":"audio/wav","origin":"uploaded","createdAt":"2026-12-14T12:00:00Z","duration":4}"#.utf8))
            default:
                XCTFail("Unexpected media upload route")
                throw URLError(.unsupportedURL)
            }
        }
        let service = MediaLibraryService(apiClient: client())
        let saved = try await service.uploadMedia(prepared, partBytes: 1_000_000)
        XCTAssertEqual(requests.value, 3)
        XCTAssertEqual(saved.id, "clip")
        XCTAssertFalse(saved.isGeneratedMusic)
    }

    @MainActor
    func testAbsentMusicCatalogIsOptionalButOutagesAreRetryable() async throws {
        let service = MediaLibraryService(apiClient: client())
        for status in [200, 404, 405, 403, 503] {
            StubDeviceURLProtocol.handler = { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/v1/music/models")
                XCTAssertNil(request.url?.query)
                if status == 200 { return (status, Data(#"{"models":[],"defaultModel":""}"#.utf8)) }
                return (status, Data(#"{"error":"Music models unavailable"}"#.utf8))
            }
            do {
                let models = try await service.availableMusicModels()
                XCTAssertTrue([200, 404, 405].contains(status))
                XCTAssertTrue(models.isEmpty)
            } catch {
                XCTAssertTrue([403, 503].contains(status))
            }
        }
    }

    @MainActor
    func testMusicDeliveryReportsSaveAndUncertaintyWithoutRetriesOrVideoNotifications() async {
        let service = MediaLibraryService(apiClient: client())
        let store = service.renders
        let replies = [
            (200, #"{"media":[{"id":"song","type":"audio","createdAt":"2026-12-14T12:00:00Z","origin":"generated"}],"completionNotified":false}"#),
            (200, #"{"media":[{"id":"movie","type":"video","createdAt":"2026-12-14T12:00:00Z","origin":"generated"}]}"#),
            (502, #"{"error":"Unable to generate music","code":"music_generation_failed"}"#),
            (504, #"{"error":"Gateway timed out"}"#),
            (0, "")
        ]
        for (status, body) in replies {
            let requests = RequestCounter()
            StubDeviceURLProtocol.handler = { request in
                requests.increment()
                XCTAssertEqual(request.url?.path, "/api/v1/music")
                XCTAssertEqual(request.url?.query, "delivery=library")
                if status == 0 { throw URLError(.networkConnectionLost) }
                return (status, Data(body.utf8))
            }
            let id = store.startMusic(.init(model: "fixture/song", prompt: "Test track", format: "wav"))
            XCTAssertEqual(store.pending.first?.isMusic, true)
            await store.waitForCompletion(id)
            XCTAssertEqual(requests.value, 1)
            XCTAssertTrue(store.pending.isEmpty)
            if body.contains("song") {
                XCTAssertEqual(store.lastSaved?.id, "song")
                XCTAssertTrue(store.notice?.contains("notification could not be delivered") == true)
            } else {
                XCTAssertNil(store.lastSaved)
                XCTAssertEqual(store.notice?.contains("before generating again"), status != 502)
            }
            store.clearNotice()
            XCTAssertNil(store.notice)
            XCTAssertNil(store.lastSaved)
        }
    }

    @MainActor
    func testConfirmedVideoFailureStillNotifiesOnceWhenTheServerDidNot() async {
        let api = client()
        let service = MediaLibraryService(apiClient: api)
        let notifications = RequestCounter()
        StubDeviceURLProtocol.handler = { request in
            if request.url?.path == "/api/v1/videos" {
                return (502, Data(#"{"error":"Video generation failed","code":"video_generation_failed"}"#.utf8))
            }
            XCTAssertEqual(request.url?.path, "/api/v1/notifications")
            let body = try JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any]
            XCTAssertEqual(body?["type"] as? String, "media.video_failed")
            notifications.increment()
            return (204, Data())
        }
        let id = service.renders.start(.init(model: "fixture", prompt: "Clip"), notifications: NotificationService(apiClient: api))
        await service.renders.waitForCompletion(id)
        XCTAssertEqual(notifications.value, 1)
        XCTAssertNil(service.renders.lastSaved)
    }

    func testCurrentMediaContractAndPagination() async throws {
        StubDeviceURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/media")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first { $0.name == "cursor" }?.value, "next-page")
            return (200, Data(#"{"items":[{"id":"capture","type":"image","mimeType":"image/jpeg","fileName":"snapshot.jpg","signedUrl":"https://example.invalid/capture","signedUrlExpiresAt":"2026-09-07T02:00:00Z","fileSize":100,"origin":"connected_device","status":"ready","createdAt":"2026-09-07T01:00:00Z","updatedAt":"2026-09-07T01:00:00Z"}],"nextCursor":"older"}"#.utf8))
        }
        let page = try await MediaLibraryService(apiClient: client()).listMedia(cursor: "next-page")
        XCTAssertEqual(page.nextCursor, "older")
        let item = try XCTUnwrap(page.items.first)
        XCTAssertEqual(item.origin, .connectedDevice)
        XCTAssertEqual(item.temporaryURLValue?.host, "example.invalid")
        XCTAssertNotNil(item.timestampDate)
        XCTAssertEqual(item.format, "jpeg")
    }

    func testCurrentRecordingMetadataDecodesWithoutRetiredFields() throws {
        let item = try decode(MediaItem.self, #"{"id":"clip","type":"video","mimeType":"video/mp4","signedUrl":"https://example.invalid/clip","fileSize":2048,"origin":"connected_device","createdAt":"2026-09-07T01:00:00Z","duration":15.5,"resolution":{"width":1280,"height":720}}"#)
        XCTAssertEqual(item.type, .video)
        XCTAssertEqual(item.format, "mp4")
        XCTAssertEqual(item.duration, 15.5)
        XCTAssertEqual(item.resolution?.width, 1280)
    }

    func testRecordingUsesCurrentAuthenticatedRouteAndDuration() async throws {
        StubDeviceURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer isolated-test-token")
            XCTAssertEqual(request.url?.path, "/api/v1/realtime-media/sessions/session/recordings")
            XCTAssertEqual(request.httpMethod, "POST")
            let wire = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
            XCTAssertEqual(wire["durationSeconds"] as? Int, 15)
            return (200, Data(recordingJSON.utf8))
        }
        let result = try await RealtimeMediaService(apiClient: client()).record("session", durationSeconds: 15)
        XCTAssertEqual(result.id, "recording")
    }
    @MainActor
    func testCatalogRoute() async throws {
        let api = client()
        let root = try XCTUnwrap(URL(string: api.apiRoot))
        let catalog = root.appendingPathComponent("connected-devices").appendingPathComponent("device-runtimes")
        StubDeviceURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url, catalog)
            return (200, Data(#"{"runtimes":[{"name":"local","displayName":"Local","defaultDeviceKind":"desktop","defaultLabel":"Desk","transport":"local_agent_websocket"}]}"#.utf8))
        }
        let model = ConnectedDevicesViewModel(connectedDeviceService: ConnectedDeviceService(apiClient: api))
        await model.openEnrollment()
        XCTAssertNil(model.enrollmentError)
        XCTAssertEqual(model.runtimeCatalog.map(\.name), ["local"])
        model.chooseRuntime("local")
        XCTAssertEqual(model.enrollmentForm.label, "Desk")
        XCTAssertEqual(model.enrollmentForm.deviceKind, "desktop")
        XCTAssertEqual(model.enrollmentForm.transport, "local_agent_websocket")
    }

    func testEmptyRuntimeCatalog() async throws {
        StubDeviceURLProtocol.handler = { _ in (200, Data(#"{"runtimes":[]}"#.utf8)) }
        let catalog = try await ConnectedDeviceService(apiClient: client()).listRuntimeCatalog()
        XCTAssertTrue(catalog.isEmpty)
    }
    func testForbiddenMediaIsNotDecoded() async throws {
        StubDeviceURLProtocol.handler = { _ in (403, Data(#"{"error":"forbidden"}"#.utf8)) }
        do { _ = try await RealtimeMediaService(apiClient: client()).snapshot("other-user"); XCTFail("Expected forbidden") }
        catch { XCTAssertFalse(String(describing: error).contains("deviceKey")) }
    }
    @MainActor
    func testRevokeSingleFlightFailureKeepsDevice() async throws {
        let counter = RequestCounter()
        let started = expectation(description: "Revoke request received")
        let release = DispatchSemaphore(value: 0)
        StubDeviceURLProtocol.handler = { request in
            if request.url?.path.hasSuffix("/revoke") == true {
                counter.increment()
                started.fulfill()
                _ = release.wait(timeout: .now() + 3)
                return (500, Data(#"{"error":"unavailable"}"#.utf8))
            }
            if request.url?.path.hasSuffix("/enrollments") == true { return (200, Data(#"{"enrollments":[]}"#.utf8)) }
            if request.url?.path.hasSuffix("/event-rules") == true { return (200, Data(#"{"rules":[]}"#.utf8)) }
            if request.url?.path.hasSuffix("/events") == true { return (200, Data(#"{"events":[]}"#.utf8)) }
            if request.url?.path.hasSuffix("/commands") == true { return (200, Data(#"{"commands":[]}"#.utf8)) }
            return (200, Data("{\"devices\":[\(deviceJSON)]}".utf8))
        }
        let model = ConnectedDevicesViewModel(connectedDeviceService: ConnectedDeviceService(apiClient: client()))
        await model.refresh()
        let device = try decode(ConnectedDevice.self, deviceJSON)
        let first = Task { await model.revokeDevice(device) }
        await fulfillment(of: [started], timeout: 2)
        await model.revokeDevice(device)
        release.signal()
        await first.value
        XCTAssertEqual(counter.value, 1)
        XCTAssertEqual(model.devices.first?.id, "pi")
        XCTAssertNil(model.deviceActionId)
        XCTAssertNotNil(model.errorMessage)
    }
    private func client() -> APIClient {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubDeviceURLProtocol.self]
        return APIClient(session: URLSession(configuration: config), configuration: APIClientConfiguration(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: ""))
    }
}

@MainActor
final class MediaPlaybackTests: XCTestCase {
    private func downloadedFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2, 3]).write(to: url)
        return url
    }

    func testPlaybackCopiesAreIndependentAndExportIsNotRemoved() async throws {
        let first = try MediaPlaybackFiles.store(downloadedFile(), extension: "mp4")
        let second = try MediaPlaybackFiles.store(downloadedFile(), extension: "mp4")
        let export = try downloadedFile()
        defer {
            MediaPlaybackFiles.remove(first)
            MediaPlaybackFiles.remove(second)
            try? FileManager.default.removeItem(at: export)
        }
        XCTAssertNotEqual(first, second)
        let model = MediaPlaybackModel()
        await model.load { first }
        await model.load { second }
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        await model.load { export }
        model.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: export.path))
    }

    func testLateOrCancelledPlaybackDeletesOnlyItsOwnDownload() async throws {
        let model = MediaPlaybackModel()
        let stale = try MediaPlaybackFiles.store(downloadedFile(), extension: "mp4")
        await model.load {
            model.close()
            return stale
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        let cancelled = try MediaPlaybackFiles.store(downloadedFile(), extension: "mp4")
        await Task { @MainActor in
            await model.load {
                withUnsafeCurrentTask { $0?.cancel() }
                return cancelled
            }
        }.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.path))
        XCTAssertNil(model.player.currentItem)
        XCTAssertFalse(model.isLoading)
    }

    func testVideoMetadataMatchesRequestedItemAndUsesSafeFileExtension() throws {
        let json = #"{"id":"video","type":"video","format":"bad/extension","signedUrl":"https://storage.example.test/file","origin":"conversation_attachment","createdAt":"2026-01-01T00:00:00Z"}"#
        let item = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        let url = try MediaLibraryViewModel.deliveryURL(for: item, expectedID: "video", expectedType: .video)
        XCTAssertEqual(MediaLibraryViewModel.downloadExtension(for: item, source: url), "mp4")
        XCTAssertThrowsError(try MediaLibraryViewModel.deliveryURL(for: item, expectedID: "other", expectedType: .video))
        XCTAssertThrowsError(try MediaLibraryViewModel.deliveryURL(for: item, expectedID: "video", expectedType: .image))

        let loopbackJSON = json.replacingOccurrences(of: "https://storage.example.test", with: "http://127.0.0.1:8080")
        let local = try JSONDecoder().decode(MediaItem.self, from: Data(loopbackJSON.utf8))
        XCTAssertEqual(try MediaLibraryViewModel.deliveryURL(for: local, expectedID: "video", expectedType: .video).host, "127.0.0.1")
    }

    func testPlaybackUsesLocalDownloadAndReleasesItemOnClose() async throws {
        let model = MediaPlaybackModel()
        await model.load { URL(fileURLWithPath: "/tmp/gaia-player-test.mp4") }
        XCTAssertNotNil(model.player.currentItem)
        model.pause()
        XCTAssertEqual(model.player.rate, 0)
        model.close()
        XCTAssertNil(model.player.currentItem)
        XCTAssertFalse(model.isLoading)
    }

    func testPlaybackDoesNotAcceptRemoteCredentialBearingURL() async throws {
        let model = MediaPlaybackModel()
        await model.load { URL(string: "https://example.invalid/video?token=private-test-value")! }
        XCTAssertNil(model.player.currentItem)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.errorMessage?.contains("private-test-value") == true)
    }

    func testLateDownloadCannotRestoreClosedPlayback() async throws {
        let model = MediaPlaybackModel()
        let task = Task {
            await model.load {
                try? await Task.sleep(nanoseconds: 30_000_000)
                return URL(fileURLWithPath: "/tmp/gaia-player-test.mp4")
            }
        }
        for _ in 0..<100 where !model.isLoading { await Task.yield() }
        XCTAssertTrue(model.isLoading)
        model.close()
        await task.value
        XCTAssertNil(model.player.currentItem)
        XCTAssertFalse(model.isLoading)
    }

    func testDownloadFinishingInBackgroundDoesNotStartPlayback() async throws {
        let model = MediaPlaybackModel()
        await model.load {
            model.setActive(false)
            return URL(fileURLWithPath: "/tmp/gaia-player-test.mp4")
        }
        XCTAssertNotNil(model.player.currentItem)
        XCTAssertEqual(model.player.timeControlStatus, .paused)
        model.setActive(true)
        XCTAssertEqual(model.player.timeControlStatus, .paused)
        model.close()
    }
}

private final class StubDeviceURLProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw DeviceFormError("No test handler") }
            let (status, data) = try handler(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

private final class RequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func increment() { lock.lock(); defer { lock.unlock() }; count += 1 }
}

private func requestBody(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open(); defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 1024)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }; data.append(buffer, count: count)
    }
    return data
}

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T { try JSONDecoder().decode(type, from: Data(json.utf8)) }

@MainActor
private final class FakeRealtimeMediaService: RealtimeMediaServing {
    var starts = 0
    var stops = 0
    var finishes = 0
    var recordingsStarted = 0
    var emptySessions = false
    var delayStart = false
    var delayRecordings = false
    var loadingRecordings = false
    var failStart = false
    var failRecordings = false
    var delaySnapshot = false
    var startInputs: [StartRealtimeMediaSession] = []
    var sessionList: [RealtimeMediaSession]?
    func capabilities() async throws -> RealtimeMediaCapabilities { RealtimeMediaCapabilities(enabled: true, ready: true, provider: "livekit", visionEnabled: true, reason: nil) }
    func listSessions() async throws -> [RealtimeMediaSession] { try sessionList ?? (emptySessions ? [] : [decode(RealtimeMediaSession.self, sessionJSON)]) }
    func getSession(_: String) async throws -> RealtimeMediaSession { try decode(RealtimeMediaSession.self, sessionJSON) }
    func start(_ input: StartRealtimeMediaSession) async throws -> RealtimeMediaSession {
        starts += 1
        startInputs.append(input)
        if delayStart { try? await Task.sleep(nanoseconds: 20_000_000) }
        if failStart { throw DeviceFormError("Start response lost") }
        return try decode(RealtimeMediaSession.self, sessionJSON)
    }
    func stop(_ id: String) async throws -> RealtimeMediaSession { stops += 1; return try await getSession(id) }
    func viewerGrant(_: String) async throws -> RealtimeMediaViewerGrant { throw DeviceFormError("Not used") }
    func snapshot(_: String) async throws -> RealtimeMediaSnapshot {
        if delaySnapshot { try await Task.sleep(nanoseconds: 200_000_000) }
        return RealtimeMediaSnapshot(mediaId: "media", mimeType: "image/jpeg", fileSize: 10, width: 1280, height: 720) }
    func record(_: String, durationSeconds _: Int?) async throws -> RealtimeMediaRecording {
        recordingsStarted += 1
        return try decode(RealtimeMediaRecording.self, recordingJSON)
    }
    func finishRecording(_ id: String) async throws -> RealtimeMediaRecording { finishes += 1; return try await getRecording(id) }
    func getRecording(_: String) async throws -> RealtimeMediaRecording { try decode(RealtimeMediaRecording.self, recordingJSON) }
    func listRecordings(_ id: String) async throws -> [RealtimeMediaRecording] {
        loadingRecordings = true
        if failRecordings { throw DeviceFormError("Recording refresh failed") }
        if delayRecordings { try await Task.sleep(nanoseconds: 50_000_000) }
        return [try await getRecording(id)]
    }
    func analyze(_ id: String, input _: AnalyzeRealtimeMedia) async throws -> RealtimeMediaAnalysis { try await getAnalysis(id) }
    func getAnalysis(_: String) async throws -> RealtimeMediaAnalysis { try decode(RealtimeMediaAnalysis.self, analysisJSON) }
    func listAnalyses(_ id: String) async throws -> [RealtimeMediaAnalysis] { [try await getAnalysis(id)] }
}

private let deviceJSON = #"{"id":"pi","label":"Trixie","deviceKind":"raspberry_pi","runtimeKind":"local_agent","status":"online","trusted":true,"defaultPermissions":{},"firstSeenAt":"2026-09-06T12:00:00Z","createdAt":"2026-09-06T12:00:00Z","updatedAt":"2026-09-06T12:00:00Z","supportedActions":["servo_set_angle"],"realtimeMediaSources":[{"sourceId":"camera","kinds":["video"],"profiles":[{"id":"720p15","kind":"video","codec":"h264","width":1280,"height":720,"framesPerSecond":15}],"publisherModes":["whip"]}],"health":{"status":"online","activeConnectionCount":1,"recentReconnectCount":0,"artifactPendingCount":2,"artifactPendingBytes":128}}"#
private let sessionJSON = #"{"id":"session","userId":"user","deviceId":"pi","sourceId":"camera","profileId":"720p15","transport":"local_agent_websocket","state":"live","revision":1,"provider":"livekit","leaseExpiresAt":"2026-09-06T13:00:00Z","maximumEndsAt":"2026-09-06T14:00:00Z","createdAt":"2026-09-06T12:00:00Z","updatedAt":"2026-09-06T12:00:00Z"}"#
private let recordingJSON = #"{"id":"recording","userId":"user","sessionId":"session","state":"recording","revision":1,"interrupted":false,"expiresAt":"2026-09-06T13:00:00Z","createdAt":"2026-09-06T12:00:00Z","updatedAt":"2026-09-06T12:00:00Z"}"#
private let analysisJSON = #"{"id":"analysis","userId":"user","sessionId":"session","state":"queued","prompt":"Describe","frameCount":3,"retainEvidence":false,"conversationId":"conversation","runId":null,"createdAt":"2026-09-06T12:00:00Z","updatedAt":"2026-09-06T12:00:00Z"}"#
private let ruleJSON = #"{"id":"rule","name":"Motion","enabled":true,"eventType":"sensor.motion.detected","cooldownSeconds":300,"failureBackoffSeconds":60,"hourlyAttemptLimit":12,"effects":[{"type":"notify"},{"type":"post_message"},{"type":"run_ai","instructions":"Describe"},{"type":"invoke_device_action","action":"servo_set_angle"},{"id":"effect-camera","type":"realtime_media","sourceId":"camera","profileId":"720p15","operation":"start_recording","futureField":"preserved"}],"attemptCount":0,"triggerCount":0,"createdAt":"2026-09-06T12:00:00Z","updatedAt":"2026-09-06T12:00:00Z"}"#

final class SpeechTranscriptionContractTests: XCTestCase {
    @MainActor
    func testWordDetailsReflectReturnedAnnotations() throws {
        let cases: [(String, String?, String)] = [
            (#"{"text":"hello"}"#, nil, ""),
            (#"{"text":"hello","speaker":"A"}"#, "Speaker details", "A"),
            (#"{"text":"hello","startSeconds":0,"endSeconds":0.24}"#, "Word timings", "0.00–0.24 s"),
            (#"{"text":"hello","speaker":"A","endSeconds":0.24}"#, "Speakers and word timings", "A · Until 0.24 s")
        ]
        for (json, title, detail) in cases {
            let word = try JSONDecoder().decode(TranscriptionResult.Word.self, from: Data(json.utf8))
            XCTAssertEqual(TranscriptWordDetails(words: [word], expanded: .constant(true)).title, title)
            XCTAssertEqual(TranscriptWordDetails.detail(for: word), detail)

            let view = VStack(alignment: .leading, spacing: 0) {
                Text("hello")
                TranscriptWordDetails(words: [word], expanded: .constant(true))
            }.frame(width: 320, alignment: .leading).padding()
            let renderer = ImageRenderer(content: view)
            let image = try XCTUnwrap(renderer.uiImage)
            let shot = XCTAttachment(image: image)
            shot.name = title ?? "Plain transcript"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    func testTurnTimestampsSurviveDecodingAndJSONExport() throws {
        let json = #"{"text":"Hello","segments":[{"id":"turn-1","text":"Hello","speaker":"A","startSeconds":0,"endSeconds":0.24}]}"#
        let result = try JSONDecoder().decode(TranscriptionResult.self, from: Data(json.utf8))
        XCTAssertNil(result.words)
        let data = try JSONEncoder().encode(result)
        let exported = try JSONDecoder().decode(TranscriptionResult.self, from: data)
        let turn = try XCTUnwrap(exported.segments?.first)
        XCTAssertEqual(turn.id, "turn-1")
        XCTAssertEqual(turn.text, "Hello")
        XCTAssertEqual(turn.speaker, "A")
        XCTAssertEqual(turn.startSeconds, 0)
        XCTAssertEqual(turn.endSeconds, 0.24)
    }

    func testLiveTurnsOrderAndLatePartialsPreserveFinalText() throws {
        var items: [TranscriptionItem] = []
        for json in [
            #"{"type":"transcription.final","itemId":"b","previousItemId":"a","text":"Second"}"#,
            #"{"type":"transcription.final","itemId":"a","text":"First"}"#,
            #"{"type":"transcription.partial","itemId":"a","text":"stale"}"#,
            #"{"type":"transcription.committed","itemId":"a"}"#
        ] { items = TranscriptionItem.reconcile(items, event: try decode(TranscriptionLiveEvent.self, json)) }
        XCTAssertEqual(items.map(\.id), ["a", "b"])
        XCTAssertEqual(items.map(\.text), ["First", "Second"])
        XCTAssertTrue(items.allSatisfy(\.final))
    }
    func testMultipartPreservesArraysBooleansAndAudio() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([1, 2, 3, 4]).write(to: file)
        var options = TranscriptionOptions(model: "google/gemini-test")
        options.languages = ["en-US", "fr-FR"]; options.diarization = false; options.timestamps = true
        let data = try TranscriptionService.multipart(file: file, options: options, stream: true, boundary: "BOUNDARY")
        let body = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"languages\"\r\n\r\n[\"en-US\",\"fr-FR\"]"))
        XCTAssertTrue(body.contains("name=\"diarization\"\r\n\r\nfalse"))
        XCTAssertTrue(body.contains("name=\"timestamps\"\r\n\r\ntrue"))
        XCTAssertTrue(body.contains("name=\"platform\"\r\n\r\ngoogle"))
        XCTAssertTrue(body.contains("name=\"stream\"\r\n\r\ntrue"))
        XCTAssertTrue(body.hasSuffix("\r\n--BOUNDARY--\r\n"))
        XCTAssertNotNil(data.range(of: Data([1, 2, 3, 4])))
    }
    func testCapabilitiesOnlyOfferConfiguredMatchingModes() throws {
        let json = #"{"providers":[{"id":"openai","configured":true,"models":[{"id":"openai/file","displayName":"File","modes":["file","file-stream"],"settings":["prompt"],"formats":["wav"]},{"id":"openai/live","displayName":"Live","modes":["live"],"settings":[],"formats":[]}]},{"id":"google","configured":false,"models":[{"id":"google/file","displayName":"Unavailable","modes":["file"],"settings":[],"formats":["wav"]}]}],"defaults":{"file":"openai/file","live":"openai/live"},"limits":{"sessionMs":60000,"idleMs":15000,"finalizationMs":15000,"maxFrameBytes":4800}}"#
        let capabilities = try decode(TranscriptionCapabilities.self, json)
        XCTAssertEqual(capabilities.models(for: "file").map(\.id), ["openai/file"])
        XCTAssertEqual(capabilities.models(for: "live").map(\.id), ["openai/live"])
    }
}

final class SpeechTranscriptionHTTPTests: ConfiguredServerTestCase {
    private var oldToken: String?
    override func setUp() {
        super.setUp(); oldToken = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN")
        KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "isolated-test-token")
    }
    override func tearDown() {
        StubDeviceURLProtocol.handler = nil
        if let oldToken { KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: oldToken) }
        else { KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN") }
        super.tearDown()
    }
    @MainActor
    func testStreamingFileUsesPostAndRequiresCompletedEvent() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([1, 2]).write(to: file)
        StubDeviceURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/audio/speech/stt/recognize")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data") == true)
            return (200, Data("data: {\"type\":\"transcript.delta\",\"delta\":\"Hello\"}\n\ndata: {\"type\":\"transcript.completed\",\"result\":{\"text\":\"Hello world\"}}\n\n".utf8))
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubDeviceURLProtocol.self]
        let service = TranscriptionService(apiClient: APIClient(session: URLSession(configuration: config), configuration: APIClientConfiguration(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: "")))
        var updates: [String] = []
        try await service.transcribe(file: file, options: TranscriptionOptions(model: "openai/test"), stream: true) { updates.append($0.text) }
        XCTAssertEqual(updates, ["Hello", "Hello world"])
        StubDeviceURLProtocol.handler = { _ in (200, Data("data: {\"type\":\"transcript.delta\",\"delta\":\"Partial\"}\n\n".utf8)) }
        do {
            try await service.transcribe(file: file, options: TranscriptionOptions(model: "openai/test"), stream: true) { _ in /* This fixture does not observe the callback. */ }
            XCTFail("An incomplete stream must not be reported as completed")
        } catch { XCTAssertTrue(error.localizedDescription.contains("before the transcript was complete")) }
    }
}

private final class PendingSpeechProtocol: URLProtocol, @unchecked Sendable {
    static var started: XCTestExpectation?
    static var stopped: XCTestExpectation?
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "audio/wav"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("RIFF".utf8))
        Self.started?.fulfill()
    }
    override func stopLoading() { Self.stopped?.fulfill() }
}

final class SpeechSynthesisHTTPTests: ConfiguredServerTestCase {
    private var oldToken: String?

    override func setUp() {
        super.setUp()
        oldToken = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN")
        KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: "isolated-test-token")
    }

    override func tearDown() {
        if let oldToken { KeychainHelper.storeInKeychain(key: "BEARER_TOKEN", value: oldToken) }
        else { KeychainHelper.deleteFromKeychain(key: "BEARER_TOKEN") }
        super.tearDown()
    }

    func testCancelStopsAnUnfinishedSpeechResponse() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingSpeechProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            PendingSpeechProtocol.started = nil
            PendingSpeechProtocol.stopped = nil
        }
        let began = expectation(description: "Response started")
        let stopped = expectation(description: "Underlying transfer stopped")
        let finished = expectation(description: "Caller returned without audio")
        PendingSpeechProtocol.started = began
        PendingSpeechProtocol.stopped = stopped
        let base = "https://example.invalid/api"
        let api = APIClient(session: session, configuration: .init(baseURL: base, apiVersion: "v1", apiKey: ""))
        let service = SpeechService(baseURL: base, apiVersion: "v1", bearerToken: "isolated-test-token", apiClient: api)
        let task = Task {
            defer { finished.fulfill() }
            do {
                _ = try await service.fetchSpeechResult(from: "Test", voiceName: "test", platform: "google", model: "")
                XCTFail("Cancelled speech returned audio")
            } catch {
                XCTAssertTrue(Task.isCancelled)
            }
        }
        await fulfillment(of: [began], timeout: 5)
        task.cancel()
        await fulfillment(of: [stopped, finished], timeout: 5)
    }

    func testAuthenticatedSpeechPreservesPlayableWAVAndMP3AtTheConfiguredMount() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubDeviceURLProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            StubDeviceURLProtocol.handler = nil
            session.invalidateAndCancel()
        }

        let origin = try XCTUnwrap(URL(string: "https://example.invalid"))
        let waveHeader = try XCTUnwrap(Data(base64Encoded: "UklGRuQSAABXQVZFZm10IBAAAAABAAEAwF0AAIC7AAACABAAZGF0YcASAAA="))
        let wav = waveHeader + Data(repeating: 0, count: 4800)
        // Five silent MPEG-1 Layer III frames at 128 kbps, mono, 44.1 kHz.
        let frame = Data([0xff, 0xfb, 0x90, 0xc4]) + Data(repeating: 0, count: 413)
        let mp3 = (0..<5).reduce(into: Data()) { output, _ in output.append(frame) }

        for (version, model, audio, ext) in [("", "", wav, "wav"), ("v1", "openai/tts-1", mp3, "mp3")] {
            let base = version.isEmpty ? origin : origin.appending(path: "api")
            let api = APIClient(session: session, configuration: .init(baseURL: base.absoluteString, apiVersion: version, apiKey: ""))
            let root = try XCTUnwrap(URL(string: api.apiRoot))
            if ServerProfile.isSelectable { try ServerProfile(issuer: origin, frontend: origin, api: root).save() }
            let service = SpeechService(baseURL: base.absoluteString, apiVersion: version, bearerToken: "isolated-test-token", apiClient: api)
            let provider = ext == "wav" ? "google" : "openai"
            StubDeviceURLProtocol.handler = { request in
                XCTAssertEqual(request.url, root.appending(path: "speech/tts/synthesize"))
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer isolated-test-token")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: String])
                XCTAssertEqual(body["model"], model.isEmpty ? nil : model)
                XCTAssertEqual(body["platform"], provider)
                return (200, audio)
            }
            let result = try await service.fetchSpeechResult(from: "Test", voiceName: "test", platform: provider, model: model)
            XCTAssertEqual(result.fileExtension, ext)
            XCTAssertEqual(result.data, audio)
            let player = try AVAudioPlayer(data: result.data)
            XCTAssertGreaterThan(player.duration, 0)
            StubDeviceURLProtocol.handler = { _ in (200, Data("No audio returned".utf8)) }
            do {
                _ = try await service.fetchSpeechResult(from: "Test", voiceName: "test", platform: provider, model: model)
                XCTFail("A successful HTTP response with no audio must not become a clip")
            } catch SpeechAudioError.invalidAudio { /* This test expects the operation to fail. */ }
        }
    }
}

final class SpeechAudioAndEventTests: XCTestCase {
    func testSSEPreservesUTF8AndCRLFBoundaries() throws {
        var parser = TranscriptionEventParser()
        let payload = "{\"type\":\"transcript.delta\",\"delta\":\"Bonjour 世界\"}"
        let stream = ": heartbeat\r\n\r\ndata: \(payload)\r\n\r\n"
        var events: [Data] = []
        for byte in stream.utf8 { if let event = try parser.append(byte) { events.append(event) } }
        XCTAssertEqual(events, [Data(payload.utf8)])
    }
    @MainActor
    func testReplayConvertsStereoToPacedMonoPCM24k() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 9600)!
        buffer.frameLength = 9600
        for channel in 0..<2 {
            for frame in 0..<9600 { buffer.floatChannelData![channel][frame] = Float(sin(Double(frame) * 2 * .pi * 440 / 48000) * 0.3) }
        }
        do { let file = try AVAudioFile(forWriting: url, settings: source.settings); try file.write(from: buffer) }
        var chunks: [Data] = []
        let start = ContinuousClock.now
        try await TranscriptionAudioInput.replay(url) { chunks.append($0) }
        let count = chunks.reduce(0) { $0 + $1.count }
        XCTAssertEqual(Double(count), 9600, accuracy: 80)
        XCTAssertTrue(chunks.allSatisfy { !$0.isEmpty && $0.count <= 4800 && $0.count % 2 == 0 })
        XCTAssertTrue(chunks.joined().contains { $0 != 0 })
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .milliseconds(180))
    }
}

final class SpeechClipPersistenceTests: XCTestCase {
    func testLegacyClipPathResolvesInCurrentSandbox() {
        let current = URL(fileURLWithPath: "/new-container/Library/Application Support", isDirectory: true)
        let resolved = SpeechClipHistoryItem.resolveFileURL("/old-container/Library/Application Support/GaiaAI/SpeechClips/clip.mp3", applicationSupport: current)
        XCTAssertEqual(resolved.path, "/new-container/Library/Application Support/Gaia/SpeechClips/clip.mp3")
    }
    func testLegacyClipRemainsAccessibleAndNewLocationTakesPrecedence() throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: support) }
        let legacy = support.appendingPathComponent("GaiaAI/SpeechClips/clip.mp3")
        let current = support.appendingPathComponent("Gaia/SpeechClips/clip.mp3")
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: legacy)
        XCTAssertEqual(SpeechClipHistoryItem.resolveFileURL("clip.mp3", applicationSupport: support), legacy)
        try FileManager.default.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([2]).write(to: current)
        XCTAssertEqual(SpeechClipHistoryItem.resolveFileURL(legacy.path, applicationSupport: support), current)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path))
    }

    func testRelativeClipReferenceResolvesInCurrentSandbox() {
        let current = URL(fileURLWithPath: "/new-container/Library/Application Support", isDirectory: true)
        XCTAssertEqual(SpeechClipHistoryItem.resolveFileURL("clip.mp3", applicationSupport: current).lastPathComponent, "clip.mp3")
    }
}

@MainActor
final class SpeechFinalizationTests: ConfiguredServerTestCase {
    private func makeModel(_ transport: FinalizationTransport) -> TranscriptionViewModel {
        let service = TranscriptionService(apiClient: APIClient(configuration: APIClientConfiguration(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: "")))
        return TranscriptionViewModel(service: service, makeConnection: { transport.connection },
                                      microphone: { transport.microphoneStarted = true; return transport.audio.stream },
                                      stopMicrophone: { if transport.microphoneStarted { transport.audio.continuation.finish() } })
    }
    private func start(_ model: TranscriptionViewModel, _ transport: FinalizationTransport) async throws {
        let choice = try JSONDecoder().decode(TranscriptionModel.self, from: Data(#"{"id":"openai/test","displayName":"Test","modes":["live"],"settings":[],"formats":[]}"#.utf8))
        model.startLive(options: TranscriptionOptions(model: choice.id), replay: false, model: choice)
        transport.emit(#"{"type":"transcription.configured","sequence":1,"sessionId":"test"}"#)
        try await waitUntil { model.status == "Listening" }
    }
    private func waitUntil(file: StaticString = #filePath, line: UInt = #line, _ predicate: () -> Bool) async throws {
        for _ in 0..<1000 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("Timed out waiting for lifecycle transition", file: file, line: line)
        throw CancellationError()
    }
    func testStopDrainsAudioBeforeSendingExactlyOneStop() async throws {
        let transport = FinalizationTransport(); transport.pauseAudio = true
        let model = makeModel(transport)
        defer { model.leave() }
        try await start(model, transport)
        transport.audio.continuation.yield(Data(repeating: 1, count: 9600))
        try await waitUntil { transport.suspendedSend != nil }
        model.finishLive(); model.finishLive(); model.commit()
        XCTAssertEqual(model.status, "Finalizing")
        XCTAssertFalse(transport.sent.contains("stop"))
        transport.releaseSend()
        try await waitUntil { transport.sent.contains("stop") }
        XCTAssertEqual(transport.sent, ["configure", "audio", "audio", "stop"])
        XCTAssertFalse(transport.audioSendWasCancelled)
        transport.emit(#"{"type":"transcription.final","sequence":2,"sessionId":"test","itemId":"a","text":"Final words"}"#)
        transport.emit(#"{"type":"transcription.stopped","sequence":3,"sessionId":"test","complete":true}"#)
        try await waitUntil { model.status == "Completed" }
        XCTAssertEqual(model.finalText, "Final words")
        XCTAssertNil(model.error)
    }
    func testSmallMicrophoneBuffersAreBatchedAndFinalTailIsFlushed() async throws {
        let transport = FinalizationTransport()
        let model = makeModel(transport)
        defer { model.leave() }
        try await start(model, transport)
        let pieces = [Data(repeating: 1, count: 700), Data(repeating: 2, count: 3100), Data(repeating: 3, count: 2200)]
        for piece in pieces { transport.audio.continuation.yield(piece) }
        model.finishLive()
        try await waitUntil { transport.sent.contains("stop") }
        XCTAssertEqual(transport.audioFrames.map(\.count), [4800, 1200])
        XCTAssertEqual(transport.audioFrames.reduce(into: Data()) { $0.append($1) }, pieces.reduce(into: Data()) { $0.append($1) })
        XCTAssertEqual(transport.sent.last, "stop")
    }
    func testLateStopSendErrorCannotOverwriteServerCompletion() async throws {
        let transport = FinalizationTransport(); transport.pauseStop = true
        let model = makeModel(transport)
        defer { model.leave(); transport.releaseSend() }
        try await start(model, transport)
        model.finishLive()
        try await waitUntil { transport.suspendedSend != nil }
        transport.emit(#"{"type":"transcription.stopped","sequence":2,"sessionId":"test","complete":true}"#)
        try await waitUntil { model.status == "Completed" }
        transport.releaseSend()
        try await waitUntil { transport.stopSendReturned }
        // Allow the resumed sender's catch to run.
        await Task.yield()
        XCTAssertEqual(model.status, "Completed")
        XCTAssertNil(model.error)
    }
    func testDisconnectBeforeAcknowledgementStaysInterruptedAndPreservesText() async throws {
        let transport = FinalizationTransport()
        let model = makeModel(transport)
        defer { model.leave() }
        try await start(model, transport)
        transport.emit(#"{"type":"transcription.final","sequence":2,"sessionId":"test","itemId":"a","text":"Keep these words"}"#)
        try await waitUntil { model.finalText == "Keep these words" }
        model.finishLive()
        try await waitUntil { transport.sent.contains("stop") }
        transport.disconnect()
        try await waitUntil { model.status == "Interrupted" }
        XCTAssertNotNil(model.error)
        XCTAssertEqual(model.finalText, "Keep these words")
    }
}

@MainActor
private final class FinalizationTransport {
    let audio = AsyncThrowingStream<Data, Error>.makeStream()
    var microphoneStarted = false
    var pauseAudio = false
    var pauseStop = false
    var sent: [String] = []
    var audioFrames: [Data] = []
    var audioSendWasCancelled = false
    var stopSendReturned = false
    var suspendedSend: CheckedContinuation<Void, Never>?
    private var receiver: CheckedContinuation<URLSessionWebSocketTask.Message, Error>?
    private var messages: [URLSessionWebSocketTask.Message] = []
    var connection: TranscriptionLiveConnection {
        TranscriptionLiveConnection(send: { [self] message in
            switch message {
            case .data(let data):
                audioFrames.append(data)
                sent.append("audio")
                if pauseAudio { pauseAudio = false; await withCheckedContinuation { suspendedSend = $0 } }
                audioSendWasCancelled = audioSendWasCancelled || Task.isCancelled
            case .string(let text):
                if text.contains("transcription.stop") {
                    sent.append("stop")
                    if pauseStop {
                        await withCheckedContinuation { suspendedSend = $0 }
                        stopSendReturned = true
                        throw NSError(domain: NSPOSIXErrorDomain, code: 57)
                    }
                } else { sent.append(text.contains("transcription.commit") ? "commit" : "configure") }
            @unknown default: break
            }
        }, receive: { [self] in
            if !messages.isEmpty { return messages.removeFirst() }
            return try await withCheckedThrowingContinuation { receiver = $0 }
        }, close: { [self] in disconnect() })
    }
    func emit(_ json: String) {
        if let receiver { self.receiver = nil; receiver.resume(returning: .string(json)) }
        else { messages.append(.string(json)) }
    }
    func releaseSend() { let pending = suspendedSend; suspendedSend = nil; pending?.resume() }
    func disconnect() {
        let pending = receiver; receiver = nil
        pending?.resume(throwing: NSError(domain: NSPOSIXErrorDomain, code: 57))
    }
}

#if canImport(UIKit)
@MainActor
final class NativeImageReadSchedulingTests: XCTestCase {
    func testGalleryQueuesBeyondEightReadsWithoutFalseUnavailableErrors() async throws {
        let loader = SuspendedNativeImageLoader()
        let service = makeService(loader)
        let reads = (0..<12).map { id in Task { try await service.originalImage(id: "image-\(id)") } }
        await waitForStarts(8, loader: loader)
        let initial = await loader.startedCount
        XCTAssertEqual(initial, 8)
        await loader.releaseOne()
        await waitForStarts(9, loader: loader)
        await loader.releaseAll()
        for read in reads { _ = try await read.value }
        let total = await loader.startedCount
        let peak = await loader.peak
        XCTAssertEqual(total, 12)
        XCTAssertLessThanOrEqual(peak, 8)
    }

    func testCancellingOneSharedImageWaiterPreservesTheOther() async throws {
        let loader = SuspendedNativeImageLoader()
        let service = makeService(loader)
        let first = Task { try await service.originalImage(id: "shared") }
        let second = Task { try await service.originalImage(id: "shared") }
        await waitForStarts(1, loader: loader)
        for _ in 0..<10 { await Task.yield() }
        first.cancel()
        do { _ = try await first.value; XCTFail("Cancelled waiter must not receive an image") }
        catch { XCTAssertTrue(error is CancellationError) }
        await loader.releaseAll()
        _ = try await second.value
        let total = await loader.startedCount
        XCTAssertEqual(total, 1)
    }

    func testCancellingGalleryDrainsQueuedAndActiveWaiters() async throws {
        let loader = SuspendedNativeImageLoader()
        let service = makeService(loader)
        let reads = (0..<12).map { id in Task { try await service.originalImage(id: "image-\(id)") } }
        await waitForStarts(8, loader: loader)
        for _ in 0..<10 { await Task.yield() }
        service.cancelImageReads()
        for read in reads {
            do { _ = try await read.value; XCTFail("Cancelled gallery must not return an image") }
            catch { XCTAssertTrue(error is CancellationError) }
        }
        let total = await loader.startedCount
        XCTAssertEqual(total, 8, "Queued reads must not start after gallery cancellation")
        await loader.releaseAll()
        _ = try await service.originalImage(id: "fresh")
        let restarted = await loader.startedCount
        XCTAssertEqual(restarted, 9, "A later gallery can load normally")
    }

    private func makeService(_ loader: SuspendedNativeImageLoader) -> MediaLibraryService {
        MediaLibraryService(apiClient: APIClient(configuration: APIClientConfiguration(
            baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: "")),
            imageLoader: { id in try await loader.load(id) })
    }

    private func waitForStarts(_ count: Int, loader: SuspendedNativeImageLoader) async {
        for _ in 0..<200 {
            if await loader.startedCount >= count { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Image reads did not reach the expected scheduling checkpoint")
    }
}

private actor SuspendedNativeImageLoader {
    private var pending: [String: CheckedContinuation<OriginalNativeImage, Error>] = [:]
    private var released = false
    private(set) var startedCount = 0
    private(set) var peak = 0
    private let image = OriginalNativeImage(data: Data([1]), mimeType: "image/png", fileName: "fixture.png")

    func load(_ id: String) async throws -> OriginalNativeImage {
        startedCount += 1
        if released { return image }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                peak = max(peak, pending.count)
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    func releaseOne() {
        guard let id = pending.keys.sorted().first else { return }
        pending.removeValue(forKey: id)?.resume(returning: image)
    }

    func releaseAll() {
        released = true
        let waiters = pending.values
        pending.removeAll()
        for waiter in waiters { waiter.resume(returning: image) }
    }

    private func cancel(_ id: String) {
        pending.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}
#endif

#if canImport(UIKit)
final class ChatHistoryWindowTests: XCTestCase {
    func testSourceMessageCanOpenBeforeTheVisibleBatchWithoutFollowingTheBottom() {
        let ids = (1...75).map { String($0) }
        var window = ChatHistoryWindow(batchSize: 20)
        window.synchronize(with: ids)
        XCTAssertEqual(window.startIndex(in: ids), 55)
        XCTAssertTrue(window.reveal("2", in: ids))
        XCTAssertEqual(window.startIndex(in: ids), 1)
        XCTAssertFalse(window.reveal("deleted", in: ids))
        XCTAssertEqual(window.startIndex(in: ids), 1)

        var state = ChatScrollControllerState()
        _ = state.completeInitialConversationScroll(focusingSource: true)
        XCTAssertTrue(state.hasPerformedInitialConversationScroll)
        XCTAssertFalse(state.shouldAutoFollowStreaming)
        XCTAssertTrue(state.shouldShowScrollToBottomButton)
    }

    func testInitialWindowAndEarlierBatchesReachEntireHistory() {
        let ids = (0..<95).map(String.init)
        var window = ChatHistoryWindow()
        window.synchronize(with: ids)
        XCTAssertEqual(window.startIndex(in: ids), 55)
        window.revealEarlier(in: ids)
        XCTAssertEqual(window.startIndex(in: ids), 15)
        window.revealEarlier(in: ids)
        XCTAssertEqual(window.startIndex(in: ids), 0)
        window.revealEarlier(in: ids)
        XCTAssertEqual(window.startIndex(in: ids), 0)
    }

    func testIncomingMessagesAndHistoryPrependPreserveVisibleIdentity() {
        var ids = (10..<100).map(String.init)
        var window = ChatHistoryWindow()
        window.synchronize(with: ids)
        window.revealEarlier(in: ids)
        let anchor = window.firstVisibleID
        ids = (0..<110).map(String.init)
        window.synchronize(with: ids)
        XCTAssertEqual(window.firstVisibleID, anchor)
        XCTAssertEqual(ids[window.startIndex(in: ids)], "20")
    }

    func testEmptyHydrationMissingAnchorAndNewConversation() {
        var window = ChatHistoryWindow()
        window.synchronize(with: [])
        XCTAssertNil(window.firstVisibleID)
        let ids = (0..<60).map(String.init)
        window.synchronize(with: ids)
        XCTAssertEqual(window.firstVisibleID, "20")
        window.synchronize(with: ["replacement"])
        XCTAssertEqual(window.firstVisibleID, "replacement")
        window = ChatHistoryWindow()
        window.synchronize(with: ids)
        XCTAssertEqual(window.startIndex(in: ids), 20)
    }
}
#endif


final class NetworkErrorPresentationTests: ConfiguredServerTestCase {
    override func tearDown() {
        StubDeviceURLProtocol.handler = nil
        super.tearDown()
    }

    func testUnauthorizedResponseHasRecoveryCopyAndPreservesErrorCode() async throws {
        StubDeviceURLProtocol.handler = { _ in
            (401, Data(#"{"error":"Unauthorized: Invalid token","code":"invalid_token"}"#.utf8))
        }
        let error = try await requestError()
        guard case .apiError(let status, let message, let code) = error else { return XCTFail() }
        XCTAssertEqual(status, 401)
        XCTAssertEqual(message, "Unauthorized: Invalid token")
        XCTAssertEqual(code, "invalid_token")
        XCTAssertEqual(error.localizedDescription,
                       "Your session couldn’t be verified. Please sign in again.")
    }

    func testGatewayHTMLIsReplacedAtTheAPIClientBoundary() async throws {
        StubDeviceURLProtocol.handler = { _ in
            (502, Data("<html><head><title>502 Bad Gateway</title></head><body>nginx/1.27.3</body></html>".utf8))
        }
        let error = try await requestError()
        guard case .httpError(let status, let message) = error else {
            return XCTFail("Unstructured gateway failures should remain HTTP errors")
        }
        XCTAssertEqual(status, 502)
        XCTAssertNil(message)
        XCTAssertEqual(error.localizedDescription, "GAIA is temporarily unavailable. Please try again shortly.")
    }

    func testStructuredAPIErrorKeepsItsMessageAndCode() async throws {
        StubDeviceURLProtocol.handler = { _ in
            (409, Data(#"{"error":"The task has already finished.","code":"run_not_active"}"#.utf8))
        }
        let error = try await requestError()
        guard case .apiError(let status, let message, let code) = error else {
            return XCTFail("Keep structured API errors for callers that handle their codes")
        }
        XCTAssertEqual(status, 409)
        XCTAssertEqual(message, "The task has already finished.")
        XCTAssertEqual(code, "run_not_active")
        XCTAssertEqual(error.localizedDescription, message)
    }

    func testHTMLInsideJSONIsHiddenWithoutLosingTheCode() async throws {
        StubDeviceURLProtocol.handler = { _ in
            (503, Data(#"{"message":"<!DOCTYPE HTML><HTML><BODY>Unavailable</BODY></HTML>","code":"upstream_unavailable"}"#.utf8))
        }
        let error = try await requestError()
        guard case .apiError(let status, let message, let code) = error else { return XCTFail() }
        XCTAssertEqual(status, 503)
        XCTAssertNil(message)
        XCTAssertEqual(code, "upstream_unavailable")
        XCTAssertEqual(error.localizedDescription, "GAIA is temporarily unavailable. Please try again shortly.")
    }

    func testEmptyGatewayResponsesHaveUsefulFallbacks() async throws {
        for status in [502, 503, 504] {
            StubDeviceURLProtocol.handler = { _ in (status, Data()) }
            let error = try await requestError()
            let expected = status == 504
                ? "GAIA took too long to respond. Please try again."
                : "GAIA is temporarily unavailable. Please try again shortly."
            XCTAssertEqual(error.localizedDescription, expected)
        }
    }

    func testPlainTextAndStructuredServiceMessagesRemainUseful() async throws {
        for body in ["Please retry after maintenance.", #"{"message":"Please retry after maintenance."}"#] {
            StubDeviceURLProtocol.handler = { _ in (503, Data(body.utf8)) }
            let error = try await requestError()
            XCTAssertEqual(error.localizedDescription, "Please retry after maintenance.")
        }
    }

    func testDirectErrorsAlsoRejectHTMLButPreserveOrdinaryText() {
        for body in ["  <html>Bad Gateway</html>", "<!-- proxy -->\n<!doctype html><title>Unavailable</title>", "<h1>Bad Gateway</h1>"] {
            XCTAssertEqual(NetworkError.httpError(statusCode: 502, message: body).localizedDescription,
                           "GAIA is temporarily unavailable. Please try again shortly.")
        }
        XCTAssertEqual(NetworkError.apiError(statusCode: 400, message: "Use a value < 10.", code: "invalid_value").localizedDescription,
                       "Use a value < 10.")
        XCTAssertEqual(NetworkError.httpError(statusCode: 503, message: "  \n").localizedDescription,
                       "GAIA is temporarily unavailable. Please try again shortly.")
    }

    private func requestError() async throws -> NetworkError {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubDeviceURLProtocol.self]
        let client = APIClient(session: URLSession(configuration: config), configuration: .init(
            baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: ""))
        do {
            _ = try await client.request("/outage-test", requiresAuth: false)
            XCTFail("The unsuccessful HTTP response must throw")
            return .invalidResponse
        } catch let error as NetworkError {
            return error
        }
    }
}

final class ComputerAvailabilityTests: ConfiguredServerTestCase {
    private func record(_ status: String, flag: String? = nil, reason: String? = nil, hosted: Bool = false) -> [String: Any] {
        var row: [String: Any] = [
            "id": "qa-computer", "userId": "fixture-account", "name": "QA Computer", "status": status,
            "placement": ["profileId": "qa", "provider": "fixture"],
            "createdAt": "2026-11-29T10:00:00Z", "updatedAt": "2026-11-30T10:00:00Z"
        ]
        row["executionAvailability"] = flag
        row["executionUnavailableReason"] = reason
        if hosted { row["hosted"] = ["provider": "azure-vm", "location": "QA"] }
        return row
    }

    func testLifecyclePrecedenceAndHostedWake() throws {
        let fence = "recovery_required"
        for (row, status, selectable) in [
            (record("ready", flag: fence, reason: "revoked"), "Machine access revoked", false),
            (record("stopped", reason: "revoked", hosted: true), "Machine access revoked", false),
            (record("ready", reason: "offline"), "Computer offline", false),
            (record(fence, reason: "offline"), "Recovery required", false),
            (record("ready", flag: fence), "Recovery required", false),
            (record("ready", flag: fence, reason: "future_reason"), "Recovery required", false),
            (record("ready", reason: "future_reason"), "Ready", true),
            (record("stopped", flag: fence, reason: "offline", hosted: true), "Stopped", true)
        ] {
            let computer = try JSONDecoder().decode(ExecutionComputer.self, from: JSONSerialization.data(withJSONObject: row))
            XCTAssertEqual(computer.displayStatus, status)
            XCTAssertEqual(computer.selectable, selectable)
            XCTAssertEqual(computer.executionUnavailableReason, row["executionUnavailableReason"] as? String)
        }
    }

    @MainActor func testComposerRespectsInventoryForBothExplicitAndDefaultSelection() throws {
        let chat = ChatViewModel(services: try ServiceHelper.setupServices(), id: nil)
        let id = "qa-computer"
        for choice in [id, nil] {
            func refresh(_ row: [String: Any]?) throws {
                let data = try JSONSerialization.data(withJSONObject: [
                    "defaultComputerId": id, "computers": row.map { [$0] } ?? []
                ])
                chat.updateComputerSelection(choice, inventory: try JSONDecoder().decode(ComputerInventory.self, from: data))
            }
            try refresh(record("ready"))
            XCTAssertNil(chat.computerSelectionIssue)
            for (row, title) in [(nil, "Unavailable"), (record("stopped"), "Stopped"), (record("draining"), "Draining")] {
                try refresh(row)
                XCTAssertEqual(chat.computerName, "QA Computer")
                XCTAssertEqual(chat.computerSelectionIssue?.title, title)
                chat.sendMessage(draftText: "test", instructions: nil, settings: SettingsManager())
                XCTAssertTrue(chat.messages.isEmpty)
                XCTAssertFalse(chat.isStartingRun)
            }
            for row in [record("stopped", hosted: true), record("starting", hosted: true), record("ready")] {
                try refresh(row)
                XCTAssertNil(chat.computerSelectionIssue)
            }
        }
        let empty = try JSONDecoder().decode(ComputerInventory.self, from: Data(#"{"computers":[]}"#.utf8))
        chat.updateComputerSelection("different-computer", inventory: empty)
        XCTAssertEqual(chat.computerName, "Selected Computer")
        chat.updateComputerSelection(nil, inventory: empty)
        XCTAssertNil(chat.computerName)
        XCTAssertNil(chat.computerSelectionIssue)
    }

    @MainActor func testHealthyListAndDetailClearWarningsWithoutChangingChatSelection() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubDeviceURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubDeviceURLProtocol.handler = nil }
        let service = ComputersService(api: APIClient(session: session, configuration: .init(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: "")))
        let chat = ChatViewModel(services: try ServiceHelper.setupServices(), id: nil)
        chat.needsComputerPreferenceSave = true
        chat.computerId = "qa-computer"
        for unavailable in [true, false] {
            let row = unavailable ? record("ready", flag: "recovery_required", reason: "offline") : record("ready")
            StubDeviceURLProtocol.handler = { request in
                XCTAssertEqual(request.httpMethod, "GET")
                switch request.url?.path {
                case "/api/v1/computers": return (200, try JSONSerialization.data(withJSONObject: ["computers": [row]]))
                case "/api/v1/computers/qa-computer": return (200, try JSONSerialization.data(withJSONObject: row))
                default: throw NetworkError.invalidResponse
                }
            }
            let inventory = try await service.inventory()
            let card = try XCTUnwrap(inventory.computers.first)
            let details = try await service.inspect(card)
            chat.applyComputerInventory(inventory)
            XCTAssertEqual(chat.computerId, card.id)
            for observed in [card, details, try XCTUnwrap(chat.selectedComputer)] {
                XCTAssertEqual(observed.displayStatus, unavailable ? "Computer offline" : "Ready")
                XCTAssertEqual(observed.executionIssue?.guidance, unavailable ? "Check that the VM and its GAIA agent are running, then refresh." : nil)
                XCTAssertEqual(observed.selectable, !unavailable)
            }
        }
    }
}

final class ComputerLifecycleRetryTests: ConfiguredServerTestCase {
    private var session: URLSession!
    private var api: APIClient!
    private var computer: ExecutionComputer!
    private let computerID = UUID().uuidString

    private func computerData(status: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "id": computerID, "userId": "fixture-account", "name": "Test Computer",
            "status": status, "placement": ["profileId": "fixture", "provider": "fixture"]
        ])
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDeviceURLProtocol.self]
        session = URLSession(configuration: configuration)
        api = APIClient(session: session, configuration: .init(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: ""))
        computer = try JSONDecoder().decode(ExecutionComputer.self, from: computerData(status: "stopped"))
    }

    override func tearDownWithError() throws {
        session?.invalidateAndCancel()
        StubDeviceURLProtocol.handler = nil
        try super.tearDownWithError()
    }

    private func respond(to action: String, with response: @escaping (String) throws -> (Int, Data)) {
        let path = "/api/v1/computers/\(computer.id)/operations"
        StubDeviceURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, path)
            let operation = try JSONDecoder().decode(ComputersService.Operation.self, from: requestBody(request))
            XCTAssertEqual(operation.action, action)
            XCTAssertNotNil(UUID(uuidString: operation.operationId))
            return try response(operation.operationId)
        }
    }

    @MainActor func testStopRejectedForActiveWorkDoesNotBlockOtherActions() async throws {
        let ready = try JSONDecoder().decode(ExecutionComputer.self, from: computerData(status: "ready"))
        let service = ComputersService(api: api)
        respond(to: "stop") { _ in (409, Data(#"{"code":"computer_has_workspaces"}"#.utf8)) }
        do {
            try await service.operate("stop", on: ready)
            XCTFail("Expected the server to refuse the stop")
        } catch NetworkError.apiError(409, _, "computer_has_workspaces") { /* The server must reject the conflicting change. */ }
        XCTAssertNil(try ComputersService(api: api).pending(ready))
    }

    func testOnlyDocumentedLifecycleRejectionsClearPendingRequests() {
        for code in ["computer_conflict", "computer_has_workspaces", "computer_operation_conflict",
                     "workspace_profile_invalid", "workspace_profile_unavailable", "workspace_profile_disabled", "workspace_profile_changed"] {
            XCTAssertTrue(NetworkError.apiError(statusCode: 409, message: nil, code: code).definitivelyRejectedComputerOperation, code)
        }
        XCTAssertTrue(NetworkError.apiError(statusCode: 400, message: nil, code: "computer_invalid_request").definitivelyRejectedComputerOperation)
        XCTAssertFalse(NetworkError.apiError(statusCode: 409, message: nil, code: "unknown").definitivelyRejectedComputerOperation)
        XCTAssertFalse(NetworkError.apiError(statusCode: 503, message: nil, code: "computer_unavailable").definitivelyRejectedComputerOperation)
    }

    @MainActor func testRejectedCancelStartReleasesControlsAfterReopen() async throws {
        let service = ComputersService(api: api)
        respond(to: "stop") { _ in (409, Data(#"{"code":"computer_conflict"}"#.utf8)) }
        do {
            try await service.operate("stop", on: computer)
            XCTFail("Expected the competing provisioning operation to reject cancel")
        } catch NetworkError.apiError(409, _, "computer_conflict") { /* The server must reject the conflicting change. */ }
        XCTAssertNil(try ComputersService(api: api).pending(computer))
    }

    @MainActor func testUnconfirmedDeleteKeepsAmbiguous404ButClearsOwnerScopedNotFound() async throws {
        let service = ComputersService(api: api)
        respond(to: "delete") { _ in (404, Data()) }
        do {
            try await service.operate("delete", on: computer)
            XCTFail("Expected an unconfirmed delete")
        } catch NetworkError.httpError(404, _) { /* A missing resource is expected here. */ }
        let saved = try XCTUnwrap(service.pending(computer))
        let record = ComputersService.DeletedRecord(id: computer.id, owner: computer.userId, operation: saved)
        respond(to: "delete") { id in
            XCTAssertEqual(id, saved.operationId)
            return (404, Data(#"{"code":"computer_not_found"}"#.utf8))
        }
        do {
            try await ComputersService(api: api).retryDeletion(record)
            XCTFail("Expected the server to report the missing Computer")
        } catch NetworkError.apiError(404, _, "computer_not_found") { /* A missing resource is expected here. */ }
        XCTAssertNil(try service.pending(computer))
    }

    @MainActor func testRejectedStartRetryAllowsStopWithFreshID() async throws {
        let service = ComputersService(api: api)
        respond(to: "start") { _ in (503, Data()) }
        do {
            try await service.operate("start", on: computer)
            XCTFail("Expected the service outage")
        } catch NetworkError.httpError(503, _) { /* This test expects the operation to fail. */ }
        let startID = try XCTUnwrap(service.pending(computer)?.operationId)

        respond(to: "start") { id in
            XCTAssertEqual(id, startID)
            return (409, Data(#"{"code":"computer_operation_conflict"}"#.utf8))
        }
        do {
            try await service.operate("start", on: computer)
            XCTFail("Expected the server's rejection")
        } catch let error as NetworkError {
            XCTAssertTrue(error.definitivelyRejectedComputerOperation)
        }
        XCTAssertNil(try service.pending(computer))

        let latest = try computerData(status: "recovery_required")
        StubDeviceURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.lastPathComponent, self.computerID)
            return (200, latest)
        }
        let refreshed = try await service.inspect(computer)
        XCTAssertTrue(refreshed.actions.contains("stop"))
        let stopped = try computerData(status: "stopped")
        respond(to: "stop") { id in
            XCTAssertNotEqual(id, startID)
            return (200, stopped)
        }
        try await service.operate("stop", on: refreshed)
        XCTAssertNil(try service.pending(computer))
    }

    @MainActor func testTimedOutStartRetriesWithOriginalIDAfterReopening() async throws {
        let service = ComputersService(api: api)
        var timedOutID: String?
        respond(to: "start") { id in
            timedOutID = id
            throw URLError(.timedOut)
        }
        do {
            try await service.operate("start", on: computer)
            XCTFail("Expected the transport timeout")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }
        let originalID = try XCTUnwrap(timedOutID)
        let reopened = ComputersService(api: api)
        XCTAssertEqual(try reopened.pending(computer)?.operationId, originalID)
        let ready = try computerData(status: "ready")
        respond(to: "start") { id in
            XCTAssertEqual(id, originalID)
            return (200, ready)
        }
        try await reopened.operate("start", on: computer)
        XCTAssertNil(try reopened.pending(computer))
    }
}

final class DesktopControlConflictTests: ConfiguredServerTestCase {
    @MainActor func testInterruptedControlPollClosesInputAndRechecksOwnershipAutomatically() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDeviceURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); StubDeviceURLProtocol.handler = nil }
        let api = APIClient(session: session, configuration: .init(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: ""))
        let model = WorkspaceDesktopModel(ComputersService(api: api), "workspace", expectedParent: "run")
        defer { model.close() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 1280, height: 800), format: format).pngData { _ in /* An empty canvas is enough to exercise image dimensions. */ }.base64EncodedString()
        let reads = RequestCounter()
        StubDeviceURLProtocol.handler = { request in
            XCTAssertTrue(request.httpMethod == "GET" || ["performance", "screenshot"].contains(request.url?.lastPathComponent ?? ""))
            let body: String
            switch request.url?.lastPathComponent {
            case "workspace": body = #"{"id":"workspace","parentRunId":"run","status":"running","gui":true,"durable":true,"generation":1}"#
            case "performance":
                if reads.value == 1 { return (503, Data()) }
                body = #"{"supports60":false}"#
            case "screenshot": body = #"{"image":"\#(picture)","mimeType":"image/png"}"#
            case "control":
                reads.increment()
                if reads.value == 2 { throw URLError(.networkConnectionLost) }
                if reads.value == 3 { return (503, Data()) }
                if reads.value == 5 { return (403, Data(#"{"code":"workspace_gui_forbidden"}"#.utf8)) }
                let owner = reads.value == 1 ? "human" : "run"
                body = #"{"workspaceId":"workspace","parentRunId":"run","generation":1,"control":{"revision":4,"epoch":2,"controller":{"kind":"\#(owner)","currentView":false}}}"#
            default: throw NetworkError.invalidURL
            }
            return (200, Data(body.utf8))
        }
        let unverified = expectation(description: "Lost control check clears the view")
        let resumed = expectation(description: "The restored view has a new screenshot and owner")
        var sawFailure = false
        let errorObserver = model.$error.sink { error in
            if error != nil && !sawFailure {
                sawFailure = true
                XCTAssertFalse(model.verified)
                XCTAssertNil(model.image)
                XCTAssertNil(model.channel)
                XCTAssertNil(model.control)
                unverified.fulfill()
            }
        }
        let imageObserver = model.$image.sink { image in
            if sawFailure && image != nil { resumed.fulfill() }
        }
        model.open()
        await fulfillment(of: [unverified, resumed], timeout: 15, enforceOrder: true)
        XCTAssertTrue(model.verified)
        XCTAssertEqual(model.control?.controller.kind, "run")
        XCTAssertNil(model.channel)
        XCTAssertFalse(model.input("gui_click", [:]))
        let denied = expectation(description: "A subsequent permission denial closes the desktop")
        let deniedObserver = model.$error.compactMap { $0 }.sink { _ in denied.fulfill() }
        await fulfillment(of: [denied], timeout: 6)
        XCTAssertFalse(model.verified)
        XCTAssertNil(model.image)
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(reads.value, 5)
        withExtendedLifetime((errorObserver, imageObserver, deniedObserver)) { /* Keep the resource alive through this point. */ }
    }

    @MainActor func testRejectedAccessAndInvalidRepliesDoNotAutomaticallyReconnect() {
        for error in [NetworkError.httpError(statusCode: 401, message: nil),
                      .apiError(statusCode: 403, message: nil, code: "workspace_gui_forbidden"),
                      .apiError(statusCode: 409, message: nil, code: "workspace_gui_binding_stale"),
                      .invalidResponse] {
            XCTAssertFalse(WorkspaceDesktopModel.isTemporaryConnectionFailure(error))
        }
    }

    @MainActor func testBlockedPreviewReadsCurrentOwnerBeforeInputCanResume() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDeviceURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); StubDeviceURLProtocol.handler = nil }
        let api = APIClient(session: session, configuration: .init(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: ""))
        let model = WorkspaceDesktopModel(ComputersService(api: api), "workspace", expectedParent: "run")
        let binding = DesktopViewBinding(viewId: "view", generation: 1, parentRunId: "run")
        model.control = .init(revision: 4, epoch: 2, controller: .init(kind: "human", currentView: true), pendingInput: nil)
        model.image = UIImage()
        StubDeviceURLProtocol.handler = { request in
            switch (request.httpMethod, request.url?.lastPathComponent) {
            case ("POST", "screenshot"):
                return (409, Data(#"{"code":"workspace_gui_input_unresolved"}"#.utf8))
            case ("GET", "control"):
                let body = #"{"workspaceId":"workspace","parentRunId":"run","generation":1,"control":{"revision":5,"epoch":3,"controller":{"kind":"run","currentView":false}}}"#
                return (200, Data(body.utf8))
            default:
                throw NetworkError.invalidURL
            }
        }

        let captured = try await model.refreshPreview(binding)
        XCTAssertFalse(captured)
        XCTAssertEqual(model.control?.controller.kind, "run")
        XCTAssertEqual(model.control?.revision, 5)
        XCTAssertNil(model.control?.pendingInput)
        XCTAssertNil(model.image)
        XCTAssertNotNil(model.controlNotice)
    }

    @MainActor func testDelayedPollCannotRestoreHumanOwnershipAfterHandback() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDeviceURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); StubDeviceURLProtocol.handler = nil }
        let api = APIClient(session: session, configuration: .init(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: ""))
        let model = WorkspaceDesktopModel(ComputersService(api: api), "workspace", expectedParent: "run")
        let binding = DesktopViewBinding(viewId: "view", generation: 1, parentRunId: "run")
        model.control = .init(revision: 4, epoch: 2, controller: .init(kind: "human", currentView: true), pendingInput: nil)

        let started = expectation(description: "Control poll in flight")
        let handback = DispatchSemaphore(value: 0)
        StubDeviceURLProtocol.handler = { _ in
            started.fulfill()
            guard handback.wait(timeout: .now() + 5) == .success else { throw URLError(.timedOut) }
            let body = #"{"workspaceId":"workspace","parentRunId":"run","generation":1,"control":{"revision":4,"epoch":2,"controller":{"kind":"human","currentView":true}}}"#
            return (200, Data(body.utf8))
        }
        let poll = Task { try await model.inspect(binding, polling: true) }
        await fulfillment(of: [started], timeout: 5)
        model.control = .init(revision: 5, epoch: 3, controller: .init(kind: "run", currentView: false), pendingInput: nil)
        handback.signal()
        try await poll.value
        XCTAssertEqual(model.control?.revision, 5)
        XCTAssertEqual(model.control?.controller.kind, "run")
    }

    @MainActor func testTakeoverConflictRefreshesOwnerAndPreservesVerifiedPreview() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDeviceURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); StubDeviceURLProtocol.handler = nil }
        let api = APIClient(session: session, configuration: .init(baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: ""))
        let model = WorkspaceDesktopModel(ComputersService(api: api), "workspace", expectedParent: "run")
        defer { model.close() }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 1280, height: 800), format: format).pngData { _ in /* An empty canvas is enough to exercise image dimensions. */ }.base64EncodedString()
        let attempts = RequestCounter()
        StubDeviceURLProtocol.handler = { request in
            let body: String
            switch request.url?.lastPathComponent {
            case "workspace":
                body = #"{"id":"workspace","parentRunId":"run","status":"running","gui":true,"durable":true,"generation":1}"#
            case "performance": body = #"{"supports60":false}"#
            case "screenshot": body = #"{"image":"\#(picture)","mimeType":"image/png"}"#
            case "control" where request.httpMethod == "POST":
                attempts.increment()
                return (409, Data(#"{"code":"workspace_gui_control_conflict"}"#.utf8))
            case "control":
                let owner = attempts.value == 0 ? "run" : "human"
                body = #"{"workspaceId":"workspace","parentRunId":"run","generation":1,"control":{"revision":3,"epoch":2,"controller":{"kind":"\#(owner)","currentView":false}}}"#
            default: throw NetworkError.invalidURL
            }
            return (200, Data(body.utf8))
        }
        model.open()
        for _ in 0..<200 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        let preview = try XCTUnwrap(model.image)
        model.changeControl()
        for _ in 0..<200 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(attempts.value, 1)
        XCTAssertEqual(model.control?.controller.kind, "human")
        XCTAssertFalse(try XCTUnwrap(model.control).owned)
        XCTAssertTrue(model.verified)
        XCTAssertTrue(model.image === preview)
        XCTAssertNil(model.channel)
        XCTAssertNil(model.error)
        XCTAssertNotNil(model.controlNotice)
    }
}

final class ComputersContractTests: XCTestCase {
    func testCreateProfilesPreferAdvertisedListEvenWhenEmpty() throws {
        let pool = #"{"id":"legacy","resources":{"workspaceCpuMillis":1000,"workspaceMemoryBytes":100}}"#
        func choices(_ extra: String) throws -> [String] {
            let json = #"{"computers":[],"workspacePools":[\#(pool)]\#(extra)}"#
            return try JSONDecoder().decode(ComputerInventory.self, from: Data(json.utf8)).availableProfiles
        }
        XCTAssertEqual(try choices(""), ["legacy"])
        XCTAssertEqual(try choices(#","executionProfiles":["local"]"#), ["local"])
        XCTAssertEqual(try choices(#","executionProfiles":[]"#), [])
    }

    func testCancelStartOnlyForHostedComputerAtProvisionedCapacity() throws {
        func computer(_ status: String, limit: String, provider: String = "azure-vm") throws -> ExecutionComputer {
            let json = #"{"id":"qa","userId":"owner","name":"QA","status":"\#(status)","hostedCapacityLimit":"\#(limit)","hosted":{"provider":"\#(provider)","location":"test"},"placement":{"profileId":"qa","provider":"test"}}"#
            return try JSONDecoder().decode(ExecutionComputer.self, from: Data(json.utf8))
        }
        XCTAssertEqual(try computer("starting", limit: "provisioned_computers").actions, ["stop"])
        XCTAssertTrue(try computer("starting", limit: "other").actions.isEmpty)
        XCTAssertTrue(try computer("starting", limit: "provisioned_computers", provider: "other").actions.isEmpty)
        XCTAssertTrue(try computer("stopping", limit: "provisioned_computers").actions.isEmpty)
    }

    func testSoftwareDecoderProducesKnownGrayPixels() throws {
        let decoder = try DesktopVP8Decoder()
        let bytes = try XCTUnwrap(Data(base64Encoded: "cNgAnQEqAAUgAwBHCIWFiIWEiAICAAYWBh17c2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2TnD2RQAP5oAA=="))
        let frame = try XCTUnwrap(decoder.decode(bytes, pts: 0))
        XCTAssertEqual(CVPixelBufferGetWidth(frame),1280)
        XCTAssertEqual(CVPixelBufferGetHeight(frame),800)
        CVPixelBufferLockBaseAddress(frame,.readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame,.readOnly) }
        let pixel = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(frame,0)).load(as: UInt8.self)
        XCTAssertTrue((120...136).contains(pixel))
    }


    @MainActor func testSignOutWhileRoomJoinIsPendingClearsOldAccountBeforeLateCompletion() async throws {
        let credentials = OAuthCredentialState(read: { _ in nil }, write: { _,_ in true }, remove: { _ in /* The fixture has no persistent credentials. */ })
        let service = ComputersService(api: APIClient(configuration: .init(baseURL: "https://test.invalid", apiVersion: "", apiKey: "")),
                                      credentials: credentials)
        let joinStarted = expectation(description: "Room join is pending")
        let (pendingJoin, completeJoin) = AsyncStream<Void>.makeStream()
        let stream = DesktopStream { _,_ in
            joinStarted.fulfill()
            for await _ in pendingJoin { break }
        }
        let model = WorkspaceDesktopModel(service, "workspace", expectedParent: "parent", stream: stream)
        model.image = UIImage()
        let previous = stream.lifetime
        let grant = DesktopGrant(type: "session", url: "wss://test.invalid", token: "fixture", room: "room",
                                 identity: "viewer", publisherIdentity: "desktop-user", trackName: "desktop", frameRate: 30, localCursor: false)
        let join = Task { await stream.join(grant, ticket: previous, service: service) }
        // LiveKit initializes simulator media before reaching the suspended connection.
        await fulfillment(of: [joinStarted], timeout: 30)
        credentials.clear()
        model.credentialChanged()
        XCTAssertNil(model.image)
        XCTAssertNil(model.channel)
        XCTAssertNotEqual(stream.lifetime, previous)
        XCTAssertThrowsError(try service.checkAuthority())
        completeJoin.finish()
        await join.value
        XCTAssertNil(stream.message)
        XCTAssertNil(stream.track)
        XCTAssertNil(stream.frames.latest)
    }

    @MainActor func testExpiredDesktopClearsControlAndDoesNotOfferTransportRecovery() async {
        let api = APIClient(configuration: .init(baseURL: "https://test.invalid", apiVersion: "", apiKey: ""))
        let model = WorkspaceDesktopModel(ComputersService(api: api), "workspace", expectedParent: "run")
        model.verified = true
        model.control = .init(revision: 1, epoch: 1, controller: .init(kind: "human", currentView: true), pendingInput: nil)
        let unavailable = expectation(description: "Workspace is unavailable")
        let observer = model.$unavailable.compactMap { $0 }.sink { _ in unavailable.fulfill() }

        model.run { throw DesktopBindingError.inactive }
        await fulfillment(of: [unavailable], timeout: 2)
        XCTAssertFalse(model.verified)
        XCTAssertNil(model.control)
        XCTAssertNil(model.error)
        XCTAssertFalse(model.busy)

        model.close()
        XCTAssertNil(model.unavailable)
        observer.cancel()
    }

    func testLostInputAcknowledgementRetainsOriginalAndIgnoresLateResults() throws {
        var receipt = DesktopInputReceipt()
        let binding = DesktopViewBinding(viewId: "view", generation: 3, parentRunId: "parent")
        let input = JSONValue.object(["action": .string("gui_type"), "payload": .object(["text": .string("fixture")])])
        try receipt.begin(view: binding, epoch: 4, revision: 8, operation: "first", input: input)
        let original = try XCTUnwrap(receipt.original)
        XCTAssertThrowsError(try receipt.begin(view: binding, epoch: 4, revision: 8, operation: "second", input: input))
        let result = DesktopReceipt(commandId: "server-receipt", action: "gui_type", success: true, controlRevision: 9)
        XCTAssertThrowsError(try receipt.resolve(operation: "stale", result: result))
        XCTAssertEqual(receipt.original, original)
        XCTAssertEqual(original["admissionRevision"], .number(8))
        XCTAssertEqual(original["cancelIfUndelivered"], .bool(true))
        try receipt.resolve(operation: "first", result: result)
        XCTAssertNil(receipt.original)
    }

    @MainActor func testClosingStreamRejectsPriorTrackFramesAndClearsPreview() throws {
        let stream = DesktopStream()
        let stamp = stream.frames.epoch
        var frame: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &frame), kCVReturnSuccess)
        let pixel = try XCTUnwrap(frame)
        stream.frames.submit(pixel, epoch: stamp)
        XCTAssertNotNil(stream.frames.latest)
        stream.stop()
        XCTAssertNil(stream.frames.latest)
        stream.frames.submit(pixel, epoch: stamp)
        XCTAssertNil(stream.frames.latest)
        stream.frames.submit(pixel, epoch: stream.frames.epoch)
        XCTAssertNotNil(stream.frames.latest)
    }

    func testRunPlacementOmittedAndExplicit() throws {
        var run = CreateRunRequest(conversationId: "a", content: [], model: nil, instructions: nil, tools: nil, providerStreamingEnabled: nil)
        func body() throws -> [String: JSONValue] { try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(run)) }
        XCTAssertNil(try body()["computerId"])
        XCTAssertNil(try body()["workspaceIds"])
        XCTAssertNil(try body()["execution"])
        run.place(on: "computer", retaining: ["retained"])
        XCTAssertEqual(try body()["execution"], .object(["durable": .bool(true)]))
        XCTAssertEqual(try body()["computerId"], .string("computer"))
        XCTAssertEqual(try body()["workspaceIds"], .array([.string("retained")]))
    }

    func testFramingAcrossEverySplitIncludingCoalescedPackets() throws {
        let packet = Data([3,0,0,0, 17,0,0,0,0,0,0,0, 0,1,2])
        let wire = packet + packet
        for split in 0...wire.count {
            var reader = DesktopFrameReader()
            let one = try reader.append(wire.prefix(split))
            let two = try reader.append(wire.suffix(from: split))
            XCTAssertEqual((one + two).map(\.pts), [17,17])
            XCTAssertEqual((one + two).map(\.bytes), [Data([0,1,2]), Data([0,1,2])])
        }
        for length in [0,2,262145] {
            var bytes = Data(repeating: 0, count: 12)
            withUnsafeBytes(of: UInt32(length).littleEndian) { bytes.replaceSubrange(0..<4, with: $0) }
            var reader = DesktopFrameReader()
            XCTAssertThrowsError(try reader.append(bytes))
        }
        var reader = DesktopFrameReader()
        XCTAssertThrowsError(try reader.append(Data(repeating: 0, count: 2097153)))
    }

    func testPinchPreservesGuestPointUnderMovingFingers() {
        let size = CGSize(width: 400, height: 250)
        let start = CGPoint(x: 84, y: 78)
        let end = CGPoint(x: 100, y: 84)
        var viewport = DesktopViewport()
        let target = viewport.point(start, in: size)
        XCTAssertNotNil(target)
        viewport.magnify(by: 1.75, from: start, to: end, in: size)
        XCTAssertEqual(viewport.zoom, 1.75)
        XCTAssertEqual(viewport.point(end, in: size), target)
        viewport.pan(by: CGPoint(x: -10, y: 5), in: size)
        XCTAssertEqual(viewport.point(CGPoint(x: 90, y: 89), in: size), target)
    }

    func testPinchClampsToDesktopEdgesAndReturnsToFit() {
        let size = CGSize(width: 400, height: 500)
        let center = CGPoint(x: 200, y: 250)
        var viewport = DesktopViewport(zoom: 1.5)
        viewport.pan(by: CGPoint(x: 4000, y: 4000), in: size)
        XCTAssertEqual(viewport.offset, CGSize(width: 100, height: 0))
        viewport.magnify(by: 10, from: center, to: center, in: size)
        XCTAssertEqual(viewport.zoom, 4)
        viewport.pan(by: CGPoint(x: -4000, y: -4000), in: size)
        XCTAssertEqual(viewport.offset, CGSize(width: -600, height: -250))
        viewport.magnify(by: 0.1, from: center, to: center, in: size)
        XCTAssertEqual(viewport.zoom, 1)
        XCTAssertEqual(viewport.offset, .zero)
        XCTAssertNil(viewport.point(.zero, in: size))
        XCTAssertEqual(viewport.point(center, in: size), ["x": .number(640), "y": .number(400)])
    }

    func testLetterboxAndDesktopEdges() {
        let size = CGSize(width: 400, height: 500)
        XCTAssertNil(DesktopCoordinates.point(.init(x: 0,y: 110), size: size))
        XCTAssertEqual(DesktopCoordinates.point(.init(x: 200,y: 250), size: size), ["x": .number(640), "y": .number(400)])
        XCTAssertNil(DesktopCoordinates.point(.init(x: 400,y: 250), size: size))
    }

    @MainActor func testNegotiationAndBinding() throws {
        XCTAssertTrue(DesktopStream.matchesHTTPS("application/vnd.gaia.vp8", rate: 12))
        XCTAssertTrue(DesktopStream.matchesHTTPS("application/vnd.gaia.vp8; fps=30", rate: 30))
        for header in ["application/vnd.gaia.vp8; fps=12","application/vnd.gaia.vp8; fps=30; cursor=local",
                       "application/vnd.gaia.vp8; fps=30; fps=30","text/plain; fps=30"] {
            XCTAssertFalse(DesktopStream.matchesHTTPS(header, rate: 30))
        }
        let control = DesktopAuthority(workspaceId: "a", parentRunId: "parent", generation: 1, control: nil)
        let binding = DesktopViewBinding(viewId: "view", generation: 1, parentRunId: "parent")
        XCTAssertNoThrow(try control.validate("a", binding))
        XCTAssertThrowsError(try control.validate("b", binding))
        XCTAssertThrowsError(try control.validate("a", .init(viewId:"view",generation:2,parentRunId:"parent")))
    }
}

private final class WorkflowExecutionDetailsTransport: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let status: Int
        let body: String
        switch url.path {
        case "/api/v1/workflows/w/versions/1":
            status = 403
            body = #"{"error":"Version unavailable"}"#
        case "/api/v1/tool-operations/gone/approval":
            status = 404
            body = #"{"error":"Approval unavailable"}"#
        case "/api/v1/tool-operations/current/approval":
            status = 200
            body = #"{"approval":{"id":"current","name":"tool","stepId":"s","status":"pending","requestHash":"hash","argumentsPreview":{}}}"#
        case "/api/v1/workflow-executions":
            status = 200
            body = #"{"executions":[],"nextCursor":null}"#
        default:
            XCTFail("Unexpected workflow detail request: " + url.path)
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

final class WorkflowNavigationTests: XCTestCase {
    @MainActor func testLateResponseAfterLeavingCannotNavigateButNextActionCan() async {
        let action = WorkflowAction()
        var destinations: [String] = []
        for leaveBeforeResponse in [true, false] {
            let started = expectation(description: "Request started")
            let finished = expectation(description: "Request finished")
            let gate = AsyncStream<Void>.makeStream()
            let subscription = action.$busy.dropFirst().filter { !$0 }.sink { _ in finished.fulfill() }
            action.run("create") { _ in
                started.fulfill()
                for await _ in gate.stream { break }
                return "created workflow"
            } present: { destinations.append($0) }

            await fulfillment(of: [started], timeout: 3)
            if leaveBeforeResponse { action.leaveScreen() }
            gate.continuation.finish()
            await fulfillment(of: [finished], timeout: 3)
            subscription.cancel()
            XCTAssertEqual(destinations, leaveBeforeResponse ? [] : ["created workflow"])
        }
    }
}

final class WorkflowExecutionDetailsTests: XCTestCase {
    func testWorkflowDeviceChoicesIncludeConnectionAndDescriptorOnlyCapabilities() throws {
        let json = """
            {"id":"device","status":"online","runtimeKind":"agent","trusted":true,"firstSeenAt":"today",
             "defaultPermissions":{},"createdAt":"today","updatedAt":"today",
             "supportedActions":["shared"],"actionDescriptors":[{"action":"device.action"}],
             "supportedEvents":["shared"],"eventDescriptors":[{"event":"device.event"}],
             "latestConnection":{"id":"connection","sessionId":"s","runtimeKind":"agent","status":"online",
               "createdAt":"today","updatedAt":"today","allowedRoots":[],"permissions":{},
               "supportedActions":["shared","connection.action"],"actionDescriptors":[{"action":"descriptor.action"}],
               "supportedEvents":["shared","connection.event"],"eventDescriptors":[{"event":"descriptor.event"}]}}
            """
        let device = try JSONDecoder().decode(ConnectedDevice.self, from: Data(json.utf8))
        XCTAssertEqual(WorkflowChoice.device(device, event: false).advertised,
                       ["connection.action", "descriptor.action", "device.action", "shared"])
        XCTAssertEqual(WorkflowChoice.device(device, event: true).advertised,
                       ["connection.event", "descriptor.event", "device.event", "shared"])
    }

    @MainActor func testFailedVersionAndApprovalAreIsolatedAndCurrentApprovalCanRecover() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkflowExecutionDetailsTransport.self]
        let api = GaiaClient(endpoint: URL(string: "https://workspace.test/api/v1")!,
                             session: URLSession(configuration: config)) { _ in "fixture" }
        let json = #"{"id":"run","workflowId":"w","version":1,"runtimeProfile":"native","status":"waiting","input":{},"createdAt":"2026-12-07","sequence":3}"#
        let execution = try JSONDecoder().decode(GaiaWorkflowExecution.self, from: Data(json.utf8))
        func step(kind: String, operation: String) throws -> GaiaWorkflowStep {
            let object: [String: Any] = ["id": "s", "nodeId": "n", "kind": kind, "status": "waiting", "operationId": operation, "attempts": 1]
            return try JSONDecoder().decode(GaiaWorkflowStep.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let parallel = try step(kind: "parallel", operation: "parent")
        let missing = try await WorkflowExecutionDetails.load(service: api.workflows, execution: execution,
            steps: [parallel, try step(kind: "tool", operation: "gone")], cachedVersion: nil)
        XCTAssertEqual(missing.errors.count, 2)
        XCTAssertNil(missing.version)
        XCTAssertNil(missing.approval)
        XCTAssertNotNil(missing.children)

        let recovered = try await WorkflowExecutionDetails.load(service: api.workflows, execution: execution,
            steps: [parallel, try step(kind: "device", operation: "current")], cachedVersion: nil)
        XCTAssertEqual(recovered.errors.count, 1)
        XCTAssertEqual(recovered.approval?.id, "current")
        XCTAssertNotNil(recovered.children)
    }
}

@MainActor
final class ChatAttachmentRecordingTests: XCTestCase {
    func testDismissedPreviewKeepsPendingAndConfirmedClipsPlayable() async throws {
        let bytes = Data([1, 2, 3, 4])
        let file = try PreparedMediaUpload(name: "Test video.mp4", mimeType: "video/mp4", data: bytes, maximumBytes: 4)
        var clip = ChatMediaAttachment(name: file.name, data: Data(), kind: .video,
                                       mimeType: file.mimeType, pendingUpload: file)
        let first = try await clip.preparePreview()
        defer { MediaPlaybackFiles.remove(first) }
        XCTAssertEqual(try Data(contentsOf: first), bytes)
        MediaPlaybackFiles.remove(first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))

        clip.recordUpload(mediaID: "fixture")
        let second = try await clip.preparePreview()
        defer { MediaPlaybackFiles.remove(second) }
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(second.pathExtension, "mp4")
        XCTAssertEqual(try Data(contentsOf: second), bytes)
        XCTAssertEqual(clip.uploadedMediaID, "fixture")
        XCTAssertNil(clip.pendingUpload)

        let inline = ChatMediaAttachment(name: "Inline", data: bytes, kind: .audio, mimeType: "audio/wav")
        let third = try await inline.preparePreview()
        defer { MediaPlaybackFiles.remove(third) }
        XCTAssertEqual(third.pathExtension, "wav")
        XCTAssertEqual(try Data(contentsOf: third), bytes)
    }

    func testReturningFromSettingsRequiresAnExplicitStart() async {
        let recording = ChatAttachmentRecording()
        await recording.start(maximumSeconds: 30) { false }
        XCTAssertEqual(recording.phase, .permissionDenied)
        recording.permissionRestored()
        guard case .unavailable = recording.phase else {
            return XCTFail("Restoring permission must leave the microphone off.")
        }
        XCTAssertNil(recording.recordedURL)
        recording.retry()
        XCTAssertEqual(recording.phase, .opening)
        await recording.start(maximumSeconds: 30) { false }
        XCTAssertEqual(recording.phase, .permissionDenied)
    }

    func testLatePermissionDoesNotStartAfterInterruptionOrDismissal() async {
        let interrupted = ChatAttachmentRecording()
        await interrupted.start(maximumSeconds: 30) {
            interrupted.interrupt()
            return true
        }
        guard case .unavailable = interrupted.phase else {
            return XCTFail("The interrupted request requires an explicit retry.")
        }
        XCTAssertNil(interrupted.recordedURL)
        let dismissed = ChatAttachmentRecording()
        await dismissed.start(maximumSeconds: 30) {
            dismissed.discard()
            return true
        }
        dismissed.interrupt()
        dismissed.retry()
        XCTAssertEqual(dismissed.phase, .discarded)
        XCTAssertNil(dismissed.recordedURL)
        XCTAssertFalse(dismissed.isPlaying)
    }

    func testAudioLossStopsPlaybackButChangingOurCategoryDoesNot() {
        func routeChange(_ reason: AVAudioSession.RouteChangeReason) -> Notification {
            Notification(name: AVAudioSession.routeChangeNotification,
                         userInfo: [AVAudioSessionRouteChangeReasonKey: NSNumber(value: reason.rawValue)])
        }
        func interruption(_ type: AVAudioSession.InterruptionType) -> Notification {
            Notification(name: AVAudioSession.interruptionNotification,
                         userInfo: [AVAudioSessionInterruptionTypeKey: NSNumber(value: type.rawValue)])
        }
        XCTAssertTrue(ChatAudioInterruption.shouldStop(interruption(.began)))
        XCTAssertFalse(ChatAudioInterruption.shouldStop(interruption(.ended)))
        XCTAssertFalse(ChatAudioInterruption.shouldStop(routeChange(.categoryChange)))
        XCTAssertFalse(ChatAudioInterruption.shouldStop(routeChange(.newDeviceAvailable)))
        XCTAssertTrue(ChatAudioInterruption.shouldStop(routeChange(.oldDeviceUnavailable)))
        XCTAssertTrue(ChatAudioInterruption.shouldStop(routeChange(.noSuitableRouteForCategory)))
        XCTAssertTrue(ChatAudioInterruption.shouldStop(Notification(name: AVAudioSession.mediaServicesWereLostNotification)))
        XCTAssertTrue(ChatAudioInterruption.shouldStop(Notification(name: AVAudioSession.mediaServicesWereResetNotification)))
    }
}
