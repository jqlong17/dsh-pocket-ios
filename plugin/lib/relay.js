/**
 * relay.js — DSH Pocket E2EE WebSocket Relay host transport (pob-relay v1).
 *
 * Wire contract (matches pob-relay/src/worker.js):
 *   wss://relay.pobbot.com/r/dsh/<room_id>?role=host&token=<pairing_token>
 *   - Keepalive: send text "ping" -> edge auto-replies "pong" (zero DO wakeups)
 *   - Presence:  JSON text {"t":"peer_state","role":"client","online":bool,"count":N}
 *   - Cap:       256 KiB per WebSocket frame
 *
 * E2EE frame format (binary WebSocket message, AES-256-GCM):
 *   [version: 1B = 0x01]
 *   [flags:   1B = 0x00]
 *   [msgId:   4B BE uint32]
 *   [chunkIdx:   2B BE uint16]
 *   [chunkCount: 2B BE uint16]
 *   [iv:      12B CSPRNG nonce]
 *   [ciphertext + 16B GCM auth tag]
 *   AAD = bytes 0..9 (the 10-byte header)
 *
 * Zero payload visibility for the relay server.
 */

import crypto from 'node:crypto'
import http from 'node:http'
import { URL } from 'node:url'
import zlib from 'node:zlib'

export const DEFAULT_RELAY_URL = 'wss://relay.pobbot.com'
export const RELAY_APP_NAMESPACE = 'dsh'
export const RELAY_PROTOCOL_VERSION = 0x01
export const RELAY_HEADER_BYTES = 10
export const RELAY_IV_BYTES = 12
export const RELAY_TAG_BYTES = 16
export const RELAY_MAX_FRAME_BYTES = 256 * 1024 // 256 KiB server hard cap
export const RELAY_MAX_PLAINTEXT_CHUNK_BYTES = 96 * 1024 // 96 KiB -> avoids HOL blocking on slow proxies
export const RELAY_GZIP_MIN_BYTES = 1024 // skip gzip overhead on tiny responses
export const RELAY_GZIP_RATIO_THRESHOLD = 0.9 // only emit gzip when >= 10% smaller
export const RELAY_KEEPALIVE_MS = 60_000
export const RELAY_RECONNECT_STEPS_MS = Object.freeze([5_000, 15_000, 45_000, 120_000, 300_000, 600_000])
export const RELAY_RETRY_AFTER_MIN_MS = 30_000
export const RELAY_RETRY_AFTER_MAX_MS = 900_000
export const RELAY_BACKOFF_JITTER_RATIO = 0.2
export const RELAY_CLOSE_HOST_REPLACED = 4001
export const RELAY_CLOSE_LIMIT_EXCEEDED = 4429
export const RELAY_HOST_REPLACED_MIN_MS = 60_000
export const RELAY_STREAM_FLUSH_MS = 60 // 50–80ms batching window to cut DO frame count & iPhone wakeups
export const RELAY_STREAM_MAX_BATCH_BYTES = 24 * 1024 // 24 KiB immediate-flush cap (well under 256 KiB)
export const RELAY_ROOM_ID_RE = /^[a-zA-Z0-9_-]{16,64}$/
export const RELAY_TOKEN_RE = /^[a-zA-Z0-9_-]{24,128}$/
export const RELAY_KEY_BYTES = 32

/** Parse HTTP Retry-After header (delay-seconds or HTTP-date) clamped safely to 30s..900s. */
export function parseRetryAfterMs(raw, now = Date.now()) {
  if (raw == null) return null
  let seconds = null
  if (typeof raw === 'number' && Number.isFinite(raw)) {
    seconds = raw
  } else if (typeof raw === 'string') {
    const trimmed = raw.trim()
    if (!trimmed) return null
    if (/^\d+(?:\.\d+)?$/.test(trimmed)) {
      seconds = Number(trimmed)
    } else {
      const parsedDate = Date.parse(trimmed)
      if (!Number.isFinite(parsedDate)) return null
      seconds = (parsedDate - now) / 1000
    }
  } else {
    return null
  }
  if (!Number.isFinite(seconds) || seconds <= 0) return null
  return Math.min(RELAY_RETRY_AFTER_MAX_MS, Math.max(RELAY_RETRY_AFTER_MIN_MS, Math.ceil(seconds * 1000)))
}

/**
 * Compute jittered exponential reconnect delay (5s -> 15s -> 45s -> 2m -> 5m -> 10m cap).
 * Honors explicit Retry-After (clamped 30s..900s) and close-code floors (4429 / 4001).
 */
export function computeReconnectDelayMs(attempt = 0, {
  retryAfterMs = null,
  closeCode = null,
  random = Math.random,
} = {}) {
  const safeAttempt = Math.max(0, Math.floor(Number(attempt) || 0))
  const idx = Math.min(safeAttempt, RELAY_RECONNECT_STEPS_MS.length - 1)
  const baseMs = RELAY_RECONNECT_STEPS_MS[idx]
  const rawRand = Number(random())
  const unit = Number.isFinite(rawRand) ? Math.min(1, Math.max(0, rawRand)) : 0.5
  const jitterFactor = 1 + ((unit * 2) - 1) * RELAY_BACKOFF_JITTER_RATIO
  const capMs = RELAY_RECONNECT_STEPS_MS[RELAY_RECONNECT_STEPS_MS.length - 1]
  let delayMs = Math.min(capMs, Math.max(1_000, Math.round(baseMs * jitterFactor)))

  if (closeCode === RELAY_CLOSE_LIMIT_EXCEEDED) {
    delayMs = Math.max(delayMs, RELAY_RETRY_AFTER_MIN_MS)
  } else if (closeCode === RELAY_CLOSE_HOST_REPLACED) {
    delayMs = Math.max(delayMs, RELAY_HOST_REPLACED_MIN_MS)
  }

  if (retryAfterMs != null && Number.isFinite(Number(retryAfterMs)) && Number(retryAfterMs) > 0) {
    const clampedRetryAfter = Math.min(
      RELAY_RETRY_AFTER_MAX_MS,
      Math.max(RELAY_RETRY_AFTER_MIN_MS, Math.ceil(Number(retryAfterMs)))
    )
    delayMs = Math.min(RELAY_RETRY_AFTER_MAX_MS, Math.max(delayMs, clampedRetryAfter))
  }
  return delayMs
}

function readHeaderValue(headers, nameLower) {
  if (!headers) return null
  if (typeof headers.get === 'function') {
    const val = headers.get(nameLower)
    return val != null ? String(val) : null
  }
  if (typeof headers === 'object') {
    for (const [k, v] of Object.entries(headers)) {
      if (k.toLowerCase() === nameLower && v != null) return String(v)
    }
  }
  return null
}

/** Extract Retry-After milliseconds (or quota/5xx floor) from WS error/close/response events. */
export function extractRetryHintFromFailure(event, now = Date.now()) {
  if (!event || typeof event !== 'object') return null
  const direct = parseRetryAfterMs(event.retryAfterMs != null ? event.retryAfterMs / 1000 : event.retryAfter, now)
  if (direct != null) return direct

  const fromHeaders = parseRetryAfterMs(
    readHeaderValue(event.headers, 'retry-after') ?? readHeaderValue(event.response?.headers, 'retry-after'),
    now
  )
  if (fromHeaders != null) return fromHeaders

  const status = Number(event.statusCode ?? event.status ?? event.response?.status ?? 0)
  if (status === 429 || status === 500 || status === 503) {
    return RELAY_RETRY_AFTER_MIN_MS
  }

  const text = `${event.error?.message ?? ''} ${event.message ?? ''} ${event.reason ?? ''}`.toLowerCase()
  if (text.includes('relay_quota_exceeded') || /\b(429|500|503|1101)\b/.test(text)) {
    return RELAY_RETRY_AFTER_MIN_MS
  }
  return null
}

/** Build edge-only HTTP `/health` URL (never `?deep=1`, so checking it costs 0 DO requests). */
export function buildRelayHealthURL(relayUrl = DEFAULT_RELAY_URL) {
  const base = normalizeRelayBaseURL(relayUrl)
  if (!base) return null
  const u = new URL(base)
  u.protocol = u.protocol === 'wss:' ? 'https:' : 'http:'
  u.pathname = '/health'
  u.search = ''
  u.hash = ''
  return u.toString()
}

/** Parse Retry-After from an edge `/health` response (handles HTTP 200 degraded quota JSON). */
export function parseHealthQuotaRetryAfter(status, headers, body, now = Date.now()) {
  const fromHeader = parseRetryAfterMs(readHeaderValue(headers, 'retry-after'), now)
  if (fromHeader != null) return fromHeader
  if (body && typeof body === 'object') {
    if (body.error === 'relay_quota_exceeded' || body.degraded === true) {
      return parseRetryAfterMs(body.retry_after, now) ?? RELAY_RETRY_AFTER_MIN_MS
    }
  }
  if (status === 429 || status === 500 || status === 503) {
    return RELAY_RETRY_AFTER_MIN_MS
  }
  return null
}

async function probeRelayHealthRetryAfter(relayUrl, fetchImpl, timeoutMs = 4_000) {
  if (typeof fetchImpl !== 'function') return null
  const healthUrl = buildRelayHealthURL(relayUrl)
  if (!healthUrl) return null
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), timeoutMs)
  timer.unref?.()
  try {
    const res = await fetchImpl(healthUrl, {
      method: 'GET',
      signal: controller.signal,
      headers: { accept: 'application/json' },
    })
    let body = null
    try { body = await res.json() } catch { /* ignore non-JSON */ }
    return parseHealthQuotaRetryAfter(Number(res?.status ?? 0), res?.headers, body)
  } catch {
    return null
  } finally {
    clearTimeout(timer)
  }
}

let nextMsgId = 1

function allocateMsgId() {
  const id = nextMsgId >>> 0
  nextMsgId = (nextMsgId + 1) >>> 0
  if (nextMsgId === 0) nextMsgId = 1
  return id
}

/** Generate cryptographically random roomId, pairing token, and 32-byte E2EE key. */
export function generateRelayCredentials({ relayUrl = DEFAULT_RELAY_URL } = {}) {
  const normalizedRelayUrl = normalizeRelayBaseURL(relayUrl)
  if (!normalizedRelayUrl) throw new Error(`Invalid relay URL: ${relayUrl}`)
  return {
    relayUrl: normalizedRelayUrl,
    roomId: crypto.randomBytes(18).toString('base64url'), // 24 chars
    token: crypto.randomBytes(24).toString('base64url'),  // 32 chars
    key: crypto.randomBytes(RELAY_KEY_BYTES).toString('base64url'), // 43 chars
  }
}

/** Normalize a relay base URL into ws:// or wss:// with no trailing slash. */
export function normalizeRelayBaseURL(raw) {
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  if (!trimmed) return null
  let parsed
  try {
    parsed = new URL(trimmed)
  } catch {
    return null
  }
  const scheme = parsed.protocol.toLowerCase()
  if (scheme === 'https:') parsed.protocol = 'wss:'
  else if (scheme === 'http:') parsed.protocol = 'ws:'
  else if (scheme !== 'wss:' && scheme !== 'ws:') return null
  if (!parsed.hostname) return null
  parsed.search = ''
  parsed.hash = ''
  let s = parsed.toString()
  while (s.endsWith('/')) s = s.slice(0, -1)
  return s
}

/** Build the WebSocket endpoint URL for a given role ('host' or 'client'). */
export function buildRelayWebSocketURL({ relayUrl = DEFAULT_RELAY_URL, roomId, token, role }) {
  const base = normalizeRelayBaseURL(relayUrl)
  if (!base) throw new Error(`Invalid relay URL: ${relayUrl}`)
  if (!RELAY_ROOM_ID_RE.test(String(roomId ?? ''))) throw new Error('Invalid roomId (16-64 URL-safe chars)')
  if (!RELAY_TOKEN_RE.test(String(token ?? ''))) throw new Error('Invalid token (24-128 URL-safe chars)')
  if (role !== 'host' && role !== 'client') throw new Error(`Invalid role: ${role}`)
  const u = new URL(`${base}/r/${RELAY_APP_NAMESPACE}/${roomId}`)
  u.searchParams.set('role', role)
  u.searchParams.set('token', token)
  return u.toString()
}

/** Build a canonical pairing URI for QR code / copy-paste. */
export function buildRelayPairingURI({ relayUrl = DEFAULT_RELAY_URL, roomId, token, key, pairToken, name }) {
  const base = normalizeRelayBaseURL(relayUrl)
  if (!base) throw new Error(`Invalid relay URL: ${relayUrl}`)
  const u = new URL('dsh-pocket://relay')
  u.searchParams.set('relay', base)
  u.searchParams.set('room', roomId)
  u.searchParams.set('token', token)
  u.searchParams.set('key', key)
  if (pairToken) u.searchParams.set('pair', pairToken)
  if (name) u.searchParams.set('name', name)
  return u.toString()
}

/** Parse a `dsh-pocket://relay?...` pairing URI into validated config fields. */
export function parseRelayPairingURI(raw) {
  if (typeof raw !== 'string') return null
  let u
  try {
    u = new URL(raw.trim())
  } catch {
    return null
  }
  const isCustom = u.protocol === 'dsh-pocket:' && u.hostname === 'relay'
  if (!isCustom) return null
  const relayUrl = normalizeRelayBaseURL(u.searchParams.get('relay') || DEFAULT_RELAY_URL)
  const roomId = u.searchParams.get('room') || ''
  const token = u.searchParams.get('token') || ''
  const key = u.searchParams.get('key') || ''
  if (!relayUrl || !RELAY_ROOM_ID_RE.test(roomId) || !RELAY_TOKEN_RE.test(token)) return null
  const keyBuf = decodeRelayKey(key)
  if (!keyBuf) return null
  return {
    relayUrl,
    roomId,
    token,
    key,
    pairToken: u.searchParams.get('pair') || undefined,
    name: u.searchParams.get('name') || undefined,
  }
}

/** Decode a base64url (or standard base64) 32-byte key into a Buffer, or null if invalid. */
export function decodeRelayKey(keyBase64) {
  if (typeof keyBase64 !== 'string') return null
  const trimmed = keyBase64.trim()
  if (!trimmed) return null
  // Convert base64url to standard base64 with padding
  const b64 = trimmed.replace(/-/g, '+').replace(/_/g, '/')
  const padLen = (4 - (b64.length % 4)) % 4
  const padded = b64 + '='.repeat(padLen)
  const buf = Buffer.from(padded, 'base64')
  return buf.length === RELAY_KEY_BYTES ? buf : null
}

/**
 * Encrypt and chunk a UTF-8 JSON object or Buffer into one or more binary E2EE frames.
 * Each chunk has its own random 12-byte IV and authenticates the 10-byte header as AAD.
 */
export function encodeEncryptedFrames(payload, keyBuffer, {
  msgId = allocateMsgId(),
  chunkSize = RELAY_MAX_PLAINTEXT_CHUNK_BYTES,
} = {}) {
  if (!Buffer.isBuffer(keyBuffer) || keyBuffer.length !== RELAY_KEY_BYTES) {
    throw new Error('E2EE key must be 32 bytes')
  }
  const plaintext = Buffer.isBuffer(payload)
    ? payload
    : Buffer.from(typeof payload === 'string' ? payload : JSON.stringify(payload), 'utf8')
  const safeChunkSize = Math.max(1, Math.min(chunkSize, RELAY_MAX_PLAINTEXT_CHUNK_BYTES))
  const chunkCount = Math.max(1, Math.ceil(plaintext.length / safeChunkSize))
  if (chunkCount > 0xffff) throw new Error('Message too large for relay chunking')

  const frames = []
  for (let i = 0; i < chunkCount; i++) {
    const start = i * safeChunkSize
    const slice = plaintext.subarray(start, Math.min(start + safeChunkSize, plaintext.length))
    const header = Buffer.alloc(RELAY_HEADER_BYTES)
    header.writeUInt8(RELAY_PROTOCOL_VERSION, 0)
    header.writeUInt8(0x00, 1)
    header.writeUInt32BE(msgId >>> 0, 2)
    header.writeUInt16BE(i, 6)
    header.writeUInt16BE(chunkCount, 8)

    const iv = crypto.randomBytes(RELAY_IV_BYTES)
    const cipher = crypto.createCipheriv('aes-256-gcm', keyBuffer, iv)
    cipher.setAAD(header)
    const ciphertext = Buffer.concat([cipher.update(slice), cipher.final()])
    const tag = cipher.getAuthTag()
    frames.push(Buffer.concat([header, iv, ciphertext, tag]))
  }
  return frames
}

/** Decrypt a single binary E2EE frame and return `{ msgId, chunkIdx, chunkCount, chunk }`. */
export function decodeEncryptedFrame(frameData, keyBuffer) {
  if (!Buffer.isBuffer(keyBuffer) || keyBuffer.length !== RELAY_KEY_BYTES) {
    throw new Error('E2EE key must be 32 bytes')
  }
  const buf = Buffer.isBuffer(frameData)
    ? frameData
    : Buffer.from(frameData instanceof ArrayBuffer ? new Uint8Array(frameData) : frameData)
  const minLen = RELAY_HEADER_BYTES + RELAY_IV_BYTES + RELAY_TAG_BYTES
  if (buf.length < minLen) throw new Error('Encrypted frame too short')

  const version = buf.readUInt8(0)
  if (version !== RELAY_PROTOCOL_VERSION) throw new Error(`Unsupported relay protocol version: ${version}`)
  const msgId = buf.readUInt32BE(2)
  const chunkIdx = buf.readUInt16BE(6)
  const chunkCount = buf.readUInt16BE(8)
  if (chunkCount === 0 || chunkIdx >= chunkCount) throw new Error('Invalid chunk header')

  const header = buf.subarray(0, RELAY_HEADER_BYTES)
  const iv = buf.subarray(RELAY_HEADER_BYTES, RELAY_HEADER_BYTES + RELAY_IV_BYTES)
  const tagStart = buf.length - RELAY_TAG_BYTES
  const ciphertext = buf.subarray(RELAY_HEADER_BYTES + RELAY_IV_BYTES, tagStart)
  const tag = buf.subarray(tagStart)

  const decipher = crypto.createDecipheriv('aes-256-gcm', keyBuffer, iv)
  decipher.setAAD(header)
  decipher.setAuthTag(tag)
  const chunk = Buffer.concat([decipher.update(ciphertext), decipher.final()])
  return { msgId, chunkIdx, chunkCount, chunk }
}

/** Reassembles multi-chunk encrypted messages with TTL eviction. */
export class FrameReassembler {
  constructor(keyBuffer, { ttlMs = 30_000, maxPending = 64 } = {}) {
    this.keyBuffer = keyBuffer
    this.ttlMs = ttlMs
    this.maxPending = maxPending
    this.pending = new Map()
  }

  /** Feed one raw binary frame. Returns the complete Buffer when all chunks arrive, else null. */
  push(frameData, now = Date.now()) {
    this.prune(now)
    const { msgId, chunkIdx, chunkCount, chunk } = decodeEncryptedFrame(frameData, this.keyBuffer)
    if (chunkCount === 1) return chunk

    let entry = this.pending.get(msgId)
    if (!entry) {
      if (this.pending.size >= this.maxPending) {
        const oldestKey = this.pending.keys().next().value
        if (oldestKey !== undefined) this.pending.delete(oldestKey)
      }
      entry = { chunkCount, chunks: new Array(chunkCount), received: 0, at: now }
      this.pending.set(msgId, entry)
    }
    if (entry.chunkCount !== chunkCount) {
      this.pending.delete(msgId)
      throw new Error('Chunk count mismatch')
    }
    if (!entry.chunks[chunkIdx]) {
      entry.chunks[chunkIdx] = chunk
      entry.received += 1
    }
    entry.at = now
    if (entry.received === entry.chunkCount) {
      this.pending.delete(msgId)
      return Buffer.concat(entry.chunks)
    }
    return null
  }

  prune(now = Date.now()) {
    for (const [id, entry] of this.pending.entries()) {
      if (now - entry.at > this.ttlMs) this.pending.delete(id)
    }
  }

  clear() {
    this.pending.clear()
  }
}

/**
 * Coalesces high-frequency streaming chunks (WebSocket AI token deltas or HTTP SSE chunks)
 * over a short 50–80ms window to reduce Cloudflare DO frame amplification and iPhone wakeups.
 * Flushes immediately when:
 *   1. `flushMs` elapses (default 60ms);
 *   2. buffered bytes reach `maxBatchBytes` (default 24 KiB);
 *   3. `flush()` is called on stream end/close/error.
 */
export class StreamFrameCoalescer {
  constructor({
    flushMs = RELAY_STREAM_FLUSH_MS,
    maxBatchBytes = RELAY_STREAM_MAX_BATCH_BYTES,
    onFlush,
  } = {}) {
    this.flushMs = Math.max(0, Number(flushMs) || 0)
    this.maxBatchBytes = Math.max(1, Number(maxBatchBytes) || RELAY_STREAM_MAX_BATCH_BYTES)
    this.onFlush = onFlush
    this.queue = []
    this.bufferedBytes = 0
    this.timer = null
  }

  push(item, byteLength = 0) {
    this.queue.push(item)
    this.bufferedBytes += Math.max(0, Number(byteLength) || 0)
    if (this.flushMs === 0 || this.bufferedBytes >= this.maxBatchBytes) {
      this.flush()
      return
    }
    if (!this.timer) {
      this.timer = setTimeout(() => {
        this.timer = null
        this.flush()
      }, this.flushMs)
      this.timer.unref?.()
    }
  }

  flush() {
    if (this.timer) {
      clearTimeout(this.timer)
      this.timer = null
    }
    if (this.queue.length === 0) return
    const batch = this.queue
    this.queue = []
    this.bufferedBytes = 0
    this.onFlush?.(batch)
  }

  clear() {
    if (this.timer) {
      clearTimeout(this.timer)
      this.timer = null
    }
    this.queue = []
    this.bufferedBytes = 0
  }
}

/**
 * Forward an HTTP request envelope to the local DSH/ACP server via node:http.
 * - Normal JSON/binary responses flush immediately on `end` as a single `http_res` (0ms extra delay).
 * - Streaming SSE (`text/event-stream`) responses with `envelope.stream === true` coalesce small chunks
 *   over `streamFlushMs` (default 60ms) / `streamMaxBatchBytes` (default 24 KiB) via `onStreamEnvelope`.
 */
function forwardLocalHTTP(localBaseUrl, envelope, {
  timeoutMs = 25_000,
  onStreamEnvelope = null,
  streamFlushMs = RELAY_STREAM_FLUSH_MS,
  streamMaxBatchBytes = RELAY_STREAM_MAX_BATCH_BYTES,
} = {}) {
  return new Promise((resolve) => {
    let target
    try {
      const path = String(envelope.path || '/')
      target = new URL(path.startsWith('/') ? path : `/${path}`, localBaseUrl)
    } catch (error) {
      resolve({ t: 'http_res', id: envelope.id, status: 400, headers: {}, body_b64: Buffer.from(String(error?.message ?? error)).toString('base64') })
      return
    }
    const headers = {}
    if (envelope.headers && typeof envelope.headers === 'object') {
      for (const [k, v] of Object.entries(envelope.headers)) {
        const lower = k.toLowerCase()
        if (lower === 'host' || lower === 'content-length' || lower === 'connection' || lower === 'accept-encoding') continue
        headers[k] = String(v)
      }
    }
    const bodyBuf = envelope.body_b64 ? Buffer.from(String(envelope.body_b64), 'base64') : null
    if (bodyBuf && bodyBuf.length > 0) headers['content-length'] = String(bodyBuf.length)

    const req = http.request({
      hostname: target.hostname,
      port: target.port || (target.protocol === 'https:' ? 443 : 80),
      path: `${target.pathname}${target.search}`,
      method: String(envelope.method || 'GET').toUpperCase(),
      headers,
      timeout: timeoutMs,
    }, (res) => {
      const outHeaders = {}
      const setCookies = []
      for (const [k, v] of Object.entries(res.headers)) {
        if (v === undefined) continue
        if (k.toLowerCase() === 'set-cookie') {
          if (Array.isArray(v)) setCookies.push(...v)
          else setCookies.push(String(v))
        } else {
          outHeaders[k] = Array.isArray(v) ? v.join(', ') : String(v)
        }
      }
      const contentType = String(outHeaders['content-type'] ?? '').toLowerCase()
      const isSSE = Boolean(envelope.stream && onStreamEnvelope && contentType.includes('text/event-stream'))
      if (isSSE) {
        const startMsg = { t: 'http_stream_start', id: envelope.id, status: res.statusCode ?? 200, headers: outHeaders }
        if (setCookies.length > 0) startMsg.set_cookies = setCookies
        onStreamEnvelope(startMsg)
        const coalescer = new StreamFrameCoalescer({
          flushMs: streamFlushMs,
          maxBatchBytes: streamMaxBatchBytes,
          onFlush: (parts) => {
            onStreamEnvelope({
              t: 'http_stream_chunk',
              id: envelope.id,
              data_b64: Buffer.concat(parts).toString('base64'),
            })
          },
        })
        res.on('data', (c) => {
          const buf = Buffer.isBuffer(c) ? c : Buffer.from(c)
          coalescer.push(buf, buf.length)
        })
        res.on('end', () => {
          coalescer.flush()
          onStreamEnvelope({ t: 'http_stream_end', id: envelope.id })
          resolve(null)
        })
        res.on('error', (error) => {
          coalescer.flush()
          onStreamEnvelope({ t: 'http_stream_end', id: envelope.id, error: String(error?.message ?? error) })
          resolve(null)
        })
        return
      }
      const chunks = []
      res.on('data', (c) => chunks.push(c))
      res.on('end', () => {
        const rawBody = Buffer.concat(chunks)
        const acceptsGzip = Array.isArray(envelope.accept_enc) && envelope.accept_enc.includes('gzip')
        let encodedBody = rawBody
        let bodyEnc = null
        if (acceptsGzip && rawBody.length >= RELAY_GZIP_MIN_BYTES) {
          try {
            const gz = zlib.gzipSync(rawBody, { level: 6 })
            if (gz.length < rawBody.length * RELAY_GZIP_RATIO_THRESHOLD) {
              encodedBody = gz
              bodyEnc = 'gzip'
            }
          } catch { /* fall back to uncompressed */ }
        }
        const reply = {
          t: 'http_res',
          id: envelope.id,
          status: res.statusCode ?? 502,
          headers: outHeaders,
          body_b64: encodedBody.toString('base64'),
        }
        if (bodyEnc) reply.body_enc = bodyEnc
        if (setCookies.length > 0) reply.set_cookies = setCookies
        resolve(reply)
      })
    })
    req.on('timeout', () => {
      req.destroy(new Error('local upstream timeout'))
    })
    req.on('error', (error) => {
      resolve({
        t: 'http_res',
        id: envelope.id,
        status: 502,
        headers: { 'content-type': 'text/plain; charset=utf-8' },
        body_b64: Buffer.from(`Upstream error: ${error?.message ?? error}`).toString('base64'),
      })
    })
    if (bodyBuf && bodyBuf.length > 0) req.write(bodyBuf)
    req.end()
  })
}

/**
 * Replace any existing `dsh-auth*=...` cookie in a `Cookie` header with `freshCookie`
 * (or append/set it when absent), preserving unrelated cookies such as `dsh-pocket-device`.
 */
export function replaceAuthCookie(cookieHeader, freshCookie) {
  const cleanFresh = String(freshCookie ?? '').trim()
  if (!cleanFresh) return String(cookieHeader ?? '')
  const parts = String(cookieHeader ?? '')
    .split(';')
    .map((p) => p.trim())
    .filter((p) => p.length > 0 && !/^dsh-auth[^=]*=/i.test(p))
  parts.push(cleanFresh)
  return parts.join('; ')
}

function findHeaderCaseInsensitive(headers, targetLower) {
  if (!headers || typeof headers !== 'object') return null
  for (const [k, v] of Object.entries(headers)) {
    if (k.toLowerCase() === targetLower && v != null) return { key: k, value: String(v) }
  }
  return null
}

function withReplacedCookieHeaders(headers, freshCookie) {
  const out = {}
  let existingCookie = ''
  if (headers && typeof headers === 'object') {
    for (const [k, v] of Object.entries(headers)) {
      if (v == null) continue
      if (k.toLowerCase() === 'cookie') {
        existingCookie = String(v)
      } else {
        out[k] = v
      }
    }
  }
  out.Cookie = replaceAuthCookie(existingCookie, freshCookie)
  return out
}

function isAuthHandshakePath(rawPath) {
  const pathname = String(rawPath || '').split('?')[0]
  return pathname === '/dsh-pocket-ios/login'
    || pathname === '/dsh-pocket-ios/pair'
    || pathname === '/dsh-pocket-ios/refresh'
}

function extractAuthCookiePair(cookieHeader) {
  const parts = String(cookieHeader ?? '').split(';')
  for (const part of parts) {
    const trimmed = part.trim()
    if (/^dsh-auth[^=]*=[^;]+/i.test(trimmed)) return trimmed
  }
  return null
}

function mergeSetCookieIntoReply(reply, freshCookie) {
  const setCookieLine = `${freshCookie}; Path=/; HttpOnly; SameSite=Lax`
  const nextSetCookies = Array.isArray(reply.set_cookies) ? [...reply.set_cookies] : []
  if (!nextSetCookies.some((c) => c.startsWith(`${freshCookie};`) || c === freshCookie)) {
    nextSetCookies.push(setCookieLine)
  }
  return {
    ...reply,
    headers: { ...(reply.headers || {}), 'set-cookie': setCookieLine },
    set_cookies: nextSetCookies,
  }
}

/**
 * Create the host-side E2EE WebSocket Relay client that connects to `relay.pobbot.com`
 * and bridges tunneled HTTP/WS requests to the local DSH proxy port.
 */
export function createRelayClient({
  relayUrl = DEFAULT_RELAY_URL,
  roomId,
  token,
  key,
  localBaseUrl,
  resolveFreshAuthCookie = null,
  WebSocketImpl = globalThis.WebSocket,
  keepaliveMs = RELAY_KEEPALIVE_MS,
  streamFlushMs = RELAY_STREAM_FLUSH_MS,
  streamMaxBatchBytes = RELAY_STREAM_MAX_BATCH_BYTES,
  random = Math.random,
  fetchImpl = globalThis.fetch,
  enableHealthProbe = true,
  log = () => {},
  onStateChange = () => {},
  onPeerState = () => {},
}) {
  const keyBuffer = decodeRelayKey(key)
  if (!keyBuffer) throw new Error('Invalid 32-byte base64url E2EE key')
  const wsUrl = buildRelayWebSocketURL({ relayUrl, roomId, token, role: 'host' })

  let stopped = true
  let ws = null
  let activeConnectSeq = 0
  let keepaliveTimer = null
  let connectTimer = null
  let reconnectTimer = null
  let reconnectDueAt = 0
  let reconnectAttempt = 0
  let state = 'idle' // idle | connecting | connected | error
  let lastError = null
  let clientOnline = false
  let clientCount = 0
  let cachedFreshAuthCookie = null
  let inFlightRefreshPromise = null
  const reassembler = new FrameReassembler(keyBuffer)
  const localSockets = new Map() // streamId -> WebSocket
  const localCoalescers = new Map() // streamId -> StreamFrameCoalescer

  async function getFreshAuthCookie({ force = false } = {}) {
    if (typeof resolveFreshAuthCookie !== 'function') return null
    if (!force && cachedFreshAuthCookie) return cachedFreshAuthCookie
    if (inFlightRefreshPromise) return inFlightRefreshPromise
    inFlightRefreshPromise = Promise.resolve()
      .then(() => resolveFreshAuthCookie({ force }))
      .then((cookie) => {
        const clean = typeof cookie === 'string' ? cookie.trim() : ''
        if (clean && /^dsh-auth[^=]*=[^;]+/i.test(clean)) {
          cachedFreshAuthCookie = clean
          return clean
        }
        return null
      })
      .catch(() => null)
      .finally(() => {
        inFlightRefreshPromise = null
      })
    return inFlightRefreshPromise
  }

  function setState(next, err = null) {
    state = next
    lastError = err
    onStateChange({ state, error: lastError, clientOnline, clientCount })
  }

  function clearTimers() {
    if (keepaliveTimer) { clearInterval(keepaliveTimer); keepaliveTimer = null }
    if (connectTimer) { clearTimeout(connectTimer); connectTimer = null }
    if (reconnectTimer) { clearTimeout(reconnectTimer); reconnectTimer = null }
    reconnectDueAt = 0
  }

  function closeAllLocalSockets() {
    for (const [id, coalescer] of localCoalescers.entries()) {
      coalescer.clear()
      localCoalescers.delete(id)
    }
    for (const [id, sock] of localSockets.entries()) {
      try { sock.close() } catch {}
      localSockets.delete(id)
    }
  }

  function sendEncrypted(obj) {
    if (!ws || ws.readyState !== 1) return false
    const frames = encodeEncryptedFrames(obj, keyBuffer)
    for (const f of frames) {
      ws.send(f)
    }
    return true
  }

  async function handlePlaintextMessage(buf) {
    let msg
    try {
      msg = JSON.parse(buf.toString('utf8'))
    } catch {
      return
    }
    if (!msg || typeof msg !== 'object') return

    if (msg.t === 'http_req') {
      const canAutoRefresh = typeof resolveFreshAuthCookie === 'function' && !isAuthHandshakePath(msg.path)
      let forwardMsg = msg
      let appliedFreshCookie = null

      if (canAutoRefresh && cachedFreshAuthCookie) {
        const incomingCookie = findHeaderCaseInsensitive(msg.headers, 'cookie')?.value ?? ''
        const incomingAuth = extractAuthCookiePair(incomingCookie)
        if (incomingAuth && incomingAuth !== cachedFreshAuthCookie) {
          forwardMsg = { ...msg, headers: withReplacedCookieHeaders(msg.headers, cachedFreshAuthCookie) }
          appliedFreshCookie = cachedFreshAuthCookie
        }
      }

      let reply = await forwardLocalHTTP(localBaseUrl, forwardMsg, {
        onStreamEnvelope: sendEncrypted,
        streamFlushMs,
        streamMaxBatchBytes,
      })

      if (canAutoRefresh && reply && reply.status === 401) {
        const fresh = await getFreshAuthCookie({ force: Boolean(appliedFreshCookie) })
        if (fresh) {
          const retryMsg = { ...msg, headers: withReplacedCookieHeaders(msg.headers, fresh) }
          reply = await forwardLocalHTTP(localBaseUrl, retryMsg, {
            onStreamEnvelope: sendEncrypted,
            streamFlushMs,
            streamMaxBatchBytes,
          })
          appliedFreshCookie = fresh
        }
      }

      if (reply && appliedFreshCookie && reply.status >= 200 && reply.status < 400) {
        reply = mergeSetCookieIntoReply(reply, appliedFreshCookie)
      }
      if (reply) sendEncrypted(reply)
      return
    }

    if (msg.t === 'ws_open') {
      const streamId = String(msg.id || '')
      if (!streamId) return
      if (!localBaseUrl) {
        sendEncrypted({ t: 'ws_err', id: streamId, message: 'localBaseUrl not configured' })
        return
      }
      let target
      try {
        const rawPath = String(msg.path || '/api/remote.mux')
        const httpTarget = new URL(rawPath.startsWith('/') ? rawPath : `/${rawPath}`, localBaseUrl)
        httpTarget.protocol = httpTarget.protocol === 'https:' ? 'wss:' : 'ws:'
        target = httpTarget.toString()
      } catch (err) {
        sendEncrypted({ t: 'ws_err', id: streamId, message: String(err?.message ?? err) })
        return
      }
      const prevCoalescer = localCoalescers.get(streamId)
      if (prevCoalescer) { prevCoalescer.clear(); localCoalescers.delete(streamId) }
      const prev = localSockets.get(streamId)
      if (prev) { try { prev.close() } catch {} }
      const rawHeaders = msg.headers && typeof msg.headers === 'object' ? msg.headers : null
      let wsHeaders = { 'x-dsh-relay-transport': '1' }
      if (rawHeaders) {
        for (const [k, v] of Object.entries(rawHeaders)) {
          if (v == null) continue
          const lower = k.toLowerCase()
          if (lower === 'host' || lower === 'connection' || lower === 'upgrade' || lower.startsWith('sec-websocket-')) continue
          wsHeaders[k] = String(v)
        }
      }
      if (typeof resolveFreshAuthCookie === 'function' && cachedFreshAuthCookie) {
        wsHeaders = withReplacedCookieHeaders(wsHeaders, cachedFreshAuthCookie)
      }
      const useBatch = msg.batch === true

      const openLocalWs = (attemptHeaders, retried) => {
        const localWs = Object.keys(attemptHeaders).length > 0
          ? new WebSocketImpl(target, { headers: attemptHeaders })
          : new WebSocketImpl(target)
        localSockets.set(streamId, localWs)
        const coalescer = useBatch
          ? new StreamFrameCoalescer({
              flushMs: streamFlushMs,
              maxBatchBytes: streamMaxBatchBytes,
              onFlush: (items) => {
                if (items.length === 1) {
                  sendEncrypted({ t: 'ws_msg', id: streamId, kind: items[0].kind, data: items[0].data })
                } else {
                  sendEncrypted({ t: 'ws_batch', id: streamId, items })
                }
              },
            })
          : null
        if (coalescer) localCoalescers.set(streamId, coalescer)
        localWs.binaryType = 'arraybuffer'
        let opened = false
        let retrying = false

        localWs.onopen = () => {
          opened = true
          sendEncrypted({ t: 'ws_opened', id: streamId })
        }
        localWs.onmessage = (event) => {
          if (typeof event.data === 'string') {
            if (coalescer) {
              coalescer.push({ kind: 'text', data: event.data }, Buffer.byteLength(event.data, 'utf8'))
            } else {
              sendEncrypted({ t: 'ws_msg', id: streamId, kind: 'text', data: event.data })
            }
          } else {
            const b = Buffer.from(event.data instanceof ArrayBuffer ? new Uint8Array(event.data) : event.data)
            const b64 = b.toString('base64')
            if (coalescer) {
              coalescer.push({ kind: 'bin', data: b64 }, b64.length)
            } else {
              sendEncrypted({ t: 'ws_msg', id: streamId, kind: 'bin', data: b64 })
            }
          }
        }
        localWs.onerror = (ev) => {
          if (!opened && !retried && typeof resolveFreshAuthCookie === 'function') {
            retrying = true
            coalescer?.clear()
            try { localWs.close() } catch {}
            void (async () => {
              const fresh = await getFreshAuthCookie({ force: true })
              if (fresh && localSockets.get(streamId) === localWs) {
                const retryHeaders = withReplacedCookieHeaders(attemptHeaders, fresh)
                openLocalWs(retryHeaders, true)
                return
              }
              if (localSockets.get(streamId) === localWs) {
                localCoalescers.delete(streamId)
                localSockets.delete(streamId)
                const detail = ev?.error?.message || ev?.message || 'local websocket error'
                sendEncrypted({ t: 'ws_err', id: streamId, message: detail })
              }
            })()
            return
          }
          coalescer?.flush()
          const detail = ev?.error?.message || ev?.message || 'local websocket error'
          sendEncrypted({ t: 'ws_err', id: streamId, message: detail })
        }
        localWs.onclose = (ev) => {
          if (retrying || localSockets.get(streamId) !== localWs) return
          coalescer?.flush()
          localCoalescers.delete(streamId)
          localSockets.delete(streamId)
          sendEncrypted({ t: 'ws_close', id: streamId, code: ev?.code ?? 1000, reason: ev?.reason ?? '' })
        }
      }

      openLocalWs(wsHeaders, false)
      return
    }

    if (msg.t === 'ws_msg') {
      const localWs = localSockets.get(String(msg.id || ''))
      if (!localWs || localWs.readyState !== 1) return
      if (msg.kind === 'bin') {
        localWs.send(Buffer.from(String(msg.data || ''), 'base64'))
      } else {
        localWs.send(String(msg.data ?? ''))
      }
      return
    }

    if (msg.t === 'ws_close') {
      const streamId = String(msg.id || '')
      const coalescer = localCoalescers.get(streamId)
      if (coalescer) {
        coalescer.clear()
        localCoalescers.delete(streamId)
      }
      const localWs = localSockets.get(streamId)
      if (localWs) {
        localSockets.delete(streamId)
        try { localWs.close(msg.code || 1000, msg.reason || '') } catch {}
      }
    }
  }

  function armReconnectTimer(delayMs, now = Date.now()) {
    const dueAt = now + delayMs
    if (reconnectTimer && reconnectDueAt >= dueAt) return
    if (reconnectTimer) { clearTimeout(reconnectTimer); reconnectTimer = null }
    reconnectDueAt = dueAt
    reconnectTimer = setTimeout(() => {
      reconnectTimer = null
      reconnectDueAt = 0
      connect()
    }, delayMs)
    reconnectTimer.unref?.()
  }

  function scheduleReconnect({ retryAfterMs = null, closeCode = null, healthProbe = false } = {}) {
    if (stopped) return
    const attemptForDelay = reconnectAttempt
    const startedAt = Date.now()
    const delayMs = computeReconnectDelayMs(attemptForDelay, { retryAfterMs, closeCode, random })
    reconnectAttempt += 1
    armReconnectTimer(delayMs, startedAt)

    if (healthProbe && retryAfterMs == null && enableHealthProbe && typeof fetchImpl === 'function') {
      const probeSeq = activeConnectSeq
      void probeRelayHealthRetryAfter(relayUrl, fetchImpl).then((probeRetryAfterMs) => {
        if (stopped || probeSeq !== activeConnectSeq || probeRetryAfterMs == null) return
        const extendedDelayMs = computeReconnectDelayMs(attemptForDelay, {
          retryAfterMs: probeRetryAfterMs,
          closeCode,
          random,
        })
        if (startedAt + extendedDelayMs > reconnectDueAt) {
          const remainingMs = Math.max(1_000, startedAt + extendedDelayMs - Date.now())
          log(`relay quota/backoff detected, extending reconnect to ${Math.ceil(remainingMs / 1000)}s`)
          armReconnectTimer(remainingMs, Date.now())
        }
      })
    }
  }

  function connect() {
    if (stopped) return
    if (typeof WebSocketImpl !== 'function') {
      setState('error', 'WebSocket is not available in this Node.js runtime (requires Node >= 22)')
      return
    }
    const seq = ++activeConnectSeq
    clearTimers()
    if (ws) {
      const stale = ws
      ws = null
      try { stale.close() } catch {}
    }
    setState('connecting', null)
    let currentWs
    try {
      currentWs = new WebSocketImpl(wsUrl)
      ws = currentWs
    } catch (err) {
      setState('error', String(err?.message ?? err))
      scheduleReconnect({ retryAfterMs: extractRetryHintFromFailure(err), healthProbe: true })
      return
    }
    currentWs.binaryType = 'arraybuffer'
    let opened = false
    let lastUpgradeRetryHint = null
    connectTimer = setTimeout(() => {
      if (stopped || seq !== activeConnectSeq || ws !== currentWs || opened) return
      if (currentWs.readyState !== 1) {
        log('relay connect timeout (12s), retrying...')
        ws = null
        clearTimers()
        try { currentWs.close() } catch {}
        if (!stopped) {
          setState('error', 'connect timeout')
          scheduleReconnect({ retryAfterMs: lastUpgradeRetryHint, healthProbe: true })
        }
      }
    }, 12_000)
    connectTimer.unref?.()

    currentWs.onopen = () => {
      if (stopped || seq !== activeConnectSeq || ws !== currentWs) return
      opened = true
      if (connectTimer) { clearTimeout(connectTimer); connectTimer = null }
      reconnectAttempt = 0
      reconnectDueAt = 0
      setState('connected', null)
      log(`relay connected: ${relayUrl}/r/${RELAY_APP_NAMESPACE}/${roomId}`)
      if (keepaliveTimer) { clearInterval(keepaliveTimer); keepaliveTimer = null }
      keepaliveTimer = setInterval(() => {
        if (ws === currentWs && currentWs.readyState === 1) {
          try { currentWs.send('ping') } catch {}
        }
      }, keepaliveMs)
      keepaliveTimer.unref?.()
    }

    currentWs.onmessage = (event) => {
      if (stopped || seq !== activeConnectSeq || ws !== currentWs) return
      const data = event.data
      if (typeof data === 'string') {
        if (data === 'pong') return
        try {
          const ctrl = JSON.parse(data)
          if (ctrl?.t === 'peer_state') {
            clientOnline = Boolean(ctrl.online)
            clientCount = Number(ctrl.count ?? 0)
            onPeerState({ role: ctrl.role, online: clientOnline, count: clientCount })
          }
        } catch {
          // Ignore unexpected plaintext frames; never accept unencrypted app traffic.
        }
        return
      }
      try {
        const complete = reassembler.push(data)
        if (complete) void handlePlaintextMessage(complete)
      } catch (err) {
        log(`relay decrypt/reassemble rejected: ${err?.message ?? err}`)
      }
    }

    currentWs.onerror = (err) => {
      if (stopped || seq !== activeConnectSeq || ws !== currentWs) return
      const hint = extractRetryHintFromFailure(err)
      if (hint != null) {
        lastUpgradeRetryHint = lastUpgradeRetryHint == null ? hint : Math.max(lastUpgradeRetryHint, hint)
      }
      log(`relay socket error: ${err?.message ?? 'error'}`)
    }

    currentWs.onclose = (ev) => {
      if (seq !== activeConnectSeq || ws !== currentWs) return
      clearTimers()
      closeAllLocalSockets()
      reassembler.clear()
      clientOnline = false
      clientCount = 0
      ws = null
      const hint = extractRetryHintFromFailure(ev) ?? lastUpgradeRetryHint
      if (!stopped) {
        setState('error', ev?.reason || `closed (${ev?.code ?? 0})`)
        scheduleReconnect({
          retryAfterMs: hint,
          closeCode: Number(ev?.code ?? 0) || null,
          healthProbe: !opened,
        })
      } else {
        setState('idle', null)
      }
    }
  }

  return {
    start() {
      if (!stopped) return
      stopped = false
      connect()
    },
    stop() {
      stopped = true
      activeConnectSeq += 1
      clearTimers()
      closeAllLocalSockets()
      reassembler.clear()
      if (ws) {
        const closing = ws
        ws = null
        try { closing.close(1000, 'host_stop') } catch {}
      }
      clientOnline = false
      clientCount = 0
      setState('idle', null)
    },
    status() {
      return {
        state,
        error: lastError,
        relayUrl,
        roomId,
        clientOnline,
        clientCount,
        reconnectAttempt,
        nextReconnectAt: reconnectDueAt || null,
      }
    },
    sendEncrypted,
  }
}
