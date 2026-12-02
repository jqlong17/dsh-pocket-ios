import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

import { AutoTaskStore, normalizeTrigger } from '../lib/auto-tasks.js'

function tempFile() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-auto-tasks-'))
  return path.join(dir, 'auto-tasks.json')
}

test('normalizeTrigger defaults and clamps', () => {
  assert.deepEqual(normalizeTrigger({ kind: 'turns', every: 0 }), { kind: 'turns', every: 1 })
  assert.deepEqual(normalizeTrigger({ kind: 'daily', hour: 25, minute: -1 }), { kind: 'daily', hour: 23, minute: 0 })
})

test('auto task store creates, updates, records and persists', async () => {
  const file = tempFile()
  const store = new AutoTaskStore(file)
  await store.load()
  const task = await store.create({
    sessionId: 's1', title: '项目会话', trigger: { kind: 'turns', every: 10 },
    scope: 'project', path: '/p',
  })
  assert.equal(task.trigger.every, 10)
  assert.equal(task.runs, 0)

  await store.update(task.id, { enabled: false })
  assert.equal(store.get(task.id).enabled, false)

  await store.record(task.id, { saved: 3, lastTurn: 12 })
  const ran = store.get(task.id)
  assert.equal(ran.runs, 1)
  assert.equal(ran.saved, 3)
  assert.equal(ran.lastTurn, 12)

  const reloaded = new AutoTaskStore(file)
  await reloaded.load()
  assert.equal(reloaded.list().length, 1)
  assert.equal(reloaded.list()[0].saved, 3)

  assert.equal(await reloaded.remove(task.id), true)
  assert.equal(reloaded.list().length, 0)
})

test('auto task store rejects project scope without an absolute path', async () => {
  const store = new AutoTaskStore(tempFile())
  await store.load()
  await assert.rejects(store.create({ sessionId: 's1', scope: 'project' }), /absolute path/)
})
