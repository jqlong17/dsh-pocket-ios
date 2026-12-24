/**
 * `npx dsh-pocket-ios@latest acp` — 一键把 Google Antigravity (`agy acp`) 或任意 ACP Agent
 * 接入 DSH Pocket iOS：支持局域网 / Tailscale / Cloudflare（临时+固定域名）/ EasyTier，
 * 在终端打印配对二维码与 8 位密码。
 */
import { execFile } from 'node:child_process'
import { tailscaleChildEnv } from '../dsh-auth.js'
import { existsSync } from 'node:fs'
import { chmod, mkdir, readFile, writeFile } from 'node:fs/promises'
import { promisify } from 'node:util'
import { homedir as osHomedir, hostname as osHostname } from 'node:os'
import { join as joinPath } from 'node:path'
import { fileURLToPath } from 'node:url'
import { selectLanIPv4 } from '../lan.js'
import { CloudflareTunnel } from '../cloudflare.js'
import { validateNamed } from '../cloudflare-named.js'
import {
  DEFAULT_RELAY_URL,
  buildRelayPairingURI,
  createRelayClient,
  generateRelayCredentials,
  normalizeRelayBaseURL
} from '../relay.js'
import { AcpClient, parseAcpCommandSpec } from './acp-client.js'
import { createDesktopMirror } from './desktop-mirror.js'
import { createAcpSessionStore } from './acp-session-store.js'
import { createPocketBridgeServer } from './pocket-server.js'
import {
  clearDaemonState,
  fetchDaemonHealth,
  getAcpDaemonStatus,
  installAndStartDaemon,
  requestDaemonPairUrl,
  stopAcpDaemon,
  writeDaemonState
} from './daemon.js'

/** 独立持久化 ACP 专用 E2EE 中继配置（~/.pocket-acp-bridge/relay.json，0600），与 DSH Desktop 隔离。 */
export async function readOrCreateAcpRelayConfig(stateDir, relayUrlOverride = null) {
  const file = joinPath(stateDir, 'relay.json')
  const desiredRelayUrl = relayUrlOverride
    ? (normalizeRelayBaseURL(relayUrlOverride) || DEFAULT_RELAY_URL)
    : null
  try {
    const raw = await readFile(file, 'utf8')
    const parsed = JSON.parse(raw)
    if (parsed?.roomId && parsed?.token && parsed?.key) {
      const normalized = {
        relayUrl: desiredRelayUrl || normalizeRelayBaseURL(parsed.relayUrl || DEFAULT_RELAY_URL) || DEFAULT_RELAY_URL,
        roomId: String(parsed.roomId),
        token: String(parsed.token),
        key: String(parsed.key)
      }
      if (desiredRelayUrl && desiredRelayUrl !== parsed.relayUrl) {
        await writeFile(file, JSON.stringify(normalized, null, 2), { mode: 0o600 })
        await chmod(file, 0o600).catch(() => {})
      }
      return normalized
    }
  } catch { /* not created yet */ }
  const created = generateRelayCredentials({ relayUrl: desiredRelayUrl || DEFAULT_RELAY_URL })
  await mkdir(stateDir, { recursive: true })
  await writeFile(file, JSON.stringify(created, null, 2), { mode: 0o600 })
  await chmod(file, 0o600).catch(() => {})
  return created
}

const execFileP = promisify(execFile)
const ACP_SUBCOMMANDS = new Set(['stop', 'status', 'qr'])

/** 避开 DSH 常用的 3091–3095，减少同机运行时的端口撞车。 */
export const DEFAULT_ACP_PORT = 3098

/** 把 --url 传入的 https://acp.example.com 或裸域名规整为 hostname。 */
export function extractCloudflareHostname(raw) {
  const text = String(raw ?? '').trim()
  if (!text) return ''
  return text.replace(/^https?:\/\//i, '').replace(/\/+$/, '')
}

export function resolveCloudflareNamedConfig({ publicUrl, cloudflareToken } = {}) {
  const token = String(cloudflareToken ?? '').trim()
  if (!token) return null
  const hostname = extractCloudflareHostname(publicUrl)
  if (!hostname) {
    return {
      ok: false,
      reason: '使用 --cloudflare-token 时需要同时传 --url https://<你的固定域名>（例如 --url https://acp.example.com）'
    }
  }
  return validateNamed({ hostname, token })
}

export function parseAcpArgs(argv = []) {
  const opts = {
    action: 'run', // run | stop | status | qr
    daemon: false,
    port: Number(process.env.POCKET_ACP_PORT || DEFAULT_ACP_PORT) || DEFAULT_ACP_PORT,
    host: process.env.POCKET_ACP_HOST || '0.0.0.0',
    publicUrl: process.env.POCKET_ACP_PUBLIC_URL || null,
    tailscale: false,
    tailscalePort: 8444,
    cloudflare: false,
    cloudflareToken: process.env.POCKET_ACP_CLOUDFLARE_TOKEN || null,
    relay: process.env.POCKET_ACP_NO_RELAY === '1' ? false : true,
    relayPrimary: false,
    relayUrl: process.env.POCKET_ACP_RELAY_URL || DEFAULT_RELAY_URL,
    name: process.env.POCKET_ACP_NAME || null,
    cwd: process.env.POCKET_ACP_CWD || process.cwd(),
    command: process.env.ACP_COMMAND || null,
    commandArgs: null,
    pngPath: null,
    noQr: false,
    help: false
  }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === 'acp') continue
    if (!a.startsWith('-') && ACP_SUBCOMMANDS.has(a) && opts.action === 'run') {
      opts.action = a
      continue
    }
    if (a === '-h' || a === '--help') opts.help = true
    else if (a === '-d' || a === '--daemon' || a === '--background') opts.daemon = true
    else if (a === '-p' || a === '--port') opts.port = Number(argv[++i]) || opts.port
    else if (a === '--host') opts.host = String(argv[++i] || opts.host)
    else if (a === '--url' || a === '--public-url') opts.publicUrl = String(argv[++i] || '')
    else if (a === '--tailscale') opts.tailscale = true
    else if (a === '--tailscale-port') opts.tailscalePort = Number(argv[++i]) || 8444
    else if (a === '--cloudflare' || a === '--cf') opts.cloudflare = true
    else if (a === '--cloudflare-token' || a === '--cf-token') opts.cloudflareToken = String(argv[++i] || '')
    else if (a === '--relay') { opts.relay = true; opts.relayPrimary = true }
    else if (a === '--no-relay') { opts.relay = false; opts.relayPrimary = false }
    else if (a === '--relay-url') opts.relayUrl = normalizeRelayBaseURL(String(argv[++i] || '')) || opts.relayUrl
    else if (a === '--name') opts.name = String(argv[++i] || '') || opts.name
    else if (a === '--cwd') opts.cwd = String(argv[++i] || opts.cwd)
    else if (a === '--cmd' || a === '--agent') opts.command = String(argv[++i] || '')
    else if (a === '--png') opts.pngPath = String(argv[++i] || `acp-pair-${Date.now()}.png`)
    else if (a === '--no-qr') opts.noQr = true
  }
  return opts
}

export function resolveTailscaleBinary() {
  const macApp = '/Applications/Tailscale.app/Contents/MacOS/Tailscale'
  if (existsSync(macApp)) return macApp
  return 'tailscale'
}

async function detectTailscaleServeUrl(localPort) {
  const bin = resolveTailscaleBinary()
  try {
    const { stdout } = await execFileP(bin, ['serve', 'status'], { timeout: 4000, env: tailscaleChildEnv() })
    const lines = String(stdout ?? '').split('\n')
    let currentHttps = null
    for (const line of lines) {
      const m = line.match(/^(https:\/\/[^\s]+)/)
      if (m) currentHttps = m[1].replace(/\/+$/, '')
      if (currentHttps && line.includes(`127.0.0.1:${localPort}`)) {
        return currentHttps
      }
    }
  } catch { /* tailscale unavailable */ }
  return null
}

async function setupTailscaleServe(localPort, httpsPort = 8444) {
  const bin = resolveTailscaleBinary()
  await execFileP(bin, ['serve', '--bg', `--https=${httpsPort}`, `http://127.0.0.1:${localPort}`], {
    timeout: 8000,
    env: tailscaleChildEnv(),
  })
  const mapped = await detectTailscaleServeUrl(localPort)
  if (mapped) return mapped
  const { stdout } = await execFileP(bin, ['status', '--json'], { timeout: 4000, env: tailscaleChildEnv() })
  const dns = JSON.parse(stdout)?.Self?.DNSName?.replace(/\.$/, '')
  return dns ? `https://${dns}:${httpsPort}` : null
}

export function printAcpHelp() {
  console.log(`用法: npx dsh-pocket-ios@latest acp [子命令] [选项]

一键启动标准 ACP 协议桥接服务，把电脑上的 AI 编程 Agent（Claude Code、Codex、
Gemini CLI、Antigravity 等）接入手机上的 DSH Pocket iOS。

子命令:
  （省略）                      启动桥接服务（加 --daemon 后台常驻并开机自启，推荐）
  status                        查看后台服务运行状态、地址与日志路径
  qr [--relay]                  为正在运行的后台服务重新打印配对二维码（加 --relay 出中继二维码）
  stop                          停止后台服务并取消开机自启

选项:
  -d, --daemon                  后台常驻运行并设为开机自启（macOS 无需 sudo，出码后可关闭终端）
  -p, --port <端口>             本地监听端口（默认 ${DEFAULT_ACP_PORT}）
      --host <地址>             监听网卡（默认 0.0.0.0，支持同 Wi-Fi 局域网直连）
      --relay                   以 Pocket 中继 (E2EE) 为主二维码（免 VPN；后台默认已常开保底）
      --no-relay                关闭后台 Pocket 中继 (E2EE) 保底（纯内网/高隐私场景）
      --relay-url <地址>        自定义中继服务器地址（默认 ${DEFAULT_RELAY_URL}）
      --tailscale               自动通过 Tailscale Serve 暴露 HTTPS（默认端口 8444，外出推荐）
      --tailscale-port <端口>   Tailscale HTTPS 端口（默认 8444）
      --cloudflare              启动 Cloudflare 临时隧道（零配置，重启地址会变）
      --cloudflare-token <T>    启动 Cloudflare 固定域名隧道（需配合 --url https://<域名>）
      --url <地址>              对外访问地址（固定域名 / EasyTier 虚拟 IP 等）
      --name <名称>             手机端显示的主机名称（默认自动取 Agent 名称 + 主机名）
      --cwd <目录>              默认工作区目录（默认当前目录）
      --cmd <命令>              指定 ACP 启动命令（支持带参数，如 "npx -y @zed-industries/claude-code-acp"）
      --png <路径>              额外保存二维码 PNG 图片
      --no-qr                   只打印地址与访问密码，不打印终端二维码
  -h, --help                    显示帮助

常见 Agent 启动示例（可追加 --tailscale / --cloudflare / --daemon）:
  Claude Code  npx dsh-pocket-ios@latest acp --cmd "npx -y @zed-industries/claude-code-acp" --daemon
  Codex        npx dsh-pocket-ios@latest acp --cmd "npx -y @zed-industries/codex-acp" --daemon
  Gemini CLI   npx dsh-pocket-ios@latest acp --cmd "gemini --experimental-acp" --daemon
  Antigravity  npx dsh-pocket-ios@latest acp --daemon

四种连接方式示例（均已带 --daemon 后台常驻 + 开机自启）:
  局域网       npx dsh-pocket-ios@latest acp --daemon
  Tailscale    npx dsh-pocket-ios@latest acp --tailscale --daemon
  Cloudflare   npx dsh-pocket-ios@latest acp --cloudflare --daemon
               npx dsh-pocket-ios@latest acp --cloudflare-token <TOKEN> --url https://<域名> --daemon
  EasyTier     npx dsh-pocket-ios@latest acp --url http://<EasyTier虚拟IP>:${DEFAULT_ACP_PORT} --daemon
`)
}

async function printPairBanner({ agentLabel, modeLabel, port, publicBase, pin, pairUrl, relaySummary, pngPath, noQr }) {
  console.log('')
  console.log('  DSH Pocket iOS · ACP 多 Agent 桥接已就绪')
  console.log('  ' + '─'.repeat(54))
  console.log(`  Agent     ${agentLabel}`)
  console.log(`  连接方式  ${modeLabel}`)
  console.log(`  本地端口  127.0.0.1:${port}`)
  console.log(`  电脑地址  ${publicBase}`)
  if (relaySummary) {
    console.log(`  中继保底  ${relaySummary}`)
  }
  console.log(`  访问密码  ${pin}`)
  console.log(`  配对链接  ${pairUrl}`)
  console.log('  ' + '─'.repeat(54))

  if (pngPath) {
    const QRCode = (await import('qrcode')).default
    await QRCode.toFile(pngPath, pairUrl, { width: 720, margin: 2 })
    console.log(`  二维码已保存到：${pngPath}`)
  }

  if (!noQr) {
    const QRCode = (await import('qrcode')).default
    const art = await QRCode.toString(pairUrl, { type: 'terminal', small: true, margin: 1 })
    console.log('')
    console.log(art)
  }

  console.log('  在手机上打开 DSH Pocket iOS：')
  console.log('    • 进入「设置 → 连接 ACP Agent」扫上方二维码')
  console.log('    • 或展开手动输入，填入上方电脑地址与 8 位访问密码')
}

export async function runAcpCommand(argv = []) {
  const opts = parseAcpArgs(argv)
  if (opts.help) {
    printAcpHelp()
    return
  }

  const stateDir = joinPath(osHomedir(), '.pocket-acp-bridge')

  if (opts.action === 'stop') {
    const res = await stopAcpDaemon({ stateDir })
    console.log('')
    console.log(res.stopped
      ? '  ✅ 已停止 ACP 桥接后台服务并取消开机自启。'
      : '  当前没有正在运行的 ACP 桥接后台服务。')
    console.log('')
    return
  }

  if (opts.action === 'status') {
    const info = await getAcpDaemonStatus({ stateDir })
    console.log('')
    console.log('  DSH Pocket iOS · ACP 桥接后台服务状态')
    console.log('  ' + '─'.repeat(54))
    console.log(`  运行状态  ${info.running ? '运行中 ✅' : (info.alive ? '启动中 / 端口未就绪' : '未运行')}`)
    console.log(`  开机自启  ${info.autoStartInstalled ? '已启用 ✅' : '未启用'}`)
    if (info.state) {
      console.log(`  进程 PID  ${info.state.pid ?? '—'}`)
      console.log(`  连接方式  ${info.state.modeLabel ?? '—'}`)
      console.log(`  本地端口  127.0.0.1:${info.state.port ?? '—'}`)
      console.log(`  电脑地址  ${info.state.publicBase ?? '—'}`)
    }
    const relay = info.health?.relay
    if (relay) {
      const rState = !relay.enabled
        ? '已关闭（--no-relay）'
        : (relay.state === 'connected' ? '在线 ✅' : (relay.state === 'error' ? `重连中 (${relay.error || 'error'})` : '连接中…'))
      console.log(`  中继保底  ${rState}${relay.roomId ? ` · ${relay.relayUrl} (room=${relay.roomId})` : ''}`)
    }
    console.log(`  日志文件  ${info.logPath}`)
    if (info.plistPath) console.log(`  自启配置  ${info.plistPath}`)
    console.log('  ' + '─'.repeat(54))
    console.log('')
    return
  }

  if (opts.action === 'qr') {
    const info = await getAcpDaemonStatus({ stateDir })
    if (!info.running || !info.state?.port) {
      console.error('\n⚠️  当前没有正在运行的 ACP 桥接后台服务。')
      console.error('   请先运行：npx dsh-pocket-ios@latest acp --daemon\n')
      process.exitCode = 1
      return
    }
    const wantRelay = Boolean(opts.relayPrimary)
    const pairUrl = await requestDaemonPairUrl(info.state.port, info.state.publicBase, { relay: wantRelay })
    if (!pairUrl) {
      console.error(wantRelay
        ? '\n⚠️  生成中继配对链接失败（请确认服务未开启 --no-relay）：' + info.logPath + '\n'
        : '\n⚠️  生成配对链接失败，请检查后台日志：' + info.logPath + '\n')
      process.exitCode = 1
      return
    }
    const health = await fetchDaemonHealth(info.state.port)
    const relaySummary = health?.relay?.enabled
      ? `${health.relay.state === 'connected' ? '在线 ✅' : '连接中…'} · ${health.relay.relayUrl}`
      : '已关闭'
    await printPairBanner({
      agentLabel: info.state.agentLabel || 'ACP Agent',
      modeLabel: wantRelay ? 'Pocket 中继 (E2EE)' : (info.state.modeLabel || '后台常驻'),
      port: info.state.port,
      publicBase: wantRelay ? (health?.relay?.relayUrl || DEFAULT_RELAY_URL) : info.state.publicBase,
      pin: info.state.pin || '（见首次启动记录）',
      pairUrl,
      relaySummary,
      pngPath: opts.pngPath,
      noQr: opts.noQr
    })
    console.log('')
    return
  }

  // 若传了 --cloudflare-token，启动前即刻校验域名与 Token 格式，避免空等 Agent 启动后才报错。
  const namedCfCheck = opts.cloudflareToken
    ? resolveCloudflareNamedConfig({ publicUrl: opts.publicUrl, cloudflareToken: opts.cloudflareToken })
    : null
  if (namedCfCheck && !namedCfCheck.ok) {
    console.error(`\n⚠️  Cloudflare 固定域名参数无效：${namedCfCheck.reason}\n`)
    process.exitCode = 1
    return
  }

  // --daemon：安装用户级 LaunchAgent（macOS 开机自启，无需 sudo），等待后台就绪并直接出码后退出
  if (opts.daemon) {
    const binPath = fileURLToPath(new URL('../../bin/dsh-pocket-ios.js', import.meta.url))
    console.log('')
    console.log('  正在启动 ACP 桥接后台常驻服务并配置开机自启...')
    try {
      const result = await installAndStartDaemon({ binPath, opts, stateDir })
      await printPairBanner({
        agentLabel: result.state.agentLabel || 'ACP Agent',
        modeLabel: opts.relayPrimary ? 'Pocket 中继 (E2EE)' : (result.state.modeLabel || '局域网直连'),
        port: result.state.port,
        publicBase: opts.relayPrimary ? (opts.relayUrl || DEFAULT_RELAY_URL) : result.state.publicBase,
        pin: result.state.pin,
        pairUrl: result.pairUrl,
        relaySummary: opts.relay === false ? '已关闭（--no-relay）' : `${opts.relayUrl || DEFAULT_RELAY_URL}（后台常开，支持 acp qr --relay）`,
        pngPath: opts.pngPath,
        noQr: opts.noQr
      })
      console.log('')
      console.log(result.autoStart
        ? '  ✅ 已在后台运行并设为开机自启，现在可以直接关闭此终端窗口。'
        : '  ✅ 已在后台运行，现在可以直接关闭此终端窗口。')
      console.log(`  日志文件：${result.logPath}`)
      console.log('  常用管理：')
      console.log('    重新出码  npx dsh-pocket-ios@latest acp qr')
      console.log('    中继出码  npx dsh-pocket-ios@latest acp qr --relay')
      console.log('    查看状态  npx dsh-pocket-ios@latest acp status')
      console.log('    停止服务  npx dsh-pocket-ios@latest acp stop')
      console.log('')
    } catch (err) {
      console.error(`\n⚠️  启动后台服务失败：${err?.message ?? err}\n`)
      process.exitCode = 1
    }
    return
  }

  const logger = {
    emit(level, scope, event, detail = '') {
      if (level === 'DEBUG' && process.env.DEBUG !== '1') return
      if (level === 'WARN' || level === 'ERROR' || process.env.DEBUG === '1') {
        const ts = new Date().toISOString()
        process.stderr.write(`[${ts}] [${level}] ${scope}.${event}${detail ? ` ${detail}` : ''}\n`)
      }
    }
  }

  const spec = parseAcpCommandSpec(opts.command)
  const acpArgs = opts.commandArgs ?? spec.args
  const acpDisplayCmd = [spec.command, ...acpArgs].join(' ')
  const acpClient = new AcpClient({ command: spec.command, args: acpArgs, cwd: opts.cwd, logger })
  // 仅当连接 Antigravity 时挂载桌面镜像，避免接入 Claude Code / Codex / Gemini CLI 时会话串台。
  const desktopMirror = spec.isAntigravity ? createDesktopMirror() : null
  const sessions = createAcpSessionStore({ acpClient, desktopMirror, defaultCwd: opts.cwd, stateDir, logger })

  // 先尝试连接 ACP Agent，给出清晰的初始化状态
  let agentLabel = spec.command
  let resolvedMachineName = opts.name
  try {
    const info = await acpClient.ensureReady()
    if (info?.name) agentLabel = `${info.name}${info.version ? ` ${info.version}` : ''}`
    if (!resolvedMachineName) {
      const prefix = info?.name || (spec.isAntigravity ? 'Antigravity' : 'ACP')
      resolvedMachineName = `${prefix} (${osHostname()})`
    }
  } catch (err) {
    console.error(`\n⚠️  启动 ACP 进程（${acpDisplayCmd}）失败：${err?.message ?? err}`)
    console.error('   排查建议：')
    console.error('   • Claude Code：npx dsh-pocket-ios@latest acp --cmd "npx -y @zed-industries/claude-code-acp"')
    console.error('   • Codex：      npx dsh-pocket-ios@latest acp --cmd "npx -y @zed-industries/codex-acp"')
    console.error('   • Gemini CLI： npx dsh-pocket-ios@latest acp --cmd "gemini --experimental-acp"')
    console.error('   • Antigravity：确认已安装 agy CLI 且已登录\n')
    process.exitCode = 1
    return
  }

  // Pocket E2EE 中继后台保底（默认开启；独立配置 ~/.pocket-acp-bridge/relay.json）
  let relayCfg = null
  let relayClient = null
  const getRelayStatus = () => {
    if (opts.relay === false) {
      return { enabled: false, state: 'disabled', relayUrl: opts.relayUrl, roomId: null, clientOnline: false, clientCount: 0, error: null }
    }
    const st = relayClient ? relayClient.status() : null
    return {
      enabled: true,
      state: st?.state ?? 'connecting',
      relayUrl: st?.relayUrl ?? relayCfg?.relayUrl ?? opts.relayUrl,
      roomId: st?.roomId ?? relayCfg?.roomId ?? null,
      clientOnline: Boolean(st?.clientOnline),
      clientCount: Number(st?.clientCount ?? 0),
      error: st?.error ?? null
    }
  }
  const buildRelayPairUrl = (pairToken) => {
    if (opts.relay === false || !relayCfg) return null
    return buildRelayPairingURI({
      relayUrl: relayCfg.relayUrl,
      roomId: relayCfg.roomId,
      token: relayCfg.token,
      key: relayCfg.key,
      pairToken,
      name: resolvedMachineName
    })
  }

  // 尝试端口绑定（被占用时自动顺延空闲端口）
  let server
  try {
    server = await createPocketBridgeServer({
      host: opts.host,
      port: opts.port,
      machineName: resolvedMachineName,
      sessions,
      logger,
      getRelayStatus,
      buildRelayPairUrl
    })
  } catch (err) {
    if (err?.code === 'EADDRINUSE') {
      server = await createPocketBridgeServer({
        host: opts.host,
        port: 0,
        machineName: resolvedMachineName,
        sessions,
        logger,
        getRelayStatus,
        buildRelayPairUrl
      })
    } else {
      throw err
    }
  }

  if (opts.relay !== false) {
    try {
      relayCfg = await readOrCreateAcpRelayConfig(stateDir, opts.relayUrl)
      relayClient = createRelayClient({
        relayUrl: relayCfg.relayUrl,
        roomId: relayCfg.roomId,
        token: relayCfg.token,
        key: relayCfg.key,
        localBaseUrl: `http://127.0.0.1:${server.port}`,
        log: (msg) => logger.emit('INFO', 'acp.relay', 'log', msg)
      })
      relayClient.start()
      logger.emit('INFO', 'acp.relay', 'started', `room=${relayCfg.roomId} relay=${relayCfg.relayUrl}`)
    } catch (err) {
      logger.emit('WARN', 'acp.relay', 'start_failed', String(err?.message ?? err))
    }
  }

  // 解析对外访问地址：
  // --cloudflare-token > --cloudflare > 显式 --url > --tailscale > 已有 Tailscale Serve > 局域网 IPv4 > 127.0.0.1
  let publicBase = null
  let modeLabel = '自定义地址'
  let cfTunnel = null
  const cfLog = (line) => logger.emit('INFO', 'acp.cloudflare', 'log', line)

  if (namedCfCheck?.ok) {
    process.stdout.write(`  正在启动 Cloudflare 固定域名隧道（${namedCfCheck.address}）...\n`)
    cfTunnel = new CloudflareTunnel({
      port: server.port,
      named: { address: namedCfCheck.address, args: namedCfCheck.args, external: false },
      log: cfLog
    })
    try {
      publicBase = await cfTunnel.start()
      modeLabel = 'Cloudflare 固定域名'
    } catch (err) {
      console.error(`\n⚠️  Cloudflare 固定域名隧道启动失败：${err?.message ?? err}\n`)
      await Promise.allSettled([cfTunnel.stop(), server.close(), acpClient.close()])
      process.exitCode = 1
      return
    }
  } else if (opts.cloudflare) {
    process.stdout.write('  正在启动 Cloudflare 临时隧道（首次会自动下载 cloudflared）...\n')
    cfTunnel = new CloudflareTunnel({ port: server.port, log: cfLog })
    try {
      publicBase = await cfTunnel.start()
      modeLabel = 'Cloudflare 临时隧道'
    } catch (err) {
      console.error(`  ⚠️ Cloudflare 临时隧道启动失败，回退局域网：${err?.message ?? err}`)
      await cfTunnel.stop().catch(() => {})
      cfTunnel = null
    }
  } else if (opts.publicUrl) {
    publicBase = opts.publicUrl.replace(/\/+$/, '')
    modeLabel = '自定义地址 / EasyTier'
  }

  if (!publicBase && opts.tailscale) {
    try {
      publicBase = await setupTailscaleServe(server.port, opts.tailscalePort)
      modeLabel = `Tailscale HTTPS (:${opts.tailscalePort})`
    } catch (err) {
      console.error(`  ⚠️ Tailscale Serve 配置失败，回退局域网：${err?.message ?? err}`)
    }
  }
  if (!publicBase) {
    const existingTs = await detectTailscaleServeUrl(server.port)
    if (existingTs) {
      publicBase = existingTs
      modeLabel = 'Tailscale HTTPS'
    }
  }
  if (!publicBase) {
    const lanIp = selectLanIPv4()
    if (lanIp) {
      publicBase = `http://${lanIp}:${server.port}`
      modeLabel = '局域网直连（同 Wi-Fi）'
    } else {
      publicBase = `http://127.0.0.1:${server.port}`
      modeLabel = '本机回环'
    }
  }

  // 写入当前运行状态，供 `--daemon` 握手以及 `acp status` / `acp qr` 消费
  await writeDaemonState(stateDir, {
    pid: process.pid,
    port: server.port,
    publicBase,
    modeLabel,
    agentLabel,
    pin: server.pin,
    relayEnabled: opts.relay !== false,
    relayRoomId: relayCfg?.roomId ?? null,
    startedAt: Date.now()
  }).catch(() => {})

  const pair = server.createPairToken(publicBase)
  const displayPairUrl = opts.relayPrimary ? (buildRelayPairUrl(pair.pairToken) || pair.url) : pair.url
  const displayModeLabel = opts.relayPrimary ? 'Pocket 中继 (E2EE)' : modeLabel
  const displayPublicBase = opts.relayPrimary ? (relayCfg?.relayUrl || opts.relayUrl) : publicBase
  const relaySummary = opts.relay === false
    ? '已关闭（--no-relay）'
    : `${relayCfg?.relayUrl || opts.relayUrl}（后台常开，可用 acp qr --relay 出码）`

  await printPairBanner({
    agentLabel,
    modeLabel: displayModeLabel,
    port: server.port,
    publicBase: displayPublicBase,
    pin: server.pin,
    pairUrl: displayPairUrl,
    relaySummary,
    pngPath: opts.pngPath,
    noQr: opts.noQr
  })

  console.log('')
  console.log('  全部连接方式命令（加 --daemon 可后台常驻并开机自启，关终端不断连）：')
  console.log('    Pocket 中继  npx dsh-pocket-ios@latest acp --relay --daemon')
  console.log('    局域网       npx dsh-pocket-ios@latest acp --daemon')
  console.log('    Tailscale    npx dsh-pocket-ios@latest acp --tailscale --daemon')
  console.log('    Cloudflare   npx dsh-pocket-ios@latest acp --cloudflare --daemon')
  console.log('                 npx dsh-pocket-ios@latest acp --cloudflare-token <TOKEN> --url https://<域名> --daemon')
  console.log(`    EasyTier     npx dsh-pocket-ios@latest acp --url http://<EasyTier虚拟IP>:${DEFAULT_ACP_PORT} --daemon`)
  console.log('  按 Ctrl+C 停止服务。')
  console.log('')

  await new Promise((resolve) => {
    const stop = () => {
      void Promise.allSettled([
        clearDaemonState(stateDir, process.pid),
        relayClient ? Promise.resolve(relayClient.stop()) : Promise.resolve(),
        cfTunnel ? cfTunnel.stop() : Promise.resolve(),
        server.close(),
        acpClient.close()
      ]).then(resolve)
    }
    process.once('SIGINT', stop)
    process.once('SIGTERM', stop)
  })
}
