import {readFileSync, writeFileSync, mkdtempSync} from 'node:fs';
import {tmpdir} from 'node:os'; import {join, resolve} from 'node:path'; import {spawnSync} from 'node:child_process'; import assert from 'node:assert/strict';
const root=resolve(import.meta.dirname,'..'); const directory=mkdtempSync(join(tmpdir(),'gaia-swift-socket-renewal-'));
writeFileSync(join(directory,'WebSocketRenewalClient.swift'),readFileSync(join(root,'Gaia/Utilities/Networking/WebSocketRenewalClient.swift')));
const test=readFileSync(join(root,'GaiaTests/WebSocketRenewalTests.swift'),'utf8').replace('@testable import Gaia','');
const names=[...test.matchAll(/    func (test\w+)\(/g)].map(match=>match[1]);
writeFileSync(join(directory,'main.swift'),test+'\nXCTMain([testCase(['+names.map(name=>'("'+name+'", asyncTest(WebSocketRenewalTests.'+name+'))').join(',')+'])])\n');
const result=spawnSync('docker',['run','--rm','--network','none','--mount','type=bind,source='+directory+',target=/checks,readonly','swift:6.1.3-noble','bash','-lc','swiftc -swift-version 5 /checks/*.swift -o /tmp/renewal-tests && /tmp/renewal-tests'],{stdio:'inherit'});
assert.equal(result.status,0);
