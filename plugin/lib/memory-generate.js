// 从一段对话里提取「值得长期记住」的候选，供 App 让用户勾选后写入记忆。
//
// 走宿主自己的 ctx.llm（一次性调用），不新建会话、不污染对话历史。
// 只接收 App 已经筛好的 user + 最终 assistant 文本，宿主不再读会话文件。
//
// 提示词放在 ~/.dsh/dsh-pocket-ios/memory-prompt.md：每次生成时读取，
// 改提示词不用重启 DSH；文件不存在就用下面的默认值并写出一份。

import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { homedir } from 'node:os'

/** 可编辑的记忆提示词文件。 */
export const MEMORY_PROMPT_PATH = join(homedir(), '.dsh', 'dsh-pocket-ios', 'memory-prompt.md')
/** 生成失败（0 条）时把模型原始输出留在这里，方便排查。 */
const GENERATE_DEBUG_PATH = join(homedir(), '.dsh', 'dsh-pocket-ios', 'memory-generate-last.txt')
/** 推理模型的长会话很容易把预算花光；900 实测一个字都不剩。 */
export const GENERATE_MAX_TOKENS = 4000
export const GENERATE_RETRY_MAX_TOKENS = 16000

/** 记忆的价值判断：四道门都过了才值得写。文件缺失时用它兜底。 */
export const BASE_SYSTEM_PROMPT = [
  'You are the long-term memory of an AI assistant. You read one conversation and decide',
  'what is worth carrying into future conversations, then write it down so it changes how',
  'the assistant behaves next time.',
  '',
  'Keep an entry only if ALL four are true:',
  '1. Durable — it will still be true and useful weeks from now.',
  '2. Specific — it is about this user or this project, not general knowledge.',
  '3. Actionable — knowing it would change an answer, a default, or a decision.',
  '4. Evidenced — the user said it, or the conversation shows it directly.',
  '',
  'What qualifies:',
  '- Who the user is: role, context, constraints, ongoing projects.',
  '- Preferences and rules: how they want answers, formats, tools, boundaries.',
  '- Project conventions and decisions: stack, commands, layouts, things to avoid.',
  '- Recurring workflows that will come up again.',
  '',
  'What does not:',
  '- One-off task progress, status, results, or "we just fixed X".',
  '- Tool output, code blocks, logs, raw data, URLs, file paths (unless a convention).',
  '- Secrets, credentials, tokens, IDs, or other people\'s personal data.',
  '- General knowledge, or anything the assistant could look up.',
  '- Inferences the user did not state; "probably likes" is not a memory.',
  '',
  'Write each entry as one self-contained sentence in the user\'s language, under 200',
  'characters, concrete enough to act on. State the rule directly; do not append "the user',
  'said" or quote them back.',
  'Example: "回答先给结论，再给理由" — not "用户喜欢简洁的回答".',
  '',
  'Do not repeat or paraphrase anything under "Already remembered". If the conversation',
  'clearly updates one of them, output the updated version instead of the old one.',
  '',
  'Prefer 0–5 high-value entries. Never more than 8. Return ONLY a JSON array of strings.',
].join('\n')

const SCOPE_GUIDANCE = {
  global: [
    'Target: global memory.',
    'Write facts and preferences about the user that apply in every conversation.',
    'Do not include project-specific details.',
  ].join('\n'),
  project: [
    'Target: project memory.',
    'Write conventions, decisions and facts about this project.',
    'Avoid personal facts that belong in global memory.',
  ].join('\n'),
  session: [
    'Target: session memory.',
    'Write temporary constraints for this conversation only.',
    'Do not include durable facts that belong in global or project memory.',
  ].join('\n'),
}

/**
 * 读可编辑的提示词文件；不存在/为空就写一份默认值并返回默认值。
 * 每次生成都读，所以改文件立即生效，不用重启 DSH。
 * @param {string} [file]
 * @returns {Promise<{text: string, source: 'file'|'default'}>}
 */
export async function loadBasePrompt(file = MEMORY_PROMPT_PATH) {
  try {
    const text = await readFile(file, 'utf8')
    if (text.trim()) return { text: text.trim(), source: 'file' }
  } catch (error) {
    if (error?.code !== 'ENOENT') {
      // 读失败（权限等）就退回默认，不因为提示词文件把生成弄挂。
    }
  }
  try {
    await mkdir(dirname(file), { recursive: true })
    await writeFile(file, `${BASE_SYSTEM_PROMPT}\n`, 'utf8')
  } catch {
    // 写不出来也仍然能用默认值。
  }
  return { text: BASE_SYSTEM_PROMPT, source: 'default' }
}

/** 目标作用域对应的系统提示；base 可来自文件。 */
export function systemPromptFor(scope = 'global', base = BASE_SYSTEM_PROMPT) {
  return `${String(base).trim()}\n\n${SCOPE_GUIDANCE[scope] ?? SCOPE_GUIDANCE.global}`
}

/**
 * 从模型输出里取出字符串数组。容忍 markdown 代码块、前后废话、对象包一层。
 * @param {string} text
 * @param {number} [max]
 * @returns {string[]}
 */
export function parseCandidates(text, max = 8) {
  const raw = String(text ?? '').trim()
  if (!raw) return []
  const cleaned = raw.replace(/^```(?:json)?\s*/i, '').replace(/```\s*$/, '').trim()
  const tryParse = (value) => {
    try {
      return JSON.parse(value)
    } catch {
      return null
    }
  }
  const pickArray = (parsed) => {
    if (Array.isArray(parsed)) return parsed
    if (parsed && typeof parsed === 'object') {
      for (const key of ['memories', 'items', 'results', 'facts', 'data']) {
        if (Array.isArray(parsed[key])) return parsed[key]
      }
    }
    return null
  }
  let array = pickArray(tryParse(cleaned))
  if (array === null) {
    const match = cleaned.match(/\[[\s\S]*\]/)
    if (match) array = pickArray(tryParse(match[0]))
  }
  // 模型偶尔会漏引号/少括号，JSON 解析失败但字符串本身还在：退化成「抓引号里的内容」。
  if (array === null) array = stringsFromBrokenArray(cleaned)
  if (array === null) return []
  const seen = new Set()
  const out = []
  for (const item of array) {
    const value = typeof item === 'string'
      ? item
      : item && typeof item === 'object'
        ? (item.text ?? item.memory ?? item.content ?? '')
        : ''
    const normalized = fitEntry(value)
    if (!normalized) continue
    const key = normalized.toLowerCase()
    if (seen.has(key)) continue
    seen.add(key)
    out.push(normalized)
    if (out.length >= max) break
  }
  return out
}

/** 超长条目在标点处截到 200 字，而不是直接丢弃（丢一条比截一条更糟）。 */
function fitEntry(raw) {
  const value = String(raw ?? '').replace(/\s+/g, ' ').trim()
  if (!value) return ''
  if (value.length <= 200) return value
  const slice = value.slice(0, 200)
  const cut = Math.max(
    slice.lastIndexOf('。'), slice.lastIndexOf('；'), slice.lastIndexOf('！'), slice.lastIndexOf('？'),
    slice.lastIndexOf('，'), slice.lastIndexOf(';'), slice.lastIndexOf(','),
  )
  return (cut >= 60 ? slice.slice(0, cut + 1) : slice).trim()
}

/** 坏 JSON 的兜底：抓出所有双引号字符串。 */
function stringsFromBrokenArray(text) {
  const matches = String(text ?? '').match(/"(?:[^"\\]|\\.)*"/g)
  if (!matches || matches.length === 0) return null
  return matches.map(token => {
    try {
      return JSON.parse(token)
    } catch {
      return token.slice(1, -1)
    }
  })
}

/** 从 agent 的当前选择 / 默认选项里找出 provider + model。 */
export function resolveModel(ctx, sessionId) {
  const agents = typeof ctx?.get === 'function' ? ctx.get('agents') : undefined
  if (!agents) return null
  const candidates = []
  try {
    if (sessionId && typeof agents.get === 'function') {
      const target = agents.get(sessionId)
      if (target) candidates.push(target)
    }
  } catch {
    // 会话没加载就退回列表。
  }
  try {
    for (const agent of agents.list?.() ?? []) candidates.push(agent)
  } catch {
    // 列表不可用就只试目标 agent。
  }
  for (const agent of candidates) {
    try {
      const selection = agent?.model?.current?.()
      if (selection?.provider && selection?.model) {
        return { provider: selection.provider, model: selection.model }
      }
    } catch {
      // 选择不可读就试 options。
    }
    const options = agent?.options
    if (options?.provider && options?.model) {
      return { provider: options.provider, model: options.model }
    }
  }
  return null
}

/** 把 App 选好的消息拼成 transcript，超过上限就截断（保留前面的轮次）。 */
export function buildTranscript(messages, maxChars = 12000) {
  const lines = []
  let total = 0
  for (const message of messages ?? []) {
    const text = String(message?.text ?? '').trim()
    if (!text) continue
    const role = message?.role === 'assistant' ? 'Assistant' : 'User'
    const line = `${role}: ${text}`
    if (total + line.length > maxChars) break
    lines.push(line)
    total += line.length + 2
  }
  return lines.join('\n\n')
}

/**
 * 选出与目标作用域会同时生效的已有记忆。
 *
 * 为什么要过滤：全局、项目、会话三层在注入时会叠加；生成时只关心「会被一起看到的那几层」，
 * 否则要么漏掉真正冲突的项目约定，要么被无关项目的记忆带偏。
 * @param {Array<object>} entries
 * @param {{scope?: string, path?: string|null, sessionId?: string|null}} target
 * @returns {string[]}
 */
export function relevantExisting(entries, { scope = 'global', path = null, sessionId = null } = {}) {
  const project = typeof path === 'string' && path.startsWith('/')
    ? `project:${path.replace(/\/+$/, '')}`
    : null
  return (entries ?? [])
    .filter(entry => {
      if (entry?.scope === 'global') return true
      if (entry?.scope?.startsWith('project:')) {
        return project !== null && entry.scope === project
      }
      if (entry?.scope?.startsWith('session:')) {
        return scope === 'session' && sessionId !== null && entry.scope === `session:${sessionId}`
      }
      return false
    })
    .map(entry => entry.text)
    .filter(text => typeof text === 'string' && text.length > 0)
}

/** 已记住的条目，最多 60 条 / 3000 字，避免把 prompt 撑爆。 */
export function formatExisting(entries, maxEntries = 60, maxChars = 3000) {
  const lines = []
  let total = 0
  for (const text of entries ?? []) {
    const line = `- ${text}`
    if (lines.length >= maxEntries || total + line.length > maxChars) break
    lines.push(line)
    total += line.length + 1
  }
  return lines.join('\n')
}

/** 用户消息：已有记忆 + 对话。 */
export function buildUserContent({ existing = [], transcript }) {
  const remembered = formatExisting(existing)
  return [
    '## Already remembered',
    remembered || '(Nothing yet.)',
    '',
    '## Conversation',
    transcript,
  ].join('\n')
}

/**
 * 调一次模型，返回候选记忆。
 * @param {object} ctx 插件上下文
 * @param {{sessionId?: string, messages: Array<{role: string, text: string}>,
 *          scope?: string, existing?: string[], maxEntries?: number,
 *          signal?: AbortSignal, log?: (line: string) => Promise<void>|void}} input
 * @returns {Promise<string[]>}
 */
export async function generateMemoryCandidates(ctx, {
  sessionId,
  messages,
  scope = 'global',
  existing = [],
  maxEntries = 8,
  signal,
  log,
  promptPath = MEMORY_PROMPT_PATH,
} = {}) {
  const llm = typeof ctx?.get === 'function' ? ctx.get('llm') : undefined
  if (!llm || typeof llm.stream !== 'function') {
    throw new Error('这台电脑没有可用的模型服务')
  }
  const selection = resolveModel(ctx, sessionId)
  if (!selection) throw new Error('找不到可用模型，请先在 DSH 里选择一个模型')
  const transcript = buildTranscript(messages)
  if (!transcript) return []

  const { text: basePrompt, source: promptSource } = await loadBasePrompt(promptPath)
  const system = systemPromptFor(scope, basePrompt)
  const userContent = buildUserContent({ existing, transcript })

  const streamOnce = async (maxTokens) => {
    let text = ''
    let finish = null
    let used = null
    const stream = llm.stream({
      provider: selection.provider,
      model: selection.model,
      system,
      messages: [{ role: 'user', content: [{ type: 'text', text: userContent }] }],
      maxTokens,
      temperature: 0.2,
      ...(signal === undefined ? {} : { signal }),
    })
    for await (const chunk of stream) {
      if (signal?.aborted) throw new Error('aborted')
      if (chunk?.type === 'text-delta' && typeof chunk.text === 'string') {
        text += chunk.text
      } else if (chunk?.type === 'usage') {
        used = chunk.usage
      } else if (chunk?.type === 'finish') {
        finish = chunk.reason
        if (chunk.reason?.kind === 'error') {
          throw new Error(chunk.reason.failure?.message ?? '模型调用失败')
        }
      }
    }
    return { text, finish, used }
  }

  // 推理模型的长会话偶尔会把 4k 预算全花在 reasoning 上；空输出且 finish=max-tokens 时
  // 用更大的预算再试一次，而不是把「没输出」误报成「没有记忆」。
  let budget = GENERATE_MAX_TOKENS
  let result = await streamOnce(budget)
  if (!result.text.trim() && result.finish?.kind === 'max-tokens' && !signal?.aborted) {
    await log?.(`memory generate: ${budget} budget exhausted, retrying with ${GENERATE_RETRY_MAX_TOKENS}`)
    budget = GENERATE_RETRY_MAX_TOKENS
    result = await streamOnce(budget)
  }
  const output = result.text
  const finishReason = result.finish
  const usage = result.used

  if (!output.trim()) {
    try {
      await mkdir(dirname(GENERATE_DEBUG_PATH), { recursive: true })
      await writeFile(GENERATE_DEBUG_PATH, output, 'utf8')
    } catch {
      // 调试文件写不出来不影响结果。
    }
    await log?.(`memory generate: empty output, prompt=${promptSource}, finish=${finishReason?.kind ?? 'none'}, usage=${usage ? `${usage.inputTokens ?? '?'}/${usage.outputTokens ?? '?'}` : '-'}`)
    if (finishReason?.kind === 'max-tokens') {
      throw new Error(`模型在 ${budget} token 预算内没有输出正文（finish=max-tokens）`)
    }
    throw new Error('模型没有返回任何内容')
  }
  const candidates = parseCandidates(output, maxEntries)
  if (candidates.length === 0) {
    try {
      await mkdir(dirname(GENERATE_DEBUG_PATH), { recursive: true })
      await writeFile(GENERATE_DEBUG_PATH, output, 'utf8')
    } catch {
      // 调试文件写不出来不影响结果。
    }
    await log?.(`memory generate: 0 candidates, prompt=${promptSource}, finish=${finishReason?.kind ?? 'none'}, output=${output.length} chars, usage=${usage ? `${usage.inputTokens ?? '?'}/${usage.outputTokens ?? '?'}` : '-'}: ${output.slice(0, 2000).replace(/\s+/g, ' ')}`)
  } else {
    await log?.(`memory generate: ${candidates.length} candidates (existing=${existing.length}, prompt=${promptSource})`)
  }
  return candidates
}
