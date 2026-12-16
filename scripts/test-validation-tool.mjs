import assert from 'node:assert/strict';
import { chmodSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { delimiter, join } from 'node:path';
import test from 'node:test';
import { validationTool } from './validation-tool.mjs';

const windows = process.platform === 'win32';
const binary = windows ? 'docker.exe' : 'docker';

function fixture(t, parent) {
  const dir = mkdtempSync(join(parent, '.gaia-tool-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(join(dir, binary), '', { mode: 0o700 });
  return dir;
}

test('skip relative, empty and checkout entries, preserve custom locations with spaces', t => {
  const local = fixture(t, import.meta.dirname);
  const safe = fixture(t, homedir());
  const bin = join(safe, 'custom bin');
  mkdirSync(bin);
  writeFileSync(join(bin, binary), '', { mode: 0o700 });
  assert.throws(() => validationTool('docker', ['', '.', local].join(delimiter)), /trusted absolute/);
  assert.equal(validationTool('docker', [local, bin, safe].join(delimiter)), join(bin, binary));
});

test('follow installed links and reject links into the checkout', t => {
  const safe = fixture(t, homedir());
  const local = fixture(t, import.meta.dirname);
  const link = join(safe, 'link');
  symlinkSync(local, link, 'junction');
  assert.throws(() => validationTool('docker', link), /trusted absolute/);
  const alias = join(safe, 'alias');
  const installed = fixture(t, homedir());
  symlinkSync(installed, alias, 'junction');
  assert.equal(validationTool('docker', alias), join(alias, binary));
});

test('keep the swift invocation name when it links to swift-driver', { skip: windows }, t => {
  const dir = fixture(t, homedir());
  writeFileSync(join(dir, 'swift-driver'), '', { mode: 0o700 });
  symlinkSync('swift-driver', join(dir, 'swift'));
  assert.equal(validationTool('swift', dir), join(dir, 'swift'));
});

test('reject non-executable files and world-writable directories', { skip: windows }, t => {
  const dir = fixture(t, homedir());
  chmodSync(join(dir, binary), 0o600);
  assert.throws(() => validationTool('docker', dir), /trusted absolute/);
  chmodSync(join(dir, binary), 0o700);
  const child = join(dir, 'bin');
  mkdirSync(child);
  writeFileSync(join(child, binary), '', { mode: 0o700 });
  chmodSync(child, 0o702);
  assert.throws(() => validationTool('docker', child), /trusted absolute/);
});
