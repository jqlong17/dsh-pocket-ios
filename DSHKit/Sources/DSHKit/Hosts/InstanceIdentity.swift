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

/// 服务身份握手结果（`/dsh-pocket-ios/whoami`），同时适用于 HTTP 直连与 E2EE 中继。
public struct DSHServiceIdentity: Equatable, Sendable {
    public let instanceId: String?
    public let kind: String?
    public let machineName: String?

    public init(instanceId: String? = nil, kind: String? = nil, machineName: String? = nil) {
        self.instanceId = instanceId
        self.kind = kind
        self.machineName = machineName
    }

    /// 解析 `/dsh-pocket-ios/whoami` 的 JSON 响应体与 HTTP 响应头。
    ///
    /// 兼容当前运行中的旧版插件：即使 JSON body 里只有 `instanceId`/`kind`，
    /// 也能从 `x-dsh-machine` 与 `x-dsh-instance` 响应头里提取完整身份。
    public static func parse(data: Data, headers: [String: String]) -> DSHServiceIdentity {
        let normalizedHeaders = Dictionary(
            headers.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let value = root?["value"] as? [String: Any]
        let bodyId = InstanceIdentity.normalize(header: value?["instanceId"] as? String)
        let headerId = InstanceIdentity.normalize(header: normalizedHeaders["x-dsh-instance"])
        let rawKind = (value?["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let kind = (rawKind?.isEmpty == false) ? rawKind : nil
        let bodyMachine = MachineNamePolicy.resolve(header: value?["machineName"] as? String)
        let headerMachine = MachineNamePolicy.resolve(header: normalizedHeaders["x-dsh-machine"])
        return DSHServiceIdentity(
            instanceId: bodyId ?? headerId,
            kind: kind,
            machineName: bodyMachine ?? headerMachine
        )
    }
}

/// 服务身份握手（`/dsh-pocket-ios/whoami`）的探测结果。
///
/// 严格区分「网络/传输层不可达」与「服务端可达」：
/// - `.unreachable`：DNS 失败、Tailscale 未开启、超时、断网、中继不可达、或 5xx 网关/隧道断连。
///   此时绝不能触发 Pro 付费墙（`.multiHost` / `.acpBridge`），必须按真实网络错误中止并提示用户。
/// - `.reachable(identity, statusCode)`：服务端已响应（200 正常解析；4xx 老插件无 `/whoami` 时仍尽力提取响应头）。
public enum DSHServiceIdentityProbe: Equatable, Sendable {
    case reachable(identity: DSHServiceIdentity, statusCode: Int)
    case unreachable(description: String)

    public var allowsProGateEvaluation: Bool {
        if case .reachable = self { return true }
        return false
    }

    public var identity: DSHServiceIdentity? {
        if case .reachable(let identity, _) = self { return identity }
        return nil
    }

    /// 根据 HTTP 状态码、响应体与响应头构造探测结果：
    /// - 200：解析 JSON body + 响应头；
    /// - 5xx（含 502/503/504/530 等代理/隧道断连）：若无任何身份头，视为上游不可达（`.unreachable`）；
    /// - 其余非 200（如老版插件 404）：视为服务端可达，忽略错误体并尽力提取 `x-dsh-*` 响应头。
    public static func fromHTTPResponse(
        statusCode: Int,
        data: Data,
        headers: [String: String]
    ) -> DSHServiceIdentityProbe {
        if statusCode == 200 {
            return .reachable(identity: DSHServiceIdentity.parse(data: data, headers: headers), statusCode: statusCode)
        }
        let headerIdentity = DSHServiceIdentity.parse(data: Data(), headers: headers)
        if (500..<600).contains(statusCode)
            && headerIdentity.instanceId == nil
            && headerIdentity.machineName == nil {
            return .unreachable(description: "HTTP \(statusCode)")
        }
        return .reachable(identity: headerIdentity, statusCode: statusCode)
    }
}
