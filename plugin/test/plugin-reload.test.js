import test from 'node:test'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { validateHeaderValue } from 'node:http'
import { join } from 'node:path'
import { runInNewContext } from 'node:vm'
import { setImmediate } from 'node:timers/promises'
import { checkConnectionAuthRejection, checkConnectionAuthRejectionWithUpstream, hasValidDeviceToken, isAnonymousChannelPath } from '../lib/dsh-auth.js'

// 只运行入口和路由，不加载用户目录、不打开监听、不启动外部工具。
const source = readFileSync(new URL('../lib/index.js', import.meta.url), 'utf8')
const entry = source.slice(source.indexOf('function endpointFromPath(')).replace('export function apply', 'function apply')
const noop = () => {}
class Store {
  async warmup() {}
  async load() {}
  list() { return [] }
  start() {}
  stop() {}
}

function fixture(overrides = {}) {
  const routes = new Set()
  const timers = new Set()
  const updateTimers = new Set()
  let serveRetryCancelled = 0
  let cloudflareStopCancelled = 0
  const server = {
    on: noop,
    address: () => ({ port: 3091 }),
    listen(_port, _host, cb) { this.open = true; cb?.() },
    close() { this.open = false },
  }
  const env = {
    URL, join, createHash, CHANNEL: '/dsh-pocket-ios', LOG_DIR: '.', homedir: () => '.', readFile: async () => '{}',
    MemoryStore: Store, AutoTaskStore: Store, SubagentsStore: Store, AutoMemoryScheduler: Store,
    createApprovalPushRegistry: () => ({ registerDevice: async () => ({ status: 200, body: { ok: true } }), notifyApproval: async () => ({ sent: 0, removed: 0 }), notifyCompletion: async () => ({ sent: 0, removed: 0 }) }),
    createApprovalBridge: () => ({ start: noop, stop: noop, getPending: () => ({ ok: true, revision: 0, items: [], completed: [] }), decide: async () => ({ status: 200, body: { ok: true } }), decideBatch: async () => ({ status: 200, body: { ok: true } }), quickReply: async () => ({ status: 200, body: { ok: true, status: 'sent' } }), quickReplyBatch: async () => ({ status: 200, body: { ok: true, sent: [], alreadySent: [], failed: [] } }), dismissCompleted: () => ({ status: 200, body: { ok: true, dismissed: 0 } }) }),
    resolveFreshRelayAuthCookie: async () => null,
    MEMORY_FACT_PATH: '', installMemoryPrompt: noop, installSubagentsPrompt: noop,
    registerRemoteTools: async () => {}, registerMemoryTool: async () => {}, registerSubagentTool: async () => {},
    readPeers: noop, logLine: noop, currentMode: 'lan', listActiveSessionFiles: () => [],
    setTimeout(fn, ms) {
      if (ms === 10000) timers.add(fn)
      if (ms === 15000) updateTimers.add(fn)
      return fn
    },
    clearTimeout(fn) { timers.delete(fn); updateTimers.delete(fn) },
    setInterval: () => ({}), clearInterval: noop, createServer: () => server,
    PERSISTED_PORT_FILE: '', ENV_PROXY_PORT: null, DEFAULT_PROXY_PORT: 3091, readPersistedPort: async () => null,
    writePersistedPort: async () => {},
    preferredPort: () => 3091, portCandidates: () => [3091], selectProxyPort: async () => ({ port: 3091 }),
    proxyPort: 3091, proxyPortFallback: null, relayClient: null,
    cancelServeRetry: () => { serveRetryCancelled += 1 },
    cancelCloudflareStop: () => { cloudflareStopCancelled += 1 },
    readMode: async () => 'lan', readRelayAlwaysOn: async () => false,
    shouldKeepRelayRunning: () => false, ensureRelayClient: async () => null,
    tailscale: async () => '', parseServeStatus: () => ({ url: null }),
    osHostname: () => 'PC', currentInstance: () => ({ id: 'abcd1234' }),
    encodeJson: body => ({ body, headers: {} }), isAnonymousChannelPath,
    checkConnectionAuthRejection, checkConnectionAuthRejectionWithUpstream, hasValidDeviceToken, readBody: async () => ({ rpcId: 'r1' }),
    modeStatus: async () => ({ machineName: env.osHostname() }), ...overrides,
  }
  const apply = runInNewContext(`${entry}\napply`, env)
  function mount() {
    const effects = []
    const ctx = {
      connection: { admit: () => ({ rejection: 401 }) },
      webServer: { port: 1234, register(route) { routes.add(route); return () => routes.delete(route) } },
      effect: start => effects.push(start()),
      inject(keys, fn) { if (keys.includes('connection.authentication')) this.attach = fn },
    }
    apply(ctx)
    function attach(connection = { admit: () => ({ peer: { id: 'test-peer' } }) }) {
      let dispose
      ctx.attach({ connection, effect: start => { dispose = start() } })
      return () => dispose?.()
    }
    return { attach, dispose: () => effects.reverse().forEach(stop => stop()) }
  }
  async function status() {
    const res = { writeHead(code, headers) { this.code = code; this.headers = headers }, end(body) { this.body = body } }
    await [...routes][0].handler({ method: 'POST', url: '/dsh-pocket-ios/tailscale.status', headers: {} }, res)
    return res
  }
  return {
    mount, routes, timers, updateTimers, server, status, env,
    counters: () => ({ serveRetryCancelled, cloudflareStopCancelled }),
  }
}

test('同一进程启停两次：路由、代理和巡检随作用域释放', async () => {
  const f = fixture()
  for (let i = 0; i < 2; i++) {
    const scope = f.mount()
    await setImmediate()
    assert.equal(f.routes.size, 1)
    assert.ok(f.server.open)
    assert.equal(f.timers.size, 1)
    scope.dispose()
    assert.equal(f.routes.size, 0)
    assert.ok(!f.server.open)
    assert.equal(f.timers.size, 0)
  }
})

test('端口探测期间卸载，异步返回后不再监听', async () => {
  let finish
  const f = fixture({ selectProxyPort: () => new Promise(resolve => { finish = resolve }) })
  const scope = f.mount()
  await setImmediate()
  scope.dispose()
  finish({ port: 3091 })
  await setImmediate()
  assert.ok(!f.server.open)
})

test('旧认证作用域退出不覆盖新作用域，全部退出仍执行宿主拒绝', async () => {
  const f = fixture()
  const scope = f.mount()
  const first = scope.attach()
  const last = scope.attach()
  first()
  assert.equal((await f.status()).body.result.value.machineName, 'PC')
  last()
  assert.equal((await f.status()).code, 401)
})

test('中文主机名只替换响应头，JSON 保留全名', async () => {
  const f = fixture({ osHostname: () => '书房电脑' })
  f.mount().attach()
  const { headers, body } = await f.status()
  validateHeaderValue('x-dsh-machine', headers['x-dsh-machine'])
  assert.match(headers['x-dsh-machine'], /^[\x20-\x7e]+$/)
  assert.equal(body.result.value.machineName, '书房电脑')
})

test('状态异常仍返回已解析的 rpcId 和原 ASCII 机器名', async () => {
  const f = fixture({ modeStatus: async () => { throw new Error('offline') } })
  f.mount().attach()
  const { headers, body } = await f.status()
  assert.equal(headers['x-dsh-machine'], 'PC')
  assert.equal(body.result.error.message, 'offline')
  assert.equal(body.rpcId, 'r1')
})

test('ensureRelayClient 异步返回前已卸载时，必须立即停掉孤儿中继客户端并清理重载定时器', async () => {
  let resolveRelay
  const fakeRelay = { stopped: 0, stop() { this.stopped += 1 } }
  const f = fixture({
    readMode: async () => 'relay',
    readRelayAlwaysOn: async () => true,
    shouldKeepRelayRunning: () => true,
    ensureRelayClient: () => new Promise((resolve) => {
      resolveRelay = () => {
        f.env.relayClient = fakeRelay
        resolve(fakeRelay)
      }
    }),
  })
  const scope = f.mount()
  for (let i = 0; i < 5 && !resolveRelay; i++) await setImmediate()
  assert.equal(typeof resolveRelay, 'function', 'ensureRelayClient 应该已被调用')
  assert.equal(f.updateTimers.size, 1)

  scope.dispose()
  assert.equal(f.updateTimers.size, 0)
  assert.equal(f.counters().serveRetryCancelled, 1)
  assert.equal(f.counters().cloudflareStopCancelled, 1)

  resolveRelay()
  await setImmediate()
  assert.equal(fakeRelay.stopped, 1, '卸载后返回的中继客户端必须被立刻 stop()')
  assert.equal(f.env.relayClient, null, 'relayClient 全局引用必须被清空')
})

test('machineHeader：中文主机名在同机多实例间保持一致，空白主机名安全回退且不碰撞', async () => {
  let host = '书房电脑'
  let instanceId = 'inst-aaa-111'
  const f = fixture({
    osHostname: () => host,
    currentInstance: () => (instanceId ? { id: instanceId } : null),
  })
  f.mount().attach()

  const first = (await f.status()).headers['x-dsh-machine']
  validateHeaderValue('x-dsh-machine', first)
  assert.match(first, /^DSH-[0-9a-f]{8}$/)

  // 同机第二个实例：instanceId 不同但 hostname 相同，机器级头应保持一致
  instanceId = 'inst-bbb-222'
  const second = (await f.status()).headers['x-dsh-machine']
  assert.equal(second, first)

  // 不同中文主机名：哈希必须不同
  host = '客厅主机'
  const other = (await f.status()).headers['x-dsh-machine']
  assert.match(other, /^DSH-[0-9a-f]{8}$/)
  assert.notEqual(other, first)

  // 纯空白主机名：回退到 instanceId，再无 instanceId 时才回退 DSH-PC
  host = '   '
  instanceId = 'inst-ccc-333'
  const blankWithId = (await f.status()).headers['x-dsh-machine']
  assert.equal(blankWithId, 'DSH-inst-ccc')
  instanceId = ''
  const blankNoId = (await f.status()).headers['x-dsh-machine']
  assert.equal(blankNoId, 'DSH-PC')

  // 带空白的 ASCII 主机名：trim 后直接透出
  host = '  Studio-Mac  '
  const trimmedAscii = (await f.status()).headers['x-dsh-machine']
  assert.equal(trimmedAscii, 'Studio-Mac')
})
