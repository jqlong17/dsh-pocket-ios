/**
 * Antigravity / ACP 桥接的后台常驻与开机自启管理。
 *
 * macOS 使用用户级 LaunchAgent（~/Library/LaunchAgents/com.ruska.dsh-pocket-ios.acp.plist）：
 * - 无需 sudo，以当前用户身份运行，可直接访问 ~/.gemini/antigravity、agy、Tailscale、cloudflared；
 * - RunAtLoad=true（开机登录自动启动）+ KeepAlive=true（意外退出自动拉起）；
 * - 终端执行 `--daemon` 后会等待后台进程就绪并立刻打印配对二维码，随后正常退出，终端可直接关闭。
 */
import { execFile, spawn } from 'node:child_process'
import { existsSync } from 'node:fs'
import { mkdir, open, readFile, rm, writeFile } from 'node:fs/promises'
import { homedir as osHomedir } from 'node:os'
import { dirname, join } from 'node:path'
import { promisify } from 'node:util'

const execFileP = promisify(execFile)

export const ACP_DAEMON_LABEL = 'com.ruska.dsh-pocket-ios.acp'

export function acpPlistPath(home = osHomedir()) {
  return join(home, 'Library', 'LaunchAgents', `${ACP_DAEMON_LABEL}.plist`)
}

export function acpDaemonStatePath(stateDir) {
  return join(stateDir, 'daemon-state.json')
}

export function acpDaemonLogPath(stateDir) {
  return join(stateDir, 'daemon.log')
}

export function buildDaemonPathEnv(currentPath = process.env.PATH ?? '', home = osHomedir()) {
  const parts = [
    ...String(currentPath || '').split(':'),
    join(home, '.local', 'bin'),
    '/opt/homebrew/bin',
    '/usr/local/bin',
    '/usr/bin',
    '/bin',
    '/usr/sbin',
    '/sbin'
  ].map((s) => s.trim()).filter(Boolean)
  return [...new Set(parts)].join(':')
}

export function buildDaemonForwardArgs(opts = {}) {
  const args = ['acp', '--port', String(opts.port || 3098), '--no-qr']
  if (opts.host && opts.host !== '0.0.0.0') args.push('--host', String(opts.host))
  if (opts.tailscale) args.push('--tailscale')
  if (opts.tailscale && opts.tailscalePort && Number(opts.tailscalePort) !== 8444) {
    args.push('--tailscale-port', String(opts.tailscalePort))
  }
  if (opts.cloudflare) args.push('--cloudflare')
  if (opts.cloudflareToken) args.push('--cloudflare-token', String(opts.cloudflareToken))
  if (opts.publicUrl) args.push('--url', String(opts.publicUrl))
  if (opts.relay === false) args.push('--no-relay')
  else if (opts.relayPrimary) args.push('--relay')
  if (opts.relayUrl && opts.relayUrl !== 'wss://relay.pobbot.com') {
    args.push('--relay-url', String(opts.relayUrl))
  }
  if (opts.name) args.push('--name', String(opts.name))
  if (opts.cwd) args.push('--cwd', String(opts.cwd))
  if (opts.command) args.push('--cmd', String(opts.command))
  return args
}

function xmlEscape(value) {
  return String(value ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
}

export function buildLaunchAgentPlist({
  nodePath,
  binPath,
  args,
  cwd,
  logPath,
  envPath,
  home = osHomedir()
}) {
  const programArgs = [nodePath, binPath, ...args]
    .map((a) => `        <string>${xmlEscape(a)}</string>`)
    .join('\n')
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${ACP_DAEMON_LABEL}</string>
    <key>ProgramArguments</key>
    <array>
${programArgs}
    </array>
    <key>WorkingDirectory</key>
    <string>${xmlEscape(cwd || home)}</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${xmlEscape(logPath)}</string>
    <key>StandardErrorPath</key>
    <string>${xmlEscape(logPath)}</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>${xmlEscape(home)}</string>
        <key>PATH</key>
        <string>${xmlEscape(envPath)}</string>
        <key>SHLVL</key>
        <string>1</string>
        <key>NO_COLOR</key>
        <string>1</string>
    </dict>
</dict>
</plist>
`
}

export async function writeDaemonState(stateDir, state) {
  await mkdir(stateDir, { recursive: true })
  await writeFile(acpDaemonStatePath(stateDir), JSON.stringify(state, null, 2), 'utf8')
}

export async function readDaemonState(stateDir) {
  try {
    const raw = await readFile(acpDaemonStatePath(stateDir), 'utf8')
    const parsed = JSON.parse(raw)
    return parsed && typeof parsed === 'object' ? parsed : null
  } catch {
    return null
  }
}

export async function clearDaemonState(stateDir, expectedPid = null) {
  if (expectedPid != null) {
    const cur = await readDaemonState(stateDir)
    if (cur && cur.pid && cur.pid !== expectedPid) return
  }
  await rm(acpDaemonStatePath(stateDir), { force: true }).catch(() => {})
}

export function isProcessAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false
  try {
    process.kill(pid, 0)
    return true
  } catch {
    return false
  }
}

export async function requestDaemonPairUrl(port, publicBase, { relay = false } = {}) {
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), 3000)
  try {
    const payload = relay
      ? { relay: true }
      : (publicBase ? { base: publicBase } : {})
    const res = await fetch(`http://127.0.0.1:${port}/dsh-pocket-ios/cli.pair`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(payload),
      signal: controller.signal
    })
    if (!res.ok) return null
    const data = await res.json()
    return typeof data?.url === 'string' && data.url ? data.url : null
  } catch {
    return null
  } finally {
    clearTimeout(timer)
  }
}

export async function fetchDaemonHealth(port) {
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), 3000)
  try {
    const res = await fetch(`http://127.0.0.1:${port}/health`, { signal: controller.signal })
    if (!res.ok) return null
    return await res.json()
  } catch {
    return null
  } finally {
    clearTimeout(timer)
  }
}

async function readLogTail(logPath, maxLines = 12) {
  try {
    const text = await readFile(logPath, 'utf8')
    return text.trim().split('\n').slice(-maxLines).join('\n')
  } catch {
    return ''
  }
}

async function waitForDaemonReady(stateDir, minStartedAt, { timeoutMs = 40_000, logPath, relay = false } = {}) {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    const state = await readDaemonState(stateDir)
    if (state && state.port && Number(state.startedAt || 0) >= minStartedAt - 1000 && isProcessAlive(state.pid)) {
      const pairUrl = await requestDaemonPairUrl(state.port, state.publicBase, { relay })
      if (pairUrl) return { state, pairUrl }
    }
    await new Promise((r) => setTimeout(r, 350))
  }
  const tail = logPath ? await readLogTail(logPath) : ''
  throw new Error(
    `后台服务在 ${Math.round(timeoutMs / 1000)} 秒内未就绪。`
      + (tail ? `\n最近日志（${logPath}）：\n${tail}` : `请查看日志：${logPath}`)
  )
}

export async function installAndStartDaemon({
  nodePath = process.execPath,
  binPath,
  opts,
  stateDir,
  home = osHomedir(),
  platform = process.platform
}) {
  await mkdir(stateDir, { recursive: true })
  const logPath = acpDaemonLogPath(stateDir)
  const forwardArgs = buildDaemonForwardArgs(opts)
  const envPath = buildDaemonPathEnv(process.env.PATH, home)
  const startedAt = Date.now()

  // 清空旧状态，避免轮询误读上一轮的旧 PID / 地址
  await clearDaemonState(stateDir)

  if (platform === 'darwin') {
    const plistPath = acpPlistPath(home)
    const uid = typeof process.getuid === 'function' ? process.getuid() : 501
    const domain = `gui/${uid}`

    await mkdir(dirname(plistPath), { recursive: true })
    // 先卸载旧服务（如果存在）并稍等端口释放
    await execFileP('launchctl', ['bootout', domain, plistPath], { timeout: 6000 }).catch(() => {})
    await new Promise((r) => setTimeout(r, 400))

    const plist = buildLaunchAgentPlist({
      nodePath,
      binPath,
      args: forwardArgs,
      cwd: opts.cwd || home,
      logPath,
      envPath,
      home
    })
    await writeFile(plistPath, plist, 'utf8')
    await execFileP('launchctl', ['bootstrap', domain, plistPath], { timeout: 8000 })
    await execFileP('launchctl', ['kickstart', '-k', `${domain}/${ACP_DAEMON_LABEL}`], { timeout: 8000 }).catch(() => {})

    const { state, pairUrl } = await waitForDaemonReady(stateDir, startedAt, { logPath, relay: Boolean(opts.relayPrimary) })
    return { state, pairUrl, plistPath, logPath, autoStart: true }
  }

  // 非 macOS：退化为 detached 后台常驻进程
  const outHandle = await open(logPath, 'a')
  try {
    const child = spawn(nodePath, [binPath, ...forwardArgs], {
      cwd: opts.cwd || home,
      detached: true,
      stdio: ['ignore', outHandle.fd, outHandle.fd],
      env: { ...process.env, PATH: envPath, NO_COLOR: '1' }
    })
    child.unref()
  } finally {
    await outHandle.close()
  }
  const { state, pairUrl } = await waitForDaemonReady(stateDir, startedAt, { logPath, relay: Boolean(opts.relayPrimary) })
  return { state, pairUrl, plistPath: null, logPath, autoStart: false }
}

export async function stopAcpDaemon({ stateDir, home = osHomedir(), platform = process.platform }) {
  const state = await readDaemonState(stateDir)
  let stopped = false

  if (platform === 'darwin') {
    const plistPath = acpPlistPath(home)
    const uid = typeof process.getuid === 'function' ? process.getuid() : 501
    const domain = `gui/${uid}`
    if (existsSync(plistPath)) {
      await execFileP('launchctl', ['bootout', domain, plistPath], { timeout: 6000 }).catch(() => {})
      await rm(plistPath, { force: true }).catch(() => {})
      stopped = true
    } else {
      await execFileP('launchctl', ['bootout', `${domain}/${ACP_DAEMON_LABEL}`], { timeout: 6000 }).catch(() => {})
    }
  }

  if (state?.pid && isProcessAlive(state.pid)) {
    try {
      process.kill(state.pid, 'SIGTERM')
      stopped = true
    } catch { /* already gone */ }
  }
  await clearDaemonState(stateDir)
  return { stopped, pid: state?.pid ?? null }
}

export async function getAcpDaemonStatus({ stateDir, home = osHomedir(), platform = process.platform }) {
  const state = await readDaemonState(stateDir)
  const plistPath = platform === 'darwin' ? acpPlistPath(home) : null
  const autoStartInstalled = Boolean(plistPath && existsSync(plistPath))
  const alive = Boolean(state?.pid && isProcessAlive(state.pid))
  let reachable = false
  let health = null
  if (alive && state?.port) {
    const pairUrl = await requestDaemonPairUrl(state.port, state.publicBase)
    reachable = Boolean(pairUrl)
    if (reachable) {
      health = await fetchDaemonHealth(state.port)
    }
  }
  return {
    running: alive && reachable,
    alive,
    autoStartInstalled,
    plistPath,
    logPath: acpDaemonLogPath(stateDir),
    state,
    health
  }
}
