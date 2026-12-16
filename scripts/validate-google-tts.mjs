// Run the production speech policy and its XCTest suite without credentials or a provider request.
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { validationTool } from './validation-tool.mjs';

const root = resolve(import.meta.dirname, '..');
const directory = mkdtempSync(join(tmpdir(), 'gaia-google-tts-swift-'));
try {
  const sources = join(directory, 'Sources', 'SpeechPolicy');
  const tests = join(directory, 'Tests', 'SpeechPolicyTests');
  mkdirSync(sources, { recursive: true });
  mkdirSync(tests, { recursive: true });
  copyFileSync(join(root, 'Gaia/Services/Realtime/SpeechAudio.swift'), join(sources, 'SpeechAudio.swift'));
  copyFileSync(join(root, 'Sources/GaiaSDK/Models/SpeechModels.swift'), join(sources, 'SpeechModels.swift'));
  const suite = readFileSync(join(root, 'GaiaTests/SpeechAudioTests.swift'), 'utf8');
  writeFileSync(join(tests, 'SpeechAudioTests.swift'), suite.replaceAll('\r\n', '\n').replace('import GaiaSDK\n', '').replace('@testable import Gaia', '@testable import SpeechPolicy'));
  writeFileSync(join(directory, 'Package.swift'), `// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "SpeechPolicy", targets: [
    .target(name: "SpeechPolicy"),
    .testTarget(name: "SpeechPolicyTests", dependencies: ["SpeechPolicy"])
])
`);
  const command = process.platform === 'darwin'
    ? ['swift', ['test', '--package-path', directory]]
    : ['docker', ['run', '--rm', '--network', 'none', '--mount', `type=bind,source=${directory},target=/checks,readonly`, 'swift:6.1.3-noble', 'swift', 'test', '--package-path', '/checks', '--scratch-path', '/build']];
  const result = spawnSync(validationTool(command[0]), command[1], { stdio: 'inherit' });
  if (result.error) throw result.error;
  process.exitCode = result.status ?? 1;
} finally {
  rmSync(directory, { recursive: true, force: true });
}
