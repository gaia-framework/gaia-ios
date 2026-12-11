import assert from 'node:assert/strict';
import test from 'node:test';
import { randomUUID } from 'node:crypto';
import { createFixtureRoutes } from './identity-relay-routes.mjs';

const [assistant, regular, fresh, entry, project] = Array.from({ length: 5 }, () => randomUUID());
const routes = createFixtureRoutes({ assistant, regular, fresh, tightenProject: project });

test('both identity owners can read, filter, edit and preview the intended records', () => {
  for (const root of ['/api/v1/me/identity', '/api/v1/assistants/' + assistant + '/identity']) {
    for (const [method, suffix] of [
      ['GET', ''], ['PUT', ''], ['GET', '/profile?projectId=' + project], ['GET', '/changes?cursor=next'],
      ['GET', '/journal?query=long+pauses&limit=10'], ['GET', '/journal/impact'], ['DELETE', '/journal'],
      ['GET', '/journal/' + entry], ['GET', '/journal/' + entry + '/impact'],
      ['GET', '/journal/' + entry + '/revisions'], ['PATCH', '/journal/' + entry],
      ['DELETE', '/journal/' + entry + '?revision=4'], ['POST', '/reflect']
    ]) assert.equal(routes.apiPath(method, root + suffix), root + suffix);
  }
  const swiftEntry = '/api/v1/assistants/' + assistant.replaceAll('-', '%2D') +
    '/identity/journal/' + entry.replaceAll('-', '%2D');
  assert.equal(routes.apiPath('GET', swiftEntry), '/api/v1/assistants/' + assistant + '/identity/journal/' + entry);
  const share = '/api/v1/assistants/' + assistant + '/identity/journal/' + entry + '/share';
  assert.equal(routes.apiPath('POST', share), share);
  assert.equal(routes.apiPath('GET', '/api/v1/projects'), '/api/v1/projects');
  assert.equal(routes.apiPath('PATCH', '/api/v1/projects/' + project), '/api/v1/projects/' + project);
});

test('nonfixture owners, projects, operations and unknown query parameters are rejected', () => {
  assert.equal(routes.apiPath('GET', '/api/v1/assistants/' + randomUUID() + '/identity'), undefined);
  assert.equal(routes.apiPath('PATCH', '/api/v1/projects/' + randomUUID()), undefined);
  assert.equal(routes.apiPath('GET', '/api/v1/me/identity/future-operation'), undefined);
  assert.equal(routes.apiPath('POST', '/api/v1/me/identity/journal/' + entry + '/share'), undefined);
  assert.equal(routes.apiPath('DELETE', '/api/v1/me/identity/profile'), undefined);
  assert.equal(routes.apiPath('GET', '/api/v1/me/identity?unknown=1'), undefined);
});

test('voice uses only the configured live path or a configured regular or Fresh gateway chat', () => {
  assert.equal(routes.voicePath('/live'), '/live');
  for (const id of [regular, fresh]) {
    assert.equal(routes.voicePath('/realtime?conversationId=' + id + '&platform=openai'),
      '/realtime?platform=openai&conversationId=' + id);
  }
  assert.equal(routes.voicePath('/realtime?platform=openai&conversationId=' + randomUUID()), undefined);
  assert.equal(routes.voicePath('/other'), undefined);
});
