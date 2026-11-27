// instance.js
//
// 插件实例的稳定身份（Issue #1：同机多实例被并成一台 → 手机连错还不报错）。
//
// 为什么落盘：客户端把 instanceId 当归组键，只有跨重启稳定才有意义；
// 每次启动新生成等于「每次重启都变成新实例」，历史主机全变孤儿。
// 为什么只写 id/端口：文件可能被用户看到或备份，绝不写入地址与 token。

import { randomUUID } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const FILE_NAME = 'instance.json';

export function instancePath(stateDir) {
  return path.join(stateDir, FILE_NAME);
}

function readState(file) {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch {
    return null;
  }
}

function writeState(file, state) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, `${JSON.stringify(state, null, 2)}\n`, 'utf8');
}

/**
 * 读取或创建实例身份。返回 { id, createdAt, requestedPort, actualPort }。
 * 幂等：已存在就原样返回，不重新生成 id。
 */
export function loadOrCreateInstance(stateDir, { now = () => new Date().toISOString() } = {}) {
  const file = instancePath(stateDir);
  const existing = readState(file);
  if (existing?.id) return existing;

  const state = { id: randomUUID(), createdAt: now(), requestedPort: null, actualPort: null };
  writeState(file, state);
  return state;
}

/**
 * 记录本次监听的端口。requested !== actual 即 degraded（端口被占用后换了端口）。
 * 不修改 id，也不写任何地址。
 */
export function recordPort(stateDir, { requested, actual }) {
  const file = instancePath(stateDir);
  const state = loadOrCreateInstance(stateDir);
  const next = {
    ...state,
    requestedPort: requested ?? null,
    actualPort: actual ?? null,
  };
  writeState(file, next);
  return next;
}

/** degraded 判据：请求端口与实际端口不一致，且两者都有值。 */
export function isDegraded(state) {
  return Boolean(state?.requestedPort && state?.actualPort && state.requestedPort !== state.actualPort);
}

export function degradedReason(state) {
  if (!isDegraded(state)) return null;
  return `port-in-use: requested ${state.requestedPort}, listening ${state.actualPort}`;
}
