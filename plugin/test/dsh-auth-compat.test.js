import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import {
  resolveAuthenticatedUrl,
  checkConnectionAuthRejection,
  checkConnectionAuthRejectionWithUpstream,
  hasValidDeviceToken,
  isAnonymousChannelPath,
  tailscaleChildEnv,
} from '../lib/dsh-auth.js'

test('DAC01: legacy DSH uses connection.authenticatedUrl directly', () => {
  const connection = {
    authenticatedUrl(baseUrl) {
      return `${baseUrl}?token=legacy-tok`
    },
  }
  const url = resolveAuthenticatedUrl({
    ctx: { emit() { throw new Error('should not emit when legacy method exists') } },
    webServer: {},
    connection,
    baseUrl: 'https://mac.ts.net/',
  })
  assert.equal(url, 'https://mac.ts.net/?token=legacy-tok')
})

test('DAC02: DSH 0.2.3+ resolves signed entry URL via webserver/entry-url event', () => {
  const fakeWebServer = { port: 3080, protocol: 'http:' }
  const calls = []
  const ctx = {
    emit(...args) {
      calls.push(args)
      // Cordis subject form: ctx.emit(webServer, 'webserver/entry-url', baseUrl, entries)
      if (args[0] === fakeWebServer && args[1] === 'webserver/entry-url') {
        const [, , baseUrl, entries] = args
        entries.push({ label: 'other', url: `${baseUrl}?other=1`, open: false })
        entries.push({ label: 'dsh web', url: `${baseUrl}?token=launch-tok-023`, open: true })
      }
    },
  }
  const url = resolveAuthenticatedUrl({
    ctx,
    webServer: fakeWebServer,
    connection: { admit: () => ({ rejection: 401 }) },
    baseUrl: 'https://mac.ts.net/',
  })
  assert.equal(url, 'https://mac.ts.net/?token=launch-tok-023')
  assert.equal(calls.length, 1)

  // Fallback to non-subject emit if listener ignores subject
  const ctxNoSubject = {
    emit(...args) {
      if (args[0] === 'webserver/entry-url') {
        const [, baseUrl, entries] = args
        entries.push({ label: 'dsh web', url: `${baseUrl}?token=fallback-tok`, open: true })
      }
    },
  }
  const url2 = resolveAuthenticatedUrl({
    ctx: ctxNoSubject,
    webServer: fakeWebServer,
    connection: {},
    baseUrl: 'http://192.168.1.9:3091/',
  })
  assert.equal(url2, 'http://192.168.1.9:3091/?token=fallback-tok')

  // Returns null cleanly when neither legacy nor event provides a URL
  const missing = resolveAuthenticatedUrl({
    ctx: { emit() {} },
    webServer: fakeWebServer,
    connection: {},
    baseUrl: 'https://mac.ts.net/',
  })
  assert.equal(missing, null)
})

test('DAC03: checkConnectionAuthRejection supports both legacy requestRejection and DSH 0.2.3 admit', () => {
  assert.equal(checkConnectionAuthRejection({ requestRejection: () => 403 }, {}), 403)
  assert.equal(checkConnectionAuthRejection({ requestRejection: () => undefined }, {}), undefined)

  assert.equal(checkConnectionAuthRejection({ admit: () => ({ rejection: 401 }) }, {}), 401)
  assert.equal(checkConnectionAuthRejection({ admit: () => ({ rejection: 403 }) }, {}), 403)
  assert.equal(checkConnectionAuthRejection({ admit: () => ({ peer: { id: 'p1' } }) }, {}), undefined)
  // Fail-closed: empty admit result or missing connection/method MUST reject.
  assert.equal(checkConnectionAuthRejection({ admit: () => ({}) }, {}), 401)
  assert.equal(checkConnectionAuthRejection({ admit: () => null }, {}), 401)
  assert.equal(checkConnectionAuthRejection({}, {}), 503)
  assert.equal(checkConnectionAuthRejection(null, {}), 503)
})

test('DAC03b: hasValidDeviceToken blocks prototype chain keys and requires own object entry', () => {
  const validTok = 'a'.repeat(43)
  const devices = { [validTok]: { name: 'iPhone', createdAt: 1 } }
  assert.equal(hasValidDeviceToken(devices, validTok), true)
  assert.equal(hasValidDeviceToken(devices, 'constructor'), false)
  assert.equal(hasValidDeviceToken(devices, 'toString'), false)
  assert.equal(hasValidDeviceToken(devices, '__proto__'), false)
  assert.equal(hasValidDeviceToken(devices, 'hasOwnProperty'), false)
  assert.equal(hasValidDeviceToken(devices, 'short'), false)
  assert.equal(hasValidDeviceToken(devices, 'b'.repeat(43)), false)
  assert.equal(hasValidDeviceToken({ ['x'.repeat(32)]: null }, 'x'.repeat(32)), false)
  assert.equal(hasValidDeviceToken(null, validTok), false)
})

test('DAC03c: checkConnectionAuthRejectionWithUpstream aligns Host/Origin for dsh-auth cookie bound to upstream port while staying fail-closed', () => {
  const connection = {
    admit(req) {
      const host = String(req?.headers?.host ?? '')
      const cookie = String(req?.headers?.cookie ?? '')
      if (host === '127.0.0.1:53453' && cookie.includes('dsh-auth-abc=valid')) {
        return { peer: { id: 'p-upstream' } }
      }
      return { rejection: 401 }
    },
  }
  const proxiedReq = {
    headers: { host: '127.0.0.1:3096', origin: 'http://127.0.0.1:3096', cookie: 'dsh-auth-abc=valid' },
  }
  assert.equal(checkConnectionAuthRejectionWithUpstream(connection, proxiedReq, 53453), undefined)
  assert.equal(proxiedReq.headers.host, '127.0.0.1:3096', 'must not mutate original req headers')

  const invalidCookieReq = { headers: { host: '127.0.0.1:3096', cookie: 'dsh-auth-abc=wrong' } }
  assert.equal(checkConnectionAuthRejectionWithUpstream(connection, invalidCookieReq, 53453), 401)

  const noCookieReq = { headers: { host: '127.0.0.1:3096' } }
  assert.equal(checkConnectionAuthRejectionWithUpstream(connection, noCookieReq, 53453), 401)
})

test('DAC04: isAnonymousChannelPath distinguishes self-authenticated endpoints from panel RPCs', () => {
  const anonPaths = [
    '/dsh-pocket-ios/pair',
    '/dsh-pocket-ios/login',
    '/dsh-pocket-ios/refresh',
    '/dsh-pocket-ios/identity',
    '/dsh-pocket-ios/dir.list',
    '/dsh-pocket-ios/easytier.conf',
    '/dsh-pocket-ios/telemetry',
    '/dsh-pocket-ios/push.register',
    '/dsh-pocket-ios/push.unregister',
    '/dsh-pocket-ios/push.visible',
    '/dsh-pocket-ios/peer/pair',
    '/dsh-pocket-ios/cli.pair',
    '/dsh-pocket-ios/cli.status',
    '/dsh-pocket-ios/cli.mode',
    '/dsh-pocket-ios/memory',
    '/dsh-pocket-ios/memory/export',
    '/dsh-pocket-ios/approvals/pending',
    '/dsh-pocket-ios/approvals/decide',
    '/dsh-pocket-ios/approvals/decide-batch',
    '/dsh-pocket-ios/sessions/quick-reply',
    '/dsh-pocket-ios/sessions/quick-reply-batch',
    '/dsh-pocket-ios/sessions/dismiss-completed',
  ]
  for (const p of anonPaths) {
    assert.equal(isAnonymousChannelPath(p, '/dsh-pocket-ios'), true, `expected anonymous: ${p}`)
  }

  const protectedPaths = [
    '/dsh-pocket-ios/tailscale.status',
    '/dsh-pocket-ios/pair.create',
    '/dsh-pocket-ios/pin.set',
    '/dsh-pocket-ios/pin.refresh',
    '/dsh-pocket-ios/mode.set',
    '/dsh-pocket-ios/device.revoke',
  ]
  for (const p of protectedPaths) {
    assert.equal(isAnonymousChannelPath(p, '/dsh-pocket-ios'), false, `expected protected: ${p}`)
  }
})

test('DAC05: tailscaleChildEnv supplies default SHLVL=1 when missing (macOS launchd) and preserves existing value', () => {
  const launchdEnv = { HOME: '/Users/wang', PATH: '/usr/bin:/bin' }
  const out = tailscaleChildEnv(launchdEnv)
  assert.equal(out.SHLVL, '1')
  assert.equal(out.HOME, '/Users/wang')
  assert.equal('SHLVL' in launchdEnv, false, 'must not mutate input env')

  const emptyShlvl = tailscaleChildEnv({ HOME: '/Users/wang', SHLVL: '' })
  assert.equal(emptyShlvl.SHLVL, '1')

  const existing = tailscaleChildEnv({ HOME: '/Users/wang', SHLVL: '3' })
  assert.equal(existing.SHLVL, '3')
})

test('DAC06: index.js and acp/cli.js wire DSH 0.2.3 auth compatibility and Tailscale SHLVL without legacy direct calls', () => {
  const libDir = join(dirname(fileURLToPath(import.meta.url)), '..', 'lib')
  const indexSrc = readFileSync(join(libDir, 'index.js'), 'utf8')
  const acpCliSrc = readFileSync(join(libDir, 'acp', 'cli.js'), 'utf8')

  // No remaining direct calls to removed DSH 0.2.3 methods
  assert.equal(/connection\??\.authenticatedUrl\s*\(/.test(indexSrc), false, 'index.js must not call removed connection.authenticatedUrl directly')
  assert.equal(/connection\??\.requestRejection\s*\(/.test(indexSrc), false, 'index.js must not call removed connection.requestRejection directly')

  // All auth-exchange paths (pair / login / refresh / relay transparent refresh) must use resolveAuthenticatedUrl
  const authUrlCalls = indexSrc.match(/resolveAuthenticatedUrl\s*\(/g) ?? []
  assert.equal(authUrlCalls.length, 4, 'pair, login, refresh, and relay auth refresh must all call resolveAuthenticatedUrl')

  // Protected RPC gate uses checkConnectionAuthRejectionWithUpstream with optional connection.authentication scope
  assert.ok(indexSrc.includes('checkConnectionAuthRejectionWithUpstream(authConnection, req, webServer?.port ?? dshWebPortRef)'))
  assert.ok(indexSrc.includes("'connection.authentication'"), 'index.js must inject optional connection.authentication scope for DSH 0.3.0+ admit(req)')
  assert.ok(indexSrc.includes("auth: 'anonymous'"), 'PLUGIN_CHANNEL must declare auth: anonymous for DSH 0.2.3')
  assert.ok(indexSrc.includes("isAnonymousChannelPath(authReq?.url?.pathname, CHANNEL) ? 'anonymous' : 'required'"))

  // Both main plugin and ACP CLI pass tailscaleChildEnv() to Tailscale execFileP calls
  assert.ok(indexSrc.includes('env: tailscaleChildEnv()'), 'index.js tailscale() must pass tailscaleChildEnv()')
  const acpEnvCalls = acpCliSrc.match(/env:\s*tailscaleChildEnv\(\)/g) ?? []
  assert.equal(acpEnvCalls.length, 3, 'acp/cli.js must pass tailscaleChildEnv() to all 3 Tailscale CLI calls')

  // Security hardening: no raw devices[token] checks, approvals header-only, CSPRNG token generation
  assert.ok(indexSrc.includes('hasValidDeviceToken(devices, headerDeviceToken)'), '/approvals/* must validate header-only token with hasValidDeviceToken')
  assert.ok(indexSrc.includes('/sessions/quick-reply'), 'index.js must mount /sessions/quick-reply')
  assert.ok(indexSrc.includes('/sessions/quick-reply-batch'), 'index.js must mount /sessions/quick-reply-batch')
  assert.ok(indexSrc.includes('/sessions/dismiss-completed'), 'index.js must mount /sessions/dismiss-completed')
  assert.ok(!indexSrc.includes('!devices[deviceToken]'), 'index.js must not do raw devices[deviceToken] lookup')
  assert.ok(!indexSrc.includes('!knownDevices[deviceToken]'), 'index.js must not do raw knownDevices[deviceToken] lookup')
  assert.ok(indexSrc.includes("randomBytes(32).toString('base64url')"), 'newDeviceToken must use crypto.randomBytes')
})
