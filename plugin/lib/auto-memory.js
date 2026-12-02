// 自动记忆调度：每 60 秒看一次任务，按「新增轮次」或「每天到点」触发一次整理。
//
// 生成本身复用 memory-generate.js；保存直接写 memory store（source=auto），
// 不经 App，也不经过候选勾选。

import { generateMemoryCandidates, relevantExisting } from './memory-generate.js'
import { readSessionTurns } from './session-turns.js'

function scheduledToday(task, now) {
  const date = new Date(now)
  date.setHours(task.trigger.hour ?? 22, task.trigger.minute ?? 0, 0, 0)
  return date.getTime()
}

/** 任务是否到期；turns 看新增轮次，daily 看今天是否已过点且尚未跑过。 */
export function isDue(task, { now = Date.now(), turnCount = 0 } = {}) {
  const fresh = turnCount - (task.lastTurn ?? 0)
  if (fresh <= 0) return false
  if (task.trigger?.kind === 'daily') {
    const dueAt = scheduledToday(task, now)
    if (now < dueAt) return false
    return !task.lastRunAt || task.lastRunAt < dueAt
  }
  return fresh >= (task.trigger?.every ?? 10)
}

export class AutoMemoryScheduler {
  #ctx
  #memoryStore
  #taskStore
  #log
  #intervalMs
  #now
  #readTurns
  #generate
  #timer = null
  #running = new Set()
  #ticking = false

  constructor({ ctx, memoryStore, taskStore, log, intervalMs = 60_000,
                now = () => Date.now(), readTurns = readSessionTurns,
                generate = generateMemoryCandidates } = {}) {
    this.#ctx = ctx
    this.#memoryStore = memoryStore
    this.#taskStore = taskStore
    this.#log = log
    this.#intervalMs = intervalMs
    this.#now = now
    this.#readTurns = readTurns
    this.#generate = generate
  }

  start() {
    if (this.#timer) return
    this.#timer = setInterval(() => { void this.tick() }, this.#intervalMs)
    this.#timer.unref?.()
  }

  stop() {
    if (this.#timer) clearInterval(this.#timer)
    this.#timer = null
  }

  async tick() {
    if (this.#ticking) return
    if (!this.#memoryStore?.enabled) return
    this.#ticking = true
    try {
      const tasks = this.#taskStore.list().filter(task => task.enabled)
      for (const task of tasks) {
        if (this.#running.has(task.id)) continue
        const session = this.#readTurns(task.sessionId)
        if (!session || session.turns.length === 0) continue
        if (!isDue(task, { now: this.#now(), turnCount: session.turns.length })) continue
        this.#running.add(task.id)
        try {
          await this.#run(task, session)
        } finally {
          this.#running.delete(task.id)
        }
      }
    } finally {
      this.#ticking = false
    }
  }

  async #run(task, session) {
    const total = session.turns.length
    const fresh = session.turns.slice(task.lastTurn ?? 0)
    if (fresh.length === 0) return
    const batch = task.trigger?.kind === 'daily'
      ? fresh
      : fresh.slice(0, task.trigger?.every ?? 10)
    const path = task.path ?? session.cwd ?? null
    if (task.scope === 'project' && !path) {
      await this.#taskStore.record(task.id, { error: '项目作用域缺少路径', lastRunAt: this.#now() })
      return
    }
    const scope = task.scope === 'global' ? 'global' : task.scope === 'session' ? 'session' : 'project'
    const storedScope = task.scope === 'global'
      ? 'global'
      : task.scope === 'session' ? `session:${task.sessionId}` : `project:${path}`
    const existing = relevantExisting(this.#memoryStore.snapshot().entries, {
      scope: task.scope,
      path,
      sessionId: task.sessionId,
    })
    const messages = batch.flatMap(turn => ([
      { role: 'user', text: turn.user },
      { role: 'assistant', text: turn.assistant },
    ]))

    let saved = 0
    try {
      const candidates = await this.#generate(this.#ctx, {
        sessionId: task.sessionId,
        messages,
        scope,
        existing,
        log: this.#log,
      })
      for (const text of candidates) {
        const result = await this.#memoryStore.add({ text, scope: storedScope, source: 'auto' })
        if (!result.duplicate) saved++
      }
      await this.#taskStore.record(task.id, {
        saved,
        lastTurn: (task.lastTurn ?? 0) + batch.length,
        lastRunAt: this.#now(),
      })
      await this.#log?.(`memory auto: task=${task.id} turns=${batch.length} candidates=${candidates.length} saved=${saved} (${total})`)
    } catch (error) {
      await this.#taskStore.record(task.id, {
        error: error?.message ?? String(error),
        lastRunAt: this.#now(),
      })
      await this.#log?.(`memory auto failed: task=${task.id} error=${error?.message ?? error}`)
    }
  }
}
