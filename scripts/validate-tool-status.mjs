// Portable Swift logic checks. Apple UI/media APIs are substituted, not validated.
import { readFileSync, writeFileSync, mkdtempSync, mkdirSync, rmSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { validationTool } from './validation-tool.mjs';
import assert from 'node:assert/strict';

const docker = validationTool('docker');
const root = resolve(import.meta.dirname, '..');
const read = path => readFileSync(join(root, path), 'utf8').replaceAll('\r\n', '\n').replaceAll('import GaiaSDK\n', '');
// These files are compiled together as one temporary Linux test module.
const sdk = path => read('Sources/GaiaSDK/' + path + '.swift').replace(/\b(public|open) /g, '');
function section(text, start, end) {
  const first = text.indexOf(start);
  const last = end ? text.indexOf(end, first) : text.length;
  assert(first >= 0 && last > first, `Missing Swift section from ${start} to ${end}`);
  return text.slice(first, last);
}
const temporary = mkdtempSync(join(tmpdir(), 'gaia-ios-tool-status-'));
const project = read('gaia-ios.xcodeproj/project.pbxproj');
assert.equal((project.match(/ToolStatusTests.swift in Sources/g) ?? []).length, 2);
assert.equal((project.match(/path = ToolStatusTests.swift;/g) ?? []).length, 1);
const view = read('Gaia/Views/Chat/ChatView.swift');
assert(view.includes('viewModel.resumeChatObservation()'));
assert(view.includes('viewModel.suspendChatObservation()'));
assert(view.includes('if let runId = viewModel.recoveryRunId'));
assert(view.includes('viewModel.retryRunRecovery(runId: runId)'));
assert(view.includes('Label("Recover run", systemImage: "arrow.clockwise")'));
const recoveryNotice = view.slice(view.indexOf('if let runId = viewModel.recoveryRunId'), view.indexOf('            Color.clear', view.indexOf('if let runId = viewModel.recoveryRunId')));
assert(!/ToolApprovalCard|ApprovalArguments|gatedToolCalls|onApprove|onReject/.test(recoveryNotice));
const row = read('Gaia/Components/Chat/ChatRow.swift');
assert(row.includes('if canSubmitApprovalDecision, let pendingApproval = item.pendingApproval'));
assert(row.includes('item.hasPendingToolApproval && onApprovalDecision != nil'));
assert(view.includes('viewModel.decisionInFlight(for: message.pendingApproval?.approvalRequestId)'));
assert(view.includes('viewModel.messages.filter { !$0.isEmptySettledRunRow }'));
assert(view.includes('let messages = displayMessages'));
assert(view.includes(String.raw`ForEach(Array(messages.enumerated().dropFirst(startIndex)), id: \.element.id)`));
assert(view.includes('RunStatusAnchors(messages: viewModel.messages'));
assert(view.includes('conversationRuns.suspend()'));
const disappear = view.slice(view.indexOf('private func handleChatDisappear()'), view.indexOf('private func handleConversationLatestSequenceChange'));
assert(disappear.includes('conversationRuns.suspend()') && disappear.includes('guard !ChatInspectionNavigation.preservesCall'));
assert(disappear.indexOf('conversationRuns.suspend()') < disappear.indexOf('guard !ChatInspectionNavigation.preservesCall'));
for (const file of ['RunStatusPresentation', 'ConversationRunsViewModel', 'RunStatusRow', 'RunStatusTests']) {
  assert.equal((project.match(new RegExp(String.raw`${file}\.swift in Sources`, 'g')) ?? []).length, 2);
}
const service = read('Gaia/Services/Chat/RunsService.swift');
assert(service.includes('sequence <= lastSequence'));
assert(service.includes('case "message.tool_invocation.updated":'));
assert(service.includes('onApprovalApproved?(approvalId)'));
assert(service.includes('onApprovalRejected?(approvalId)'));
const eventLog = service.slice(service.indexOf('log("Run SSE event"'), service.indexOf('switch eventName', service.indexOf('log("Run SSE event"')));
assert(!eventLog.includes('payload'), 'SSE diagnostics must not persist source URLs, titles or message payloads');
try {
  mkdirSync(join(temporary, 'native'));
  for (const file of ['Models/Chat/ChatMessage', 'Models/Chat/RunModels', 'Services/Chat/RunsService', 'Utilities/Networking/APIClient', 'Utilities/Networking/WebsocketManager',
                      'ViewModels/Chat/ChatViewModel', 'ViewModels/Chat/ConversationRunsViewModel', 'Models/Chat/RunStatusPresentation',
                      'Components/Chat/RunStatusRow', 'Utilities/App/SettingsManager', 'Components/Chat/ChatRow', 'Views/Chat/ChatView',
                      'Components/Chat/SubagentViews', 'Components/Chat/SubagentWorkerView', 'Components/Chat/SubagentRows', 'Components/Realtime/LiveCallDetails', 'Components/Realtime/VoiceActivityView',
                      'Views/Media/FullScreenImageView', 'Views/Media/MediaLibraryView', 'Views/Media/PaintedImageEditor', 'Services/Content/MediaLibraryService', 'Components/Chat/MessageInput', 'Components/Chat/ExpandedComposerSheet']) {
    writeFileSync(join(temporary, 'native', `${file.split('/').at(-1)}.swift`), read(`Gaia/${file}.swift`));
  }
  writeFileSync(join(temporary, 'RunModels.swift'), read('Gaia/Models/Chat/RunModels.swift').split('enum UserEventPayloadMapper')[0] + sdk('Models/RunModels').split('struct NotificationChannelPreference:')[0]);
  for (const model of ['MessagePage', 'DeskModels', 'DeskMessageLink', 'ExactDate', 'InsightTimeZone', 'MailTrackingReview', 'RunInspection', 'TeamInspection', 'AgentTeam', 'ErrorResponse']) {
    writeFileSync(join(temporary, model + '.swift'), sdk('Models/' + model));
  }
  const desk = (file, start, end) => section(read('Gaia/Activity/Desk/' + file + '.swift'), start, end);
  writeFileSync(join(temporary, 'DeskReview.swift'),
    desk('DeskModel', 'import Foundation', '@MainActor\nfinal class DeskModel')
    + desk('DeskEditor', 'extension DeskInput', 'struct DeskEditor:')
    + desk('DeskLookup', 'struct DeskLookupRequest:', 'struct DeskLookup:')
    + desk('DeskReview', 'struct DeskConfirmation', 'struct DeskReview:')
    + desk('DeskReviewLinks', 'struct DeskReceipt:', 'struct DeskReviewLinks:')
    + 'enum DeskReviewLinks {\n' + desk('DeskReviewLinks', '    static func receipts', '    var body:') + '}\n');
  const integrationsView = read('Gaia/Views/Settings/IntegrationsView.swift');
  writeFileSync(join(temporary, 'IntegrationAccountOperations.swift'), 'import Foundation\n'
    + integrationsView.slice(integrationsView.indexOf('/// Account mutations'), integrationsView.indexOf('@MainActor\nfinal class IntegrationsViewModel:')));
  const integrationService = sdk('Models/GoogleIntegrationModels');
  writeFileSync(join(temporary, 'IntegrationCalendar.swift'), 'import Foundation\n'
    + integrationService.slice(integrationService.indexOf('struct IntegrationCalendar:'), integrationService.indexOf('struct IntegrationCalendarsResponse:')));
  writeFileSync(join(temporary, 'CompletedAnswer.swift'), read('Gaia/Components/Chat/AnswerHistory.swift').split('struct AnswerPart:')[0]);
  writeFileSync(join(temporary, 'ChatMessage.swift'), sdk('Models/ChatMessage') + read('Gaia/Models/Chat/ChatMessage.swift').replace('import PhotosUI', ''));
  writeFileSync(join(temporary, 'RunsService.swift'), service);
  writeFileSync(join(temporary, 'RunEvent.swift'), sdk('Models/RunEvent'));
  writeFileSync(join(temporary, 'RunsClient.swift'), sdk('Clients/RunsClient').replace('defer { bytes.task.cancel() }', ''));
  writeFileSync(join(temporary, 'SubagentModels.swift'), sdk('Models/SubagentModels') + read('Gaia/Models/Chat/SubagentModels.swift'));
  writeFileSync(join(temporary, 'SubagentActivityModel.swift'), read('Gaia/ViewModels/Chat/SubagentActivityModel.swift').replace('import Combine', ''));
  writeFileSync(join(temporary, 'native', 'SubagentActivityModel.swift'), read('Gaia/ViewModels/Chat/SubagentActivityModel.swift'));
  const subagentService = read('Gaia/Services/Chat/SubagentsService.swift');
  writeFileSync(join(temporary, 'SubagentServiceShim.swift'), subagentService.slice(0, subagentService.indexOf('final class SubagentsService:')));
  for (const path of ['HTTPMethod', 'Models/NetworkError', 'Contract/Operations.generated']) {
    writeFileSync(join(temporary, path.split('/').at(-1) + '.swift'), sdk(path));
  }
  writeFileSync(join(temporary, 'GaiaOperation.swift'), sdk('Contract/GaiaOperation').split('extension GaiaClient')[0]);
  // Exercise the SDK create, model and history requests through the tests' URLProtocol fixtures.
  const conversations = sdk('Clients/ConversationsClient');
  writeFileSync(join(temporary, 'ConversationsClient.swift'), 'import Foundation\nimport FoundationNetworking\n'
    + section(conversations, 'class ConversationsClient:', '    func fetchConversationList()')
    + section(conversations, '    func createConversation(', '    func updateChatInstructions(')
    + section(conversations, '    func fetchMessages(', '    func setPin(')
    + section(conversations, '    func fetchMessagePage(', '    private func interactivePath(')
    + section(conversations, '    private func noCacheHeaders()', 'private struct UpdateConversationInstructionsRequest:'));
  writeFileSync(join(temporary, 'RunExperience.swift'), 'import Foundation\n'
    + section(read('Gaia/Components/Chat/RunExperience.swift'), 'struct RunAccountScope:', 'struct VisibleRunObservation:'));
  writeFileSync(join(temporary, 'VoiceTaskReview.swift'), read('Gaia/ViewModels/Realtime/VoiceTaskReview.swift').replace('import Combine', ''));
  writeFileSync(join(temporary, 'VoiceApprovalDecisionStore.swift'), read('Gaia/Services/Voice/VoiceApprovalDecisionStore.swift'));
  writeFileSync(join(temporary, 'VoiceAudioFrame.swift'), sdk('Models/VoiceProtocolError') + read('Gaia/Utilities/Networking/VoiceAudioFrame.swift'));
  // Retain the attachment limits, review decisions and upload preparation used by ChatViewModel.
  // The Apple picker, AVFoundation import and CryptoKit upload transport stay in the native tests.
  writeFileSync(join(temporary, 'MediaResultProjections.swift'), 'import Foundation\n'
    + section(sdk('Models/MediaGeneration'), 'enum VideoResultProjection {')
    + section(sdk('Models/MusicGeneration'), 'enum MusicResultProjection {'));
  const clips = read('Gaia/Models/Chat/ChatMediaAttachment.swift');
  const uploads = sdk('Clients/MediaUploads');
  const videos = sdk('Clients/MediaClient');
  const live = read('Gaia/Services/Voice/LiveVoiceSession.swift');
  writeFileSync(join(temporary, 'ChatVideoReview.swift'), read('Gaia/Models/Chat/ChatVideoReview.swift'));
  writeFileSync(join(temporary, 'ChatMediaAttachment.swift'), 'import Foundation\n'
    + section(clips, 'struct ChatAttachmentLimits', '    func preparePreview()')
      .replace(section(clips, '        var fileTypes:', '\n    }'), '')
    + '    static func read(_ url: URL, kind: Kind, uploadLimit: Int? = nil) async throws -> Self { fatalError("Native media import") }\n}\n'
    + section(clips, 'enum AudioOnlyWebM {'));
  writeFileSync(join(temporary, 'PreparedUploads.swift'), 'import Foundation\n'
    + section(uploads, 'final class PreparedMediaUpload:', '    private struct Manifest:') + '}\n'
    + section(videos, 'final class PreparedVideoUpload:'));
  writeFileSync(join(temporary, 'ActivityCallPolicy.swift'), section(live, 'enum ActivityCallPolicy {', 'struct VoiceConversationPolicy'));
  for (const file of ['Models/Chat/RunStatusPresentation', 'ViewModels/Chat/ConversationRunsViewModel', 'Utilities/App/SettingsManager']) {
    writeFileSync(join(temporary, `${file.split('/').at(-1)}.swift`), read(`Gaia/${file}.swift`).replace('import Combine', ''));
  }
  let model = read('Gaia/ViewModels/Chat/ChatViewModel.swift').replace('import PhotosUI', 'import FoundationNetworking').replace('import Combine', '');
  model = model.replace(/ {8}self.audioService.\$isPlaying\n {12}\.receive\(on: RunLoop.main\)\n {12}\.assign\(to: &\$isPlayingAudio\)/, '');
  assert(!model.includes('URLSession.shared.data(from: url)'));
  assert(!model.includes('OriginalNativeImage.download('));
  assert(row.includes('OriginalNativeImage.download(url: url'));
  // Apple image decoding is behind canImport(UIKit); this runner validates orchestration only.
  writeFileSync(join(temporary, 'ChatViewModel.swift'), model);
  for (const file of ['Chat/Chat', 'Chat/LocalConversationActivity', 'Content/Assistant', 'Content/Model', 'Realtime/Voice']) {
    const modelName = file.split('/').at(-1);
    const appExtension = file.endsWith('/Model') ? read('Gaia/Models/Content/Model.swift') : '';
    const source = file.endsWith('LocalConversationActivity')
      ? read(`Gaia/Models/${file}.swift`)
      : sdk('Models/' + modelName) + appExtension;
    writeFileSync(join(temporary, `${modelName}.swift`), source.replace('import SwiftUI', ''));
  }
  writeFileSync(join(temporary, 'PlatformShims.swift'), `import Foundation
import FoundationNetworking
protocol ObservableObject: AnyObject {}
extension ObservableObject { var objectWillChange: Observation { Observation() } }
struct Observation { func send() {} }
struct PhotosPickerItem {
 func loadTransferable(type: Data.Type) async throws -> Data? { fatalError("Native image import") }
}
struct OAuthCredentialState {
 static let shared = OAuthCredentialState()
 let currentAuthority = UUID()
}
enum ServerProfile { static let current = 0 }
extension Notification.Name {
 static let gaiaSessionEnding = Notification.Name("gaia.session.ending")
 static let gaiaAuthorizationChanged = Notification.Name("gaia.authorization.changed")
}
// The tests observe one matching value (including the current one) on the main actor.
@propertyWrapper final class Published<Value> {
 var wrappedValue: Value { didSet { receive?(wrappedValue) } }
 var projectedValue: Published { self }
 private var receive: ((Value) -> Void)?
 init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
 func first(where matches: @escaping (Value) -> Bool) -> First { First(source: self, matches: matches) }
 struct First {
   let source: Published
   let matches: (Value) -> Bool
   func sink(_ consume: @escaping (Value) -> Void) -> First {
     source.receive = { [weak source, matches] value in
       if matches(value) { source?.receive = nil; consume(value) }
     }
     source.receive?(source.wrappedValue)
     return self
   }
   func cancel() { source.receive = nil }
 }
}
final class UIImage: Equatable {
    init() {}
    init?(data: Data) { return nil }
    static func == (lhs: UIImage, rhs: UIImage) -> Bool { lhs === rhs }
    func jpegData(compressionQuality: Double) -> Data? { nil }
}
final class AudioService { static let shared = AudioService(); func playAudio(from: Data) {}; func stopAudio() {} }
@MainActor enum VoiceSessionManager { static var hasActiveCall = false }
@MainActor final class VoiceRecordingPlayer { static func stopCurrent() {} }
enum AppConfig { static let accountStoragePrefix: String? = "portable." }
struct ComputerInventory { var defaultComputerId: String?; var conversationComputerId: String?; var computers: [ExecutionComputer] }
struct ExecutionComputer { let id: String; let name: String; let selectable: Bool }
struct ComputerSelectionIssue { let computer: ExecutionComputer? }
final class ComputersService {
 func inventory(conversation: String?) async throws -> ComputerInventory { fatalError("Not exercised") }
 func preference(_ id: String?, conversation: String?) async throws {}
 func checkAuthority() throws {}
}
final class ToolService { func listTools() async throws -> [ToolInfo] { [] } }
struct ServiceBundle {
 var toolService: ToolService? { nil }
 var computers: ComputersService? { nil }
 let runsService: RunsService; let authService: AuthService; let speechService: SpeechService
 let conversationService: ConversationService; let messageService: MessageService; let assistantService: AssistantService
 let modelService: ModelService; let mediaLibraryService: MediaLibraryService
}
final class ModelService {
 func fetchModels() async throws -> [IdentifiableModel] { [] }
 func fetchImageModels() async throws -> [IdentifiableModel] { [] }
}
final class MediaLibraryService {
 @MainActor lazy var modelPreferences = ChatModelPreferences()
 struct Receipt { let id: String }
 func uploadMedia(_ upload: PreparedMediaUpload, partBytes: Int, progress: @escaping @Sendable (PreparedMediaUpload.Progress) async -> Void) async throws -> Receipt { fatalError("Native media upload") }
 func uploadVideo(_ upload: PreparedVideoUpload) async throws -> Receipt { fatalError("Native video upload") }
 func editingCapabilities() async throws -> NativeImageEditingCapabilities { throw NSError(domain: "Portable image discovery fixture", code: 503) }
}
final class AuthService {}
final class SpeechService { func fetchSpeech(from: String, voiceName: String, platform: String) async throws -> Data { fatalError("Not exercised") } }
extension String { init(localized key: String) { self = key } }
typealias ConversationService = ConversationsClient
typealias MessageService = ConversationsClient
final class AssistantService {
 func getAssistants() async throws -> [Assistant] { fatalError("Not exercised") }
 func getAssistant(id: String) async throws -> Assistant { fatalError("Not exercised") }
}
final class APIClient: GaiaClient {}
class GaiaClient {
 func captureSession() -> (() throws -> Void)? { nil }
 let authorizationGeneration = UUID()
 func approvalDecisionScope() async throws -> VoiceApprovalDecisionScope { throw VoiceProtocolError.incompatible }
 let requestHandler: ((URLRequest) throws -> (Int, Data))?
 init(requestHandler: ((URLRequest) throws -> (Int, Data))? = nil) { self.requestHandler = requestHandler }
 var conversations: ConversationsClient { ConversationsClient(apiClient: self) }
 private var fixture: (URL, URLSession, (URL) -> String?)?
 init(endpoint: URL, session: URLSession, bearerToken: @escaping (URL) -> String?) {
   requestHandler = nil
   fixture = (endpoint, session, bearerToken)
 }
 func encode<P: Encodable>(_ payload: P) throws -> Data { try JSONEncoder().encode(payload) }
 func perform(_ op: GaiaOperation, headers: [String: String], body: Data) async throws -> (Data, URLResponse) {
   try await rawResponse(op.path, method: op.method, headers: headers, body: body)
 }
 func rawResponse(_ path: String, method: HTTPMethod = .GET, queryItems: [URLQueryItem] = [],
                  headers: [String: String] = [:], body: Data? = nil) async throws -> (Data, URLResponse) {
   guard let (endpoint, session, bearerToken) = fixture else {
     precondition(method == .GET && body == nil, "Run discovery only supports GET")
     return try performRequest(path, queryItems: queryItems, headers: headers)
   }
   var url = URLComponents(string: endpoint.absoluteString + path)!
   if !queryItems.isEmpty { url.queryItems = queryItems }
   var request = URLRequest(url: url.url!)
   request.httpMethod = method.rawValue
   request.httpBody = body
   request.allHTTPHeaderFields = headers
   if let token = bearerToken(url.url!) { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
   let (data, response) = try await session.data(for: request)
   guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { throw NetworkError.invalidResponse }
   return (data, http)
 }
 func requestJSON<T: Decodable>(_ path: String, queryItems: [URLQueryItem] = [], headers: [String: String] = [:]) async throws -> T {
   let (data, _) = try await rawResponse(path, queryItems: queryItems, headers: headers)
   return try JSONDecoder().decode(T.self, from: data)
 }
 private func performRequest(_ path: String, queryItems: [URLQueryItem] = [], headers: [String: String] = [:]) throws -> (Data, HTTPURLResponse) {
   var url = URLComponents(string: "https://example.invalid/api/v1" + path)!
   url.queryItems = queryItems
   var request = URLRequest(url: url.url!)
   request.httpMethod = "GET"
   for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
   guard let requestHandler else { fatalError("Not exercised") }
   let (status, data) = try requestHandler(request)
   guard (200...299).contains(status) else { throw NSError(domain: "HTTP", code: status) }
   return (data, HTTPURLResponse(url: url.url!, statusCode: status, httpVersion: nil, headerFields: [:])!)
 }
 func requestVoid<P: Encodable>(_ path: String, method: HTTPMethod, payload: P) async throws { fatalError("Not exercised") }
 func requestJSON<P: Encodable, T: Decodable>(_ path: String, method: HTTPMethod, payload: P, headers: [String: String] = [:]) async throws -> T {
   let (data, _) = try await rawResponse(path, method: method, headers: headers, body: encode(payload))
   return try JSONDecoder().decode(T.self, from: data)
 }
 func request(_ path: String) async throws -> (Data, HTTPURLResponse) { try performRequest(path) }
 func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T { try JSONDecoder().decode(type, from: data) }
 func openStream(_ path: String, queryItems: [URLQueryItem], headers: [String: String]) async throws -> (AsyncThrowingStream<UInt8, Error>, HTTPURLResponse) {
   let (data, response) = try performRequest(path, queryItems: queryItems, headers: headers)
   return (AsyncThrowingStream { continuation in
       for byte in data { continuation.yield(byte) }
       continuation.finish()
   }, response)
 }
}
`);
  const nativeTests = read('GaiaTests/ToolStatusTests.swift');
  let tests = nativeTests.replace('@testable import Gaia', 'typealias ConfiguredServerTestCase = XCTestCase')
    + '\n' + section(nativeTests, 'private final class RunDiscoveryURLProtocol:', '\n#endif');
  // Keep native-only tests visible in the count. Xcode runs their original implementations.
  for (const name of [
    'testOtherServerAndAccountReceiptsDoNotHideAnAuthoritativePendingApproval',
    'testFileBatchImportIsAtomicWhenAnItemIsInvalidOrTheCountIsExceeded',
    'testM4AFileImportPreservesOriginalBytesAndRejectsItAsVideo',
    'testCombinedPhotoBudgetBlocksRunWithoutConsumingTheDraft',
    'testPhotoPickerImageDeclaresItsEncodedFormat',
  ]) {
    const body = section(tests, '    func ' + name + '()', '\n    }');
    assert(body.includes('throws {'), 'Expected a throwing native test: ' + name);
    tests = tests.replace(body, body.split('throws {')[0] + 'throws {\n        throw XCTSkip("Requires native Keychain, AVFoundation or UIKit")');
  }
  const integrationTests = read('GaiaTests/GoogleIntegrationTests.swift');
  const operationStart = integrationTests.indexOf('@MainActor\nfinal class IntegrationAccountOperationTests:');
  const operationEnd = integrationTests.indexOf('\n#if canImport(UIKit)', operationStart);
  assert(operationStart >= 0 && operationEnd > operationStart, 'Shared account operation tests must have a bounded source section');
  const operationCases = integrationTests.slice(operationStart, operationEnd);
  const calendarCases = 'final class CalendarApprovalContractTests: XCTestCase {\n'
    + integrationTests.slice(integrationTests.indexOf('    func testCalendarSafetyReview'), integrationTests.indexOf('    func testGmailSendReview')) + '}\n'
    + integrationTests.slice(integrationTests.indexOf('final class CalendarApprovalScopeTests:'));
  const voiceTests = read('GaiaTests/LiveVoiceTaskTests.swift').replace('@testable import Gaia', '');
  writeFileSync(join(temporary, 'native', 'ToolStatusTests.swift'), nativeTests);
  const contractSection = tests.slice(0, tests.indexOf('@MainActor\nfinal class ToolStatusViewModelTests'));
  const stateSection = tests.slice(tests.indexOf('final class ToolStatusViewModelTests'), tests.indexOf('private func waitingModel'));
  const serviceSection = tests.slice(tests.indexOf('final class RunDiscoveryServiceTests'), tests.indexOf('private func makeService'));
  const methods = source => [...source.matchAll(/func (test\w+)\(/g)].map(match => match[1]);
  const calendarContracts = methods(calendarCases.slice(0, calendarCases.indexOf('final class CalendarApprovalScopeTests:')));
  const formStart = calendarCases.indexOf('final class IntegrationAccountFormTests:');
  assert(formStart > 0, 'Retained account form tests must remain part of the portable checks');
  const calendarScopes = methods(calendarCases.slice(calendarCases.indexOf('final class CalendarApprovalScopeTests:'), formStart));
  const editorStart = calendarCases.indexOf('final class DeskEditorReviewTests:');
  const voiceStart = voiceTests.indexOf('@MainActor final class LiveVoiceTaskTests:');
  assert(editorStart > formStart && voiceStart > 0, 'Expected separate Desk test classes');
  const formMethods = methods(calendarCases.slice(formStart, editorStart));
  const editorMethods = methods(calendarCases.slice(editorStart));
  const presentationMethods = methods(voiceTests.slice(0, voiceStart));
  const voiceMethods = methods(voiceTests.slice(voiceStart));
  assert(editorMethods.length && presentationMethods.length, 'Expected portable Desk editor and presentation tests');
  // Keep UIKit-gated methods in the source, but register only the operations available to Linux XCTest.
  const operationMethods = methods(operationCases.replace(/#if canImport\(UIKit\)[\s\S]*?#endif/g, ''));
  const runStatusTests = read('GaiaTests/RunStatusTests.swift').replace('@testable import Gaia', '');
  writeFileSync(join(temporary, 'native', 'RunStatusTests.swift'), runStatusTests);
  const statusPolicies = methods(runStatusTests.slice(0, runStatusTests.indexOf('@MainActor')));
  const statusMetadata = methods(runStatusTests.slice(runStatusTests.indexOf('final class ConversationRunsTests'), runStatusTests.indexOf('private enum StatusTestError')));
  const contracts = methods(contractSection);
  const states = methods(stateSection);
  const discovery = methods(serviceSection);
  // Run the exact Run-entry/group presentation XCTest cases with the actual activity model.
  // The service above is explicitly substituted; Apple UI/networking remain native gates.
  const subagentTests = read('GaiaTests/SubagentTests.swift');
  writeFileSync(join(temporary, 'native', 'SubagentTests.swift'), subagentTests);
  const inspectionCases = subagentTests.slice(subagentTests.indexOf('@MainActor final class SubagentStateTests:'), subagentTests.indexOf('    func testActiveParentDiscoversFirstWorkerAfterAnInitiallyEmptyPoll'))
    + subagentTests.slice(subagentTests.indexOf('    func testOverviewTakesPollingOwnershipAndRetainsOtherParentsUntilScopeReset()'), subagentTests.indexOf('    func testChildInspectionKeepsTheInlineCallOwnerUntilActualChatDeparture()')) + '}';
  const inspectionMethods = methods(inspectionCases);
  assert(inspectionMethods.length >= 20, 'Expected the full portable subagent inspection suite');
  const nameCases = subagentTests.slice(subagentTests.indexOf('final class SubagentNameTests:'), subagentTests.indexOf('final class SubagentApprovalPresentationTests:'));
  const nameMethods = methods(nameCases);
  assert(nameMethods.length >= 11, 'Expected the full subagent naming suite');
  const groupCases = subagentTests.slice(subagentTests.indexOf('@MainActor final class SubagentAcknowledgmentStateTests:'), subagentTests.indexOf('@MainActor final class SubagentStateTests:'));
  const groupMethods = methods(groupCases);
  assert(groupMethods.length >= 4, 'Expected the full subagent acknowledgment suite');
  writeFileSync(join(temporary, 'SubagentTestService.swift'), 'import Foundation\n' + subagentTests.slice(subagentTests.indexOf('private final class SubagentTestService:'), subagentTests.indexOf('private func subagentTestClient()')).replace('private final class SubagentTestService:', 'final class SubagentTestService:'));
  const approvalCases = subagentTests.slice(subagentTests.indexOf('final class SubagentApprovalPresentationTests:'), subagentTests.indexOf('@MainActor final class SubagentAcknowledgmentStateTests:'));
  const approvalMethods = methods(approvalCases);
  assert.equal(approvalMethods.length, 2);
  const contractCases = contracts.map(name => {
    const method = `ToolStatusMergeTests.${name}`;
    const reference = contractSection.includes(`@MainActor func ${name}(`) ? `asyncTest(${method})` : method;
    return `("${name}", ${reference})`;
  });
  function casesFor(suite, names, isAsync = false) {
    return names.map(name => {
      const method = `${suite}.${name}`;
      const reference = isAsync ? `asyncTest(${method})` : method;
      return `("${name}", ${reference})`;
    });
  }
  const suites = [
    casesFor('DeskEditorReviewTests', editorMethods),
    casesFor('DeskReviewPresentationTests', presentationMethods, true),
    casesFor('IntegrationAccountFormTests', formMethods, true),
    casesFor('IntegrationAccountOperationTests', operationMethods, true),
    casesFor('CalendarApprovalContractTests', calendarContracts),
    casesFor('CalendarApprovalScopeTests', calendarScopes),
    casesFor('SubagentNameTests', nameMethods),
    contractCases,
    casesFor('ToolStatusViewModelTests', states, true),
    casesFor('RunDiscoveryServiceTests', discovery, true),
    casesFor('LiveVoiceTaskTests', voiceMethods, true),
    casesFor('RunStatusPresentationTests', statusPolicies),
    casesFor('ConversationRunsTests', statusMetadata, true),
    casesFor('SubagentStateTests', inspectionMethods, true),
    casesFor('SubagentAcknowledgmentStateTests', groupMethods, true),
    casesFor('SubagentApprovalPresentationTests', approvalMethods),
  ];
  const registrations = suites.map(cases => `testCase([${cases.join(',')}])`);
  // Only the Run status suites above are registered here. Keep the separate Watcher editor tests in the native parse.
  const runSuites = section(runStatusTests, 'import XCTest', 'final class WatcherArgumentValidationTests:');
  const testSource = [tests, voiceTests, runSuites, inspectionCases, approvalCases, groupCases, nameCases, calendarCases, operationCases].join('\n');
  writeFileSync(join(temporary, 'main.swift'), `${testSource}\nXCTMain([\n    ${registrations.join(',\n    ')}])\n`);
  // Docker Desktop can stall swift-corelibs XCTest with many CPUs; keep affinity optional.
  const cpuSet = process.env.GAIA_PORTABLE_CPUSET;
  const result = spawnSync(docker, ['run', '--rm', '--network', 'none', ...(cpuSet ? ['--cpuset-cpus', cpuSet] : []), '--mount', `type=bind,source=${temporary},target=/checks,readonly`, 'swift:6.1.3-noble', 'bash', '-lc', 'swiftc -frontend -parse /checks/native/*.swift && swiftc -swift-version 5 /checks/*.swift -o /tmp/tool-status-tests && /tmp/tool-status-tests'], { stdio: 'inherit' });
  assert.equal(result.status, 0, 'Portable tool-status tests failed');
  console.log(`PASS: ${editorMethods.length + presentationMethods.length} Desk editor and review, ${formMethods.length} retained account form, ${operationMethods.length} shared account operation, ${calendarContracts.length} Calendar contract and ${calendarScopes.length} Calendar scope, ${contracts.length} merge/policy, ${states.length} view-model, ${discovery.length} Run service, ${voiceMethods.length} Live task/provenance, ${statusPolicies.length} Run status/policy/preference, ${statusMetadata.length} metadata lifecycle, ${inspectionMethods.length} subagent Run inspection, ${groupMethods.length} group acknowledgment and ${approvalMethods.length} subagent approval presentation and ${nameMethods.length} subagent name tests. Changed Swift sources parsed; RunsService typechecked. Run service tests exercise the actual SSE reconnect/recovery loop with a portable HTTP/byte-stream shim; Apple UI/media and native authenticated network transport remain untested.`);
} finally {
  rmSync(temporary, { recursive: true, force: true });
}
