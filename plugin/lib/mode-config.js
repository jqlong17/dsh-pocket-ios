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

/**
 * 是否开启「Pocket 中继 (E2EE) 后台常开保底」。
 * 默认 true：无论当前面板展示 LAN / Tailscale / Cloudflare / EasyTier，
 * 后台都保持 E2EE 中继长连接作为跨网容灾保底；仅当用户显式设为 false 时关闭。
 */
export function resolveRelayAlwaysOn(config) {
  if (config && typeof config === 'object' && typeof config.relayAlwaysOn === 'boolean') {
    return config.relayAlwaysOn;
  }
  return true;
}

/**
 * 给定当前展示模式 `mode` 与持久化开关 `relayAlwaysOn`，判断后台是否应保活 Pocket 中继。
 * - `mode === 'relay'` 时必须运行；
 * - `relayAlwaysOn !== false`（默认 true）时，切到任何其它模式都保持中继不断开。
 */
export function shouldKeepRelayRunning({ mode, relayAlwaysOn = true } = {}) {
  return mode === 'relay' || relayAlwaysOn !== false;
}
