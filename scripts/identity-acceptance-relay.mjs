// Local iOS simulator fixture for a disposable GAIA backend. Never point this at a shared deployment.
import { readFile } from 'node:fs/promises';
import http from 'node:http';
import { createRequire } from 'node:module';
import path from 'node:path';
import { once } from 'node:events';

const required = name => {
  const value = process.env[name];
  if (!value) throw new Error('Set ' + name);
  return value;
};
const api = new URL(required('GAIA_IDENTITY_FIXTURE_API'));
if (api.protocol !== 'http:' || api.hostname !== '127.0.0.1' || api.pathname !== '/api/v1') {
  throw new Error('Expected http://127.0.0.1:<port>/api/v1 on a disposable backend');
}
const assistant = required('GAIA_IDENTITY_FIXTURE_ASSISTANT');
const regular = required('GAIA_IDENTITY_REGULAR_CHAT');
const fresh = required('GAIA_IDENTITY_FRESH_CHAT');
const tightenProject = process.env.GAIA_IDENTITY_TIGHTEN_PROJECT;
const ids = [assistant, regular, fresh, ...(tightenProject ? [tightenProject] : [])];
if (ids.some(id => !/^[a-f0-9-]{36}$/i.test(id)) || regular === fresh) throw new Error('Invalid fixture IDs');
const tokenFile = required('GAIA_IDENTITY_FIXTURE_TOKEN_FILE');
const authorization = async () => {
  const text = (await readFile(tokenFile, 'utf8')).trim();
  const token = text.startsWith('{') ? JSON.parse(text).token : text;
  if (typeof token !== 'string' || !token || /\s/.test(token)) throw new Error('Invalid local fixture token');
  return 'Bearer ' + token;
};
const pcm = await readFile(required('GAIA_IDENTITY_VOICE_PCM'));
if (!pcm.length || pcm.length > 30 * 48_000 || pcm.length % 2) throw new Error('Expected 1–30 seconds of 24 kHz mono PCM16LE');
const require = createRequire(path.join(required('GAIA_FRAMEWORK_CHECKOUT'), 'package.json'));
const { WebSocket, WebSocketServer } = require('ws');
const json = async route => {
  const response = await fetch(api.href + route, { headers: { authorization: await authorization() }, redirect: 'error' });
  if (!response.ok) throw new Error('Fixture setup failed: HTTP ' + response.status + ' on ' + route);
  return response.json();
};
for (const [id, isFresh] of [[regular, false], [fresh, true]]) {
  const chat = await json('/conversations/' + id);
  if (chat.assistantId !== assistant || Boolean(chat.fresh) !== isFresh) throw new Error('Chat owner or Fresh setting differs');
}
const model = (await json('/voice/models')).models.find(item => item.id === 'openai:gpt-live-1.1');
if (!model) throw new Error('Enable the managed GPT-Live model on this test deployment');
const authorized = req => req.headers.authorization === 'Bearer simulator-fixture';
const reply = (res, status, data) => res.writeHead(status, { 'content-type': 'application/json' }).end(data);
const roots = ['/api/v1/me/identity', '/api/v1/assistants/' + assistant + '/identity'];
const server = http.createServer(async (req, res) => {
  try {
    if (!authorized(req)) return reply(res, 401);
    const url = new URL(req.url, 'http://127.0.0.1');
    if (req.method === 'GET' && url.pathname === '/fixture') {
      return reply(res, 200, JSON.stringify({ assistant, regular, fresh, pcm: pcm.toString('base64'), model }));
    }
    const pathname = decodeURIComponent(url.pathname);
    const permitted = roots.some(root => pathname === root || pathname.startsWith(root + '/'));
    const listProjects = req.method === 'GET' && pathname === '/api/v1/projects';
    const updateFixtureProject = tightenProject && req.method === 'PATCH' && pathname === '/api/v1/projects/' + tightenProject;
    if (!permitted && !listProjects && !updateFixtureProject) return reply(res, 403);
    const chunks = [];
    let size = 0;
    for await (const chunk of req) {
      size += chunk.length;
      if (size > 16_384) return reply(res, 413);
      chunks.push(chunk);
    }
    const response = await fetch(api.origin + url.pathname + url.search, {
      method: req.method, headers: { authorization: await authorization(), 'content-type': 'application/json' },
      ...(chunks.length ? { body: Buffer.concat(chunks) } : {}), redirect: 'error'
    });
    reply(res, response.status, Buffer.from(await response.arrayBuffer()));
  } catch { reply(res, 502); }
});
const sockets = new WebSocketServer({ noServer: true, maxPayload: 16_384 });
server.on('upgrade', async (req, socket, head) => {
  try {
    const url = new URL(req.url, 'http://127.0.0.1');
    const gateway = url.pathname === '/realtime';
    if (!authorized(req) || (!gateway && req.url !== '/live')) return socket.destroy();
    if (gateway && (url.searchParams.get('platform') !== 'openai' || ![regular, fresh].includes(url.searchParams.get('conversationId')))) return socket.destroy();
    const headers = { authorization: await authorization(), origin: api.origin };
    sockets.handleUpgrade(req, socket, head, client => {
      const upstream = new WebSocket(api.origin.replace('http:', 'ws:') + req.url, { headers });
      const queue = [];
      let configured = false;
      const close = () => { upstream.terminate(); client.terminate(); };
      client.on('message', (bytes, binary) => {
        if (!configured) {
          let cmd;
          try { cmd = JSON.parse(bytes.toString()); } catch { return close(); }
          if (binary || (gateway ? cmd.type !== 'realtime.configure' :
            cmd.type !== 'voice.session.configure' || ![regular, fresh].includes(cmd.payload?.conversationId))) return close();
          configured = true;
        }
        if (upstream.readyState === WebSocket.OPEN) upstream.send(bytes, { binary });
        else if (queue.length < 2) queue.push([bytes, binary]);
        else close();
      });
      upstream.on('open', () => { for (const [data, binary] of queue.splice(0)) upstream.send(data, { binary }); });
      upstream.on('message', (data, binary) => { if (client.readyState === WebSocket.OPEN) client.send(data, { binary }); });
      upstream.on('close', () => client.close());
      client.on('close', () => upstream.close());
      upstream.on('error', close);
      client.on('error', close);
    });
  } catch { socket.destroy(); }
});
server.listen(Number(process.env.GAIA_IDENTITY_RELAY_PORT || 0), '127.0.0.1');
await once(server, 'listening');
console.log('Simulator relay on 127.0.0.1:' + server.address().port);
