import Foundation

/// 演示模式与压测场景的纯逻辑策略（无 UI 依赖、可单测）。
public enum DemoModePolicy {
    public struct DemoHostSpec: Equatable, Sendable {
        public let id: String
        public let name: String
        public let machine: String
        public let addresses: [(address: String, isLan: Bool)]

        public static func == (lhs: DemoHostSpec, rhs: DemoHostSpec) -> Bool {
            lhs.id == rhs.id && lhs.name == rhs.name && lhs.machine == rhs.machine
                && lhs.addresses.count == rhs.addresses.count
                && zip(lhs.addresses, rhs.addresses).allSatisfy { $0.address == $1.address && $0.isLan == $1.isLan }
        }
    }

    /// 演示模式内置双主机配置（用于 UI 测试验证「删除单地址不影响其他主机」）。
    public static let demoHosts: [DemoHostSpec] = [
        DemoHostSpec(
            id: "demo-host-a",
            name: "DSH 1 Mac",
            machine: "demo-mac",
            addresses: [
                ("http://192.168.1.10:3093", true),
                ("https://demo-a.trycloudflare.com", false),
                ("https://demo-a.ts.net", false)
            ]
        ),
        DemoHostSpec(
            id: "demo-host-b",
            name: "DSH 2 阿里云",
            machine: "demo-aliyun",
            addresses: [
                ("https://demo-b.ts.net:8443", false)
            ]
        )
    ]

    /// 演示模式下是否允许发送一条本地模拟消息。
    public static func canSend(trimmedText: String, imageCount: Int, hasSelectedSession: Bool, isSending: Bool) -> Bool {
        guard hasSelectedSession, !isSending else { return false }
        return !trimmedText.isEmpty || imageCount > 0
    }

    /// 演示模式下模拟回复的固定中文说明。
    public static let simulatedReplyText =
        "（演示模式）这是内置的示例回复，不会真正调用模型。\n\n连接电脑后，消息会发给本机的 DSH，助手回复与工具过程会实时出现在这里。"

    /// 压测会话的所属工作区路径分配规则。
    public static func stressSessionCwd(at index: Int) -> String {
        index % 7 == 0 ? "~/projects/stress" : "~/projects/other"
    }

    /// 把「距今多少秒」换算成 DSH 协议要求的**毫秒**时间戳（避免写秒导致会话列表显示 1970 年）。
    public static func sessionUpdatedAtMilliseconds(now: Date = Date(), secondsAgo: TimeInterval) -> Double {
        (now.timeIntervalSince1970 - secondsAgo) * 1000
    }
}
