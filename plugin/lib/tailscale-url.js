// tailscale-url.js
//
// Tailscale 连接地址的「自我纠正」（纯逻辑，可单测）。
//
// 背景（2026-11-28 真实故障）：Mac 重装 Tailscale 后设备名从
// `ruskamacbook-pro-1` 变成 `ruskamacbook-pro`，而插件把旧地址缓存在
// tailscale.json 且**从不校验**——二维码永远指向一个已不存在的域名，
// 用户扫码只会看到「未连接」。对 App Store 用户来说这是致命体验。
//
// 规则：缓存只是加速，真实 DNSName 才算数；两者不一致时以真实为准并回写。

/** TS.net 的 Self.DNSName 带尾部点、可能大写：归一化成可放进 URL 的 host。 */
export function normalizeDNSName(value) {
  if (typeof value !== 'string') return null
  const trimmed = value.trim().replace(/\.$/, '').toLowerCase()
  return trimmed || null
}

/** 从缓存的 https URL 里取 host（取不到返回 null）。 */
export function cachedUrlHost(url) {
  if (typeof url !== 'string') return null
  try {
    const parsed = new URL(url.trim())
    return parsed.hostname ? parsed.hostname.toLowerCase() : null
  } catch {
    return null
  }
}

/**
 * 决定最终用哪个地址。
 * - 有真实 DNSName：用它（换域名即换地址），并报告 changed
 * - 没有真实值：退回缓存
 * - 都没有：url 为 null
 */
export function resolvedUrl({ cached, dnsName }) {
  const actual = normalizeDNSName(dnsName)
  const previousHost = cachedUrlHost(cached)
  if (!actual) {
    return { url: cached || null, changed: false, previousHost }
  }
  const url = `https://${actual}`
  return { url, changed: Boolean(previousHost && previousHost !== actual), previousHost }
}
