import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

import {
  loadOrCreateInstance,
  recordPort,
  isDegraded,
  degradedReason,
  instancePath,
} from '../lib/instance.js';

function tempDir() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-instance-'));
}

// P1：首次生成、二次读取同一个 id（跨重启稳定）
test('instance id persists across loads', () => {
  const dir = tempDir();
  const first = loadOrCreateInstance(dir, { now: () => '2026-11-27T00:00:00.000Z' });
  const second = loadOrCreateInstance(dir);
  assert.equal(first.id, second.id);
  assert.equal(first.createdAt, '2026-11-27T00:00:00.000Z');
});

// P2：端口冲突 → degraded + actualPort
test('port conflict marks degraded', () => {
  const dir = tempDir();
  loadOrCreateInstance(dir);
  const state = recordPort(dir, { requested: 3093, actual: 3095 });
  assert.equal(state.requestedPort, 3093);
  assert.equal(state.actualPort, 3095);
  assert.equal(isDegraded(state), true);
  assert.match(degradedReason(state), /port-in-use/);
});

test('same port is not degraded', () => {
  const dir = tempDir();
  loadOrCreateInstance(dir);
  const state = recordPort(dir, { requested: 3093, actual: 3093 });
  assert.equal(isDegraded(state), false);
  assert.equal(degradedReason(state), null);
});

// P3：文件里不能出现地址或 token
test('instance file holds no addresses or tokens', () => {
  const dir = tempDir();
  loadOrCreateInstance(dir);
  recordPort(dir, { requested: 3093, actual: 3095 });
  const raw = fs.readFileSync(instancePath(dir), 'utf8');
  assert.doesNotMatch(raw, /https?:\/\//);
  assert.doesNotMatch(raw, /token/i);
});
