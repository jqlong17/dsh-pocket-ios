import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { validateHeaderValue } from 'node:http'
import { join } from 'node:path'
import { runInNewContext } from 'node:vm'
import { setImmediate } from 'node:timers/promises'
import { checkConnectionAuthRejection, isAnonymousChannelPath } from '../lib/dsh-auth.js'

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
  const server = { on: noop, listen() { this.open = true }, close() { this.open = false } }
  const env = {
    URL, join, CHANNEL: '/dsh-pocket-ios', LOG_DIR: '.', homedir: () => '.', readFile: async () => '{}',
    MemoryStore: Store, AutoTaskStore: Store, SubagentsStore: Store, AutoMemoryScheduler: Store,
    MEMORY_FACT_PATH: '', installMemoryPrompt: noop, installSubagentsPrompt: noop,
    registerRemoteTools: async () => {}, registerMemoryTool: async () => {}, registerSubagentTool: async () => {},
    readPeers: noop, logLine: noop, currentMode: 'lan', listActiveSessionFiles: () => [],
    setTimeout(fn, ms) { if (ms === 10000) timers.add(fn); return fn }, clearTimeout: fn => timers.delete(fn),
    setInterval: () => ({}), clearInterval: noop, createServer: () => server,
    PERSISTED_PORT_FILE: '', ENV_PROXY_PORT: null, DEFAULT_PROXY_PORT: 3091, readPersistedPort: async () => null,
    preferredPort: () => 3091, portCandidates: () => [3091], selectProxyPort: async () => ({ port: 3091 }),
    osHostname: () => 'PC', currentInstance: () => ({ id: 'abcd1234' }),
    encodeJson: body => ({ body, headers: {} }), isAnonymousChannelPath,
    checkConnectionAuthRejection, readBody: async () => ({ rpcId: 'r1' }),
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
    function attach(connection = { admit: () => ({}) }) {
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
  return { mount, routes, timers, server, status }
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
