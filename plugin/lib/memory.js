// 记忆：存用户与 agent 之间跨会话的事实，并把它注入系统提示。
//
// 为什么放在连接器里而不是 App 里：记忆必须跟着那台电脑上的 agent 走，
// 换一台手机、重装 App 都还在；而且 agent 要能自己读写（memory 工具）。
//
// 设计取舍见 spec/2026-12-02-1530-memory-tab.md：
// - 只有一根轴：作用域（global / project:<路径> / session:<id>）；
//   早先的 about/preference/project/other 分类不改变任何行为，已删除。
// - 小列表、常驻上下文，不做向量检索；
// - 默认关闭：它改写了用户的每一轮请求，必须由用户显式打开；
// - 注入有上限（条数与字数），超出的按最近更新截断。

import { appendFile, mkdir, readFile, rename, rm, stat, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { homedir } from 'node:os'
import { randomUUID } from 'node:crypto'
import { buildZip } from './zip.js'

/** 当前事实：与连接器其它状态放在同一目录。 */
export const MEMORY_FACT_PATH = join(homedir(), '.dsh', 'dsh-pocket-ios', 'fact.json')
/** 变更旅程（add/update/remove/enable），逐行 JSON。 */
export const MEMORY_JOURNEY_PATH = join(homedir(), '.dsh', 'dsh-pocket-ios', 'journey.jsonl')
/** 旧文件名，仅用于迁移读取。 */
const LEGACY_FACT_PATH = join(homedir(), '.dsh', 'dsh-pocket-ios', 'memory.json')
const LEGACY_JOURNEY_PATH = join(homedir(), '.dsh', 'dsh-pocket-ios', 'memory-history.jsonl')
/** 历史超过这个大小就轮转一份 .1，避免无限增长。 */
const MAX_HISTORY_BYTES = 2 * 1024 * 1024

/** 存储上限：超过拒绝新增，避免记忆无限膨胀。 */
export const MAX_ENTRIES = 100
/** 单条文本上限（字符）。 */
export const MAX_TEXT = 200
/** 注入上限：条数与字数，两者先到先截。 */
export const PROMPT_MAX_ENTRIES = 40
export const PROMPT_MAX_CHARS = 1800

/** 可预期的业务错误：调用方按 code 转成 HTTP 状态或工具话术。 */
export class MemoryError extends Error {
  constructor(code, message) {
    super(message)
    this.name = 'MemoryError'
    this.code = code
  }
}

const nowSeconds = () => Math.floor(Date.now() / 1000)

function emptyStore() {
  // enabled 默认 false：记忆会改写每一轮请求，必须用户显式打开。
  return { version: 3, enabled: false, entries: [] }
}

/** 作用域：global、project:<绝对路径>、session:<会话 id>。 */
export function normalizeScope(value) {
  const raw = String(value ?? '').trim()
  if (!raw || raw === 'global') return 'global'
  if (raw.startsWith('project:')) {
    const path = raw.slice('project:'.length).trim().replace(/\/+$/, '')
    if (!path.startsWith('/')) throw new MemoryError('invalid-scope', '项目记忆需要绝对路径')
    if (path.length > 1024) throw new MemoryError('invalid-scope', '项目路径过长')
    return `project:${path}`
  }
  if (raw.startsWith('session:')) {
    const id = raw.slice('session:'.length).trim()
    if (!id) throw new MemoryError('invalid-scope', '会话记忆缺少会话 id')
    return `session:${id}`
  }
  throw new MemoryError('invalid-scope', '未知的记忆作用域')
}

/** 去重键：同一作用域内，大小写与首尾空白不敏感。 */
export function dedupeKey(text, scope = 'global') {
  return `${scope}\u0000${String(text ?? '').trim().toLowerCase()}`
}

/**
 * 校验并规范化一条记忆文本。
 * @param {unknown} raw
 * @returns {string}
 */
export function normalizeText(raw) {
  const text = String(raw ?? '').replace(/\s+/g, ' ').trim()
  if (!text) throw new MemoryError('invalid-text', '记忆内容不能为空')
  if (text.length > MAX_TEXT) throw new MemoryError('too-long', `一条记忆最多 ${MAX_TEXT} 个字`)
  return text
}

/**
 * 把磁盘上的任意 JSON 解析成合法 store。脏数据逐条丢弃，不整份失败。
 * 旧文件里的 category 等字段在这一步丢掉（已没有行为意义）。
 * @param {unknown} raw
 */
export function parseStore(raw) {
  let object = raw
  if (typeof raw === 'string') {
    try {
      object = JSON.parse(raw)
    } catch {
      return emptyStore()
    }
  }
  if (!object || typeof object !== 'object' || !Array.isArray(object.entries)) return emptyStore()
  const seen = new Set()
  const entries = []
  for (const item of object.entries) {
    if (!item || typeof item !== 'object') continue
    const text = String(item.text ?? '').replace(/\s+/g, ' ').trim()
    if (!text || text.length > MAX_TEXT) continue
    let scope = 'global'
    try {
      scope = normalizeScope(item.scope)
    } catch {
      continue
    }
    const key = dedupeKey(text, scope)
    if (seen.has(key)) continue
    seen.add(key)
    const createdAt = Number.isFinite(item.createdAt) ? item.createdAt : nowSeconds()
    entries.push({
      id: typeof item.id === 'string' && item.id ? item.id : `m_${randomUUID()}`,
      text,
      scope,
      source: item.source === 'agent' ? 'agent' : item.source === 'auto' ? 'auto' : 'user',
      createdAt,
      updatedAt: Number.isFinite(item.updatedAt) ? item.updatedAt : createdAt,
    })
    if (entries.length >= MAX_ENTRIES) break
  }
  return { version: 3, enabled: object.enabled === true, entries }
}

/**
 * 新增一条。同一作用域内同文本已存在时返回已有条目，不重复写。
 * @returns {{store: object, entry: object, duplicate: boolean}}
 */
export function addEntry(store, { text, source = 'user', scope = 'global', at = nowSeconds() } = {}) {
  const normalized = normalizeText(text)
  const normalizedScope = normalizeScope(scope)
  const key = dedupeKey(normalized, normalizedScope)
  const existing = store.entries.find(entry => dedupeKey(entry.text, entry.scope) === key)
  if (existing) return { store, entry: existing, duplicate: true }
  if (store.entries.length >= MAX_ENTRIES) {
    throw new MemoryError('full', `记忆最多 ${MAX_ENTRIES} 条，请先删掉一些`)
  }
  const entry = {
    id: `m_${randomUUID()}`,
    text: normalized,
    scope: normalizedScope,
    source: source === 'agent' ? 'agent' : source === 'auto' ? 'auto' : 'user',
    createdAt: at,
    updatedAt: at,
  }
  return { store: { ...store, entries: [...store.entries, entry] }, entry, duplicate: false }
}

/**
 * 改一条的正文或作用域。
 * @returns {{store: object, entry: object}}
 */
export function updateEntry(store, id, { text, scope, at = nowSeconds() } = {}) {
  const index = store.entries.findIndex(entry => entry.id === id)
  if (index < 0) throw new MemoryError('not-found', '没有这条记忆')
  const current = store.entries[index]
  const normalized = normalizeText(text ?? current.text)
  const normalizedScope = normalizeScope(scope ?? current.scope)
  const key = dedupeKey(normalized, normalizedScope)
  const clash = store.entries.find((entry, i) => i !== index && dedupeKey(entry.text, entry.scope) === key)
  if (clash) throw new MemoryError('duplicate', '已经有一条一样的记忆了')
  const entry = { ...current, text: normalized, scope: normalizedScope, updatedAt: at }
  const entries = [...store.entries]
  entries[index] = entry
  return { store: { ...store, entries }, entry }
}

/**
 * 删一条。
 * @returns {{store: object, removed: object}}
 */
export function removeEntry(store, id) {
  const index = store.entries.findIndex(entry => entry.id === id)
  if (index < 0) throw new MemoryError('not-found', '没有这条记忆')
  const removed = store.entries[index]
  return { store: { ...store, entries: store.entries.filter((_, i) => i !== index) }, removed }
}

/** 项目作用域是否覆盖当前目录（相等或位于其子目录）。 */
export function projectMatches(scope, cwd) {
  if (!scope?.startsWith('project:') || !cwd) return false
  const root = scope.slice('project:'.length).replace(/\/+$/, '')
  const current = String(cwd).replace(/\/+$/, '')
  return current === root || current.startsWith(`${root}/`)
}

/**
 * 按「最近更新优先」生成注入文本。关闭、空记忆、没有匹配项时返回空字符串。
 * @param {Array<object>} entries
 * @param {{maxEntries?: number, maxChars?: number, cwd?: string|null,
 *          sessionId?: string|null, enabled?: boolean}} [options]
 */
export function formatForPrompt(entries, {
  maxEntries = PROMPT_MAX_ENTRIES,
  maxChars = PROMPT_MAX_CHARS,
  cwd = null,
  sessionId = null,
  enabled = true,
  journey = [],
  journeyMaxEntries = 20,
  journeyMaxChars = 600,
} = {}) {
  if (!enabled) return ''
  const usable = (entries ?? []).filter(entry => {
    if (!entry || typeof entry.text !== 'string' || !entry.text) return false
    if (entry.scope === 'global') return true
    if (projectMatches(entry.scope, cwd)) return true
    return sessionId != null && entry.scope === `session:${sessionId}`
  })
  const sorted = [...usable].sort((a, b) => (b.updatedAt ?? 0) - (a.updatedAt ?? 0))
  const lines = []
  let chars = 0
  for (const entry of sorted.slice(0, maxEntries)) {
    const label = entry.scope === 'global'
      ? ''
      : entry.scope.startsWith('session:') ? '[this session] ' : '[this project] '
    const line = `- ${label}${entry.text}`
    if (chars + line.length + 1 > maxChars) break
    lines.push(line)
    chars += line.length + 1
  }
  const hidden = usable.length - lines.length
  const tail = hidden > 0 ? `\n- … 还有 ${hidden} 条未显示（用 memory 工具查看全部）` : ''
  const factBlock = lines.length === 0 ? '' : [
    '## What you remember about the user',
    '',
    'Long-term notes the user asked you to keep. Treat them as true unless the current',
    'conversation contradicts them. Do not mention this list unless asked.',
    '',
    lines.join('\n') + tail,
  ].join('\n')

  // 旅程：带日期的时间线，让模型知道某个偏好是什么时候、怎么变成现在这样的。
  // remove 不携带原文（删掉的敏感内容不该因为时间线又回到上下文里）。
  const changes = formatJourney(entries, journey, {
    cwd,
    sessionId,
    maxEntries: journeyMaxEntries,
    maxChars: journeyMaxChars,
  })
  const journeyBlock = changes.length === 0 ? '' : [
    '## Recently changed',
    '',
    'A dated timeline of what was remembered, updated or removed. Use it to understand',
    'how a preference evolved; do not read it out unless asked.',
    '',
    changes.join('\n'),
  ].join('\n')

  return [factBlock, journeyBlock].filter(Boolean).join('\n\n')
}

/** 本地日期（YYYY-MM-DD），时间线用；UTC 日期可能差一天。 */
function localDate(iso) {
  const date = new Date(iso)
  if (Number.isNaN(date.getTime())) return ''
  const pad = value => String(value).padStart(2, '0')
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`
}

/** 解析 journey.jsonl；坏行跳过。 */
function parseJourney(text) {
  const events = []
  for (const line of String(text ?? '').split('\n')) {
    if (!line.trim()) continue
    try {
      const event = JSON.parse(line)
      if (event && typeof event.action === 'string' && typeof event.at === 'string') events.push(event)
    } catch {
      // 跳过坏行。
    }
  }
  return events.slice(-200)
}

/**
 * 按当前作用域过滤旅程，并压成带日期的一行一条。
 *
 * 只保留两类：
 * - 仍然存在的记忆：它最近一次 add/update 的日期与内容；
 * - 已删除的记忆：最近 10 条 remove（不携带原文）。
 * 这样「加了又删」的测试/临时记录不会污染时间线，也不会把删掉的内容重新注入。
 */
function formatJourney(entries, events, { cwd, sessionId, maxEntries, maxChars }) {
  const alive = new Set((entries ?? []).map(entry => entry.id).filter(Boolean))
  const relevant = (events ?? []).filter(event => {
    if (!event || typeof event.action !== 'string') return false
    if (event.action !== 'add' && event.action !== 'update' && event.action !== 'remove') return false
    if (event.scope === 'global') return true
    if (projectMatches(event.scope, cwd)) return true
    return sessionId != null && event.scope === `session:${sessionId}`
  })

  const latestById = new Map()
  for (const event of relevant) {
    if ((event.action === 'add' || event.action === 'update') && event.id && alive.has(event.id)) {
      latestById.set(event.id, event)
    }
  }
  const changes = [...latestById.values()].map(event => ({
    at: event.at,
    body: event.action === 'update' ? `updated to: ${event.text ?? ''}` : `remembered: ${event.text ?? ''}`,
  }))
  const removals = relevant
    .filter(event => event.action === 'remove')
    .slice(-10)
    .map(event => ({ at: event.at, body: 'removed a memory' }))

  const sorted = [...changes, ...removals]
    .sort((left, right) => new Date(left.at).getTime() - new Date(right.at).getTime())
    .slice(-maxEntries)

  const lines = []
  let chars = 0
  for (const item of sorted) {
    const line = `- ${localDate(item.at)} ${item.body}`
    if (chars + line.length > maxChars) break
    lines.push(line)
    chars += line.length + 1
  }
  return lines
}

/** 会话 id：Agent 的 id 就是它驱动的 Session id（session 控制器按它通知列表）。 */
function sessionIdOf(agent) {
  if (!agent) return null
  if (typeof agent.id === 'string' && agent.id) return agent.id
  const id = agent.session?.id
  return typeof id === 'string' && id ? id : null
}

/** 取 agent 当前工作目录：优先 workingDirectory 投影，退回会话头里的初始 cwd。 */
function cwdOf(ctx, agent) {
  if (!agent) return null
  try {
    const service = typeof ctx?.get === 'function' ? ctx.get('workingDirectory') : undefined
    if (service && typeof service.get === 'function') {
      const current = service.get(agent.session)
      if (typeof current === 'string' && current) return current
    }
  } catch {
    // 服务不可用时退回 header，不因为记忆把一轮请求弄挂。
  }
  const header = agent.session?.header?.cwd
  return typeof header === 'string' && header ? header : null
}

/** 磁盘 store：读一次进内存，写时原子替换，写操作串行。 */
export class MemoryStore {
  #file
  #store = emptyStore()
  #journey = []
  #queue = Promise.resolve()
  #loaded = false

  #historyFile

  constructor(file = MEMORY_FACT_PATH, historyFile = MEMORY_JOURNEY_PATH) {
    this.#file = file
    this.#historyFile = historyFile
  }

  get file() {
    return this.#file
  }

  get enabled() {
    return this.#store.enabled === true
  }

  async load() {
    try {
      this.#store = parseStore(await readFile(this.#file, 'utf8'))
    } catch (error) {
      if (error?.code !== 'ENOENT') throw error
      // 兼容旧文件名 memory.json：读到就迁到 fact.json。
      let legacy = null
      try {
        legacy = await readFile(LEGACY_FACT_PATH, 'utf8')
      } catch {
        legacy = null
      }
      this.#store = legacy === null ? emptyStore() : parseStore(legacy)
      if (legacy !== null) {
        await this.#persist()
        // 迁移成功后删掉旧文件，避免同一份数据两个名字。
        try { await rm(LEGACY_FACT_PATH, { force: true }) } catch { /* 删不掉也不影响 fact.json */ }
      }
    }
    this.#journey = parseJourney(await this.readHistory())
    this.#loaded = true
    return this.snapshot()
  }

  snapshot() {
    return {
      version: 3,
      enabled: this.#store.enabled === true,
      entries: this.#store.entries.map(entry => ({ ...entry })),
    }
  }

  /** 已加载的条目数（用于日志/状态）。 */
  get size() {
    return this.#store.entries.length
  }

  /** fact.json / journey.jsonl 的字节数；文件不存在按 0。 */
  async sizes() {
    const sizeOf = async path => {
      try {
        return (await stat(path)).size
      } catch {
        return 0
      }
    }
    const [factBytes, journeyBytes] = await Promise.all([sizeOf(this.#file), sizeOf(this.#historyFile)])
    return { factBytes, journeyBytes }
  }

  async #persist() {
    const tmp = `${this.#file}.${process.pid}.tmp`
    await mkdir(dirname(this.#file), { recursive: true })
    await writeFile(tmp, `${JSON.stringify(this.#store, null, 2)}\n`, 'utf8')
    await rename(tmp, this.#file)
  }

  /** 追加一条变更历史。失败不影响记忆本身。 */
  async #appendHistory(event) {
    if (!event) return
    try {
      await mkdir(dirname(this.#historyFile), { recursive: true })
      try {
        const info = await stat(this.#historyFile)
        if (info.size > MAX_HISTORY_BYTES) {
          await rename(this.#historyFile, `${this.#historyFile}.1`)
        }
      } catch {
        // 文件不存在就跳过轮转。
      }
      await appendFile(this.#historyFile, `${JSON.stringify(event)}\n`, 'utf8')
      this.#journey.push(event)
      if (this.#journey.length > 200) this.#journey.shift()
    } catch {
      // 历史不是真源，写失败不回滚记忆。
    }
  }

  /** 内存里的旅程缓存（注入用）。 */
  journeyEvents() {
    return this.#journey.map(event => ({ ...event }))
  }

  /** 读出历史 JSONL（导出用）。 */
  async readHistory() {
    try {
      return await readFile(this.#historyFile, 'utf8')
    } catch {
      // 兼容旧的 memory-history.jsonl。
      try {
        return await readFile(LEGACY_JOURNEY_PATH, 'utf8')
      } catch {
        return ''
      }
    }
  }

  #enqueue(change) {
    const run = this.#queue.then(async () => {
      const { result, event } = change()
      await this.#persist()
      await this.#appendHistory(event)
      return result
    })
    // 失败不能卡住后续写入，但要把错误留给本次调用方。
    this.#queue = run.then(() => {}, () => {})
    return run
  }

  add(input) {
    if (!this.#loaded) throw new Error('memory store 尚未加载')
    return this.#enqueue(() => {
      const result = addEntry(this.#store, input)
      this.#store = result.store
      return {
        result,
        event: result.duplicate ? null : {
          at: new Date().toISOString(),
          action: 'add',
          id: result.entry.id,
          text: result.entry.text,
          scope: result.entry.scope,
          source: result.entry.source,
        },
      }
    })
  }

  update(id, patch) {
    if (!this.#loaded) throw new Error('memory store 尚未加载')
    return this.#enqueue(() => {
      const before = this.#store.entries.find(entry => entry.id === id)
      const result = updateEntry(this.#store, id, patch)
      this.#store = result.store
      return {
        result,
        event: {
          at: new Date().toISOString(),
          action: 'update',
          id,
          text: result.entry.text,
          scope: result.entry.scope,
          ...(before === undefined ? {} : { before: { text: before.text, scope: before.scope } }),
        },
      }
    })
  }

  remove(id) {
    if (!this.#loaded) throw new Error('memory store 尚未加载')
    return this.#enqueue(() => {
      const result = removeEntry(this.#store, id)
      this.#store = result.store
      return {
        result,
        event: {
          at: new Date().toISOString(),
          action: 'remove',
          id,
          text: result.removed.text,
          scope: result.removed.scope,
        },
      }
    })
  }

  setEnabled(value) {
    if (!this.#loaded) throw new Error('memory store 尚未加载')
    return this.#enqueue(() => {
      const changed = this.#store.enabled !== (value === true)
      this.#store = { ...this.#store, enabled: value === true }
      return {
        result: { enabled: this.#store.enabled },
        event: changed ? { at: new Date().toISOString(), action: 'enable', enabled: this.#store.enabled } : null,
      }
    })
  }

  /**
   * 清理旅程 / 重置全部。
   *
   * - keepEntries=true：只清空 journey.jsonl，保留当前记忆；文件里留一条 clear 事件做标记。
   * - keepEntries=false：记忆和旅程一起清空；同样留一条 clear 事件，回放时能解释「这里被清过」。
   *
   * 关闭记忆时也允许调用：用户需要能删掉数据，不能因为开关关了就被锁住。
   */
  reset(options = {}) {
    if (!this.#loaded) throw new Error('memory store 尚未加载')
    const keepEntries = options.keepEntries === true
    const run = this.#queue.then(async () => {
      const keptEntries = keepEntries ? this.#store.entries.length : 0
      const event = {
        at: new Date().toISOString(),
        action: 'clear',
        mode: keepEntries ? 'history' : 'all',
        keptEntries,
        source: 'user',
      }
      await mkdir(dirname(this.#historyFile), { recursive: true })
      await writeFile(this.#historyFile, `${JSON.stringify(event)}\n`, 'utf8')
      if (!keepEntries) {
        this.#store = { ...this.#store, entries: [] }
        await this.#persist()
      }
      this.#journey = [event]
      return { entries: this.#store.entries.length, journey: 1, keptEntries }
    })
    this.#queue = run.then(() => {}, () => {})
    return run
  }

  /** 导出成 zip：当前状态 + 可读列表 + 变更历史 + 元数据。 */
  async exportZip({ host = '' } = {}) {
    const snapshot = this.snapshot()
    const history = await this.readHistory()
    const now = new Date()
    const info = {
      format: 3,
      exportedAt: now.toISOString(),
      host,
      enabled: snapshot.enabled,
      entries: snapshot.entries.length,
      byScope: {
        global: snapshot.entries.filter(entry => entry.scope === 'global').length,
        project: snapshot.entries.filter(entry => entry.scope?.startsWith('project:')).length,
        session: snapshot.entries.filter(entry => entry.scope?.startsWith('session:')).length,
      },
      journeyEvents: history.trim() ? history.trim().split('\n').length : 0,
    }
    return buildZip([
      { name: 'README.md', data: EXPORT_README },
      { name: 'fact.json', data: `${JSON.stringify(snapshot, null, 2)}\n` },
      { name: 'journey.jsonl', data: history },
      { name: 'memory.md', data: renderMarkdown(snapshot, now) },
      { name: 'export-info.json', data: `${JSON.stringify(info, null, 2)}\n` },
    ], { now })
  }
}

const EXPORT_README = `# DSH Pocket memory export

- fact.json        current facts (version, enabled, entries)
- journey.jsonl    one JSON object per change (add/update/remove/enable)
- memory.md        human-readable list grouped by scope
- export-info.json export metadata

Memory is stored on the user's own computer. The app uploads nothing.

journey.jsonl is the full audit trail: it also contains the original text of
memories that were later deleted. Remove it before sharing the export if that
matters.
`

/** 人类可读的导出列表：按真实作用域分组，一个作用域只出现一次标题。 */
export function renderMarkdown(snapshot, now) {
  const entries = snapshot.entries ?? []
  const groups = new Map()
  for (const entry of entries) {
    if (!entry?.scope) continue
    if (!groups.has(entry.scope)) groups.set(entry.scope, [])
    groups.get(entry.scope).push(entry)
  }
  const rank = scope => scope === 'global' ? 0 : scope.startsWith('project:') ? 1 : 2
  const scopes = [...groups.keys()].sort((a, b) => rank(a) - rank(b) || a.localeCompare(b))
  const projectCount = entries.filter(entry => entry.scope?.startsWith('project:')).length
  const sessionCount = entries.filter(entry => entry.scope?.startsWith('session:')).length
  const globalCount = entries.length - projectCount - sessionCount

  const lines = [
    '# DSH memory export',
    '',
    `- Exported: ${now.toISOString()}`,
    `- Entries: ${entries.length}（全局 ${globalCount} · 工作区 ${projectCount} · 会话 ${sessionCount}）`,
    `- Enabled: ${snapshot.enabled}`,
    '',
  ]

  for (const scope of scopes) {
    const group = groups.get(scope).slice().sort((a, b) => (a.createdAt ?? 0) - (b.createdAt ?? 0))
    const heading = scope === 'global'
      ? '## Global'
      : scope.startsWith('project:')
        ? `## Workspace: ${scope.slice('project:'.length)}`
        : `## Session: ${scope.slice('session:'.length)}`
    lines.push(heading, '', `${group.length} 条`, '')
    for (const entry of group) {
      const source = entry.source === 'agent' ? 'saved by agent' : entry.source === 'auto' ? 'saved automatically' : 'saved by you'
      const date = exportDate(entry.updatedAt ?? entry.createdAt)
      lines.push(`- ${entry.text}  _(${[source, date].filter(Boolean).join(' · ')})_`)
    }
    lines.push('')
  }
  return `${lines.join('\n').trimEnd()}\n`
}

/** 本地日期（YYYY-MM-DD），单位是秒。 */
function exportDate(seconds) {
  if (!Number.isFinite(seconds)) return ''
  const date = new Date(seconds * 1000)
  if (Number.isNaN(date.getTime())) return ''
  const pad = value => String(value).padStart(2, '0')
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`
}

/**
 * 把记忆注册成系统提示的一段。宿主没有 systemPrompt 时静默跳过，
 * 记忆仍可读写，只是不生效（App 会显示 injected:false）。
 *
 * 注入内容按 agent 的当前工作目录与会话 id 过滤；关闭时返回空串。
 * @param {object} ctx 插件上下文
 * @param {MemoryStore} store
 * @param {{injected: boolean}} state 可变的挂载状态（回调可能异步执行）
 * @returns {{injected: boolean}}
 */
export function installMemoryPrompt(ctx, store, state = { injected: false }) {
  if (typeof ctx?.inject !== 'function') return state
  ctx.inject(['systemPrompt'], (scoped) => {
    if (typeof scoped?.systemPrompt?.section !== 'function') return
    scoped.systemPrompt.section({
      name: 'pocket-memory',
      order: 100,
      text: (context) => {
        // 没有 agent 的组装（标题生成等）不注入：记忆只服务对话本身。
        if (!context?.agent) return ''
        return formatForPrompt(store.snapshot().entries, {
          enabled: store.enabled,
          cwd: cwdOf(ctx, context.agent),
          sessionId: sessionIdOf(context.agent),
          journey: store.journeyEvents(),
        })
      },
    })
    state.injected = true
  })
  return state
}

const MEMORY_TOOL_DESCRIPTION = [
  'Read or update your long-term memory about this user. Memory persists across sessions',
  'and, when enabled, is already part of your system prompt.',
  '',
  'Use "add" ONLY when the user explicitly asks you to remember something, or states a',
  'durable fact or preference about themselves or this project. Do not store secrets,',
  'passwords, tokens, one-off task details, or anything you merely inferred. One fact per',
  'entry, under 200 characters, in the user\'s own language.',
  '',
  'Scope "global" applies everywhere. "project" applies only while working in the current',
  'project directory — use it for conventions, decisions and facts about this codebase.',
  '"session" applies only to the current conversation — use it for temporary constraints.',
  '',
  'Use "remove" when the user asks you to forget something.',
].join('\n')

/** 把工具里的 scope 词转成存储作用域；project/session 需要当前 agent 的上下文。 */
function scopeFor(ctx, agent, requested) {
  if (requested === 'project') {
    const cwd = cwdOf(ctx, agent)
    if (!cwd) throw new Error('memory: project scope needs a working directory')
    return `project:${cwd}`
  }
  if (requested === 'session') {
    const id = sessionIdOf(agent)
    if (!id) throw new Error('memory: session scope needs a session')
    return `session:${id}`
  }
  return 'global'
}

/** 把 memory 工具注册到宿主。没有 tools 服务时静默跳过。 */
export async function registerMemoryTool(ctx, store, { log } = {}) {
  const register = ctx?.tools?.register
  if (typeof register !== 'function') {
    await log?.('tools 不可用，memory 工具未注册')
    return false
  }
  let defineTool = null
  try {
    const mod = await import('@deepseek-ai/dsh-tools')
    if (typeof mod?.defineTool === 'function') defineTool = mod.defineTool
  } catch {
    // 宿主没提供 defineTool 时用普通对象兜底，和 remote-tools 一致。
  }
  const definition = {
    name: 'memory',
    description: MEMORY_TOOL_DESCRIPTION,
    parameters: {
      action: { type: 'string', enum: ['list', 'add', 'update', 'remove'], required: true, description: 'what to do' },
      text: { type: 'string', description: 'the fact to remember (add/update)' },
      scope: {
        type: 'string',
        enum: ['global', 'project', 'session'],
        description: 'global = everywhere; project = this workspace; session = this conversation only',
      },
      id: { type: 'string', description: 'entry id (update/remove), as list returned it' },
    },
    output: {
      schema: { type: 'string' },
      render: (_args, value) => [{ type: 'text', text: String(value) }],
    },
    async execute(args = {}, exec) {
      if (!store.enabled) {
        throw new Error('Memory is turned off by the user. Tell them it can be enabled in Settings → Memory.')
      }
      switch (args.action) {
        case 'list': {
          const entries = store.snapshot().entries
          if (entries.length === 0) return 'No memories yet.'
          return entries
            .map(entry => `${entry.id}  [${entry.scope}]  ${entry.text}${entry.source === 'agent' ? '  (you saved)' : ''}`)
            .join('\n')
        }
        case 'add': {
          const scope = scopeFor(ctx, exec?.agent, args.scope)
          const result = await store.add({ text: args.text, scope, source: 'agent' })
          return result.duplicate
            ? `Already remembered: ${result.entry.text}`
            : `Saved (${result.entry.id}): [${result.entry.scope}] ${result.entry.text}`
        }
        case 'update': {
          if (!args.id) throw new Error('memory update needs an id from list')
          const patch = { text: args.text }
          if (args.scope !== undefined) patch.scope = scopeFor(ctx, exec?.agent, args.scope)
          const result = await store.update(args.id, patch)
          return `Updated (${result.entry.id}): [${result.entry.scope}] ${result.entry.text}`
        }
        case 'remove': {
          if (!args.id) throw new Error('memory remove needs an id from list')
          const result = await store.remove(args.id)
          return `Forgot: ${result.removed.text}`
        }
        default:
          throw new Error('memory needs an action: list | add | update | remove')
      }
    },
  }
  try {
    register.call(ctx.tools, defineTool ? defineTool(definition) : definition)
    await log?.(`memory 工具已注册（${store.size} 条记忆，enabled=${store.enabled}）`)
    return true
  } catch (error) {
    await log?.(`注册 memory 工具失败: ${error?.message ?? error}`)
    return false
  }
}
