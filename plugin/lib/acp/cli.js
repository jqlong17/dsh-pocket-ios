/**
 * `npx dsh-pocket-ios acp` — 一键把 Google Antigravity (`agy acp`) 或任意 ACP Agent
 * 接入 DSH Pocket iOS：自动探测局域网 / Tailscale 地址并在终端打印配对二维码与 8 位密码。
 */
import { execFile } from 'node:child_process'
import { tailscaleChildEnv } from '../dsh-auth.js'
import { existsSync } from 'node:fs'
import { promisify } from 'node:util'
import { homedir as osHomedir, hostname as osHostname } from 'node:os'
import { join as joinPath } from 'node:path'
import { selectLanIPv4 } from '../lan.js'
import { AcpClient, resolveDefaultAgyBinary } from './acp-client.js'
import { createDesktopMirror } from './desktop-mirror.js'
import { createAcpSessionStore } from './acp-session-store.js'
import { createPocketBridgeServer } from './pocket-server.js'

const execFileP = promisify(execFile)

export function parseAcpArgs(argv = []) {
  const opts = {
    port: Number(process.env.POCKET_ACP_PORT || 3095) || 3095,
    host: process.env.POCKET_ACP_HOST || '0.0.0.0',
    publicUrl: process.env.POCKET_ACP_PUBLIC_URL || null,
    tailscale: false,
    tailscalePort: 8444,
    name: process.env.POCKET_ACP_NAME || `Antigravity (${osHostname()})`,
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
    if (a === '-h' || a === '--help') opts.help = true
    else if (a === '-p' || a === '--port') opts.port = Number(argv[++i]) || opts.port
    else if (a === '--host') opts.host = String(argv[++i] || opts.host)
    else if (a === '--url' || a === '--public-url') opts.publicUrl = String(argv[++i] || '')
    else if (a === '--tailscale') opts.tailscale = true
    else if (a === '--tailscale-port') opts.tailscalePort = Number(argv[++i]) || 8444
    else if (a === '--name') opts.name = String(argv[++i] || opts.name)
    else if (a === '--cwd') opts.cwd = String(argv[++i] || opts.cwd)
    else if (a === '--cmd' || a === '--agent') opts.command = String(argv[++i] || '')
    else if (a === '--png') opts.pngPath = String(argv[++i] || `antigravity-pair-${Date.now()}.png`)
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
  console.log(`用法: npx dsh-pocket-ios acp [选项]

一键启动本地 ACP 桥接服务，把 Google Antigravity (agy acp) 或其他 ACP Agent
接入手机上的 DSH Pocket iOS。

选项:
  -p, --port <端口>         本地监听端口（默认 3095）
      --host <地址>         监听网卡（默认 0.0.0.0，支持同 Wi-Fi 局域网直连）
      --tailscale           自动通过 Tailscale Serve 暴露 HTTPS（默认端口 8444，外出可用）
      --tailscale-port <端口> Tailscale HTTPS 端口（默认 8444）
      --url <地址>          自定义对外访问地址（如 https://my-mac.ts.net:8444）
      --name <名称>         手机端显示的主机名称（默认 Antigravity (<主机名>)）
      --cwd <目录>          默认工作区目录（默认当前目录）
      --cmd <命令>          自定义 ACP 命令（默认自动探测 agy）
      --png <路径>          额外保存二维码 PNG 图片
      --no-qr               只打印地址与访问密码，不打印终端二维码
  -h, --help                显示帮助

示例:
  npx dsh-pocket-ios acp                     # 同 Wi-Fi 局域网直连，终端出二维码
  npx dsh-pocket-ios acp --tailscale         # 自动绑定 Tailscale HTTPS，外出也能连
`)
}

export async function runAcpCommand(argv = []) {
  const opts = parseAcpArgs(argv)
  if (opts.help) {
    printAcpHelp()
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

  const stateDir = joinPath(osHomedir(), '.pocket-acp-bridge')
  const acpCmd = opts.command || resolveDefaultAgyBinary()
  const acpClient = new AcpClient({ command: acpCmd, args: opts.commandArgs ?? ['acp'], cwd: opts.cwd, logger })
  const desktopMirror = createDesktopMirror()
  const sessions = createAcpSessionStore({ acpClient, desktopMirror, defaultCwd: opts.cwd, stateDir, logger })

  // 先尝试连接 agy acp，给出清晰的初始化状态
  let agentLabel = acpCmd
  try {
    const info = await acpClient.ensureReady()
    if (info?.name) agentLabel = `${info.name}${info.version ? ` ${info.version}` : ''}`
  } catch (err) {
    console.error(`\n⚠️  启动 ACP 进程（${acpCmd} acp）失败：${err?.message ?? err}`)
    console.error('   请确认已安装 Google Antigravity CLI（agy）且已登录，或用 --cmd 指定其他 ACP Agent。\n')
    process.exitCode = 1
    return
  }

  // 尝试端口绑定（被占用时自动顺延空闲端口）
  let server
  try {
    server = await createPocketBridgeServer({
      host: opts.host,
      port: opts.port,
      machineName: opts.name,
      sessions,
      logger
    })
  } catch (err) {
    if (err?.code === 'EADDRINUSE') {
      server = await createPocketBridgeServer({
        host: opts.host,
        port: 0,
        machineName: opts.name,
        sessions,
        logger
      })
    } else {
      throw err
    }
  }

  // 解析对外访问地址：显式 --url > --tailscale 自动绑定 > 已有 Tailscale Serve > 局域网 IPv4 > 127.0.0.1
  let publicBase = opts.publicUrl ? opts.publicUrl.replace(/\/+$/, '') : null
  let modeLabel = '自定义地址'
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

  const pair = server.createPairToken(publicBase)

  console.log('')
  console.log('  DSH Pocket iOS · Antigravity / ACP 桥接已就绪')
  console.log('  ' + '─'.repeat(50))
  console.log(`  Agent     ${agentLabel}`)
  console.log(`  连接方式  ${modeLabel}`)
  console.log(`  电脑地址  ${publicBase}`)
  console.log(`  访问密码  ${server.pin}`)
  console.log(`  配对链接  ${pair.url}`)
  console.log('  ' + '─'.repeat(50))

  if (opts.pngPath) {
    const QRCode = (await import('qrcode')).default
    await QRCode.toFile(opts.pngPath, pair.url, { width: 720, margin: 2 })
    console.log(`  二维码已保存到：${opts.pngPath}`)
  }

  if (!opts.noQr) {
    const QRCode = (await import('qrcode')).default
    const art = await QRCode.toString(pair.url, { type: 'terminal', small: true, margin: 1 })
    console.log('')
    console.log(art)
  }

  console.log('  在手机上打开 DSH Pocket iOS：')
  console.log('    • 直接「扫码添加机器或连接方式」扫上方二维码')
  console.log('    • 或点「手动添加」，填入上方电脑地址与 8 位访问密码')
  if (!opts.tailscale && !publicBase.startsWith('https://')) {
    console.log('  提示：外出使用可加 --tailscale 自动通过 Tailscale HTTPS 暴露')
  }
  console.log('  按 Ctrl+C 停止服务。')
  console.log('')

  await new Promise((resolve) => {
    const stop = () => {
      void Promise.allSettled([server.close(), acpClient.close()]).then(resolve)
    }
    process.once('SIGINT', stop)
    process.once('SIGTERM', stop)
  })
}
