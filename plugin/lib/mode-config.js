// mode-config.js
//
// mode.json 的合并逻辑（纯函数，可单测）。
//
// 为什么单独抽出来：原来的 saveMode 直接写 `{ mode }`，会把命名隧道配置一起抹掉——
// 用户切一次连接方式就得重填一遍域名，是很容易踩到的数据丢失（2026-11-27 复查发现）。

/** 合并：patch 覆盖同名字段，未提及的字段原样保留。 */
export function mergeModeConfig(existing, patch) {
  const base = (existing && typeof existing === 'object') ? existing : {};
  const next = { ...base, ...(patch ?? {}) };
  if (next.mode === undefined && base.mode !== undefined) next.mode = base.mode;
  return next;
}

/** 只取 Cloudflare 相关字段并做 trim；mode 非 named 一律归为 quick。 */
export function pickCloudflareConfig(raw) {
  const source = (raw && typeof raw === 'object') ? raw : {};
  const mode = source.mode === 'named' ? 'named' : 'quick';
  const trim = (value) => (typeof value === 'string' ? value.trim() : '');
  // 临时/固定都要支持、可来回切：切到 quick 也把域名等字段留下，
  // 否则用户每切一次都得重填一遍（实测最容易劝退的一步）。
  return {
    mode,
    hostname: trim(source.hostname),
    token: trim(source.token),
    external: Boolean(source.external),
    tunnelId: trim(source.tunnelId),
    credentialsFile: trim(source.credentialsFile),
  };
}
