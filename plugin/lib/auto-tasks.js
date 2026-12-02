// 自动记忆任务：数据与校验。调度在 auto-memory.js，存储独立便于单测。

import { mkdir, readFile, rename, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { homedir } from 'node:os'
import { randomUUID } from 'node:crypto'

export const AUTO_TASKS_PATH = join(homedir(), '.dsh', 'dsh-pocket-ios', 'auto-tasks.json')

const SCOPES = new Set(['global', 'project', 'session'])

function emptyStore() {
  return { version: 1, tasks: [] }
}

function asInt(value, fallback) {
  const number = typeof value === 'number' ? value : Number(value)
  return Number.isInteger(number) ? number : fallback
}

/** 触发器：turns（每 N 轮）或 daily（每天 HH:mm）。 */
export function normalizeTrigger(input) {
  const kind = input?.kind === 'daily' ? 'daily' : 'turns'
  if (kind === 'daily') {
    return {
      kind,
      hour: Math.min(23, Math.max(0, asInt(input?.hour, 22))),
      minute: Math.min(59, Math.max(0, asInt(input?.minute, 0))),
    }
  }
  return { kind, every: Math.min(100, Math.max(1, asInt(input?.every, 10))) }
}

function normalizeTask(input, base = {}) {
  const scope = SCOPES.has(input?.scope) ? input.scope : base.scope ?? 'project'
  const sessionId = typeof input?.sessionId === 'string' && input.sessionId
    ? input.sessionId
    : base.sessionId
  if (!sessionId) throw new Error('sessionId required')
  const path = typeof input?.path === 'string' && input.path.startsWith('/')
    ? input.path
    : base.path ?? null
  if (scope === 'project' && (!path || !path.startsWith('/'))) {
    throw new Error('project scope needs an absolute path')
  }
  return {
    ...base,
    id: base.id ?? `t_${randomUUID()}`,
    sessionId,
    title: typeof input?.title === 'string' && input.title.trim()
      ? input.title.trim().slice(0, 120)
      : base.title ?? sessionId,
    trigger: normalizeTrigger(input?.trigger ?? base.trigger),
    scope,
    path: scope === 'project' ? path : null,
    enabled: input?.enabled === undefined ? (base.enabled ?? true) : input.enabled === true,
    createdAt: base.createdAt ?? Math.floor(Date.now() / 1000),
    lastRunAt: base.lastRunAt ?? null,
    lastTurn: Number.isInteger(input?.lastTurn) ? input.lastTurn : base.lastTurn ?? 0,
    runs: base.runs ?? 0,
    saved: base.saved ?? 0,
    lastError: base.lastError ?? null,
  }
}

export class AutoTaskStore {
  #file
  #store = emptyStore()
  #loaded = false
  #queue = Promise.resolve()

  constructor(file = AUTO_TASKS_PATH) {
    this.#file = file
  }

  async load() {
    try {
      const raw = JSON.parse(await readFile(this.#file, 'utf8'))
      const tasks = Array.isArray(raw?.tasks) ? raw.tasks : []
      this.#store = { version: 1, tasks: tasks.map(task => normalizeTask(task, task)) }
    } catch {
      this.#store = emptyStore()
    }
    this.#loaded = true
    return this.list()
  }

  list() {
    return this.#store.tasks.map(task => ({ ...task, trigger: { ...task.trigger } }))
  }

  get(id) {
    const task = this.#store.tasks.find(item => item.id === id)
    return task ? { ...task, trigger: { ...task.trigger } } : null
  }

  async create(input) {
    if (!this.#loaded) await this.load()
    const task = normalizeTask(input)
    this.#store.tasks.push(task)
    await this.#persist()
    return { ...task, trigger: { ...task.trigger } }
  }

  async update(id, patch) {
    if (!this.#loaded) await this.load()
    const index = this.#store.tasks.findIndex(task => task.id === id)
    if (index === -1) return null
    const current = this.#store.tasks[index]
    const next = normalizeTask({ ...current, ...patch, id: current.id, createdAt: current.createdAt }, current)
    this.#store.tasks[index] = next
    await this.#persist()
    return { ...next, trigger: { ...next.trigger } }
  }

  async remove(id) {
    if (!this.#loaded) await this.load()
    const before = this.#store.tasks.length
    this.#store.tasks = this.#store.tasks.filter(task => task.id !== id)
    if (this.#store.tasks.length === before) return false
    await this.#persist()
    return true
  }

  /** 记录一次运行结果；失败时 lastError 非空，lastTurn 只在成功时推进。 */
  async record(id, { saved = 0, lastTurn, lastRunAt = Date.now(), error = null } = {}) {
    if (!this.#loaded) await this.load()
    const index = this.#store.tasks.findIndex(task => task.id === id)
    if (index === -1) return null
    const task = this.#store.tasks[index]
    const next = {
      ...task,
      runs: task.runs + 1,
      saved: task.saved + Math.max(0, saved),
      lastRunAt,
      lastError: error,
      lastTurn: error === null && Number.isInteger(lastTurn) ? lastTurn : task.lastTurn,
    }
    this.#store.tasks[index] = next
    await this.#persist()
    return { ...next, trigger: { ...next.trigger } }
  }

  async #persist() {
    const tmp = `${this.#file}.${process.pid}.tmp`
    await mkdir(dirname(this.#file), { recursive: true })
    await writeFile(tmp, `${JSON.stringify(this.#store, null, 2)}\n`, 'utf8')
    await rename(tmp, this.#file)
  }
}
