import { test } from 'node:test'
import assert from 'node:assert/strict'

import { AutoMemoryScheduler, isDue } from '../lib/auto-memory.js'

function turns(count) {
  return Array.from({ length: count }, (_, index) => ({
    user: `u${index}`, assistant: `a${index}`,
  }))
}

function make({ enabled = true, task, turnCount = 20 } = {}) {
  const records = []
  const adds = []
  const taskStore = {
    list: () => [task],
    record: async (id, value) => { records.push({ id, ...value }) },
  }
  const memoryStore = {
    enabled,
    snapshot: () => ({ entries: [] }),
    add: async input => { adds.push(input); return { duplicate: false } },
  }
  const scheduler = new AutoMemoryScheduler({
    memoryStore,
    taskStore,
    readTurns: () => ({ cwd: '/p', turns: turns(turnCount) }),
    generate: async () => ['一条记忆'],
    now: () => Date.UTC(2026, 11, 2, 15, 0, 0),
    log: async () => {},
  })
  return { scheduler, records, adds }
}

const baseTask = {
  id: 't1', sessionId: 's1', scope: 'project', path: '/p', lastTurn: 0, lastRunAt: null,
  trigger: { kind: 'turns', every: 10 }, enabled: true,
}

test('isDue handles turns and daily triggers', () => {
  const task = { ...baseTask }
  assert.equal(isDue(task, { now: Date.UTC(2026, 11, 2, 15), turnCount: 9 }), false)
  assert.equal(isDue(task, { now: Date.UTC(2026, 11, 2, 15), turnCount: 10 }), true)
  const daily = { ...baseTask, trigger: { kind: 'daily', hour: 22, minute: 0 } }
  assert.equal(isDue(daily, { now: Date.UTC(2026, 11, 2, 13), turnCount: 10 }), false)
  assert.equal(isDue(daily, { now: Date.UTC(2026, 11, 2, 15), turnCount: 10 }), true)
  assert.equal(isDue({ ...daily, lastRunAt: Date.UTC(2026, 11, 2, 15) }, { now: Date.UTC(2026, 11, 2, 16), turnCount: 10 }), false)
})

test('a due turns task generates, saves and advances lastTurn once', async () => {
  const { scheduler, records, adds } = make({ task: { ...baseTask }, turnCount: 20 })
  await scheduler.tick()
  assert.equal(adds.length, 1)
  assert.deepEqual(records[0], { id: 't1', saved: 1, lastTurn: 10, lastRunAt: Date.UTC(2026, 11, 2, 15) })
})

test('no work when memory is disabled', async () => {
  const { scheduler, adds } = make({ enabled: false, task: { ...baseTask }, turnCount: 20 })
  await scheduler.tick()
  assert.equal(adds.length, 0)
})
