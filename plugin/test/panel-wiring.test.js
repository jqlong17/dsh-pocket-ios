/**
 * 面板（client/client.js）的静态回归检查。
 *
 * 面板是 React 组件，仓库里没有渲染测试的基础设施；但这次出的事都属于
 * 「结构/顺序/分支写错」这一类，用源码断言就能钉住，比手测可靠：
 *
 *  1. ref 在使用之前声明（否则 var 提升为 undefined → 整个面板白屏）
 *  2. 固定地址不能再用 `status.address || status.httpsUrl`（会把 ts.net 显示在 Cloudflare 下面）
 *  3. 切连接方式要先清掉旧二维码（地址可能一模一样，用户以为没生效）
 *  4. 插件回 { retry: true } 时要自己重试（否则要等下一次 10 分钟轮询）
 */
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

const src = readFileSync(
  join(dirname(fileURLToPath(import.meta.url)), '..', 'client', 'client.js'),
  'utf8',
)
const lines = src.split(/\r?\n/)
/** 去掉行注释后的代码（注释里会提到反例写法，不能当成代码匹配）。 */
const code = lines.map((l) => l.replace(/\/\/.*$/, '')).join('\n')

/** 某标识符首次出现的行号（0 起，找不到返回 -1）。 */
function firstLine(needle) {
  return lines.findIndex((l) => l.includes(needle))
}

test('pairBaseRef 必须在第一次使用之前声明（白屏回归）', () => {
  const decl = firstLine('var pairBaseRef = React.useRef(null)')
  const use = firstLine('pairBaseRef.current')
  assert.notEqual(decl, -1, '找不到 pairBaseRef 声明')
  assert.notEqual(use, -1, '找不到 pairBaseRef 使用')
  assert.ok(decl < use, `声明在第 ${decl + 1} 行，却在第 ${use + 1} 行就被使用`)
})

test('固定地址不再用 status.httpsUrl 兜底（Cloudflare 下显示 ts.net 的回归）', () => {
  assert.ok(
    !/status\.address\s*\|\|\s*status\.httpsUrl/.test(code),
    '仍存在 status.address || status.httpsUrl 的写法',
  )
})

test('切连接方式时先清空旧二维码', () => {
  const switchHandler = lines.slice(110, 150).join('\n')
  assert.match(switchHandler, /setPair\(\{\s*loading:\s*true/, '切模式时没有清空旧二维码')
})

test('插件回 retry 时面板会自己重试', () => {
  assert.match(src, /data\.retry/, '没有处理 data.retry')
  assert.match(src, /setTimeout\(function \(\) \{ generatePair\(\); \}/, '没有安排重试')
})

test('二维码地址与状态地址取自同一来源（pairBaseRef 兜底）', () => {
  const block = lines.slice(firstLine('var addressForMode') - 1, firstLine('var addressForMode') + 8).join('\n')
  assert.match(block, /pairBaseRef\.current/, 'addressForMode 没有用二维码地址兜底')
})

// ── 机器名必须出现在两个通道上（2026-11-25 分组失败的根因）────────────
const indexPath = new URL('../lib/index.js', import.meta.url)
const indexSource = readFileSync(indexPath, 'utf8')

test('modeStatus 必须返回 machineName（App 的 refreshMachineName 读它）', () => {
  // 回归：换到 modeStatus 后漏了 machineName，App 拿不到机器名，
  // 同一台 Mac 的局域网/Tailscale/Cloudflare 被拆成三台主机。
  const baseBlock = indexSource.slice(indexSource.indexOf('const base = {'), indexSource.indexOf('const base = {') + 400)
  assert.match(baseBlock, /machineName:\s*osHostname\(\)/, 'modeStatus 的 base 没有 machineName')
})

test('send() 必须给每个响应带上 x-dsh-machine 头（配对/换票时就能读到）', () => {
  const sendBlock = indexSource.slice(indexSource.indexOf('function send(res, status, payload)'), indexSource.indexOf('function send(res, status, payload)') + 600)
  assert.match(sendBlock, /headers\['x-dsh-machine'\]\s*=\s*machineHeader\(\)/, 'send() 没有带安全的 x-dsh-machine')
  assert.doesNotMatch(indexSource, /'x-dsh-machine'\]?\s*[:=]\s*osHostname\(\)/, '其他响应也不能把中文机器名直接写入头')
})

// ── 深色主题适配回归检查（2026-12-16 App Store 评论：深色模式下卡片白底白字「一片白只剩二维码」）──
test('面板组件 JSX 中禁止硬编码纯白背景（必须走 theme 语义色板）', () => {
  const jsxPart = code.slice(0, code.indexOf('function getTheme(isDark)'))
  assert.ok(
    !/background\s*:\s*["']#fff(?:fff)?["']/i.test(jsxPart),
    '面板组件 JSX 中仍存在硬编码纯白背景，深色模式下会导致白底白字',
  )
})

test('深色主题色板与检测逻辑在 data-theme / class / 宿主深背景 / 浅色文字兜底场景均生效', async () => {
  const { runInNewContext } = await import('node:vm')
  const themeSrc = src.slice(
    src.indexOf('function parseRgbColor'),
    src.indexOf('function useTheme'),
  )
  function evalDetect(mockEnv) {
    const sandbox = {
      document: mockEnv.document,
      window: mockEnv.window,
      result: null,
      lightTheme: null,
      darkTheme: null,
    }
    runInNewContext(
      `${themeSrc}\nresult = detectDarkTheme(); lightTheme = getTheme(false); darkTheme = getTheme(true);`,
      sandbox,
    )
    return sandbox
  }

  // 1) data-theme="dark"
  const byAttr = evalDetect({
    document: {
      documentElement: { getAttribute: (k) => (k === 'data-theme' ? 'dark' : null), className: '' },
      body: { getAttribute: () => null, className: '' },
    },
    window: {},
  })
  assert.equal(byAttr.result, true)
  assert.notEqual(byAttr.darkTheme.cardBg.toLowerCase(), '#ffffff')
  assert.notEqual(byAttr.darkTheme.cardBg.toLowerCase(), '#fff')
  assert.equal(byAttr.darkTheme.qrBg.toLowerCase(), '#ffffff', '二维码在深色模式下必须保留白底方便扫码')

  // 2) class="dark"
  const byClass = evalDetect({
    document: {
      documentElement: { getAttribute: () => null, className: 'antialiased dark' },
      body: { getAttribute: () => null, className: '' },
    },
    window: {},
  })
  assert.equal(byClass.result, true)

  // 3) 宿主无 class/attr，但背景是深色 rgb(24, 24, 27)
  const byDarkBg = evalDetect({
    document: {
      documentElement: { getAttribute: () => null, className: '' },
      body: { getAttribute: () => null, className: '' },
    },
    window: {
      getComputedStyle: () => ({ colorScheme: '', backgroundColor: 'rgb(24, 24, 27)', color: 'rgb(240, 240, 240)' }),
    },
  })
  assert.equal(byDarkBg.result, true)

  // 4) 宿主背景透明但文字已是浅白 rgb(235, 235, 235)（防止白底白字兜底）
  const byLightText = evalDetect({
    document: {
      documentElement: { getAttribute: () => null, className: '' },
      body: { getAttribute: () => null, className: '' },
    },
    window: {
      getComputedStyle: () => ({ colorScheme: '', backgroundColor: 'rgba(0, 0, 0, 0)', color: 'rgb(235, 235, 235)' }),
    },
  })
  assert.equal(byLightText.result, true)

  // 5) 显式浅色 data-theme="light"
  const byLight = evalDetect({
    document: {
      documentElement: { getAttribute: (k) => (k === 'data-theme' ? 'light' : null), className: '' },
      body: { getAttribute: () => null, className: '' },
    },
    window: {},
  })
  assert.equal(byLight.result, false)
})
