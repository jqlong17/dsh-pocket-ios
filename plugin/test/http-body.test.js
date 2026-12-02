import { test } from 'node:test'
import assert from 'node:assert/strict'
import { Readable } from 'node:stream'

import { BODY_MAX, GENERATE_BODY_MAX, readBody } from '../lib/http-body.js'

function streamOf(text) {
  return Readable.from([Buffer.from(text)])
}

test('a 96KB generate body parses under the generate limit', async () => {
  const payload = { messages: [{ role: 'user', text: 'x'.repeat(90_000) }] }
  const parsed = await readBody(streamOf(JSON.stringify(payload)), GENERATE_BODY_MAX)
  assert.equal(parsed.messages.length, 1)
  assert.equal(parsed.messages[0].text.length, 90_000)
})

test('the same body is rejected by the default 64KB limit', async () => {
  const payload = { messages: [{ role: 'user', text: 'x'.repeat(90_000) }] }
  await assert.rejects(readBody(streamOf(JSON.stringify(payload)), BODY_MAX), /body too large/)
})

test('the generate limit is larger than the default', () => {
  assert.ok(GENERATE_BODY_MAX > BODY_MAX)
})
