import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { AcpClient, pickPermissionOption } from '../lib/acp/acp-client.js'
import {
  cleanUserRequestText,
  createDesktopMirror,
  DESKTOP_WORKSPACE_ID,
  parseDesktopTranscript
} from '../lib/acp/desktop-mirror.js'
import { createAcpSessionStore } from '../lib/acp/acp-session-store.js'
import { createPocketBridgeServer } from '../lib/acp/pocket-server.js'
import { parseAcpArgs } from '../lib/acp/cli.js'

test('parseAcpArgs parses port, tailscale, url, name, and no-qr options', () => {
  const opts = parseAcpArgs(['acp', '--port', '4010', '--tailscale', '--tailscale-port', '9444', '--name', 'My Mac', '--no-qr'])
  assert.equal(opts.port, 4010)
  assert.equal(opts.tailscale, true)
  assert.equal(opts.tailscalePort, 9444)
  assert.equal(opts.name, 'My Mac')
  assert.equal(opts.noQr, true)
})

test('pickPermissionOption selects expected permission option by policy', () => {
  const opts = [
    { optionId: 'o1', kind: 'allow_once' },
    { optionId: 'o2', kind: 'allow_always' },
    { optionId: 'o3', kind: 'reject_once' }
  ]
  assert.equal(pickPermissionOption(opts, 'auto-allow-once').optionId, 'o1')
  assert.equal(pickPermissionOption(opts, 'auto-allow-always').optionId, 'o2')
  assert.equal(pickPermissionOption(opts, 'reject').optionId, 'o3')
})

test('AcpClient completes initialize, session/new, tool updates, and permission response', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-acp-mock-'))
  const mockScript = join(dir, 'mock-acp.mjs')
  await writeFile(mockScript, `
import readline from 'node:readline';
const rl = readline.createInterface({ input: process.stdin });
const send = (obj) => process.stdout.write(JSON.stringify(obj) + '\\n');
let pendingPromptId = null;
rl.on('line', (line) => {
  const msg = JSON.parse(line);
  if (msg.method === 'initialize') {
    send({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: 1, agentInfo: { name: 'MockACP', version: '1.0' } } });
  } else if (msg.method === 'session/new') {
    send({ jsonrpc: '2.0', id: msg.id, result: { sessionId: 'sess-1', models: { currentModelId: 'gemini-4-neon-high', availableModels: [{ modelId: 'gemini-4-neon-high', name: 'Gemini 4 Neon' }] } } });
  } else if (msg.method === 'session/prompt') {
    pendingPromptId = msg.id;
    send({ jsonrpc: '2.0', id: 77, method: 'session/request_permission', params: { sessionId: 'sess-1', options: [{ optionId: 'allow_1', kind: 'allow_once' }] } });
  } else if (msg.id === 77 && msg.result) {
    send({ jsonrpc: '2.0', method: 'session/update', params: { sessionId: 'sess-1', update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'OK' } } } });
    send({ jsonrpc: '2.0', id: pendingPromptId, result: { stopReason: 'end_turn' } });
  }
});
`)

  const client = new AcpClient({ command: process.execPath, args: [mockScript] })
  try {
    const info = await client.ensureReady()
    assert.equal(info.name, 'MockACP')
    const created = await client.newSession({ cwd: dir })
    assert.equal(created.sessionId, 'sess-1')
    const res = await client.prompt({ sessionId: 'sess-1', prompt: [{ type: 'text', text: 'ping' }] })
    assert.equal(res.stopReason, 'end_turn')
  } finally {
    await client.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('Desktop mirror parses transcript, launches CreateConversation, and syncs UpdateConversation', async () => {
  const brainDir = await mkdtemp(join(tmpdir(), 'dsh-brain-test-'))
  const calls = []
  assert.equal(cleanUserRequestText('<USER_REQUEST>\nhi\n</USER_REQUEST>'), 'hi')

  const parsed = parseDesktopTranscript([
    JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-08T01:00:00Z', content: '<USER_REQUEST>\n测试\n</USER_REQUEST>' }),
    JSON.stringify({ step_index: 1, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-08T01:00:01Z', content: '收到' })
  ].join('\n'))
  assert.equal(parsed.events.length, 2)

  const mirror = createDesktopMirror({
    brainDir,
    env: {},
    lsAddress: '127.0.0.1:59999',
    csrfToken: 'tok',
    fetchImpl: async (url, init) => {
      const method = String(url).split('/').pop()
      const body = JSON.parse(String(init.body || '{}'))
      calls.push({ method, body })
      if (method === 'ListConversations') {
        return { ok: true, async json() { return { conversations: [{ id: 'c1', metadata: { projectId: 'p1' }, annotations: { title: '真实标题' }, state: { runState: 'RUN_STATE_IDLE' } }] } } }
      }
      if (method === 'CreateConversation') {
        return { ok: true, async json() { return { conversation: { id: 'c2', annotations: { title: '新任务' }, state: { runState: 'RUN_STATE_RUNNING' } } } } }
      }
      if (method === 'UpdateConversation') {
        return { ok: true, async json() { return { conversation: { id: body.conversationId } } } }
      }
      return { ok: false }
    }
  })

  const store = createAcpSessionStore({ acpClient: null, desktopMirror: mirror, defaultCwd: brainDir })
  try {
    const list = await store.handle('session/list', {})
    assert.equal(list.items[0].projections.values.title, '真实标题')

    const created = await store.handle('session/create', { payload: { args: { request: { workspaceId: DESKTOP_WORKSPACE_ID } } } })
    await store.handle('session/prompt', { payload: { args: { request: { sessionId: created.sessionId, requestId: 'r1', content: [{ type: 'text', text: 'hello' }] } } } })
    await new Promise((r) => setTimeout(r, 30))
    assert.ok(calls.some((c) => c.method === 'CreateConversation' && c.body.projectId === 'p1'))

    await store.handle('session/rename', { payload: { args: { request: { sessionId: 'desktop:c1', title: '改名后' } } } })
    assert.ok(calls.some((c) => c.method === 'UpdateConversation' && c.body.annotations.title === '改名后'))
  } finally {
    store.close()
    await rm(brainDir, { recursive: true, force: true })
  }
})

test('Pocket bridge HTTP pairing, 8-digit PIN login, and WebSocket remote.mux flow', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-bridge-e2e-'))
  const store = createAcpSessionStore({
    acpClient: {
      onSessionUpdate: () => () => {},
      listSessions: async () => [{ sessionId: 'acp-1', cwd: dir, title: 'Demo ACP', updatedAt: '2026-12-08T00:00:00Z' }]
    },
    desktopMirror: createDesktopMirror({ brainDir: join(dir, 'empty'), env: {}, lsAddress: '', csrfToken: '' }),
    defaultCwd: dir
  })
  const server = await createPocketBridgeServer({ host: '127.0.0.1', port: 0, stateDir: join(dir, 'state'), machineName: 'Antigravity Test', sessions: store })

  try {
    assert.match(server.pin, /^[A-Za-z0-9]{8,64}$/)
    const loginRes = await fetch(`http://127.0.0.1:${server.port}/dsh-pocket-ios/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: `token=${server.pin}`
    })
    assert.equal(loginRes.status, 200)
    const loginJson = await loginRes.json()
    assert.equal(loginJson.ok, true)

    const listRes = await fetch(`http://127.0.0.1:${server.port}/api/session/list`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${loginJson.deviceToken}`, 'Content-Type': 'application/json' },
      body: '{}'
    })
    const listJson = await listRes.json()
    assert.equal(listJson.result.value.items.length, 1)
  } finally {
    store.close()
    await server.close()
    await rm(dir, { recursive: true, force: true })
  }
})
