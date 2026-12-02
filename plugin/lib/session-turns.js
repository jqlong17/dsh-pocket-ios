// 从 DSH 的会话 JSONL 里读出「用户消息 + 每轮最后一条 assistant 正文」。
//
// 为什么直接读文件：自动记忆在宿主后台跑，不该为了拿轮次再走一遍 /api/session/page；
// 文件是会话的持久真源，且多帧 zstd 解起来不依赖宿主内部服务。

import { readdirSync, readFileSync, statSync } from 'node:fs'
import { join } from 'node:path'
import { homedir } from 'node:os'
import zlib from 'node:zlib'

const DEFAULT_ROOT = join(homedir(), '.dsh', 'sessions')
const CACHE_LIMIT = 50
const cache = new Map()

/** 找到 session-<id>/session.v4.jsonl.zstd；找不到返回 null。 */
export function findSessionFile(sessionId, root = DEFAULT_ROOT) {
  if (typeof sessionId !== 'string' || !sessionId) return null
  const dir = sessionId.startsWith('session-') ? sessionId : `session-${sessionId}`
  let projects
  try {
    projects = readdirSync(root, { withFileTypes: true }).filter(item => item.isDirectory())
  } catch {
    return null
  }
  for (const project of projects) {
    const file = join(root, project.name, dir, 'session.v4.jsonl.zstd')
    try {
      if (statSync(file).isFile()) return file
    } catch {
      // 继续找。
    }
  }
  return null
}

function decodeFrames(buffer) {
  const offsets = []
  for (let i = 0; i < buffer.length - 3; i++) {
    if (buffer[i] === 0x28 && buffer[i + 1] === 0xb5 && buffer[i + 2] === 0x2f && buffer[i + 3] === 0xfd) {
      offsets.push(i)
    }
  }
  if (offsets.length === 0) return buffer.toString('utf8')
  let text = ''
  for (let i = 0; i < offsets.length; i++) {
    try {
      text += zlib.zstdDecompressSync(buffer.subarray(offsets[i], offsets[i + 1] ?? buffer.length)).toString('utf8')
    } catch {
      // 坏帧跳过，别让一段坏数据毁掉整个会话。
    }
  }
  return text
}

function blocksText(content) {
  if (!Array.isArray(content)) return ''
  return content
    .filter(block => block && block.type === 'text' && typeof block.text === 'string')
    .map(block => block.text)
    .join('')
}

/** 把事件流按「用户消息 → 最后一条 assistant」合成轮次；工具过程不进。 */
export function parseTurns(text) {
  let header = null
  const events = []
  for (const line of String(text ?? '').split('\n')) {
    if (!line.trim()) continue
    let value
    try {
      value = JSON.parse(line)
    } catch {
      continue
    }
    if (value?.type === 'session') {
      header = value
    } else if (value) {
      events.push(value)
    }
  }

  const turns = []
  let userParts = []
  let assistant = ''
  const flush = () => {
    const user = userParts.join('\n').trim()
    const reply = assistant.trim()
    if (user && reply) turns.push({ user, assistant: reply })
    userParts = []
    assistant = ''
  }
  for (const event of events) {
    if (event.type === 'user/message' && event.data?.source?.kind === 'user') {
      const text = blocksText(event.data.content).trim()
      if (userParts.length > 0 || assistant) flush()
      if (text) userParts.push(text)
    } else if (event.type === 'assistant/message') {
      const payload = event.data?.message ?? event.data
      const text = blocksText(payload?.content).trim()
      if (text) assistant = text
    }
  }
  flush()
  return { header, turns }
}

/**
 * 读某个会话的完整轮次（带 mtime/size 缓存）。
 * @param {string} sessionId
 * @param {{root?: string, maxTurns?: number}} [options]
 * @returns {{file: string, id: string|null, cwd: string|null, turns: Array<{user:string,assistant:string}>}|null}
 */
export function readSessionTurns(sessionId, { root = DEFAULT_ROOT, maxTurns = 500 } = {}) {
  const file = findSessionFile(sessionId, root)
  if (file === null) return null
  let info
  try {
    info = statSync(file)
  } catch {
    return null
  }
  const key = `${file}:${info.mtimeMs}:${info.size}`
  const cached = cache.get(key)
  if (cached) return cached
  let parsed
  try {
    parsed = parseTurns(decodeFrames(readFileSync(file)))
  } catch {
    return null
  }
  const result = {
    file,
    id: parsed.header?.id ?? null,
    cwd: typeof parsed.header?.cwd === 'string' ? parsed.header.cwd : null,
    turns: parsed.turns.slice(-maxTurns),
  }
  cache.set(key, result)
  if (cache.size > CACHE_LIMIT) {
    const oldest = cache.keys().next().value
    if (oldest !== undefined) cache.delete(oldest)
  }
  return result
}

/** 测试用：清掉缓存。 */
export function clearSessionTurnsCache() {
  cache.clear()
}
