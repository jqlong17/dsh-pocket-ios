import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import zlib from 'node:zlib'

import { clearSessionTurnsCache, readSessionTurns } from '../lib/session-turns.js'

function frame(value) {
  return zlib.zstdCompressSync(Buffer.from(`${JSON.stringify(value)}\n`, 'utf8'))
}

function writeSession(root, id, events) {
  const dir = path.join(root, 'project', `session-${id}`)
  fs.mkdirSync(dir, { recursive: true })
  const frames = events.map(frame)
  fs.writeFileSync(path.join(dir, 'session.v4.jsonl.zstd'), Buffer.concat(frames))
}

test('readSessionTurns decodes multi-frame zstd and keeps complete turns', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-sessions-'))
  writeSession(root, 's1', [
    { type: 'session', id: 'session-s1', cwd: '/project/one' },
    { type: 'user/message', data: { source: { kind: 'user' }, content: [{ type: 'text', text: '先给结论' }] } },
    { type: 'assistant/message', data: { content: [{ type: 'text', text: '好' }] } },
    { type: 'user/message', data: { source: { kind: 'user' }, content: [{ type: 'text', text: '这个项目用 pnpm' }] } },
    { type: 'assistant/message', data: { content: [{ type: 'text', text: '记住了' }] } },
    { type: 'user/message', data: { source: { kind: 'user' }, content: [{ type: 'text', text: '还没回完' }] } },
  ])
  clearSessionTurnsCache()
  const result = readSessionTurns('s1', { root })
  assert.equal(result.cwd, '/project/one')
  assert.equal(result.turns.length, 2)
  assert.equal(result.turns[0].user, '先给结论')
  assert.equal(result.turns[1].assistant, '记住了')
})

test('readSessionTurns returns null for an unknown session', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-sessions-'))
  assert.equal(readSessionTurns('missing', { root }), null)
})
