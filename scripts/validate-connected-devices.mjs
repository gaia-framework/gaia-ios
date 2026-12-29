// Portable contract validation, not an iOS/Xcode build. Generated files remain in the OS temp directory.
import { readFileSync, writeFileSync, mkdtempSync, rmSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { validationTool } from './validation-tool.mjs';
import assert from 'node:assert/strict';

const docker = validationTool('docker');
const root = resolve(import.meta.dirname, '..');
const affinity = process.env.GAIA_PORTABLE_CPUSET ? ['--cpuset-cpus', process.env.GAIA_PORTABLE_CPUSET] : [];
const read = path => readFileSync(join(root, path), 'utf8').replaceAll('\r\n', '\n').replaceAll('import GaiaSDK\n', '');
// These files are compiled together as one temporary Linux test module.
const sdk = path => read('Sources/GaiaSDK/' + path + '.swift').replace(/\b(public|open) /g, '');
const temporary = mkdtempSync(join(tmpdir(), 'gaia-ios-contracts-'));
const models = ['ConnectedDeviceModels', 'DeviceRuleEffect', 'DeviceEnrollmentModels', 'RealtimeMediaModels'];
const project = read('gaia-ios.xcodeproj/project.pbxproj');
const newFiles = [ 'RealtimeMediaFleetViewModel', 'DeviceRuleEffectsEditor', 'DeviceEnrollmentView', 'RealtimeMediaFleetView', 'RealtimeMediaViewer'];
for (const name of newFiles) {
  assert.equal((project.match(new RegExp(String.raw`/\* ${name}\.swift in Sources \*/`, 'g')) ?? []).length, 2, `${name} must be compiled exactly once`);
  assert.equal((project.match(new RegExp(String.raw`path = ${name}\.swift;`, 'g')) ?? []).length, 1, `${name} must have a file reference`);
}
assert(project.includes('kind = exactVersion; version = 2.16.0;'));
assert(read('Gaia/Info.plist').includes('<key>NSLocalNetworkUsageDescription</key>'), 'LAN media needs a local-network privacy description');
const declarationIDs = [...project.matchAll(/^\t\t([A-F0-9]{24}) (?:\/\*.*?\*\/ )?= \{/gm)].map(match => match[1]);
assert.equal(new Set(declarationIDs).size, declarationIDs.length, 'Xcode object IDs must be unique');
const testSource = read('GaiaTests/GaiaTests.swift');
const contracts = testSource.slice(testSource.indexOf('final class ConnectedDeviceContractTests'), testSource.indexOf('@MainActor', testSource.indexOf('final class ConnectedDeviceContractTests')));
const fixtures = ['deviceJSON', 'sessionJSON', 'recordingJSON', 'analysisJSON', 'ruleJSON'].map(name => {
  const declarations = testSource.match(new RegExp(`^private let ${name} = .*`, 'gm')) ?? [];
  assert.equal(declarations.length, 1, `${name} must have one fixture declaration`);
  return declarations[0];
}).join('\n');
const methods = [...contracts.matchAll(/func (test\w+)\(\)/g)].map(match => match[1]);
// Keep later account/HTTP XCTest classes out of this portable Live-state harness.
const stateTests = testSource.match(/@MainActor\nfinal class RealtimeMediaStateTests[\s\S]*?(?=\n(?:@MainActor\n)?final class )/u)?.[0];
assert(stateTests, 'The portable Live-state XCTest class must have a following class boundary');
const fake = testSource.slice(testSource.indexOf('@MainActor\nprivate final class FakeRealtimeMediaService'), testSource.indexOf('private let deviceJSON'));
const stateMethods = [...stateTests.matchAll(/func (test\w+)\(\)/g)].map(match => match[1]);
assert(methods.length > 0 && stateMethods.length > 0, 'Both contract and Live state tests must be discovered');
try {
  const runModels = sdk('Models/RunModels');
  assert(runModels.includes('enum RunStatus:'));
  writeFileSync(join(temporary, 'JSONValue.swift'), runModels.split('enum RunStatus:')[0]);
  for (const name of models) writeFileSync(join(temporary, `${name}.swift`), sdk('Models/' + name));
  writeFileSync(join(temporary, 'RealtimeMediaServing.swift'), sdk('Clients/RealtimeMediaService').split('final class RealtimeMediaService:')[0]);
  writeFileSync(join(temporary, 'RealtimeMediaFleetViewModel.swift'), read('Gaia/ViewModels/Settings/RealtimeMediaFleetViewModel.swift').replace('import Combine', ''));
  const viewer = read('Gaia/Views/Settings/RealtimeMediaViewer.swift');
  writeFileSync(join(temporary, 'RealtimeMediaViewerPolicy.swift'), viewer.split('@MainActor\nfinal class RealtimeMediaViewerModel')[0].replace('import SwiftUI', '').replace('import LiveKit', ''));
  writeFileSync(join(temporary, 'ObservationShim.swift'), 'protocol ObservableObject: AnyObject {}\n@propertyWrapper struct Published<Value> { var wrappedValue: Value; init(wrappedValue: Value) { self.wrappedValue = wrappedValue } }\n');
  const contractCases = methods.map(name => `("${name}", ConnectedDeviceContractTests.${name})`);
  const stateCases = stateMethods.map(name => `("${name}", asyncTest(RealtimeMediaStateTests.${name}))`);
  writeFileSync(join(temporary, 'main.swift'), `import Foundation\nimport XCTest\n${contracts}\n${stateTests}\n${fake}\n${fixtures}\nprivate func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T { try JSONDecoder().decode(type, from: Data(json.utf8)) }\nXCTMain([testCase([${contractCases.join(',')}]), testCase([${stateCases.join(',')}])])\n`);
  const result = spawnSync(docker, ['run', '--rm', '--network', 'none', ...affinity, '--mount', `type=bind,source=${temporary},target=/checks,readonly`, 'swift:6.1.3-noble', 'bash', '-lc', 'swiftc /checks/*.swift -o /tmp/contracts && /tmp/contracts'], { stdio: 'inherit' });
  assert.equal(result.status, 0, 'Portable Swift contract tests failed');
  writeFileSync(join(temporary, 'ConnectedDevicesViewModel.swift'), read('Gaia/ViewModels/Settings/ConnectedDevicesViewModel.swift').replace('import Combine', ''));
  writeFileSync(join(temporary, 'ConnectedDeviceService.swift'), sdk('Clients/ConnectedDeviceService'));
  for (const path of ['HTTPMethod', 'Models/NetworkError', 'Contract/Operations.generated']) {
    writeFileSync(join(temporary, path.split('/').at(-1) + '.swift'), sdk(path));
  }
  writeFileSync(join(temporary, 'GaiaOperation.swift'), sdk('Contract/GaiaOperation').split('extension GaiaClient')[0]);
  writeFileSync(join(temporary, 'APITypecheckOnly.swift'), `import Foundation
struct ServiceBundle { let connectedDeviceService: ConnectedDeviceService }
final class GaiaClient {
 var apiRoot = "https://example.invalid/v1"
 func requestJSON<R: Decodable>(_ path: String, method: HTTPMethod = .GET, queryItems: [URLQueryItem] = []) async throws -> R { fatalError("Typecheck only") }
 func requestJSON<Q: Encodable, R: Decodable>(_ path: String, method: HTTPMethod, payload: Q) async throws -> R { fatalError("Typecheck only") }
 func request(_ path: String, method: HTTPMethod) async throws -> Data { fatalError("Typecheck only") }
}
`);
  const checked = spawnSync(docker, ['run', '--rm', '--network', 'none', ...affinity, '--mount', `type=bind,source=${temporary},target=/checks,readonly`, 'swift:6.1.3-noble', 'bash', '-lc', 'swiftc -typecheck /checks/*.swift'], { stdio: 'inherit' });
  assert.equal(checked.status, 0, 'Fleet view-model and device service typecheck failed');
  console.log(`PASS: ${methods.length} Swift contract and ${stateMethods.length} Live state tests; app registrations, SDK sources and pinned LiveKit version checked. State tests substitute only Combine observation storage, not orchestration logic. Native SwiftUI/Combine/LiveKit compilation is still required on macOS.`);
} finally {
  rmSync(temporary, { recursive: true, force: true });
}
