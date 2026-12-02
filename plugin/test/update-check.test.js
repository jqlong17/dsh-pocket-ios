import { test } from 'node:test';
import assert from 'node:assert/strict';

import { parseVersion, isNewer } from '../lib/update-check.js';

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
