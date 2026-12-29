// Execute actual Swift protocol/projection tests in Linux; Apple audio/UI acceptance remains a Mac gate.
import { readFileSync, writeFileSync, mkdtempSync, mkdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';
import { validationTool } from './validation-tool.mjs';
import assert from 'node:assert/strict';

const docker = validationTool('docker');
const root = resolve(import.meta.dirname, '..');
const affinity = process.env.GAIA_PORTABLE_CPUSET ? ['--cpuset-cpus', process.env.GAIA_PORTABLE_CPUSET] : [];
const read = path => readFileSync(join(root, path), 'utf8').replaceAll('\r\n', '\n').replaceAll('import GaiaSDK\n', '');
// These files are compiled together as one temporary Linux test module.
const sdk = path => read('Sources/GaiaSDK/' + path + '.swift').replace(/\b(public|open) /g, '');
const directory = mkdtempSync(join(tmpdir(), 'gaia-ios-live-'));
const files = ['Gaia/Models/Voice/VoiceModels.swift', 'Gaia/Utilities/Networking/VoiceAudioFrame.swift',
  'Gaia/Utilities/Networking/LiveVoiceProtocol.swift', 'Gaia/Services/Voice/LiveMicrophoneBuffer.swift',
  'Gaia/Services/Voice/LiveCameraH264.swift',
  'Gaia/Services/Voice/LivePlaybackAdmission.swift', 'Gaia/Services/Voice/LiveVoiceProjection.swift'];
const project = read('gaia-ios.xcodeproj/project.pbxproj');
for (const file of files) {
  const name = file.split('/').at(-1);
  assert.equal(project.split(`/* ${name} in Sources */`).length - 1, 2, `${name} is in the application target`);
  let prefix = '';
  if (name === 'VoiceModels.swift') prefix = sdk('Models/VoiceModels');
  if (name === 'VoiceAudioFrame.swift') prefix = sdk('Models/VoiceProtocolError');
  writeFileSync(join(directory, name), prefix + '\n' + read(file));
}
const runModels = sdk('Models/RunModels');
writeFileSync(join(directory, 'SharedModels.swift'), runModels.slice(0, runModels.indexOf('enum RunStatus:')) +
  runModels.slice(runModels.indexOf('struct RealtimeVoiceInfo:'), runModels.indexOf('struct ToolFunction:')));
const session = read('Gaia/Services/Voice/LiveVoiceSession.swift');
const policy = session.slice(session.indexOf('protocol VoiceConversationServing'), session.indexOf('@MainActor'))
  .replace('extension ConversationService: VoiceConversationServing {}', '');
// Compile the real delegation policy contract in both portable modules.
const assistantPolicy = read('Gaia/Services/Content/AssistantService.swift').split('final class AssistantService:')[0];
const conversationModels = sdk('Models/Chat') + sdk('Models/Assistant') + assistantPolicy +
  sdk('Models/SubagentModels').split('struct Subagent:')[0] +
  runModels.slice(runModels.indexOf('struct ToolReference:'), runModels.indexOf('struct RunContentItem:'));
writeFileSync(join(directory, 'VoiceConversation.swift'), 'import Foundation\n' + policy + conversationModels);
writeFileSync(join(directory, 'NetworkError.swift'), sdk('Models/NetworkError'));
const tests = read('GaiaTests/LiveVoiceTests.swift').replace('@testable import Gaia', '');
const methods = [...tests.matchAll(/ {4}func (test\w+)\(/g)].map(match => match[1]);
const liveCases = methods.map(name => {
  const method = `LiveVoiceTests.${name}`;
  const reference = tests.includes(`func ${name}() async`) ? `asyncTest(${method})` : method;
  return `("${name}", ${reference})`;
});
writeFileSync(join(directory, 'main.swift'), tests + `\nXCTMain([testCase([${liveCases.join(',')}])])\n`);
const result = spawnSync(docker, ['run', '--rm', '--network', 'none', ...affinity, '--mount',
  `type=bind,source=${directory},target=/checks,readonly`, 'swift:6.1.3-noble', 'bash', '-lc',
  'swiftc -swift-version 5 /checks/*.swift -o /tmp/live-tests && /tmp/live-tests'], { stdio: 'inherit' });
assert.equal(result.status, 0, 'Swift Live contract tests');
// Compile actual session/socket/projection source with explicit Apple/app boundaries substituted.
// This catches Swift coordination errors, not AVFoundation or Xcode integration errors.
const coordination = join(directory, 'coordination');
mkdirSync(coordination);
for (const file of [...files, 'Gaia/Services/Voice/LiveVoiceSocket.swift',
  'Gaia/Services/Voice/LiveVoiceSession.swift', 'Gaia/Services/Voice/VoiceService.swift',
  'Gaia/Companion/CompanionCenter.swift',
  'Gaia/ViewModels/Realtime/VoiceSessionManager.swift', 'Gaia/ViewModels/Realtime/VoiceConversationHistoryModel.swift',
  'Sources/GaiaSDK/Models/NetworkError.swift', 'Gaia/Utilities/Networking/WebSocketRenewalClient.swift',
  'Gaia/Utilities/Networking/WebSocketAuthorization.swift', 'Gaia/Utilities/Auth/OAuthCredentialState.swift',
  'Sources/GaiaSDK/Models/TokenResponse.swift']) {
  writeFileSync(join(coordination, file.split('/').at(-1)), read(file).replace('import AVFoundation', '')
    .replace('import Combine', '').replace('import CryptoKit', '')
    .replace('import Foundation', 'import Foundation\nimport FoundationNetworking'));
}
for (const name of ['VoiceModels.swift', 'VoiceAudioFrame.swift', 'SharedModels.swift']) {
  writeFileSync(join(coordination, name), readFileSync(join(directory, name), 'utf8'));
}
writeFileSync(join(coordination, 'VoiceConversation.swift'), conversationModels);
writeFileSync(join(coordination, 'VoiceClient.swift'), sdk('Clients/VoiceClient'));
writeFileSync(join(coordination, 'Companion.swift'), sdk('Clients/Companion'));
writeFileSync(join(coordination, 'RunStatusPresentation.swift'),
  read('Gaia/Models/Chat/RunStatusPresentation.swift').split('enum ChatContentVisibility')[0] +
  runModels.slice(runModels.indexOf('enum RunStatus:'), runModels.indexOf('enum RunApprovalStatus:')) +
  runModels.slice(runModels.indexOf('struct RunDTO:'), runModels.indexOf('struct SavedImageReference:')) +
  runModels.slice(runModels.indexOf('struct RunExecutionPause:'), runModels.indexOf('struct RunExecutionSettings:')));

const camera = read('Gaia/Services/Voice/LiveCamera.swift');
const inspection = sdk('Models/RunInspection');
const audio = read('Gaia/Services/Voice/LiveVoiceAudio.swift');
const grant = camera.slice(camera.indexOf('final class LiveCameraGrant'), camera.indexOf('enum LiveCameraFailure'));
writeFileSync(join(coordination, 'PlatformShims.swift'), `import Foundation
import FoundationNetworking
extension URLSessionWebSocketDelegate {
 func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocolName: String?) {}
 func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {}
}
enum JWTUtility { static func decodePayload(_ token: String) -> [String: Any]? { fatalError("Typecheck only") } }
enum ServerProfile { static let isSelectable = true }
enum GaiaNetworkSession { static var isolatedConfiguration: URLSessionConfiguration { .ephemeral } }
final class RefuseRedirects: NSObject, URLSessionTaskDelegate {}
protocol ObservableObject {}
final class AnyCancellable {}
@MainActor final class VoiceRecordingPlayer { static func stopCurrent() {} }
// Keep the production privacy gate in the portable writer. AVFoundation capture is tested in Xcode.
${grant}
enum AVCaptureDevice { enum Position { case unspecified, front, back } }
@MainActor final class LiveCamera {
 func start(position: AVCaptureDevice.Position, streamFps: Int?, send: @escaping @Sendable (LiveCameraFrame, LiveCameraGrant) async throws -> Bool) {}
 func stop() {}
}
// Apple speech and route checks run in the iOS target. The portable session gets no audio route.
@MainActor final class InsightVoiceOffer {
 func prepare(for chat: Chat) {}
 func interrupt() {}
 func stop() {}
 func caption(_ caption: VoiceCaption, in state: LiveVoiceState) {}
 func outputStarted() {}
 func answer(accept: Bool, state: LiveVoiceState) {}
 func tick(_ state: LiveVoiceState, services: ServiceBundle, onOffer: @escaping (Bool, Int?) -> Void) {}
}
final class AudioService { static let shared = AudioService(); func stopAudio() {} }
// Mirror @Published's initial state replay and synchronous updates for one observer.
final class PortablePublisher<T> {
 private var latest: T?
 private var receiver: ((T) -> Void)?
 init(_ value: T? = nil) { latest = value }
 func receive(on: RunLoop) -> Self { self }
 func sink(_ receive: @escaping (T) -> Void) -> AnyCancellable {
    receiver = receive
    if let latest { receive(latest) }
    return AnyCancellable()
 }
 func send(_ value: T) { latest = value; receiver?(value) }
 func send() {}
}
extension ObservableObject { var objectWillChange: PortablePublisher<Void> { PortablePublisher() } }
@propertyWrapper struct Published<T> {
 var wrappedValue: T { willSet { projectedValue.send(newValue) } }
 let projectedValue: PortablePublisher<T>
 init(wrappedValue: T) { self.wrappedValue = wrappedValue; projectedValue = PortablePublisher(wrappedValue) }
}
extension Notification.Name { static let gaiaSessionEnding = Notification.Name("gaia.session.ending"); static let gaiaAuthorizationChanged = Notification.Name("gaia.authorization.changed") }
extension OAuthCredentialState { static let shared = OAuthCredentialState(read: { _ in nil }, write: { _, _ in true }, remove: { _ in }) }
extension NotificationCenter { func publisher(for: Notification.Name) -> PortablePublisher<Void> { PortablePublisher() } }
enum RunApprovalDecisionInFlight { case approving, rejecting }
struct RealtimeChatEventHandlers {}
struct RealtimeSessionClientConfiguration { let instructions: String?; let toolNames: [String]?; let voice: String?; let model: String? }
final class WebSocketManager: ObservableObject {
 static weak var latest: WebSocketManager?
 let objectWillChange = PortablePublisher<Void>()
 init() { Self.latest = self }
 var authorizationFactory: WebSocketAuthorizationFactory?
 var isConnected = false, isSessionCreated = false, isDisconnecting = false, isReconnecting = false
 var isAssistantSpeaking = false, isMuted = false, connectionError = false
 var assistantAudioLevel: CGFloat = 0, audioLevel: CGFloat = 0, smoothedAudioLevel: CGFloat = 0
 var callDuration: TimeInterval = 0
 func connect(with: URLRequest, configuration: RealtimeSessionClientConfiguration, chatEventHandlers: RealtimeChatEventHandlers) {}
 func disconnect() {}
 func sendRealtimeToolApprovalDecision(approvalRequestId: String, decision: RunApprovalDecisionInFlight, completion: @escaping (Error?) -> Void) {}
}
final class AVAudioSession {
 static func sharedInstance() -> AVAudioSession { AVAudioSession() }
 func requestRecordPermission(_ result: @escaping (Bool) -> Void) { result(true) }
}

struct ServiceBundle {
 let voiceService: VoiceService
 let conversationService: ConversationService
 let authService: AuthService
 let runsService: RunsService
 let subagentsService: PortableSubagentsService
 let assistantService = PortableAssistantService()
}
struct PortableAssistantService: AssistantPolicyServing {
 func getAssistant(id: String) async throws -> Assistant { throw VoiceProtocolError.notReady }
}
// Compile the real playback events and SDK metrics without an audio device or telemetry transport.
${inspection.slice(inspection.indexOf('struct RunExperienceSample:'), inspection.indexOf('struct RunEvaluationSample:'))}
struct RunAccountScope {}
@MainActor final class RunExperienceReporter {
 func discover() async -> Bool { false }
 func sample() -> RunAccountScope? { nil }
 func count(_ stage: RunExperienceSample.Stage, _ outcome: RunExperienceCoverage.Outcome, scope: RunAccountScope) {}
 func record(_ stage: RunExperienceSample.Stage, since start: TimeInterval, scope: RunAccountScope, now: TimeInterval) {}
}
final class RunsService {
 @MainActor lazy var experienceReporter = RunExperienceReporter()
}
final class PortableSubagentsService {
 struct Teams {
  struct Catalog { let enabled: Bool }
  func catalog() async throws -> Catalog { Catalog(enabled: false) }
 }
 let teams = Teams()
}
@MainActor final class SubagentActivityModel {
 init(service: PortableSubagentsService) {}
 struct Worker { let state: String }
 var workers: [Worker] = []
 var error: String?
 var needsAttention = false
 func refresh(conversationId: String, parentRunIds: [String]?) async {}
 func reset() {}
}
@MainActor final class VoiceTaskReview {
 init(runs: RunsService) {}
 struct Item { let id: String; let terminal: Bool; let result: String? }
 var items: [Item] = []
 var activityItems: [String] = []
 func clear() {}
 func setSubagentAttention(_ value: Bool) {}
 func refresh(runIds: [String], conversationId: String) async {}
}
final class APIClient: GaiaClient {}
enum KeychainHelper { static func getFromKeychain(key: String) -> String? { nil } }
enum SHA256 { static func hash(data: Data) -> Data { fatalError("Typecheck only") } }
struct RunRecoveryResponse {
 enum Status { case running, queued, completed, failed, cancelled }
 struct Approval { enum Status { case pending }; let status: Status }
 let runId: String, conversationId: String, status: Status, statusDetail: String?, pendingApproval: Approval?
}
class GaiaClient {
 init(endpoint: URL = URL(fileURLWithPath: "/"), apiKey: String = "") {}
 var voiceCatalog: VoiceCatalog?
 var voice: VoiceClient { VoiceClient(apiClient: self) }
 var runs: GaiaClient { self }
 func getRun(_ id: String) async throws -> RunDTO { throw VoiceProtocolError.notReady }
 var apiRoot = "http://127.0.0.1/api/v1"
 var baseURL = "http://127.0.0.1/api", apiVersion = "v1"
 func renewWebSocketAuthorization(challenge: String, bearerToken: String) async throws -> WebSocketRenewalClient.Grant { throw VoiceProtocolError.notReady }
 func downloadFile(_ path: String, queryItems: [URLQueryItem]) async throws -> URL { throw VoiceProtocolError.notReady }
 func requestJSON<T: Decodable>(_ path: String, queryItems: [URLQueryItem] = []) async throws -> T {
    if path == "/voice/models", let catalog = voiceCatalog as? T { return catalog }
    throw VoiceProtocolError.notReady
 }
 enum HTTPMethod { case POST }
 func requestJSON<R: Encodable, T: Decodable>(_ path: String, method: HTTPMethod, payload: R) async throws -> T { throw VoiceProtocolError.notReady }
 func makeWebSocketRequest(route: String, queryItems: [URLQueryItem]) throws -> URLRequest { URLRequest(url: URL(string: "http://127.0.0.1/live")!) }
}
final class RealtimeService {
 init(apiClient: APIClient) {}
 func listProviders() async throws -> GetRealtimeProvidersResponse { throw VoiceProtocolError.notReady }
}
final class ConversationService {
 func fetchChat(chatId: String) async throws -> Chat { Chat(id: chatId, title: "Conversation", model: "fixture") }
 func createConversation(title: String, model: String, instructions: String? = nil, assistantId: String? = nil, fresh: Bool? = nil, delegation: DelegationSettings? = nil) async throws -> Chat { Chat(id: "conversation", title: title, model: model) }
}
final class AuthService {
 static func refreshSocketCredential(apiRoot: String) async throws -> String { "not-a-credential" }
 func refreshTokenAsync() async throws -> String { "not-a-credential" } }
struct LiveAudioPosition { let playedSamples: Int; let queuedSamples: Int; let discardedSamples: Int; let inputLevel: Float; let outputLevel: Float }
@MainActor final class LiveKitVoiceAudio {
 var inputLevel: Float { 0 }; var outputLevel: Float { 0 }
 func connect(_ grant: VoiceMediaGrant, changed: @escaping (Bool) -> Void, failed: @escaping () -> Void) async throws {}
 func setControls(active: Bool, microphoneMuted: Bool, outputMuted: Bool) {}
 func clearPlayback() {}
 func playback() -> [String: JSONValue]? { nil }
 @discardableResult func stop() -> Task<Void, Never> { Task {} }
}
final class LiveVoiceAudio {
 ${audio.slice(audio.indexOf('enum PlaybackMeasurement:'), audio.indexOf('private var firstPlayback:'))}
 init(firstPlayback: (@Sendable (PlaybackMeasurement) -> Void)? = nil) {}
 func authorizedInput(_ packet: LiveAudioPacket) -> Data? { packet.chunk.pcm }
 func start(muted: Bool, onFailure: @escaping @Sendable (Error) -> Void) async throws -> AsyncStream<LiveAudioPacket> { AsyncStream { $0.finish() } }
 func setMuted(_ value: Bool) {}
 @discardableResult func stop() -> Task<Void, Never> { Task {} }
 func clearPlayback() {}
 @MainActor func play(_ data: Data) async throws -> Bool { true }
 func position() -> LiveAudioPosition { LiveAudioPosition(playedSamples: 0, queuedSamples: 0, discardedSamples: 0, inputLevel: 0, outputLevel: 0) }
}
`);
// Run the same metadata, retry, consent and dismissal tests as the application target.
const policies = read('GaiaTests/CompanionIntegrationTests.swift');
const policyTests = policies.slice(policies.indexOf('final class CompanionPolicyTests:')) + `
extension CompanionPolicyTests {
    @MainActor func testLiveStartupOwnsCompanionUntilClosed() async throws {
        let api = APIClient()
        let model = VoiceModel(id: "live", displayName: "Live", provider: "test", providerModel: "live",
            runtime: "live", protocolVersion: 1, websocketRoute: "/live",
            voices: [.init(id: "voice", displayName: "Voice", type: nil, tone: nil, description: nil)],
            defaultVoice: "voice", audio: .init(encoding: "pcm16le", sampleRate: 24000, channels: 1),
            capabilities: .init(continuousAudio: true, delegatedWork: true, textContext: true,
                                assistantRecording: false, fullCallRecording: false),
            availability: .init(configured: true, access: "test"))
        api.voiceCatalog = VoiceCatalog(protocolVersions: [1], models: [model])
        let services = ServiceBundle(voiceService: VoiceService(apiClient: api), conversationService: ConversationService(),
            authService: AuthService(), runsService: RunsService(), subagentsService: PortableSubagentsService())
        let manager = VoiceSessionManager(services: services)
        let center = manager.companion
        defer { manager.dispose() }
        try await manager.loadModels(provider: "test", legacyModel: nil, voice: "")
        manager.selectModel(model.id)
        // Exercise a new and a reused manager. Keep this synchronous after start so the
        // transport task never runs. Inject only the post-start provider transitions.
        for attempt in 1...3 {
            center.prefs = CompanionPreferences(enabled: true, auto: true, chat: .expressive)
            manager.start(conversationId: "chat", reasoningModel: "test", instructions: nil,
                          toolNames: [], handlers: RealtimeChatEventHandlers())
            XCTAssertEqual(manager.liveState.connection, .connecting)
            XCTAssertFalse(manager.offersInsights)
            XCTAssertTrue(center.voicePresented)
            let session = try XCTUnwrap(manager.liveSession)
            if attempt == 3 {
                center.conversationDeleted("chat")
                XCTAssertFalse(center.voicePresented)
                XCTAssertFalse(manager.isConnected)
                continue
            }
            session.$state.send(LiveVoiceState(connection: .active, sessionId: "live", conversationId: "chat"))
            XCTAssertFalse(manager.offersInsights)
            var offered = manager.liveState
            offered.offeredInsight = true
            session.$state.send(offered)
            XCTAssertTrue(manager.offersInsights)
            center.minimize(manager)
            XCTAssertTrue(center.call === manager)
            XCTAssertFalse(center.claimRunCue("other:working"))
            if attempt == 2 {
                center.remove(conversation: "chat")
                center.conversationDeleted("other")
                XCTAssertTrue(center.call === manager)
                XCTAssertTrue(manager.isConnected)
                center.conversationDeleted("chat")
                XCTAssertNil(center.call)
                XCTAssertFalse(manager.offersInsights)
                XCTAssertFalse(center.voicePresented)
                XCTAssertFalse(manager.isConnected)
                continue
            }
            XCTAssertTrue(center.resumeInline(manager))
            XCTAssertTrue(manager.offersInsights)
            XCTAssertTrue(center.voicePresented)
            center.prefs.enabled = false
            XCTAssertFalse(manager.showsCompanion)
            XCTAssertTrue(manager.isConnected)
            session.end()
            XCTAssertFalse(manager.offersInsights)
            XCTAssertFalse(center.voicePresented)
            XCTAssertFalse(manager.isConnected)
        }
        center.prefs = CompanionPreferences(enabled: true, auto: true, chat: .expressive)
        manager.start(conversationId: "chat", reasoningModel: "test", instructions: nil,
                      toolNames: [], handlers: RealtimeChatEventHandlers())
        let failedSession = try XCTUnwrap(manager.liveSession)
        failedSession.$state.send(LiveVoiceState(connection: .failed))
        XCTAssertFalse(manager.showsCompanion)
        XCTAssertFalse(center.voicePresented)
        XCTAssertTrue(center.canPresentChat)
        XCTAssertNotNil(center.chatConsent(reduceMotion: false))

        let realtime = VoiceSessionManager(services: services)
        let socket = try XCTUnwrap(WebSocketManager.latest)
        center.presenting(realtime)
        realtime.showsCompanion = true
        socket.isReconnecting = true
        socket.connectionError = true
        socket.objectWillChange.send(())
        XCTAssertTrue(center.voicePresented)
        XCTAssertFalse(center.canPresentChat)
        socket.isReconnecting = false
        socket.objectWillChange.send(())
        XCTAssertFalse(realtime.showsCompanion)
        XCTAssertFalse(center.voicePresented)
        XCTAssertTrue(center.canPresentChat)
        XCTAssertNotNil(center.chatConsent(reduceMotion: false))
    }
}
`;
const cases = [...policyTests.matchAll(/func (test\w+)\(\) async throws/g)].map(match => match[1]);
assert(cases.length > 0, 'Companion policy tests were discovered');
writeFileSync(join(coordination, 'main.swift'), `import Foundation
import XCTest
${policyTests}
XCTMain([testCase([${cases.map(name => `("${name}", asyncTest(CompanionPolicyTests.${name}))`).join(',')}])])
`);
const checked = spawnSync(docker, ['run', '--rm', '--network', 'none', ...affinity, '--mount',
  `type=bind,source=${coordination},target=/checks,readonly`, 'swift:6.1.3-noble', 'bash', '-lc',
  'swiftc -swift-version 5 /checks/*.swift -o /tmp/policy-tests && /tmp/policy-tests'], { stdio: 'inherit' });
assert.equal(checked.status, 0, 'Swift coordination and companion policy tests with explicit platform shims');
console.log(`LIVE_SWIFT_TESTS ${methods.length} discovered. See XCTest for skipped cases. AVAudioSession, Bluetooth and SwiftUI require native Apple acceptance.`);

const native = join(directory, 'native');
mkdirSync(native);
for (const file of ['Gaia/Services/Voice/LiveCamera.swift', 'Gaia/Components/Realtime/LiveCallVideo.swift',
  'Gaia/Services/Voice/LiveKitVoiceAudio.swift', 'Gaia/Services/Voice/LiveVoiceAudio.swift',
  'Gaia/Services/Voice/RealtimePlayback.swift', 'Gaia/ViewModels/Realtime/VoiceSessionManager.swift',
  'Gaia/Companion/CompanionScene.swift', 'Gaia/Companion/VoiceCompanion.swift',
  'Gaia/Companion/CompanionWorkViews.swift', 'Gaia/Companion/CompanionSettings.swift',
  'Gaia/Components/Realtime/VoiceModelPicker.swift', 'Gaia/Components/Realtime/LiveCallDetails.swift', 'Gaia/Components/Realtime/VoiceActivityView.swift',
  'Gaia/Services/Voice/VoiceRecordingPlayer.swift', 'Gaia/ViewModels/Realtime/VoiceTaskReview.swift',
  'Gaia/Services/Voice/InsightVoiceOffer.swift',
  'Gaia/Services/Voice/VoiceApprovalDecisionStore.swift',
  'Gaia/Components/Realtime/SavedVoiceAudio.swift',
  'Gaia/Utilities/Media/VoiceImageInput.swift', 'Gaia/Components/Chat/MessageInput.swift',
  'Gaia/Components/Realtime/VoiceSessionHistory.swift',
  'Gaia/Components/Realtime/VoiceConversationHistory.swift', 'Gaia/ViewModels/Realtime/VoiceConversationHistoryModel.swift',
  'Gaia/Views/Chat/ChatView.swift', 'Gaia/ViewModels/Chat/ChatViewModel.swift', 'Gaia/Views/Realtime/CallView.swift',
  'Gaia/Utilities/Networking/WebsocketManager.swift', 'Gaia/Services/Account/AuthService.swift', 'Gaia/Utilities/Auth/OAuthCredentialState.swift', 'Gaia/ViewModels/Account/LoginViewModel.swift']) {
  const name = file.split('/').at(-1);
  assert(project.includes(`/* ${name} in Sources */`), `${name} registered in Xcode`);
  writeFileSync(join(native, name), read(file));
}
for (const test of ['LiveVideoTests', 'CompanionIntegrationTests', 'LiveRunExecutionAcceptanceTests', 'InsightBriefingTests']) {
  writeFileSync(join(native, test + '.swift'), read('GaiaTests/' + test + '.swift'));
}
const parsed = spawnSync(docker, ['run', '--rm', '--network', 'none', ...affinity, '--mount',
  `type=bind,source=${native},target=/checks,readonly`, 'swift:6.1.3-noble', 'bash', '-lc',
  'swiftc -frontend -parse /checks/*.swift'], { stdio: 'inherit' });
assert.equal(parsed.status, 0, 'Apple source parse checks; native type checking remains a Mac gate');
