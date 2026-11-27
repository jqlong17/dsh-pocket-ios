// cloudflare-named.js
//
// Cloudflare 命名隧道（Issue #2）：quick tunnel 的 *.trycloudflare.com 地址
// 每次重启都会变，手机端保存的地址随之失效。命名隧道的地址由配置的域名决定，
// 与进程无关，所以重启后手机不用重新配对。
//
// 这里只做「配置校验 + 参数生成」，不碰进程管理：
// 纯逻辑才可单测，进程行为交给 cloudflare.js。

import fs from 'node:fs';

function trimmed(value) {
  return typeof value === 'string' ? value.trim() : '';
}

/** 主机名：只接受裸域名（不允许 scheme 与路径，避免把 URL 当配置写进来）。 */
export function normalizeHostname(hostname) {
  const raw = trimmed(hostname);
  if (!raw) return null;
  if (raw.includes('://') || raw.includes('/') || raw.includes(' ')) return null;
  return raw;
}

/** 固定地址：命名隧道永远返回 https://<hostname>；配置不全返回 null。 */
export function namedAddress(hostname) {
  const host = normalizeHostname(hostname);
  return host ? `https://${host}` : null;
}

/**
 * 校验命名隧道配置。失败时给出原因，**绝不回退 quick tunnel**：
 * 降级会把「配置写错了」掩盖成「能用但地址会变」，用户下次重启才发现（Issue #2 的形态）。
 */
export function validateNamed({ hostname, tunnelId, credentialsFile } = {}) {
  const host = normalizeHostname(hostname);
  if (!host) return { ok: false, reason: 'hostname 无效：需要裸域名，例如 dsh.example.com' };

  const id = trimmed(tunnelId);
  if (!id) return { ok: false, reason: 'tunnelId 为空：请在 Cloudflare 控制台复制隧道 ID' };

  const file = trimmed(credentialsFile);
  if (!file) return { ok: false, reason: 'credentialsFile 为空：请填写 credentials JSON 的路径' };
  try {
    const stat = fs.statSync(file);
    if (!stat.isFile()) return { ok: false, reason: `credentials 不是文件：${file}` };
  } catch {
    return { ok: false, reason: `credentials 文件不存在或不可读：${file}` };
  }

  return { ok: true, args: buildRunArgs({ tunnelId: id, credentialsFile: file }), address: namedAddress(host) };
}

/**
 * cloudflared 启动参数。用 `run <tunnelId>` 而不是 `--url`：
 * `--url` 是 quick tunnel（随机地址），正是 Issue #2 要消除的东西。
 */
export function buildRunArgs({ tunnelId, credentialsFile }) {
  return ['tunnel', '--config', credentialsFile, 'run', String(tunnelId)];
}
