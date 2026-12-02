// 从一段对话里提取「值得长期记住」的候选，供 App 让用户勾选后写入记忆。
//
// 走宿主自己的 ctx.llm（一次性调用），不新建会话、不污染对话历史。
// 只接收 App 已经筛好的 user + 最终 assistant 文本，宿主不再读会话文件。

const SYSTEM_PROMPT = [
  'You extract long-term memories from a conversation between a user and an assistant.',
  'Return ONLY a JSON array of strings — no markdown fence, no commentary.',
  'Each string is one durable fact, preference, or project convention worth remembering',
  'in future sessions. Keep each under 200 characters, in the user\'s language.',
  'Do not include secrets, credentials, one-off task details, or anything merely inferred.',
  'Return at most 8 entries. If nothing qualifies, return [].',
].join('\n')

/**
 * 从模型输出里取出字符串数组。容忍 markdown 代码块与前后废话。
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
      const parsed = JSON.parse(value)
      return Array.isArray(parsed) ? parsed : null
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
  if (array === null) return []
  const seen = new Set()
  const out = []
  for (const item of array) {
    const raw = typeof item === 'string'
      ? item
      : item && typeof item === 'object'
        ? (item.text ?? item.memory ?? item.content ?? '')
        : ''
    const value = String(raw).replace(/\s+/g, ' ').trim()
    if (!value || value.length > 200) continue
    const key = value.toLowerCase()
    if (seen.has(key)) continue
    seen.add(key)
    out.push(value)
    if (out.length >= max) break
  }
  return out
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
 * 调一次模型，返回候选记忆。
 * @param {object} ctx 插件上下文
 * @param {{sessionId?: string, messages: Array<{role: string, text: string}>, maxEntries?: number}} input
 * @returns {Promise<string[]>}
 */
export async function generateMemoryCandidates(ctx, { sessionId, messages, maxEntries = 8, signal, log } = {}) {
  const llm = typeof ctx?.get === 'function' ? ctx.get('llm') : undefined
  if (!llm || typeof llm.stream !== 'function') {
    throw new Error('这台电脑没有可用的模型服务')
  }
  const selection = resolveModel(ctx, sessionId)
  if (!selection) throw new Error('找不到可用模型，请先在 DSH 里选择一个模型')
  const transcript = buildTranscript(messages)
  if (!transcript) return []
  let output = ''
  const stream = llm.stream({
    provider: selection.provider,
    model: selection.model,
    system: SYSTEM_PROMPT,
    messages: [{ role: 'user', content: [{ type: 'text', text: transcript }] }],
    maxTokens: 900,
    temperature: 0.2,
    ...(signal === undefined ? {} : { signal }),
  })
  for await (const chunk of stream) {
    if (signal?.aborted) throw new Error('aborted')
    if (chunk?.type === 'text-delta' && typeof chunk.text === 'string') {
      output += chunk.text
    } else if (chunk?.type === 'finish' && chunk.reason?.kind === 'error') {
      throw new Error(chunk.reason.failure?.message ?? '模型调用失败')
    }
  }
  const candidates = parseCandidates(output, maxEntries)
  if (candidates.length === 0) {
    await log?.(`memory generate: 0 candidates, output=${output.length} chars: ${output.slice(0, 200).replace(/\s+/g, ' ')}`)
  } else {
    await log?.(`memory generate: ${candidates.length} candidates`)
  }
  return candidates
}
