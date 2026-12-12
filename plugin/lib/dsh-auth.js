/**
 * DSH 宿主认证与子进程环境兼容层（纯逻辑，零副作用，可单测）。
 *
 * 背景（2026-12-12，DSH 0.2.3-alpha.2 迁移故障）：
 * 1) 上游 DSH 自 v0.2.2-rc.2 起将默认 Token 认证拆入 `@deepseek-ai/dsh-host-authentication-token`，
 *    从 `connection` 移除 `authenticatedUrl` 与 `requestRejection`：
 *    - 签名入口 URL 改由官方同步事件 `webserver/entry-url(baseUrl, entries)` 贡献；
 *    - 请求鉴权改由 `connection.admit(req)`（返回 `{ peer }` 或 `{ rejection }`）与
 *      `webServer.register({ auth })` 承担。
 * 2) macOS 由 launchd 启动 DSH 时进程环境缺少 `SHLVL`，Tailscale GUI CLI 会报
 *    `Tailscale GUI failed to start ... error 3`，子进程需补默认 `SHLVL=1`。
 */

/**
 * 解析带 DSH 进程启动 token 的认证跳转 URL（供 pair / login / refresh 签发 302）。
 *
 * 兼容顺序：
 * 1) 旧版 DSH（≤ 0.2.2）：`connection.authenticatedUrl(baseUrl)`
 * 2) 新版 DSH（≥ 0.2.3）：同步触发 `webserver/entry-url(baseUrl, entries)`，
 *    优先取 `open !== false` 的官方入口（由 `dsh-host-authentication-token` 贡献）。
 *
 * @param {{ ctx?: any, webServer?: any, connection?: any, baseUrl: string }} opts
 * @returns {string | null}
 */
export function resolveAuthenticatedUrl({ ctx, webServer, connection, baseUrl }) {
  if (!baseUrl) return null
  if (typeof connection?.authenticatedUrl === 'function') {
    const url = connection.authenticatedUrl(baseUrl)
    return typeof url === 'string' && url.length > 0 ? url : null
  }
  const entries = []
  if (typeof ctx?.emit === 'function') {
    if (webServer) {
      try {
        ctx.emit(webServer, 'webserver/entry-url', baseUrl, entries)
      } catch { /* fallback below */ }
    }
    if (entries.length === 0) {
      try {
        ctx.emit('webserver/entry-url', baseUrl, entries)
      } catch { /* ignore */ }
    }
  }
  const preferred = entries.find((e) => typeof e?.url === 'string' && e.url.length > 0 && e.open !== false)
  if (preferred) return preferred.url
  const fallback = entries.find((e) => typeof e?.url === 'string' && e.url.length > 0)
  return fallback ? fallback.url : null
}

/**
 * 校验非免认证管理端点的 DSH 连接准入状态（兼容旧版 `requestRejection` 与新版 `admit`）。
 *
 * @param {any} connection
 * @param {any} req
 * @returns {number | undefined} 被拒绝时返回 HTTP 状态码（401/403/503），放行返回 undefined。
 */
export function checkConnectionAuthRejection(connection, req) {
  if (typeof connection?.requestRejection === 'function') {
    return connection.requestRejection(req)
  }
  if (typeof connection?.admit === 'function') {
    const admission = connection.admit(req)
    if (typeof admission?.rejection === 'number') return admission.rejection
    return undefined
  }
  return undefined
}

/**
 * 判定路径是否属于 `/dsh-pocket-ios/*` 自带凭证校验的免 DSH cookie 端点。
 *
 * 同时供 DSH 0.2.3+ 的 `webServer.register({ auth })` 与本地稳定代理复用，
 * 避免两处名单漂移。
 *
 * @param {string | undefined | null} pathname
 * @param {string} [channel='/dsh-pocket-ios']
 * @returns {boolean}
 */
export function isAnonymousChannelPath(pathname, channel = '/dsh-pocket-ios') {
  if (typeof pathname !== 'string' || !pathname) return false
  return pathname === `${channel}/login`
    || pathname === `${channel}/pair`
    || pathname === `${channel}/refresh`
    || pathname === `${channel}/dir.list`
    || pathname === `${channel}/identity`
    // 服务身份握手：返回 instanceId / kind，不含凭证。
    // App 用它决定「设备凭证该落到哪个 Keychain 槽位」。
    || pathname === `${channel}/whoami`
    || pathname === `${channel}/easytier.conf`
    || pathname === `${channel}/telemetry`
    || pathname === `${channel}/push.register`
    || pathname === `${channel}/push.unregister`
    || pathname === `${channel}/push.visible`
    || pathname === `${channel}/peer/pair`
    || pathname === `${channel}/cli.pair`
    || pathname === `${channel}/cli.status`
    || pathname === `${channel}/cli.mode`
    || pathname === `${channel}/memory`
    || pathname.startsWith(`${channel}/memory/`)
}

/**
 * 为 Tailscale CLI 子进程构造环境变量。
 * macOS launchd 启动的 DSH 缺少 `SHLVL`，Tailscale.app 内置 CLI 会因缺少该变量报 error 3。
 *
 * @param {Record<string, string | undefined>} [baseEnv=process.env]
 * @returns {Record<string, string | undefined>}
 */
export function tailscaleChildEnv(baseEnv = process.env) {
  const existing = typeof baseEnv?.SHLVL === 'string' ? baseEnv.SHLVL.trim() : ''
  return { ...baseEnv, SHLVL: existing || '1' }
}
