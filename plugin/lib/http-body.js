// 连接器自有端点的请求体读取。
//
// 默认 64KB 是给普通小请求的防护；记忆生成要带整段对话，96KB 的 body 会被
// 默认上限误判成「请求体不是合法 JSON」（实测 2026-12-02）。生成路由单独放宽。

export const BODY_MAX = 64 * 1024
export const GENERATE_BODY_MAX = 2 * 1024 * 1024

export async function readRawBody(req, limit = BODY_MAX) {
  const chunks = []
  let size = 0
  for await (const chunk of req) {
    size += chunk.length
    if (size > limit) throw new Error('body too large')
    chunks.push(chunk)
  }
  return Buffer.concat(chunks).toString('utf8')
}

export async function readBody(req, limit = BODY_MAX) {
  return JSON.parse(await readRawBody(req, limit))
}
