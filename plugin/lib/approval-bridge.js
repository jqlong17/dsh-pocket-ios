/**
 * approval-bridge.js — 无状态跨端审批 HTTP 桥（供 iOS 通知动作 & Apple Watch 极速审批）。
 *
 * 安全与设计要点：
 * 1) 在本地 `127.0.0.1:<dshPort>/api/remote.mux` 维护 1 条常活 `$events` 流；
 * 2) `pending` Map 上限 200（FIFO 淘汰）+ 30 分钟 TTL + `reason` 上限 4 KiB + 在途去重 `inflight`；
 * 3) 非审批 waterfall 请求立即同步触发 `next`，绝不阻塞电脑端；
 * 4) 所有 timer 均 `.unref()`，插件卸载时 `stop()` 干净释放；
 * 5) APNs 推送零知识（绝不含 `reason`），严格 HTTPS/WSS + 禁私网/回环 SSRF + `redirect: 'error'` + 原子 0600 落盘。
 */
import { randomBytes, randomUUID } from 'node:crypto'
import { mkdir, open, readFile, rename, rm } from 'node:fs/promises'
import { dirname, join } from 'node:path'

export const ALLOWED_APPROVAL_DECISIONS = new Set(['allowed-once', 'rejected'])
export const MAX_BATCH_APPROVAL_IDS = 50
export const MAX_PUSH_DEVICES = 8
export const MAX_PENDING_APPROVALS = 200
export const PENDING_TTL_MS = 30 * 60 * 1000
export const MAX_REASON_BYTES = 4096
export const MAX_RUNNING_SESSIONS = 500
export const COMPLETION_COOLDOWN_MS = 5_000
export const MAX_QUICK_REPLY_BYTES = 2000
export const MAX_QUICK_REPLY_CACHE = 200
export const QUICK_REPLY_TTL_MS = 5 * 60 * 1000
export const MAX_COMPLETED_SESSIONS = 20
export const MAX_COMPLETED_PUBLIC = 10
export const COMPLETED_TTL_MS = 30 * 60 * 1000
export const MAX_QUICK_REPLY_BATCH = 20
export const MAX_DISMISS_BATCH = 50
export const APNS_TOKEN_RE = /^[0-9a-f]{64,200}$/i

const CONTROL_CHARS_RE = /[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069]+/g
const CONTROL_CHARS_TEST_RE = /[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069]/
const SAFE_REQUEST_ID_RE = /^[a-zA-Z0-9._:-]{1,64}$/

function isBlockedIPv4(octets) {
  const [a, b] = octets
  if (a === 0 || a === 10 || a === 127) return true
  if (a === 169 && b === 254) return true
  if (a === 172 && b >= 16 && b <= 31) return true
  if (a === 192 && b === 168) return true
  if (a === 100 && b >= 64 && b <= 127) return true
  return false
}

function isBlockedHost(hostname) {
  const host = String(hostname ?? '').toLowerCase().replace(/^\[|\]$/g, '')
  if (!host || host === 'localhost' || host.endsWith('.localhost') || host.endsWith('.local')) return true
  const v4 = host.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/)
  if (v4) {
    const octets = v4.slice(1).map(Number)
    if (octets.some((n) => n < 0 || n > 255)) return true
    return isBlockedIPv4(octets)
  }
  if (host === '::1' || host === '::') return true
  const v4Mapped = host.match(/^::ffff:(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/)
  if (v4Mapped) {
    return isBlockedIPv4(v4Mapped.slice(1).map(Number))
  }
  const v4MappedHex = host.match(/^::ffff:([0-9a-f]{1,4}):([0-9a-f]{1,4})$/)
  if (v4MappedHex) {
    const hi = parseInt(v4MappedHex[1], 16)
    const lo = parseInt(v4MappedHex[2], 16)
    return isBlockedIPv4([(hi >> 8) & 0xff, hi & 0xff, (lo >> 8) & 0xff, lo & 0xff])
  }
  if (/^(?:fc|fd)[0-9a-f]{2}:/i.test(host) || /^fe[89ab][0-9a-f]:/i.test(host)) return true
  return false
}

/**
 * 将 relay URL 归一化为 HTTP(S) origin；默认仅允许公网 `https:` / `wss:` 并拦截回环/私网/链路本地 SSRF。
 */
export function relayOriginFromUrl(rawUrl, { allowInsecureForTest = false } = {}) {
  if (typeof rawUrl !== 'string' || !rawUrl.trim()) return null
  try {
    const parsed = new URL(rawUrl.trim())
    if (parsed.protocol === 'wss:') parsed.protocol = 'https:'
    else if (parsed.protocol === 'https:') { /* ok */ }
    else if (allowInsecureForTest && (parsed.protocol === 'ws:' || parsed.protocol === 'http:')) {
      parsed.protocol = parsed.protocol === 'ws:' ? 'http:' : 'https:'
      if (rawUrl.trim().startsWith('http://')) parsed.protocol = 'http:'
    } else {
      return null
    }
    if (!allowInsecureForTest && isBlockedHost(parsed.hostname)) return null
    return parsed.origin
  } catch {
    return null
  }
}

function normalizeForRiskMatch(text) {
  return String(text ?? '')
    .replace(/\\\r?\n/g, '')
    .replace(/\\(['"])/g, '$1')
    .replace(/['"`]/g, '')
    .replace(/\s+/g, ' ')
    .trim()
}

const HIGH_RISK_PATTERNS = [
  /\brm\s+(?:[^;&|\n]*\s)?(?:-[a-z]*r[a-z]*f|-[a-z]*f[a-z]*r|--recursive\b)/i,
  /\brm(?=[\s])[^;&|\n]*(?:\s-[a-z]*r\b[^;&|\n]*\s-[a-z]*f\b|\s-[a-z]*f\b[^;&|\n]*\s-[a-z]*r\b)/i,
  /\brm\s+-[a-z]*r[a-z]*\s+\/(?:\s|$|\*)/i,
  /\bsudo\b/i,
  /\bgit\s+push\b[^;&|\n]*(?:--force(?:-with-lease)?|\s-f(?:\s|$)|\s\+[A-Za-z0-9_./-]+)/i,
  /\bgit\s+reset\s+--hard\b/i,
  /\bgit\s+clean\b[^;&|\n]*-[a-z]*f[a-z]*d[a-z]*x|-[a-z]*d[a-z]*f[a-z]*x/i,
  /\bchmod\s+(?:-[a-zA-Z]+\s+)*(?:0?777|a\+rwx)\b/i,
  /(?:~|\/root|\/Users\/[^/\s]+|\/home\/[^/\s]+)?\/\.(?:ssh|aws|kube|gnupg)\b/i,
  /(?:^|[\s/])\.env(?:\.[a-z0-9_-]+)?(?:\s|$)/i,
  /\bmkfs(?:\.[a-z0-9]+)?\b/i,
  /\bdd\s+if=/i,
  /\bdiskutil\b/i,
  /\bfind\b[^;&|\n]*\s-delete\b/i,
  /\b(?:curl|wget)\b[^|\n]*\|\s*(?:\/(?:usr\/)?bin\/)?(?:sh|bash|zsh|python3?)\b/i,
  /<\s*\(\s*(?:curl|wget)\b/i,
  /\bbase64\s+(?:-d|--decode)\b[^|\n]*\|\s*(?:\/(?:usr\/)?bin\/)?(?:sh|bash|zsh|python3?)\b/i,
  /\bsecurity\s+(?:find-generic-password|find-internet-password|dump-keychain)\b/i,
  /\b(?:shutdown|reboot|halt)\b/i,
  /\bdrop\s+(?:table|database)\b/i,
  /\bkillall\b/i,
]

/**
 * 判断审批请求是否为高危操作（与 DSHKit `ApprovalRiskClassifier` 规则保持一致）。
 */
export function isHighRiskApproval(toolName, reason) {
  const combined = normalizeForRiskMatch(`${String(toolName ?? '')}\n${String(reason ?? '')}`)
  return HIGH_RISK_PATTERNS.some((re) => re.test(combined))
}

function sanitizeField(value, maxLen) {
  return String(value ?? '').replace(CONTROL_CHARS_RE, '').trim().slice(0, maxLen)
}

function sanitizeEventId(value) {
  return String(value ?? '').replace(/[^a-zA-Z0-9._:-]/g, '').slice(0, 64)
}

function truncateUtf8(value, maxBytes) {
  const str = String(value ?? '')
  const buf = Buffer.from(str, 'utf8')
  if (buf.length <= maxBytes) return str
  return buf.subarray(0, maxBytes).toString('utf8').replace(/\uFFFD+$/, '')
}

function nonEmpty(value) {
  if (typeof value !== 'string') return ''
  const trimmed = value.trim()
  return trimmed.length > 0 ? trimmed : ''
}

function extractMethodName(raw) {
  if (nonEmpty(raw?.event)) return raw.event.trim()
  if (nonEmpty(raw?.method)) return raw.method.trim()
  if (nonEmpty(raw?.endpoint)) return raw.endpoint.trim()
  if (raw?.payload && typeof raw.payload === 'object') {
    if (nonEmpty(raw.payload.event)) return raw.payload.event.trim()
    if (nonEmpty(raw.payload.method)) return raw.payload.method.trim()
    if (nonEmpty(raw.payload.endpoint)) return raw.payload.endpoint.trim()
  }
  return ''
}

function extractArgs(raw) {
  if (raw?.request && typeof raw.request === 'object') return raw.request
  if (raw?.args && typeof raw.args === 'object') return raw.args
  if (raw?.payload && typeof raw.payload === 'object') {
    if (raw.payload.request && typeof raw.payload.request === 'object') return raw.payload.request
    if (raw.payload.args && typeof raw.payload.args === 'object') return raw.payload.args
    return raw.payload
  }
  return {}
}

function extractAgentId(raw) {
  return nonEmpty(raw?.agentId)
    || nonEmpty(raw?.payload?.agentId)
    || nonEmpty(raw?.request?.agentId)
    || ''
}

function extractReason(args) {
  const zh = nonEmpty(args?.displayReason?.zh) || nonEmpty(args?.displayReason?.['zh-Hans'])
  const en = nonEmpty(args?.displayReason?.en)
  const raw = nonEmpty(args?.reason)
  return truncateUtf8(zh || raw || en || '', MAX_REASON_BYTES)
}

function toPublicItem(entry) {
  return {
    eventId: entry.eventId,
    sessionId: entry.sessionId,
    sessionTitle: entry.sessionTitle,
    toolName: entry.toolName,
    reason: entry.reason,
    highRisk: entry.highRisk,
    createdAtMs: entry.createdAtMs,
  }
}

async function atomicWriteJson0600(filePath, data) {
  const dir = dirname(filePath)
  await mkdir(dir, { recursive: true, mode: 0o700 })
  const tmpPath = join(dir, `.tmp-${randomBytes(8).toString('hex')}.json`)
  const content = JSON.stringify(data, null, 2)
  let handle
  try {
    handle = await open(tmpPath, 'wx', 0o600)
    await handle.writeFile(content, 'utf8')
    await handle.sync()
    await handle.close()
    handle = null
    await rename(tmpPath, filePath)
  } catch (err) {
    if (handle) { try { await handle.close() } catch { /* ignore */ } }
    try { await rm(tmpPath, { force: true }) } catch { /* ignore */ }
    throw err
  }
}

/**
 * 极轻 APNs 设备令牌注册表 + 零知识审批推送分发器（不含敏感 `reason` 正文）。
 */
export function createApprovalPushRegistry({
  filePath,
  resolveRelayTarget = async () => null,
  fetchImpl = globalThis.fetch,
  allowInsecureForTest = false,
  log = () => {},
  now = () => Date.now(),
  timeoutMs = 5_000,
} = {}) {
  let devices = null
  let writeChain = Promise.resolve()

  const loadDevices = async () => {
    if (devices) return devices
    if (!filePath) {
      devices = []
      return devices
    }
    try {
      const raw = JSON.parse(await readFile(filePath, 'utf8'))
      devices = Array.isArray(raw)
        ? raw
            .filter((d) => typeof d?.deviceToken === 'string' && APNS_TOKEN_RE.test(d.deviceToken))
            .map((d) => ({
              deviceToken: d.deviceToken.toLowerCase(),
              sandbox: d.sandbox === true,
              updatedAtMs: Number(d.updatedAtMs) || 0,
            }))
            .slice(0, MAX_PUSH_DEVICES)
        : []
    } catch {
      devices = []
    }
    return devices
  }

  const persistSerialized = (mutator) => {
    const task = writeChain.then(async () => {
      const current = await loadDevices()
      const { next, changed, result } = mutator(current)
      if (changed) {
        devices = next
        if (filePath) await atomicWriteJson0600(filePath, next)
      }
      return result
    })
    writeChain = task.catch(() => {})
    return task
  }

  return {
    async registerDevice({ deviceToken, sandbox = false, enabled = true } = {}) {
      const token = typeof deviceToken === 'string' ? deviceToken.trim().toLowerCase() : ''
      if (!APNS_TOKEN_RE.test(token)) {
        return { status: 400, body: { ok: false, error: 'APPROVAL_INVALID_DEVICE_TOKEN' } }
      }
      const res = await persistSerialized((current) => {
        const filtered = current.filter((d) => d.deviceToken !== token)
        if (enabled === false) {
          return {
            next: filtered,
            changed: filtered.length !== current.length,
            result: { status: 200, body: { ok: true, status: 'removed', count: filtered.length } },
          }
        }
        const next = [{ deviceToken: token, sandbox: sandbox === true, updatedAtMs: now() }, ...filtered]
          .slice(0, MAX_PUSH_DEVICES)
        return {
          next,
          changed: true,
          result: { status: 200, body: { ok: true, status: 'registered', count: next.length } },
        }
      })
      log(`approval-push: ${res.body.status} devices=${res.body.count} sandbox=${sandbox === true}`)
      return res
    },
    async notifyApproval(entry) {
      if (!entry?.eventId || typeof fetchImpl !== 'function') return { sent: 0, removed: 0 }
      const current = await loadDevices()
      if (current.length === 0) {
        log('approval-push: skipped (no_devices)')
        return { sent: 0, removed: 0 }
      }
      const target = await resolveRelayTarget().catch(() => null)
      const origin = relayOriginFromUrl(target?.relayUrl, { allowInsecureForTest })
      if (!origin || !target?.roomId || !target?.token) {
        log('approval-push: skipped (no_relay)')
        return { sent: 0, removed: 0 }
      }
      const url = `${origin}/push/v1/approval`
      const staleTokens = new Set()
      let sent = 0
      let errors = 0

      await Promise.allSettled(
        current.map(async (dev) => {
          const controller = new AbortController()
          const timer = setTimeout(() => controller.abort(), timeoutMs)
          timer?.unref?.()
          try {
            // 零知识原则：严禁包含敏感命令正文 reason；eventId 对齐 pob-relay（<=64，[a-zA-Z0-9._:-]）。
            const payload = {
              app: sanitizeField(target.app || 'dsh', 16),
              roomId: sanitizeField(target.roomId, 64),
              deviceToken: dev.deviceToken,
              eventId: sanitizeEventId(entry.eventId),
              sessionId: sanitizeField(entry.sessionId ?? '', 64),
              toolName: sanitizeField(entry.toolName ?? '', 48),
              highRisk: entry.highRisk === true,
              sandbox: dev.sandbox === true,
            }
            const res = await fetchImpl(url, {
              method: 'POST',
              redirect: 'error',
              headers: {
                'content-type': 'application/json',
                'x-pob-token': String(target.token),
              },
              body: JSON.stringify(payload),
              signal: controller.signal,
            })
            if (res.ok) {
              sent += 1
            } else if (res.status === 410) {
              staleTokens.add(dev.deviceToken)
            } else if (res.status !== 503) {
              errors += 1
              log(`approval-push: relay returned HTTP ${res.status}`)
            }
          } catch {
            errors += 1
            // 网络异常静默降级，绝不阻塞审批主链。
          } finally {
            clearTimeout(timer)
          }
        })
      )

      if (staleTokens.size > 0) {
        await persistSerialized((latest) => {
          const next = latest.filter((d) => !staleTokens.has(d.deviceToken))
          return { next, changed: next.length !== latest.length, result: null }
        })
      }
      log(`approval-push: sent=${sent} removed=${staleTokens.size} err=${errors}`)
      return { sent, removed: staleTokens.size }
    },
    async notifyCompletion({ eventId, sessionId } = {}) {
      if (!eventId || !sessionId || typeof fetchImpl !== 'function') return { sent: 0, removed: 0 }
      const current = await loadDevices()
      if (current.length === 0) {
        log('completion-push: skipped (no_devices)')
        return { sent: 0, removed: 0 }
      }
      const target = await resolveRelayTarget().catch(() => null)
      const origin = relayOriginFromUrl(target?.relayUrl, { allowInsecureForTest })
      if (!origin || !target?.roomId || !target?.token) {
        log('completion-push: skipped (no_relay)')
        return { sent: 0, removed: 0 }
      }
      const url = `${origin}/push/v1/completion`
      const staleTokens = new Set()
      let sent = 0
      let errors = 0

      await Promise.allSettled(
        current.map(async (dev) => {
          const controller = new AbortController()
          const timer = setTimeout(() => controller.abort(), timeoutMs)
          timer?.unref?.()
          try {
            // 零知识原则：严禁包含会话标题或对话正文。
            const payload = {
              app: sanitizeField(target.app || 'dsh', 16),
              roomId: sanitizeField(target.roomId, 64),
              deviceToken: dev.deviceToken,
              eventId: sanitizeEventId(eventId),
              sessionId: sanitizeField(sessionId, 64),
              sandbox: dev.sandbox === true,
            }
            const res = await fetchImpl(url, {
              method: 'POST',
              redirect: 'error',
              headers: {
                'content-type': 'application/json',
                'x-pob-token': String(target.token),
              },
              body: JSON.stringify(payload),
              signal: controller.signal,
            })
            if (res.ok) {
              sent += 1
            } else if (res.status === 410) {
              staleTokens.add(dev.deviceToken)
            } else if (res.status !== 503) {
              errors += 1
              log(`completion-push: relay returned HTTP ${res.status}`)
            }
          } catch {
            errors += 1
          } finally {
            clearTimeout(timer)
          }
        })
      )

      if (staleTokens.size > 0) {
        await persistSerialized((latest) => {
          const next = latest.filter((d) => !staleTokens.has(d.deviceToken))
          return { next, changed: next.length !== latest.length, result: null }
        })
      }
      log(`completion-push: sent=${sent} removed=${staleTokens.size} err=${errors}`)
      return { sent, removed: staleTokens.size }
    },
  }
}

/**
 * 创建无状态审批桥实例。
 */
export function createApprovalBridge({
  localBaseUrl,
  resolveAuthCookie = async () => null,
  resolveSessionTitle = () => '',
  onApprovalEnqueued = null,
  onSessionCompleted = null,
  log = () => {},
  WebSocketImpl = globalThis.WebSocket,
  fetchImpl = globalThis.fetch,
  now = () => Date.now(),
  retryBaseMs = 300,
  retryMaxMs = 10_000,
  maxPending = MAX_PENDING_APPROVALS,
  pendingTtlMs = PENDING_TTL_MS,
  rpcTimeoutMs = 10_000,
  completionCooldownMs = COMPLETION_COOLDOWN_MS,
} = {}) {
  const pending = new Map() // eventId -> entry
  const inflight = new Map() // eventId -> Promise<{ status, elapsedMs? }>
  const runningSessions = new Map() // sessionId -> startedAtMs
  const lastCompletedPushAt = new Map() // sessionId -> lastPushedAtMs
  const recentQuickReplies = new Map() // requestId -> sentAtMs
  const inflightQuickReplies = new Map() // requestId -> Promise
  const completedSessions = new Map() // sessionId -> { eventId, sessionId, sessionTitle, summary, completedAtMs }
  let revision = 0
  let disposed = false
  let running = false
  let activeWs = null
  let activeClientId = ''
  let reconnectTimer = null
  let retryDelayMs = retryBaseMs
  let cachedCookie = ''

  const prunePending = () => {
    const cutoff = now() - pendingTtlMs
    let removed = 0
    for (const [id, entry] of pending) {
      if (entry.createdAtMs < cutoff) {
        pending.delete(id)
        removed += 1
      }
    }
    while (pending.size > maxPending) {
      const oldestKey = pending.keys().next().value
      if (oldestKey === undefined) break
      pending.delete(oldestKey)
      removed += 1
    }
    if (removed > 0) revision += 1
  }

  const scheduleReconnect = () => {
    if (disposed || !running || reconnectTimer) return
    const delay = retryDelayMs
    retryDelayMs = Math.min(retryDelayMs * 2, retryMaxMs)
    reconnectTimer = setTimeout(() => {
      reconnectTimer = null
      void connect()
    }, delay)
    reconnectTimer?.unref?.()
  }

  const postLocalRpc = async (method, args, timeoutOverrideMs = rpcTimeoutMs) => {
    if (!localBaseUrl || typeof fetchImpl !== 'function') {
      throw new Error('APPROVAL_TRANSPORT_UNAVAILABLE')
    }
    const url = `${String(localBaseUrl).replace(/\/+$/, '')}/api/${method}`
    const payload = JSON.stringify({
      type: 'client-request',
      rpcId: randomUUID(),
      method,
      payload: { args },
    })
    const execOnce = async (cookie) => {
      const headers = { 'content-type': 'application/json' }
      if (cookie) headers.cookie = cookie
      const controller = new AbortController()
      const timer = setTimeout(() => controller.abort(), timeoutOverrideMs)
      timer?.unref?.()
      try {
        return await fetchImpl(url, { method: 'POST', redirect: 'error', headers, body: payload, signal: controller.signal })
      } finally {
        clearTimeout(timer)
      }
    }
    let res = await execOnce(cachedCookie)
    if (res.status === 401 || res.status === 403) {
      const refreshed = await resolveAuthCookie().catch(() => null)
      if (refreshed) {
        cachedCookie = refreshed
        res = await execOnce(refreshed)
      }
    }
    if (!res.ok) throw new Error(`HTTP_${res.status}`)
    const data = await res.json().catch(() => null)
    if (data?.error || data?.result?.ok === false) {
      throw new Error(String(data?.result?.error?.message ?? data?.error?.message ?? 'RPC_FAILED'))
    }
    return data
  }

  const postEventResult = (args) => postLocalRpc('$events/result', args)

  const hasPendingApprovalForSession = (sid) => {
    for (const entry of pending.values()) {
      if (entry.sessionId === sid) return true
    }
    return false
  }

  const parseSessionStatusEmit = (args) => {
    if (!Array.isArray(args) || args.length === 0) return null
    const first = args[0]
    if (typeof first === 'string' && first.trim()) {
      const second = args[1]
      let running = null
      if (typeof second === 'boolean') running = second
      else if (typeof second?.running === 'boolean') running = second.running
      else if (second?.state === 'running') running = true
      else if (second?.state === 'idle' || second?.state === 'stopped') running = false
      if (running === null) return null
      return { sessionId: first.trim(), running }
    }
    if (first && typeof first === 'object') {
      const sid = nonEmpty(first.sessionId) || nonEmpty(first.agentId)
      if (sid && typeof first.running === 'boolean') {
        return { sessionId: sid, running: first.running }
      }
    }
    return null
  }

  const compactSummaryText = (raw) => {
    const cleaned = String(raw ?? '')
      .replace(/```[\s\S]*?```/g, ' ')
      .replace(CONTROL_CHARS_RE, ' ')
      .replace(/[*_`#>]+/g, '')
      .replace(/\s+/g, ' ')
      .trim()
    return cleaned.slice(0, 120)
  }

  const pruneCompletedSessions = () => {
    const cutoff = now() - COMPLETED_TTL_MS
    let removed = 0
    for (const [sid, entry] of completedSessions) {
      if (entry.completedAtMs < cutoff) {
        completedSessions.delete(sid)
        removed += 1
      }
    }
    while (completedSessions.size > MAX_COMPLETED_SESSIONS) {
      const oldest = completedSessions.keys().next().value
      if (oldest === undefined) break
      completedSessions.delete(oldest)
      removed += 1
    }
    if (removed > 0) revision += 1
  }

  const enrichCompletedSession = async (sid, eventId) => {
    let title = ''
    let summary = ''
    try {
      const listRes = await postLocalRpc('session/list', { _request: {} }, 3_000)
      const items = listRes?.result?.value?.items ?? listRes?.items ?? []
      const match = Array.isArray(items) ? items.find((it) => String(it?.sessionId ?? '') === sid) : null
      const rawTitle = match?.projections?.values?.title ?? match?.title
      if (typeof rawTitle === 'string' && rawTitle.trim()) {
        title = sanitizeField(rawTitle, 32)
      }
    } catch { /* 非阻塞回退空串 */ }
    try {
      const pageRes = await postLocalRpc('session/page', { request: { address: { kind: 'session', sessionId: sid }, maxMessages: 4 } }, 3_000)
      const records = pageRes?.result?.value?.records ?? pageRes?.records ?? []
      if (Array.isArray(records)) {
        for (const rec of records) {
          const ev = rec?.event
          if (ev?.type !== 'assistant/message') continue
          const blocks = ev?.data?.message?.content ?? []
          const joined = Array.isArray(blocks)
            ? blocks.filter((b) => b?.type === 'text' && typeof b?.text === 'string').map((b) => b.text).join(' ').trim()
            : ''
          if (joined) summary = compactSummaryText(joined)
        }
      }
    } catch { /* 非阻塞回退空串 */ }

    const current = completedSessions.get(sid)
    // 若该会话已被重启/忽略/继续，绝不覆盖或复活。
    if (!current || current.eventId !== eventId) return
    if (title || summary) {
      current.sessionTitle = title || current.sessionTitle
      current.summary = summary || current.summary
      revision += 1
    }
  }

  const handleSessionStatus = (args) => {
    const parsed = parseSessionStatusEmit(args)
    if (!parsed) return
    const { sessionId: sid, running } = parsed
    const ts = now()
    if (running) {
      if (runningSessions.size >= MAX_RUNNING_SESSIONS && !runningSessions.has(sid)) {
        const oldest = runningSessions.keys().next().value
        if (oldest !== undefined) runningSessions.delete(oldest)
      }
      runningSessions.set(sid, ts)
      if (completedSessions.delete(sid)) revision += 1
      return
    }
    // 仅在已知 true -> false 边沿触发；冷启动直接收到 false 不误推。
    if (!runningSessions.delete(sid)) return
    const lastAt = lastCompletedPushAt.get(sid) ?? 0
    if (ts - lastAt < completionCooldownMs) return
    if (hasPendingApprovalForSession(sid)) return

    if (lastCompletedPushAt.size >= MAX_RUNNING_SESSIONS && !lastCompletedPushAt.has(sid)) {
      const oldest = lastCompletedPushAt.keys().next().value
      if (oldest !== undefined) lastCompletedPushAt.delete(oldest)
    }
    lastCompletedPushAt.set(sid, ts)
    const eventId = `done-${randomBytes(6).toString('hex')}`
    completedSessions.delete(sid)
    completedSessions.set(sid, { eventId, sessionId: sid, sessionTitle: '', summary: '', completedAtMs: ts })
    pruneCompletedSessions()
    revision += 1

    if (typeof onSessionCompleted === 'function') {
      try {
        Promise.resolve(onSessionCompleted({ eventId, sessionId: sid })).catch((err) => {
          log(`approval-bridge: onSessionCompleted error=${err?.message ?? err}`)
        })
      } catch (err) {
        log(`approval-bridge: onSessionCompleted sync error=${err?.message ?? err}`)
      }
    }
    void enrichCompletedSession(sid, eventId).catch(() => {})
  }

  const pruneQuickReplyCache = () => {
    const cutoff = now() - QUICK_REPLY_TTL_MS
    for (const [id, sentAt] of recentQuickReplies) {
      if (sentAt < cutoff) recentQuickReplies.delete(id)
    }
    while (recentQuickReplies.size > MAX_QUICK_REPLY_CACHE) {
      const oldest = recentQuickReplies.keys().next().value
      if (oldest === undefined) break
      recentQuickReplies.delete(oldest)
    }
  }

  const sendNextImmediately = (clientId, eventId) => {
    void postEventResult({ clientId, eventId, outcome: { kind: 'next' } }).catch((err) => {
      log(`approval-bridge: next failed eventId=${String(eventId).slice(0, 12)} err=${err?.message ?? err}`)
    })
  }

  const handleFrame = (rawText) => {
    let object
    try {
      object = JSON.parse(typeof rawText === 'string' ? rawText : Buffer.from(rawText).toString('utf8'))
    } catch {
      return
    }
    const frame = object?.type === 'item' && object?.value && typeof object.value === 'object'
      ? object.value
      : object
    if (!frame || typeof frame !== 'object') return

    if (frame.type === 'ready' && nonEmpty(frame.clientId)) {
      const nextClientId = frame.clientId.trim()
      activeClientId = nextClientId
      retryDelayMs = retryBaseMs
      let removed = 0
      for (const [id, entry] of pending) {
        if (entry.clientId !== nextClientId) {
          pending.delete(id)
          removed += 1
        }
      }
      if (removed > 0) revision += 1
      log('approval-bridge: ready')
      return
    }

    if (frame.type === 'cancel') {
      const eventId = nonEmpty(frame.eventId)
      if (eventId && pending.delete(eventId)) revision += 1
      return
    }

    if (frame.type === 'emit') {
      if (frame.event === 'api-session/status' && Array.isArray(frame.args)) {
        handleSessionStatus(frame.args)
      }
      return
    }
    const eventId = nonEmpty(frame.eventId)
    if (!eventId || !activeClientId) return

    const method = extractMethodName(frame)
    if (method !== 'approval/request') {
      sendNextImmediately(activeClientId, eventId)
      return
    }

    const args = extractArgs(frame)
    const toolName = nonEmpty(args?.toolName)
    if (!toolName) {
      sendNextImmediately(activeClientId, eventId)
      return
    }

    prunePending()
    const sessionId = extractAgentId(frame)
    const reason = extractReason(args)
    let sessionTitle = ''
    try {
      sessionTitle = sessionId ? String(resolveSessionTitle(sessionId) ?? '') : ''
    } catch {
      sessionTitle = ''
    }
    const entry = {
      eventId,
      clientId: activeClientId,
      sessionId,
      sessionTitle,
      toolName,
      reason,
      highRisk: isHighRiskApproval(toolName, `${reason}\n${nonEmpty(args?.reason)}`),
      createdAtMs: now(),
    }
    const isNew = !pending.has(eventId)
    pending.set(eventId, entry)
    prunePending()
    revision += 1
    log(`approval-bridge: enqueued tool=${sanitizeField(toolName, 48)} highRisk=${entry.highRisk} pending=${pending.size}`)
    if (isNew && typeof onApprovalEnqueued === 'function') {
      try {
        Promise.resolve(onApprovalEnqueued(toPublicItem(entry))).catch((err) => {
          log(`approval-bridge: onApprovalEnqueued error=${err?.message ?? err}`)
        })
      } catch (err) {
        log(`approval-bridge: onApprovalEnqueued sync error=${err?.message ?? err}`)
      }
    }
  }

  const connect = async () => {
    if (disposed || !running) return
    if (typeof WebSocketImpl !== 'function' || !localBaseUrl) {
      log('approval-bridge: WebSocket unavailable, bridge disabled')
      return
    }
    const cookie = await resolveAuthCookie().catch(() => null)
    if (disposed || !running) return
    if (cookie) cachedCookie = cookie

    let wsUrl
    try {
      const target = new URL('/api/remote.mux', localBaseUrl)
      target.protocol = target.protocol === 'https:' ? 'wss:' : 'ws:'
      wsUrl = target.toString()
    } catch {
      return
    }

    const headers = cachedCookie ? { cookie: cachedCookie } : undefined
    let ws
    try {
      ws = headers ? new WebSocketImpl(wsUrl, { headers }) : new WebSocketImpl(wsUrl)
    } catch (err) {
      log(`approval-bridge: ws init failed err=${err?.message ?? err}`)
      scheduleReconnect()
      return
    }
    activeWs = ws

    ws.onopen = () => {
      if (disposed || activeWs !== ws) return
      retryDelayMs = retryBaseMs
      try {
        ws.send(JSON.stringify({ type: 'open', streamId: randomUUID(), endpoint: '$events', payload: { args: {} } }))
      } catch {
        try { ws.close() } catch { /* ignore */ }
      }
    }
    ws.onmessage = (event) => {
      if (disposed || activeWs !== ws) return
      handleFrame(event?.data)
    }
    ws.onerror = (event) => {
      const msg = sanitizeField(event?.message ?? event?.error?.message ?? 'ws_error', 80)
      log(`approval-bridge: ws error err=${msg}`)
    }
    ws.onclose = (event) => {
      if (activeWs === ws) {
        activeWs = null
        activeClientId = ''
      }
      const code = Number(event?.code ?? 0) || 0
      const reason = sanitizeField(event?.reason ?? '', 60)
      log(`approval-bridge: ws close code=${code} reason=${reason}`)
      if (!disposed && running) scheduleReconnect()
    }
  }

  const settleOne = async (eventId, decision) => {
    const inFlightPromise = inflight.get(eventId)
    if (inFlightPromise) {
      await inFlightPromise.catch(() => {})
      return { status: 'already_settled' }
    }
    const entry = pending.get(eventId)
    if (!entry) return { status: 'already_settled' }

    const run = (async () => {
      const start = now()
      await postEventResult({
        clientId: entry.clientId,
        eventId: entry.eventId,
        outcome: { kind: 'result', value: decision },
      })
      if (pending.get(eventId)?.clientId === entry.clientId) {
        pending.delete(eventId)
        revision += 1
      }
      return { status: 'settled', elapsedMs: Math.max(0, now() - start) }
    })()

    inflight.set(eventId, run)
    try {
      return await run
    } finally {
      if (inflight.get(eventId) === run) inflight.delete(eventId)
    }
  }

  return {
    start() {
      if (disposed || running) return
      running = true
      void connect()
    },
    stop() {
      disposed = true
      running = false
      if (reconnectTimer) {
        clearTimeout(reconnectTimer)
        reconnectTimer = null
      }
      if (activeWs) {
        const ws = activeWs
        activeWs = null
        try { ws.close() } catch { /* ignore */ }
      }
      activeClientId = ''
      inflight.clear()
      pending.clear()
      runningSessions.clear()
      lastCompletedPushAt.clear()
      recentQuickReplies.clear()
      inflightQuickReplies.clear()
      completedSessions.clear()
    },
    async quickReply({ sessionId, text, requestId, timeZone } = {}) {
      const rawSid = typeof sessionId === 'string' ? sessionId : ''
      const sid = rawSid.trim()
      if (!sid || sid.length > 64 || CONTROL_CHARS_TEST_RE.test(rawSid)) {
        return { status: 400, body: { ok: false, error: 'QUICK_REPLY_INVALID_SESSION' } }
      }
      const trimmedText = typeof text === 'string' ? text.trim() : ''
      if (!trimmedText || Buffer.byteLength(trimmedText, 'utf8') > MAX_QUICK_REPLY_BYTES) {
        return { status: 400, body: { ok: false, error: 'QUICK_REPLY_INVALID_TEXT' } }
      }
      const reqId = typeof requestId === 'string' ? requestId.trim() : ''
      if (!SAFE_REQUEST_ID_RE.test(reqId)) {
        return { status: 400, body: { ok: false, error: 'QUICK_REPLY_INVALID_REQUEST_ID' } }
      }
      pruneQuickReplyCache()
      if (recentQuickReplies.has(reqId)) {
        if (completedSessions.delete(sid)) revision += 1
        return { status: 200, body: { ok: true, status: 'already_sent' } }
      }
      const activePromise = inflightQuickReplies.get(reqId)
      if (activePromise) {
        await activePromise.catch(() => {})
        if (completedSessions.delete(sid)) revision += 1
        return { status: 200, body: { ok: true, status: 'already_sent' } }
      }
      const tz = sanitizeField(timeZone || 'UTC', 64) || 'UTC'
      const run = (async () => {
        await postLocalRpc('session/prompt', {
          request: {
            requestId: reqId,
            sessionId: sid,
            mode: 'queue',
            content: [{ type: 'text', text: trimmedText }],
            clientTimeZone: tz,
          },
        })
        recentQuickReplies.set(reqId, now())
        if (completedSessions.delete(sid)) revision += 1
        pruneQuickReplyCache()
      })()
      inflightQuickReplies.set(reqId, run)
      try {
        await run
        return { status: 200, body: { ok: true, status: 'sent' } }
      } catch (err) {
        return {
          status: 502,
          body: { ok: false, error: 'QUICK_REPLY_SEND_FAILED', message: String(err?.message ?? err) },
        }
      } finally {
        if (inflightQuickReplies.get(reqId) === run) inflightQuickReplies.delete(reqId)
      }
    },
    async quickReplyBatch({ items, text, timeZone } = {}) {
      if (!Array.isArray(items) || items.length === 0 || items.length > MAX_QUICK_REPLY_BATCH) {
        return { status: 400, body: { ok: false, error: 'QUICK_REPLY_INVALID_ITEMS' } }
      }
      const trimmedText = typeof text === 'string' ? text.trim() : ''
      if (!trimmedText || Buffer.byteLength(trimmedText, 'utf8') > MAX_QUICK_REPLY_BYTES) {
        return { status: 400, body: { ok: false, error: 'QUICK_REPLY_INVALID_TEXT' } }
      }
      const seen = new Set()
      const cleanItems = []
      for (const item of items) {
        const rawSid = typeof item?.sessionId === 'string' ? item.sessionId : ''
        const sid = rawSid.trim()
        const reqId = typeof item?.requestId === 'string' ? item.requestId.trim() : ''
        if (!sid || sid === '*' || sid.length > 64 || CONTROL_CHARS_TEST_RE.test(rawSid) || !SAFE_REQUEST_ID_RE.test(reqId)) {
          return { status: 400, body: { ok: false, error: 'QUICK_REPLY_INVALID_ITEMS' } }
        }
        if (!seen.has(sid)) {
          seen.add(sid)
          cleanItems.push({ sessionId: sid, requestId: reqId })
        }
      }
      const sent = []
      const alreadySent = []
      const failed = []
      const results = await Promise.allSettled(
        cleanItems.map((it) =>
          this.quickReply({ sessionId: it.sessionId, requestId: it.requestId, text: trimmedText, timeZone })
        )
      )
      results.forEach((r, idx) => {
        const sid = cleanItems[idx].sessionId
        if (r.status === 'fulfilled' && r.value.status === 200) {
          if (r.value.body.status === 'already_sent') alreadySent.push(sid)
          else sent.push(sid)
        } else {
          failed.push(sid)
        }
      })
      return { status: 200, body: { ok: true, sent, alreadySent, failed } }
    },
    dismissCompleted({ sessionIds } = {}) {
      if (!Array.isArray(sessionIds) || sessionIds.length === 0 || sessionIds.length > MAX_DISMISS_BATCH) {
        return { status: 400, body: { ok: false, error: 'DISMISS_INVALID_SESSION_IDS' } }
      }
      // 原子校验：全部合法后才统一删除，杜绝遇非法项产生部分删除。
      const cleanIds = []
      for (const raw of sessionIds) {
        const rawSid = typeof raw === 'string' ? raw : ''
        const sid = rawSid.trim()
        if (!sid || sid === '*' || sid.length > 64 || CONTROL_CHARS_TEST_RE.test(rawSid)) {
          return { status: 400, body: { ok: false, error: 'DISMISS_INVALID_SESSION_IDS' } }
        }
        cleanIds.push(sid)
      }
      let dismissed = 0
      for (const sid of cleanIds) {
        if (completedSessions.delete(sid)) dismissed += 1
      }
      if (dismissed > 0) revision += 1
      return { status: 200, body: { ok: true, dismissed } }
    },
    getPending() {
      prunePending()
      pruneCompletedSessions()
      const completed = Array.from(completedSessions.values())
        .sort((a, b) => b.completedAtMs - a.completedAtMs)
        .slice(0, MAX_COMPLETED_PUBLIC)
        .map((c) => ({
          eventId: c.eventId,
          sessionId: c.sessionId,
          sessionTitle: c.sessionTitle,
          summary: c.summary,
          completedAtMs: c.completedAtMs,
        }))
      return {
        ok: true,
        revision,
        items: Array.from(pending.values()).map(toPublicItem),
        completed,
      }
    },
    async decide({ eventId, decision } = {}) {
      if (!ALLOWED_APPROVAL_DECISIONS.has(decision)) {
        return { status: 400, body: { ok: false, error: 'APPROVAL_INVALID_DECISION' } }
      }
      const id = nonEmpty(eventId)
      if (!id) {
        return { status: 400, body: { ok: false, error: 'APPROVAL_MISSING_EVENT_ID' } }
      }
      try {
        const res = await settleOne(id, decision)
        return { status: 200, body: { ok: true, ...res } }
      } catch (err) {
        return {
          status: 502,
          body: { ok: false, error: 'APPROVAL_SETTLE_FAILED', message: String(err?.message ?? err) },
        }
      }
    },
    async decideBatch({ eventIds, decision } = {}) {
      if (!ALLOWED_APPROVAL_DECISIONS.has(decision)) {
        return { status: 400, body: { ok: false, error: 'APPROVAL_INVALID_DECISION' } }
      }
      if (!Array.isArray(eventIds) || eventIds.length === 0 || eventIds.length > MAX_BATCH_APPROVAL_IDS) {
        return { status: 400, body: { ok: false, error: 'APPROVAL_INVALID_EVENT_IDS' } }
      }
      const uniqueIds = []
      const seen = new Set()
      for (const raw of eventIds) {
        const id = nonEmpty(raw)
        if (!id || id === '*') {
          return { status: 400, body: { ok: false, error: 'APPROVAL_INVALID_EVENT_IDS' } }
        }
        if (!seen.has(id)) {
          seen.add(id)
          uniqueIds.push(id)
        }
      }
      const results = await Promise.allSettled(uniqueIds.map((id) => settleOne(id, decision)))
      let settled = 0
      let alreadySettled = 0
      let failed = 0
      const settledIds = []
      const failedIds = []
      results.forEach((item, idx) => {
        const id = uniqueIds[idx]
        if (item.status === 'fulfilled') {
          if (item.value.status === 'settled') settled += 1
          else alreadySettled += 1
          settledIds.push(id)
        } else {
          failed += 1
          failedIds.push(id)
        }
      })
      return {
        status: 200,
        body: { ok: true, settled, alreadySettled, failed, settledIds, failedIds },
      }
    },
  }
}
