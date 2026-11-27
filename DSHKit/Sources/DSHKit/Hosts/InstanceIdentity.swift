// InstanceIdentity

import Foundation

/// 「这是哪一个 DSH 实例」的归一化（纯逻辑，可单测）。
///
/// 背景（Issue #1，2026-11-24 用户反馈）：同一台机器跑两个 DSH 实例时 hostname 相同，
/// 只按机器名归组会把它们并成一台 → 手机连到错误的实例且不报错。
/// 实例身份用插件落盘的 instanceId，跨重启稳定；机器名只作为老插件的回退键。
public enum InstanceIdentity {
    public static let maxLength = 64

    /// 规范化响应头里的实例 id：trim、空串视为 nil、超长截断。
    public static func normalize(header: String?) -> String? {
        guard let header else { return nil }
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxLength))
    }

    /// 归组键：优先 instanceId，其次机器名；都没有就是 nil（nil 永不参与合并）。
    public static func groupingKey(instanceId: String?, machineName: String?) -> String? {
        let id = normalize(header: instanceId)
        if let id { return id }
        let machine = machineName?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let machine, !machine.isEmpty else { return nil }
        return machine
    }
}
