import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

import { parseVersion, isNewer } from '../lib/update-check.js';

const PLUGIN_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');

test('parses plain and v-prefixed versions', () => {
  assert.deepEqual(parseVersion('0.9.7'), { major: 0, minor: 9, patch: 7 });
  assert.deepEqual(parseVersion('v1.2.3'), { major: 1, minor: 2, patch: 3 });
  assert.deepEqual(parseVersion('0.10.0-rc.1'), { major: 0, minor: 10, patch: 0 });
});

test('rejects junk', () => {
  assert.equal(parseVersion(''), null);
  assert.equal(parseVersion('latest'), null);
  assert.equal(parseVersion(undefined), null);
});

test('detects newer versions', () => {
  assert.equal(isNewer('0.9.8', '0.9.7'), true);
  assert.equal(isNewer('0.10.0', '0.9.9'), true);
  assert.equal(isNewer('1.0.0', '0.99.99'), true);
  assert.equal(isNewer('0.9.7', '0.9.7'), false);
  assert.equal(isNewer('0.9.6', '0.9.7'), false);
});

test('prerelease compares by its numeric base', () => {
  assert.equal(isNewer('0.10.0-rc.1', '0.9.7'), true);
  assert.equal(isNewer('0.9.7-rc.1', '0.9.7'), false);
});

test('invalid input never reports an update', () => {
  assert.equal(isNewer('nope', '0.9.7'), false);
  assert.equal(isNewer('0.9.8', 'nope'), false);
});

test('update hints never emit broken bare dsh plugin add without --profile', () => {
  const files = ['client/client.js', 'lib/index.js', 'bin/dsh-pocket-ios.js', 'README.md'];
  for (const rel of files) {
    const content = readFileSync(join(PLUGIN_ROOT, rel), 'utf8');
    assert.equal(
      content.includes('dsh plugin add '),
      false,
      `${rel} 不应包含缺少 --profile 的失效命令 "dsh plugin add "`
    );
    assert.equal(
      content.includes('dsh plugin --profile '),
      true,
      `${rel} 应给出带 --profile 的可执行命令`
    );
  }
});

test('plugin/lib contains no stray backup files before npm publish', () => {
  const entries = readdirSync(join(PLUGIN_ROOT, 'lib'));
  const stray = entries.filter((name) => name.includes('.bak'));
  assert.deepEqual(stray, [], `plugin/lib 不应包含会被 npm 打包发布的备份文件: ${stray.join(', ')}`);
});
