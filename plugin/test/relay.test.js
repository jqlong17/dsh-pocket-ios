import test from 'node:test'
import assert from 'node:assert/strict'
import http from 'node:http'
import crypto from 'node:crypto'
import zlib from 'node:zlib'
import { mkdtemp, rm, stat } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
  DEFAULT_RELAY_URL,
  RELAY_HEADER_BYTES,
  RELAY_IV_BYTES,
  RELAY_MAX_FRAME_BYTES,
  RELAY_MAX_PLAINTEXT_CHUNK_BYTES,
  RELAY_TAG_BYTES,
  RELAY_KEEPALIVE_MS,
  RELAY_RECONNECT_STEPS_MS,
  RELAY_RETRY_AFTER_MIN_MS,
  RELAY_RETRY_AFTER_MAX_MS,
  RELAY_STREAM_FLUSH_MS,
  RELAY_STREAM_MAX_BATCH_BYTES,
  FrameReassembler,
  StreamFrameCoalescer,
  buildRelayHealthURL,
  buildRelayPairingURI,
  buildRelayWebSocketURL,
  computeReconnectDelayMs,
  decodeEncryptedFrame,
  decodeRelayKey,
  encodeEncryptedFrames,
  extractRetryHintFromFailure,
  generateRelayCredentials,
  normalizeRelayBaseURL,
  parseHealthQuotaRetryAfter,
  parseRelayPairingURI,
  parseRetryAfterMs,
  createRelayClient,
  replaceAuthCookie,
} from '../lib/relay.js'
import { createPocketBridgeServer } from '../lib/acp/pocket-server.js'
import { parseAcpArgs, readOrCreateAcpRelayConfig } from '../lib/acp/cli.js'
import { buildDaemonForwardArgs } from '../lib/acp/daemon.js'

test('generateRelayCredentials returns valid URL-safe values and 32-byte key', () => {
  const creds = generateRelayCredentials()
  assert.equal(creds.relayUrl, DEFAULT_RELAY_URL)
  assert.match(creds.roomId, /^[a-zA-Z0-9_-]{16,64}$/)
  assert.match(creds.token, /^[a-zA-Z0-9_-]{24,128}$/)
  const keyBuf = decodeRelayKey(creds.key)
  assert.ok(keyBuf)
  assert.equal(keyBuf.length, 32)
})

test('normalizeRelayBaseURL converts https/http to wss/ws and strips trailing slash', () => {
  assert.equal(normalizeRelayBaseURL('https://relay.pobbot.com/'), 'wss://relay.pobbot.com')
  assert.equal(normalizeRelayBaseURL('http://127.0.0.1:8787///'), 'ws://127.0.0.1:8787')
  assert.equal(normalizeRelayBaseURL('wss://my-relay.example.com:8443/'), 'wss://my-relay.example.com:8443')
  assert.equal(normalizeRelayBaseURL('ftp://relay.pobbot.com'), null)
  assert.equal(normalizeRelayBaseURL(''), null)
})

test('buildRelayWebSocketURL matches pob-relay /r/dsh/<room_id> contract', () => {
  const creds = generateRelayCredentials()
  const url = new URL(buildRelayWebSocketURL({ ...creds, role: 'host' }))
  assert.equal(url.protocol, 'wss:')
  assert.equal(url.host, 'relay.pobbot.com')
  assert.equal(url.pathname, `/r/dsh/${creds.roomId}`)
  assert.equal(url.searchParams.get('role'), 'host')
  assert.equal(url.searchParams.get('token'), creds.token)
})

test('pairing URI round-trips all fields including optional pairToken and name', () => {
  const creds = generateRelayCredentials({ relayUrl: 'wss://self.example.com:9443' })
  const uri = buildRelayPairingURI({
    ...creds,
    pairToken: 'pair_abc123',
    name: 'MacBook-Pro',
  })
  assert.ok(uri.startsWith('dsh-pocket://relay?'))
  const parsed = parseRelayPairingURI(uri)
  assert.deepEqual(parsed, {
    relayUrl: 'wss://self.example.com:9443',
    roomId: creds.roomId,
    token: creds.token,
    key: creds.key,
    pairToken: 'pair_abc123',
    name: 'MacBook-Pro',
  })
})

test('AES-256-GCM encrypt/decrypt round-trip and wrong-key/tampered-AAD rejection', () => {
  const key = crypto.randomBytes(32)
  const wrongKey = crypto.randomBytes(32)
  const payload = { t: 'http_req', id: 'req-1', method: 'GET', path: '/api/ping', text: '你好 E2EE 🚀' }

  const frames = encodeEncryptedFrames(payload, key, { msgId: 42 })
  assert.equal(frames.length, 1)
  const frame = frames[0]
  assert.ok(frame.length >= RELAY_HEADER_BYTES + RELAY_IV_BYTES + RELAY_TAG_BYTES)

  // Ensure plaintext is NOT visible in wire frame
  assert.equal(frame.includes(Buffer.from('http_req')), false)
  assert.equal(frame.includes(Buffer.from('/api/ping')), false)

  // Valid decryption
  const decoded = decodeEncryptedFrame(frame, key)
  assert.equal(decoded.msgId, 42)
  assert.equal(decoded.chunkIdx, 0)
  assert.equal(decoded.chunkCount, 1)
  assert.deepEqual(JSON.parse(decoded.chunk.toString('utf8')), payload)

  // Wrong key must throw
  assert.throws(() => decodeEncryptedFrame(frame, wrongKey))

  // Tampered header (AAD) must throw
  const tamperedHeader = Buffer.from(frame)
  tamperedHeader[1] ^= 0x01
  assert.throws(() => decodeEncryptedFrame(tamperedHeader, key))

  // Tampered ciphertext must throw
  const tamperedBody = Buffer.from(frame)
  tamperedBody[tamperedBody.length - 1] ^= 0x80
  assert.throws(() => decodeEncryptedFrame(tamperedBody, key))
})

test('chunking splits payloads > 200 KiB under 256 KiB frame cap and reassembles out-of-order', () => {
  const key = crypto.randomBytes(32)
  const bigData = crypto.randomBytes(512 * 1024) // 512 KiB
  const frames = encodeEncryptedFrames(bigData, key, { msgId: 7 })
  assert.equal(frames.length, Math.ceil(bigData.length / RELAY_MAX_PLAINTEXT_CHUNK_BYTES))
  for (const f of frames) {
    assert.ok(f.length <= RELAY_MAX_FRAME_BYTES, `frame ${f.length} exceeds 256 KiB`)
  }

  const reassembler = new FrameReassembler(key)
  // Deliver out-of-order: reverse order
  let result = null
  for (let i = frames.length - 1; i >= 0; i--) {
    result = reassembler.push(frames[i])
    if (i > 0) assert.equal(result, null)
  }
  assert.ok(Buffer.isBuffer(result))
  assert.ok(result.equals(bigData))
})

test('createRelayClient bridges http_req to local HTTP server over mock WebSocket', async () => {
  const server = http.createServer((req, res) => {
    const chunks = []
    req.on('data', (c) => chunks.push(c))
    req.on('end', () => {
      res.writeHead(200, {
        'content-type': 'application/json',
        'set-cookie': ['dsh-auth=tok1; Path=/', 'dsh-pocket-device=dev1; Path=/'],
      })
      res.end(JSON.stringify({
        ok: true,
        method: req.method,
        url: req.url,
        echo: Buffer.concat(chunks).toString('utf8'),
      }))
    })
  })
  await new Promise((r) => server.listen(0, '127.0.0.1', r))
  const port = server.address().port

  const creds = generateRelayCredentials({ relayUrl: 'ws://127.0.0.1:9999' })
  const keyBuf = decodeRelayKey(creds.key)
  const sentFrames = []
  let createdWs = null

  class FakeWS {
    constructor(url) {
      this.url = url
      this.readyState = 1
      createdWs = this
      queueMicrotask(() => this.onopen?.())
    }
    send(data) {
      sentFrames.push(data)
    }
    close() {
      this.readyState = 3
      this.onclose?.({ code: 1000, reason: 'closed' })
    }
  }

  const client = createRelayClient({
    ...creds,
    localBaseUrl: `http://127.0.0.1:${port}`,
    WebSocketImpl: FakeWS,
    keepaliveMs: 60_000,
  })
  client.start()
  await new Promise((r) => setTimeout(r, 20))
  assert.equal(client.status().state, 'connected')

  // Simulate presence update
  createdWs.onmessage({ data: JSON.stringify({ t: 'peer_state', role: 'client', online: true, count: 1 }) })
  assert.equal(client.status().clientOnline, true)
  assert.equal(client.status().clientCount, 1)

  // Send encrypted http_req
  const [reqFrame] = encodeEncryptedFrames({
    t: 'http_req',
    id: 'r1',
    method: 'POST',
    path: '/api/echo?x=1',
    headers: { 'content-type': 'application/json' },
    body_b64: Buffer.from('{"hi":"dsh"}').toString('base64'),
  }, keyBuf)
  createdWs.onmessage({ data: reqFrame })

  await new Promise((r) => setTimeout(r, 50))
  assert.equal(sentFrames.length, 1)
  const resReassembler = new FrameReassembler(keyBuf)
  const replyBuf = resReassembler.push(sentFrames[0])
  const reply = JSON.parse(replyBuf.toString('utf8'))
  assert.equal(reply.t, 'http_res')
  assert.equal(reply.id, 'r1')
  assert.equal(reply.status, 200)
  assert.deepEqual(reply.set_cookies, ['dsh-auth=tok1; Path=/', 'dsh-pocket-device=dev1; Path=/'])
  const body = JSON.parse(Buffer.from(reply.body_b64, 'base64').toString('utf8'))
  assert.equal(body.ok, true)
  assert.equal(body.method, 'POST')
  assert.equal(body.url, '/api/echo?x=1')
  assert.equal(body.echo, '{"hi":"dsh"}')

  client.stop()
  await new Promise((r) => server.close(r))
})

test('ACP bridge CLI defaults to relay always-on and supports --no-relay / --relay / --relay-url', async () => {
  const defaultOpts = parseAcpArgs(['acp', '--tailscale', '--daemon'])
  assert.equal(defaultOpts.relay, true)
  assert.equal(defaultOpts.relayPrimary, false)
  assert.equal(defaultOpts.relayUrl, DEFAULT_RELAY_URL)
  assert.equal(buildDaemonForwardArgs(defaultOpts).includes('--no-relay'), false)

  const noRelayOpts = parseAcpArgs(['acp', '--tailscale', '--no-relay', '--daemon'])
  assert.equal(noRelayOpts.relay, false)
  assert.equal(buildDaemonForwardArgs(noRelayOpts).includes('--no-relay'), true)

  const relayPrimaryOpts = parseAcpArgs(['acp', '--relay', '--relay-url', 'https://self.relay.test/', '--daemon'])
  assert.equal(relayPrimaryOpts.relay, true)
  assert.equal(relayPrimaryOpts.relayPrimary, true)
  assert.equal(relayPrimaryOpts.relayUrl, 'wss://self.relay.test')
  const fwd = buildDaemonForwardArgs(relayPrimaryOpts)
  assert.ok(fwd.includes('--relay'))
  assert.ok(fwd.includes('--relay-url'))
  assert.ok(fwd.includes('wss://self.relay.test'))

  const dir = await mkdtemp(join(tmpdir(), 'acp-relay-cfg-'))
  try {
    const first = await readOrCreateAcpRelayConfig(dir)
    const second = await readOrCreateAcpRelayConfig(dir)
    assert.deepEqual(first, second)
    const st = await stat(join(dir, 'relay.json'))
    assert.equal(st.mode & 0o777, 0o600)
  } finally {
    await rm(dir, { recursive: true, force: true })
  }
})

test('ACP pocket-server over E2EE Relay serves whoami(kind=acp), pair, cli.pair(relay), and /api/remote.mux streaming', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'acp-relay-e2e-'))
  const creds = generateRelayCredentials({ relayUrl: 'ws://127.0.0.1:9999' })
  const keyBuf = decodeRelayKey(creds.key)
  let relayClient = null

  const fakeSessions = {
    handle(method) {
      if (method === 'session/list') return { sessions: [{ sessionId: 's1', title: 'ACP Test', running: false }] }
      return { ok: true }
    },
    subscribe() { return () => {} },
    getSessionSnapshot() { return { records: [], seq: 0 } },
    getWorkspaceSnapshot() { return { sessions: [] } },
  }

  const bridge = await createPocketBridgeServer({
    host: '127.0.0.1',
    port: 0,
    stateDir: dir,
    machineName: 'Antigravity (TestMac.local)',
    instanceId: 'agy-acp-testmac',
    sessions: fakeSessions,
    getRelayStatus: () => ({
      enabled: true,
      state: relayClient?.status().state ?? 'connecting',
      relayUrl: creds.relayUrl,
      roomId: creds.roomId,
      clientOnline: false,
      clientCount: 0,
      error: null,
    }),
    buildRelayPairUrl: (pairToken) => buildRelayPairingURI({
      ...creds,
      pairToken,
      name: 'Antigravity (TestMac.local)',
    }),
  })

  const sentFrames = []
  let relayWs = null
  const RealWS = globalThis.WebSocket

  class MockRelayOrLocalWS {
    constructor(url, opts) {
      if (String(url).startsWith('ws://127.0.0.1:9999')) {
        this.url = url
        this.readyState = 1
        relayWs = this
        queueMicrotask(() => this.onopen?.())
        return this
      }
      return new RealWS(url, opts)
    }
    send(data) { sentFrames.push(data) }
    close() {
      this.readyState = 3
      this.onclose?.({ code: 1000, reason: 'closed' })
    }
  }

  relayClient = createRelayClient({
    ...creds,
    localBaseUrl: `http://127.0.0.1:${bridge.port}`,
    WebSocketImpl: MockRelayOrLocalWS,
    keepaliveMs: 60_000,
  })
  relayClient.start()
  await new Promise((r) => setTimeout(r, 20))

  const sendRelayEnvelope = async (obj) => {
    const before = sentFrames.length
    const [frame] = encodeEncryptedFrames(obj, keyBuf)
    relayWs.onmessage({ data: frame })
    const deadline = Date.now() + 2000
    while (sentFrames.length === before && Date.now() < deadline) {
      await new Promise((r) => setTimeout(r, 15))
    }
    assert.ok(sentFrames.length > before, `timed out waiting for relay response to ${obj.t}`)
    const reassembler = new FrameReassembler(keyBuf)
    return JSON.parse(reassembler.push(sentFrames[sentFrames.length - 1]).toString('utf8'))
  }

  try {
    // 1) /health exposes secret-free relay status
    const healthRes = await fetch(`http://127.0.0.1:${bridge.port}/health`)
    const health = await healthRes.json()
    assert.equal(health.relay.enabled, true)
    assert.equal(health.relay.state, 'connected')
    assert.equal(health.relay.roomId, creds.roomId)
    assert.equal(health.relay.token, undefined)
    assert.equal(health.relay.key, undefined)

    // 2) cli.pair({ relay: true }) produces a valid dsh-pocket://relay URI
    const pairCliRes = await fetch(`http://127.0.0.1:${bridge.port}/dsh-pocket-ios/cli.pair`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ relay: true }),
    })
    const pairCli = await pairCliRes.json()
    assert.equal(pairCli.ok, true)
    assert.equal(pairCli.relay, true)
    const parsedUri = parseRelayPairingURI(pairCli.url)
    assert.equal(parsedUri.roomId, creds.roomId)
    assert.ok(parsedUri.pairToken)

    // 3) whoami over Relay returns kind=acp + instanceId + x-dsh-machine header
    const whoamiReply = await sendRelayEnvelope({
      t: 'http_req',
      id: 'acp-whoami',
      method: 'GET',
      path: '/dsh-pocket-ios/whoami',
      headers: {},
    })
    assert.equal(whoamiReply.status, 200)
    assert.equal(whoamiReply.headers['x-dsh-machine'], 'Antigravity (TestMac.local)')
    assert.equal(whoamiReply.headers['x-dsh-instance'], 'agy-acp-testmac')
    const whoamiBody = JSON.parse(Buffer.from(whoamiReply.body_b64, 'base64').toString('utf8'))
    assert.equal(whoamiBody.value.kind, 'acp')
    assert.equal(whoamiBody.value.instanceId, 'agy-acp-testmac')

    // 4) pair over Relay issues dsh-auth & dsh-acp-device cookies
    const pairReply = await sendRelayEnvelope({
      t: 'http_req',
      id: 'acp-pair',
      method: 'POST',
      path: '/dsh-pocket-ios/pair',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body_b64: Buffer.from(`token=${encodeURIComponent(parsedUri.pairToken)}`).toString('base64'),
    })
    assert.equal(pairReply.status, 200)
    assert.ok(pairReply.set_cookies.some((c) => c.startsWith('dsh-auth=')))
    assert.ok(pairReply.set_cookies.some((c) => c.startsWith('dsh-acp-device=')))
    const cookieHeader = pairReply.set_cookies.map((c) => c.split(';')[0]).join('; ')

    // 5) WebSocket /api/remote.mux over Relay opens cleanly with auth cookie
    const wsOpened = await sendRelayEnvelope({
      t: 'ws_open',
      id: 'mux-1',
      path: '/api/remote.mux',
      headers: { Cookie: cookieHeader },
    })
    assert.equal(wsOpened.t, 'ws_opened')
    assert.equal(wsOpened.id, 'mux-1')
  } finally {
    relayClient.stop()
    await bridge.close()
    await rm(dir, { recursive: true, force: true })
  }
})

test('StreamFrameCoalescer batches high-frequency chunks, flushes immediately on size threshold or stream end', async () => {
  const batches = []
  const coalescer = new StreamFrameCoalescer({
    flushMs: 60,
    maxBatchBytes: 64,
    onFlush: (items) => batches.push(items),
  })

  // 1) Burst of 10 small chunks within <60ms -> coalesced into 1 batch
  for (let i = 0; i < 10; i++) {
    coalescer.push(`tok-${i}|`, 6) // 60 bytes < 64
  }
  assert.equal(batches.length, 0, 'should still be buffered inside 60ms window')
  await new Promise((r) => setTimeout(r, 85))
  assert.equal(batches.length, 1)
  assert.equal(batches[0].join(''), 'tok-0|tok-1|tok-2|tok-3|tok-4|tok-5|tok-6|tok-7|tok-8|tok-9|')

  // 2) Exceeding maxBatchBytes flushes immediately without waiting 60ms
  coalescer.push('A'.repeat(40), 40)
  assert.equal(batches.length, 1)
  coalescer.push('B'.repeat(30), 30)
  assert.equal(batches.length, 2, 'should flush immediately on hitting byte threshold')
  assert.equal(batches[1].join(''), 'A'.repeat(40) + 'B'.repeat(30))

  // 3) Stream end flushes immediately without waiting 60ms
  coalescer.push('final-chunk', 11)
  assert.equal(batches.length, 2)
  coalescer.flush()
  assert.equal(batches.length, 3, 'flush() on stream end must emit immediately')
  assert.deepEqual(batches[2], ['final-chunk'])
})

test('createRelayClient coalesces SSE stream chunks and WS batch deltas while sending normal JSON immediately', async () => {
  const server = http.createServer((req, res) => {
    if (req.url === '/json') {
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ ok: true }))
      return
    }
    if (req.url === '/sse') {
      res.writeHead(200, { 'content-type': 'text/event-stream; charset=utf-8' })
      let i = 0
      const timer = setInterval(() => {
        res.write(`data: tok${i}\n\n`)
        i += 1
        if (i >= 8) {
          clearInterval(timer)
          res.end()
        }
      }, 5) // 8 chunks over ~40ms (< 60ms batch window)
      return
    }
    res.writeHead(404)
    res.end()
  })
  await new Promise((r) => server.listen(0, '127.0.0.1', r))
  const port = server.address().port

  const creds = generateRelayCredentials({ relayUrl: 'ws://127.0.0.1:9999' })
  const keyBuf = decodeRelayKey(creds.key)
  const sentEnvelopes = []
  let relayWs = null
  let localMockWs = null

  class MockWS {
    constructor(url) {
      this.url = url
      this.readyState = 1
      if (String(url).startsWith('ws://127.0.0.1:9999')) {
        relayWs = this
      } else {
        localMockWs = this
      }
      queueMicrotask(() => this.onopen?.())
    }
    send(data) {
      if (this === relayWs && typeof data !== 'string') {
        const reassembler = new FrameReassembler(keyBuf)
        const buf = reassembler.push(data)
        if (buf) sentEnvelopes.push(JSON.parse(buf.toString('utf8')))
      }
    }
    close() {
      this.readyState = 3
      this.onclose?.({ code: 1000, reason: 'closed' })
    }
  }

  const client = createRelayClient({
    ...creds,
    localBaseUrl: `http://127.0.0.1:${port}`,
    WebSocketImpl: MockWS,
    keepaliveMs: 60_000,
    streamFlushMs: 60,
    streamMaxBatchBytes: 24 * 1024,
  })
  client.start()
  await new Promise((r) => setTimeout(r, 15))

  try {
    // 1) Normal JSON response arrives immediately (< 35ms, not delayed by 60ms stream window)
    const t0 = Date.now()
    const [jsonFrame] = encodeEncryptedFrames({ t: 'http_req', id: 'j1', method: 'GET', path: '/json', headers: {} }, keyBuf)
    relayWs.onmessage({ data: jsonFrame })
    while (!sentEnvelopes.some((e) => e.id === 'j1')) await new Promise((r) => setTimeout(r, 5))
    const jsonElapsed = Date.now() - t0
    assert.ok(jsonElapsed < 50, `normal JSON should flush immediately, took ${jsonElapsed}ms`)

    // 2) SSE stream (8 small chunks over ~40ms) is coalesced into far fewer frames with 100% byte fidelity
    const [sseFrame] = encodeEncryptedFrames({ t: 'http_req', id: 's1', method: 'GET', path: '/sse', headers: {}, stream: true }, keyBuf)
    relayWs.onmessage({ data: sseFrame })
    const sseDeadline = Date.now() + 2000
    while (!sentEnvelopes.some((e) => e.id === 's1' && e.t === 'http_stream_end') && Date.now() < sseDeadline) {
      await new Promise((r) => setTimeout(r, 10))
    }
    const sseChunks = sentEnvelopes.filter((e) => e.id === 's1' && e.t === 'http_stream_chunk')
    assert.ok(sseChunks.length >= 1 && sseChunks.length <= 3, `expected 8 SSE tokens coalesced into 1-3 frames, got ${sseChunks.length}`)
    const reconstructedSSE = Buffer.concat(sseChunks.map((c) => Buffer.from(c.data_b64, 'base64'))).toString('utf8')
    const expectedSSE = Array.from({ length: 8 }, (_, i) => `data: tok${i}\n\n`).join('')
    assert.equal(reconstructedSSE, expectedSSE)

    // 3) WebSocket stream with batch=true coalesces 10 rapid AI deltas into 1 ws_batch frame + flushes on close
    const [wsOpenFrame] = encodeEncryptedFrames({ t: 'ws_open', id: 'w1', path: '/api/remote.mux', headers: {}, batch: true }, keyBuf)
    relayWs.onmessage({ data: wsOpenFrame })
    await new Promise((r) => setTimeout(r, 15))
    for (let i = 0; i < 10; i++) {
      localMockWs.onmessage({ data: JSON.stringify({ seq: i, delta: `word${i}` }) })
    }
    localMockWs.close()
    await new Promise((r) => setTimeout(r, 20))
    const wsBatches = sentEnvelopes.filter((e) => e.id === 'w1' && e.t === 'ws_batch')
    assert.equal(wsBatches.length, 1, '10 rapid WS deltas before close must coalesce into 1 ws_batch frame')
    assert.equal(wsBatches[0].items.length, 10)
    assert.equal(JSON.parse(wsBatches[0].items[9].data).delta, 'word9')
    const closeIdx = sentEnvelopes.findIndex((e) => e.id === 'w1' && e.t === 'ws_close')
    const batchIdx = sentEnvelopes.findIndex((e) => e.id === 'w1' && e.t === 'ws_batch')
    assert.ok(batchIdx < closeIdx, 'coalesced batch must flush before ws_close')
  } finally {
    client.stop()
    await new Promise((r) => server.close(r))
  }
})

test('createRelayClient negotiates gzip for compressible JSON, keeps legacy clients uncompressed, and skips incompressible binary', async () => {
  const bigJson = JSON.stringify({
    sessions: Array.from({ length: 160 }, (_, i) => ({
      sessionId: `sess-${String(i).padStart(4, '0')}`,
      title: `Conversation session title number ${i} with repeated metadata`,
      cwd: `/Users/ruska/projects/10-products/dsh/workspace-${i % 5}`,
      running: false,
      updatedAt: 1766570000000 + i * 1000,
    })),
  })
  const randomBin = crypto.randomBytes(8 * 1024)

  const server = http.createServer((req, res) => {
    if (req.url === '/big-json') {
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(bigJson)
      return
    }
    if (req.url === '/random-bin') {
      res.writeHead(200, { 'content-type': 'application/octet-stream' })
      res.end(randomBin)
      return
    }
    res.writeHead(404)
    res.end()
  })
  await new Promise((r) => server.listen(0, '127.0.0.1', r))
  const port = server.address().port

  const creds = generateRelayCredentials({ relayUrl: 'ws://127.0.0.1:9999' })
  const keyBuf = decodeRelayKey(creds.key)
  const replies = new Map()
  let relayWs = null
  const reassembler = new FrameReassembler(keyBuf)

  class MockWS {
    constructor(url) {
      this.url = url
      this.readyState = 1
      relayWs = this
      queueMicrotask(() => this.onopen?.())
    }
    send(data) {
      if (typeof data === 'string') return
      const complete = reassembler.push(data)
      if (complete) {
        const obj = JSON.parse(complete.toString('utf8'))
        replies.set(obj.id, obj)
      }
    }
    close() {
      this.readyState = 3
      this.onclose?.({ code: 1000, reason: 'closed' })
    }
  }

  const client = createRelayClient({
    ...creds,
    localBaseUrl: `http://127.0.0.1:${port}`,
    WebSocketImpl: MockWS,
    keepaliveMs: 60_000,
  })
  client.start()
  await new Promise((r) => setTimeout(r, 15))

  const sendAndWait = async (envelope) => {
    const [frame] = encodeEncryptedFrames(envelope, keyBuf)
    relayWs.onmessage({ data: frame })
    const deadline = Date.now() + 2000
    while (!replies.has(envelope.id) && Date.now() < deadline) {
      await new Promise((r) => setTimeout(r, 10))
    }
    assert.ok(replies.has(envelope.id), `timed out waiting for ${envelope.id}`)
    return replies.get(envelope.id)
  }

  try {
    // 1) Client with accept_enc: ['gzip'] gets compressed body_enc='gzip'
    const gzReply = await sendAndWait({
      t: 'http_req',
      id: 'gz-1',
      method: 'GET',
      path: '/big-json',
      headers: {},
      accept_enc: ['gzip'],
    })
    assert.equal(gzReply.status, 200)
    assert.equal(gzReply.body_enc, 'gzip')
    const gzBytes = Buffer.from(gzReply.body_b64, 'base64')
    assert.ok(gzBytes.length < Buffer.byteLength(bigJson) * 0.3, `expected high compression, got ${gzBytes.length} vs ${Buffer.byteLength(bigJson)}`)
    assert.equal(zlib.gunzipSync(gzBytes).toString('utf8'), bigJson)

    // 2) Legacy client without accept_enc gets raw uncompressed JSON (100% backwards-compatible)
    const legacyReply = await sendAndWait({
      t: 'http_req',
      id: 'legacy-1',
      method: 'GET',
      path: '/big-json',
      headers: {},
    })
    assert.equal(legacyReply.status, 200)
    assert.equal(legacyReply.body_enc, undefined)
    assert.equal(Buffer.from(legacyReply.body_b64, 'base64').toString('utf8'), bigJson)

    // 3) Incompressible random binary skips gzip even when accept_enc includes 'gzip'
    const binReply = await sendAndWait({
      t: 'http_req',
      id: 'bin-1',
      method: 'GET',
      path: '/random-bin',
      headers: {},
      accept_enc: ['gzip'],
    })
    assert.equal(binReply.status, 200)
    assert.equal(binReply.body_enc, undefined)
    assert.ok(Buffer.from(binReply.body_b64, 'base64').equals(randomBin))
  } finally {
    client.stop()
    await new Promise((r) => server.close(r))
  }
})

test('createRelayClient transparently recovers from stale dsh-auth 401 on http_req and emits Set-Cookie', async () => {
  assert.equal(
    replaceAuthCookie('dsh-auth=old; dsh-pocket-device=dev123', 'dsh-auth=fresh'),
    'dsh-pocket-device=dev123; dsh-auth=fresh',
  )
  assert.equal(replaceAuthCookie('', 'dsh-auth=fresh'), 'dsh-auth=fresh')

  const seenCookies = []
  const server = http.createServer((req, res) => {
    const cookie = String(req.headers.cookie || '')
    seenCookies.push(cookie)
    if (cookie.includes('dsh-auth=fresh')) {
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ ok: true, sessions: [] }))
    } else {
      res.writeHead(401, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ ok: false, error: 'unauthorized' }))
    }
  })
  await new Promise((r) => server.listen(0, '127.0.0.1', r))
  const port = server.address().port

  const creds = generateRelayCredentials()
  const keyBuf = decodeRelayKey(creds.key)
  const reassembler = new FrameReassembler(keyBuf)
  const replies = new Map()
  let relaySocket = null

  class MockRelayWS {
    constructor(url) {
      this.url = url
      this.readyState = 0
      this.binaryType = 'arraybuffer'
      relaySocket = this
      queueMicrotask(() => {
        this.readyState = 1
        this.onopen?.()
      })
    }
    send(data) {
      if (typeof data === 'string') return
      const plain = reassembler.push(Buffer.from(data))
      if (plain) {
        const msg = JSON.parse(plain.toString('utf8'))
        replies.set(msg.id, msg)
      }
    }
    close() {
      this.readyState = 3
    }
  }

  let refreshCalls = 0
  const client = createRelayClient({
    roomId: creds.roomId,
    token: creds.token,
    key: creds.key,
    localBaseUrl: `http://127.0.0.1:${port}`,
    WebSocketImpl: MockRelayWS,
    keepaliveMs: 60_000,
    resolveFreshAuthCookie: async () => {
      refreshCalls += 1
      return 'dsh-auth=fresh'
    },
  })
  client.start()
  await new Promise((r) => setTimeout(r, 20))

  try {
    const frames = encodeEncryptedFrames({
      t: 'http_req',
      id: 'auth-retry-1',
      method: 'GET',
      path: '/api/sessions',
      headers: { Cookie: 'dsh-auth=old; dsh-pocket-device=dev123' },
    }, keyBuf)
    for (const f of frames) relaySocket.onmessage?.({ data: f })

    const deadline = Date.now() + 2000
    while (!replies.has('auth-retry-1') && Date.now() < deadline) {
      await new Promise((r) => setTimeout(r, 15))
    }
    const reply = replies.get('auth-retry-1')
    assert.ok(reply, 'expected http_res reply')
    assert.equal(reply.status, 200)
    assert.equal(refreshCalls, 1)
    assert.deepEqual(seenCookies, [
      'dsh-auth=old; dsh-pocket-device=dev123',
      'dsh-pocket-device=dev123; dsh-auth=fresh',
    ])
    assert.ok(
      Array.isArray(reply.set_cookies) && reply.set_cookies.some((c) => c.includes('dsh-auth=fresh')),
      'expected set_cookies to include fresh dsh-auth for iOS cookieJar sync',
    )
    assert.ok(
      String(reply.headers?.['set-cookie'] || '').includes('dsh-auth=fresh'),
      'expected headers.set-cookie to include fresh dsh-auth',
    )
  } finally {
    client.stop()
    await new Promise((r) => server.close(r))
  }
})

test('createRelayClient transparently retries ws_open once with fresh dsh-auth after 401 handshake failure', async () => {
  const creds = generateRelayCredentials()
  const keyBuf = decodeRelayKey(creds.key)
  const reassembler = new FrameReassembler(keyBuf)
  const emitted = []
  let relaySocket = null
  const localWsAttempts = []

  class MockDualWS {
    constructor(url, opts) {
      this.url = url
      this.opts = opts
      this.readyState = 0
      this.binaryType = 'arraybuffer'
      if (String(url).includes('/r/dsh/')) {
        relaySocket = this
        queueMicrotask(() => {
          this.readyState = 1
          this.onopen?.()
        })
      } else {
        const cookie = String(opts?.headers?.Cookie || opts?.headers?.cookie || '')
        localWsAttempts.push(cookie)
        queueMicrotask(() => {
          if (cookie.includes('dsh-auth=fresh')) {
            this.readyState = 1
            this.onopen?.()
          } else {
            this.readyState = 3
            this.onerror?.({ message: 'Unexpected server response: 401' })
            this.onclose?.({ code: 1006, reason: '' })
          }
        })
      }
    }
    send(data) {
      if (typeof data === 'string') return
      const plain = reassembler.push(Buffer.from(data))
      if (plain) {
        emitted.push(JSON.parse(plain.toString('utf8')))
      }
    }
    close() {
      this.readyState = 3
    }
  }

  let refreshCalls = 0
  const client = createRelayClient({
    roomId: creds.roomId,
    token: creds.token,
    key: creds.key,
    localBaseUrl: 'http://127.0.0.1:3096',
    WebSocketImpl: MockDualWS,
    keepaliveMs: 60_000,
    resolveFreshAuthCookie: async () => {
      refreshCalls += 1
      return 'dsh-auth=fresh'
    },
  })
  client.start()
  await new Promise((r) => setTimeout(r, 20))

  try {
    const frames = encodeEncryptedFrames({
      t: 'ws_open',
      id: 'ws-retry-1',
      path: '/api/remote.mux',
      headers: { Cookie: 'dsh-auth=old; dsh-pocket-device=dev123' },
    }, keyBuf)
    for (const f of frames) relaySocket.onmessage?.({ data: f })

    const deadline = Date.now() + 2000
    while (!emitted.some((m) => m.t === 'ws_opened' && m.id === 'ws-retry-1') && Date.now() < deadline) {
      await new Promise((r) => setTimeout(r, 15))
    }
    assert.equal(refreshCalls, 1)
    assert.deepEqual(localWsAttempts, [
      'dsh-auth=old; dsh-pocket-device=dev123',
      'dsh-pocket-device=dev123; dsh-auth=fresh',
    ])
    assert.equal(
      emitted.some((m) => m.t === 'ws_opened' && m.id === 'ws-retry-1'),
      true,
      'expected ws_opened after transparent auth refresh retry',
    )
    assert.equal(
      emitted.some((m) => m.t === 'ws_err' && m.id === 'ws-retry-1'),
      false,
      'must not emit ws_err when retry succeeds',
    )
  } finally {
    client.stop()
  }
})

test('RELAY_KEEPALIVE_MS is relaxed to 45s-60s and Retry-After / jittered backoff curve match spec', () => {
  assert.ok(RELAY_KEEPALIVE_MS >= 45_000 && RELAY_KEEPALIVE_MS <= 60_000)
  assert.equal(RELAY_KEEPALIVE_MS, 60_000)
  assert.deepEqual(RELAY_RECONNECT_STEPS_MS, [5_000, 15_000, 45_000, 120_000, 300_000, 600_000])

  const fixedNow = Date.parse('2026-12-29T00:00:00.000Z')
  assert.equal(parseRetryAfterMs('5', fixedNow), RELAY_RETRY_AFTER_MIN_MS)
  assert.equal(parseRetryAfterMs('120', fixedNow), 120_000)
  assert.equal(parseRetryAfterMs('1800', fixedNow), RELAY_RETRY_AFTER_MAX_MS)
  assert.equal(parseRetryAfterMs('Tue, 29 Dec 2026 00:01:30 GMT', fixedNow), 90_000)
  assert.equal(parseRetryAfterMs('Mon, 28 Dec 2026 23:59:00 GMT', fixedNow), null)
  assert.equal(parseRetryAfterMs('not-a-date', fixedNow), null)
  assert.equal(parseRetryAfterMs('', fixedNow), null)

  // Exact neutral-jitter step progression: 5s -> 15s -> 45s -> 2m -> 5m -> 10m cap
  const steps = [0, 1, 2, 3, 4, 5, 10].map((a) => computeReconnectDelayMs(a, { random: () => 0.5 }))
  assert.deepEqual(steps, [5_000, 15_000, 45_000, 120_000, 300_000, 600_000, 600_000])

  // Jitter bounds ±20%, capped at 10m when no Retry-After is present
  assert.equal(computeReconnectDelayMs(0, { random: () => 0 }), 4_000)
  assert.equal(computeReconnectDelayMs(0, { random: () => 1 }), 6_000)
  assert.equal(computeReconnectDelayMs(5, { random: () => 0 }), 480_000)
  assert.equal(computeReconnectDelayMs(5, { random: () => 1 }), 600_000)

  // Retry-After override clamped to 30s..900s
  assert.equal(computeReconnectDelayMs(0, { retryAfterMs: 5_000, random: () => 0.5 }), 30_000)
  assert.equal(computeReconnectDelayMs(0, { retryAfterMs: 240_000, random: () => 0.5 }), 240_000)
  assert.equal(computeReconnectDelayMs(0, { retryAfterMs: 3_600_000, random: () => 0.5 }), 900_000)
  assert.equal(computeReconnectDelayMs(4, { retryAfterMs: 45_000, random: () => 0.5 }), 300_000)

  // Close code floors
  assert.equal(computeReconnectDelayMs(0, { closeCode: 4429, random: () => 0.5 }), 30_000)
  assert.equal(computeReconnectDelayMs(0, { closeCode: 4001, random: () => 0.5 }), 60_000)

  // Health & failure extraction helpers
  assert.equal(buildRelayHealthURL('wss://relay.pobbot.com'), 'https://relay.pobbot.com/health')
  assert.equal(buildRelayHealthURL('ws://127.0.0.1:8787/'), 'http://127.0.0.1:8787/health')
  assert.equal(
    extractRetryHintFromFailure({ headers: { 'Retry-After': '180' } }),
    180_000,
  )
  assert.equal(extractRetryHintFromFailure({ statusCode: 503 }), 30_000)
  assert.equal(extractRetryHintFromFailure({ message: 'relay_quota_exceeded' }), 30_000)
  assert.equal(
    parseHealthQuotaRetryAfter(200, new Map([['retry-after', '210']]), { ok: true, degraded: true, error: 'relay_quota_exceeded', retry_after: 210 }),
    210_000,
  )
  assert.equal(
    parseHealthQuotaRetryAfter(200, null, { ok: true, degraded: true, error: 'relay_quota_exceeded', retry_after: 15 }),
    30_000,
  )
  assert.equal(parseHealthQuotaRetryAfter(200, null, { ok: true }), null)
})

test('createRelayClient sends plain-text ping, ignores pong silently, guards single reconnect timer, and extends on quota /health', async () => {
  const creds = generateRelayCredentials({ relayUrl: 'ws://127.0.0.1:9999' })
  const sent = []
  const logs = []
  const sockets = []

  class MockWS {
    constructor() {
      this.readyState = 0
      sockets.push(this)
    }
    send(data) { sent.push(data) }
    close() { this.readyState = 3 }
  }

  let healthChecks = 0
  const client = createRelayClient({
    relayUrl: creds.relayUrl,
    roomId: creds.roomId,
    token: creds.token,
    key: creds.key,
    localBaseUrl: 'http://127.0.0.1:3096',
    WebSocketImpl: MockWS,
    keepaliveMs: 20,
    random: () => 0.5,
    fetchImpl: async (url) => {
      healthChecks += 1
      assert.equal(url, 'http://127.0.0.1:9999/health')
      return {
        status: 200,
        headers: { get: (k) => (k === 'retry-after' ? '180' : null) },
        json: async () => ({ ok: true, degraded: true, error: 'relay_quota_exceeded', retry_after: 180 }),
      }
    },
    log: (msg) => logs.push(msg),
  })

  try {
    client.start()
    const first = sockets[0]
    first.readyState = 1
    first.onopen?.()
    // Plain-text pong must be ignored with zero logs/errors
    const logCountBeforePong = logs.length
    first.onmessage?.({ data: 'pong' })
    assert.equal(logs.length, logCountBeforePong)

    await new Promise((r) => setTimeout(r, 45))
    assert.ok(sent.length >= 1)
    assert.ok(sent.every((frame) => frame === 'ping'), 'keepalive must send plain-text "ping" only')

    // Simulate close before any second socket exists; also verify stale onclose cannot create duplicate timer
    const beforeClose = Date.now()
    first.onclose?.({ code: 1006, reason: '503 Service Unavailable' })
    const afterFirstClose = client.status()
    assert.equal(afterFirstClose.reconnectAttempt, 1)
    const firstDueAt = afterFirstClose.nextReconnectAt
    assert.ok(firstDueAt && firstDueAt >= beforeClose + 29_000, 'status 503 hint must enforce >=30s backoff')

    // Duplicate close event on same dead socket must be ignored (single timer invariant)
    first.onclose?.({ code: 1006, reason: 'duplicate' })
    assert.equal(client.status().reconnectAttempt, 1)
    assert.equal(client.status().nextReconnectAt, firstDueAt)

    // Now test pre-open failure triggering edge /health quota extension to 180s
    client.stop()
    client.start()
    const second = sockets[1]
    second.onclose?.({ code: 1006, reason: 'abnormal' })
    await new Promise((r) => setTimeout(r, 25))
    assert.equal(healthChecks, 1)
    const extended = client.status()
    assert.equal(extended.reconnectAttempt, 2, 'stop/start must not reset backoff before onopen succeeds')
    assert.ok(extended.nextReconnectAt >= beforeClose + 170_000, 'quota /health Retry-After must extend single reconnect timer to ~180s')
  } finally {
    client.stop()
  }
})
