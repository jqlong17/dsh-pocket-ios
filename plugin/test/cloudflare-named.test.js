import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

import { validateNamed, buildRunArgs, namedAddress } from '../lib/cloudflare-named.js';

function tempFile(content = '{}') {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-named-'));
  const file = path.join(dir, 'credentials.json');
  fs.writeFileSync(file, content);
  return file;
}

// P4：命名隧道的启动参数不能是 quick tunnel
test('run args use config and tunnel id, never --url', () => {
  const args = buildRunArgs({ tunnelId: 'abc-123', credentialsFile: '/tmp/cred.json' });
  assert.deepEqual(args, ['tunnel', '--config', '/tmp/cred.json', 'run', 'abc-123']);
  assert.equal(args.includes('--url'), false);
});

// P5：凭证缺失要明确报错（不回退 quick）
test('missing credentials file is an explicit error', () => {
  const result = validateNamed({ hostname: 'dsh.example.com', tunnelId: 'abc-123', credentialsFile: '/nope.json' });
  assert.equal(result.ok, false);
  assert.match(result.reason, /credentials/i);
});

test('blank tunnel id is rejected', () => {
  const file = tempFile();
  const result = validateNamed({ hostname: 'dsh.example.com', tunnelId: '  ', credentialsFile: file });
  assert.equal(result.ok, false);
  assert.match(result.reason, /tunnel/i);
});

test('hostname with scheme or path is rejected', () => {
  const file = tempFile();
  assert.equal(validateNamed({ hostname: 'https://dsh.example.com', tunnelId: 'a', credentialsFile: file }).ok, false);
  assert.equal(validateNamed({ hostname: 'dsh.example.com/x', tunnelId: 'a', credentialsFile: file }).ok, false);
});

test('valid config passes and yields fixed https address', () => {
  const file = tempFile();
  const result = validateNamed({ hostname: 'dsh.example.com', tunnelId: 'abc-123', credentialsFile: file });
  assert.equal(result.ok, true);
  assert.equal(namedAddress('dsh.example.com'), 'https://dsh.example.com');
});

test('token-based named tunnel builds run --token args', () => {
  const tok = 'eyJhIjoiMTIzNDU2Nzg5MCIsInQiOiJhYmMtMTIzIiwicyI6InNlY3JldCJ9';
  const result = validateNamed({ hostname: 'dsh.example.com', token: tok });
  assert.equal(result.ok, true);
  assert.equal(result.external, false);
  assert.equal(result.address, 'https://dsh.example.com');
  assert.deepEqual(result.args, ['tunnel', '--no-autoupdate', 'run', '--token', tok]);
});

test('external self-managed named tunnel requires only hostname', () => {
  const result = validateNamed({ hostname: 'dsh.example.com', external: true });
  assert.equal(result.ok, true);
  assert.equal(result.external, true);
  assert.equal(result.args, null);
  assert.equal(result.address, 'https://dsh.example.com');
});
