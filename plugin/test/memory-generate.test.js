import { test } from 'node:test'
import assert from 'node:assert/strict'

import {
  buildTranscript,
  generateMemoryCandidates,
  parseCandidates,
  relevantExisting,
  resolveModel,
} from '../lib/memory-generate.js'

test('parseCandidates reads a plain JSON array', () => {
  assert.deepEqual(parseCandidates('["先给结论", "这个项目用 pnpm"]'), ['先给结论', '这个项目用 pnpm'])
})

test('parseCandidates tolerates a markdown fence and surrounding prose', () => {
  const text = 'Here you go:\n```json\n["先给结论"]\n```\nDone.'
  assert.deepEqual(parseCandidates(text), ['先给结论'])
})

test('parseCandidates extracts an array embedded in prose', () => {
  assert.deepEqual(parseCandidates('Result: ["A", "B"] — that is all.'), ['A', 'B'])
})

test('parseCandidates drops blanks, duplicates, non-strings and over-long entries', () => {
  const long = 'x'.repeat(201)
  const text = JSON.stringify([' A ', 'a', '', 3, long, 'B'])
  assert.deepEqual(parseCandidates(text), ['A', 'B'])
})

test('parseCandidates respects the cap', () => {
  const text = JSON.stringify(['1', '2', '3', '4'])
  assert.deepEqual(parseCandidates(text, 2), ['1', '2'])
})

test('parseCandidates returns empty for garbage', () => {
  assert.deepEqual(parseCandidates('not json at all'), [])
  assert.deepEqual(parseCandidates(''), [])
})

test('buildTranscript keeps roles and truncates at the limit', () => {
  const messages = [
    { role: 'user', text: '问题一' },
    { role: 'assistant', text: '回答一' },
    { role: 'user', text: '问题二' },
  ]
  const text = buildTranscript(messages)
  assert.match(text, /^User: 问题一/)
  assert.match(text, /Assistant: 回答一/)
  assert.match(text, /User: 问题二/)

  const short = buildTranscript(messages, 30)
  assert.match(short, /问题一/)
  assert.equal(short.includes('问题二'), false)
})

test('resolveModel prefers the session agent selection, then falls back', () => {
  const selection = { provider: 'deepseek', model: 'chat' }
  const agent = { model: { current: () => selection }, options: {} }
  const ctx = {
    get: (name) => name === 'agents'
      ? { get: () => agent, list: () => [agent] }
      : undefined,
  }
  assert.deepEqual(resolveModel(ctx, 's1'), { provider: 'deepseek', model: 'chat' })

  const fallbackAgent = { model: { current: () => undefined }, options: { provider: 'p', model: 'm' } }
  const fallback = {
    get: (name) => name === 'agents'
      ? { get: () => fallbackAgent, list: () => [fallbackAgent] }
      : undefined,
  }
  assert.deepEqual(resolveModel(fallback, 's1'), { provider: 'p', model: 'm' })
  assert.equal(resolveModel({ get: () => undefined }, 's1'), null)
})

test('generateMemoryCandidates calls the model and parses its output', async () => {
  let captured = null
  const llm = {
    stream(options) {
      captured = options
      return (async function* () {
        yield { type: 'text-delta', text: '["先给结论",' }
        yield { type: 'text-delta', text: ' "用 pnpm"]' }
        yield { type: 'finish', reason: { kind: 'stop' } }
      })()
    },
  }
  const agent = { model: { current: () => ({ provider: 'deepseek', model: 'chat' }) }, options: {} }
  const ctx = {
    get: (name) => name === 'llm' ? llm : name === 'agents' ? { get: () => agent, list: () => [agent] } : undefined,
  }
  const candidates = await generateMemoryCandidates(ctx, {
    sessionId: 's1',
    messages: [{ role: 'user', text: '先给结论' }],
  })
  assert.deepEqual(candidates, ['先给结论', '用 pnpm'])
  assert.equal(captured.provider, 'deepseek')
  assert.equal(captured.model, 'chat')
  assert.match(captured.messages[0].content[0].text, /User: 先给结论/)
})

test('generateMemoryCandidates fails clearly without a model', async () => {
  await assert.rejects(
    () => generateMemoryCandidates({ get: () => undefined }, { messages: [{ role: 'user', text: 'x' }] }),
    /模型服务/,
  )
})

test('relevantExisting keeps global and only the target project/session', () => {
  const entries = [
    { scope: 'global', text: '先给结论' },
    { scope: 'project:/Users/me/proj', text: '用 pnpm' },
    { scope: 'project:/Users/me/other', text: '别的项目' },
    { scope: 'session:s1', text: '本会话不要动数据库' },
    { scope: 'session:s2', text: '别的会话' },
  ]
  assert.deepEqual(
    relevantExisting(entries, { scope: 'project', path: '/Users/me/proj' }),
    ['先给结论', '用 pnpm'],
  )
  assert.deepEqual(
    relevantExisting(entries, { scope: 'session', path: '/Users/me/proj', sessionId: 's1' }),
    ['先给结论', '用 pnpm', '本会话不要动数据库'],
  )
  assert.deepEqual(relevantExisting(entries, { scope: 'global' }), ['先给结论'])
})

test('generateMemoryCandidates includes existing memories and scope guidance', async () => {
  let captured = null
  const llm = {
    stream(options) {
      captured = options
      return (async function* () {
        yield { type: 'text-delta', text: '[]' }
        yield { type: 'finish', reason: { kind: 'stop' } }
      })()
    },
  }
  const agent = { model: { current: () => ({ provider: 'p', model: 'm' }) }, options: {} }
  const ctx = {
    get: (name) => name === 'llm' ? llm : name === 'agents' ? { get: () => agent, list: () => [agent] } : undefined,
  }
  await generateMemoryCandidates(ctx, {
    messages: [{ role: 'user', text: '这个项目用 pnpm' }],
    scope: 'project',
    existing: ['先给结论'],
  })
  assert.match(captured.system, /Target: project memory/)
  assert.match(captured.messages[0].content[0].text, /## Already remembered/)
  assert.match(captured.messages[0].content[0].text, /- 先给结论/)
  assert.match(captured.messages[0].content[0].text, /## Conversation/)
})
