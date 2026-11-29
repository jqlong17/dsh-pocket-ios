import test from 'node:test'
import assert from 'node:assert/strict'

import { launchEntryUrl, authenticatedTarget } from '../lib/index.js'

const BASE = 'http://10.0.0.2:3091/'

/**
 * 伪造 cordis 插件上下文：真实环境里 host-authentication-token 会监听
 * `webserver/entry-url`，把带 `?token=` 的入口 URL 追加进 entries。
 * @param {{entries?: Array<{label: string, url: string, open: boolean}>, throws?: boolean}} [options]
 * @returns {object} 只实现 emit 的最小上下文。
 */
function fakeCtx ({ entries = [], throws = false } = {}) {
  return {
    webServer: { port: 58979 },
    emit (target, event, baseUrl, sink) {
      if (throws) throw new Error('emit failed')
      assert.equal(event, 'webserver/entry-url')
      assert.ok(baseUrl.startsWith('http'))
      for (const entry of entries) sink.push(entry)
    },
  }
}

test('DSH 0.2.3+：从入口 URL 事件取回带 token 的地址', () => {
  const ctx = fakeCtx({ entries: [{ label: 'dsh web', url: `${BASE}?token=T`, open: true }] })
  assert.equal(launchEntryUrl(ctx, BASE), `${BASE}?token=T`)
})

test('事件没有给出同源带 token 条目时返回 null', () => {
  assert.equal(launchEntryUrl(fakeCtx(), BASE), null)
  const otherOrigin = fakeCtx({ entries: [{ label: 'dsh web', url: 'http://127.0.0.1:58979/?token=T', open: true }] })
  assert.equal(launchEntryUrl(otherOrigin, BASE), null)
  const noToken = fakeCtx({ entries: [{ label: 'dsh web', url: BASE, open: true }] })
  assert.equal(launchEntryUrl(noToken, BASE), null)
})

test('emit 抛异常时安全返回 null', () => {
  assert.equal(launchEntryUrl(fakeCtx({ throws: true }), BASE), null)
})

test('老版 DSH 仍优先走 connection.authenticatedUrl', () => {
  const connection = { authenticatedUrl: (base) => `${base}?token=OLD` }
  assert.equal(authenticatedTarget(fakeCtx(), connection, BASE), `${BASE}?token=OLD`)
})

test('新版 DSH（无 authenticatedUrl）回退到入口 URL 事件', () => {
  const ctx = fakeCtx({ entries: [{ label: 'dsh web', url: `${BASE}?token=T`, open: true }] })
  assert.equal(authenticatedTarget(ctx, {}, BASE), `${BASE}?token=T`)
  assert.equal(authenticatedTarget(ctx, { authenticatedUrl: undefined }, BASE), `${BASE}?token=T`)
})
