// 插件自身的版本提示：解析与比较。
//
// 为什么单独成文件：面板每次打开都可能查 npm，但「要不要提示」是纯逻辑，
// 放这里可以脱离网络单测。

/** 把 `1.2.3` / `v1.2.3` / `0.10.0-rc.1` 解析成数字三元组；不合法返回 null。 */
export function parseVersion(input) {
  if (typeof input !== 'string') return null;
  const match = input.trim().match(/^v?(\d+)\.(\d+)\.(\d+)/);
  if (!match) return null;
  return { major: Number(match[1]), minor: Number(match[2]), patch: Number(match[3]) };
}

/**
 * `latest` 是否比 `current` 新。
 * 预发布后缀（-rc.1）不参与比较：npm 的 `latest` 标签一般不会指向预发布，
 * 真指向了也应按主版本判断，先提示用户再让他自己决定。
 */
export function isNewer(latest, current) {
  const a = parseVersion(latest);
  const b = parseVersion(current);
  if (!a || !b) return false;
  if (a.major !== b.major) return a.major > b.major;
  if (a.minor !== b.minor) return a.minor > b.minor;
  return a.patch > b.patch;
}
