import {readFileSync,writeFileSync,mkdtempSync} from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';
import { validationTool } from './validation-tool.mjs';
import assert from 'node:assert/strict';
const docker = validationTool('docker');
const root=resolve(import.meta.dirname,'..'); const directory=mkdtempSync(join(tmpdir(),'gaia-swift-auth-'));
const swift=file=>readFileSync(join(root,file),'utf8').replaceAll('\r\n','\n').replace('import GaiaSDK\n','');
for(const file of ['Gaia/Utilities/Auth/OAuthCredentialState.swift','Sources/GaiaSDK/Models/TokenResponse.swift'])writeFileSync(join(directory,file.split('/').at(-1)),swift(file));
const source=swift('GaiaTests/OAuthCredentialStateTests.swift').replace('@testable import Gaia','');
// Browser-return and discovery cases use AuthenticationServices and run in the native suite.
const protectedCase = source.slice(source.indexOf('    func testProtectedReauthentication'), source.indexOf('    func testAccountAccessReturn'));
const test = source.slice(0, source.indexOf('    func testAccountLinkError')) + protectedCase + source.slice(source.indexOf('    func testLateRefresh'));
writeFileSync(join(directory,'NetworkError.swift'),readFileSync(join(root,'Sources/GaiaSDK/Models/NetworkError.swift')));
writeFileSync(join(directory,'JWTUtility.swift'), `import Foundation
// The portable store harness reads a subject from its own unsigned fixture tokens.
enum JWTUtility {
 static func decodePayload(_ token: String) -> [String: Any]? {
  let pieces = token.split(separator: ".", omittingEmptySubsequences: false)
  guard pieces.count == 3 else { return nil }
  var value = pieces[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
  value += String(repeating: "=", count: (4 - value.count % 4) % 4)
  guard let data = Data(base64Encoded: value) else { return nil }
  return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
 }
}
`);
const names=[...test.matchAll(/    func (test\w+)\(/g)].map(match=>match[1]);
writeFileSync(join(directory,'main.swift'),test+'\nXCTMain([testCase(['+names.map(name=>'("'+name+'", OAuthCredentialStateTests.'+name+')').join(',')+'])])\n');
const result=spawnSync(docker,['run','--rm','--network','none','--mount','type=bind,source='+directory+',target=/checks,readonly','swift:6.1.3-noble','bash','-lc','swiftc -swift-version 5 /checks/*.swift -o /tmp/auth-tests && /tmp/auth-tests'],{stdio:'inherit'});
assert.equal(result.status,0);console.log('Portable credential authority checks passed. Apple Keychain and socket renewal require native validation.');

// Typecheck the actual refresh coordinator with portable HTTP and storage adapters.
const auth=swift('Gaia/Services/Account/AuthService.swift');
const begin=auth.indexOf('private actor OAuthRefreshCoordinator {');
const finish=auth.indexOf('\n}\n',begin)+3;
assert(begin>=0&&finish>begin);
writeFileSync(join(directory,'RefreshCoordinator.swift'),'import Foundation\nimport FoundationNetworking\n'+auth.slice(begin,finish).replace('private actor','actor')+'\nextension OAuthCredentialState { static let shared = OAuthCredentialState(read: { _ in nil }, write: { _, _ in true }, remove: { _ in }) }\nenum OAuthRefreshError: Error { case invalidGrant }\n');
writeFileSync(join(directory,'NetworkError.swift'),readFileSync(join(root,'Sources/GaiaSDK/Models/NetworkError.swift')));
const checked=spawnSync(docker,['run','--rm','--network','none','--mount','type=bind,source='+directory+',target=/checks,readonly','swift:6.1.3-noble','bash','-lc','swiftc -swift-version 5 -typecheck /checks/*.swift'],{stdio:'inherit'});
assert.equal(checked.status,0,'Actual refresh coordinator portable type check');
