import test from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes } from 'node:crypto'
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { validateHeaderValue } from 'node:http'
import { connect as netConnect } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { AcpClient, parseAcpCommandSpec, pickPermissionOption, splitCommandTokens } from '../lib/acp/acp-client.js'
import {
  cleanUserRequestText,
  createDesktopMirror,
  DESKTOP_WORKSPACE_ID,
  normalizeToolCall,
  parseDesktopTranscript
} from '../lib/acp/desktop-mirror.js'
import {
  createAcpSessionStore,
  buildDesktopContinuationContext,
  buildDesktopDeltaContext,
  stripInjectedDesktopContext
} from '../lib/acp/acp-session-store.js'
import { createPocketBridgeServer } from '../lib/acp/pocket-server.js'
import { tryDecodeClientFrame, trimRecordsForWsSnapshot, MAX_WS_SNAPSHOT_BYTES } from '../lib/acp/remote-mux.js'
import {
  DEFAULT_ACP_PORT,
  extractCloudflareHostname,
  parseAcpArgs,
  resolveCloudflareNamedConfig
} from '../lib/acp/cli.js'
import {
  ACP_DAEMON_LABEL,
  buildDaemonForwardArgs,
  buildDaemonPathEnv,
  buildLaunchAgentPlist
} from '../lib/acp/daemon.js'

function encodeMaskedClientText(text) {
  const payload = Buffer.from(String(text), 'utf8')
  const mask = randomBytes(4)
  const masked = Buffer.from(payload)
  for (let i = 0; i < masked.length; i += 1) masked[i] ^= mask[i % 4]
  let header
  if (payload.length < 126) {
    header = Buffer.from([0x81, 0x80 | payload.length])
  } else {
    header = Buffer.alloc(4)
    header[0] = 0x81
    header[1] = 0x80 | 126
    header.writeUInt16BE(payload.length, 2)
  }
  return Buffer.concat([header, mask, masked])
}

test('parseAcpArgs defaults to port 3098 and parses cloudflare / tailscale / url / name / no-qr options', () => {
  const defaults = parseAcpArgs(['acp'])
  assert.equal(defaults.port, DEFAULT_ACP_PORT)
  assert.equal(defaults.port, 3098)
  assert.equal(defaults.cloudflare, false)
  assert.equal(defaults.cloudflareToken, null)

  const opts = parseAcpArgs(['acp', '--port', '4010', '--tailscale', '--tailscale-port', '9444', '--cloudflare', '--name', 'My Mac', '--no-qr'])
  assert.equal(opts.port, 4010)
  assert.equal(opts.tailscale, true)
  assert.equal(opts.tailscalePort, 9444)
  assert.equal(opts.cloudflare, true)
  assert.equal(opts.name, 'My Mac')
  assert.equal(opts.noQr, true)

  const named = parseAcpArgs(['acp', '--cloudflare-token', 'eyJhIjoiMTIzNDU2Nzg5MDEyMzQ1Njc4OTAifQ==', '--url', 'https://acp.pobbot.com/'])
  assert.equal(named.cloudflareToken, 'eyJhIjoiMTIzNDU2Nzg5MDEyMzQ1Njc4OTAifQ==')
  assert.equal(extractCloudflareHostname(named.publicUrl), 'acp.pobbot.com')
  const check = resolveCloudflareNamedConfig(named)
  assert.equal(check.ok, true)
  assert.equal(check.address, 'https://acp.pobbot.com')
  assert.deepEqual(check.args, ['tunnel', '--no-autoupdate', 'run', '--token', 'eyJhIjoiMTIzNDU2Nzg5MDEyMzQ1Njc4OTAifQ=='])

  const missingUrl = resolveCloudflareNamedConfig({ cloudflareToken: 'eyJhIjoiMTIzNDU2Nzg5MDEyMzQ1Njc4OTAifQ==', publicUrl: '' })
  assert.equal(missingUrl.ok, false)

  const daemonOpts = parseAcpArgs(['acp', '--tailscale', '--daemon'])
  assert.equal(daemonOpts.daemon, true)
  assert.equal(daemonOpts.action, 'run')
  assert.equal(parseAcpArgs(['acp', 'stop']).action, 'stop')
  assert.equal(parseAcpArgs(['acp', 'status']).action, 'status')
  assert.equal(parseAcpArgs(['acp', 'qr']).action, 'qr')
})

test('ACP daemon helpers build forwarded args and valid macOS LaunchAgent plist', () => {
  const args = buildDaemonForwardArgs({
    port: 3098,
    tailscale: true,
    cloudflare: false,
    cloudflareToken: null,
    publicUrl: null,
    cwd: '/Users/test/work'
  })
  assert.deepEqual(args, ['acp', '--port', '3098', '--no-qr', '--tailscale', '--cwd', '/Users/test/work'])
  const envPath = buildDaemonPathEnv('/custom/bin', '/Users/test')
  assert.ok(envPath.includes('/Users/test/.local/bin'))
  assert.ok(envPath.includes('/opt/homebrew/bin'))

  const plist = buildLaunchAgentPlist({
    nodePath: '/opt/homebrew/bin/node',
    binPath: '/Users/test/bin/dsh-pocket-ios.js',
    args,
    cwd: '/Users/test/work',
    logPath: '/Users/test/.pocket-acp-bridge/daemon.log',
    envPath,
    home: '/Users/test'
  })
  assert.ok(plist.includes(`<string>${ACP_DAEMON_LABEL}</string>`))
  assert.ok(plist.includes('<key>RunAtLoad</key>\n    <true/>'))
  assert.ok(plist.includes('<key>KeepAlive</key>\n    <true/>'))
  assert.ok(plist.includes('<key>SHLVL</key>'))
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

  const encodedSteps = normalizeToolCall('update_steps', {
    steps: JSON.stringify([{ status: 'done', title: 'Build P10 slide' }])
  })
  assert.equal(JSON.parse(encodedSteps.args).description, '✓ Build P10 slide')

  const quotedPath = normalizeToolCall('read_file', { Path: '"/Users/ruska/slide.jpg"' })
  assert.equal(JSON.parse(quotedPath.args).path, '/Users/ruska/slide.jpg')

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

test('AcpClient.newSession passes _meta.antigravity.systemPrompt.append when advertised', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-acp-meta-'))
  const mockScript = join(dir, 'mock-acp-meta.mjs')
  await writeFile(mockScript, `
import readline from 'node:readline';
const rl = readline.createInterface({ input: process.stdin });
const send = (obj) => process.stdout.write(JSON.stringify(obj) + '\\n');
let receivedMeta = null;
rl.on('line', (line) => {
  const msg = JSON.parse(line);
  if (msg.method === 'initialize') {
    send({
      jsonrpc: '2.0', id: msg.id,
      result: {
        protocolVersion: 1,
        agentInfo: { name: 'MockAppend', version: '1.0' },
        agentCapabilities: { _meta: { antigravity: { systemPrompt: { append: true } } } }
      }
    });
  } else if (msg.method === 'session/new') {
    receivedMeta = msg.params?._meta ?? null;
    send({ jsonrpc: '2.0', id: msg.id, result: { sessionId: 'sess-meta-1', receivedMeta } });
  }
});
`)

  const client = new AcpClient({ command: process.execPath, args: [mockScript] })
  try {
    await client.ensureReady()
    assert.equal(client.supportsSystemPromptAppend, true)
    const created = await client.newSession({ cwd: dir, systemPromptAppend: 'prior desktop context' })
    assert.equal(created.sessionId, 'sess-meta-1')
    assert.equal(created.receivedMeta?.antigravity?.systemPrompt?.append, 'prior desktop context')
  } finally {
    await client.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('Continuing a desktop mirrored session injects context into a new ACP session and supports multi-turn replies', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-desktop-continue-'))
  const brainDir = join(dir, 'brain')
  const convLogDir = join(brainDir, 'conv-desk-1', '.system_generated', 'logs')
  await mkdir(convLogDir, { recursive: true })
  await writeFile(join(convLogDir, 'transcript.jsonl'), [
    JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-09T01:00:00Z', content: '<USER_REQUEST>\n我们刚才讨论了 Notta 架构\n</USER_REQUEST>' }),
    JSON.stringify({ step_index: 1, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-09T01:00:02Z', content: '是的，我们确定了方案 A。' })
  ].join('\n'))

  const listeners = new Set()
  const newSessionCalls = []
  const promptCalls = []
  const setModelCalls = []
  const cancelCalls = []
  const mockAcp = {
    supportsSystemPromptAppend: true,
    ensureReady: async () => ({ name: 'MockACP' }),
    onSessionUpdate: (fn) => { listeners.add(fn); return () => listeners.delete(fn) },
    listSessions: async () => [{ sessionId: 'acp-cont-1', cwd: dir, title: 'Backing ACP', updatedAt: '2026-12-09T01:05:00Z' }],
    newSession: async (params) => {
      newSessionCalls.push(params)
      return { sessionId: 'acp-cont-1', models: { currentModelId: 'gemini-4-neon-high', availableModels: [{ modelId: 'gemini-4-neon-high', name: 'Gemini 4 Neon' }] } }
    },
    setMode: async () => ({}),
    setModel: async (params) => { setModelCalls.push(params); return {} },
    cancel: async (params) => { cancelCalls.push(params); return { ok: true } },
    prompt: async (params) => {
      promptCalls.push(params)
      const text = params.prompt?.[0]?.text ?? ''
      for (const fn of listeners) {
        fn(params.sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: `已承接：${text}` } })
      }
      return { stopReason: 'end_turn' }
    }
  }

  const mirror = createDesktopMirror({ brainDir, env: {}, lsAddress: '', csrfToken: '' })
  const store = createAcpSessionStore({ acpClient: mockAcp, desktopMirror: mirror, defaultCwd: dir })
  const timelineEvents = []
  store.onTimelineEvent((sid, evt) => timelineEvents.push({ sid, evt }))

  try {
    const ctx = buildDesktopContinuationContext([
      { type: 'user/message', data: { content: [{ type: 'text', text: '问题1' }] } },
      { type: 'assistant/message', data: { content: [{ type: 'text', text: '回答1' }] } }
    ], { title: '测试会话' })
    assert.ok(ctx.includes('测试会话'))
    assert.ok(ctx.includes('问题1'))
    assert.ok(ctx.includes('回答1'))

    // Turn 1 on desktop:conv-desk-1
    await store.handle('session/selectModel', { payload: { args: { request: { sessionId: 'desktop:conv-desk-1', model: 'claude-opus-5-5-high' } } } })
    await store.handle('session/prompt', { payload: { args: { request: { sessionId: 'desktop:conv-desk-1', requestId: 'r1', content: [{ type: 'text', text: '继续展开方案 A' }] } } } })
    await new Promise((r) => setTimeout(r, 40))

    assert.equal(newSessionCalls.length, 1)
    assert.equal(newSessionCalls[0].cwd, dir)
    assert.ok(newSessionCalls[0].systemPromptAppend.includes('Notta 架构'))
    assert.ok(newSessionCalls[0].systemPromptAppend.includes('方案 A'))
    assert.equal(setModelCalls.length, 1)
    assert.equal(setModelCalls[0].modelId, 'claude-opus-5-5-high')
    assert.equal(promptCalls.length, 1)
    assert.equal(promptCalls[0].sessionId, 'acp-cont-1')
    assert.equal(promptCalls[0].prompt[0].text, '继续展开方案 A')
    assert.ok(timelineEvents.some((e) => e.sid === 'desktop:conv-desk-1' && e.evt.type === 'assistant/message' && e.evt.data.content[0].text.includes('已承接：继续展开方案 A')))

    // Polling & reopening page must NOT wipe continued mobile turns
    await store.pollDesktopSession('desktop:conv-desk-1')
    const page1 = await store.handle('session/page', { payload: { args: { request: { sessionId: 'desktop:conv-desk-1' } } } })
    assert.ok(page1.records.some((r) => r.event.type === 'assistant/message' && r.event.data.content[0].text.includes('已承接：继续展开方案 A')))

    // Backing ACP session should not duplicate in session/list, and desktop logPath should point to active ACP transcript
    const listed = await store.handle('session/list', {})
    assert.ok(!listed.items.some((i) => i.sessionId === 'acp-cont-1'))
    const continuedItem = listed.items.find((i) => i.sessionId === 'desktop:conv-desk-1')
    assert.ok(continuedItem?.logPath?.includes('antigravity-cli/brain/acp-cont-1/.system_generated/logs/transcript.jsonl'))

    // Turn 2 reuses the same ACP session (no second newSession)
    await store.handle('session/prompt', { payload: { args: { request: { sessionId: 'desktop:conv-desk-1', requestId: 'r2', content: [{ type: 'text', text: '再给个代码示例' }] } } } })
    await new Promise((r) => setTimeout(r, 40))
    assert.equal(newSessionCalls.length, 1)
    assert.equal(promptCalls.length, 2)
    assert.equal(promptCalls[1].sessionId, 'acp-cont-1')
    assert.equal(promptCalls[1].prompt[0].text, '再给个代码示例')

    // Cancel forwards to bound ACP session
    await store.handle('session/cancel', { payload: { args: { request: { sessionId: 'desktop:conv-desk-1' } } } })
    assert.equal(cancelCalls.length, 1)
    assert.equal(cancelCalls[0].sessionId, 'acp-cont-1')
  } finally {
    store.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('Serial turn queue prevents mid-turn follow-up from dropping first reply and flushes interim text before tool_call', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-serial-queue-'))
  const listeners = new Set()
  const promptEvents = []
  let activePromptCount = 0
  let maxConcurrentPrompts = 0

  const mockAcp = {
    supportsSystemPromptAppend: true,
    ensureReady: async () => ({ name: 'MockSerialACP' }),
    onSessionUpdate: (fn) => { listeners.add(fn); return () => listeners.delete(fn) },
    listSessions: async () => [{ sessionId: 'acp-q-1', cwd: dir, title: 'Queue Test', updatedAt: '2026-12-09T02:00:00Z' }],
    loadSession: async () => ({}),
    prompt: async (params) => {
      const text = params.prompt?.[0]?.text ?? ''
      activePromptCount += 1
      maxConcurrentPrompts = Math.max(maxConcurrentPrompts, activePromptCount)
      promptEvents.push(`start:${text}`)
      try {
        if (text === '第一轮长任务') {
          for (const fn of listeners) {
            fn(params.sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: '正在修改第 5 页幻灯片…' } })
            fn(params.sessionId, { sessionUpdate: 'tool_call', toolCallId: 'tc-slide-5', kind: 'execute', title: 'lark-cli slides' })
          }
          await new Promise((r) => setTimeout(r, 80))
          for (const fn of listeners) {
            fn(params.sessionId, { sessionUpdate: 'tool_call_update', toolCallId: 'tc-slide-5', status: 'completed', rawOutput: 'updated' })
            fn(params.sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: '第一轮全部修改完成！' } })
          }
        } else {
          await new Promise((r) => setTimeout(r, 20))
          for (const fn of listeners) {
            fn(params.sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: '第二轮回复：都改好了。' } })
          }
        }
        promptEvents.push(`end:${text}`)
        return { stopReason: 'end_turn' }
      } finally {
        activePromptCount -= 1
      }
    }
  }

  const store = createAcpSessionStore({
    acpClient: mockAcp,
    desktopMirror: createDesktopMirror({ brainDir: join(dir, 'empty'), env: {}, lsAddress: '', csrfToken: '' }),
    defaultCwd: dir
  })

  const liveEvents = []
  store.onTimelineEvent((sid, evt) => {
    if (sid === 'acp-q-1') liveEvents.push(evt)
  })

  try {
    // Fire turn 1, then interrupt mid-flight (after 20ms) with turn 2
    await store.handle('session/prompt', { payload: { args: { request: { sessionId: 'acp-q-1', requestId: 'q1', content: [{ type: 'text', text: '第一轮长任务' }] } } } })
    await new Promise((r) => setTimeout(r, 20))
    await store.handle('session/prompt', { payload: { args: { request: { sessionId: 'acp-q-1', requestId: 'q2', content: [{ type: 'text', text: '啥进度了？' }] } } } })

    // Wait for both queued turns to complete
    await new Promise((r) => setTimeout(r, 180))

    assert.equal(maxConcurrentPrompts, 1, 'same session must execute ACP prompts strictly serially')
    assert.deepEqual(promptEvents, [
      'start:第一轮长任务',
      'end:第一轮长任务',
      'start:啥进度了？',
      'end:啥进度了？'
    ])

    const assistantMsgs = liveEvents
      .filter((e) => e.type === 'assistant/message')
      .map((e) => e.data.content[0].text)
    assert.deepEqual(assistantMsgs, [
      '正在修改第 5 页幻灯片…',
      '第一轮全部修改完成！',
      '第二轮回复：都改好了。'
    ])

    // Interim text must be emitted BEFORE the tool/call event
    const interimIdx = liveEvents.findIndex((e) => e.type === 'assistant/message' && e.data.content[0].text === '正在修改第 5 页幻灯片…')
    const toolCallIdx = liveEvents.findIndex((e) => e.type === 'tool/call' && e.data.callId === 'tc-slide-5')
    const toolResultEvt = liveEvents.find((e) => e.type === 'tool/result' && e.data.callId === 'tc-slide-5')
    const final1Idx = liveEvents.findIndex((e) => e.type === 'assistant/message' && e.data.content[0].text === '第一轮全部修改完成！')
    const turn1EndIdx = liveEvents.findIndex((e) => e.type === 'turn/end' && e.data.turn === 1)
    const user1Idx = liveEvents.findIndex((e) => e.type === 'user/message' && e.data.content[0].text === '第一轮长任务')
    const user2Idx = liveEvents.findIndex((e) => e.type === 'user/message' && e.data.content[0].text === '啥进度了？')
    const final2Idx = liveEvents.findIndex((e) => e.type === 'assistant/message' && e.data.content[0].text === '第二轮回复：都改好了。')
    const splicedIdx = liveEvents.findIndex((e) => e.type === 'agent/inbox/spliced' && e.data.inserted?.[0]?.source?.rpcId === 'q2')

    assert.ok(splicedIdx >= 0 && splicedIdx < final1Idx, 'queued mid-turn prompt must immediately emit agent/inbox/spliced')
    assert.ok(user1Idx >= 0 && interimIdx > user1Idx && toolCallIdx > interimIdx && final1Idx > toolCallIdx && turn1EndIdx > final1Idx)
    assert.ok(user2Idx > turn1EndIdx && final2Idx > user2Idx, 'queued user2 must appear strictly AFTER turn1 finishes so user/assistant pairs never interleave')
    assert.equal(liveEvents[interimIdx].data.turn, 1, 'turn 1 interim assistant must stay stamped turn=1')
    assert.equal(liveEvents[toolCallIdx].data.turn, 1, 'turn 1 tool/call must stay stamped turn=1')
    assert.equal(liveEvents[final1Idx].data.turn, 1, 'turn 1 final assistant must stay stamped turn=1')
    assert.equal(liveEvents[user2Idx].data.turn, 2, 'turn 2 user must be turn=2')
    assert.equal(liveEvents[final2Idx].data.turn, 2, 'turn 2 assistant must be turn=2')
    assert.equal(liveEvents[toolCallIdx].data.name, 'bash')
    assert.ok(liveEvents[toolCallIdx].data.arguments.includes('lark-cli slides'))
    assert.ok(toolResultEvt && toolResultEvt.data.message === undefined, 'live tool/result must omit data.message so iOS LiveFrameRouter routes it as .event')
  } finally {
    store.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('paginateTimeline counts chat messages instead of tool events so sent user messages never disappear', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-page-msgcount-'))
  const listeners = new Set()
  const mockAcp = {
    supportsSystemPromptAppend: true,
    ensureReady: async () => ({ name: 'MockToolHeavy' }),
    onSessionUpdate: (fn) => { listeners.add(fn); return () => listeners.delete(fn) },
    listSessions: async () => [{ sessionId: 'acp-heavy-1', cwd: dir, title: 'Heavy', updatedAt: '2026-12-09T02:00:00Z' }],
    loadSession: async () => ({}),
    prompt: async (params) => {
      for (let i = 1; i <= 25; i += 1) {
        for (const fn of listeners) {
          fn(params.sessionId, { sessionUpdate: 'tool_call', toolCallId: `tc-${i}`, title: `tool-${i}` })
          fn(params.sessionId, { sessionUpdate: 'tool_call_update', toolCallId: `tc-${i}`, status: 'completed', rawOutput: 'ok' })
        }
      }
      return { stopReason: 'end_turn' }
    }
  }
  const store = createAcpSessionStore({
    acpClient: mockAcp,
    desktopMirror: createDesktopMirror({ brainDir: join(dir, 'empty'), env: {}, lsAddress: '', csrfToken: '' }),
    defaultCwd: dir
  })

  try {
    await store.handle('session/prompt', { payload: { args: { request: { sessionId: 'acp-heavy-1', requestId: 'h1', content: [{ type: 'text', text: '帮我改第2、3、6页配图' }] } } } })
    await new Promise((r) => setTimeout(r, 40))

    // Even with 50 tool events (25 tool_call + 25 tool_result), maxMessages: 30 MUST still include the user message!
    const page = await store.handle('session/page', { payload: { args: { request: { sessionId: 'acp-heavy-1', maxMessages: 30 } } } })
    assert.ok(
      page.records.some((r) => r.event.type === 'user/message' && r.event.data.content[0].text === '帮我改第2、3、6页配图'),
      'user/message must remain visible even after 50 tool events within maxMessages=30'
    )
    assert.ok(page.records.length >= 51)
  } finally {
    store.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('Desktop-to-ACP continuation persists across bridge restart, merges ACP transcript, and keeps seq strictly monotonic', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-persist-binding-'))
  const brainDir = join(dir, 'desktop-brain')
  const acpBrainDir = join(dir, 'acp-brain')
  const stateDir = join(dir, 'state')
  await mkdir(join(brainDir, 'conv-p1', '.system_generated', 'logs'), { recursive: true })
  await writeFile(join(brainDir, 'conv-p1', '.system_generated', 'logs', 'transcript.jsonl'), [
    JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-09T01:00:00Z', content: '<USER_REQUEST>\n第一版PPT\n</USER_REQUEST>' }),
    JSON.stringify({ step_index: 1, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-09T01:00:05Z', content: '已完成11页初稿' })
  ].join('\n'))

  // Simulate persisted ACP continuation transcript on disk
  await mkdir(join(acpBrainDir, 'acp-persisted-1', '.system_generated', 'logs'), { recursive: true })
  await writeFile(join(acpBrainDir, 'acp-persisted-1', '.system_generated', 'logs', 'transcript.jsonl'), [
    JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-09T02:00:00Z', content: '<USER_REQUEST>\n改成浅色风格\n</USER_REQUEST>' }),
    JSON.stringify({ step_index: 1, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-09T02:01:00Z', content: '已升级为15页浅色风格' })
  ].join('\n'))

  // Seed persisted binding as if prior bridge ran up to seq=150
  await mkdir(stateDir, { recursive: true })
  await writeFile(join(stateDir, 'desktop-bindings.json'), JSON.stringify({
    'desktop:conv-p1': { acpSessionId: 'acp-persisted-1', maxSeq: 150, updatedAt: Date.now() }
  }))

  const listeners = new Set()
  const loadedIds = []
  const promptedIds = []
  let newSessionCount = 0
  const mockAcp = {
    supportsSystemPromptAppend: true,
    ensureReady: async () => ({ name: 'MockRestartACP' }),
    onSessionUpdate: (fn) => { listeners.add(fn); return () => listeners.delete(fn) },
    listSessions: async () => [{ sessionId: 'acp-persisted-1', cwd: dir, title: 'Persisted', updatedAt: '2026-12-09T02:01:00Z' }],
    newSession: async () => { newSessionCount += 1; return { sessionId: 'should-not-happen' } },
    loadSession: async (p) => { loadedIds.push(p.sessionId); return {} },
    prompt: async (p) => {
      promptedIds.push(p.sessionId)
      for (const fn of listeners) {
        fn(p.sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: '15页浅色风格已完成！' } })
      }
      return { stopReason: 'end_turn' }
    }
  }

  const mirror = createDesktopMirror({ brainDir, env: {}, lsAddress: '', csrfToken: '' })
  const store = createAcpSessionStore({
    acpClient: mockAcp,
    desktopMirror: mirror,
    defaultCwd: dir,
    stateDir,
    acpBrainDir
  })

  try {
    const pageBefore = await store.handle('session/page', { payload: { args: { request: { sessionId: 'desktop:conv-p1', maxMessages: 30 } } } })
    const textsBefore = pageBefore.records
      .filter((r) => r.event.type === 'user/message' || r.event.type === 'assistant/message')
      .map((r) => r.event.data.content[0].text)
    assert.deepEqual(textsBefore, ['第一版PPT', '已完成11页初稿', '改成浅色风格', '已升级为15页浅色风格'])

    // Sending a new message after restart must reuse acp-persisted-1 (via loadSession) and assign seq > 150!
    await store.handle('session/prompt', { payload: { args: { request: { sessionId: 'desktop:conv-p1', requestId: 'r-after-restart', content: [{ type: 'text', text: '现在几页了？' }] } } } })
    await new Promise((r) => setTimeout(r, 50))

    assert.equal(newSessionCount, 0, 'must resume persisted ACP binding instead of creating a brand-new session')
    assert.deepEqual(loadedIds, ['acp-persisted-1'])
    assert.deepEqual(promptedIds, ['acp-persisted-1'])

    const pageAfter = await store.handle('session/page', { payload: { args: { request: { sessionId: 'desktop:conv-p1', maxMessages: 30 } } } })
    const userEvt = pageAfter.records.find((r) => r.event.type === 'user/message' && r.event.data.content[0].text === '现在几页了？')?.event
    const replyEvt = pageAfter.records.find((r) => r.event.type === 'assistant/message' && r.event.data.content[0].text === '15页浅色风格已完成！')?.event
    assert.ok(userEvt && userEvt.seq > 150, `expected new user seq > 150, got ${userEvt?.seq}`)
    assert.ok(replyEvt && replyEvt.seq > userEvt.seq, `expected reply seq > user seq`)
  } finally {
    store.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('User image attachments persist in user/message, serve via session/attachment, and forward to acp.prompt', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-img-attach-'))
  const stateDir = join(dir, 'state')
  const listeners = new Set()
  const promptPayloads = []
  const fakePngBase64 = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).toString('base64')

  const mockAcp = {
    supportsSystemPromptAppend: true,
    ensureReady: async () => ({ name: 'MockImgACP' }),
    onSessionUpdate: (fn) => { listeners.add(fn); return () => listeners.delete(fn) },
    listSessions: async () => [{ sessionId: 'acp-img-1', cwd: dir, title: 'Img Test', updatedAt: '2026-12-09T03:00:00Z' }],
    loadSession: async () => ({}),
    prompt: async (p) => {
      promptPayloads.push(p)
      for (const fn of listeners) {
        fn(p.sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: '看到了你发的图片！' } })
      }
      return { stopReason: 'end_turn' }
    }
  }

  const store = createAcpSessionStore({
    acpClient: mockAcp,
    desktopMirror: createDesktopMirror({ brainDir: join(dir, 'empty'), env: {}, lsAddress: '', csrfToken: '' }),
    defaultCwd: dir,
    stateDir
  })

  try {
    await store.handle('session/prompt', {
      payload: {
        args: {
          request: {
            sessionId: 'acp-img-1',
            requestId: 'req-img-1',
            content: [
              { type: 'text', text: '看看这张截图' },
              { type: 'image', mediaType: 'image/png', data: fakePngBase64, name: 'slide2.png' }
            ]
          }
        }
      }
    })
    await new Promise((r) => setTimeout(r, 40))

    // 1. Forwarded to ACP prompt with official ACP image block (mimeType + data)
    assert.equal(promptPayloads.length, 1)
    assert.equal(promptPayloads[0].prompt.length, 2)
    assert.equal(promptPayloads[0].prompt[0].type, 'text')
    assert.equal(promptPayloads[0].prompt[1].type, 'image')
    assert.equal(promptPayloads[0].prompt[1].mimeType, 'image/png')
    assert.equal(promptPayloads[0].prompt[1].data, fakePngBase64)

    // 2. Echoed in user/message with DSH attachment ref
    const page = await store.handle('session/page', { payload: { args: { request: { sessionId: 'acp-img-1', maxMessages: 20 } } } })
    const userEvt = page.records.find((r) => r.event.type === 'user/message')?.event
    const imgBlock = userEvt?.data?.message?.content?.find((b) => b.type === 'image')
    assert.ok(imgBlock?.attachment?.attachmentId, 'user/message must include attachment ref')
    assert.equal(imgBlock.attachment.mediaType, 'image/png')
    assert.equal(imgBlock.attachment.name, 'slide2.png')

    // 3. Served back via session/attachment RPC (including after cold lookup from stateDir)
    const fetched = await store.handle('session/attachment', {
      payload: {
        args: {
          request: {
            sessionId: 'acp-img-1',
            attachment: { attachmentId: imgBlock.attachment.attachmentId }
          }
        }
      }
    })
    assert.equal(fetched.data, fakePngBase64)
    assert.equal(fetched.mediaType, 'image/png')
  } finally {
    store.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('User-sent images survive bridge restart and transcript replay via attachment index', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-img-restart-'))
  const brainDir = join(dir, 'desktop-brain')
  const acpBrainDir = join(dir, 'acp-brain')
  const stateDir = join(dir, 'state')
  await mkdir(join(brainDir, 'conv-img', '.system_generated', 'logs'), { recursive: true })
  await writeFile(join(brainDir, 'conv-img', '.system_generated', 'logs', 'transcript.jsonl'), [
    JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-09T01:00:00Z', content: '<USER_REQUEST>\n原始桌面消息\n</USER_REQUEST>' }),
    JSON.stringify({ step_index: 1, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-09T01:00:05Z', content: '收到' })
  ].join('\n'))

  const fakeJpgBase64 = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10]).toString('base64')
  const listeners1 = new Set()
  const mockAcp1 = {
    supportsSystemPromptAppend: true,
    ensureReady: async () => ({ name: 'MockImg1' }),
    onSessionUpdate: (fn) => { listeners1.add(fn); return () => listeners1.delete(fn) },
    listSessions: async () => [],
    newSession: async () => ({ sessionId: 'acp-img-bound-1', models: { currentModelId: 'gemini-4-neon-high', availableModels: [] } }),
    prompt: async (p) => {
      await mkdir(join(acpBrainDir, p.sessionId, '.system_generated', 'logs'), { recursive: true })
      await writeFile(join(acpBrainDir, p.sessionId, '.system_generated', 'logs', 'transcript.jsonl'), [
        JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-09T02:00:00Z', content: '<USER_REQUEST>\n分析一下这张 benchmark 架构图\n</USER_REQUEST>' }),
        JSON.stringify({ step_index: 1, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-09T02:00:10Z', content: '这张图展示了底层评测架构。' })
      ].join('\n'))
      for (const fn of listeners1) {
        fn(p.sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: '这张图展示了底层评测架构。' } })
      }
      return { stopReason: 'end_turn' }
    }
  }

  const store1 = createAcpSessionStore({
    acpClient: mockAcp1,
    desktopMirror: createDesktopMirror({ brainDir, env: {}, lsAddress: '', csrfToken: '' }),
    defaultCwd: dir,
    stateDir,
    acpBrainDir
  })

  let originalAttachmentId = ''
  try {
    await store1.handle('session/prompt', {
      payload: {
        args: {
          request: {
            sessionId: 'desktop:conv-img',
            requestId: 'req-img-restart-1',
            content: [
              { type: 'text', text: '分析一下这张 benchmark 架构图' },
              { type: 'image', mediaType: 'image/jpeg', data: fakeJpgBase64, name: 'bench.jpg' }
            ]
          }
        }
      }
    })
    await new Promise((r) => setTimeout(r, 40))
    const page1 = await store1.handle('session/page', { payload: { args: { request: { sessionId: 'desktop:conv-img', maxMessages: 30 } } } })
    const user1 = page1.records.map((r) => r.event).find((e) => e.type === 'user/message' && e.data.content.some((b) => b.text === '分析一下这张 benchmark 架构图'))
    originalAttachmentId = user1?.data?.content?.find((b) => b.type === 'image')?.attachment?.attachmentId || ''
    assert.ok(originalAttachmentId, 'initial message must carry attachmentId')
  } finally {
    store1.close()
  }

  const store2 = createAcpSessionStore({
    acpClient: {
      supportsSystemPromptAppend: true,
      ensureReady: async () => ({ name: 'MockImg2' }),
      onSessionUpdate: () => () => {},
      listSessions: async () => [],
      loadSession: async () => ({})
    },
    desktopMirror: createDesktopMirror({ brainDir, env: {}, lsAddress: '', csrfToken: '' }),
    defaultCwd: dir,
    stateDir,
    acpBrainDir
  })

  try {
    const page2 = await store2.handle('session/page', { payload: { args: { request: { sessionId: 'desktop:conv-img', maxMessages: 30 } } } })
    const replayedUser = page2.records.map((r) => r.event).find((e) => e.type === 'user/message' && e.data.content.some((b) => b.text === '分析一下这张 benchmark 架构图'))
    const replayedImg = replayedUser?.data?.message?.content?.find((b) => b.type === 'image')
    assert.equal(replayedImg?.attachment?.attachmentId, originalAttachmentId, 'replayed user/message after bridge restart MUST preserve image attachment!')
    const fetched = await store2.handle('session/attachment', {
      payload: { args: { request: { sessionId: 'desktop:conv-img', attachment: { attachmentId: originalAttachmentId } } } }
    })
    assert.equal(fetched.data, fakeJpgBase64)
  } finally {
    store2.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('normalizeToolCall maps Antigravity PascalCase rawInput and step summaries for DSHPocket', () => {
  const bash = normalizeToolCall('bash', { CommandLine: 'lark-cli slides +screenshot\necho done', BypassSandbox: true }, { kind: 'execute' })
  assert.equal(bash.name, 'bash')
  assert.equal(JSON.parse(bash.args).command, 'lark-cli slides +screenshot\necho done')

  const read = normalizeToolCall('read_file', { Path: '/Users/ruska/Downloads/bench.md', StartLine: 1 }, { kind: 'read' })
  assert.equal(read.name, 'read_file')
  assert.equal(JSON.parse(read.args).path, '/Users/ruska/Downloads/bench.md')

  const steps = normalizeToolCall('Run update_steps', {
    steps: [
      { status: 'done', title: 'Step A' },
      { status: 'in_progress', title: 'Insert P10 slide' }
    ]
  })
  assert.equal(steps.name, 'update_steps')
  assert.equal(JSON.parse(steps.args).description, 'Insert P10 slide')

  const encodedSteps = normalizeToolCall('update_steps', {
    steps: JSON.stringify([{ status: 'done', title: 'Build P10 slide' }])
  })
  assert.equal(JSON.parse(encodedSteps.args).description, '✓ Build P10 slide')

  const quotedPath = normalizeToolCall('read_file', { Path: '"/Users/ruska/slide.jpg"' })
  assert.equal(JSON.parse(quotedPath.args).path, '/Users/ruska/slide.jpg')

  const parsed = parseDesktopTranscript([
    JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-09T01:00:00Z', content: '<USER_REQUEST>\n检查文件\n</USER_REQUEST>' }),
    JSON.stringify({
      step_index: 1,
      source: 'MODEL',
      type: 'PLANNER_RESPONSE',
      created_at: '2026-12-09T01:00:02Z',
      content: '我先读取下文件内容。',
      tool_calls: [{ name: 'run_command', args: { CommandLine: 'ls -la /tmp' } }]
    })
  ].join('\n'))
  assert.equal(parsed.events[1].type, 'assistant/message')
  assert.equal(parsed.events[2].type, 'tool/call')
  assert.equal(parsed.events[2].data.name, 'bash')
  assert.equal(JSON.parse(parsed.events[2].data.arguments).command, 'ls -la /tmp')
  assert.equal(parsed.events[3].type, 'tool/result')
})

test('remote.mux emits session/follow heartbeat and $events keepalive emit frames', async () => {
  const stateDir = await mkdtemp(join(tmpdir(), 'dsh-mux-keepalive-'))
  const store = createAcpSessionStore({
    acpClient: null,
    desktopMirror: createDesktopMirror({ brainDir: join(stateDir, 'empty'), env: {}, lsAddress: '', csrfToken: '' }),
    defaultCwd: stateDir,
    stateDir
  })
  const srv = await createPocketBridgeServer({
    host: '127.0.0.1',
    port: 0,
    stateDir,
    sessions: store,
    keepaliveIntervalMs: 25
  })
  try {
    const loginRes = await fetch(`http://127.0.0.1:${srv.port}/dsh-pocket-ios/login`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ pin: srv.pin })
    })
    const { deviceToken } = await loginRes.json()

    const frames = await new Promise((resolve, reject) => {
      const sock = netConnect(srv.port, '127.0.0.1')
      const key = randomBytes(16).toString('base64')
      let upgraded = false
      let buf = Buffer.alloc(0)
      const received = []
      const timer = setTimeout(() => { sock.destroy(); resolve(received) }, 350)

      sock.on('connect', () => {
        sock.write(
          `GET /api/remote.mux HTTP/1.1\r\n`
          + `Host: 127.0.0.1:${srv.port}\r\n`
          + `Upgrade: websocket\r\n`
          + `Connection: Upgrade\r\n`
          + `Sec-WebSocket-Key: ${key}\r\n`
          + `Sec-WebSocket-Version: 13\r\n`
          + `x-device-token: ${deviceToken}\r\n\r\n`
        )
      })
      sock.on('data', (chunk) => {
        buf = Buffer.concat([buf, chunk])
        if (!upgraded) {
          const idx = buf.indexOf('\r\n\r\n')
          if (idx < 0) return
          upgraded = true
          buf = buf.subarray(idx + 4)
          sock.write(encodeMaskedClientText(JSON.stringify({ type: 'open', streamId: 's-ev', endpoint: '$events', payload: { args: {} } })))
          sock.write(encodeMaskedClientText(JSON.stringify({ type: 'open', streamId: 's-fol', endpoint: 'session/follow', payload: { args: { request: { sessionId: 'demo-1' } } } })))
        }
        for (;;) {
          const dec = tryDecodeClientFrame(buf)
          if (!dec) break
          buf = dec.rest
          if (dec.opcode === 0x1) {
            received.push(JSON.parse(dec.payload.toString('utf8')))
          } else if (dec.opcode === 0x9) {
            received.push({ opcode: 'ping' })
          }
          const hasHb = received.some((f) => f.streamId === 's-fol' && f.value?.type === 'heartbeat')
          const hasKeepalive = received.some((f) => f.streamId === 's-ev' && f.value?.type === 'emit' && f.value?.event === 'bridge/keepalive')
          const hasPing = received.some((f) => f.opcode === 'ping')
          if (hasHb && hasKeepalive && hasPing) {
            clearTimeout(timer)
            sock.destroy()
            resolve(received)
            return
          }
        }
      })
      sock.on('error', (err) => { clearTimeout(timer); reject(err) })
    })

    assert.ok(frames.some((f) => f.streamId === 's-fol' && f.value?.type === 'heartbeat'), 'session/follow must emit heartbeat frames')
    assert.ok(frames.some((f) => f.streamId === 's-ev' && f.value?.type === 'emit' && f.value?.event === 'bridge/keepalive'), '$events must emit bridge/keepalive frames')
    assert.ok(frames.some((f) => f.opcode === 'ping'), 'mux must send RFC6455 WS ping frames')
  } finally {
    await srv.close()
    store.close()
    await rm(stateDir, { recursive: true, force: true })
  }
})

test('remote.mux suppresses session/follow JSON heartbeat and relaxes $events keepalive for relayed loopback sockets', async () => {
  const stateDir = await mkdtemp(join(tmpdir(), 'dsh-mux-relay-keepalive-'))
  const store = createAcpSessionStore({
    acpClient: null,
    desktopMirror: createDesktopMirror({ brainDir: join(stateDir, 'empty'), env: {}, lsAddress: '', csrfToken: '' }),
    defaultCwd: stateDir,
    stateDir
  })
  const srv = await createPocketBridgeServer({
    host: '127.0.0.1',
    port: 0,
    stateDir,
    sessions: store,
    keepaliveIntervalMs: 25
  })
  try {
    const loginRes = await fetch(`http://127.0.0.1:${srv.port}/dsh-pocket-ios/login`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ pin: srv.pin })
    })
    const { deviceToken } = await loginRes.json()

    const frames = await new Promise((resolve, reject) => {
      const sock = netConnect(srv.port, '127.0.0.1')
      const key = randomBytes(16).toString('base64')
      let upgraded = false
      let buf = Buffer.alloc(0)
      const received = []
      const timer = setTimeout(() => { sock.destroy(); resolve(received) }, 290)

      sock.on('connect', () => {
        sock.write(
          `GET /api/remote.mux HTTP/1.1\r\n`
          + `Host: 127.0.0.1:${srv.port}\r\n`
          + `Upgrade: websocket\r\n`
          + `Connection: Upgrade\r\n`
          + `Sec-WebSocket-Key: ${key}\r\n`
          + `Sec-WebSocket-Version: 13\r\n`
          + `x-device-token: ${deviceToken}\r\n`
          + `x-dsh-relay-transport: 1\r\n\r\n`
        )
      })
      sock.on('data', (chunk) => {
        buf = Buffer.concat([buf, chunk])
        if (!upgraded) {
          const idx = buf.indexOf('\r\n\r\n')
          if (idx < 0) return
          upgraded = true
          buf = buf.subarray(idx + 4)
          sock.write(encodeMaskedClientText(JSON.stringify({ type: 'open', streamId: 's-ev', endpoint: '$events', payload: { args: {} } })))
          sock.write(encodeMaskedClientText(JSON.stringify({ type: 'open', streamId: 's-fol', endpoint: 'session/follow', payload: { args: { request: { sessionId: 'demo-1' } } } })))
        }
        for (;;) {
          const dec = tryDecodeClientFrame(buf)
          if (!dec) break
          buf = dec.rest
          if (dec.opcode === 0x1) {
            received.push(JSON.parse(dec.payload.toString('utf8')))
          } else if (dec.opcode === 0x9) {
            received.push({ opcode: 'ping' })
          }
        }
      })
      sock.on('error', (err) => { clearTimeout(timer); reject(err) })
    })

    assert.equal(frames.some((f) => f.streamId === 's-fol' && f.value?.type === 'heartbeat'), false, 'relayed session/follow must NOT emit JSON heartbeat frames')
    assert.equal(frames.some((f) => f.opcode === 'ping'), false, 'relayed mux socket must skip redundant local WS ping frames')
    assert.ok(frames.some((f) => f.streamId === 's-ev' && f.value?.type === 'emit' && f.value?.event === 'bridge/keepalive'), 'relayed $events must still emit relaxed keepalive every 8 ticks')
  } finally {
    await srv.close()
    store.close()
    await rm(stateDir, { recursive: true, force: true })
  }
})

test('trimRecordsForWsSnapshot caps oversized snapshots below 1 MiB and keeps newest records', () => {
  const bigRecords = Array.from({ length: 40 }, (_, i) => ({
    event: { seq: i + 1, type: 'assistant/message', data: { message: { role: 'assistant', content: `msg-${i}-` + 'x'.repeat(30_000) } } }
  }))
  const { records, trimmed } = trimRecordsForWsSnapshot(bigRecords, MAX_WS_SNAPSHOT_BYTES)
  assert.equal(trimmed, true)
  assert.ok(records.length > 0 && records.length < bigRecords.length)
  assert.equal(records[records.length - 1].event.seq, 40)
  const payloadBytes = Buffer.byteLength(JSON.stringify({ type: 'item', streamId: 's1', value: { type: 'snapshot', records, hasMore: true } }), 'utf8')
  assert.ok(payloadBytes <= MAX_WS_SNAPSHOT_BYTES + 2048, `payloadBytes=${payloadBytes} must stay under cap`)
})

test('AcpClient.prompt resets idle timeout while session/update frames arrive', async () => {
  const fakeScript = `
    import readline from 'node:readline';
    const rl = readline.createInterface({ input: process.stdin });
    rl.on('line', (line) => {
      const msg = JSON.parse(line);
      if (msg.method === 'initialize') {
        process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { agentInfo: { name: 'fake', version: '1' } } }) + '\\n');
      } else if (msg.method === 'session/prompt') {
        const sid = msg.params.sessionId;
        let ticks = 0;
        const iv = setInterval(() => {
          ticks += 1;
          process.stdout.write(JSON.stringify({ jsonrpc: '2.0', method: 'session/update', params: { sessionId: sid, update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'a' } } } }) + '\\n');
          if (ticks >= 4) {
            clearInterval(iv);
            process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { stopReason: 'end_turn' } }) + '\\n');
          }
        }, 45);
      }
    });
  `
  const client = new AcpClient({
    command: process.execPath,
    args: ['--input-type=module', '-e', fakeScript],
    promptIdleTimeoutMs: 120,
    promptMaxTimeoutMs: 1000
  })
  try {
    const res = await client.prompt({ sessionId: 's-long', prompt: [{ type: 'text', text: 'go' }] })
    assert.equal(res.stopReason, 'end_turn')
  } finally {
    await client.close()
  }
})

test('Pocket bridge serves authenticated GET /api/file for local Markdown images and blocks secrets', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-api-file-'))
  const stateDir = join(dir, 'state')
  const imgPath = join(dir, 'sample-concept.jpg')
  const fakeJpg = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46])
  await writeFile(imgPath, fakeJpg)
  const secretPath = join(dir, '.env')
  await writeFile(secretPath, 'API_KEY=sk-secret-do-not-serve\n')

  const store = { handle: () => null, subscribe: () => () => {} }
  const srv = await createPocketBridgeServer({ port: 0, stateDir, sessions: store })
  try {
    const base = `http://127.0.0.1:${srv.port}`

    // 1. Unauthenticated -> 401
    const unauth = await fetch(`${base}/api/file?path=${encodeURIComponent(imgPath)}`)
    assert.equal(unauth.status, 401, 'unauthenticated GET /api/file must return 401')

    // Login with PIN to get auth cookie
    const loginRes = await fetch(`${base}/dsh-pocket-ios/login`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ pin: srv.pin })
    })
    assert.equal(loginRes.status, 200)
    const loginData = await loginRes.json()
    const headers = { 'x-device-token': loginData.deviceToken }

    // 2. Valid local image -> 200 with exact bytes and image/jpeg Content-Type
    const okRes = await fetch(`${base}/api/file?path=${encodeURIComponent(imgPath)}`, { headers })
    assert.equal(okRes.status, 200, 'authenticated GET /api/file must serve local image')
    assert.equal(okRes.headers.get('content-type'), 'image/jpeg')
    const bytes = Buffer.from(await okRes.arrayBuffer())
    assert.deepEqual(bytes, fakeJpg)

    // 3. Missing file -> 404
    const missRes = await fetch(`${base}/api/file?path=${encodeURIComponent(join(dir, 'missing.png'))}`, { headers })
    assert.equal(missRes.status, 404)

    // 4. Sensitive file (.env / bridge pin) -> 403
    const secRes = await fetch(`${base}/api/file?path=${encodeURIComponent(secretPath)}`, { headers })
    assert.equal(secRes.status, 403, 'sensitive dotfiles must be blocked')
    const pinRes = await fetch(`${base}/api/file?path=${encodeURIComponent(join(stateDir, 'pin'))}`, { headers })
    assert.equal(pinRes.status, 403, 'bridge pin file must be blocked')
  } finally {
    await srv.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('Pocket bridge /api/file handles Chinese paths, spaces, tilde expansion, and large 1080x1440 PNG/JPG payloads', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-api-file-cjk-'))
  const stateDir = join(dir, 'state')
  const cjkDir = join(dir, '中文 图册')
  await mkdir(cjkDir, { recursive: true })

  // 构造带合法 PNG 头与 1080x1440 IHDR 的中等体积测试图（~512KB）
  const pngHeader = Buffer.from([
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a,
    0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x04, 0x38, // width = 1080
    0x00, 0x00, 0x05, 0xa0, // height = 1440
    0x08, 0x06, 0x00, 0x00, 0x00
  ])
  const largePng = Buffer.concat([pngHeader, Buffer.alloc(512 * 1024, 0xab)])
  const cjkPngPath = join(cjkDir, '图文 01+封面.png')
  await writeFile(cjkPngPath, largePng)

  const jpgHeader = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46])
  const largeJpg = Buffer.concat([jpgHeader, Buffer.alloc(256 * 1024, 0xcd)])
  const tildeJpgPath = join(cjkDir, '封面 1080x1440.jpg')
  await writeFile(tildeJpgPath, largeJpg)

  const store = { handle: () => null, subscribe: () => () => {} }
  const srv = await createPocketBridgeServer({ port: 0, stateDir, homeDir: dir, sessions: store })
  try {
    const base = `http://127.0.0.1:${srv.port}`
    const loginRes = await fetch(`${base}/dsh-pocket-ios/login`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ pin: srv.pin })
    })
    assert.equal(loginRes.status, 200)
    const { deviceToken } = await loginRes.json()
    const headers = { 'x-device-token': deviceToken }

    // 1. 中文 + 空格 + 加号路径（%2B 编码）+ 大体积 PNG
    const pngRes = await fetch(`${base}/api/file?path=${encodeURIComponent(cjkPngPath)}`, { headers })
    assert.equal(pngRes.status, 200)
    assert.equal(pngRes.headers.get('content-type'), 'image/png')
    assert.equal(Number(pngRes.headers.get('content-length')), largePng.length)
    const pngBytes = Buffer.from(await pngRes.arrayBuffer())
    assert.deepEqual(pngBytes, largePng)

    // 2. ~/ 展开 + 中文空格路径 + JPG
    const tildeQuery = '~/中文 图册/封面 1080x1440.jpg'
    const jpgRes = await fetch(`${base}/api/file?path=${encodeURIComponent(tildeQuery)}`, { headers })
    assert.equal(jpgRes.status, 200)
    assert.equal(jpgRes.headers.get('content-type'), 'image/jpeg')
    const jpgBytes = Buffer.from(await jpgRes.arrayBuffer())
    assert.deepEqual(jpgBytes, largeJpg)
  } finally {
    await srv.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('Desktop mirror fallback reads annotations/*.pbtxt and conversation_summaries.db titles and filters child/archived conversations', async () => {
  const { DatabaseSync } = await import('node:sqlite')
  const root = await mkdtemp(join(tmpdir(), 'dsh-mirror-titles-'))
  const brainDir = join(root, 'brain')
  const annotationsDir = join(root, 'annotations')
  const dbPath = join(root, 'conversation_summaries.db')
  await mkdir(annotationsDir, { recursive: true })

  const mkTranscript = async (id, text) => {
    const dir = join(brainDir, id, '.system_generated', 'logs')
    await mkdir(dir, { recursive: true })
    await writeFile(join(dir, 'transcript.jsonl'),
      JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-10T01:00:00Z', content: `<USER_REQUEST>\n${text}\n</USER_REQUEST>` }) + '\n'
    )
  }

  await mkTranscript('conv-main-1', '你看一下这个项目的记忆哈')
  await mkTranscript('conv-summary-2', '原始首条提示词')
  await mkTranscript('conv-child-3', 'subagent prompt')
  await mkTranscript('conv-archived-4', 'old archived prompt')

  await writeFile(join(annotationsDir, 'conv-main-1.pbtxt'), 'title:"【pob】ios和mac" pinned:true last_user_view_time:{seconds:1796780958 nanos:0}\n')
  await writeFile(join(annotationsDir, 'conv-archived-4.pbtxt'), 'title:"已归档会话" archived:true\n')

  const db = new DatabaseSync(dbPath)
  db.exec(`
    CREATE TABLE conversation_summaries (
      conversation_id text PRIMARY KEY,
      title text NOT NULL DEFAULT "",
      last_modified_time datetime NOT NULL,
      parent_conversation_id text NOT NULL DEFAULT ""
    );
  `)
  db.prepare('INSERT INTO conversation_summaries VALUES (?, ?, ?, ?)').run('conv-main-1', '旧摘要标题', '2026-12-10 00:21:00+00:00', '')
  db.prepare('INSERT INTO conversation_summaries VALUES (?, ?, ?, ?)').run('conv-summary-2', '【onto】北大冷冻电镜科研本体', '2026-12-10 00:20:00+00:00', '')
  db.prepare('INSERT INTO conversation_summaries VALUES (?, ?, ?, ?)').run('conv-child-3', '', '2026-12-10 00:22:00+00:00', 'conv-main-1')
  db.close()

  try {
    const mirror = createDesktopMirror({ brainDir, env: {}, lsAddress: '', csrfToken: '' })
    const sessions = await mirror.listSessions()
    const byId = new Map(sessions.map((s) => [s.sessionId, s]))

    assert.equal(byId.get('desktop:conv-main-1')?.projections?.values?.title, '【pob】ios和mac', 'annotation title must override raw prompt and summary')
    assert.equal(byId.get('desktop:conv-summary-2')?.projections?.values?.title, '【onto】北大冷冻电镜科研本体', 'sqlite summary title must override raw prompt')
    assert.equal(byId.has('desktop:conv-child-3'), false, 'subagent child conversations must be excluded')
    assert.equal(byId.has('desktop:conv-archived-4'), false, 'archived desktop conversations must be excluded')
    assert.ok(mirror.pinnedSessionIds.includes('desktop:conv-main-1'), 'pinned annotation must be preserved')
  } finally {
    await rm(root, { recursive: true, force: true })
  }
})

test('Bound desktop session syncs new Mac desktop turns to mobile timeline and injects delta context into ACP prompts', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-desktop-delta-'))
  const brainDir = join(dir, 'desktop-brain')
  const stateDir = join(dir, 'state')
  const logFile = join(brainDir, 'conv-sync-1', '.system_generated', 'logs', 'transcript.jsonl')
  await mkdir(join(brainDir, 'conv-sync-1', '.system_generated', 'logs'), { recursive: true })

  const initialLines = [
    JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-13T01:00:00Z', content: '<USER_REQUEST>\n昨晚整理完小红书小工具文档\n</USER_REQUEST>' }),
    JSON.stringify({ step_index: 1, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-13T01:01:00Z', content: '已更新2026年度人生小票档案，晚安！' })
  ]
  await writeFile(logFile, initialLines.join('\n') + '\n')

  const listeners = new Set()
  const promptTexts = []
  let shouldFailNextPrompt = false
  const mockAcp = {
    supportsSystemPromptAppend: true,
    ensureReady: async () => ({ name: 'MockDeltaACP' }),
    onSessionUpdate: (fn) => { listeners.add(fn); return () => listeners.delete(fn) },
    listSessions: async () => [],
    newSession: async () => ({ sessionId: 'acp-delta-1', models: { currentModelId: 'gemini-4-neon-high', availableModels: [] } }),
    loadSession: async () => ({}),
    prompt: async (p) => {
      const txt = p.prompt.find((b) => b.type === 'text')?.text ?? ''
      promptTexts.push(txt)
      if (shouldFailNextPrompt) {
        shouldFailNextPrompt = false
        throw new Error('temporary network drop')
      }
      for (const fn of listeners) {
        fn(p.sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: `收到(${promptTexts.length})` } })
      }
      return { stopReason: 'end_turn' }
    }
  }

  const store = createAcpSessionStore({
    acpClient: mockAcp,
    desktopMirror: createDesktopMirror({ brainDir, env: {}, lsAddress: '', csrfToken: '' }),
    defaultCwd: dir,
    stateDir
  })

  const liveEvents = []
  const unsub = store.onTimelineEvent((sid, evt) => {
    if (sid === 'desktop:conv-sync-1') liveEvents.push(evt)
  })

  try {
    // 1. First mobile prompt binds desktop:conv-sync-1 -> acp-delta-1
    await store.handle('session/prompt', {
      payload: { args: { request: { sessionId: 'desktop:conv-sync-1', requestId: 'm1', content: [{ type: 'text', text: '准备规划 DSH Pocket 功能' }] } } }
    })
    await new Promise((r) => setTimeout(r, 40))
    assert.equal(promptTexts.length, 1)
    assert.equal(promptTexts[0], '准备规划 DSH Pocket 功能')

    // 2. User returns to Mac Desktop and does new work in the original conversation
    const addedMacLines = [
      ...initialLines,
      JSON.stringify({ step_index: 2, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-13T02:30:00Z', content: '<USER_REQUEST>\n帮我把 DSH Pocket 1.2.5 的同步方案写出来\n</USER_REQUEST>' }),
      JSON.stringify({
        step_index: 3,
        source: 'MODEL',
        type: 'PLANNER_RESPONSE',
        created_at: '2026-12-13T02:35:00Z',
        content: '已在 Mac 端完成了 1.2.5 同步方案初稿与接口定义。',
        tool_calls: [{ name: 'write_file', args: { Path: '/tmp/sync-plan.md' } }]
      })
    ]
    await writeFile(logFile, addedMacLines.join('\n') + '\n')

    // 3. pollDesktopSession must push new Mac turns to mobile timeline with monotonic seq
    const seqBeforePoll = liveEvents.reduce((m, e) => Math.max(m, e.seq || 0), 0)
    await store.pollDesktopSession('desktop:conv-sync-1')
    const mirroredUser = liveEvents.find((e) => e.type === 'user/message' && e.data?.content?.[0]?.text === '帮我把 DSH Pocket 1.2.5 的同步方案写出来')
    const mirroredAssistant = liveEvents.find((e) => e.type === 'assistant/message' && e.data?.content?.[0]?.text === '已在 Mac 端完成了 1.2.5 同步方案初稿与接口定义。')
    const mirroredToolResult = liveEvents.find((e) => e.type === 'tool/result' && String(e.data?.callId || '').startsWith('desktop-tc-3-'))
    assert.ok(mirroredUser && mirroredUser.seq > seqBeforePoll, 'new Mac user message must stream to mobile with monotonic seq')
    assert.ok(mirroredAssistant && mirroredAssistant.seq > mirroredUser.seq, 'new Mac assistant message must stream to mobile')
    assert.ok(mirroredToolResult && mirroredToolResult.data.message === undefined, 'live tool/result broadcast must omit data.message')

    // 4. If ACP prompt fails, delta cursor must NOT advance so the retry still delivers the delta
    shouldFailNextPrompt = true
    await store.handle('session/prompt', {
      payload: { args: { request: { sessionId: 'desktop:conv-sync-1', requestId: 'm2-fail', content: [{ type: 'text', text: '你的工作进度如何了？' }] } } }
    })
    await new Promise((r) => setTimeout(r, 40))
    assert.equal(promptTexts.length, 2)
    assert.ok(promptTexts[1].includes('[Antigravity 桌面端新增进展同步]'))
    assert.ok(promptTexts[1].includes('已在 Mac 端完成了 1.2.5 同步方案初稿与接口定义。'))
    assert.ok(promptTexts[1].endsWith('\n\n[用户最新消息]\n你的工作进度如何了？'))

    // Retry succeeds -> cursor advances and persists to desktop-bindings.json
    await store.handle('session/prompt', {
      payload: { args: { request: { sessionId: 'desktop:conv-sync-1', requestId: 'm2-ok', content: [{ type: 'text', text: '再问一次进度' }] } } }
    })
    await new Promise((r) => setTimeout(r, 40))
    assert.equal(promptTexts.length, 3)
    assert.ok(promptTexts[2].includes('[Antigravity 桌面端新增进展同步]'), 'retry after failed prompt must re-send unsynced desktop delta')
    assert.ok(promptTexts[2].includes('已在 Mac 端完成了 1.2.5 同步方案初稿与接口定义。'))

    // Verify UI user/message stays clean (no injected delta header)
    const page = await store.handle('session/page', { payload: { args: { request: { sessionId: 'desktop:conv-sync-1', maxMessages: 30 } } } })
    const uiUserTexts = page.records.filter((r) => r.event.type === 'user/message').map((r) => r.event.data.content[0].text)
    assert.ok(uiUserTexts.includes('再问一次进度'))
    assert.ok(!uiUserTexts.some((t) => t.includes('[Antigravity 桌面端新增进展同步]')), 'UI user messages must never include injected sync header')

    // 5. Next mobile prompt with no new Mac activity must NOT re-inject the same delta
    await store.handle('session/prompt', {
      payload: { args: { request: { sessionId: 'desktop:conv-sync-1', requestId: 'm3', content: [{ type: 'text', text: '继续下一步' }] } } }
    })
    await new Promise((r) => setTimeout(r, 40))
    assert.equal(promptTexts.length, 4)
    assert.equal(promptTexts[3], '继续下一步', 'must not repeat already-synced desktop delta')

    // Verify persisted syncedDesktopEventCount in desktop-bindings.json
    const bindings = JSON.parse(await readFile(join(stateDir, 'desktop-bindings.json'), 'utf8'))
    assert.equal(bindings['desktop:conv-sync-1'].syncedDesktopEventCount, 6)
  } finally {
    unsub()
    store.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('Desktop delta sync survives restart, strips injected replay prefixes, merges interleaved timeline, and upgrades legacy bindings', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-delta-restart-'))
  const brainDir = join(dir, 'desktop-brain')
  const acpBrainDir = join(dir, 'acp-brain')
  const stateDir = join(dir, 'state')
  await mkdir(join(brainDir, 'conv-r1', '.system_generated', 'logs'), { recursive: true })
  await mkdir(join(acpBrainDir, 'acp-r1', '.system_generated', 'logs'), { recursive: true })
  await mkdir(stateDir, { recursive: true })

  // Desktop had turn 1 at 01:00, then user returned to Mac at 03:00 AFTER binding updatedAt (02:10)
  const t1 = '2026-12-13T01:00:00Z'
  const t2 = '2026-12-13T02:00:00Z'
  const tBinding = Date.parse('2026-12-13T02:10:00Z')
  const t3 = '2026-12-13T03:00:00Z'
  const t4 = '2026-12-13T04:00:00Z'

  await writeFile(join(brainDir, 'conv-r1', '.system_generated', 'logs', 'transcript.jsonl'), [
    JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: t1, content: '<USER_REQUEST>\n桌面第1轮\n</USER_REQUEST>' }),
    JSON.stringify({ step_index: 1, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-13T01:01:00Z', content: '桌面第1轮回复' }),
    JSON.stringify({ step_index: 2, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: t3, content: '<USER_REQUEST>\n桌面第2轮新增工作\n</USER_REQUEST>' }),
    JSON.stringify({ step_index: 3, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-13T03:05:00Z', content: '桌面第2轮已完成重构' })
  ].join('\n') + '\n')

  // ACP transcript includes a replayed prompt that had an injected delta header
  const injectedRaw = `${buildDesktopDeltaContext([{ type: 'user/message', data: { content: [{ type: 'text', text: '旧增量' }] } }])}\n\n[用户最新消息]\n手机第2轮提问`
  assert.equal(stripInjectedDesktopContext(injectedRaw), '手机第2轮提问')

  await writeFile(join(acpBrainDir, 'acp-r1', '.system_generated', 'logs', 'transcript.jsonl'), [
    JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: t2, content: '<USER_REQUEST>\n手机第1轮提问\n</USER_REQUEST>' }),
    JSON.stringify({ step_index: 1, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-13T02:01:00Z', content: '手机第1轮回复' }),
    JSON.stringify({ step_index: 2, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: t4, content: `<USER_REQUEST>\n${injectedRaw}\n</USER_REQUEST>` }),
    JSON.stringify({ step_index: 3, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-13T04:01:00Z', content: '手机第2轮回复' })
  ].join('\n') + '\n')

  // Legacy binding WITHOUT syncedDesktopEventCount (only updatedAt = 02:10)
  await writeFile(join(stateDir, 'desktop-bindings.json'), JSON.stringify({
    'desktop:conv-r1': { acpSessionId: 'acp-r1', maxSeq: 20, updatedAt: tBinding }
  }))

  const listeners = new Set()
  const promptedTexts = []
  const mockAcp = {
    supportsSystemPromptAppend: true,
    ensureReady: async () => ({ name: 'MockLegacyUpgrade' }),
    onSessionUpdate: (fn) => { listeners.add(fn); return () => listeners.delete(fn) },
    listSessions: async () => [],
    loadSession: async () => ({}),
    prompt: async (p) => {
      promptedTexts.push(p.prompt.find((b) => b.type === 'text')?.text ?? '')
      for (const fn of listeners) {
        fn(p.sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: '已同步桌面重构进展！' } })
      }
      return { stopReason: 'end_turn' }
    }
  }

  const store = createAcpSessionStore({
    acpClient: mockAcp,
    desktopMirror: createDesktopMirror({ brainDir, env: {}, lsAddress: '', csrfToken: '' }),
    defaultCwd: dir,
    stateDir,
    acpBrainDir
  })

  try {
    // 1. Chronological merge & prefix stripping on reload
    const page = await store.handle('session/page', { payload: { args: { request: { sessionId: 'desktop:conv-r1', maxMessages: 30 } } } })
    const texts = page.records
      .filter((r) => r.event.type === 'user/message' || r.event.type === 'assistant/message')
      .map((r) => r.event.data.content[0].text)
    assert.deepEqual(texts, [
      '桌面第1轮', '桌面第1轮回复',
      '手机第1轮提问', '手机第1轮回复',
      '桌面第2轮新增工作', '桌面第2轮已完成重构',
      '手机第2轮提问', '手机第2轮回复'
    ])

    // 2. Prompting after upgrade from legacy binding injects ONLY events after updatedAt (turn at 03:00), not 01:00!
    await store.handle('session/prompt', {
      payload: { args: { request: { sessionId: 'desktop:conv-r1', requestId: 'r-legacy-1', content: [{ type: 'text', text: '重构完下一步干啥？' }] } } }
    })
    await new Promise((r) => setTimeout(r, 40))
    assert.equal(promptedTexts.length, 1)
    assert.ok(promptedTexts[0].includes('桌面第2轮已完成重构'), 'legacy binding must detect post-updatedAt desktop turns')
    assert.ok(!promptedTexts[0].includes('桌面第1轮回复'), 'legacy binding must not re-inject pre-updatedAt desktop turns')
  } finally {
    store.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('Regression: saving one binding preserves legacy updatedAt of other bindings AND session/prompt broadcasts unsynced desktop delta live', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-delta-regression-'))
  const brainDir = join(dir, 'desktop-brain')
  const acpBrainDir = join(dir, 'acp-brain')
  const stateDir = join(dir, 'state')
  await mkdir(join(brainDir, 'conv-a', '.system_generated', 'logs'), { recursive: true })
  await mkdir(join(brainDir, 'conv-b', '.system_generated', 'logs'), { recursive: true })
  await mkdir(stateDir, { recursive: true })

  const legacyUpdatedAtA = Date.parse('2026-12-10T08:00:00Z')
  const logFileB = join(brainDir, 'conv-b', '.system_generated', 'logs', 'transcript.jsonl')
  await writeFile(logFileB, [
    JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-13T01:00:00Z', content: '<USER_REQUEST>\nB桌面第1轮\n</USER_REQUEST>' }),
    JSON.stringify({ step_index: 1, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-13T01:01:00Z', content: 'B桌面第1轮回复' })
  ].join('\n') + '\n')

  await writeFile(join(stateDir, 'desktop-bindings.json'), JSON.stringify({
    'desktop:conv-a': { acpSessionId: 'acp-a', maxSeq: 12, updatedAt: legacyUpdatedAtA }
  }))

  const listeners = new Set()
  const mockAcp = {
    supportsSystemPromptAppend: true,
    ensureReady: async () => ({ name: 'MockRegression' }),
    onSessionUpdate: (fn) => { listeners.add(fn); return () => listeners.delete(fn) },
    listSessions: async () => [],
    newSession: async () => ({ sessionId: 'acp-b' }),
    prompt: async (p) => {
      for (const fn of listeners) {
        fn(p.sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: '收到B' } })
      }
      return { stopReason: 'end_turn' }
    }
  }

  const store = createAcpSessionStore({
    acpClient: mockAcp,
    desktopMirror: createDesktopMirror({ brainDir, env: {}, lsAddress: '', csrfToken: '' }),
    defaultCwd: dir,
    stateDir,
    acpBrainDir
  })

  const liveEvents = []
  const unsub = store.onTimelineEvent((sid, evt) => {
    if (sid === 'desktop:conv-b') liveEvents.push(evt)
  })

  try {
    // 1. Bind & prompt conv-b (triggers saveDesktopBindings)
    await store.handle('session/prompt', {
      payload: { args: { request: { sessionId: 'desktop:conv-b', requestId: 'b1', content: [{ type: 'text', text: '手机首条B' }] } } }
    })
    await new Promise((r) => setTimeout(r, 40))

    // Verify conv-a's legacy updatedAt was NOT clobbered by conv-b's save
    const saved = JSON.parse(await readFile(join(stateDir, 'desktop-bindings.json'), 'utf8'))
    assert.equal(saved['desktop:conv-a'].updatedAt, legacyUpdatedAtA, 'saving conv-b must preserve untouched conv-a updatedAt')
    assert.ok(saved['desktop:conv-b'].updatedAt > legacyUpdatedAtA)

    // 2. Append new Mac turn to conv-b WITHOUT calling pollDesktopSession first, then send mobile prompt directly
    liveEvents.length = 0
    await writeFile(logFileB, [
      JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-13T01:00:00Z', content: '<USER_REQUEST>\nB桌面第1轮\n</USER_REQUEST>' }),
      JSON.stringify({ step_index: 1, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-13T01:01:00Z', content: 'B桌面第1轮回复' }),
      JSON.stringify({ step_index: 2, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-13T02:00:00Z', content: '<USER_REQUEST>\nB桌面新增未轮询消息\n</USER_REQUEST>' }),
      JSON.stringify({ step_index: 3, source: 'MODEL', type: 'PLANNER_RESPONSE', created_at: '2026-12-13T02:01:00Z', content: 'B桌面新增回复' })
    ].join('\n') + '\n')

    await store.handle('session/prompt', {
      payload: { args: { request: { sessionId: 'desktop:conv-b', requestId: 'b2', content: [{ type: 'text', text: '手机续聊B' }] } } }
    })
    await new Promise((r) => setTimeout(r, 40))

    // Live subscribers MUST have received the newly added Mac events BEFORE the mobile prompt
    const liveTexts = liveEvents
      .filter((e) => e.type === 'user/message' || e.type === 'assistant/message')
      .map((e) => e.data?.content?.[0]?.text)
    assert.deepEqual(liveTexts, ['B桌面新增未轮询消息', 'B桌面新增回复', '手机续聊B', '收到B'])
  } finally {
    unsub()
    store.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('ACP session store emits real-time assistant-stream start/chunk/end frames during prompt', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'dsh-acp-stream-'))
  let onUpdate = null
  const fakeAcp = {
    onSessionUpdate: (fn) => { onUpdate = fn; return () => { onUpdate = null } },
    ensureReady: async () => {},
    listSessions: async () => [],
    newSession: async () => ({ sessionId: 'acp-stream-1' }),
    setMode: async () => {},
    prompt: async ({ sessionId }) => {
      onUpdate?.(sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: '流式' } })
      onUpdate?.(sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: '输出' } })
      return { stopReason: 'end_turn' }
    }
  }
  const store = createAcpSessionStore({
    acpClient: fakeAcp,
    desktopMirror: createDesktopMirror({ brainDir: join(dir, 'empty'), env: {}, lsAddress: '', csrfToken: '' }),
    defaultCwd: dir,
    stateDir: join(dir, 'state')
  })
  const streamFrames = []
  const unsub = store.onAssistantStream((sid, frame) => {
    if (sid === 'acp-stream-1') streamFrames.push(frame)
  })
  try {
    await store.handle('session/create', { payload: { args: { request: {} } } })
    await store.handle('session/prompt', {
      payload: { args: { request: { sessionId: 'acp-stream-1', requestId: 'r1', content: [{ type: 'text', text: '测试流式' }] } } }
    })
    await new Promise((r) => setTimeout(r, 40))

    assert.equal(streamFrames[0]?.type, 'start')
    assert.equal(streamFrames[1]?.type, 'chunk')
    assert.equal(streamFrames[1]?.chunk?.type, 'text-delta')
    assert.equal(streamFrames[1]?.chunk?.text, '流式')
    assert.equal(streamFrames[2]?.chunk?.text, '输出')
    assert.equal(streamFrames[3]?.type, 'end')
  } finally {
    unsub()
    store.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('ACP session store persists archived, pinned, and renamed sessions across restarts', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'acp-workspace-state-'))
  const stateDir = join(dir, 'state')
  const makeAcp = () => ({
    onSessionUpdate: () => () => {},
    ensureReady: async () => {},
    listSessions: async () => [
      { sessionId: 'acp-old-1', title: '旧会话 1', updatedAt: '2026-12-13T01:00:00Z', cwd: dir },
      { sessionId: 'acp-keep-2', title: '保留会话 2', updatedAt: '2026-12-13T02:00:00Z', cwd: dir }
    ]
  })
  const makeMirror = () => createDesktopMirror({ brainDir: join(dir, 'empty'), env: {}, lsAddress: '', csrfToken: '' })

  const store1 = createAcpSessionStore({ acpClient: makeAcp(), desktopMirror: makeMirror(), defaultCwd: dir, stateDir })
  try {
    const archiveRes = await store1.handle('workspace/archiveSession', { payload: { args: { request: { sessionId: 'acp-old-1' } } } })
    assert.deepEqual(archiveRes.archivedSessionIds, ['acp-old-1'])
    const pinRes = await store1.handle('workspace/pinSession', { payload: { args: { request: { sessionId: 'acp-keep-2' } } } })
    assert.deepEqual(pinRes.pinnedSessionIds, ['acp-keep-2'])
    await store1.handle('session/rename', { payload: { args: { request: { sessionId: 'acp-keep-2', title: '已重命名会话' } } } })
  } finally {
    store1.close()
  }

  // Simulate LaunchAgent restart with fresh store pointing to same stateDir
  const store2 = createAcpSessionStore({ acpClient: makeAcp(), desktopMirror: makeMirror(), defaultCwd: dir, stateDir })
  try {
    const listRes = await store2.handle('session/list', { payload: { args: { _request: { excludeArchived: true } } } })
    assert.deepEqual(listRes.items.map((s) => s.sessionId), ['acp-keep-2'])
    assert.equal(listRes.items[0]?.projections?.values?.title, '已重命名会话')
    assert.deepEqual(listRes.archivedSessionIds, ['acp-old-1'])
    assert.deepEqual(listRes.pinnedSessionIds, ['acp-keep-2'])

    await store2.handle('workspace/unarchiveSession', { payload: { args: { request: { sessionId: 'acp-old-1' } } } })
  } finally {
    store2.close()
  }

  const store3 = createAcpSessionStore({ acpClient: makeAcp(), desktopMirror: makeMirror(), defaultCwd: dir, stateDir })
  try {
    const listRes = await store3.handle('session/list', { payload: { args: { _request: { excludeArchived: true } } } })
    assert.deepEqual(listRes.items.map((s) => s.sessionId), ['acp-keep-2', 'acp-old-1'])
    assert.deepEqual(listRes.archivedSessionIds, [])
  } finally {
    store3.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('Desktop mirror resolves real workspace_uris and ACP store filters ephemeral/root junk workspaces', async () => {
  const { DatabaseSync } = await import('node:sqlite')
  const root = await mkdtemp(join(tmpdir(), 'dsh-real-workspaces-'))
  const brainDir = join(root, 'brain')
  const dbPath = join(root, 'conversation_summaries.db')
  const defaultProj = '/Users/ruska/projects/main-app'

  const mkTranscript = async (id, text) => {
    const dir = join(brainDir, id, '.system_generated', 'logs')
    await mkdir(dir, { recursive: true })
    await writeFile(join(dir, 'transcript.jsonl'),
      JSON.stringify({ step_index: 0, source: 'USER_EXPLICIT', type: 'USER_INPUT', created_at: '2026-12-13T10:00:00Z', content: `<USER_REQUEST>\n${text}\n</USER_REQUEST>` }) + '\n'
    )
  }

  await mkTranscript('conv-onto', '本体项目任务')
  await mkTranscript('conv-outside', '随便问个问题')

  const db = new DatabaseSync(dbPath)
  db.exec(`
    CREATE TABLE conversation_summaries (
      conversation_id text PRIMARY KEY,
      title text NOT NULL DEFAULT "",
      last_modified_time datetime NOT NULL,
      parent_conversation_id text NOT NULL DEFAULT "",
      workspace_uris text NOT NULL DEFAULT ""
    );
  `)
  db.prepare('INSERT INTO conversation_summaries VALUES (?, ?, ?, ?, ?)').run(
    'conv-onto', '本体项目', '2026-12-13 10:00:00+00:00', '', '["file:///Users/ruska/projects/10-products/ontology/onto"]'
  )
  db.prepare('INSERT INTO conversation_summaries VALUES (?, ?, ?, ?, ?)').run(
    'conv-outside', '通用问题', '2026-12-13 09:00:00+00:00', '', ''
  )
  db.close()

  const mirror = createDesktopMirror({ brainDir, env: {}, lsAddress: '', csrfToken: '' })
  const store = createAcpSessionStore({
    acpClient: {
      onSessionUpdate: () => () => {},
      ensureReady: async () => {},
      listSessions: async () => [
        { sessionId: 'acp-real', title: '真实项目', updatedAt: '2026-12-13T11:00:00Z', cwd: '/Users/ruska/projects/30-platforms/macos/notta' },
        { sessionId: 'acp-temp', title: '临时测试', updatedAt: '2026-12-13T11:01:00Z', cwd: '/var/folders/5p/abc/T/notta-acp-live-SuCkMf' },
        { sessionId: 'acp-scratch', title: 'Scratch', updatedAt: '2026-12-13T11:02:00Z', cwd: '/Users/ruska/.gemini/antigravity/brain/bc0e/scratch' },
        { sessionId: 'acp-root', title: '根目录历史', updatedAt: '2026-12-13T10:30:00Z', cwd: '/' }
      ]
    },
    desktopMirror: mirror,
    defaultCwd: defaultProj
  })

  try {
    const listRes = await store.handle('session/list', { payload: { args: { _request: { excludeArchived: true } } } })
    const byId = new Map(listRes.items.map((s) => [s.sessionId, s]))

    assert.equal(byId.get('desktop:conv-onto')?.cwd, '/Users/ruska/projects/10-products/ontology/onto', 'desktop session should use real project cwd instead of brainDir')
    assert.equal(byId.get('desktop:conv-outside')?.cwd, null, 'outside-of-project desktop session should have null cwd instead of brainDir')
    assert.equal(byId.has('acp-temp'), false, 'ephemeral /var/folders temp session must be filtered out')
    assert.equal(byId.has('acp-scratch'), false, 'internal brain scratch session must be filtered out')
    assert.equal(byId.get('acp-root')?.cwd, null, 'bare root / session should fold into null cwd instead of creating a / workspace')
    assert.equal(byId.get('acp-real')?.cwd, '/Users/ruska/projects/30-platforms/macos/notta')

    const baseline = await store.workspaceBaseline('s1')
    const wsPaths = baseline.value.value.items.map((w) => w.path)
    assert.ok(wsPaths.includes('/Users/ruska/projects/10-products/ontology/onto'), 'baseline should include real desktop workspace')
    assert.ok(!wsPaths.includes('/'), 'baseline must not include bare root / workspace')
    assert.ok(!wsPaths.some((p) => p.includes('notta-acp-live')), 'baseline must not include ephemeral temp workspace')
  } finally {
    store.close()
    await rm(root, { recursive: true, force: true })
  }
})

test('parseAcpCommandSpec tokenizes generic ACP commands (Claude Code, Codex, Gemini CLI) without injecting agy args', () => {
  const claude = parseAcpCommandSpec('npx -y @zed-industries/claude-code-acp')
  assert.deepEqual(claude, {
    command: 'npx',
    args: ['-y', '@zed-industries/claude-code-acp'],
    isAntigravity: false
  })

  const codex = parseAcpCommandSpec('npx -y @zed-industries/codex-acp')
  assert.deepEqual(codex, {
    command: 'npx',
    args: ['-y', '@zed-industries/codex-acp'],
    isAntigravity: false
  })

  const gemini = parseAcpCommandSpec('gemini --experimental-acp')
  assert.deepEqual(gemini, {
    command: 'gemini',
    args: ['--experimental-acp'],
    isAntigravity: false
  })

  const singleBin = parseAcpCommandSpec('claude-code-acp')
  assert.deepEqual(singleBin, {
    command: 'claude-code-acp',
    args: [],
    isAntigravity: false
  })

  const quotedPath = parseAcpCommandSpec('"/Applications/My Agent/bin/agent" --stdio --mode "fast"')
  assert.deepEqual(quotedPath, {
    command: '/Applications/My Agent/bin/agent',
    args: ['--stdio', '--mode', 'fast'],
    isAntigravity: false
  })

  const agyBare = parseAcpCommandSpec('/Users/demo/.local/bin/agy')
  assert.deepEqual(agyBare, {
    command: '/Users/demo/.local/bin/agy',
    args: ['acp'],
    isAntigravity: true
  })

  assert.deepEqual(splitCommandTokens('  a   "b c" \'d e\'  '), ['a', 'b c', 'd e'])
})

test('Pocket bridge handles Chinese hostnames safely across whoami, login, and /api/* responses', async () => {
  const stateDir = await mkdtemp(join(tmpdir(), 'acp-unicode-host-'))
  const sessions = {
    handle(method) {
      if (method === 'session/list') return { sessions: [] }
      return null
    }
  }
  const bridge = await createPocketBridgeServer({
    host: '127.0.0.1',
    port: 0,
    hostname: '书房电脑',
    stateDir,
    sessions
  })
  try {
    assert.match(bridge.instanceId, /^agy-acp-[0-9a-f]{8}$/, 'pure-Chinese hostname must hash instead of degrading to agy-acp-')
    assert.equal(bridge.machineLabel, 'Antigravity (书房电脑)')

    const base = `http://127.0.0.1:${bridge.port}`
    const whoamiRes = await fetch(`${base}/dsh-pocket-ios/whoami`)
    assert.equal(whoamiRes.status, 200)
    const whoamiMachineHeader = whoamiRes.headers.get('x-dsh-machine')
    assert.ok(whoamiMachineHeader, 'whoami must include x-dsh-machine header')
    validateHeaderValue('x-dsh-machine', whoamiMachineHeader)
    assert.match(whoamiMachineHeader, /^[\x20-\x7e]+$/)
    assert.equal(whoamiRes.headers.get('x-dsh-instance'), bridge.instanceId)
    const whoamiBody = await whoamiRes.json()
    assert.equal(whoamiBody.ok, true)
    assert.equal(whoamiBody.value.machineName, 'Antigravity (书房电脑)')
    assert.equal(whoamiBody.value.instanceId, bridge.instanceId)

    const loginRes = await fetch(`${base}/dsh-pocket-ios/login`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ pin: bridge.pin })
    })
    assert.equal(loginRes.status, 200)
    const loginMachineHeader = loginRes.headers.get('x-dsh-machine')
    validateHeaderValue('x-dsh-machine', loginMachineHeader)
    assert.equal(loginMachineHeader, whoamiMachineHeader)
    const loginBody = await loginRes.json()
    assert.equal(loginBody.ok, true)
    assert.equal(loginBody.hostname, 'Antigravity (书房电脑)')

    const apiRes = await fetch(`${base}/api/session/list`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'x-device-token': loginBody.deviceToken
      },
      body: JSON.stringify({ rpcId: 'unicode-1' })
    })
    assert.equal(apiRes.status, 200)
    validateHeaderValue('x-dsh-machine', apiRes.headers.get('x-dsh-machine'))
    const apiBody = await apiRes.json()
    assert.equal(apiBody.rpcId, 'unicode-1')
    assert.deepEqual(apiBody.result.value, { sessions: [] })
  } finally {
    await bridge.close()
    await rm(stateDir, { recursive: true, force: true })
  }
})
