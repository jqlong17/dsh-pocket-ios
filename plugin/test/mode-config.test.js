import { test } from 'node:test';
import assert from 'node:assert/strict';

import {
  mergeModeConfig,
  pickCloudflareConfig,
  resolveRelayAlwaysOn,
  shouldKeepRelayRunning,
} from '../lib/mode-config.js';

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
  const cf = pickCloudflareConfig({ mode: 'named', hostname: ' c.example.com ', token: ' eyJabc123 ', tunnelId: ' id ', credentialsFile: ' /tmp/c.json ' });
  assert.deepEqual(cf, { mode: 'named', hostname: 'c.example.com', token: 'eyJabc123', external: false, tunnelId: 'id', credentialsFile: '/tmp/c.json' });
});

test('unknown mode falls back to quick but keeps fields', () => {
  const cf = pickCloudflareConfig({ mode: 'weird', hostname: 'x.example.com', tunnelId: 'id', credentialsFile: '/tmp/c.json' });
  assert.equal(cf.mode, 'quick');
  assert.equal(cf.hostname, 'x.example.com');       // 保留：切回固定域名时不用重填
  assert.equal(cf.tunnelId, 'id');
});

test('switching to quick keeps named fields for later', () => {
  const cf = pickCloudflareConfig({ mode: 'quick', hostname: 'y.example.com', token: 'eyJtoken', external: true, tunnelId: 'id2', credentialsFile: '/tmp/c.json' });
  assert.deepEqual(cf, { mode: 'quick', hostname: 'y.example.com', token: 'eyJtoken', external: true, tunnelId: 'id2', credentialsFile: '/tmp/c.json' });
});

test('relayAlwaysOn defaults to true even when saved mode is tailscale or lan', () => {
  assert.equal(resolveRelayAlwaysOn({}), true);
  assert.equal(resolveRelayAlwaysOn({ mode: 'tailscale' }), true);
  assert.equal(resolveRelayAlwaysOn({ mode: 'lan' }), true);
  assert.equal(resolveRelayAlwaysOn({ mode: 'tailscale', relayAlwaysOn: false }), false);
  assert.equal(shouldKeepRelayRunning({ mode: 'tailscale', relayAlwaysOn: resolveRelayAlwaysOn({ mode: 'tailscale' }) }), true);
  assert.equal(shouldKeepRelayRunning({ mode: 'lan', relayAlwaysOn: resolveRelayAlwaysOn({ mode: 'lan' }) }), true);
});

test('switching relay -> tailscale -> lan keeps relay running while relayAlwaysOn is true', () => {
  let cfg = { mode: 'relay', relayAlwaysOn: true };
  cfg = mergeModeConfig(cfg, { mode: 'tailscale' });
  assert.equal(cfg.relayAlwaysOn, true);
  assert.equal(shouldKeepRelayRunning(cfg), true);

  cfg = mergeModeConfig(cfg, { mode: 'lan' });
  assert.equal(cfg.relayAlwaysOn, true);
  assert.equal(shouldKeepRelayRunning(cfg), true);
});

test('disabling relayAlwaysOn stops relay only when leaving relay mode', () => {
  const disabledInRelay = { mode: 'relay', relayAlwaysOn: false };
  assert.equal(shouldKeepRelayRunning(disabledInRelay), true);

  const switchedToTailscale = mergeModeConfig(disabledInRelay, { mode: 'tailscale' });
  assert.equal(switchedToTailscale.relayAlwaysOn, false);
  assert.equal(shouldKeepRelayRunning(switchedToTailscale), false);

  const switchedToLan = mergeModeConfig(switchedToTailscale, { mode: 'lan' });
  assert.equal(shouldKeepRelayRunning(switchedToLan), false);
});
