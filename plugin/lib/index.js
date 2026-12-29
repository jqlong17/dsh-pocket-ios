/**
 * dsh-pocket-ios 宿主入口。
 *
 * 与 dsh-pocket **无依赖**：连接、密码、配对全都自己实现。
 * 1) 四种连接方式（lan / cloudflare / tailscale / easytier）各自探测本机地址；
 * 2) 访问密码由本插件生成并保存在 ~/.dsh/dsh-pocket-ios/pin（不回退读第三方插件）；
 * 3) 扫码建连走一次性 token：`?pair=<token>` → POST /dsh-pocket-ios/pair 换 dsh-auth cookie；
 * 4) 通过 webServer 暴露 `/dsh-pocket-ios/*` 给设置页卡片与 App。
 */
import { appendFile, mkdir, readFile, readdir, rename, rm, stat, writeFile } from 'node:fs/promises'
import { listActiveSessionFiles, readTailEvents } from './session-tail.js'
import { expiredPath, rotatePlan, shouldRotate } from './log-rotate.js'
import { encodeJson } from './json-encode.js'
import { needsRepoint, parseServeStatus } from './serve-status.js'
import { probe } from './reachability.js'
import { resolvePairBase } from './pair-base.js'
import {
  resolveAuthenticatedUrl,
  checkConnectionAuthRejection,
  checkConnectionAuthRejectionWithUpstream,
  hasValidDeviceToken,
  isAnonymousChannelPath,
  tailscaleChildEnv,
} from './dsh-auth.js'
import { listPeerSessions, sayToPeer } from './peer-client.js'
import { registerRemoteTools } from './remote-tools.js'
import { MemoryStore, MEMORY_FACT_PATH, MEMORY_JOURNEY_PATH, installMemoryPrompt, registerMemoryTool, MemoryError } from './memory.js'
import { SubagentsStore, handleSubagentsRequest, installSubagentsPrompt, registerSubagentTool } from './subagents.js'
import { createApprovalBridge, createApprovalPushRegistry } from './approval-bridge.js'
import { generateMemoryCandidates, relevantExisting } from './memory-generate.js'
import { AutoTaskStore } from './auto-tasks.js'
import { AutoMemoryScheduler } from './auto-memory.js'
import { BODY_MAX, GENERATE_BODY_MAX, readBody, readRawBody } from './http-body.js'
import net from 'node:net'
import { snapshotFromTelemetry, messageDescriptor, buildTag, isSnapshotFresh } from './connection-tags.js'
import { existsSync, mkdirSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { createHash, randomBytes, randomInt } from 'node:crypto'
import { clientKey, createLoginLimiter, randomPin } from './pin-policy.js'
import { homedir, hostname as osHostname } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { execFile } from 'node:child_process'
import { createServer, request as httpRequest } from 'node:http'
import { portCandidates, selectProxyPort, readPersistedPort, writePersistedPort, preferredPort } from './proxy-port.js'
import { promisify } from 'node:util'
import QRCode from 'qrcode'
import { CloudflareTunnel, findCloudflared } from './cloudflare.js'
import { listSubdirectories } from './dir-list.js'
import {
  DEFAULT_RELAY_URL,
  buildRelayPairingURI,
  createRelayClient,
  generateRelayCredentials,
  normalizeRelayBaseURL,
} from './relay.js'
import { selectLanIPv4, lanEntryUrl } from './lan.js'
import { findEasytier, readWireGuardPortal, normalizeWireGuardConfig, clientAddressFrom, coreCommand, randomNetwork, shadowrocketConf, installServiceCommand, uninstallServiceCommand, EASYTIER_DAEMON_LABEL } from './easytier.js'

const execFileP = promisify(execFile)

export const name = 'dsh-pocket-ios'
// tools：注册跨机器工具要用 ctx.tools。
// 缺了它会在 apply 里抛 "cannot get property "tools" without inject"——
// 而且这个错会在注册工具那一步才炸，日志里才看得到，容易误判成插件没加载。
export const inject = ['connection', 'webServer', 'tools']

const CHANNEL = '/dsh-pocket-ios'

/**
 * 插件移动端聚合通道。
 *
 * **为什么放在这个插件里而不是 dsh-plugin-panel**：
 * 这个插件是用户装了 App 就**必须**装的那一个（它开 3091 代理、管 PIN 和配对），
 * 而插件管理是选装包——App Store 用户按安装文档只会装这一个，
 * 把聚合能力放在选装包里，等于让「插件」按钮对默认用户不可用（2026-11-16 确认）。
 *
 * DSH 内核没有对外的插件列表 API（`/plugins/*` 只是 client 资源路由），
 * 所以这个能力只能由插件提供，放这里最合适：token 签发本来就该和 PIN/配对在一起。
 */
const PLUGIN_CHANNEL = '/dsh-pocket/plugins'
/** 移动端一次性 token 的有效期，和 dsh-plugin-panel 保持一致。 */
const MOBILE_TOKEN_TTL_MS = 5 * 60 * 1000
/** token 形状：32 位 base64url。别的插件签的也长这样，所以只用来验格式。 */
const MOBILE_TOKEN_RE = /^[A-Za-z0-9_-]{32}$/
/** 本插件签发的 token → 过期时间。只校验自己签的，别处的 token 无从校验。 */
const mobileTokens = new Map()
/** 换 token 的限流桶：IP → 最近一分钟的时间戳。 */
const mobileMintBuckets = new Map()

/**
 * token 端点的限流：每 IP 每分钟 10 次。
 *
 * **这个端点不能做 DSH 的 Host 校验**：手机走的是局域网/Tailscale 的 Host，
 * `connection.requestRejection` 一律拒绝（它只信任 loopback / trustedHosts）。
 * 2026-11-16 我先写了 requestRejection，结果手机端永远拿不到 token——
 * 和最早 `dsh-plugin-panel` 踩的是同一个坑。
 *
 * 安全性靠「限流 + token 短期 + 只读数据」兜底：token 只用于列插件（不含凭证），
 * 5 分钟过期、只存内存。
 */
function allowMobileMint(req) {
  const ip = String(req.socket?.remoteAddress ?? 'unknown')
  const now = Date.now()
  const windowStart = now - 60_000
  const hits = (mobileMintBuckets.get(ip) ?? []).filter((t) => t > windowStart)
  if (hits.length >= 10) {
    mobileMintBuckets.set(ip, hits)
    return false
  }
  hits.push(now)
  mobileMintBuckets.set(ip, hits)
  if (mobileMintBuckets.size > 64) {
    for (const [key, list] of mobileMintBuckets) {
      if (list.every((t) => t <= windowStart)) mobileMintBuckets.delete(key)
    }
  }
  return true
}
/**
 * EasyTier WireGuard 门户端口。
 * **不能落在 11010–11013**：EasyTier 默认已在那几个端口上监听
 * tcp/udp/wg/quic/ws/wss/faketcp，实测复用会 "Address already in use"。
 */
const EASYTIER_PORTAL_PORT = 11500
/** EasyTier 的 SOCKS5 端口（--socks5 的参数）。 */
const EASYTIER_SOCKS_PORT = 1080
/** WireGuard / 代理客户端用的虚拟网段，与 --vpn-portal 的路径段一致。 */
const EASYTIER_CLIENT_CIDR = '10.14.14.0/24'
// Tailscale 可执行文件的位置。
// macOS 上 DSH 进程拿不到 Tailscale GUI 的 IPC，必须用 App 内置的 CLI；
// Linux（包括云服务器）上则是 PATH 里的 /usr/bin/tailscale。
// 之前写死 macOS 路径，导致服务器上每个 tailscale 调用都 ENOENT、
// 插件判定「当前连接方式还没有地址」（2026-11-15 在阿里云上踩到）。
const TAILSCALE_BIN = process.platform === 'darwin'
  ? '/Applications/Tailscale.app/Contents/MacOS/Tailscale'
  : 'tailscale'
/** 稳定本地入口端口：Tailscale Serve 指向它；默认 3081（与 dsh-pocket 代理端口一致）。 */
/**
 * 入口端口的「默认值」。注意：真正用的是下面的 `proxyPort`。
 *
 * 为什么分开：默认值只是首选，实际端口可能在启动时因占用而回落
 * （见 lib/proxy-port.js）。以前这个常量被当成唯一事实散落到十几处，
 * 一旦回落就没人知道，用户只看到「二维码不可用」。
 */
const DEFAULT_PROXY_PORT = 3091
const ENV_PROXY_PORT = Number(process.env.DSH_POCKET_IOS_PROXY_PORT ?? 0) || null
/** 本次运行实际使用的端口：启动探测后确定，之后所有地址/隧道都用它。 */
let proxyPort = ENV_PROXY_PORT ?? DEFAULT_PROXY_PORT
/** 端口回落信息（{ from, to }）；正常为 null，用于面板提示「已自动改用」。 */
let proxyPortFallback = null

const LOG_DIR = join(homedir(), '.dsh', 'dsh-pocket-ios')
/** 上次成功监听的端口（跨重启稳定用）。 */
const PERSISTED_PORT_FILE = join(LOG_DIR, 'proxy-port')

// 实例身份（Issue #1）：跨重启稳定的 instanceId，供客户端归组与校验。
import { validateNamed } from './cloudflare-named.js'
import { mergeModeConfig, pickCloudflareConfig, resolveRelayAlwaysOn, shouldKeepRelayRunning } from './mode-config.js'
import { isNewer } from './update-check.js'
import { normalizeDNSName, resolvedUrl, servePointsToPort } from './tailscale-url.js'
import { loadOrCreateInstance as loadInstance, recordPort as recordInstancePort,
  isDegraded as instanceIsDegraded, degradedReason as instanceDegradedReason } from './instance.js'

let instanceState = null
let instanceStateDir = null
// 状态目录按 DSH 端口分实例：同机跑两个 DSH 时各有一份 instance.json，
// 否则两个实例会共用同一个 instanceId，客户端又分不开了（Issue #1）。
function instanceDir() {
  const key = dshWebPortRef ?? ctx?.webServer?.port ?? 'default'
  return join(LOG_DIR, 'instances', String(key))
}
  function previousInstanceState() {
    try {
      const root = join(LOG_DIR, 'instances')
      if (!existsSync(root)) return null
      let best = null
      for (const name of readdirSync(root)) {
        const file = join(root, name, 'instance.json')
        if (!existsSync(file)) continue
        try {
          const data = JSON.parse(readFileSync(file, 'utf8'))
          if (!data?.id) continue
          if (!best || String(data.createdAt ?? '') > String(best.createdAt ?? '')) best = data
        } catch { /* 坏文件跳过 */ }
      }
      return best
    } catch { return null }
  }

  function currentInstance() {
    if (!instanceState) {
      try {
        instanceStateDir = instanceDir()
        if (!existsSync(join(instanceStateDir, 'instance.json'))) {
          const previous = previousInstanceState()
          if (previous?.id) {
            mkdirSync(instanceStateDir, { recursive: true })
            writeFileSync(join(instanceStateDir, 'instance.json'),
              `${JSON.stringify({ ...previous, requestedPort: null, actualPort: null, migratedFrom: 'port-keyed' }, null, 2)}\n`)
          }
        }
        instanceState = loadInstance(instanceStateDir)
      } catch { instanceState = null }
    }
    return instanceState
  }

// 一次性配对 token 有效期。10 分钟：手机端要经历「看到码 → 掏出手机 →
// 从相册选图 / 对准扫码 → 等隧道冷启动」，实测 5 分钟在服务器 + 相册导入
// 这种慢路径下经常刚好过期（用户反馈）。
const PAIR_TTL_MS = 600_000

// 一次性配对 token，用于扫码免密码连接。
const pairTokens = new Map()

/**
 * 生成一个配对 token（32 字符 base64url 字符集）。
 *
 * 抽成公共函数是因为 CLI 端点（cli.pair）最初写了 `newPairToken()` 这个
 * 不存在的名字，运行时才报 "newPairToken is not defined"——静态检查发现不了。
 * 两处共用一份实现，杜绝这种漂移。
 */
function generatePairToken() {
  const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_'
  return Array.from({ length: 32 }, () => chars[Math.floor(Math.random() * chars.length)]).join('')
}

// ── 插件移动端聚合 ───────────────────────────────────────────────────

/** 签发一个移动端 token（5 分钟）。顺手清过期的，避免 Map 无限增长。 */
function mintMobileToken() {
  const token = generatePairToken()
  const now = Date.now()
  for (const [key, expiresAt] of mobileTokens) if (expiresAt < now) mobileTokens.delete(key)
  mobileTokens.set(token, now + MOBILE_TOKEN_TTL_MS)
  return token
}

/**
 * 只认**本插件签发**的 token。
 *
 * 为什么不像插件页面那样只验格式：这里是发 token 的一方，
 * 必须能拒绝伪造/过期的。插件页面（比如音频解析）收到的是我们签的 token，
 * 它们只验格式是合理的——它们无从校验别处的签发记录。
 */
function mobileTokenValid(token) {
  if (typeof token !== 'string' || token.length !== 32) return false
  const expiresAt = mobileTokens.get(token)
  if (expiresAt === undefined) return false
  if (expiresAt < Date.now()) {
    mobileTokens.delete(token)
    return false
  }
  return true
}

const bundleRequire = createRequire(import.meta.url)

/**
 * 可能的 node_modules 根，按可靠性排序。
 *
 * 为什么要扫 profile：插件常常是**指向源码目录的符号链接**，
 * `import.meta.url` 解析到的是源码目录，从它推不出 DSH 装包的位置。
 */
function packageRoots() {
  const roots = []
  try {
    let dir = dirname(fileURLToPath(import.meta.url))
    for (let i = 0; i < 8; i += 1) {
      if (dir.endsWith('node_modules')) {
        roots.push(dir)
        break
      }
      const parent = dirname(dir)
      if (parent === dir) break
      dir = parent
    }
  } catch { /* 推不出来就走 profiles */ }

  const profilesRoot = join(homedir(), '.dsh', 'profiles')
  try {
    for (const entry of readdirSync(profilesRoot, { withFileTypes: true })) {
      if (entry.isDirectory()) roots.push(join(profilesRoot, entry.name, 'node_modules'))
    }
  } catch { /* 没有 profiles 目录 */ }
  return [...new Set(roots)]
}

/** 从包名找包目录：Node 解析链优先，被 exports 挡住时再逐个根去找。 */
function resolvePackageDir(name) {
  try {
    return dirname(bundleRequire.resolve(`${name}/package.json`))
  } catch { /* 被 exports 挡住 */ }
  try {
    let dir = dirname(bundleRequire.resolve(name))
    for (let i = 0; i < 6; i += 1) {
      if (existsSync(join(dir, 'package.json'))) return dir
      const parent = dirname(dir)
      if (parent === dir) break
      dir = parent
    }
  } catch { /* 解析不了 */ }
  for (const root of packageRoots()) {
    const dir = join(root, name)
    if (existsSync(join(dir, 'package.json'))) return dir
  }
  return null
}

/** kind 的合法值（协议 v1）。 */
const MOBILE_KINDS = new Set(['web', 'native'])
/** App 支持的 dsh.mobile 协议版本。 */
const MOBILE_PROTOCOL_VERSION = 1

/**
 * 扫出所有声明了 `dsh.mobile` 的插件。
 *
 * 协议校验规则和 `dsh-plugin-panel` 的实现保持一致——App 两边都能解析，
 * 漂移会让「同一份声明在一处有效、另一处被过滤」。
 *
 * @param pluginManager - DSH 内核的插件管理 service（不是任何第三方插件）。
 * @returns `{ plugins, invalid }`，invalid 带原因，好让 App 说出「哪里不合格」。
 */
async function readMobileManifests(pluginManager) {
  const plugins = []
  const invalid = []
  if (!pluginManager || typeof pluginManager.listBundles !== 'function') return { plugins, invalid }

  let bundles = []
  try {
    bundles = await pluginManager.listBundles()
  } catch {
    return { plugins, invalid }
  }

  for (const bundle of Array.isArray(bundles) ? bundles : []) {
    const moduleName = typeof bundle?.name === 'string' ? bundle.name : ''
    if (!moduleName) continue
    // DSH 自带的包和内核条目不列（和桌面端的面板一致）
    if (moduleName.startsWith('@deepseek-ai/') || moduleName.startsWith('cordis:')) continue

    const dir = resolvePackageDir(moduleName)
    if (dir === null) continue
    let pkg
    try {
      pkg = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8'))
    } catch { continue }

    const mobile = pkg?.dsh?.mobile
    if (mobile === undefined || mobile === null) continue
    if (typeof mobile !== 'object' || Array.isArray(mobile)) {
      invalid.push({ module: moduleName, title: moduleName, problems: ['dsh.mobile 必须是对象'] })
      continue
    }

    const problems = []
    const version = Number(mobile.version)
    if (!Number.isFinite(version)) problems.push('dsh.mobile.version 缺失')
    else if (version > MOBILE_PROTOCOL_VERSION) {
      problems.push(`dsh.mobile.version=${version} 高于 App 支持的 ${MOBILE_PROTOCOL_VERSION}`)
    }

    const kind = typeof mobile.kind === 'string' ? mobile.kind.trim() : ''
    if (!MOBILE_KINDS.has(kind)) problems.push('dsh.mobile.kind 必须是 web 或 native')

    const title = typeof mobile.title === 'string' ? mobile.title.trim() : ''
    if (title === '') problems.push('dsh.mobile.title 缺失')

    const mobilePath = typeof mobile.path === 'string' ? mobile.path.trim() : ''
    if (kind === 'web') {
      if (mobilePath === '') problems.push('kind=web 但 dsh.mobile.path 缺失')
      else if (!mobilePath.startsWith('/')) problems.push('dsh.mobile.path 必须以 / 开头')
    } else if (kind === 'native') {
      // Schema 渲染器在 App 里还没实现；照实返回，让 App 能给出「需要更新版本」的提示
      const schema = typeof mobile.schema === 'string' ? mobile.schema.trim() : ''
      if (schema === '') problems.push('kind=native 但 dsh.mobile.schema 缺失')
    }

    if (problems.length > 0) {
      invalid.push({ module: moduleName, title: title || moduleName, problems })
      continue
    }
    plugins.push({ module: moduleName, title, version, kind, path: mobilePath })
  }
  return { plugins, invalid }
}

/**
 * 读一个插件的本地化标题和简介。
 *
 * 只取 `locale/*.json` 的 `meta.title` / `meta.description`，回退 `package.json`。
 * 刻意不复刻「长文 detail / README 首段」——原生列表卡片只要一两行简介。
 *
 * 规则和 DSH 启动时一致：`locale/en.json` 是入口，不存在就整个不加载。
 */
function readPluginTexts(dir, acceptLanguage) {
  let fallbackTitle = ''
  let fallbackDescription = ''
  try {
    const pkg = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8'))
    if (typeof pkg.name === 'string') fallbackTitle = pkg.name.trim()
    if (typeof pkg.description === 'string') fallbackDescription = pkg.description.trim()
  } catch { /* 坏包：全靠 locale */ }

  const dicts = new Map()
  const localeDir = join(dir, 'locale')
  try {
    if (existsSync(join(localeDir, 'en.json'))) {
      for (const entry of readdirSync(localeDir, { withFileTypes: true })) {
        if (!entry.isFile() || !entry.name.endsWith('.json')) continue
        try {
          const dict = JSON.parse(readFileSync(join(localeDir, entry.name), 'utf8'))
          const meta = dict?.meta ?? {}
          dicts.set(entry.name.replace(/\.json$/, ''), {
            title: typeof meta.title === 'string' ? meta.title.trim() : '',
            description: typeof meta.description === 'string' ? meta.description.trim() : '',
          })
        } catch { /* 坏 json 跳过 */ }
      }
    }
  } catch { /* 没有 locale 目录 */ }

  // 手机请求可能带 zh-CN / zh-Hans-CN / en。取到语言主标签再匹配。
  const requested = String(acceptLanguage ?? '').toLowerCase()
  const isEnglish = requested.startsWith('en')
  const zh = dicts.get('zh') || dicts.get('zh-Hans') || {}
  const en = dicts.get('en') || {}
  const chosen = isEnglish ? (en.title ? en : zh) : (zh.title ? zh : en)

  return {
    title: chosen.title || en.title || fallbackTitle,
    description: chosen.description || en.description || fallbackDescription,
  }
}

/**
 * 全部已装插件——原生列表要显示开关，所以**不只是**声明了 mobile 的那些。
 *
 * 字段说明：
 * - `enabled`：来自 `listPlugins()`（`listBundles()` 没有这个字段，别用错）
 * - `mobilePath`：有值才显示「打开」按钮
 */
async function readInstalledPlugins(pluginManager, acceptLanguage) {
  const out = []
  if (!pluginManager || typeof pluginManager.listBundles !== 'function') return out

  let bundles = []
  try {
    bundles = await pluginManager.listBundles()
  } catch {
    return out
  }

  const states = new Map()
  if (typeof pluginManager.listPlugins === 'function') {
    try {
      const list = await pluginManager.listPlugins()
      for (const plugin of Array.isArray(list) ? list : []) {
        const name = plugin?.moduleName || plugin?.name
        if (typeof name !== 'string' || !name) continue
        states.set(name, {
          entryId: typeof plugin.entryId === 'string' ? plugin.entryId : '',
          enabled: plugin.enabled !== false,
          // 配置上启用 ≠ 实际在跑：fiberPhase 才是运行状态。
          fiberPhase: typeof plugin.fiberPhase === 'string' ? plugin.fiberPhase : '',
          diagnostic: typeof plugin.diagnostic === 'string' ? plugin.diagnostic : '',
          // 只读条目（受管理/不可寻址）不能让手机改，交换开会失败。
          readOnlyReason: typeof plugin.readOnlyReason === 'string' ? plugin.readOnlyReason : '',
        })
      }
    } catch { /* 读不到就当作全部启用 */ }
  }

  for (const bundle of Array.isArray(bundles) ? bundles : []) {
    const moduleName = typeof bundle?.name === 'string' ? bundle.name : ''
    if (!moduleName) continue
    // DSH 自带的包不列（和桌面端面板一致）
    if (moduleName.startsWith('@deepseek-ai/') || moduleName.startsWith('cordis:')) continue

    const dir = resolvePackageDir(moduleName)
    if (dir === null) continue

    const texts = readPluginTexts(dir, acceptLanguage)
    let mobilePath = ''
    try {
      const pkg = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8'))
      const candidate = pkg?.dsh?.mobile?.path
      if (typeof candidate === 'string' && candidate.startsWith('/')) mobilePath = candidate
    } catch { /* 没有声明就没有打开按钮 */ }

    out.push({
      module: moduleName,
      title: texts.title || moduleName,
      version: typeof bundle.version === 'string' ? bundle.version : '',
      description: texts.description,
      // 关键：listBundles 会列出「装了但没启用」的 bundle（此时它不在 listPlugins 里）。
      // 查不到状态 = 这个条目根本没被 Loader 加载 = 未启用。
      // 之前写 `?? true`，把「查不到」当成「启用」，于是列表上所有插件全显示开着。
      enabled: states.get(moduleName)?.enabled ?? false,
      fiberPhase: states.get(moduleName)?.fiberPhase ?? '',
      diagnostic: states.get(moduleName)?.diagnostic ?? '',
      readOnlyReason: states.get(moduleName)?.readOnlyReason ?? '',
      mobilePath,
    })
  }
  return out
}

/**
 * 挂载插件移动端聚合路由。
 *
 * 单独成一个函数、由 apply 用 `ctx.inject(['pluginManager'])` 挂载：
 * `pluginManager` 不可用时只是这个能力不生效，**不能连累主插件**
 * （PIN、配对、代理都在这个插件里）。
 */
export function registerPluginAggregator(ctx) {
  const webServer = ctx?.webServer
  const pluginManager = ctx?.pluginManager
  if (!webServer || typeof webServer.register !== 'function') return () => {}

  return webServer.register({
    kind: 'prefix',
    path: PLUGIN_CHANNEL,
    // DSH 0.2.3+ 默认要求 auth: 'required'；本通道供 iOS WebView 通过自带短期 token (?mt=) 访问，
    // 端点内部自行做限流与 token 校验。
    auth: 'anonymous',
    handler: async (req, res) => {
      const url = new URL(req.url ?? '/', 'http://127.0.0.1')
      const sendJson = (status, payload) => {
        res.writeHead(status, {
          'content-type': 'application/json; charset=utf-8',
          'cache-control': 'no-store',
        })
        res.end(JSON.stringify(payload))
      }

      // ① 换 token：**不做 Host 校验**，靠限流（见 allowMobileMint 的注释）
      if (url.pathname === `${PLUGIN_CHANNEL}/token`) {
        if (req.method !== 'POST') {
          sendJson(405, { ok: false, error: 'method not allowed' })
          return
        }
        if (!allowMobileMint(req)) {
          sendJson(429, { ok: false, error: '请求太频繁，请稍后再试' })
          return
        }
        sendJson(200, {
          token: mintMobileToken(),
          expiresIn: Math.round(MOBILE_TOKEN_TTL_MS / 1000),
        })
        return
      }

      // ② 其余端点只认本插件签发的 token（WebView 带不上 cookie）
      const token = url.searchParams.get('mt')
      if (!mobileTokenValid(token)) {
        sendJson(401, { ok: false, error: '请从 DSH Pocket App 内打开' })
        return
      }

      if (url.pathname === `${PLUGIN_CHANNEL}/list`) {
        const { plugins, invalid } = await readMobileManifests(pluginManager)
        sendJson(200, { version: MOBILE_PROTOCOL_VERSION, plugins, invalid })
        return
      }

      // ③ 原生列表用：全部已装插件（含 enabled），不只是声明了 mobile 的
      if (url.pathname === `${PLUGIN_CHANNEL}/installed`) {
        const plugins = await readInstalledPlugins(pluginManager, req.headers['accept-language'])
        sendJson(200, { version: MOBILE_PROTOCOL_VERSION, plugins })
        return
      }

      // ④ 开关插件。这是**写操作**，所以只在严格校验过 token 之后才走到这里。
      if (url.pathname === `${PLUGIN_CHANNEL}/toggle`) {
        if (req.method !== 'POST') {
          sendJson(405, { ok: false, error: 'method not allowed' })
          return
        }
        let payload = {}
        try {
          // readBody 内部已经 JSON.parse 过了，这里再解析一次会对「对象」调 JSON.parse
          // → 抛错 → 一律返回 bad body。开关因此**永远失败**（App 收到 400 就回滚）。
          payload = (await readBody(req)) ?? {}
        } catch {
          sendJson(400, { ok: false, error: 'bad body' })
          return
        }
        const name = typeof payload.name === 'string' ? payload.name : ''
        const enabled = payload.enabled === true
        if (!name) {
          sendJson(400, { ok: false, error: 'missing name' })
          return
        }
        // **不能关自己**：这个插件就是手机的连接通道（3091 代理 + PIN），
        // 关掉之后 App 直接失联，连把它开回来的入口都没有。
        if (name === 'dsh-pocket-ios' && !enabled) {
          sendJson(409, { ok: false, error: '不能关闭 dsh-pocket-ios 自身：它是手机连接的通道' })
          return
        }
        try {
          let entryId = ''
          if (typeof pluginManager?.listPlugins === 'function') {
            const list = await pluginManager.listPlugins()
            for (const plugin of Array.isArray(list) ? list : []) {
              const moduleName = plugin?.moduleName || plugin?.name
              if (moduleName === name && typeof plugin.entryId === 'string') {
                entryId = plugin.entryId
                break
              }
            }
          }
          // 两种条目要分开处理：
          //   ① 已加载 → 有 entryId，用 setPluginEnabled（条目级）
          //   ② 未加载 → 它所属的 bundle 没被选中，setPluginEnabled 会抛 unknown-plugin，
          //      必须用 setBundleEnabled（bundle 级，会顺手 publish + reload）
          let result
          if (entryId) {
            result = await pluginManager.setPluginEnabled(entryId, enabled)
          } else if (typeof pluginManager.setBundleEnabled === 'function') {
            result = await pluginManager.setBundleEnabled(name, enabled)
          } else {
            sendJson(400, { ok: false, error: '这个插件需要先在电脑端启用' })
            return
          }
          const application = typeof result?.application === 'string' ? result.application : ''
          const restartReason = typeof result?.restartReason === 'string' ? result.restartReason : ''
          const failed = application === 'failed' || application === 'cancelled' || result?.error != null
          sendJson(failed ? 500 : 200, {
            ok: !failed,
            module: name,
            enabled,
            application,
            restartReason,
            // 给 App 一句能直接显示的话（空 = 立即生效，不用提示）
            note: application === 'restart-required'
              ? '已保存，重启 DSH 后生效'
              : application === 'overridden'
                ? '被更高优先级的配置覆盖，未生效'
                : application === 'failed'
                  // 带上具体原因：ManagementError 里是 code + detail 之类，别只报「切换失败」。
                  ? String(result?.error?.message ?? result?.error?.code ?? result?.error ?? '切换失败')
                  : '',
          })
        } catch (error) {
          sendJson(500, { ok: false, error: String(error?.message ?? error) })
        }
        return
      }
      sendJson(404, { ok: false, error: 'not found' })
    },
  })
}

/**
 * 长期设备凭证。
 *
 * 为什么需要：DSH 的 dsh-auth cookie 是 **session 级**的，DSH 一重启就失效，
 * 用户就得重新扫码。设备凭证存在电脑上（不含密码），App 存一份在 Keychain，
 * cookie 失效时用它换新的——除非用户主动撤销设备，否则不必再扫。
 *
 * 存储：~/.dsh/dsh-pocket-ios/devices.json
 *   { "<token>": { name, createdAt, lastUsedAt } }
 * token 是 32 字节随机串，只在本机文件与用户 Keychain 里，不上传任何地方。
 */
const DEVICE_FILE = join(LOG_DIR, 'devices.json')

/**
 * 把 User-Agent 归一化成「设备家族」。
 *
 * 为什么不能直接用整个 UA 当设备名：UA 里带 App 的 build 号
 * （`DSHPocket/14`），每次装新版本 UA 就变一次，于是同一台手机被记成
 * 一台新设备。实测一台 iPhone 攒出了 9 条记录，设备管理面板彻底失真。
 *
 * 归一化只保留「谁 + 哪个平台」，用它做匹配键，装多少个版本都是同一台。
 * 真要精确到安装实例，得让客户端带一个持久化的设备 id（另议）。
 */
function deviceFamily(userAgent) {
  const ua = String(userAgent ?? '')
  if (/DSHPocket/i.test(ua)) return 'dshpocket-ios'
  if (/\bcurl\b|\bwget\b/i.test(ua)) return 'cli'
  if (/node|python|go-http|axios/i.test(ua)) return 'script'
  if (/iPhone|iPad|iPod/i.test(ua)) return 'safari-ios'
  if (/Macintosh/i.test(ua)) return 'safari-mac'
  // 认不出来就取第一段，至少别把整条 UA 当键
  return (ua.split(/[\s/]/)[0] || 'unknown').toLowerCase().slice(0, 32)
}

/** 家族 → 面板上显示的名字 */
function deviceFamilyLabel(family) {
  switch (family) {
    case 'dshpocket-ios': return 'iPhone（DSH Pocket）'
    case 'safari-ios': return 'Safari（iPhone）'
    case 'safari-mac': return 'Safari（Mac）'
    case 'cli': return '命令行 / curl'
    case 'script': return '脚本'
    default: return family
  }
}
let devicesCache = null

/**
 * 把请求来源 IP 解析成 tailnet 身份。
 *
 * 为什么需要：同一 tailnet 内是同一个账号的设备，互发消息不该再走
 * 「配对码」——配对码本质是给「不可信的陌生链路」用的，而 tailnet 已经
 * 由 Tailscale 做过设备与账号认证，再要一次是多余的，而且会过期。
 *
 * 判定必须严格：源 IP 落在 100.64.0.0/10，且 whois 出来的 UserID
 * 与本机的 UserID 相同。只认 IP 前缀是不够的——同 tailnet 但不同用户
 * 的机器也在这个网段里。
 */
const TAILNET_CIDR_PREFIX = /^(100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.)/

function stripV4Mapped(addr) {
  return String(addr ?? '').replace(/^::ffff:/, '')
}

async function localTailnetUserId() {
  try {
    const json = JSON.parse(await tailscale(['status', '--json']))
    const id = json?.Self?.UserID
    return id == null ? null : String(id)
  } catch {
    return null
  }
}

/** 返回 { trusted, userId, login, via, reason } */
async function tailnetIdentity(req) {
  const remote = stripV4Mapped(req.socket?.remoteAddress)

  // 路径 A：经 tailscale serve 转发。它会把身份写进请求头，而 remote 变成回环。
  // 只信任「remote 是回环 + 有 tailscale-user-login」的组合：
  // 外部客户端连不到 127.0.0.1，所以伪造不了这个头。
  if (remote === '127.0.0.1' || remote === '::1' || remote === 'localhost') {
    const login = String(req.headers['tailscale-user-login'] ?? '').trim()
    if (login) {
      const self = await localTailnetIdentity()
      if (self && self.login && login.toLowerCase() !== self.login.toLowerCase()) {
        return { trusted: false, userId: null, login, via: 'serve', reason: 'different-user' }
      }
      return { trusted: true, userId: self?.userId ?? null, login, via: 'serve', reason: null }
    }
    return { trusted: false, userId: null, login: null, via: 'serve', reason: 'serve-no-identity' }
  }

  // 路径 B：直连 tailnet IP（没有经过 serve）。用 whois 查身份。
  if (!TAILNET_CIDR_PREFIX.test(remote)) {
    return { trusted: false, userId: null, login: null, via: 'direct', reason: 'not-tailnet' }
  }
  const selfUserId = await localTailnetUserId()
  if (!selfUserId) return { trusted: false, userId: null, login: null, via: 'whois', reason: 'tailscale-unavailable' }
  try {
    const out = await tailscale(['whois', remote])
    const userSection = out.split(/\n(?=\S)/).find((chunk) => /^User:/.test(chunk)) ?? ''
    const idMatch = userSection.match(/ID:\s*(\d+)/)
    const nameMatch = userSection.match(/Name:\s*(\S+)/)
    const userId = idMatch ? idMatch[1] : null
    const login = nameMatch ? nameMatch[1] : null
    if (!userId) return { trusted: false, userId: null, login, via: 'whois', reason: 'whois-no-user' }
    if (userId !== selfUserId) return { trusted: false, userId, login, via: 'whois', reason: 'different-user' }
    return { trusted: true, userId, login, via: 'whois', reason: null }
  } catch {
    return { trusted: false, userId: null, login: null, via: 'whois', reason: 'whois-failed' }
  }
}

/** 本机的 tailnet 账号（登录名 + 用户 ID），用于比对。 */
async function localTailnetIdentity() {
  try {
    const json = JSON.parse(await tailscale(['status', '--json']))
    const userId = json?.Self?.UserID
    const users = json?.User ?? {}
    const login = userId != null ? users?.[String(userId)]?.LoginName ?? null : null
    return { userId: userId == null ? null : String(userId), login }
  } catch {
    return null
  }
}

async function readDevices() {
  if (devicesCache) return devicesCache
  try {
    devicesCache = JSON.parse(await readFile(DEVICE_FILE, 'utf8'))
    if (!devicesCache || typeof devicesCache !== 'object') devicesCache = {}
  } catch {
    devicesCache = {}
  }
  return devicesCache
}

async function saveDevices(map) {
  devicesCache = map
  await mkdir(LOG_DIR, { recursive: true })
  await writeFile(DEVICE_FILE, JSON.stringify(map, null, 2), { mode: 0o600 })
}

function newDeviceToken() {
  return randomBytes(32).toString('base64url')
}

/**
 * 签发（或复用）长期设备凭证，返回 Set-Cookie 的值。
 *
 * 为什么要抽出来：pair 和 login 都应该能换到这张票。
 * 只给 pair 发的话，用「手动输入密码」连上的用户永远拿不到设备凭证，
 * 于是 DSH 一重启就退化成空密码登录（2026-11-26 实测）。
 */
async function issueDeviceCookie(req) {
  const devices = await readDevices()
  // 按「设备家族」复用，不再按整条 UA（UA 带 build 号，升一次版本就成了新设备）。
  const userAgent = String(req.headers['user-agent'] ?? 'iOS')
  const family = deviceFamily(userAgent)
  const deviceName = userAgent.slice(0, 80)
  let existing = Object.keys(devices).find(
    (key) => (devices[key]?.family ?? deviceFamily(devices[key]?.name)) === family
  )
  if (!existing) {
    existing = newDeviceToken()
    devices[existing] = { name: deviceName, family, createdAt: Date.now(), lastUsedAt: Date.now() }
  } else {
    devices[existing].lastUsedAt = Date.now()
    devices[existing].name = deviceName
    devices[existing].family = family
  }
  await saveDevices(devices)
  return `dsh-pocket-device=${encodeURIComponent(existing)}; Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax`
}

/** 从请求里取设备凭证：优先 header，其次 cookie（可选禁用 query 参数）。 */
function deviceTokenFrom(req, urlObject, { allowQuery = true } = {}) {
  const header = String(req.headers['x-dsh-pocket-device'] ?? '').trim()
  if (header) return header
  const cookie = String(req.headers.cookie ?? '')
  const match = cookie.match(/(?:^|;\s*)dsh-pocket-device=([^;]+)/)
  if (match) {
    try {
      return decodeURIComponent(match[1])
    } catch {
      return ''
    }
  }
  if (!allowQuery) return ''
  return String(urlObject?.searchParams?.get('device') ?? '').trim()
}
async function logLine(line) {
  try {
    await mkdir(LOG_DIR, { recursive: true })
    const file = join(LOG_DIR, 'tailscale.log')
    // 轮转：单文件超过上限就切，保留最近几份。
    // 背景：这份日志曾涨到 41 MB / 70 万行（一次循环刷写），没有轮转会一直长。
    try {
      const { size } = await stat(file)
      if (shouldRotate(size)) {
        for (const step of rotatePlan(file)) {
          try { await rename(step.from, step.to) } catch { /* 不存在就跳过 */ }
        }
        try { await rm(expiredPath(file), { force: true }) } catch { /* 无所谓 */ }
      }
    } catch { /* 文件还不存在 */ }
    await appendFile(file, `${new Date().toISOString()} ${line}\n`)
  } catch { /* 日志失败不影响主流程 */ }
}

async function tailscale(args) {
  try {
    // macOS launchd 启动 DSH 时环境缺 SHLVL，Tailscale.app CLI 会报 error 3，需补默认 SHLVL=1。
    const { stdout } = await execFileP(TAILSCALE_BIN, args, {
      timeout: 8000,
      maxBuffer: 1 << 20,
      env: tailscaleChildEnv(),
    })
    return stdout
  } catch (error) {
    // 失败时必须留下可诊断的字段：超时/被杀时 code 为空，
    // 只看 "Command failed" 根本分不清是「Tailscale 起不来」还是「参数错了」。
    const detail = [
      `code=${error?.code ?? '-'}`,
      `signal=${error?.signal ?? '-'}`,
      `killed=${error?.killed ?? '-'}`,
      `timeout=${error?.killed && !error?.signal ? 'yes' : 'no'}`
    ].join(' ')
    const stderr = String(error?.stderr ?? '').trim().slice(0, 300)
    await logLine(`exec ${args.join(' ')} failed: ${detail} ${error?.message ?? error}${stderr ? ` | stderr: ${stderr}` : ''}`)
    throw error
  }
}

/**
 * 确保 `tailscale serve` 已把本插件的稳定入口发布到 tailnet。
 *
 * 端口拓扑（2026-12-12 实测核对，别再搞混）：
 *   - DSH web：`ctx.webServer.port`，动态、只监听 127.0.0.1（本机曾为 49423）
 *   - 本插件稳定代理：`proxyPort`，监听 0.0.0.0，端口持久化在 proxy-port
 *   - tailscale serve：必须指向 **稳定代理端口**（proxyPort）
 *
 * 为什么不能指 ctx.webServer.port：那是宿主每次启动重新分配的端口，
 * 而且只监听回环；serve 指过去会在下次重启后变成「域名指向死端口」。
 * 稳定代理的存在意义就是让 serve 有一个不变的落点。
 *
 * 手机要通过 `https://<机器>.xxx.ts.net` 访问，而 `tailscale serve` 就是把
 * `127.0.0.1:3091` 暴露出去的那一步。以前让用户自己开终端敲，但
 * 「扫码即连、不折腾」是这个产品的卖点，这一步应该由插件做掉。
 *
 * 不需要 sudo：`tailscale serve` 是用户级配置（--bg = 后台常驻）。
 */
/**
 * 确保 `tailscale serve` 把插件入口发布到 tailnet。
 *
 * 不再给 `port` 默认值：默认值会和实际端口形成第二个「事实副本」，
 * 一旦两边不同步就会把 serve 指到没人监听的端口（2026-11-24 发现：
 * 调用方写死 3091，设了 DSH_POCKET_IOS_PROXY_PORT 也不生效）。
 * 现在漏传会直接变成 undefined 并在日志里立刻暴露。
 */
async function ensureTailscaleServe(port) {
  // ① 只有「地址存在且指向当前端口」才复用。
  //
  // 以前只判断有没有地址：端口从 3091 回落到 3092 后，serve 仍指向 3091，
  // 二维码里的地址连不到插件，App 报「二维码已过期」（2026-11-25 实锤）。
  try {
    const out = await tailscale(['serve', 'status'])
    const parsed = parseServeStatus(out)
    if (parsed.url && !needsRepoint(parsed, port)) {
      await logLine(`serve 已就绪: ${parsed.url}（端口 ${parsed.port}）`)
      return { ok: true, url: parsed.url, reused: true }
    }
    if (parsed.url) {
      await logLine(`serve 指向 ${parsed.port}，当前端口是 ${port}，重新指向`)
      // 先 reset 再 --bg：已存在的 443 配置会让 --bg 变成「追加」，
      // 表现为「命令执行成功但地址没变」（2026-11-28 排查确认）。
      try {
        await tailscale(['serve', 'reset'])
        await logLine(`serve 已 reset（原指向 ${parsed.port}）`)
      } catch (error) {
        await logLine(`serve reset 失败（继续尝试 --bg）: ${error?.message ?? error}`)
      }
    }
  } catch (error) {
    await logLine(`serve status 读取失败: ${error?.message ?? error}`)
  }

  // ② 执行 --bg；失败通常是「没登录」或「HTTPS 证书没开」
  try {
    await tailscale(['serve', '--bg', String(port)])
    await logLine(`serve --bg ${port} 已执行`)
  } catch (error) {
    const msg = String(error?.stderr ?? error?.message ?? error)
    await logLine(`serve --bg ${port} 失败: ${msg}`)
    let hint = msg
    if (/not logged in|logged out|no state/i.test(msg)) hint = 'Tailscale 未登录：先在电脑上打开 Tailscale 登录账号'
    else if (/certificate|https/i.test(msg)) hint = 'Tailscale 后台没开 HTTPS Certificates：去 admin 后台 DNS 页开启'
    return { ok: false, error: hint }
  }

  // ③ 轮询确认（证书签发通常 1-3 秒）
    for (let i = 0; i < 10; i++) {
      await new Promise((r) => setTimeout(r, 300))
    try {
      const out = await tailscale(['serve', 'status'])
      const match = out.match(/https:\/\/[^\s)]+/)
      if (match) {
        const url = match[0].replace(/\/$/, '')
        await logLine(`serve 确认就绪: ${url}`)
        return { ok: true, url }
      }
    } catch { /* 下一轮 */ }
  }
  return { ok: false, error: 'serve 已执行但没拿到 HTTPS 地址，证书可能还在签发，稍后重试' }
}

// serve 对齐失败后的重试调度。
// 为什么需要：证书签发经常超过 ensureTailscaleServe 内部 3 秒的轮询窗口，
// 函数会返回「稍后重试」，但之前没有任何地方真的安排重试 —— serve 就永久停在
// 旧状态，用户表现为「重启后 App 一直连不上」（2026-11-28 实测）。
const SERVE_RETRY_DELAYS = [3000, 8000, 20000, 45000, 90000]
let serveRetryTimer = null
let serveRetryAttempt = 0

function scheduleServeRetry(port, reason) {
  if (serveRetryTimer) return
  if (serveRetryAttempt >= SERVE_RETRY_DELAYS.length) {
    void logLine(`serve 重试次数用尽（${serveRetryAttempt} 次），放弃；下次 DSH 启动时会再试`)
    return
  }
  const delay = SERVE_RETRY_DELAYS[serveRetryAttempt]
  serveRetryAttempt += 1
  void logLine(`serve 对齐失败（${reason}），${Math.round(delay / 1000)}s 后重试（第 ${serveRetryAttempt} 次）`)
  serveRetryTimer = setTimeout(() => {
    serveRetryTimer = null
    void (async () => {
      try {
        const result = await ensureTailscaleServe(port)
        if (result.ok) {
          serveRetryAttempt = 0
          await logLine(`serve 重试成功: ${result.url}`)
        } else {
          scheduleServeRetry(port, result.error)
        }
      } catch (error) {
        await logLine(`serve 重试异常: ${error?.message ?? error}`)
        scheduleServeRetry(port, error?.message ?? String(error))
      }
    })()
  }, delay)
  if (typeof serveRetryTimer?.unref === 'function') serveRetryTimer.unref()
}

function cancelServeRetry() {
  if (serveRetryTimer) {
    clearTimeout(serveRetryTimer)
    serveRetryTimer = null
  }
  serveRetryAttempt = 0
}

const PIN_FILE = join(LOG_DIR, 'pin')

/** 登录失败限流器（纯逻辑在 pin-policy.js，便于单测）。 */
const loginLimiter = createLoginLimiter()

/** 读取（或首次生成）本插件自己的访问密码，不依赖 dsh-pocket。 */
const PIN_PATTERN = /^[A-Za-z0-9]{8,64}$/

/** 写入访问密码（自定义或随机刷新）；返回写入后的状态。 */
async function setPin(nextPin) {
  await mkdir(LOG_DIR, { recursive: true })
  await writeFile(PIN_FILE, nextPin, { mode: 0o600 })
}

async function readPin() {
  try {
    const existing = (await readFile(PIN_FILE, 'utf8')).trim()
    if (/^[A-Za-z0-9]{8,64}$/.test(existing)) return existing
  } catch { /* 首次运行：下面生成 */ }
  const pin = randomPin()
  try {
    await mkdir(LOG_DIR, { recursive: true })
    await writeFile(PIN_FILE, pin, { mode: 0o600 })
  } catch { /* 写失败仍返回内存值 */ }
  return pin
}

/** 读取配置文件里的 Tailscale 地址（DSH 宿主进程往往访问不到 Tailscale GUI 的 IPC，
 *  CLI 探测会报 "The Tailscale GUI failed to start"，因此配置文件是首选的可靠来源）。
 * 文件：~/.dsh/dsh-pocket-ios/tailscale.json，内容 {"url":"https://<机器>.<tailnet>.ts.net"}
 */
async function readConfiguredUrl() {
  try {
    const raw = await readFile(join(LOG_DIR, 'tailscale.json'), 'utf8')
    const parsed = JSON.parse(raw)
    const url = typeof parsed?.url === 'string' ? parsed.url.trim().replace(/\/$/, '') : ''
    if (/^https:\/\//.test(url)) return url
  } catch { /* 没有配置文件时回退到 CLI */ }
  return null
}

/** 供 RPC 与单测使用：返回 Tailscale 连接信息与带访问密码的二维码。 */
/** 三种连接方式。默认 Tailscale。 */
// 顺序即门槛从低到高：Cloudflare（手机零安装）→ Tailscale（需账号）→ EasyTier（需海外 App + 付费）
/// serve 核对节流：Tailscale CLI 故障时单次要 8 秒，不能每个状态查询都做。
const SERVE_CHECK_INTERVAL_MS = 60_000
const serveCheckState = { at: 0 }

// —— 插件自身更新提示 ——
// 只提示、不自动装：改用户 profile 的依赖风险太高，失败也没法回滚。
const UPDATE_REGISTRY_URL = 'https://registry.npmjs.org/dsh-pocket-ios/latest'
const UPDATE_OK_CACHE_MS = 6 * 60 * 60 * 1000
const UPDATE_FAIL_CACHE_MS = 10 * 60 * 1000
let updateCache = { at: 0, value: null }

async function readPluginVersion() {
  try {
    const raw = await readFile(new URL('../package.json', import.meta.url), 'utf8')
    return JSON.parse(raw).version ?? null
  } catch {
    return null
  }
}

/** 面板用的更新状态。离线/超时/解析失败都静默返回，不影响面板其它部分。 */
async function pluginUpdateStatus() {
  const current = await readPluginVersion()
  const now = Date.now()
  if (updateCache.value) {
    const ttl = updateCache.value.latest ? UPDATE_OK_CACHE_MS : UPDATE_FAIL_CACHE_MS
    if (now - updateCache.at < ttl) return { ...updateCache.value, current }
  }
  let latest = null
  try {
    const controller = new AbortController()
    const timer = setTimeout(() => controller.abort(), 4000)
    const response = await fetch(UPDATE_REGISTRY_URL, {
      signal: controller.signal,
      headers: { accept: 'application/json' }
    })
    clearTimeout(timer)
    if (response.ok) {
      const json = await response.json()
      latest = typeof json.version === 'string' ? json.version : null
    }
  } catch {
    // 离线、被代理拦截、超时：不提示就好
  }
  const value = { current, latest, updateAvailable: Boolean(latest && current && isNewer(latest, current)) }
  updateCache = { at: now, value }
  return value
}

const MODES = ['relay', 'lan', 'tailscale', 'cloudflare', 'easytier']
const MODE_LABELS = {
  cloudflare: 'Cloudflare',
  lan: '局域网',
  tailscale: 'Tailscale',
  easytier: 'EasyTier',
  relay: 'Pocket 中继 (E2EE)',
}

/** E2EE WebSocket Relay client (lazy singleton; active when mode === 'relay'). */
let relayClient = null
let relayConfigCache = null

function relayConfigFile() {
  return join(LOG_DIR, 'relay.json')
}

async function readOrCreateRelayConfig() {
  if (relayConfigCache) return relayConfigCache
  const file = relayConfigFile()
  try {
    const raw = await readFile(file, 'utf8')
    const parsed = JSON.parse(raw)
    if (parsed?.roomId && parsed?.token && parsed?.key) {
      const normalized = {
        relayUrl: normalizeRelayBaseURL(parsed.relayUrl || DEFAULT_RELAY_URL) || DEFAULT_RELAY_URL,
        roomId: String(parsed.roomId),
        token: String(parsed.token),
        key: String(parsed.key),
      }
      relayConfigCache = normalized
      return normalized
    }
  } catch { /* not created yet */ }
  const created = generateRelayCredentials({ relayUrl: DEFAULT_RELAY_URL })
  relayConfigCache = created
  try {
    await mkdir(LOG_DIR, { recursive: true })
    await writeFile(file, JSON.stringify(created, null, 2), { mode: 0o600 })
  } catch { /* ignore write failure */ }
  return created
}

async function saveRelayConfig(next) {
  relayConfigCache = next
  await mkdir(LOG_DIR, { recursive: true })
  await writeFile(relayConfigFile(), JSON.stringify(next, null, 2), { mode: 0o600 })
}

let activeHostContext = null

async function resolveFreshRelayAuthCookie(localBaseUrl) {
  if (!activeHostContext || !localBaseUrl) return null
  const authUrl = resolveAuthenticatedUrl({
    ctx: activeHostContext.ctx,
    webServer: activeHostContext.webServer,
    connection: activeHostContext.getAuthConnection(),
    baseUrl: `${localBaseUrl}/`,
  })
  if (!authUrl) return null

  let current = authUrl
  for (let hop = 0; hop < 3; hop += 1) {
    let parsed
    try {
      parsed = new URL(current)
    } catch {
      return null
    }
    if (parsed.hostname !== '127.0.0.1' && parsed.hostname !== 'localhost') return null

    const res = await new Promise((resolve) => {
      const req = httpRequest(parsed, { method: 'GET', timeout: 5000 }, (incoming) => {
        incoming.resume()
        resolve({ status: incoming.statusCode ?? 0, headers: incoming.headers })
      })
      req.on('timeout', () => { req.destroy(); resolve(null) })
      req.on('error', () => resolve(null))
      req.end()
    })
    if (!res) return null

    const rawSetCookies = res.headers['set-cookie']
    const cookieList = Array.isArray(rawSetCookies) ? rawSetCookies : (rawSetCookies ? [rawSetCookies] : [])
    for (const line of cookieList) {
      const match = String(line).match(/^(dsh-auth[^=]*=[^;]+)/i)
      if (match) return match[1]
    }

    const location = res.headers.location
    if (res.status >= 300 && res.status < 400 && location) {
      current = new URL(String(location), parsed).toString()
      continue
    }
    break
  }
  return null
}

async function ensureRelayClient(port) {
  const cfg = await readOrCreateRelayConfig()
  const localBaseUrl = `http://127.0.0.1:${port}`
  if (relayClient) {
    const st = relayClient.status()
    if (st.relayUrl === cfg.relayUrl && st.roomId === cfg.roomId) {
      relayClient.start()
      return relayClient
    }
    relayClient.stop()
    relayClient = null
  }
  relayClient = createRelayClient({
    relayUrl: cfg.relayUrl,
    roomId: cfg.roomId,
    token: cfg.token,
    key: cfg.key,
    localBaseUrl,
    resolveFreshAuthCookie: () => resolveFreshRelayAuthCookie(localBaseUrl),
    log: (msg) => void logLine(msg),
  })
  relayClient.start()
  return relayClient
}

/** 当前选中的模式（进程内）。持久化见 readMode/saveMode。 */
let currentMode = 'lan'
/** Cloudflare quick 隧道（懒创建；同一时刻只跑一个）。 */
let cloudflareTunnel = null

/**
 * 切走 Cloudflare 后不立刻停隧道，留一段宽限期。
 *
 * 原因：quick 隧道是一次性的，切走就销毁，切回来要重新注册（约 4 秒）且地址会变，
 * 二维码必须重扫。家里/外面来回切时会很烦。留 10 分钟，期间切回直接复用。
 */
const CLOUDFLARE_IDLE_STOP_MS = 10 * 60 * 1000
let cloudflareStopTimer = null

function cancelCloudflareStop() {
  if (cloudflareStopTimer) {
    clearTimeout(cloudflareStopTimer)
    cloudflareStopTimer = null
  }
}

/** 安排「空闲一段时间后停掉隧道」；期间切回来会被 cancel。 */
function scheduleCloudflareStop(reason) {
  cancelCloudflareStop()
  cloudflareStopTimer = setTimeout(async () => {
    cloudflareStopTimer = null
    try {
      await cloudflareTunnel?.stop()
      await logLine(`cloudflare 空闲 ${CLOUDFLARE_IDLE_STOP_MS / 60000} 分钟，已停止（${reason}）`)
    } catch (error) {
      await logLine(`cloudflare 空闲停止失败: ${error?.message ?? error}`)
    }
  }, CLOUDFLARE_IDLE_STOP_MS)
  cloudflareStopTimer.unref?.()
}
/** dsh web 的监听端口，apply() 里赋值；modeStatus 用它起隧道。 */
let dshWebPortRef = null

/**
 * EasyTier 的网络名/密钥：首次生成后持久化，保证电脑和手机用同一套。
 * 换掉它们等于换了网络，手机那边的配置就失效了。
 */
async function readOrCreateEasyTierNetwork() {
  const file = join(LOG_DIR, 'easytier-network.json')
  try {
    const raw = await readFile(file, 'utf8')
    const parsed = JSON.parse(raw)
    if (parsed?.networkName && parsed?.networkSecret) return parsed
  } catch { /* 没存过 */ }
  const created = randomNetwork()
  try {
    await mkdir(LOG_DIR, { recursive: true })
    await writeFile(file, JSON.stringify(created), 'utf8')
  } catch { /* 存不了不影响本次 */ }
  return created
}

function modeFile() {
  return join(LOG_DIR, 'mode.json')
}

async function readMode() {
  try {
    const raw = await readFile(modeFile(), 'utf8')
    const value = JSON.parse(raw)?.mode
    if (MODES.includes(value)) return value
  } catch { /* 没存过 */ }
  // 默认 Cloudflare：手机端零安装，是唯一"扫码即连、什么都不用装"的方式
  return 'lan'
}

async function readModeFile() {
  try { return JSON.parse(await readFile(modeFile(), 'utf8')) ?? {} } catch { return {} }
}

async function writeModeFile(next) {
  try {
    await mkdir(LOG_DIR, { recursive: true })
    await writeFile(modeFile(), JSON.stringify(next, null, 2), 'utf8')
  } catch { /* 存不了不影响本次使用 */ }
}

async function saveMode(mode) {
  // 合并而不是覆盖：原来的 `{ mode }` 会把命名隧道配置与中继常开开关一起抹掉
  await writeModeFile(mergeModeConfig(await readModeFile(), { mode }))
}

async function readRelayAlwaysOn() {
  return resolveRelayAlwaysOn(await readModeFile())
}

async function saveRelayAlwaysOn(enabled) {
  await writeModeFile(mergeModeConfig(await readModeFile(), { relayAlwaysOn: Boolean(enabled) }))
}

async function reconcileRelayStandby({ mode = currentMode, port = proxyPort, relayAlwaysOn } = {}) {
  const keepRunning = shouldKeepRelayRunning({ mode, relayAlwaysOn })
  if (keepRunning) {
    if (port) return ensureRelayClient(port)
    return relayClient
  }
  if (relayClient) {
    relayClient.stop()
  }
  return null
}

function buildRelaySummary({ relayAlwaysOn, cfg, client }) {
  const st = client ? client.status() : null
  const state = st
    ? (st.state === 'idle' ? (relayAlwaysOn ? 'connecting' : 'disabled') : st.state)
    : (relayAlwaysOn ? 'connecting' : 'disabled')
  return {
    alwaysOn: Boolean(relayAlwaysOn),
    running: Boolean(st && st.state !== 'idle'),
    state,
    relayUrl: st?.relayUrl ?? cfg?.relayUrl ?? DEFAULT_RELAY_URL,
    roomId: st?.roomId ?? cfg?.roomId ?? null,
    clientOnline: Boolean(st?.clientOnline),
    clientCount: Number(st?.clientCount ?? 0),
    error: st?.error ?? null,
  }
}

/** Cloudflare 隧道实例（端口取自 dsh web 的监听端口）。 */
/** 读取命名隧道配置（mode.json 的 cloudflare 字段）；无效时返回 null 并记日志。 */
async function readNamedConfig() {
  try {
    const raw = await readFile(modeFile(), 'utf8')
    const cf = JSON.parse(raw)?.cloudflare
    if (!cf || cf.mode !== 'named') return null
    const result = validateNamed(cf)
    if (!result.ok) {
      await logLine(`cloudflare named 配置无效：${result.reason}`)
      return null
    }
    return {
      hostname: cf.hostname,
      token: cf.token || '',
      external: Boolean(result.external),
      tunnelId: cf.tunnelId || '',
      credentialsFile: cf.credentialsFile || '',
      address: result.address,
      args: result.args,
    }
  } catch { return null }
}

function cloudflareFor(port, named = null) {
  // 配置变化（quick ↔ named、换域名或换 token）必须重建隧道，停掉旧进程避免孤儿。
  const key = named
    ? `named:${named.hostname}:${named.external ? 'ext' : (named.token ? 'tok:' + named.token.slice(-8) : named.tunnelId)}`
    : 'quick'
  if (!cloudflareTunnel || cloudflareTunnel.port !== port || cloudflareTunnel.key !== key) {
    if (cloudflareTunnel) {
      try { void cloudflareTunnel.stop() } catch { /* 忽略 */ }
    }
    cloudflareTunnel = new CloudflareTunnel({ port, named, log: (line) => void logLine(line) })
    cloudflareTunnel.key = key
  }
  return cloudflareTunnel
}

/**
 * 当前连接方式的统一状态视图（面板和 pair.create 共用）。
 *
 * 三种方式对外的形状一致：address / qr / state / error，面板只需要渲染一套 UI。
 * - tailscale: 固定域名（需先装 Tailscale 并登录）
 * - cloudflare: quick 隧道（每次启动地址都会变，所以实时生成）
 * - easytier: 暂未实现，返回 not-supported，面板据此显示「即将支持」
 *
 * @returns {Promise<{mode: string, label: string, address: string|null, qr: string|null,
 *   state: string, error: string|null, modes: {id: string, label: string}[]}>}
 */
/**
 * 面板用的连接总览。
 *
 * 分三块，正好对应界面上三组信息：
 * 1. 本机：当前走哪条路、地址是什么、是否就绪；
 * 2. 客户端：曾经接入过的设备，谁最近活跃（iOS 上会显示成「手机」）；
 * 3. 对端：其它 DSH 节点（即用于跨机器通信的 peer），从 peers.json 读。
 *    这一块没有 peer 时返回空数组，面板据此隐藏整段，不显示一个空标题。
 */
/**
 * 探测一个节点是否可达，只做 TCP 连接。
 *
 * 为什么不发 HTTP 请求：
 * - 对方要登录态，401 也算「在线」，可我们拿不到明文状态反而更绕；
 * - 这台机器装了代理，`fetch` 会读 HTTPS_PROXY 把请求劫走（实测过）；
 * - 而 tailscale serve 那条链上 http/1.1 会被 RST（也实测过）。
 * TCP 连接既绕开这三点，又正好回答「对方在不在」这个唯一的问题。
 */
/**
 * 「其它 DSH 节点」的存储。
 *
 * 为什么必须由用户填、不能写死：这个插件要发给别人用，每个人连的是自己的机器。
 * 包本身不带任何节点数据，默认是空数组——用户装上后看到「还没有添加」，
 * 而不是看到开发者的服务器。
 */
const PEERS_FILE = join(LOG_DIR, 'peers.json')
const PEERS_LIMIT = 20

async function readPeers() {
  try {
    const raw = await readFile(PEERS_FILE, 'utf8')
    const parsed = JSON.parse(raw)
    const list = Array.isArray(parsed) ? parsed : []
    return list
      .filter((item) => item && typeof item === 'object')
      .map((item) => ({
        id: String(item.id ?? ''),
        name: String(item.name ?? ''),
        address: String(item.address ?? ''),
        note: item.note ? String(item.note) : null,
      }))
      .filter((item) => item.id && item.address)
  } catch {
    // 文件不存在就是「用户还没加过」，不是错误。
    return []
  }
}

async function writePeers(list) {
  await mkdir(LOG_DIR, { recursive: true })
  await writeFile(PEERS_FILE, JSON.stringify(list, null, 2) + '\n', { mode: 0o600 })
}

/**
 * 校验并归一化一个节点。
 *
 * 只收 http/https：探测做的是 TCP 连接，但地址会被拼进 UI 和日志，
 * 放开其它协议只会带来无谓的解析分支。
 * 拒绝带用户名密码的 URL——那会把凭据写进 peers.json 明文。
 */
function normalizePeer(input) {
  const name = String(input?.name ?? '').trim().slice(0, 40)
  const raw = String(input?.address ?? '').trim()
  if (!raw) return { error: '请填写地址' }
  let url
  try {
    url = new URL(raw)
  } catch {
    return { error: '地址格式不对，需要像 https://host:8443 这样' }
  }
  if (url.protocol !== 'http:' && url.protocol !== 'https:') {
    return { error: '只支持 http / https' }
  }
  if (!url.hostname) return { error: '地址缺少主机名' }
  if (url.username || url.password) return { error: '地址里不要带账号密码' }
  const address = `${url.protocol}//${url.host}`
  return {
    peer: {
      id: `${url.host}`,
      name: name || url.host,
      address,
      note: null,
    },
  }
}

function probeTcp(address, timeoutMs = 2000) {
  return new Promise((resolve) => {
    let host = ''
    let port = 0
    try {
      const u = new URL(address)
      host = u.hostname
      port = Number(u.port) || (u.protocol === 'https:' ? 443 : 80)
    } catch {
      resolve({ online: false, rttMs: null, error: '地址无法解析' })
      return
    }
    const started = Date.now()
    const socket = net.connect({ host, port })
    let done = false
    const finish = (result) => {
      if (done) return
      done = true
      try { socket.destroy() } catch { /* 已关闭 */ }
      resolve(result)
    }
    socket.setTimeout(timeoutMs, () => finish({ online: false, rttMs: null, error: '超时' }))
    socket.once('connect', () => finish({ online: true, rttMs: Date.now() - started, error: null }))
    socket.once('error', (error) => finish({ online: false, rttMs: null, error: String(error?.code ?? error?.message ?? error) }))
  })
}

async function connectionOverview() {
  const status = await modeStatus()

  // 按「设备家族」聚合：一台 iPhone 装了 9 个版本也只显示一行。
  // 原始记录仍然各留一份（撤销单条时要能定位），这里只是展示层归并。
  let devices = []
  try {
    const raw = await readDevices()
    const byFamily = new Map()
    for (const [token, info] of Object.entries(raw)) {
      const family = info?.family ?? deviceFamily(info?.name)
      const lastUsedAt = Number(info?.lastUsedAt ?? 0)
      const prev = byFamily.get(family)
      if (!prev) {
        byFamily.set(family, { family, token, count: 1, lastUsedAt, createdAt: Number(info?.createdAt ?? 0) })
      } else {
        prev.count += 1
        if (lastUsedAt > prev.lastUsedAt) {
          prev.lastUsedAt = lastUsedAt
          prev.token = token
        }
      }
    }
    devices = [...byFamily.values()]
      .map((item) => ({
        token: `${String(item.token).slice(0, 6)}…`,
        full: item.token,
        family: item.family,
        name: deviceFamilyLabel(item.family),
        count: item.count,
        createdAt: item.createdAt,
        lastUsedAt: item.lastUsedAt,
      }))
      .sort((a, b) => b.lastUsedAt - a.lastUsedAt)
  } catch { /* 没有设备文件就是空列表 */ }

  const peers = await readPeers()

  // 并行探测，避免多个节点串行叠加超时（每个 2s，串行会很慢）。
  const probed = await Promise.all(peers.map(async (peer) => {
    if (!peer.address) return { ...peer, online: false, rttMs: null, probeError: '没有地址' }
    const r = await probeTcp(peer.address)
    return { ...peer, online: r.online, rttMs: r.rttMs, probeError: r.error }
  }))

  return {
    self: {
      mode: status.mode,
      label: status.label ?? MODE_LABELS[status.mode] ?? status.mode,
      state: status.state,
      address: status.address ?? null,
      error: status.error ?? null,
      pinSet: Boolean(status.pinSet),
      port: proxyPort,
      // 端口回落时面板要能提示「已自动改用」，而不是只显示「二维码不可用」。
      portFallback: proxyPortFallback,
      // 本机机器名：面板要能回答「你现在扫的是哪台」。
      // 手机端「主机」默认名和它对得上时，用户一眼就知道谁是谁。
      machine: osHostname(),
    },
    devices,
    peers: probed,
  }
}

async function modeStatus() {
  currentMode = await readMode()
  const modes = MODES.map((id) => ({ id, label: MODE_LABELS[id] }))
  // 访问密码与连接方式无关，所有分支都要带上。
  // 之前只在 tailscaleStatus 里返回，切到 modeStatus 后漏了 → 面板显示「—」（用户反馈）。
  const pin = await readPin()
  const modeFileData = await readModeFile()
  const relayAlwaysOn = resolveRelayAlwaysOn(modeFileData)
  let relayCfg = null
  if (shouldKeepRelayRunning({ mode: currentMode, relayAlwaysOn }) && proxyPort) {
    try {
      relayCfg = await readOrCreateRelayConfig()
      if (!relayClient || relayClient.status().state === 'idle') {
        await ensureRelayClient(proxyPort)
      }
    } catch (error) {
      await logLine(`relay standby ensure failed: ${error?.message ?? error}`)
    }
  } else if (relayConfigCache) {
    relayCfg = relayConfigCache
  }
  const relaySummary = buildRelaySummary({ relayAlwaysOn, cfg: relayCfg, client: relayClient })
  const base = {
    // 临时/固定两种地址都要可切换：把已保存的命名隧道配置一起返回，面板才能预填。
    cloudflare: pickCloudflareConfig(modeFileData.cloudflare),
    // 机器身份：App 用它把同一台机器的局域网/Tailscale/Cloudflare 地址归成一台。
    // 以前只在旧的 tailscaleStatus() 里返回，换到 modeStatus 后漏了 → App 拿不到机器名，
    // 每次新地址都建一台主机（2026-11-25 实测：同一台 Mac 出现 DSH 1/3/4）。
    machineName: osHostname(),
    relayAlwaysOn,
    relay: relaySummary,
    // 实例身份与端口：degraded 表示「请求端口被占用、已换端口」——必须让用户看见。
    instanceId: (() => {
      const state = currentInstance()
      if (!state) return null
      try {
        const requested = proxyPortFallback?.from ?? proxyPort
        if (state.actualPort !== proxyPort) {
          instanceState = recordInstancePort(instanceDir(), { requested, actual: proxyPort })
        }
        return instanceState?.id ?? state.id
      } catch { return state.id }
    })(),
    port: proxyPort,
    degraded: (() => { const state = currentInstance(); return state ? instanceIsDegraded(state) : false })(),
    degradedReason: (() => { const state = currentInstance(); return state ? instanceDegradedReason(state) : null })(),
    mode: currentMode,
    label: MODE_LABELS[currentMode],
    modes,
    pin,
    pinSet: Boolean(pin),
    version: await readPluginVersion(),
  }

  if (currentMode === 'cloudflare') {
    // 隧道必须指向**插件代理**（proxyPort），不能指向 dsh web 本体。
    // 指向本体时 Host 是隧道域名、不经过 forwardHeaders 的 loopback 改写，
    // 而 DSH 的 /api 只信任 loopback / trustedHosts：
    //   GET  /            → 200（首页不做 Host 校验）
    //   POST /api/...     → 403 forbidden（peer 不是 owner）
    // App 又把 403 映射成 invalidPin，于是用户看到「配对没成功」——
    // 明明 token 和服务端都正常（2026-11-15 在阿里云上抓到的就是这个）。
    const port = proxyPort
    if (!port) {
      return { ...base, address: null, qr: null, state: 'error', error: '拿不到 dsh web 端口' }
    }
    const named = await readNamedConfig()
    const tunnel = cloudflareFor(port, named)
    const snap = tunnel.status()

    // 外部自管固定域名：直接就绪返回二维码与固定地址。
    if (named && named.external) {
      const fixed = named.address
      const qr = await QRCode.toDataURL(fixed, { margin: 1, width: 360 })
      return { ...base, address: fixed, qr, state: 'ready', error: null, phase: null, fixed: true }
    }

    // 已就绪 → 直接给地址
    if (snap.state === 'ready' && snap.url) {
      const qr = await QRCode.toDataURL(snap.url, { margin: 1, width: 360 })
      return { ...base, address: snap.url, qr, state: 'ready', error: null, phase: null, fixed: Boolean(named) }
    }

    // 明确出错（如 429 限流 / token 无效）：直接回 error，绝不在 2 秒轮询里反复重启加重 429。
    if (snap.state === 'error') {
      return {
        ...base,
        address: named ? named.address : null,
        qr: null,
        state: 'error',
        error: snap.error || 'Cloudflare 隧道启动失败',
        phase: null,
        fixed: Boolean(named),
      }
    }

    // 仅在 idle 态拉起一次；starting 态不重复拉起。
    if (snap.state === 'idle') {
      void tunnel.start().catch((error) => {
        void logLine(`cloudflare start failed: ${error?.message ?? error}`)
      })
    }
    const downloading = snap.phase === 'locating' || snap.phase === 'downloading'
      || snap.phase === 'extracting' || snap.phase === 'retrying'
    return {
      ...base,
      address: named ? named.address : null,
      qr: null,
      state: 'starting',
      error: null,
      phase: snap.phase ?? null,
      fixed: Boolean(named),
      detail: downloading
        ? `正在下载 cloudflared（约 20MB，只需一次）：${snap.phaseDetail ?? ''}`
        : (named ? '正在连接固定域名隧道…' : '正在启动临时隧道（约 4 秒）…'),
    }
  }

  if (currentMode === 'lan') {
    // 局域网直连：不经过任何隧道。同一 Wi-Fi 下这是最快最稳的方式。
    const ip = selectLanIPv4()
    const port = dshWebPortRef
    // 诊断：lan 分支返回 error 时最常见的两个原因就是这两个为 null
    void logLine(`lan status: ip=${ip ?? 'null'} dshPort=${port ?? 'null'} proxyPort=${proxyPort}`)
    if (!ip || !port) {
      return {
        ...base,
        address: null,
        qr: null,
        state: 'error',
        error: ip
          ? '拿不到 dsh web 端口'
          : '没有找到局域网地址：请确认电脑已连上 Wi-Fi 或有线网络',
      }
    }
    // 必须用代理端口：DSH 自己只监听 127.0.0.1:${port}，手机连不上。
    // 代理（proxyPort）已经在 0.0.0.0 上监听并转发到 DSH。
    const address = lanEntryUrl(ip, proxyPort)
    const qr = await QRCode.toDataURL(address, { margin: 1, width: 360 })
    return { ...base, address, qr, state: 'ready', error: null }
  }

  if (currentMode === 'easytier') {
    // EasyTier 是 P2P 组网，不是"给我一个公网 URL"。
    // 电脑跑 easytier-core 建虚拟网卡（需要 root，插件代不了），
    // 手机端在 iOS 上根本跑不了 EasyTier —— 官方给的路子是 WireGuard 门户：
    // 电脑导出 wg 配置，手机用 WireGuard App 导入。
    const { cli } = await findEasytier()
    if (!cli) {
      return {
        ...base,
        address: null,
        qr: null,
        state: 'error',
        error: '没找到 easytier-cli。先安装 EasyTier（brew install easytier 或它的官方脚本），再回来刷新。',
      }
    }

    const wg = await readWireGuardPortal(cli)
    if (!wg) {
      // 还没建好门户：给出该执行的命令 + 随机网络名/密钥
      const net = await readOrCreateEasyTierNetwork()
      // 用 launchd 装成系统服务：开机自启 + 崩溃自动重启 + 后台常驻。
      // 比原来 `sudo easytier-core ...` 手动跑稳得多——那种方式关终端就断、重启电脑就没了。
      const { core: corePath } = await findEasytier()
      const cmd = installServiceCommand({
        corePath: corePath ?? '~/.local/bin/easytier-core',
        networkName: net.networkName,
        networkSecret: net.networkSecret,
        ipv4: '10.14.14.1',
        socksPort: EASYTIER_SOCKS_PORT,
      })
      return {
        ...base,
        address: null,
        qr: null,
        state: 'needs-setup',
        error: '还没启动 EasyTier 服务。复制下面的命令到终端执行（一次即可，装成开机自启的后台服务），然后点刷新。',
        command: cmd,
        hint: '装成服务后会开机自启、崩溃自动重启。手机端在 Shadowrocket 里加载下方订阅（全局路由要选「配置」而不是「代理」）。',
      }
    }

    // 有配置：把 Endpoint 换成本机可达地址（easytier 常给 0.0.0.0）
    const lanIp = selectLanIPv4()
    const host = lanIp || ''
    const config = normalizeWireGuardConfig(wg, host, EASYTIER_PORTAL_PORT)
    const qr = await QRCode.toDataURL(config, { margin: 1, width: 360 })

    // **手机要连的是虚拟网络里的 DSH 入口，不是局域网 IP**。
    // WireGuard 只负责让手机进 10.14.14.0/24；DSH 本身在 127.0.0.1，
    // 靠代理的 0.0.0.0:3091 在虚拟网络上暴露出来。
    // 所以 App 里该填 http://10.14.14.1:3091。
    const virtualHost = clientAddressFrom(wg).replace(/\.\d+$/, '.1')
    return {
      ...base,
      address: `http://${virtualHost}:${proxyPort}`,
      qr,
      state: 'ready',
      error: null,
      config,
      // Shadowrocket 这类代理客户端用这个订阅 URL（配置里带了显式规则）
      confUrl: lanIp ? `http://${lanIp}:${proxyPort}${CHANNEL}/easytier.conf` : null,
      // 配对码（面板上方大二维码）本来就是 http://10.14.14.1:3091/?pair=xxx，
      // 手机代理配好后扫它即可自动登录。这里要把顺序讲清楚，否则用户会以为只能手填密码。
      hint: `先在手机代理里加载下方订阅（一次性），之后扫上方二维码即自动连接 http://${virtualHost}:${proxyPort}，无需密码。`,
    }
  }

  if (currentMode === 'relay') {
    if (!proxyPort) {
      return { ...base, address: null, qr: null, state: 'error', error: '拿不到 dsh web 端口' }
    }
    const cfg = await readOrCreateRelayConfig()
    const client = await ensureRelayClient(proxyPort)
    const st = client.status()
    const address = buildRelayPairingURI({
      relayUrl: cfg.relayUrl,
      roomId: cfg.roomId,
      token: cfg.token,
      key: cfg.key,
      name: osHostname(),
    })
    const qr = await QRCode.toDataURL(address, { margin: 1, width: 360 })
    const relayState = st.state === 'connected' ? 'ready' : (st.state === 'error' ? 'error' : 'starting')
    return {
      ...base,
      address,
      qr,
      state: relayState,
      error: st.error ?? null,
      relay: buildRelaySummary({ relayAlwaysOn, cfg, client }),
      hint: st.state === 'connected'
        ? '已接入 Pocket 中继 (E2EE)（无需 VPN / Tailscale）。手机扫码即可跨网直连。'
        : '正在连接 Pocket 中继 (E2EE)…',
    }
  }

  // tailscale（默认）
  const ts = await tailscaleStatus()
  return {
    ...base,
    address: ts.httpsUrl ?? null,
    qr: ts.qr ?? null,
    state: ts.httpsUrl ? 'ready' : 'error',
    error: ts.httpsUrl ? null : 'Tailscale 未就绪：请确认已安装并登录 Tailscale',
  }
}

export async function tailscaleStatus() {
  let dnsName = null
  let httpsUrl = null
  let serveRaw = null
  let source = null

  // serve 指向核对（同一事故的另一半）：只在启动时对齐一次不够，
  // 端口变了以后域名会指向空端口 —— 出码前再核一次，不一致就重新指向。
  // Tailscale CLI 故障时单次调用要等 8 秒；面板每 2 秒轮询一次状态，
  // 每次都核对 serve 会把状态查询拖到超时（2026-12-02 实测日志里刷满「serve 核对失败」）。
  // 60 秒内只核对一次；切换模式时 mode.set 会后台补一次，不受这个节流影响。
  if (proxyPort && Date.now() - serveCheckState.at > SERVE_CHECK_INTERVAL_MS) {
    serveCheckState.at = Date.now()
    try {
      const serveText = await tailscale(['serve', 'status'])
      if (!servePointsToPort(serveText, proxyPort)) {
        await tailscale(['serve', '--bg', '--https=443', `http://127.0.0.1:${proxyPort}`])
        await logLine(`serve 指向已纠正 → 127.0.0.1:${proxyPort}`)
      }
    } catch (error) {
      await logLine(`serve 核对失败（不影响出码）: ${error?.message ?? error}`)
    }
  }

  const configuredUrl = await readConfiguredUrl()
  if (configuredUrl) {
    // 关键：缓存不是权威。Tailscale 重装/迁移后设备名会变（-1 → 无后缀），
    // 只信缓存会让二维码永远指向已失效的域名（2026-11-28 真实故障）。
    httpsUrl = configuredUrl
    source = 'config'
    try {
      const json = JSON.parse(await tailscale(['status', '--json']))
      dnsName = normalizeDNSName(json?.Self?.DNSName)
    } catch { /* CLI 不可用时退回缓存 */ }
    const resolved = resolvedUrl({ cached: configuredUrl, dnsName })
    if (resolved.changed && resolved.url) {
      httpsUrl = resolved.url
      try {
        await mkdir(LOG_DIR, { recursive: true })
        await writeFile(join(LOG_DIR, 'tailscale.json'),
          JSON.stringify({ url: resolved.url }, null, 2) + '\n', 'utf8')
        await logLine(`tailscale 域名变化：${resolved.previousHost} → ${new URL(resolved.url).hostname}（已自动更新）`)
      } catch (error) {
        await logLine(`tailscale 域名回写失败: ${error?.message ?? error}`)
      }
    }
    if (!dnsName) dnsName = new URL(httpsUrl).hostname
  }

  if (!httpsUrl) {
    try {
      const json = JSON.parse(await tailscale(['status', '--json']))
      dnsName = json?.Self?.DNSName ? String(json.Self.DNSName).replace(/\.$/, '') : null
    } catch { /* Tailscale 未安装/未登录 */ }
    try {
      const out = await tailscale(['serve', 'status'])
      serveRaw = out
      const match = out.match(/https:\/\/[^\s)]+/)
      if (match) {
        httpsUrl = match[0].replace(/\/$/, '')
        source = 'cli'
      } else {
        await logLine(`serve status 无 https 匹配: ${JSON.stringify(out.slice(0, 200))}`)
      }
    } catch (error) {
      await logLine(`serve status 异常: ${error?.message ?? error}`)
    }
  }

  const pin = await readPin()
  // 产品安全：二维码只包含连接地址，绝不把访问密码写进二维码/图片。
  const qrUrl = httpsUrl
  const qr = qrUrl ? await QRCode.toDataURL(qrUrl, { margin: 1, width: 360 }) : null
  return {
    available: Boolean(dnsName) || Boolean(httpsUrl),
    dnsName,
    httpsUrl,
    pin,
    pinSet: Boolean(pin),
    qrUrl,
    qr,
    serveRaw,
    source,
    // 机器身份：客户端靠它把「同一台机器的多个地址」归到一组。
    // 用 hostname 而不是临时生成 id —— 它稳定、人能认出来，重启也不变。
    machineName: osHostname(),
    // 面板的「固定地址」读的是这个 RPC，所以端口回落也要在这里返回，
    // 否则提示只在 overview 里、界面上永远不显示。
    portFallback: proxyPortFallback,
    port: proxyPort,
  }
}

/** APNs device token 存储。和设备凭证放同一目录，都不入库。 */
const PUSH_TOKENS_FILE = join(LOG_DIR, 'push-tokens.json')

async function readPushTokens() {
  try {
    const raw = await readFile(PUSH_TOKENS_FILE, 'utf8')
    const parsed = JSON.parse(raw)
    return parsed && typeof parsed === 'object' ? parsed : {}
  } catch {
    return {}
  }
}

async function savePushTokens(tokens) {
  await mkdir(LOG_DIR, { recursive: true })
  await writeFile(PUSH_TOKENS_FILE, JSON.stringify(tokens, null, 2))
}

/**
 * 当前可见会话状态（App 上报，30 秒过期）。
 *
 * 为什么带过期：App 被杀或锁屏后不会再有上报，
 * 若不失效会永久压制推送（用户会以为「通知坏了」）。
 */
let visibleSessionState = { sessionId: null, appActive: false, at: 0 }
/** 最近一次 App 上报的连接快照（telemetry 驱动）。 */
let latestConnectionSnapshot = null
/** 已写过标签的 rpcId（内存去重，只留最近 200 个，不读全文件）。 */
const taggedRpcIds = new Set()
function rememberTagged(rpcId) {
  taggedRpcIds.add(rpcId)
  if (taggedRpcIds.size > 200) {
    const oldest = taggedRpcIds.values().next().value
    taggedRpcIds.delete(oldest)
  }
}
const VISIBLE_STATE_TTL_MS = 30_000

function noteVisibleSession(payload) {
  visibleSessionState = {
    sessionId: typeof payload?.visibleSessionId === 'string' ? payload.visibleSessionId : null,
    appActive: payload?.appActive === true,
    at: Date.now(),
  }
}

function freshVisibleSession(now = Date.now()) {
  if (!visibleSessionState.sessionId) return null
  if (now - visibleSessionState.at > VISIBLE_STATE_TTL_MS) return null
  return visibleSessionState
}

function endpointFromPath(pathname) {
  if (typeof pathname !== 'string' || !pathname.startsWith(`${CHANNEL}/`)) return undefined
  const endpoint = pathname.slice(CHANNEL.length + 1)
  if (!endpoint || endpoint.split('/').some((seg) => seg === '' || seg === '.' || seg === '..')) return undefined
  return endpoint
}

// HTTP 头只用可打印 ASCII；JSON 和二维码里的机器名仍保留原文。
// 非 ASCII 主机名按 hostname 生成稳定机器级短哈希，确保同机多实例共享同一机器级
// x-dsh-machine 头，且不同机器绝不碰撞到 DSH-PC；主机名为空时再退回 instanceId / DSH-PC。
function machineHeader() {
  const name = String(osHostname() ?? '').trim()
  if (name && /^[\x20-\x7e]+$/.test(name)) return name
  if (name) {
    const digest = createHash('sha256').update(name).digest('hex').slice(0, 8)
    return `DSH-${digest}`
  }
  const id = String(currentInstance()?.id ?? '').replace(/[^a-zA-Z0-9-]/g, '').slice(0, 8)
  return `DSH-${id || 'PC'}`
}

function send(res, status, payload) {
  // 自有端点按需 gzip：客户端 URLSession 自动解压，透明。
  // 注意：会话历史走 DSH 的 /api/*（插件只 pipe），那部分压缩在别处做。
  const acceptEncoding = res.req?.headers?.['accept-encoding']
  const { body, headers } = encodeJson(payload, acceptEncoding)
  // 机器名：每个自有响应都带。App 在配对/换票那一刻就要读到它，
  // 否则会先建出一台新主机（2026-11-25 实测）。
  headers['x-dsh-machine'] = machineHeader()
  // 实例 id：与机器名一起下发；同机多实例必须靠它区分（Issue #1）。
  const inst = currentInstance()
  if (inst?.id) headers['x-dsh-instance'] = inst.id
  headers['access-control-expose-headers'] = inst?.id ? 'x-dsh-machine, x-dsh-instance' : 'x-dsh-machine'
  res.writeHead(status, headers)
  res.end(body)
}


/**
 * 稳定本地入口：HTTP/WS 代理到当前 DSH web 端口（端口每次重启可能变化）。
 * 外部 Tailscale HTTPS 只需固定指向本端口，不依赖 dsh-pocket。
 */
function attachStableProxy(ctx, handler) {
  const dshPort = ctx.webServer?.port
  dshWebPortRef = dshPort ?? null
  if (!dshPort) {
    ctx?.logger?.warn?.('dsh-pocket-ios: 拿不到 DSH web 端口，稳定入口未启动')
    return () => {}
  }
  // DSH 的 browser-auth/可信 Host 校验只认 loopback：Tailscale 进来的公网 Host 必须改写，
  // 否则 token 换完 cookie 后继续访问仍会 403（dsh-pocket 的代理同样做这件事）。
  const forwardHeaders = (headers) => {
    const copy = { ...headers }
    copy.host = `127.0.0.1:${dshPort}`
    if (typeof copy.origin === 'string') copy.origin = `http://127.0.0.1:${dshPort}`
    if (typeof copy.referer === 'string') {
      try {
        const referer = new URL(copy.referer)
        copy.referer = `http://127.0.0.1:${dshPort}${referer.pathname}${referer.search}`
      } catch { /* 非法 Referer 直接丢弃 */ }
    }
    // 保留**外部真实 Host**再改写 Host 给 DSH 用。
    //
    // 为什么必须留：refresh 要用 Host 生成 302 的跳转地址。代理把 Host 改成
    // 127.0.0.1 之后，插件拼出的是 http://127.0.0.1:.../?token=...，手机跟随过去
    // 等于访问它自己的 localhost —— 结果是「服务端 refresh ok，App 说没拿到 cookie」。
    if (typeof headers.host === 'string') copy['x-dsh-original-host'] = headers.host
    delete copy['x-forwarded-for']
    delete copy['x-forwarded-host']
    delete copy['x-forwarded-proto']
    return copy
  }
/**
 * 访问日志：记录「手机到底请求了什么、拿到什么状态码」。
 *
 * 为什么需要：连不上时此前只能从插件自有端点的日志推断，代理给 DSH 的请求
 * （/api/*）完全不落日志——出现「连接到了端口、但插件日志一片空白」的死角
 * （2026-11-27 排查就卡在这里）。只记 method/path/status/host/是否带 cookie，
 * 不记 body，不含凭证；每分钟上限 30 条，避免刷屏。
 */
let accessBudget = { windowStart: 0, count: 0 }
function logAccess(req, res) {
  try {
    const path = String(req.url ?? '/').split('?')[0]
    const interesting = path.startsWith('/api') || path.startsWith(CHANNEL) || path === '/'
    if (!interesting) return
    res.on('finish', () => {
      const status = res.statusCode ?? 0
      // 静态资源 200 不记；其余都记
      if (status === 200 && !path.startsWith('/api')) return
      const now = Date.now()
      if (now - accessBudget.windowStart > 60000) accessBudget = { windowStart: now, count: 0 }
      if (accessBudget.count >= 30) return
      accessBudget.count += 1
      const cookie = String(req.headers.cookie ?? '')
      const hasAuth = /(?:^|;\s*)dsh-auth/.test(cookie) ? 1 : 0
      const hasDevice = /(?:^|;\s*)dsh-pocket-device=/.test(cookie) ? 1 : 0
      const hdrDevice = String(req.headers['x-dsh-pocket-device'] ?? '').trim() ? 1 : 0
      const host = String(req.headers.host ?? '').slice(0, 60)
      const ua = String(req.headers['user-agent'] ?? '').slice(0, 24)
      void logLine(`access ${req.method} ${path} ${status} host=${host} auth=${hasAuth} device=${hasDevice} hdrDevice=${hdrDevice} ua=${ua}`)
    })
  } catch { /* 日志失败不影响请求 */ }
}

  const rewriteApiFileTildePath = (reqUrl) => {
    if (!reqUrl || !reqUrl.startsWith('/api/file?')) return reqUrl
    try {
      const parsed = new URL(reqUrl, 'http://127.0.0.1')
      const raw = parsed.searchParams.get('path')
      if (raw && /^~(?=\/|$)/.test(raw)) {
        parsed.searchParams.set('path', raw.replace(/^~(?=\/|$)/, homedir()))
        return `${parsed.pathname}${parsed.search}`
      }
    } catch { /* 保持原路径 */ }
    return reqUrl
  }

  const server = createServer((req, res) => {
    logAccess(req, res)
    try {
      if ((req.url ?? '').startsWith(`${CHANNEL}/`)) {
        handler(req, res)
        return
      }
      const proxyReq = httpRequest({
        host: '127.0.0.1', port: dshPort, method: req.method,
        path: rewriteApiFileTildePath(req.url), headers: forwardHeaders(req.headers),
      }, (proxyRes) => {
        // 与 upgrade 同一个坑：上游读到一半断开时 proxyRes 会抛 ECONNRESET，
        // 不接管就会打死整个 host。
        proxyRes.on('error', () => { try { res.destroy() } catch { /* 已关闭 */ } })
        res.writeHead(proxyRes.statusCode ?? 502, proxyRes.headers)
        proxyRes.pipe(res)
      })
      proxyReq.on('error', () => {
        try { res.writeHead(502, { 'content-type': 'text/plain' }); res.end('bad gateway') } catch { /* 已结束 */ }
      })
      req.pipe(proxyReq)
    } catch {
      try { res.writeHead(502); res.end() } catch { /* 已结束 */ }
    }
  })
  server.on('upgrade', (req, socket, head) => {
    const proxyReq = httpRequest({
      host: '127.0.0.1', port: dshPort, method: req.method,
      path: req.url, headers: forwardHeaders(req.headers),
    })
    proxyReq.on('upgrade', (proxyRes, proxySocket, proxyHead) => {
      // **必须给两个裸 socket 都挂 'error'**。
      // 手机切后台 / 换网 / 切连接方式时，对端会发 RST，此时 socket 的读操作抛
      // ECONNRESET；没有 error 监听就会冒泡成 uncaughtException，
      // 而 DSH 的 installFailLoud 对任何未捕获异常都是 process.exit(1)
      // —— 表现为「手机一动，桌面 DSH 整个退出」（2026-11-15 定位，当天崩了 5 次）。
      socket.on('error', () => { try { proxySocket.destroy() } catch { /* 已关闭 */ } })
      proxySocket.on('error', () => { try { socket.destroy() } catch { /* 已关闭 */ } })

      const lines = [`HTTP/1.1 101 Switching Protocols`]
      for (const [key, value] of Object.entries(proxyRes.headers)) {
        if (value !== undefined) lines.push(`${key}: ${Array.isArray(value) ? value.join(', ') : value}`)
      }
      try {
        socket.write(lines.join('\r\n') + '\r\n\r\n')
        if (proxyHead?.length) socket.write(proxyHead)
        if (head?.length) proxySocket.write(head)
      } catch { /* 写失败说明对端已断，交给 error 监听处理 */ }
      proxySocket.pipe(socket)
      socket.pipe(proxySocket)
    })
    // 上游没有升级时（401 未认证 / 403 / 404）走这条。
    //
    // `upgrade` 事件只在服务器返回 101 时触发。DSH 因为 cookie 缺失或过期返回 401 时，
    // `response` 事件会触发，但没人接的话这个请求就永远挂着 —— 客户端看到「连上了但 0 字节」，
    // 表现是 App 的 Live 一直 reconnecting、帧率 0.00/s，而普通 HTTP 请求完全正常。
    proxyReq.on('response', (proxyRes) => {
      proxyRes.on('error', () => { try { socket.destroy() } catch { /* 已关闭 */ } })
      const headers = [`HTTP/1.1 ${proxyRes.statusCode} ${proxyRes.statusMessage ?? ''}`]
      for (const [key, value] of Object.entries(proxyRes.headers)) {
        if (value !== undefined) headers.push(`${key}: ${Array.isArray(value) ? value.join(', ') : value}`)
      }
      try { socket.write(headers.join('\r\n') + '\r\n\r\n') } catch { /* 已断开 */ }
      proxyRes.pipe(socket)
    })
    proxyReq.on('error', () => socket.destroy())
    proxyReq.end()
  })
  server.on('error', (error) => ctx?.logger?.warn?.(`dsh-pocket-ios: 稳定入口端口 ${proxyPort} 不可用（${error?.message ?? error}）`))
  // 兜底：任何未经 upgrade 路径处理的客户端连接错误，都不能让它冒泡到 host。
  server.on('clientError', (error, socket) => {
    try { socket.destroy() } catch { /* 已关闭 */ }
    void error
  })
  // 绑 0.0.0.0 而不是只绑回环：局域网模式下手机要能直连这个端口。
  // 安全性由 DSH 自身的登录态保证（非 /dsh-pocket-ios/ 前缀的请求会原样转发给 DSH，
  // 未认证时 DSH 返回 401）——这和 dsh-pocket 的做法一致。
  // 端口探测后再监听：默认端口被占用时自动往下找，并把结果落到磁盘，
  // 下次启动优先复用（跨重启稳定，tailscale serve 的持久配置才不会指向空端口）。
  let disposed = false
  void (async () => {
    try {
      const persisted = await readPersistedPort(PERSISTED_PORT_FILE)
      if (disposed) return
      const start = preferredPort({ envPort: ENV_PROXY_PORT, persistedPort: persisted, defaultPort: DEFAULT_PROXY_PORT })
      const probe = (candidate) => new Promise((resolve) => {
        const tester = createServer()
        tester.once('error', () => { try { tester.close() } catch { /* 已关闭 */ } resolve(false) })
        tester.once('listening', () => { try { tester.close() } catch { /* 已关闭 */ } resolve(true) })
        try { tester.listen(candidate, '0.0.0.0') } catch { resolve(false) }
      })
      const picked = await selectProxyPort({ candidates: portCandidates(start, 10), isFree: probe, ephemeral: 0 })
      if (disposed) return
      proxyPort = picked.port
      server.listen(proxyPort, '0.0.0.0', () => {
        if (disposed) { server.close(); return }
        const actual = server.address()
        if (actual && typeof actual === 'object') proxyPort = actual.port
        if (picked.fallback) {
          proxyPortFallback = { from: start, to: proxyPort }
          // 回落是「软件之间的事」，用户不该被问，但日志和面板要能看见。
          void logLine(`入口端口 ${start} 被占用，已自动改用 ${proxyPort}`)
        }
        void writePersistedPort(PERSISTED_PORT_FILE, proxyPort)
        // 监听成功之后再对齐 serve。
        // 为什么必须在这里：启动时的「启动对齐」可能跑在端口探测之前，
        // 于是它拿到的还是旧端口，把 serve 指向一个没人监听的端口
        // （2026-11-27 07:49 实测：serve 被指到 3091，实际监听 3095，手机直接 502）。
        // 放在 listen 回调里，proxyPort 已经是内核分配的真实值。
        void (async () => {
          try {
            // 只要 serve 里已经配过任何代理，就必须在启动时对齐到当前端口；
            // 不然后台改过 mode（lan/cloudflare）后，serve 会一直指着上一个端口，
            // 手机走 ts.net 就是 502（2026-12-02 实测：serve 指 34900，实际监听 3091）。
            let serveConfigured = false
            try {
              serveConfigured = Boolean(parseServeStatus(await tailscale(['serve', 'status'])).url)
            } catch { /* tailscale 不可用时忽略 */ }
            const [savedMode, relayAlwaysOn] = await Promise.all([readMode(), readRelayAlwaysOn()])
            if (disposed) return
            currentMode = savedMode
            if (shouldKeepRelayRunning({ mode: savedMode, relayAlwaysOn })) {
              try {
                const startedRelay = await ensureRelayClient(proxyPort)
                if (disposed) {
                  try { startedRelay?.stop?.() } catch { /* 忽略 */ }
                  try {
                    if (relayClient && relayClient !== startedRelay) relayClient.stop?.()
                    relayClient = null
                  } catch { /* 忽略 */ }
                  return
                }
                await logLine(`启动自动保活 Pocket 中继 (E2EE)（mode=${savedMode}, relayAlwaysOn=${relayAlwaysOn}）`)
              } catch (error) {
                await logLine(`启动拉起 Pocket 中继失败: ${error?.message ?? error}`)
              }
            }
            if (disposed) return
            if (savedMode === 'tailscale' || serveConfigured) {
              const serve = await ensureTailscaleServe(proxyPort)
              if (disposed) return
              await logLine(`监听后就绪对齐 serve: ${serve.ok ? serve.url : serve.error}（端口 ${proxyPort}）`)
              // 证书未就绪/未登录时不放弃：按退避节奏重试，直到成功或用尽次数。
              if (!serve.ok) scheduleServeRetry(proxyPort, serve.error)
            }
          } catch (error) {
            await logLine(`监听后对齐 serve 失败: ${error?.message ?? error}`)
          }
        })()
        ctx?.logger?.info?.(`dsh-pocket-ios: 稳定入口 http://0.0.0.0:${proxyPort} → DSH 127.0.0.1:${dshPort}`)
      })
    } catch (error) {
      try { await logLine(`稳定入口启动失败: ${error?.message ?? error}`) } catch { /* 忽略 */ }
      ctx?.logger?.warn?.(`dsh-pocket-ios: 稳定入口启动失败（${error?.message ?? error}）`)
    }
  })()
  return () => {
    disposed = true
    try { server.close(); server.closeAllConnections?.() } catch { /* 已关闭 */ }
    try { cancelServeRetry() } catch { /* 忽略 */ }
    try { cancelCloudflareStop() } catch { /* 忽略 */ }
    try { proxyPortFallback = null } catch { /* 忽略 */ }
    // DSH 退出/重载时必须显式停掉 cloudflared，否则它变成孤儿进程一直挂着：
    // 反复重启会累积多个隧道（每轮换一个域名），既浪费又让人以为「地址老在变」。
    try { void cloudflareFor(proxyPort).stop() } catch { /* 忽略 */ }
    try { relayClient?.stop(); relayClient = null } catch { /* 忽略 */ }
  }
}

/**
 * 挂载 RPC 路由。auth 用 connection.requestRejection（必须绑定 this，否则丢失 trustedHosts）。
 * @param ctx - cordis 插件上下文。
 */
export function apply(ctx) {
  const registerEffect = (start, label) => {
    if (typeof ctx?.effect === 'function') {
      ctx.effect(start, label)
      return
    }
    start()
  }
  const webServer = ctx?.webServer
  const connection = ctx?.connection
  // DSH 0.2.3+ / 0.3.0 中 connection.admit(req) 内部会读取 connection.authentication。
  // 不能把它写进顶层必需 inject（旧版 DSH ≤0.2.2 无此服务会整插件不加载），
  // 用独立子作用域按需注入：有此服务时把带权限的 scope.connection 交给 admit(req)。
  let authConnection = connection
  try {
    ctx?.inject?.(['connection', 'connection.authentication'], (scope) => {
      const scopedAuth = scope.connection
      authConnection = scopedAuth
      if (typeof scope?.effect === 'function') {
        scope.effect(() => () => {
          if (authConnection === scopedAuth) authConnection = connection
        })
      }
    })
  } catch { /* 旧版宿主无 connection.authentication 时沿用 connection */ }
  activeHostContext = { ctx, webServer, getAuthConnection: () => authConnection }
  registerEffect(() => () => {
    if (activeHostContext?.ctx === ctx) activeHostContext = null
  }, 'dsh-pocket-ios: 释放宿主引用')

  // 工具不依赖 webServer：即使面板 RPC 没挂上（或宿主没提供 webServer），
  // 跨机器发消息也该能用。所以放在下面的 return 之前。
  // 异步注册并留下日志：工具是否真的挂上，只能从日志确认（模型看不到注册过程）。
  // 异步注册并留下日志：工具是否真的挂上，只能从日志确认（模型看不到注册过程）。
  // 之前漏了 import 导致 ReferenceError → 整个插件加载失败（两台机器同时挂），
  // 所以这里必须保证 registerRemoteTools 在模块顶层被导入。
  // 服务器（无面板）场景：启动后查一次更新，写进 DSH 日志。
  // 延迟 15 秒，避免和启动时的隧道/探测抢时间；查不到就什么都不做。
  const updateCheckTimer = setTimeout(() => {
    void pluginUpdateStatus().then(async (status) => {
      if (!status.updateAvailable) return
      const hint = `插件有新版本 ${status.latest}（当前 ${status.current}）：桌面端请在「插件」详情页更新，非桌面 profile 运行 dsh plugin --profile <name> add dsh-pocket-ios@latest，然后重启 DSH。`
      ctx?.logger?.info?.(`dsh-pocket-ios: ${hint}`)
      await logLine(hint)
    }).catch(() => { /* 离线/超时：不打扰 */ })
  }, 15_000)
  updateCheckTimer?.unref?.()
  registerEffect(() => () => clearTimeout(updateCheckTimer), 'dsh-pocket-ios: 更新检查')

  void registerRemoteTools(ctx, { readPeers, log: logLine }).catch((error) => {
    ctx?.logger?.warn?.(`dsh-pocket-ios: 注册跨机器工具失败: ${error?.message ?? error}`)
    void logLine(`注册跨机器工具抛出异常: ${error?.message ?? error}`)
  })

  // 记忆：文件必须在宿主上（换手机/重装 App 都还在），并且每次请求前注入系统提示。
  // 初始化异步：读文件 + 注册 section + 注册 memory 工具；HTTP 端点在下面等这个 promise。
  const memoryStore = new MemoryStore(MEMORY_FACT_PATH)
  const autoTaskStore = new AutoTaskStore()
  const subagentsStore = new SubagentsStore()
  subagentsStore.warmup()
    .then(() => subagentsStore.syncFromRegistry({ force: false }))
    .catch(() => {})
  installSubagentsPrompt(ctx, subagentsStore)
  void registerSubagentTool(ctx, subagentsStore, { log: logLine }).catch((error) => {
    ctx?.logger?.warn?.(`dsh-pocket-ios: 注册 manage_subagent 工具失败: ${error?.message ?? error}`)
    void logLine(`注册 manage_subagent 工具抛出异常: ${error?.message ?? error}`)
  })
  const memoryState = { injected: false }
  const memoryReady = (async () => {
    await memoryStore.load()
    await autoTaskStore.load()
    installMemoryPrompt(ctx, memoryStore, memoryState)
    await registerMemoryTool(ctx, memoryStore, { log: logLine })
    const scheduler = new AutoMemoryScheduler({
      ctx, memoryStore, taskStore: autoTaskStore, log: logLine,
    })
    try {
      registerEffect(() => {
        scheduler.start()
        return () => scheduler.stop()
      }, 'dsh-pocket-ios: 自动记忆')
    } catch {
      scheduler.start()
    }
    await logLine(`记忆已加载: ${memoryStore.size} 条（注入=${memoryState.injected}）`)
    await logLine(`自动记忆: ${autoTaskStore.list().length} 个任务`)
  })().catch((error) => {
    ctx?.logger?.warn?.(`dsh-pocket-ios: 记忆初始化失败: ${error?.message ?? error}`)
    void logLine(`记忆初始化失败: ${error?.message ?? error}`)
  })

  /**
   * 记忆 HTTP：GET /memory、POST /memory、PATCH /memory/:id、DELETE /memory/:id。
   * 只走 App 自己的 cookie（不放进免认证名单），内容和设备凭证一样敏感。
   */
  const handleMemory = async (req, res, urlObject) => {
    await memoryReady
    // 设备令牌校验：外层把 memory 放进了免 cookie 名单，这里必须自己验。
    const devices = await readDevices()
    const deviceToken = deviceTokenFrom(req, urlObject)
    if (!hasValidDeviceToken(devices, deviceToken)) {
      await logLine(`memory rejected (unknown device) path=${urlObject.pathname}`)
      send(res, 401, { ok: false, error: { code: 'unauthorized', message: '设备未配对，请重新连接' } })
      return
    }
    const prefix = `${CHANNEL}/memory`
    const tail = urlObject.pathname === prefix ? '' : urlObject.pathname.slice(prefix.length + 1)
    const isSettings = tail === 'settings'
    const isAutoTasks = tail === 'auto-tasks' || tail.startsWith('auto-tasks/')
    const autoTaskId = tail.startsWith('auto-tasks/') ? decodeURIComponent(tail.slice('auto-tasks/'.length)) : ''
    const id = isSettings || isAutoTasks ? '' : decodeURIComponent(tail)
    const fail = (status, code, message) => send(res, status, { ok: false, error: { code, message } })
    /** 读 JSON body；失败时已回包，返回 null。 */
    const readPayload = async (limit = BODY_MAX) => {
      try {
        return (await readBody(req, limit)) ?? {}
      } catch {
        fail(400, 'bad-body', '请求体不是合法 JSON')
        return null
      }
    }
    /** 把 scope/path/sessionId 转成存储里的作用域字符串。 */
    const scopeFrom = (payload) => {
      if (payload.scope === 'session') {
        const id = typeof payload.sessionId === 'string' ? payload.sessionId.trim() : ''
        if (!id) {
          fail(400, 'invalid-scope', '会话记忆需要会话 id')
          return null
        }
        return `session:${id}`
      }
      if (payload.scope !== 'project') return 'global'
      const path = typeof payload.path === 'string' ? payload.path.trim() : ''
      if (!path.startsWith('/')) {
        fail(400, 'invalid-scope', '项目记忆需要绝对路径')
        return null
      }
      return `project:${path.replace(/\/+$/, '')}`
    }
    try {
      // 记忆总开关：只允许 PATCH，读写都不需要它。
      if (isSettings) {
        if (req.method !== 'PATCH') {
          fail(405, 'method-not-allowed', '不支持的方法')
          return
        }
        const payload = await readPayload()
        if (!payload) return
        const result = await memoryStore.setEnabled(payload.enabled === true)
        send(res, 200, { ok: true, enabled: result.enabled })
        return
      }
      // 导出：zip 里带当前状态、可读列表、变更历史和元数据。
      if (id === 'export' && req.method === 'GET') {
        const zip = await memoryStore.exportZip({ host: osHostname() })
        const stamp = new Date().toISOString().replace(/[-:]/g, '').slice(0, 15)
        res.writeHead(200, {
          'content-type': 'application/zip',
          'content-disposition': `attachment; filename="dsh-memory-${stamp}.zip"`,
          'content-length': zip.length,
          'cache-control': 'no-store',
          'x-dsh-machine': machineHeader(),
        })
        res.end(zip)
        return
      }
      if (!id && !isAutoTasks && req.method === 'GET') {
        const sizes = await memoryStore.sizes()
        send(res, 200, {
          ok: true,
          enabled: memoryStore.enabled,
          entries: memoryStore.snapshot().entries,
          injected: memoryState.injected,
          // 绝对路径由宿主给出：App 不知道对方的 home 在哪，也不该猜。
          file: MEMORY_FACT_PATH,
          fileSize: sizes.factBytes,
          journeyFile: MEMORY_JOURNEY_PATH,
          journeySize: sizes.journeyBytes,
        })
        return
      }
      // 关闭时只允许看，不允许改：避免用户以为「没生效」却留下了改动。
      // 例外：清理/重置数据必须能执行，否则关了开关就永远删不掉。
      const isReset = id === 'reset' && req.method === 'POST'
      if (!memoryStore.enabled && req.method !== 'GET' && !isReset && !isAutoTasks) {
        fail(409, 'disabled', '记忆未开启，请先在设置里开启')
        return
      }
      if (isAutoTasks) {
        if (!autoTaskId && req.method === 'GET') {
          send(res, 200, { ok: true, tasks: autoTaskStore.list() })
          return
        }
        if (!autoTaskId && req.method === 'POST') {
          const payload = await readPayload()
          if (!payload) return
          try {
            const task = await autoTaskStore.create(payload)
            send(res, 200, { ok: true, task })
          } catch (error) {
            fail(400, 'invalid-task', error?.message ?? '任务参数不合法')
          }
          return
        }
        if (autoTaskId && req.method === 'PATCH') {
          const payload = await readPayload()
          if (!payload) return
          try {
            const task = await autoTaskStore.update(autoTaskId, payload)
            if (!task) { fail(404, 'not-found', '任务不存在'); return }
            send(res, 200, { ok: true, task })
          } catch (error) {
            fail(400, 'invalid-task', error?.message ?? '任务参数不合法')
          }
          return
        }
        if (autoTaskId && req.method === 'DELETE') {
          const removed = await autoTaskStore.remove(autoTaskId)
          if (!removed) { fail(404, 'not-found', '任务不存在'); return }
          send(res, 200, { ok: true })
          return
        }
        fail(405, 'method-not-allowed', '不支持的方法')
        return
      }
      if (isReset) {
        const payload = await readPayload()
        if (!payload) return
        const result = await memoryStore.reset({ keepEntries: payload.keepEntries === true })
        send(res, 200, { ok: true, ...result })
        return
      }
      // 从一段对话里生成候选记忆：模型调用在宿主，App 只发送筛好的文本。
      if (id === 'generate' && req.method === 'POST') {
        const payload = await readPayload(GENERATE_BODY_MAX)
        if (!payload) return
        const messages = Array.isArray(payload.messages) ? payload.messages : []
        if (messages.length === 0) {
          fail(400, 'empty-range', '没有可用于生成的消息')
          return
        }
        // 客户端断开（用户点停止 / 关 App）时中止模型调用。
        const controller = new AbortController()
        const abort = () => controller.abort()
        req.on('aborted', abort)
        res.on('close', () => { if (!res.writableEnded) abort() })
        try {
          const scope = ['global', 'project', 'session'].includes(payload.scope) ? payload.scope : 'global'
          const path = typeof payload.path === 'string' ? payload.path : null
          const scopeSessionId = typeof payload.scopeSessionId === 'string' ? payload.scopeSessionId : null
          const existing = relevantExisting(memoryStore.snapshot().entries, {
            scope,
            path,
            sessionId: scopeSessionId,
          })
          const candidates = await generateMemoryCandidates(ctx, {
            sessionId: typeof payload.sessionId === 'string' ? payload.sessionId : undefined,
            messages,
            scope,
            existing,
            signal: controller.signal,
            log: logLine,
          })
          if (controller.signal.aborted) return
          send(res, 200, { ok: true, candidates })
        } catch (error) {
          if (controller.signal.aborted) return
          throw error
        }
        return
      }

      if (!id && !isAutoTasks && req.method === 'POST') {
        const payload = await readPayload()
        if (!payload) return
        const scope = scopeFrom(payload)
        if (scope === null) return
        const result = await memoryStore.add({ text: payload.text, scope, source: 'user' })
        send(res, 200, { ok: true, entry: result.entry, duplicate: result.duplicate })
        return
      }
      if (id && req.method === 'PATCH') {
        const payload = await readPayload()
        if (!payload) return
        const patch = { text: payload.text }
        if (payload.scope !== undefined) {
          const scope = scopeFrom(payload)
          if (scope === null) return
          patch.scope = scope
        }
        const result = await memoryStore.update(id, patch)
        send(res, 200, { ok: true, entry: result.entry })
        return
      }
      if (id && req.method === 'DELETE') {
        await memoryStore.remove(id)
        send(res, 200, { ok: true })
        return
      }
      fail(405, 'method-not-allowed', '不支持的方法')
    } catch (error) {
      if (error instanceof MemoryError) {
        const status = error.code === 'not-found' ? 404 : error.code === 'duplicate' ? 409 : 400
        fail(status, error.code, error.message)
        return
      }
      fail(500, 'memory-failed', String(error?.message ?? error))
    }
  }

  if (!webServer || typeof webServer.register !== 'function') {
    ctx?.logger?.warn?.('dsh-pocket-ios: webServer 不可用，Tailscale 卡片 RPC 未挂载')
    return
  }
  const approvalPushRegistry = createApprovalPushRegistry({
    filePath: join(LOG_DIR, 'approval-push-devices.json'),
    resolveRelayTarget: async () => {
      const cfg = await readOrCreateRelayConfig()
      if (!cfg?.relayUrl || !cfg?.roomId || !cfg?.token) return null
      return { relayUrl: cfg.relayUrl, app: 'dsh', roomId: cfg.roomId, token: cfg.token }
    },
    log: (msg) => void logLine(msg),
  })
  const approvalBridge = webServer?.port
    ? createApprovalBridge({
        localBaseUrl: `http://127.0.0.1:${webServer.port}`,
        resolveAuthCookie: () => resolveFreshRelayAuthCookie(`http://127.0.0.1:${webServer.port}`),
        onApprovalEnqueued: (entry) => approvalPushRegistry.notifyApproval(entry),
        onSessionCompleted: (entry) => approvalPushRegistry.notifyCompletion(entry),
        log: (msg) => void logLine(msg),
      })
    : null
  if (approvalBridge) {
    registerEffect(() => {
      approvalBridge.start()
      return () => approvalBridge.stop()
    }, 'dsh-pocket-ios: 无状态审批桥')
  }
  const route = {
    kind: 'prefix',
    path: CHANNEL,
    // DSH 0.2.3+ webServer.register 默认 auth='required'；
    // 自带凭证校验的移动端/配对/CLI 端点显式声明 anonymous，其余面板管理 RPC 保持 required。
    auth: (authReq) => isAnonymousChannelPath(authReq?.url?.pathname, CHANNEL) ? 'anonymous' : 'required',
    handler: async (req, res) => {
      let rpcId = ''
      try {
        const rawPath = new URL(req.url ?? '/', 'http://127.0.0.1').pathname
        const isLogin = isAnonymousChannelPath(rawPath, CHANNEL)
        if (!isLogin) {
          const rejection = checkConnectionAuthRejectionWithUpstream(authConnection, req, webServer?.port ?? dshWebPortRef)
          if (rejection !== undefined) {
            // 只对遥测打日志：它本该每 10 秒来一次，被 401 拦掉时日志里必须有痕迹，
            // 否则「App 没发」和「发了被拒」两种情况长得一模一样，没法排查。
            if (rawPath.endsWith('/telemetry')) {
              const hasCookie = typeof req.headers.cookie === 'string' && req.headers.cookie.length > 0
              await logLine(`telemetry rejected (${rejection}) host=${String(req.headers.host ?? '')} cookie=${hasCookie ? 'yes' : 'none'}`)
            }
            send(res, rejection, { ok: false })
            return
          }
        }
        const urlObject = new URL(req.url ?? '/', 'http://127.0.0.1')

        // 记忆：GET / POST / PATCH / DELETE。走 cookie 认证（不在免认证名单里）。
        if (urlObject.pathname === `${CHANNEL}/memory` || urlObject.pathname.startsWith(`${CHANNEL}/memory/`)) {
          await handleMemory(req, res, urlObject)
          return
        }

        // 子智能体注册表（~/.dsh/dsh-pocket-ios/subagents/*.md）：允许设备令牌或有效 DSH 会话 cookie 任一通过。
        if (urlObject.pathname.startsWith(`${CHANNEL}/subagents.`)) {
          const devices = await readDevices()
          const deviceToken = deviceTokenFrom(req, urlObject)
          const hasValidDevice = hasValidDeviceToken(devices, deviceToken)
          const cookieRejection = checkConnectionAuthRejectionWithUpstream(authConnection, req, webServer?.port ?? dshWebPortRef)
          if (!hasValidDevice && cookieRejection !== undefined) {
            send(res, 401, { ok: false, error: 'unauthorized' })
            return
          }
          await handleSubagentsRequest({
            req, res, pathname: urlObject.pathname, channel: CHANNEL,
            readBody, bodyMax: BODY_MAX, send, store: subagentsStore,
          })
          return
        }

        // 无状态快捷回复（完成提醒通知上的「继续」/「回复」/ 批量继续 / 批量忽略）：复用与 /approvals/* 相同的严格鉴权。
        if (urlObject.pathname === `${CHANNEL}/sessions/quick-reply`
          || urlObject.pathname === `${CHANNEL}/sessions/quick-reply-batch`
          || urlObject.pathname === `${CHANNEL}/sessions/dismiss-completed`) {
          if (req.method !== 'POST') {
            send(res, 405, { ok: false, error: 'METHOD_NOT_ALLOWED' })
            return
          }
          const devices = await readDevices()
          const headerDeviceToken = String(req.headers['x-dsh-pocket-device'] ?? '').trim()
          const hasValidDevice = hasValidDeviceToken(devices, headerDeviceToken)
          const cookieRejection = checkConnectionAuthRejectionWithUpstream(authConnection, req, webServer?.port ?? dshWebPortRef)
          if (!hasValidDevice && cookieRejection !== undefined) {
            send(res, 401, { ok: false, error: 'unauthorized' })
            return
          }
          if (!approvalBridge) {
            send(res, 503, { ok: false, error: 'APPROVAL_BRIDGE_UNAVAILABLE' })
            return
          }
          let payload = {}
          try { payload = (await readBody(req, 8192)) ?? {} } catch {
            send(res, 400, { ok: false, error: 'INVALID_BODY' })
            return
          }
          const result = urlObject.pathname === `${CHANNEL}/sessions/quick-reply-batch`
            ? await approvalBridge.quickReplyBatch(payload)
            : urlObject.pathname === `${CHANNEL}/sessions/dismiss-completed`
              ? approvalBridge.dismissCompleted(payload)
              : await approvalBridge.quickReply(payload)
          send(res, result.status, result.body)
          return
        }

        // 无状态跨端审批桥（iOS 通知动作 & Apple Watch 极速审批）：仅认 Header x-dsh-pocket-device 或有效 DSH 会话 cookie（禁 query ?device=）。
        if (urlObject.pathname.startsWith(`${CHANNEL}/approvals/`)) {
          const devices = await readDevices()
          const headerDeviceToken = String(req.headers['x-dsh-pocket-device'] ?? '').trim()
          const hasValidDevice = hasValidDeviceToken(devices, headerDeviceToken)
          const cookieRejection = checkConnectionAuthRejectionWithUpstream(authConnection, req, webServer?.port ?? dshWebPortRef)
          if (!hasValidDevice && cookieRejection !== undefined) {
            send(res, 401, { ok: false, error: 'unauthorized' })
            return
          }
          if (!approvalBridge) {
            send(res, 503, { ok: false, error: 'APPROVAL_BRIDGE_UNAVAILABLE' })
            return
          }
          if (urlObject.pathname === `${CHANNEL}/approvals/pending`) {
            if (req.method !== 'GET') {
              send(res, 405, { ok: false, error: 'METHOD_NOT_ALLOWED' })
              return
            }
            send(res, 200, approvalBridge.getPending())
            return
          }
          if (urlObject.pathname === `${CHANNEL}/approvals/decide`) {
            if (req.method !== 'POST') {
              send(res, 405, { ok: false, error: 'METHOD_NOT_ALLOWED' })
              return
            }
            let payload = {}
            try { payload = (await readBody(req, BODY_MAX)) ?? {} } catch {
              send(res, 400, { ok: false, error: 'INVALID_BODY' })
              return
            }
            const result = await approvalBridge.decide(payload)
            send(res, result.status, result.body)
            return
          }
          if (urlObject.pathname === `${CHANNEL}/approvals/decide-batch`) {
            if (req.method !== 'POST') {
              send(res, 405, { ok: false, error: 'METHOD_NOT_ALLOWED' })
              return
            }
            let payload = {}
            try { payload = (await readBody(req, BODY_MAX)) ?? {} } catch {
              send(res, 400, { ok: false, error: 'INVALID_BODY' })
              return
            }
            const result = await approvalBridge.decideBatch(payload)
            send(res, result.status, result.body)
            return
          }
          if (urlObject.pathname === `${CHANNEL}/approvals/push-device`) {
            if (req.method !== 'POST') {
              send(res, 405, { ok: false, error: 'METHOD_NOT_ALLOWED' })
              return
            }
            let payload = {}
            try { payload = (await readBody(req, BODY_MAX)) ?? {} } catch {
              send(res, 400, { ok: false, error: 'INVALID_BODY' })
              return
            }
            const result = await approvalPushRegistry.registerDevice(payload)
            send(res, result.status, result.body)
            return
          }
          send(res, 404, { ok: false, error: 'NOT_FOUND' })
          return
        }

        // CLI 专用：查当前连接方式状态（只允许本机）。
        // 让服务器场景不必开浏览器就能确认「现在连的是哪条路、有没有就绪」。
        if (urlObject.pathname === `${CHANNEL}/cli.status`) {
          const remote = String(req.socket?.remoteAddress ?? '')
          if (!/^(127\.|::1$|::ffff:127\.)/.test(remote)) {
            send(res, 403, { ok: false, error: 'cli.status 只允许本机访问' })
            return
          }
          const status = await modeStatus()
          send(res, 200, {
            type: 'server-response',
            result: {
              ok: true,
              value: {
                mode: status.mode,
                state: status.state,
                address: status.address,
                error: status.error,
                pinSet: status.pinSet,
                modes: MODES,
                relayAlwaysOn: status.relayAlwaysOn,
                relay: status.relay,
                // 服务器没有面板：CLI 靠这个字段判断「已安装的插件是哪个版本」。
                version: await readPluginVersion(),
              },
            },
          })
          return
        }

          // App 遥测：App 每 10 秒上报一次连接状态，写 JSONL 供事后排查。
          //
          // 为什么需要：手机侧的 liveState / rate / sinceFrameMs / outbox 只存在 App 里，
          // Mac 侧只能看到「消息到没到」。两边时间对齐后才能分清
          // 「是网络慢」还是「App 状态机卡住」——之前只能靠用户截图猜。
          if (urlObject.pathname === `${CHANNEL}/telemetry`) {
            if (req.method !== 'POST') { send(res, 405, { ok: false }); return }
            let payload
            try {
              payload = await readBody(req)
            } catch {
              send(res, 400, { ok: false }); return
            }
            // 顺手记录「App 现在在看哪个会话」：推送巡检要用它抑制打扰。
            noteVisibleSession(payload)
            // 以及「App 现在的连接快照」：给每条消息打来源标签用。
            latestConnectionSnapshot = snapshotFromTelemetry(payload)
            await logLine(`telemetry received (${Object.keys(payload ?? {}).length} keys)`)
            try {
              // 按平台分支：macOS 放 ~/Library/Logs（Console.app 能直接看），
              // 其它平台放插件自己的日志目录。
              // 之前无条件拼 Library，在 Linux 服务器上会在 /root 下凭空造出
              // 一个 macOS 风格的 ~/Library 目录（2026-11-23 阿里云侧发现并上报）。
              const telemetryDir = process.platform === 'darwin'
                ? join(homedir(), 'Library', 'Logs', 'DSHPocket')
                : join(LOG_DIR, 'logs')
              await mkdir(telemetryDir, { recursive: true })
              const day = new Date().toISOString().slice(0, 10).replace(/-/g, '')
              const line = JSON.stringify({ receivedAt: new Date().toISOString(), ...payload })
              await appendFile(join(telemetryDir, `app-telemetry-${day}.jsonl`), line + '\n', 'utf8')
            } catch { /* 落盘失败不影响 App 上报 */ }
            send(res, 200, { ok: true })
            return
          }

        // CLI 专用：切换连接方式（只允许本机）。
        // 复用 mode.set 的互斥逻辑：切走 cloudflare 前先停隧道，避免两个隧道并存。
        if (urlObject.pathname === `${CHANNEL}/cli.mode`) {
          const remote = String(req.socket?.remoteAddress ?? '')
          if (!/^(127\.|::1$|::ffff:127\.)/.test(remote)) {
            send(res, 403, { ok: false, error: 'cli.mode 只允许本机访问' })
            return
          }
          let requested = urlObject.searchParams.get('mode') ?? ''
          let relayAlwaysOnParam = urlObject.searchParams.get('relayAlwaysOn')
          if (!requested || relayAlwaysOnParam === null) {
            try {
              const raw = await readRawBody(req)
              const parsed = JSON.parse(raw || '{}')
              if (!requested && parsed?.mode !== undefined) requested = String(parsed.mode)
              if (relayAlwaysOnParam === null && typeof parsed?.relayAlwaysOn === 'boolean') {
                relayAlwaysOnParam = parsed.relayAlwaysOn
              }
            } catch { /* 用 query 里的 */ }
          }
          if (!MODES.includes(requested)) {
            send(res, 400, { ok: false, error: `未知模式 ${requested}，可选：${MODES.join(' / ')}` })
            return
          }
          if (currentMode === 'cloudflare' && requested !== 'cloudflare' && cloudflareTunnel) {
            scheduleCloudflareStop('切换到 ' + requested)
          }
          if (relayAlwaysOnParam !== null) {
            const enabled = relayAlwaysOnParam === true || relayAlwaysOnParam === 'true' || relayAlwaysOnParam === '1'
            await saveRelayAlwaysOn(enabled)
          }
          currentMode = requested
          await saveMode(requested)
          const relayAlwaysOn = await readRelayAlwaysOn()
          await reconcileRelayStandby({ mode: requested, port: proxyPort, relayAlwaysOn }).catch((error) => {
            void logLine(`cli.mode relay reconcile failed: ${error?.message ?? error}`)
          })
          const status = await modeStatus()
          send(res, 200, {
            type: 'server-response',
            result: {
              ok: true,
              value: {
                mode: status.mode,
                state: status.state,
                address: status.address,
                relayAlwaysOn: status.relayAlwaysOn,
                relay: status.relay,
              },
            },
          })
          return
        }

        // CLI 专用配对端点：给「DSH 装在无 GUI 服务器上、只在终端里出码」的场景用。
        // 不走 cookie/auth（CLI 拿不到浏览器会话），改为严格限制来源必须是本机回环，
        // 且只返回一次性的配对 token，不暴露任何长期凭证。
        // tailnet 内部互信：同账号的机器不需要配对码，直接发一张设备凭据。
        // 解决两个死结：配对码会过期；cli.pair 只允许对方本机调用。
        if (urlObject.pathname === `${CHANNEL}/peer/pair`) {
          const identity = await tailnetIdentity(req)
          if (!identity.trusted) {
            await logLine(`peer/pair rejected: ${identity.reason} from ${stripV4Mapped(req.socket?.remoteAddress)}`)
            send(res, 403, { ok: false, error: '只接受同一 tailnet 账号内的机器', reason: identity.reason })
            return
          }
          const devices = await readDevices()
          const family = 'peer-tailnet'
          let existing = Object.keys(devices).find(
            (key) => (devices[key]?.family ?? deviceFamily(devices[key]?.name)) === family
          )
          if (!existing) {
            existing = newDeviceToken()
            devices[existing] = {
              name: `tailnet peer (${identity.login ?? identity.userId})`,
              family,
              createdAt: Date.now(),
              lastUsedAt: Date.now(),
            }
          } else {
            devices[existing].lastUsedAt = Date.now()
          }
          await saveDevices(devices)
          await logLine(`peer/pair granted to ${identity.login ?? identity.userId}`)
          res.writeHead(200, {
            'content-type': 'application/json; charset=utf-8',
            'cache-control': 'no-store',
            'set-cookie': `dsh-pocket-device=${encodeURIComponent(existing)}; Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax`,
          })
          res.end(JSON.stringify({ ok: true, peer: identity.login ?? identity.userId }))
          return
        }

        if (urlObject.pathname === `${CHANNEL}/cli.pair`) {
          const remote = String(req.socket?.remoteAddress ?? '')
          const isLocal = /^(127\.|::1$|::ffff:127\.)/.test(remote)
          if (!isLocal) {
            send(res, 403, { ok: false, error: 'cli.pair 只允许本机访问' })
            return
          }
          const status = await modeStatus()
          if (!status.address) {
            send(res, 409, { ok: false, error: '当前连接方式还没有地址，先在 DSH 面板里让它就绪' })
            return
          }
          const pairToken = generatePairToken()
          pairTokens.set(pairToken, { expiresAt: Date.now() + PAIR_TTL_MS })
          let pairURL
          if (status.mode === 'relay') {
            const cfg = await readOrCreateRelayConfig()
            pairURL = buildRelayPairingURI({
              relayUrl: cfg.relayUrl,
              roomId: cfg.roomId,
              token: cfg.token,
              key: cfg.key,
              pairToken,
              name: osHostname(),
            })
          } else {
            pairURL = `${status.address}/?pair=${encodeURIComponent(pairToken)}`
          }
          await logLine(`cli pair token created: ${pairURL.replace(/pair=([^&]{6})[^&]*/, 'pair=$1…')}`)
          send(res, 200, {
            type: 'server-response',
            result: { ok: true, value: { url: pairURL, expiresIn: PAIR_TTL_MS / 1000, mode: status.mode } },
          })
          return
        }

        // Shadowrocket 订阅配置：代理类客户端靠它把 10.14.14.0/24 显式指向 SOCKS5。
        // 不经过 RPC，直接吐纯文本。
        if (urlObject.pathname === `${CHANNEL}/easytier.conf`) {
          const lanIp = selectLanIPv4()
          if (!lanIp) {
            send(res, 503, { ok: false, error: '没有局域网地址' })
            return
          }
          const conf = shadowrocketConf({
            socksHost: lanIp,
            socksPort: EASYTIER_SOCKS_PORT,
            portalCidr: EASYTIER_CLIENT_CIDR,
          })
          res.writeHead(200, {
            'content-type': 'text/plain; charset=utf-8',
            'cache-control': 'no-store',
          })
          res.end(conf)
          return
        }

        const endpoint = endpointFromPath(urlObject.pathname)
        if (endpoint === undefined) {
          send(res, 404, { ok: false })
          return
        }
        // 服务身份握手（免认证）：只回身份，不回任何凭证或会话数据。
        // 客户端据此把设备凭证按 instanceId 归档，避免同一 host 上多套服务
        // （DSH 443 / ACP 桥 8444）互相覆盖 Keychain 槽位。
        if (endpoint === 'whoami') {
          try {
            const status = await modeStatus()
            send(res, 200, {
              ok: true,
              value: {
                instanceId: status.instanceId,
                machineName: status.machineName,
                kind: 'dsh',
                protocol: 1,
              },
            })
          } catch (error) {
            await logLine(`whoami failed: ${error?.message ?? error}`)
            send(res, 500, { ok: false })
          }
          return
        }
/**
 * 推断原始请求该用 http 还是 https。
 *
 * 关键：**局域网 / 私有网段一律 http**。它们没有 TLS 证书，拼成 https 会直接连不上。
 *
 * 旧实现只把 loopback 当 http，其他全当 https，于是局域网配对成功后 302 到
 * `https://192.168.x.x:3091/` —— 手机连不上，表现为「局域网模式进不去」。
 * Tailscale 那条本来就是 https，所以从日志看不出来（2026-11-15 定位）。
 *
 * @param {import('node:http').IncomingMessage} req
 * @param {string} host 请求的 Host 头
 * @returns {'http'|'https'}
 */
function guessProto(req, host) {
  const forwarded = String(req.headers['x-forwarded-proto'] ?? '').split(',')[0].trim()
  if (forwarded === 'http' || forwarded === 'https') return forwarded
  const bare = String(host).replace(/:\d+$/, '')
  if (/^(127\.|10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|169\.254\.)/.test(bare)) return 'http'
  if (/^(localhost|\[::1\]|.*\.local)$/i.test(bare)) return 'http'
  return 'https'
}

        // 登录端点：不需要已有浏览器会话，用本插件自己的 PIN 换 DSH 的认证 cookie。
        if (endpoint === 'pair') {
          if (req.method !== 'POST' && req.method !== 'GET') { send(res, 405, { ok: false }); return }
          let token = urlObject.searchParams.get('token') ?? urlObject.searchParams.get('pair') ?? ''
          if (req.method === 'POST') {
            const raw = await readRawBody(req)
            const contentType = String(req.headers['content-type'] ?? '')
            if (contentType.includes('application/json')) {
              try { token = JSON.parse(raw)?.token ?? JSON.parse(raw)?.pair ?? token } catch { /* ignore */ }
            } else {
              token = new URLSearchParams(raw).get('token') ?? new URLSearchParams(raw).get('pair') ?? token
            }
          }
          const record = pairTokens.get(String(token))
          if (!record || record.expiresAt < Date.now()) {
            pairTokens.delete(String(token))
            await logLine('pair rejected (expired/unknown)')
            send(res, 401, { ok: false })
            return
          }
          // 不在这里删 token：同一张码可能被点开两次（浏览器预取、用户刷新、
          // 或在两台设备上先后打开）。过期由 expiresAt 控制，不必靠「用掉即删」。
          // 删掉的后果是「第二次打开就说过期」，用户完全无法理解。
          const host = String(req.headers['x-dsh-original-host'] ?? req.headers.host ?? '')
          const proto = guessProto(req, host)
          const target = host
            ? resolveAuthenticatedUrl({ ctx, webServer, connection, baseUrl: `${proto}://${host}/` })
            : null
          if (!target) {
            await logLine(`pair 503: authenticated entry url unavailable (host=${host || 'empty'})`)
            send(res, 503, { ok: false })
            return
          }
          // 顺带签发长期设备凭证：cookie 是 session 级的，DSH 重启后失效，
          // App 靠这份凭证换新 cookie，不必重新扫码。
          let deviceCookie = []
          try {
            deviceCookie = [await issueDeviceCookie(req)]
          } catch (error) {
            await logLine(`device token issue failed: ${error?.message ?? error}`)
          }
          await logLine('pair login ok')
          const inst = currentInstance()
          const headers = {
            location: target,
            'cache-control': 'no-store',
            'x-dsh-machine': machineHeader(),
          }
          if (inst?.id) headers['x-dsh-instance'] = inst.id
          if (deviceCookie.length) headers['set-cookie'] = deviceCookie
          res.writeHead(302, headers)
          res.end()
          return
        }
        if (endpoint === 'login') {
          if (req.method !== 'POST' && req.method !== 'GET') { send(res, 405, { ok: false }); return }
          let pinAttempt = urlObject.searchParams.get('token') ?? ''
          if (req.method === 'POST') {
            const raw = await readRawBody(req)
            const contentType = String(req.headers['content-type'] ?? '')
            if (contentType.includes('application/json')) {
              try {
                const body = JSON.parse(raw)
                pinAttempt = body?.token ?? body?.pin ?? pinAttempt
              } catch { /* 非法 JSON 按未提供处理 */ }
            } else {
              pinAttempt = new URLSearchParams(raw).get('token') ?? pinAttempt
            }
          }
          const loginIp = clientKey(req.headers, req.socket?.remoteAddress)
          const now = Date.now()
          const limited = loginLimiter.check(loginIp, now)
          if (limited) {
            res.writeHead(429, { 'retry-after': String(limited.retryAfter), 'content-type': 'application/json' })
            res.end(JSON.stringify({ ok: false, error: 'too-many-attempts', retryAfter: limited.retryAfter }))
            return
          }
          const expected = await readPin()
          const attempt = String(pinAttempt ?? '')
          if (attempt !== expected) {
            const lockMs = loginLimiter.recordFailure(loginIp, now)
            await logLine(`login 401 host=${String(req.headers.host ?? '')} attemptLen=${attempt.length}${lockMs ? ` locked=${Math.round(lockMs / 60000)}m` : ''}`)
            if (lockMs) {
              const retryAfter = Math.ceil(lockMs / 1000)
              res.writeHead(429, { 'retry-after': String(retryAfter), 'content-type': 'application/json' })
              res.end(JSON.stringify({ ok: false, error: 'too-many-attempts', retryAfter }))
              return
            }
            send(res, 401, { ok: false })
            return
          }
          loginLimiter.clear(loginIp)
          // 重定向必须回到“客户端正在使用的地址”（localhost / 局域网 / Tailscale 都可），
          // 不能固定用配置里的 Tailscale 地址，否则局域网登录会被带到不可达的域名。
          const host = String(req.headers['x-dsh-original-host'] ?? req.headers.host ?? '')
          const proto = guessProto(req, host)
          const target = host
            ? resolveAuthenticatedUrl({ ctx, webServer, connection, baseUrl: `${proto}://${host}/` })
            : null
          if (!target) {
            await logLine(`login 503: authenticated entry url unavailable (host=${host || 'empty'})`)
            send(res, 503, { ok: false })
            return
          }
          // 顺带把机器名带回给客户端：同一台机器常有局域网 + Tailscale 两条地址，
          // 客户端没有机器名就没法把「这两条是同一台」归到一组。客户端本来就要走这个
          // 端点换票，带上它不额外增加一次往返。
          // 密码登录成功也签发长期设备凭证：用户只需输一次密码，
          // 之后 DSH 重启由 App 用它换新票，不必再输（也不该把密码存下来）。
          let loginDeviceCookie = []
          try {
            loginDeviceCookie = [await issueDeviceCookie(req)]
          } catch (error) {
            await logLine(`device token issue failed (login): ${error?.message ?? error}`)
          }
          const inst = currentInstance()
          const loginHeaders = {
            location: target,
            'cache-control': 'no-store',
            'x-dsh-machine': machineHeader(),
          }
          if (inst?.id) loginHeaders['x-dsh-instance'] = inst.id
          if (loginDeviceCookie.length) loginHeaders['set-cookie'] = loginDeviceCookie
          res.writeHead(302, loginHeaders)
          res.end()
          return
        }
        if (req.method !== 'POST') {
          send(res, 404, { ok: false })
          return
        }
        // body 解析容错：refresh 这类端点不需要 JSON body，
        // 之前直接 readBody 会在进入分支前抛「Unexpected end of JSON input」，
        // App 只看到 HTTP 200 + ok:false，却因为没有新 cookie 而误判「换票成功」。
        let body = {}
        try {
          body = await readBody(req)
        } catch {
          body = {}
        }
        rpcId = typeof body?.rpcId === 'string' ? body.rpcId : ''
        // 用长期设备凭证换新的 dsh-auth cookie。
        // DSH 重启后原 cookie 失效，App 调这里拿新的，不必重新扫码。
          // App 端浏览 Mac 上的目录（新建工作区用，2026-11-26）。
          // 只列子目录、只读；鉴权走设备令牌。
          if (endpoint === 'identity') {
            if (req.method !== 'POST' && req.method !== 'GET') { send(res, 405, { ok: false }); return }
            const deviceToken = deviceTokenFrom(req, urlObject)
            const knownDevices = await readDevices()
            if (!hasValidDeviceToken(knownDevices, deviceToken)) {
              await logLine('identity rejected (unknown device)')
              send(res, 401, { ok: false })
              return
            }
            const status = await modeStatus()
            send(res, 200, {
              ok: true,
              value: {
                instanceId: status.instanceId,
                machineName: status.machineName,
                port: status.port,
                mode: status.mode,
                degraded: status.degraded,
                // 局域网入口：端口是插件代理端口（App 连的是它，不是 dsh web）。
                // 有了它，App 每次连上后能把「旧的局域网地址」自动更新成当前值；
                // 否则 DSH 重启换端口后 LAN 地址必然失效（2026-11-30 用户实测）。
                lan: (() => {
                  const ip = selectLanIPv4()
                  return ip && proxyPort ? { ip, port: proxyPort } : null
                })(),
              },
            })
            return
          }
          if (endpoint === 'dir.list') {
            if (req.method !== 'POST') { send(res, 405, { ok: false }); return }
            const deviceToken = deviceTokenFrom(req, urlObject)
            const knownDevices = await readDevices()
            if (!hasValidDeviceToken(knownDevices, deviceToken)) {
              await logLine('dir.list rejected (unknown device)')
              send(res, 401, { ok: false })
              return
            }
            // 路径优先走 query：宿主（DSH web）可能已经读过请求体，
            // 这里再 readBody 会拿到空串 → JSON.parse 抛 "Unexpected end of JSON input"
            // （2026-11-30 实测：App 与 curl 都失败，选目录页永远「读取目录失败」）。
            let requestedPath = urlObject.searchParams.get('path') ?? ''
            if (!requestedPath) {
              try {
                const body = await readBody(req)
                requestedPath = body?.path ?? body?.args?.path ?? ''
              } catch { /* 上游已消费 body：忽略，下面按缺参处理 */ }
            }
            if (!requestedPath) {
              // 首次打开选目录页时 App 不带 path —— 默认给用户主目录，
              // 而不是报错（否则「选择文件夹」第一屏永远是错误页，2026-11-30 实测）。
              requestedPath = '~'
            }
            try {
              const value = await listSubdirectories(requestedPath)
              send(res, 200, { ok: true, value })
            } catch (error) {
              send(res, 200, {
                ok: false,
                error: { code: error?.code ?? 'dir-failed', message: String(error?.message ?? error) },
              })
            }
            return
          }

        if (endpoint === 'refresh') {
          if (req.method !== 'POST' && req.method !== 'GET') { send(res, 405, { ok: false }); return }
          const deviceToken = deviceTokenFrom(req, urlObject)
          const devices = await readDevices()
          const record = hasValidDeviceToken(devices, deviceToken) ? devices[deviceToken] : undefined
          if (!record) {
            await logLine('refresh rejected (unknown device)')
            send(res, 401, { ok: false })
            return
          }
          const host = String(req.headers['x-dsh-original-host'] ?? req.headers.host ?? '')
          const proto = guessProto(req, host)
          const target = host
            ? resolveAuthenticatedUrl({ ctx, webServer, connection, baseUrl: `${proto}://${host}/` })
            : null
          if (!target) {
            await logLine(`refresh 503: authenticated entry url unavailable (host=${host || 'empty'})`)
            send(res, 503, { ok: false })
            return
          }
          record.lastUsedAt = Date.now()
          await saveDevices(devices)
          await logLine('refresh ok')
          res.writeHead(302, { location: target, 'cache-control': 'no-store' })
          res.end()
          return
        }
        // 撤销设备（用户在电脑端「已连接设备」里点删除）。
        if (endpoint === 'device.revoke') {
          const args = body?.payload?.args ?? body?.payload ?? body?.args ?? body ?? {}
          const target = String(args.device ?? args.token ?? '')
          const devices = await readDevices()
          if (target && Object.hasOwn(devices, target)) {
            delete devices[target]
            await saveDevices(devices)
            await logLine('device revoked')
          }
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value: { ok: true } } })
          return
        }
        // 列出已配对设备（供设置页展示与撤销）。
        if (endpoint === 'device.list') {
          const devices = await readDevices()
          const value = Object.entries(devices).map(([token, info]) => ({
            token: `${token.slice(0, 6)}…`,
            full: token,
            name: info?.name ?? '',
            createdAt: info?.createdAt ?? 0,
            lastUsedAt: info?.lastUsedAt ?? 0
          }))
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value: { devices: value } } })
          return
        }
        // 切换连接方式：停掉旧隧道、启动新隧道，返回新状态。
        // 面板「连接总览」：一次拿全，避免前端连打好几个 RPC 又拼不齐时间点。
        //
        // 为什么要后端聚合：device.list / tailscale.status / 连接质量三个调用之间
        // 状态是会变的（比如刚好在切模式），前端分开发三个请求会显示出互相矛盾的快照。
        // ── 「其它 DSH 节点」的增删 ─────────────────────────────
        // 用户自己的服务器由用户填，包本身不带任何节点数据。
        // 清理同一家族的旧记录：每个家族只留最近用过的那条。
        // 不做自动清理——用户可能想保留某台旧设备的凭据；这里只在他点按钮时执行。
        if (endpoint === 'device.cleanup') {
          const devices = await readDevices()
          const newest = new Map()
          for (const [token, info] of Object.entries(devices)) {
            const family = info?.family ?? deviceFamily(info?.name)
            const lastUsedAt = Number(info?.lastUsedAt ?? 0)
            const prev = newest.get(family)
            if (!prev || lastUsedAt > prev.lastUsedAt) newest.set(family, { token, lastUsedAt })
          }
          const removed = []
          for (const [token, info] of Object.entries(devices)) {
            const family = info?.family ?? deviceFamily(info?.name)
            if (newest.get(family)?.token !== token) {
              delete devices[token]
              removed.push(family)
            }
          }
          await saveDevices(devices)
          await logLine(`device cleanup: removed ${removed.length}`)
          send(res, 200, {
            type: 'server-response', rpcId,
            result: { ok: true, value: { removed: removed.length, kept: Object.keys(devices).length } }
          })
          return
        }

        // 跨机器：列出对方会话（供「@ 远程会话」选择器用）
        if (endpoint === 'peer.sessions') {
          const args = body?.payload?.args ?? body?.payload ?? body?.args ?? body ?? {}
          const id = String(args.id ?? args.address ?? '')
          const list = await readPeers()
          const peer = list.find((item) => item.id === id || item.address === id)
          if (!peer) {
            send(res, 200, { type: 'server-response', rpcId, result: { ok: false, error: { code: 'no-peer', message: '没有这个节点' } } })
            return
          }
          try {
            const sessions = await listPeerSessions(peer.address)
            await logLine(`peer.sessions ${peer.id}: ${sessions.length}`)
            send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value: { sessions } } })
          } catch (error) {
            await logLine(`peer.sessions failed ${peer.id}: ${error?.message ?? error}`)
            send(res, 200, { type: 'server-response', rpcId, result: { ok: false, error: { code: 'peer-failed', message: String(error?.message ?? error).slice(0, 300) } } })
          }
          return
        }

        // 跨机器：发一条消息并等回复
        if (endpoint === 'peer.say') {
          const args = body?.payload?.args ?? body?.payload ?? body?.args ?? body ?? {}
          const id = String(args.id ?? args.address ?? '')
          const sessionId = String(args.sessionId ?? '')
          const text = String(args.text ?? '')
          const list = await readPeers()
          const peer = list.find((item) => item.id === id || item.address === id)
          if (!peer) {
            send(res, 200, { type: 'server-response', rpcId, result: { ok: false, error: { code: 'no-peer', message: '没有这个节点' } } })
            return
          }
          try {
            const result = await sayToPeer(peer.address, { sessionId, text, timeoutMs: Number(args.timeoutMs ?? 120000) })
            await logLine(`peer.say ${peer.id} -> ${result.reply ? 'ok' : 'timeout'} ${result.elapsedMs}ms`)
            send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value: result } })
          } catch (error) {
            await logLine(`peer.say failed ${peer.id}: ${error?.message ?? error}`)
            send(res, 200, { type: 'server-response', rpcId, result: { ok: false, error: { code: 'peer-failed', message: String(error?.message ?? error).slice(0, 300) } } })
          }
          return
        }

        if (endpoint === 'peers.list') {
          const list = await readPeers()
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value: { peers: list } } })
          return
        }
        if (endpoint === 'peers.add') {
          const args = body?.payload?.args ?? body?.payload ?? body?.args ?? body ?? {}
          const { peer, error } = normalizePeer(args)
          if (error) {
            send(res, 200, { type: 'server-response', rpcId, result: { ok: false, error: { code: 'bad-request', message: error } } })
            return
          }
          const list = await readPeers()
          if (list.length >= PEERS_LIMIT) {
            send(res, 200, { type: 'server-response', rpcId, result: { ok: false, error: { code: 'too-many', message: `最多 ${PEERS_LIMIT} 个节点` } } })
            return
          }
          // 同一地址只留一条，避免用户连点两次出现重复行。
          const next = list.filter((item) => item.address !== peer.address)
          next.push(peer)
          await writePeers(next)
          await logLine(`peer added: ${peer.address}`)
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value: { peers: next } } })
          return
        }
        if (endpoint === 'peers.remove') {
          const args = body?.payload?.args ?? body?.payload ?? body?.args ?? body ?? {}
          const id = String(args.id ?? args.address ?? '')
          const list = await readPeers()
          const next = list.filter((item) => item.id !== id && item.address !== id)
          await writePeers(next)
          await logLine(`peer removed: ${id}`)
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value: { peers: next } } })
          return
        }

        if (endpoint === 'overview') {
          const value = await connectionOverview()
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value } })
          return
        }

        if (endpoint === 'cloudflare.config') {
          // 面板保存命名隧道配置：只校验文件与域名（用户已定：不做连通性探测）
          const args = body?.payload?.args ?? body?.payload ?? body?.args ?? body ?? {}
          const next = pickCloudflareConfig(args)
          if (next.mode === 'named') {
            const check = validateNamed(next)
            if (!check.ok) {
              send(res, 200, { type: 'server-response', rpcId, result: { ok: false, error: { code: 'bad-config', message: check.reason } } })
              return
            }
          }
          await writeModeFile(mergeModeConfig(await readModeFile(), { cloudflare: next }))
          // 配置变了就停旧建新并立刻启动新隧道
          if (cloudflareTunnel) {
            try { await cloudflareTunnel.stop() } catch { /* 忽略 */ }
            cloudflareTunnel = null
          }
          const activeNamed = await readNamedConfig()
          if (proxyPort && currentMode === 'cloudflare') {
            void cloudflareFor(proxyPort, activeNamed).start().catch((error) => {
              void logLine(`cloudflare start failed: ${error?.message ?? error}`)
            })
          }
          await logLine(`cloudflare.config 已保存：${next.mode}${next.hostname ? ` ${next.hostname}` : ''}`)
          const status = await modeStatus()
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value: status } })
          return
        }
        if (endpoint === 'mode.set') {
            // 分段计时：面板切连接方式慢的时候，靠这几行定位具体阶段。
            const modeSetStarted = Date.now()
            const modeSetLog = (stage) => void logLine(`mode.set ${stage} +${Date.now() - modeSetStarted}ms`)
          const args = body?.payload?.args ?? body?.payload ?? body?.args ?? body ?? {}
          const next = String(args.mode ?? '')
          if (!MODES.includes(next)) {
            send(res, 200, { type: 'server-response', rpcId, result: { ok: false, error: { code: 'bad-request', message: `unknown mode ${next}` } } })
            return
          }
          // Cloudflare 临时隧道按空闲定时回收；Pocket 中继默认后台常开保底，不再因切换模式被拆台。
          if (currentMode === 'cloudflare' && next !== 'cloudflare' && cloudflareTunnel) {
            scheduleCloudflareStop('切换到 ' + next)
          }
          currentMode = next
          const relayAlwaysOn = await readRelayAlwaysOn()
          void reconcileRelayStandby({ mode: next, port: proxyPort, relayAlwaysOn }).catch((error) => {
            void logLine(`relay reconcile failed: ${error?.message ?? error}`)
          })
          // 切回 Cloudflare：取消空闲停止并立刻异步拉起隧道，不等下一次轮询。
          if (next === 'cloudflare') {
            cancelCloudflareStop()
            if (proxyPort) {
              void readNamedConfig().then((named) => {
                return cloudflareFor(proxyPort, named).start()
              }).catch((error) => {
                void logLine(`cloudflare start failed: ${error?.message ?? error}`)
              })
            }
          }
          await saveMode(next)
            modeSetLog(`saved ${next}`)
          await logLine(`mode -> ${next}`)
          // 切到 Tailscale 时顺手把 serve 打开。**必须异步**：
          // Tailscale CLI 单次调用超时 8 秒，serve 还带轮询确认；同步等它会把
          // mode.set 拖到 16 秒，面板 RPC 先超时 → 用户看到「切了没反应」，
          // 而 mode.json 其实已经改了（2026-12-02 实测）。
          // 先回 starting，serve 在后台补；前端轮询（fastPoll + 2s）会拿到地址。
          if (next === 'tailscale') {
            // 后台补 serve 期间，让状态轮询跳过 serve 核对（否则第一次轮询还要等 8 秒）。
            serveCheckState.at = Date.now()
            void (async () => {
              const serve = await ensureTailscaleServe(proxyPort)
              modeSetLog(`serve ok=${serve.ok} url=${serve.url ?? serve.error}`)
              await logLine(`切到 tailscale 后 ensureServe: ${serve.ok ? serve.url : serve.error}`)
              // 把 serve 的真实地址写回 tailscale.json（覆盖用户手写的错端口配置）。
              if (serve.ok && serve.url) {
                try {
                  await mkdir(LOG_DIR, { recursive: true })
                  await writeFile(join(LOG_DIR, 'tailscale.json'),
                    JSON.stringify({ url: serve.url }, null, 2), { mode: 0o600 })
                  await logLine(`tailscale.json 已更新为 serve 实际地址: ${serve.url}`)
                } catch (error) {
                  await logLine(`写 tailscale.json 失败: ${error?.message ?? error}`)
                }
              }
            })().catch((error) => void logLine(`ensureServe 异常: ${error?.message ?? error}`))

            modeSetLog('about to respond (tailscale, serve 后台)')
            send(res, 200, {
              type: 'server-response',
              rpcId,
              result: {
                ok: true,
                value: {
                  mode: next, label: MODE_LABELS[next],
                  modes: MODES.map((id) => ({ id, label: MODE_LABELS[id] })),
                  address: null, qr: null, state: 'starting'
                }
              }
            })
            return
          }
          // Cloudflare 的隧道是异步的，这里只能回轻量状态（address=null），前端轮询补；
          // 其它方式状态查询只要 ~200ms，直接回完整状态 —— 否则面板要等下一次轮询（2 秒）
          // 才把地址显示出来，切换显得很慢（2026-11-25 反馈）。
          modeSetLog('about to respond')
          const value = next === 'cloudflare'
            ? { mode: next, label: MODE_LABELS[next], modes: MODES.map((id) => ({ id, label: MODE_LABELS[id] })), address: null, qr: null, state: 'starting' }
            : await modeStatus()
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value } })
          return
        }
        if (endpoint === 'mode.status') {
          const value = await modeStatus()
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value } })
          return
        }
        if (endpoint === 'update.status') {
          const value = await pluginUpdateStatus()
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value } })
          return
        }
        if (endpoint === 'relay.config') {
          const args = body?.payload?.args ?? body?.payload ?? body?.args ?? body ?? {}
          const existing = await readOrCreateRelayConfig()
          let next = { ...existing }
          let credsChanged = false
          if (typeof args.relayUrl === 'string' && args.relayUrl.trim()) {
            const normalized = normalizeRelayBaseURL(args.relayUrl)
            if (!normalized) {
              send(res, 200, { type: 'server-response', rpcId, result: { ok: false, error: { code: 'bad-request', message: 'Invalid relayUrl' } } })
              return
            }
            if (normalized !== next.relayUrl) {
              next.relayUrl = normalized
              credsChanged = true
            }
          }
          if (args.regenerate === true) {
            next = generateRelayCredentials({ relayUrl: next.relayUrl })
            credsChanged = true
          }
          if (credsChanged) {
            await saveRelayConfig(next)
          }
          const alwaysOnPatch = typeof args.alwaysOn === 'boolean'
            ? args.alwaysOn
            : (typeof args.relayAlwaysOn === 'boolean' ? args.relayAlwaysOn : null)
          if (alwaysOnPatch !== null) {
            await saveRelayAlwaysOn(alwaysOnPatch)
            await logLine(`relayAlwaysOn -> ${alwaysOnPatch}`)
          }
          const relayAlwaysOn = await readRelayAlwaysOn()
          if (credsChanged && relayClient) {
            relayClient.stop()
            relayClient = null
          }
          await reconcileRelayStandby({ mode: currentMode, port: proxyPort, relayAlwaysOn })
          const value = await modeStatus()
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value } })
          return
        }
        if (endpoint === 'pair.create') {
          const pairToken = generatePairToken()
          // 60 秒太短：从「看到二维码」到「手机上点开链接」要经过拿手机、开相机、
          // 扫、等隧道冷启动，实测很容易超时（用户反馈「显示配对已过期」）。
          // 放宽到 5 分钟，仍是一次连接的时间尺度，不会长期留后门。
          pairTokens.set(pairToken, { expiresAt: Date.now() + PAIR_TTL_MS })
          // 按当前连接方式取地址：Cloudflare 用 quick 隧道，Tailscale 用固定地址，
          // 都没有时回退到请求 Host（局域网直连）。
            let status = await modeStatus()
            if (status.mode === 'relay') {
              const cfg = await readOrCreateRelayConfig()
              if (proxyPort) await ensureRelayClient(proxyPort)
              const pairURL = buildRelayPairingURI({
                relayUrl: cfg.relayUrl,
                roomId: cfg.roomId,
                token: cfg.token,
                key: cfg.key,
                pairToken,
                name: osHostname(),
              })
              const qr = await QRCode.toDataURL(pairURL, { margin: 1, width: 360 })
              await logLine(`pair token created (relay): room=${cfg.roomId} relay=${cfg.relayUrl}`)
              send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value: { url: pairURL, qr, expiresIn: PAIR_TTL_MS / 1000 } } })
              return
            }
            // 这里必须**立刻返回**，不能等隧道：DSH 的 RPC 有超时，
            // 一旦阻塞超过它，面板会报 “invalid server-response failure”（2026-11-25 实测）。
            // 所以：没就绪 / 没探测通过 → 回 { retry: true }，由面板每 2 秒重试。
            if (status.mode === 'cloudflare' && !status.address) {
              send(res, 200, {
                type: 'server-response', rpcId,
                result: { ok: true, value: { retry: true, reason: 'starting', message: '隧道启动中…' } },
              })
              return
            }
            if (status.mode === 'cloudflare' && status.address) {
              // 探测失败不再阻塞出码：CF 边缘响应可能 2-3 秒，1.5s 的超时会被 abort，
              // 面板就一直转「正在生成二维码…」（2026-11-25 实测）。现在只记日志、照常出码。
              const target = `${status.address.replace(/\/$/, '')}/`
              const reach = await probe(target, { timeoutMs: 5000 })
              if (!reach.ok) {
                await logLine(`隧道地址暂不可达（${reach.status ?? reach.error}），仍照常出码`)
              }
            }
          // 决策交给纯函数（lib/pair-base.js），可被测试钉住：
          // Cloudflare 没就绪时**绝不回退局域网**，否则用户会以为在测 CF，实际扫到局域网。
          let base = resolvePairBase({
            mode: status.mode,
            address: status.address,
            lanIp: selectLanIPv4(),
            port: proxyPort,
          })
          if (!base && status.mode !== 'cloudflare') {
            // 其它方式（局域网/EasyTier）仍有 host 兜底：至少本机测试能用。
            const host = String(req.headers['x-dsh-original-host'] ?? req.headers.host ?? '')
            const forwardedProto = String(req.headers['x-forwarded-proto'] ?? '').split(',')[0].trim()
            const isLoopback = /^(127\.0\.0\.1|localhost|\[::1\])(:\d+)?$/i.test(host)
            base = `${forwardedProto || (isLoopback ? 'http' : 'https')}://${host}`
          }
          // **必须走插件自己的 /pair 端点**，不是根路径。
          // 之前生成的是 `${base}/?pair=`，代理会把它当普通请求转发给 DSH，
          // DSH 不认识 ?pair 参数 → 返回 401 → App 显示「无法到达电脑」。
          // 配对逻辑（校验 token、换 cookie）在 `${CHANNEL}/pair` 里（2026-11-15 定位）。
          // **App 的契约：根路径 + `?pair=`**，路径由 App 自己拼。
          // 见 ConnectionModel+Connect.swift：
          //   1. 从 URL 取 `?pair=` 的值
          //   2. POST 到 `url.appending(path: "dsh-pocket-ios/pair")`，body 用 `token=`
          //   3. 检查是否拿到 `dsh-auth*` cookie
          //
          // 所以这里必须给 `${base}/?pair=`：
          //   - 写成 `${base}${CHANNEL}/pair?...` → App 会 append 成双路径
          //   - 参数写成 `?token=` → App 会走 DSH launchToken 分支（那个每次重启都变，
          //     必然「sign in link 过期」）
          const pairURL = `${base}/?pair=${encodeURIComponent(pairToken)}`
          const qr = await QRCode.toDataURL(pairURL, { margin: 1, width: 360 })
          // 把生成的 URL 记下来（token 只留前 6 位），排查「扫出来的地址不对」时一眼可见
          await logLine(`pair token created: ${pairURL.replace(/pair=([^&]{6})[^&]*/, 'pair=$1…')}`)
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value: { url: pairURL, qr, expiresIn: PAIR_TTL_MS / 1000 } } })
          return
        }
        if (endpoint === 'pin.refresh') {
          const nextPin = randomPin()
          await setPin(nextPin)
          await logLine('pin refreshed')
          const value = await tailscaleStatus()
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value } })
          return
        }
        if (endpoint === 'pin.set') {
          const args = body?.payload?.args ?? body?.payload ?? body?.args ?? body ?? {}
          const requested = String(args.pin ?? '')
          if (!PIN_PATTERN.test(requested)) {
            send(res, 200, { type: 'server-response', rpcId, result: { ok: false, error: { code: 'bad-request', message: '密码需为 8-64 位英文字母或数字' } } })
            return
          }
          await setPin(requested)
          await logLine('pin set by user')
          const value = await tailscaleStatus()
          send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value } })
          return
        }
        if (endpoint !== 'tailscale.status') {
          send(res, 200, { type: 'server-response', rpcId, result: { ok: false, error: { code: 'bad-request', message: `unknown endpoint ${endpoint}` } } })
          return
        }
        // 面板只认这一个端点：返回统一形状（含 mode/modes/address/qr/state）。
        // 兼容旧字段：httpsUrl/pin 仍在 tailscaleStatus 里，需要的话单独取。
        const value = await modeStatus()
        send(res, 200, { type: 'server-response', rpcId, result: { ok: true, value } })
      } catch (error) {
        send(res, 200, { type: 'server-response', rpcId, result: { ok: false, error: { code: 'bad-request', message: String(error?.message ?? error) } } })
      }
    },
  }
  try {
    registerEffect(() => webServer.register(route), 'dsh-pocket-ios: 面板 RPC 路由')
    ctx?.logger?.info?.('dsh-pocket-ios: Tailscale RPC 已挂载 /dsh-pocket-ios/tailscale.status')

    // 说明：这里**不再**做「启动对齐 serve」。
    // 原因（2026-11-28 实测）：本段跑在端口探测之前，proxyPort 还是旧值（3091），
    // 会把 serve 从正确的 3096 重新指回 3091 → 手机 502。
    // serve 对齐只在 listen 回调里做一次（那里 proxyPort 已是内核分配的真实端口）。
  } catch (error) {
    ctx?.logger?.warn?.(`dsh-pocket-ios: 挂载 RPC 失败：${String(error?.message ?? error)}`)
  }

  // 插件移动端聚合。**用独立的 inject 作用域**：`pluginManager` 不可用时
  // 只是这个能力不挂载，PIN/配对/代理照常工作。
  // 教训来自 2026-11-16：给 dsh-plugin-panel 加工具时把注册写在主流程里，
  // 一抛错整个插件就不加载，所有路由变 405。
  try {
    if (typeof ctx?.inject === 'function') {
      ctx.inject(['pluginManager'], (scoped) => {
        const dispose = registerPluginAggregator(scoped)
        if (typeof scoped?.effect === 'function') {
          scoped.effect(() => dispose, 'dsh-pocket-ios: 插件移动端聚合')
        }
        scoped?.logger?.info?.('dsh-pocket-ios: 插件移动端聚合已挂载 /dsh-pocket/plugins/list')
      })
    } else if (ctx?.pluginManager) {
      registerPluginAggregator(ctx)
    } else {
      ctx?.logger?.warn?.('dsh-pocket-ios: 没有 pluginManager，插件聚合未挂载')
    }
  } catch (error) {
    ctx?.logger?.warn?.(`dsh-pocket-ios: 挂载插件聚合失败：${String(error?.message ?? error)}`)
  }

  registerEffect(() => startPushWatcher(), 'dsh-pocket-ios: 会话巡检')

    // ── Cloudflare 隧道自愈（2026-11-26）─────────────────────────────
    // cloudflared 静默退出后，插件内存里仍是「隧道已就绪」，面板/配对继续发同一张地址，
    // 而该域名已 NXDOMAIN；App 拿旧地址访问会收到 Cloudflare 的 "Origin DNS error" HTML，
    // 整页 HTML 被当 JSON 解析 → 界面喷一屏 <!doctype html>（用户实测）。
    // 以前是纯惰性启动（只有面板/配对触发），隧道死了没有入口会重启它。
    let cloudflareDisposed = false
    const ensureCloudflareAlive = async (reason) => {
      if (cloudflareDisposed) return
      try {
        currentMode = currentMode || await readMode()
        if (cloudflareDisposed || currentMode !== 'cloudflare' || !proxyPort) return
        const named = await readNamedConfig()
        if (cloudflareDisposed) return
        const tunnel = cloudflareFor(proxyPort, named)
        const snap = tunnel.status()
        if (snap.state === 'ready' && snap.url) return
        if (snap.state === 'starting') return
        if (snap.retryAfter && Date.now() < snap.retryAfter) return
        await logLine(`cloudflare 自愈（${reason}）：状态 ${snap.state}，重新拉起隧道`)
        if (cloudflareDisposed) return
        void tunnel.start().catch((error) => {
          void logLine(`cloudflare 自愈拉起失败: ${error?.message ?? error}`)
        })
      } catch (error) {
        void logLine(`cloudflare 自愈异常: ${error?.message ?? error}`)
      }
    }

    void ensureCloudflareAlive('启动')

    const cloudflareHealth = setInterval(() => { void ensureCloudflareAlive('定时检查') }, 60_000)
    cloudflareHealth.unref?.()
    registerEffect(() => () => {
      cloudflareDisposed = true
      clearInterval(cloudflareHealth)
    }, 'dsh-pocket-ios: cloudflare 隧道健康检查')

  registerEffect(() => attachStableProxy(ctx, route.handler), 'dsh-pocket-ios: 稳定入口')
}

/**
 * 推送巡检：每 10 秒扫一次活跃会话，发现「新的 turn/end 且用户没继续」就推 APNs。
 *
 * 为什么不用事件订阅：插件只注入了 connection / webServer，拿不到会话状态；
 * 而会话日志就在磁盘上，读尾部比接事件更直接（同一个数据源，dsh-net-record 已验证）。
 *
 * 失败一律静默：推送是锦上添花，不能因为它拖垮插件。
 */
function startPushWatcher() {
  const APNS_DIR = join(LOG_DIR, 'apns')
  const SESSIONS_DIR = join(homedir(), '.dsh', 'sessions')
  const stateFile = join(LOG_DIR, 'push-state.json')
  const SCAN_INTERVAL_MS = 10_000

  /** sessionId -> { lastTurnEndSeq, lastNotifiedAt } */
  let state = {}
  let tokenCache = null
  let running = true
  let timer

  async function loadState() {
    try {
      state = JSON.parse(await readFile(stateFile, 'utf8')) || {}
    } catch {
      state = {}
    }
  }

  async function persistState() {
    try {
      await mkdir(LOG_DIR, { recursive: true })
      await writeFile(stateFile, JSON.stringify(state))
    } catch { /* 状态丢了最多多推一次 */ }
  }

  /** 找 .p8 并建 token 缓存。凭证缺一个就返回 null（不推）。 */
  async function ensureTokenCache() {
    if (tokenCache) return tokenCache
    try {
      const entries = await readdir(APNS_DIR)
      const p8 = entries.find((name) => name.endsWith('.p8'))
      if (!p8) return null
      const keyId = p8.replace(/^AuthKey_/, '').replace(/\.p8$/, '')
      const teamId = process.env.DSH_APNS_TEAM_ID ?? 'T626DDUR47'
      const pem = await readFile(join(APNS_DIR, p8), 'utf8')
      tokenCache = new ProviderTokenCache({ keyId, teamId, privateKeyPem: pem })
      await logLine(`push: credentials loaded (key ${keyId})`)
      return tokenCache
    } catch {
      return null
    }
  }

  /**
   * 给这次尾部窗口里新出现的用户消息写连接标签。
   *
   * 为什么只用内存快照、过期就标 unknown：App 锁屏后 telemetry 会停，
   * 拿十年前的连接状态去标新消息比「不知道」更糟——会把人引到错误的方向。
   */
  async function recordConnectionTags(sessionId, events) {
    const tags = []
    for (const event of events) {
      const descriptor = messageDescriptor(event)
      if (!descriptor) continue
      if (taggedRpcIds.has(descriptor.rpcId)) continue
      const tag = buildTag({ sessionId, descriptor, snapshot: latestConnectionSnapshot })
      if (tag) tags.push(tag)
    }
    if (tags.length === 0) return
    try {
      await mkdir(LOG_DIR, { recursive: true })
      const lines = tags.map((tag) => JSON.stringify(tag)).join('\n') + '\n'
      await appendFile(join(LOG_DIR, 'connection-tags.jsonl'), lines, 'utf8')
      for (const tag of tags) rememberTagged(tag.rpcId)
      await logLine(`connection tags: +${tags.length}`)
    } catch (error) {
      await logLine(`connection tags failed: ${error?.message ?? error}`)
    }
  }

  async function pushOnce() {
    // 只做一件事：扫会话、给新消息记连接标签。
    // 推送（APNs）已移除——凭证归属决定了它对普通用户不可用，详见
    // ~/projects/skill/代码编写规范/ios踩坑记录.md 第 29 条。
    const sessions = listActiveSessionFiles(SESSIONS_DIR, { sinceMs: 30 * 60 * 1000 })
    for (const session of sessions) {
      const events = readTailEvents(session.file)
      if (events.length === 0) continue
      await recordConnectionTags(session.sessionId, events)
    }
  }

  async function loop() {
    if (!running) return
    try {
      await pushOnce()
    } catch (error) {
      await logLine(`push watcher error: ${error?.message ?? error}`)
    }
    if (running) timer = setTimeout(loop, SCAN_INTERVAL_MS)
  }

  loadState().then(loop).catch(() => { /* 巡检永不阻塞插件 */ })
  return () => {
    running = false
    clearTimeout(timer)
  }
}
