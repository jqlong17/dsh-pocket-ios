import { test } from 'node:test';
import assert from 'node:assert/strict';

import { normalizeDNSName, cachedUrlHost, resolvedUrl } from '../lib/tailscale-url.js';

// 设备重装后 Tailscale 主机名会变（2026-11-28 实测：ruskamacbook-pro-1 → ruskamacbook-pro），
// 插件如果只信缓存文件，二维码就会一直指向一个已经不存在的域名。
test('normalizeDNSName strips trailing dot and lowercases', () => {
  assert.equal(normalizeDNSName('RuskaMacBook-Pro.Tail619842.TS.net.'), 'ruskamacbook-pro.tail619842.ts.net');
  assert.equal(normalizeDNSName(''), null);
  assert.equal(normalizeDNSName(null), null);
});

test('cachedUrlHost extracts host from cached https url', () => {
  assert.equal(cachedUrlHost('https://ruskamacbook-pro-1.tail619842.ts.net'), 'ruskamacbook-pro-1.tail619842.ts.net');
  assert.equal(cachedUrlHost('not-a-url'), null);
});

test('resolvedUrl prefers actual DNS name when it differs from cache', () => {
  const r = resolvedUrl({
    cached: 'https://ruskamacbook-pro-1.tail619842.ts.net',
    dnsName: 'ruskamacbook-pro.tail619842.ts.net',
  });
  assert.equal(r.url, 'https://ruskamacbook-pro.tail619842.ts.net');
  assert.equal(r.changed, true);
  assert.equal(r.previousHost, 'ruskamacbook-pro-1.tail619842.ts.net');
});

test('resolvedUrl keeps cached url when DNS name matches or is unknown', () => {
  const same = resolvedUrl({ cached: 'https://a.ts.net', dnsName: 'a.ts.net.' });
  assert.equal(same.url, 'https://a.ts.net');
  assert.equal(same.changed, false);

  const unknown = resolvedUrl({ cached: 'https://a.ts.net', dnsName: null });
  assert.equal(unknown.url, 'https://a.ts.net');
  assert.equal(unknown.changed, false);
});

test('resolvedUrl falls back to DNS name when no cache', () => {
  const r = resolvedUrl({ cached: null, dnsName: 'b.ts.net' });
  assert.equal(r.url, 'https://b.ts.net');
  assert.equal(r.changed, false);
});

// ---- serve 指向核对（同一事故的另一半）----
import { servePointsToPort } from '../lib/tailscale-url.js';

test('servePointsToPort detects matching and mismatching proxy targets', () => {
  const ok = 'https://a.ts.net (tailnet only)\n|-- / proxy http://127.0.0.1:3096';
  assert.equal(servePointsToPort(ok, 3096), true);
  assert.equal(servePointsToPort(ok, 3099), false);
  assert.equal(servePointsToPort('No serve config', 3096), false);
  assert.equal(servePointsToPort('', 3096), false);
});

test('servePointsToPort tolerates /path mappings and trailing slashes', () => {
  const text = '|-- /dsh proxy http://127.0.0.1:3096/';
  assert.equal(servePointsToPort(text, 3096), true);
});
