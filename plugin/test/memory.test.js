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
  updateEntry,
} from '../lib/memory.js'

function tempFile() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-memory-'))
  return path.join(dir, 'memory.json')
}

function storeWith(...texts) {
  let store = { version: 1, entries: [] }
  for (const text of texts) {
    store = addEntry(store, { text, category: 'preference', at: 1000 }).store
  }
  return store
}

test('add normalizes whitespace and records source', () => {
  const { entry, duplicate } = addEntry({ version: 1, entries: [] }, {
    text: '  先给结论，\n再给理由  ',
    category: 'preference',
    source: 'agent',
    at: 1234,
  })
  assert.equal(duplicate, false)
  assert.equal(entry.text, '先给结论， 再给理由')
  assert.equal(entry.category, 'preference')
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

test('update changes text and category but keeps the id', () => {
  const store = storeWith('先给结论')
  const id = store.entries[0].id
  const result = updateEntry(store, id, { text: '先给结论，再给理由', category: 'about' })
  assert.equal(result.entry.id, id)
  assert.equal(result.entry.text, '先给结论，再给理由')
  assert.equal(result.entry.category, 'about')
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
      { text: 'A', category: 'wat' },
      { text: ' A ' },
      null,
      { text: '' },
      { text: 'B', source: 'agent', createdAt: 9, updatedAt: 10 },
    ],
  }))
  assert.equal(parsed.entries.length, 2)
  assert.equal(parsed.entries[0].category, 'other')
  assert.equal(parsed.entries[1].source, 'agent')
  assert.equal(parsed.entries[1].createdAt, 9)
})

test('parseStore returns an empty store for broken JSON', () => {
  assert.deepEqual(parseStore('{not json'), { version: 1, entries: [] })
})

test('prompt text is empty when there is nothing to remember', () => {
  assert.equal(formatForPrompt([]), '')
})

test('prompt text lists entries with category prefixes', () => {
  const text = formatForPrompt([
    { text: '先给结论', category: 'preference', updatedAt: 2 },
    { text: '用户叫 Ruska', category: 'about', updatedAt: 1 },
  ])
  assert.match(text, /What you remember about the user/)
  assert.match(text, /- \[preference\] 先给结论/)
  assert.match(text, /- \[about\] 用户叫 Ruska/)
})

test('prompt text truncates by count and says how many are hidden', () => {
  const entries = Array.from({ length: 5 }, (_, i) => ({
    text: `事实 ${i}`,
    category: 'other',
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
    { text: 'x'.repeat(80), category: 'other', updatedAt: 2 },
    { text: 'y'.repeat(80), category: 'other', updatedAt: 1 },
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
