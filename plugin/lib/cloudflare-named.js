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
 * 校验命名隧道配置。支持三种用法（优先级从高到低），失败时给出明确原因、绝不静默降级 quick：
 * 1) 外部自管模式（external=true）：本机已自行运行 cloudflared，仅校验固定域名；
 * 2) Tunnel Token 模式（推荐，Cloudflare Zero Trust 控制台一键复制 token）：校验域名 + token；
 * 3) 本地凭证模式（兼容旧配置）：校验域名 + tunnelId + credentialsFile。
 */
export function validateNamed({ hostname, token, external, tunnelId, credentialsFile } = {}) {
  const host = normalizeHostname(hostname);
  if (!host) return { ok: false, reason: 'hostname 无效：需要裸域名，例如 dsh.example.com' };

  if (external) {
    return { ok: true, external: true, args: null, address: namedAddress(host) };
  }

  const tok = trimmed(token);
  if (tok) {
    if (/\s/.test(tok) || tok.length < 20) {
      return { ok: false, reason: 'Tunnel Token 格式无效：请从 Cloudflare Zero Trust 控制台复制完整 Token' };
    }
    return { ok: true, external: false, args: buildRunArgs({ token: tok }), address: namedAddress(host) };
  }

  const id = trimmed(tunnelId);
  if (!id) return { ok: false, reason: '请填写 Cloudflare Tunnel Token（或展开高级选项填写 Tunnel ID 与凭证文件）' };

  const file = trimmed(credentialsFile);
  if (!file) return { ok: false, reason: 'credentialsFile 为空：请填写 credentials JSON / config.yml 路径' };
  try {
    const stat = fs.statSync(file);
    if (!stat.isFile()) return { ok: false, reason: `credentials 不是文件：${file}` };
  } catch {
    return { ok: false, reason: `credentials 文件不存在或不可读：${file}` };
  }

  return { ok: true, external: false, args: buildRunArgs({ tunnelId: id, credentialsFile: file }), address: namedAddress(host) };
}

/**
 * cloudflared 启动参数。
 * - Token 模式：`tunnel --no-autoupdate run --token <token>`（现代 Cloudflare Zero Trust 推荐）
 * - 本地凭证模式：`tunnel --config <file> run <tunnelId>`
 */
export function buildRunArgs({ token, tunnelId, credentialsFile }) {
  const tok = trimmed(token);
  if (tok) {
    return ['tunnel', '--no-autoupdate', 'run', '--token', tok];
  }
  return ['tunnel', '--config', credentialsFile, 'run', String(tunnelId)];
}
