// 记忆：存用户与 agent 之间跨会话的事实，并把它注入系统提示。
//
// 为什么放在连接器里而不是 App 里：记忆必须跟着那台电脑上的 agent 走，
// 换一台手机、重装 App 都还在；而且 agent 要能自己读写（memory 工具）。
//
// 设计取舍见 spec/2026-12-02-1530-memory-tab.md：
// - 小列表、常驻上下文，不做向量检索；
// - 每条一件事，来源分 user / agent，用户在 App 里可删可改；
// - 注入有上限（条数与字数），超出的按最近更新截断。

import { mkdir, readFile, rename, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { homedir } from 'node:os'
import { randomUUID } from 'node:crypto'

/** 记忆文件：与连接器其它状态放在同一目录。 */
export const MEMORY_PATH = join(homedir(), '.dsh', 'dsh-pocket-ios', 'memory.json')

/** 分类固定四种，顺序即 App 里的分组顺序。 */
export const CATEGORIES = ['about', 'preference', 'project', 'other']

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
  return { version: 1, entries: [] }
}

function normalizeCategory(value) {
  return CATEGORIES.includes(value) ? value : 'other'
}

/** 去重键：大小写与首尾空白不敏感。 */
export function dedupeKey(text) {
  return String(text ?? '').trim().toLowerCase()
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
    const key = dedupeKey(text)
    if (seen.has(key)) continue
    seen.add(key)
    const createdAt = Number.isFinite(item.createdAt) ? item.createdAt : nowSeconds()
    entries.push({
      id: typeof item.id === 'string' && item.id ? item.id : `m_${randomUUID()}`,
      text,
      category: normalizeCategory(item.category),
      source: item.source === 'agent' ? 'agent' : 'user',
      createdAt,
      updatedAt: Number.isFinite(item.updatedAt) ? item.updatedAt : createdAt,
    })
    if (entries.length >= MAX_ENTRIES) break
  }
  return { version: 1, entries }
}

/**
 * 新增一条。同文本已存在时返回已有条目，不重复写。
 * @returns {{store: object, entry: object, duplicate: boolean}}
 */
export function addEntry(store, { text, category, source = 'user', at = nowSeconds() } = {}) {
  const normalized = normalizeText(text)
  const key = dedupeKey(normalized)
  const existing = store.entries.find(entry => dedupeKey(entry.text) === key)
  if (existing) return { store, entry: existing, duplicate: true }
  if (store.entries.length >= MAX_ENTRIES) {
    throw new MemoryError('full', `记忆最多 ${MAX_ENTRIES} 条，请先删掉一些`)
  }
  const entry = {
    id: `m_${randomUUID()}`,
    text: normalized,
    category: normalizeCategory(category),
    source: source === 'agent' ? 'agent' : 'user',
    createdAt: at,
    updatedAt: at,
  }
  return { store: { ...store, entries: [...store.entries, entry] }, entry, duplicate: false }
}

/**
 * 改一条的正文或分类。
 * @returns {{store: object, entry: object}}
 */
export function updateEntry(store, id, { text, category, at = nowSeconds() } = {}) {
  const index = store.entries.findIndex(entry => entry.id === id)
  if (index < 0) throw new MemoryError('not-found', '没有这条记忆')
  const normalized = normalizeText(text ?? store.entries[index].text)
  const key = dedupeKey(normalized)
  const clash = store.entries.find((entry, i) => i !== index && dedupeKey(entry.text) === key)
  if (clash) throw new MemoryError('duplicate', '已经有一条一样的记忆了')
  const entry = {
    ...store.entries[index],
    text: normalized,
    category: normalizeCategory(category ?? store.entries[index].category),
    updatedAt: at,
  }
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

/**
 * 按「最近更新优先」生成注入文本。空记忆返回空字符串（不产生空标题）。
 * @param {Array<object>} entries
 * @param {{maxEntries?: number, maxChars?: number}} [options]
 */
export function formatForPrompt(entries, { maxEntries = PROMPT_MAX_ENTRIES, maxChars = PROMPT_MAX_CHARS } = {}) {
  const usable = (entries ?? []).filter(entry => entry && typeof entry.text === 'string' && entry.text)
  if (usable.length === 0) return ''
  const sorted = [...usable].sort((a, b) => (b.updatedAt ?? 0) - (a.updatedAt ?? 0))
  const lines = []
  let chars = 0
  for (const entry of sorted.slice(0, maxEntries)) {
    const line = `- [${normalizeCategory(entry.category)}] ${entry.text}`
    if (chars + line.length + 1 > maxChars) break
    lines.push(line)
    chars += line.length + 1
  }
  if (lines.length === 0) return ''
  const hidden = usable.length - lines.length
  const tail = hidden > 0 ? `\n- … 还有 ${hidden} 条未显示（用 memory 工具查看全部）` : ''
  return [
    '## What you remember about the user',
    '',
    'Long-term notes the user asked you to keep. Treat them as true unless the current',
    'conversation contradicts them. Do not mention this list unless asked.',
    '',
    lines.join('\n') + tail,
  ].join('\n')
}

/** 磁盘 store：读一次进内存，写时原子替换，写操作串行。 */
export class MemoryStore {
  #file
  #store = emptyStore()
  #queue = Promise.resolve()
  #loaded = false

  constructor(file = MEMORY_PATH) {
    this.#file = file
  }

  get file() {
    return this.#file
  }

  async load() {
    try {
      this.#store = parseStore(await readFile(this.#file, 'utf8'))
    } catch (error) {
      if (error?.code !== 'ENOENT') throw error
      this.#store = emptyStore()
    }
    this.#loaded = true
    return this.snapshot()
  }

  snapshot() {
    return { version: 1, entries: this.#store.entries.map(entry => ({ ...entry })) }
  }

  /** 已加载的条目数（用于日志/状态）。 */
  get size() {
    return this.#store.entries.length
  }

  async #persist() {
    const tmp = `${this.#file}.${process.pid}.tmp`
    await mkdir(dirname(this.#file), { recursive: true })
    await writeFile(tmp, `${JSON.stringify(this.#store, null, 2)}\n`, 'utf8')
    await rename(tmp, this.#file)
  }

  #enqueue(change) {
    const run = this.#queue.then(async () => {
      const result = change()
      await this.#persist()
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
      return result
    })
  }

  update(id, patch) {
    if (!this.#loaded) throw new Error('memory store 尚未加载')
    return this.#enqueue(() => {
      const result = updateEntry(this.#store, id, patch)
      this.#store = result.store
      return result
    })
  }

  remove(id) {
    if (!this.#loaded) throw new Error('memory store 尚未加载')
    return this.#enqueue(() => {
      const result = removeEntry(this.#store, id)
      this.#store = result.store
      return result
    })
  }
}

/**
 * 把记忆注册成系统提示的一段。宿主没有 systemPrompt 时静默跳过，
 * 记忆仍可读写，只是不生效（App 会显示 injected:false）。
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
      text: () => formatForPrompt(store.snapshot().entries),
    })
    state.injected = true
  })
  return state
}

const MEMORY_TOOL_DESCRIPTION = [
  'Read or update your long-term memory about this user. Memory persists across sessions',
  'and is already part of your system prompt.',
  '',
  'Use "add" ONLY when the user explicitly asks you to remember something, or states a',
  'durable fact or preference about themselves. Do not store secrets, passwords, tokens,',
  'one-off task details, or anything you merely inferred. One fact per entry, under 200',
  'characters, in the user\'s own language.',
  '',
  'Use "remove" when the user asks you to forget something.',
].join('\n')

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
      category: { type: 'string', enum: CATEGORIES, description: 'about | preference | project | other' },
      id: { type: 'string', description: 'entry id (update/remove), as list returned it' },
    },
    output: {
      schema: { type: 'string' },
      render: (_args, value) => [{ type: 'text', text: String(value) }],
    },
    async execute(args = {}) {
      switch (args.action) {
        case 'list': {
          const entries = store.snapshot().entries
          if (entries.length === 0) return 'No memories yet.'
          return entries
            .map(entry => `${entry.id}  [${entry.category}]  ${entry.text}${entry.source === 'agent' ? '  (you saved)' : ''}`)
            .join('\n')
        }
        case 'add': {
          const result = await store.add({ text: args.text, category: args.category, source: 'agent' })
          return result.duplicate
            ? `Already remembered: ${result.entry.text}`
            : `Saved (${result.entry.id}): [${result.entry.category}] ${result.entry.text}`
        }
        case 'update': {
          if (!args.id) throw new Error('memory update needs an id from list')
          const result = await store.update(args.id, { text: args.text, category: args.category })
          return `Updated (${result.entry.id}): [${result.entry.category}] ${result.entry.text}`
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
    await log?.(`memory 工具已注册（${store.size} 条记忆）`)
    return true
  } catch (error) {
    await log?.(`注册 memory 工具失败: ${error?.message ?? error}`)
    return false
  }
}
