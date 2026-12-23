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
assert(view.includes('ForEach(Array(messages.enumerated().dropFirst(startIndex)), id: \\.element.id)'));
assert(view.includes('RunStatusAnchors(messages: viewModel.messages'));
assert(view.includes('conversationRuns.suspend()'));
const disappear = view.slice(view.indexOf('private func handleChatDisappear()'), view.indexOf('private func handleConversationLatestSequenceChange'));
assert(disappear.includes('conversationRuns.suspend()') && disappear.includes('guard !ChatInspectionNavigation.preservesCall'));
assert(disappear.indexOf('conversationRuns.suspend()') < disappear.indexOf('guard !ChatInspectionNavigation.preservesCall'));
for (const file of ['RunStatusPresentation', 'ConversationRunsViewModel', 'RunStatusRow', 'RunStatusTests']) {
  assert.equal((project.match(new RegExp(`${file}\\.swift in Sources`, 'g')) ?? []).length, 2);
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
  for (const model of ['MessagePage', 'DeskModels', 'DeskMessageLink', 'ExactDate', 'InsightTimeZone', 'MailTrackingReview']) {
    writeFileSync(join(temporary, model + '.swift'), sdk('Models/' + model));
  }
  const desk = (file, start, end) => {
    const text = read('Gaia/Activity/Desk/' + file + '.swift');
    const from = text.indexOf(start), to = text.indexOf(end, from);
    assert(from >= 0 && to > from, 'Missing portable Desk section in ' + file);
    return text.slice(from, to);
  };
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
  writeFileSync(join(temporary, 'NetworkError.swift'), sdk('Models/NetworkError'));
  writeFileSync(join(temporary, 'VoiceTaskReview.swift'), read('Gaia/ViewModels/Realtime/VoiceTaskReview.swift').replace('import Combine', ''));
  writeFileSync(join(temporary, 'VoiceApprovalDecisionStore.swift'), read('Gaia/Services/Voice/VoiceApprovalDecisionStore.swift'));
  writeFileSync(join(temporary, 'VoiceAudioFrame.swift'), sdk('Models/VoiceProtocolError') + read('Gaia/Utilities/Networking/VoiceAudioFrame.swift'));
  for (const file of ['Models/Chat/RunStatusPresentation', 'ViewModels/Chat/ConversationRunsViewModel', 'Utilities/App/SettingsManager']) {
    writeFileSync(join(temporary, `${file.split('/').at(-1)}.swift`), read(`Gaia/${file}.swift`).replace('import Combine', ''));
  }
  let model = read('Gaia/ViewModels/Chat/ChatViewModel.swift').replace('import PhotosUI', 'import FoundationNetworking').replace('import Combine', '');
  model = model.replace(/        self.audioService.\$isPlaying\n            \.receive\(on: RunLoop.main\)\n            \.assign\(to: &\$isPlayingAudio\)/, '');
  assert(!model.includes('URLSession.shared.data(from: url)'));
  assert(!model.includes('OriginalNativeImage.download('));
  assert(row.includes('OriginalNativeImage.download(url: url'));
  // Apple image decoding is behind canImport(UIKit); this runner validates orchestration only.
  writeFileSync(join(temporary, 'ChatViewModel.swift'), model);
  for (const file of ['Chat/Chat', 'Chat/LocalConversationActivity', 'Content/Assistant', 'Content/Model', 'Realtime/Voice']) {
    writeFileSync(join(temporary, `${file.split('/').at(-1)}.swift`), (file.endsWith('LocalConversationActivity') ? read(`Gaia/Models/${file}.swift`) : sdk('Models/' + file.split('/').at(-1)) + (file.endsWith('/Model') ? read('Gaia/Models/Content/Model.swift') : '')).replace('import SwiftUI', ''));
  }
  writeFileSync(join(temporary, 'PlatformShims.swift'), `import Foundation
import FoundationNetworking
protocol ObservableObject: AnyObject {}
extension Notification.Name {
 static let gaiaSessionEnding = Notification.Name("gaia.session.ending")
 static let gaiaAuthorizationChanged = Notification.Name("gaia.authorization.changed")
}
@propertyWrapper struct Published<Value> { var wrappedValue: Value; init(wrappedValue: Value) { self.wrappedValue = wrappedValue } }
final class UIImage: Equatable {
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
final class MediaLibraryService { func editingCapabilities() async throws -> NativeImageEditingCapabilities { throw NSError(domain: "Portable image discovery fixture", code: 503) } }
final class AuthService {}
final class SpeechService { func fetchSpeech(from: String, voiceName: String, platform: String) async throws -> Data { fatalError("Not exercised") } }
extension String { init(localized key: String) { self = key } }
final class ConversationsClient {
 func updateChatModel(chatId: String, model: String) async throws { fatalError("Not exercised") }
 func createConversation(title: String, model: String, instructions: String?, assistantId: String?, fresh: Bool? = nil, workUpdates: WorkUpdates? = nil, delegation: DelegationSettings? = nil) async throws -> Chat { fatalError("Not exercised") }
 func fetchChat(chatId: String) async throws -> Chat { fatalError("Not exercised") }
}
typealias ConversationService = ConversationsClient
typealias MessageService = ConversationsClient
extension ConversationsClient {
 func fetchMessages(chatId: String, includeIntermediate: Bool = false) async throws -> [Message] { fatalError("Not exercised") }
 func fetchMessagePage(chatId: String, anchor: MessagePageAnchor, includeIntermediate: Bool = false) async throws -> MessagePage { fatalError("Not exercised") }
}
final class AssistantService {
 func getAssistants() async throws -> [Assistant] { fatalError("Not exercised") }
 func getAssistant(id: String) async throws -> Assistant { fatalError("Not exercised") }
}
struct ErrorResponse: Error { let error: String }
enum HTTPMethod { case GET, POST }
final class APIClient: GaiaClient {}
class GaiaClient {
 func captureSession() -> (() throws -> Void)? { nil }
 let authorizationGeneration = UUID()
 func approvalDecisionScope() async throws -> VoiceApprovalDecisionScope { throw VoiceProtocolError.incompatible }
 let requestHandler: ((URLRequest) throws -> (Int, Data))?
 init(requestHandler: ((URLRequest) throws -> (Int, Data))? = nil) { self.requestHandler = requestHandler }
 func requestJSON<T: Decodable>(_ path: String) async throws -> T { try await requestJSON(path, queryItems: []) }
 func requestJSON<T: Decodable>(_ path: String, queryItems: [URLQueryItem]) async throws -> T {
   let (data, _) = try performRequest(path, queryItems: queryItems)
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
 func requestJSON<P: Encodable, T: Decodable>(_ path: String, method: HTTPMethod, payload: P, headers: [String: String] = [:]) async throws -> T { fatalError("Not exercised") }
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
  // This fixture has no system Keychain or server picker; Xcode runs this particular test in full.
  const tests = read('GaiaTests/ToolStatusTests.swift').replace('@testable import Gaia', 'typealias ConfiguredServerTestCase = XCTestCase')
    .replace(/(    func testOtherServerAndAccountReceiptsDoNotHideAnAuthoritativePendingApproval\(\) async throws \{)[\s\S]*?\n    \}/,
      '$1\n        throw XCTSkip("Uses the native Keychain and server profile")\n    }');
  const integrationTests = read('GaiaTests/GoogleIntegrationTests.swift');
  const operationStart = integrationTests.indexOf('@MainActor\nfinal class IntegrationAccountOperationTests:');
  const operationEnd = integrationTests.indexOf('\n#if canImport(UIKit)', operationStart);
  assert(operationStart >= 0 && operationEnd > operationStart, 'Shared account operation tests must have a bounded source section');
  const operationCases = integrationTests.slice(operationStart, operationEnd);
  const calendarCases = 'final class CalendarApprovalContractTests: XCTestCase {\n'
    + integrationTests.slice(integrationTests.indexOf('    func testCalendarSafetyReview'), integrationTests.indexOf('    func testGmailSendReview')) + '}\n'
    + integrationTests.slice(integrationTests.indexOf('final class CalendarApprovalScopeTests:'));
  const voiceTests = read('GaiaTests/LiveVoiceTaskTests.swift').replace('@testable import Gaia', '');
  writeFileSync(join(temporary, 'native', 'ToolStatusTests.swift'), tests);
  const contractSection = tests.slice(0, tests.indexOf('@MainActor\nfinal class ToolStatusViewModelTests'));
  const stateSection = tests.slice(tests.indexOf('final class ToolStatusViewModelTests'), tests.indexOf('private func waitingModel'));
  const serviceSection = tests.slice(tests.indexOf('final class RunDiscoveryServiceTests'), tests.indexOf('private func makeService'));
  const methods = section => [...section.matchAll(/func (test\w+)\(/g)].map(match => match[1]);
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
  writeFileSync(join(temporary, 'main.swift'), `${tests}\n${voiceTests}\n${runStatusTests}\n${inspectionCases}\n${approvalCases}\n${groupCases}\n${nameCases}\n${calendarCases}\n${operationCases}\nXCTMain([
    testCase([${editorMethods.map(name => `("${name}", DeskEditorReviewTests.${name})`).join(",")}]),
    testCase([${presentationMethods.map(name => `("${name}", asyncTest(DeskReviewPresentationTests.${name}))`).join(",")}]),
    testCase([${formMethods.map(name => `("${name}", asyncTest(IntegrationAccountFormTests.${name}))`).join(",")}]), testCase([${operationMethods.map(name => `("${name}", asyncTest(IntegrationAccountOperationTests.${name}))`).join(',')}]), testCase([${calendarContracts.map(name => `("${name}", CalendarApprovalContractTests.${name})`).join(',')}]), testCase([${calendarScopes.map(name => `("${name}", CalendarApprovalScopeTests.${name})`).join(',')}]), testCase([${nameMethods.map(name => `("${name}", SubagentNameTests.${name})`).join(',')}]), testCase([${contractCases.join(',')}]), testCase([${states.map(name => `("${name}", asyncTest(ToolStatusViewModelTests.${name}))`).join(',')}]), testCase([${discovery.map(name => `("${name}", asyncTest(RunDiscoveryServiceTests.${name}))`).join(',')}]), testCase([${voiceMethods.map(name => `("${name}", asyncTest(LiveVoiceTaskTests.${name}))`).join(',')}]), testCase([${statusPolicies.map(name => `("${name}", RunStatusPresentationTests.${name})`).join(',')}]), testCase([${statusMetadata.map(name => `("${name}", asyncTest(ConversationRunsTests.${name}))`).join(',')}]), testCase([${inspectionMethods.map(name => `("${name}", asyncTest(SubagentStateTests.${name}))`).join(',')}]), testCase([${groupMethods.map(name => `("${name}", asyncTest(SubagentAcknowledgmentStateTests.${name}))`).join(',')}]), testCase([${approvalMethods.map(name => `("${name}", SubagentApprovalPresentationTests.${name})`).join(',')}])])\n`);
  // Docker Desktop can stall swift-corelibs XCTest with many CPUs; keep affinity optional.
  const cpuSet = process.env.GAIA_PORTABLE_CPUSET;
  const result = spawnSync(docker, ['run', '--rm', '--network', 'none', ...(cpuSet ? ['--cpuset-cpus', cpuSet] : []), '--mount', `type=bind,source=${temporary},target=/checks,readonly`, 'swift:6.1.3-noble', 'bash', '-lc', 'swiftc -frontend -parse /checks/native/*.swift && swiftc -swift-version 5 /checks/*.swift -o /tmp/tool-status-tests && /tmp/tool-status-tests'], { stdio: 'inherit' });
  assert.equal(result.status, 0, 'Portable tool-status tests failed');
  console.log(`PASS: ${editorMethods.length + presentationMethods.length} Desk editor and review, ${formMethods.length} retained account form, ${operationMethods.length} shared account operation, ${calendarContracts.length} Calendar contract and ${calendarScopes.length} Calendar scope, ${contracts.length} merge/policy, ${states.length} view-model, ${discovery.length} Run service, ${voiceMethods.length} Live task/provenance, ${statusPolicies.length} Run status/policy/preference, ${statusMetadata.length} metadata lifecycle, ${inspectionMethods.length} subagent Run inspection, ${groupMethods.length} group acknowledgment and ${approvalMethods.length} subagent approval presentation and ${nameMethods.length} subagent name tests. Changed Swift sources parsed; RunsService typechecked. Run service tests exercise the actual SSE reconnect/recovery loop with a portable HTTP/byte-stream shim; Apple UI/media and native authenticated network transport remain untested.`);
} finally {
  rmSync(temporary, { recursive: true, force: true });
}
