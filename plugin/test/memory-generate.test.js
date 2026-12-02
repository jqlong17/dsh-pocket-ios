import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

import {
  BASE_SYSTEM_PROMPT,
  GENERATE_MAX_TOKENS,
  GENERATE_RETRY_MAX_TOKENS,
  buildTranscript,
  generateMemoryCandidates,
  loadBasePrompt,
  parseCandidates,
  relevantExisting,
  resolveModel,
  systemPromptFor,
} from '../lib/memory-generate.js'

function tempPrompt(text = 'TEST PROMPT') {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-prompt-'))
  const file = path.join(dir, 'memory-prompt.md')
  fs.writeFileSync(file, text)
  return file
}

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

test('parseCandidates drops blanks, duplicates and non-strings', () => {
  const text = JSON.stringify([' A ', 'a', '', 3, 'B'])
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
    promptPath: tempPrompt(),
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
    promptPath: tempPrompt(),
  })
  assert.match(captured.system, /TEST PROMPT/)
  assert.match(captured.system, /Target: project memory/)
  assert.equal(captured.maxTokens, GENERATE_MAX_TOKENS)
  assert.ok(captured.maxTokens >= 4000)
  assert.match(captured.messages[0].content[0].text, /## Already remembered/)
  assert.match(captured.messages[0].content[0].text, /- 先给结论/)
  assert.match(captured.messages[0].content[0].text, /## Conversation/)
})

test('loadBasePrompt writes the default when missing, then reads edits', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-prompt-'))
  const file = path.join(dir, 'memory-prompt.md')
  const first = await loadBasePrompt(file)
  assert.equal(first.source, 'default')
  assert.equal(fs.existsSync(file), true)
  assert.match(fs.readFileSync(file, 'utf8'), /four are true/)

  fs.writeFileSync(file, 'CUSTOM PROMPT')
  assert.deepEqual(await loadBasePrompt(file), { text: 'CUSTOM PROMPT', source: 'file' })

  fs.writeFileSync(file, '   ')
  assert.equal((await loadBasePrompt(file)).source, 'default')
})

test('systemPromptFor appends the scope guidance to a custom base', () => {
  assert.match(systemPromptFor('session', 'BASE'), /^BASE\n\nTarget: session memory/)
  assert.match(systemPromptFor('global'), /four are true/)
})

test('over-long entries are trimmed at a punctuation instead of dropped', () => {
  const long = `${'x'.repeat(150)}。${'y'.repeat(100)}`
  const parsed = parseCandidates(JSON.stringify([long]))
  assert.equal(parsed.length, 1)
  assert.ok(parsed[0].length <= 200)
  assert.ok(parsed[0].endsWith('。'))
})

test('broken JSON with missing brackets falls back to quoted strings', () => {
  assert.deepEqual(parseCandidates('["先给结论", "用 pnpm"'), ['先给结论', '用 pnpm'])
})

test('an empty max-tokens stream fails with a budget error', async () => {
  const llm = {
    stream() {
      return (async function* () {
        yield { type: 'finish', reason: { kind: 'max-tokens' } }
      })()
    },
  }
  const agent = { model: { current: () => ({ provider: 'p', model: 'm' }) }, options: {} }
  const ctx = {
    get: (name) => name === 'llm' ? llm : name === 'agents' ? { get: () => agent, list: () => [agent] } : undefined,
  }
  await assert.rejects(
    generateMemoryCandidates(ctx, { messages: [{ role: 'user', text: '长对话' }], promptPath: tempPrompt() }),
    /预算/,
  )
})

test('an empty stop stream fails instead of reporting zero memories', async () => {
  const llm = {
    stream() {
      return (async function* () {
        yield { type: 'finish', reason: { kind: 'stop' } }
      })()
    },
  }
  const agent = { model: { current: () => ({ provider: 'p', model: 'm' }) }, options: {} }
  const ctx = {
    get: (name) => name === 'llm' ? llm : name === 'agents' ? { get: () => agent, list: () => [agent] } : undefined,
  }
  await assert.rejects(
    generateMemoryCandidates(ctx, { messages: [{ role: 'user', text: '长对话' }], promptPath: tempPrompt() }),
    /没有返回任何内容/,
  )
})

test('empty max-tokens retries once with a larger budget', async () => {
  const budgets = []
  const llm = {
    stream(options) {
      budgets.push(options.maxTokens)
      const first = budgets.length === 1
      return (async function* () {
        if (first) {
          yield { type: 'finish', reason: { kind: 'max-tokens' } }
          return
        }
        yield { type: 'text-delta', text: '["先给结论"]' }
        yield { type: 'finish', reason: { kind: 'stop' } }
      })()
    },
  }
  const agent = { model: { current: () => ({ provider: 'p', model: 'm' }) }, options: {} }
  const ctx = {
    get: (name) => name === 'llm' ? llm : name === 'agents' ? { get: () => agent, list: () => [agent] } : undefined,
  }
  const candidates = await generateMemoryCandidates(ctx, {
    messages: [{ role: 'user', text: '先给结论' }],
    promptPath: tempPrompt(),
  })
  assert.deepEqual(candidates, ['先给结论'])
  assert.deepEqual(budgets, [GENERATE_MAX_TOKENS, GENERATE_RETRY_MAX_TOKENS])
})
