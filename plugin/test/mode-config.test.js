import { test } from 'node:test';
import assert from 'node:assert/strict';

import { mergeModeConfig, pickCloudflareConfig } from '../lib/mode-config.js';

// 切连接方式时不能把命名隧道配置抹掉（否则每次切模式都要重新填一遍）
test('switching mode preserves cloudflare block', () => {
  const existing = { mode: 'cloudflare', cloudflare: { mode: 'named', hostname: 'a.example.com' } };
  const next = mergeModeConfig(existing, { mode: 'tailscale' });
  assert.equal(next.mode, 'tailscale');
  assert.deepEqual(next.cloudflare, existing.cloudflare);
});

test('saving cloudflare config preserves mode', () => {
  const next = mergeModeConfig({ mode: 'cloudflare' }, { cloudflare: { mode: 'named', hostname: 'b.example.com' } });
  assert.equal(next.mode, 'cloudflare');
  assert.equal(next.cloudflare.hostname, 'b.example.com');
});

test('pickCloudflareConfig normalizes fields', () => {
  const cf = pickCloudflareConfig({ mode: 'named', hostname: ' c.example.com ', tunnelId: ' id ', credentialsFile: ' /tmp/c.json ' });
  assert.deepEqual(cf, { mode: 'named', hostname: 'c.example.com', tunnelId: 'id', credentialsFile: '/tmp/c.json' });
});

test('pickCloudflareConfig falls back to quick when mode unknown', () => {
  assert.deepEqual(pickCloudflareConfig({ mode: 'weird' }), { mode: 'quick' });
});
