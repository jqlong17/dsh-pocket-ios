import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

import {
  MemoryStore,
  MemoryError,
  MAX_ENTRIES,
  MAX_TEXT,
  addEntry,
  formatForPrompt,
  parseStore,
  removeEntry,
  renderMarkdown,
  updateEntry,
} from '../lib/memory.js'

function tempFile() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-memory-'))
  return path.join(dir, 'memory.json')
}

function storeWith(...texts) {
  let store = { version: 1, entries: [] }
  for (const text of texts) {
    store = addEntry(store, { text, at: 1000 }).store
  }
  return store
}

test('add normalizes whitespace and records source', () => {
  const { entry, duplicate } = addEntry({ version: 1, entries: [] }, {
    text: '  先给结论，\n再给理由  ',
    source: 'agent',
    at: 1234,
  })
  assert.equal(duplicate, false)
  assert.equal(entry.text, '先给结论， 再给理由')
  assert.equal(entry.scope, 'global')
  assert.equal(entry.source, 'agent')
  assert.equal(entry.createdAt, 1234)
  assert.ok(entry.id.startsWith('m_'))
})

test('same text is not added twice', () => {
  const first = addEntry({ version: 1, entries: [] }, { text: '先给结论' })
  const second = addEntry(first.store, { text: ' 先给结论 ' })
  assert.equal(second.duplicate, true)
  assert.equal(second.store.entries.length, 1)
  assert.equal(second.entry.id, first.entry.id)
})

test('blank and over-long text are rejected', () => {
  assert.throws(() => addEntry({ version: 1, entries: [] }, { text: '   ' }), /不能为空/)
  assert.throws(
    () => addEntry({ version: 1, entries: [] }, { text: 'x'.repeat(MAX_TEXT + 1) }),
    (error) => error instanceof MemoryError && error.code === 'too-long',
  )
})

test('the store refuses the entry past the cap', () => {
  let store = { version: 1, entries: [] }
  for (let i = 0; i < MAX_ENTRIES; i += 1) {
    store = addEntry(store, { text: `事实 ${i}` }).store
  }
  assert.throws(
    () => addEntry(store, { text: '多出来的一条' }),
    (error) => error instanceof MemoryError && error.code === 'full',
  )
})

test('update changes text and scope but keeps the id', () => {
  const store = storeWith('先给结论')
  const id = store.entries[0].id
  const result = updateEntry(store, id, { text: '先给结论，再给理由', scope: 'project:/Users/me/proj' })
  assert.equal(result.entry.id, id)
  assert.equal(result.entry.text, '先给结论，再给理由')
  assert.equal(result.entry.scope, 'project:/Users/me/proj')
  assert.ok(result.entry.updatedAt >= result.entry.createdAt)
})

test('update refuses a text that duplicates another entry', () => {
  const store = storeWith('A', 'B')
  assert.throws(
    () => updateEntry(store, store.entries[0].id, { text: 'B' }),
    (error) => error instanceof MemoryError && error.code === 'duplicate',
  )
})

test('remove drops exactly one entry', () => {
  const store = storeWith('A', 'B')
  const result = removeEntry(store, store.entries[0].id)
  assert.equal(result.store.entries.length, 1)
  assert.equal(result.store.entries[0].text, 'B')
  assert.throws(() => removeEntry(store, 'nope'), /没有这条记忆/)
})

test('parseStore survives dirty data and drops duplicates', () => {
  const parsed = parseStore(JSON.stringify({
    entries: [
      { text: 'A' },
      { text: ' A ' },
      null,
      { text: '' },
      { text: 'B', source: 'agent', createdAt: 9, updatedAt: 10 },
    ],
  }))
  assert.equal(parsed.entries.length, 2)
  assert.equal(parsed.entries[0].scope, 'global')
  assert.equal(parsed.entries[1].source, 'agent')
  assert.equal(parsed.entries[1].createdAt, 9)
})

test('parseStore returns an empty store for broken JSON', () => {
  assert.deepEqual(parseStore('{not json'), { version: 3, enabled: false, entries: [] })
})

test('prompt text is empty when there is nothing to remember', () => {
  assert.equal(formatForPrompt([]), '')
})

test('prompt text lists global and project entries', () => {
  const text = formatForPrompt([
    { text: '先给结论', scope: 'global', updatedAt: 2 },
    { text: '用 pnpm', scope: 'project:/Users/me/proj', updatedAt: 1 },
  ], { cwd: '/Users/me/proj' })
  assert.match(text, /What you remember about the user/)
  assert.match(text, /- 先给结论/)
  assert.match(text, /- \[this project\] 用 pnpm/)
})

test('prompt text truncates by count and says how many are hidden', () => {
  const entries = Array.from({ length: 5 }, (_, i) => ({
    text: `事实 ${i}`,
    scope: 'global',
    updatedAt: i,
  }))
  const text = formatForPrompt(entries, { maxEntries: 2 })
  assert.match(text, /事实 4/)
  assert.match(text, /事实 3/)
  assert.equal(text.includes('事实 2'), false)
  assert.match(text, /还有 3 条未显示/)
})

test('prompt text truncates by characters', () => {
  const entries = [
    { text: 'x'.repeat(80), scope: 'global', updatedAt: 2 },
    { text: 'y'.repeat(80), scope: 'global', updatedAt: 1 },
  ]
  const text = formatForPrompt(entries, { maxChars: 100 })
  assert.equal(text.includes('xxxx'), true)
  assert.equal(text.includes('yyyy'), false)
  assert.match(text, /还有 1 条未显示/)
})

test('store persists across instances and reloads', async () => {
  const file = tempFile()
  const store = new MemoryStore(file)
  await store.load()
  await store.add({ text: '先给结论', category: 'preference' })
  await store.add({ text: '我在做 DSH Pocket', category: 'project' })

  const reloaded = new MemoryStore(file)
  await reloaded.load()
  const snapshot = reloaded.snapshot()
  assert.equal(snapshot.entries.length, 2)
  assert.equal(snapshot.entries.some(entry => entry.text === '先给结论'), true)
})

test('store writes are serialized', async () => {
  const file = tempFile()
  const store = new MemoryStore(file)
  await store.load()
  await Promise.all([
    store.add({ text: 'A' }),
    store.add({ text: 'B' }),
    store.add({ text: 'C' }),
  ])
  const reloaded = new MemoryStore(file)
  await reloaded.load()
  assert.equal(reloaded.snapshot().entries.length, 3)
})

test('memory is off by default and can be toggled', async () => {
  const file = tempFile()
  const store = new MemoryStore(file)
  await store.load()
  assert.equal(store.enabled, false)
  await store.setEnabled(true)
  const reloaded = new MemoryStore(file)
  await reloaded.load()
  assert.equal(reloaded.enabled, true)
})

test('prompt text is empty when memory is disabled', () => {
  const entries = [{ text: '先给结论', scope: 'global', updatedAt: 1 }]
  assert.equal(formatForPrompt(entries, { enabled: false }), '')
  assert.match(formatForPrompt(entries, { enabled: true }), /先给结论/)
})

test('project memories only appear in their own directory', () => {
  const entries = [
    { text: '全局偏好', scope: 'global', updatedAt: 3 },
    { text: '项目约定', scope: 'project:/Users/me/proj', updatedAt: 2 },
    { text: '别的项目', scope: 'project:/Users/me/other', updatedAt: 1 },
  ]
  const inside = formatForPrompt(entries, { cwd: '/Users/me/proj/src' })
  assert.match(inside, /全局偏好/)
  assert.match(inside, /项目约定/)
  assert.equal(inside.includes('别的项目'), false)

  const outside = formatForPrompt(entries, { cwd: '/Users/me/elsewhere' })
  assert.match(outside, /全局偏好/)
  assert.equal(outside.includes('项目约定'), false)
})

test('project scope needs an absolute path', () => {
  assert.throws(
    () => addEntry({ version: 2, enabled: true, entries: [] }, { text: 'X', scope: 'project:relative/path' }),
    (error) => error instanceof MemoryError && error.code === 'invalid-scope',
  )
})

test('the same text may live in different scopes', () => {
  const first = addEntry({ version: 2, enabled: true, entries: [] }, { text: '用 pnpm', scope: 'global' })
  const second = addEntry(first.store, { text: '用 pnpm', scope: 'project:/Users/me/proj' })
  assert.equal(second.duplicate, false)
  assert.equal(second.store.entries.length, 2)
})

test('old memory files without enabled stay off', () => {
  const parsed = parseStore(JSON.stringify({
    entries: [{ text: 'A' }],
  }))
  assert.equal(parsed.enabled, false)
  assert.equal(parsed.entries[0].scope, 'global')
})

test('session memories only appear in their own session', () => {
  const entries = [
    { text: '全局', scope: 'global', updatedAt: 3 },
    { text: '本会话', scope: 'session:s1', updatedAt: 2 },
    { text: '别的会话', scope: 'session:s2', updatedAt: 1 },
  ]
  const text = formatForPrompt(entries, { sessionId: 's1' })
  assert.match(text, /全局/)
  assert.match(text, /本会话/)
  assert.equal(text.includes('别的会话'), false)
})

test('session scope needs a non-empty id', () => {
  assert.throws(
    () => addEntry({ version: 3, enabled: true, entries: [] }, { text: 'X', scope: 'session:' }),
    (error) => error instanceof MemoryError && error.code === 'invalid-scope',
  )
})

test('journey is injected with dates and scope filtering', () => {
  const entries = [{ id: 'm1', text: '先给结论', scope: 'global', updatedAt: 1 }]
  const journey = [
    { at: '2026-12-01T08:00:00Z', action: 'add', id: 'm1', scope: 'global', text: '先给结论' },
    { at: '2026-12-02T08:00:00Z', action: 'update', id: 'm1', scope: 'global', text: '先给结论，再给理由' },
    { at: '2026-12-02T09:00:00Z', action: 'remove', id: 'm2', scope: 'global', text: '敏感内容' },
    { at: '2026-12-02T10:00:00Z', action: 'add', id: 'm3', scope: 'project:/Users/me/other', text: '别的项目' },
    { at: '2026-12-02T11:00:00Z', action: 'add', id: 'dead', scope: 'global', text: '加了又删的测试' },
    { at: '2026-12-02T12:00:00Z', action: 'enable', enabled: true },
  ]
  const text = formatForPrompt(entries, { journey, cwd: '/Users/me/proj' })
  assert.match(text, /## Recently changed/)
  assert.match(text, /2026-12-02 updated to: 先给结论，再给理由/)
  assert.match(text, /removed a memory/)
  assert.equal(text.includes('敏感内容'), false)
  assert.equal(text.includes('别的项目'), false)
  assert.equal(text.includes('加了又删的测试'), false)
  assert.equal(text.includes('remembered: 先给结论'), false)
  assert.equal(text.includes('enable'), false)
})

test('journey is not injected when memory is disabled', () => {
  const journey = [{ at: '2026-12-02T08:00:00Z', action: 'add', scope: 'global', text: 'A' }]
  assert.equal(formatForPrompt([{ text: 'A', scope: 'global', updatedAt: 1 }], { journey, enabled: false }), '')
})

test('store caches journey events across reloads', async () => {
  const file = tempFile()
  const history = `${file}.journey`
  const store = new MemoryStore(file, history)
  await store.load()
  await store.setEnabled(true)
  await store.add({ text: '先给结论', scope: 'global' })
  const before = store.journeyEvents().filter(event => event.action === 'add')
  assert.equal(before.length, 1)
  const reloaded = new MemoryStore(file, history)
  await reloaded.load()
  const after = reloaded.journeyEvents().filter(event => event.action === 'add')
  assert.equal(after.length, 1)
  assert.equal(after[0].text, '先给结论')
})

test('export markdown groups one heading per scope, not per entry', () => {
  const at = Date.UTC(2026, 11, 2, 4, 0, 0) / 1000
  const entries = [
    { id: '1', text: 'A', scope: 'project:/p', source: 'user', createdAt: at, updatedAt: at },
    { id: '2', text: 'B', scope: 'project:/p', source: 'user', createdAt: at, updatedAt: at },
    { id: '3', text: 'C', scope: 'global', source: 'user', createdAt: at, updatedAt: at },
  ]
  const md = renderMarkdown({ enabled: true, entries }, new Date('2026-12-02T12:00:00Z'))
  assert.equal((md.match(/## Workspace: \/p/g) ?? []).length, 1)
  assert.match(md, /2 条/)
  assert.match(md, /## Global/)
  assert.match(md, /2026-12-02/)
  assert.equal((md.match(/saved by you/g) ?? []).length, 3)
})

test('export markdown keeps different workspaces apart', () => {
  const at = Date.UTC(2026, 11, 2, 4, 0, 0) / 1000
  const entries = [
    { id: '1', text: 'A', scope: 'project:/p1', source: 'user', createdAt: at, updatedAt: at },
    { id: '2', text: 'B', scope: 'project:/p2', source: 'user', createdAt: at, updatedAt: at },
  ]
  const md = renderMarkdown({ enabled: true, entries }, new Date('2026-12-02T12:00:00Z'))
  assert.equal((md.match(/## Workspace:/g) ?? []).length, 2)
  assert.match(md, /## Workspace: \/p1/)
  assert.match(md, /## Workspace: \/p2/)
})

test('reset with keepEntries clears only the journey and leaves a clear event', async () => {
  const file = tempFile()
  const history = `${file}.journey`
  const store = new MemoryStore(file, history)
  await store.load()
  await store.setEnabled(true)
  await store.add({ text: 'A', scope: 'global' })

  const result = await store.reset({ keepEntries: true })
  assert.equal(result.entries, 1)
  assert.equal(result.journey, 1)
  assert.equal(store.snapshot().entries.length, 1)

  const events = store.journeyEvents()
  assert.equal(events.length, 1)
  assert.equal(events[0].action, 'clear')
  assert.equal(events[0].mode, 'history')
  assert.equal(events[0].keptEntries, 1)
  assert.equal(fs.readFileSync(history, 'utf8').trim().split('\n').length, 1)

  const reloaded = new MemoryStore(file, history)
  await reloaded.load()
  assert.equal(reloaded.snapshot().entries.length, 1)
  assert.equal(reloaded.journeyEvents()[0].action, 'clear')
})

test('reset without keepEntries clears entries and journey', async () => {
  const file = tempFile()
  const history = `${file}.journey`
  const store = new MemoryStore(file, history)
  await store.load()
  await store.setEnabled(true)
  await store.add({ text: 'A', scope: 'global' })

  const result = await store.reset({ keepEntries: false })
  assert.equal(result.entries, 0)
  assert.equal(store.snapshot().entries.length, 0)
  assert.equal(store.journeyEvents()[0].mode, 'all')

  const reloaded = new MemoryStore(file, history)
  await reloaded.load()
  assert.equal(reloaded.snapshot().entries.length, 0)
  assert.equal(reloaded.journeyEvents().length, 1)
  assert.equal(reloaded.journeyEvents()[0].action, 'clear')
})

test('sizes reports fact and journey byte counts', async () => {
  const file = tempFile()
  const history = `${file}.journey`
  const store = new MemoryStore(file, history)
  await store.load()
  await store.setEnabled(true)
  await store.add({ text: 'A', scope: 'global' })
  const sizes = await store.sizes()
  assert.ok(sizes.factBytes > 0)
  assert.ok(sizes.journeyBytes > 0)
  const empty = tempFile()
  const zero = await new MemoryStore(empty, `${empty}.journey`).sizes()
  assert.equal(zero.factBytes, 0)
  assert.equal(zero.journeyBytes, 0)
})
