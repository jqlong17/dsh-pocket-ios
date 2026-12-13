import Foundation

/// 会话连接横幅的纯逻辑展示策略。
///
/// 设计灵感来自 `fish-pocket` 的 `quietReconnect`：
/// - 切页握手或短时网络抖动（< `quietReconnectSeconds`）静默重连，不在顶部弹橙条挤动布局；
/// - 只有持续超时或明确断连，才呈现悬浮状态提示。
public enum BannerConnectionKind: Equatable, Sendable {
    case idle
    case demo
    case connected
    case connecting
    case reconnecting
    case disconnected
}

public enum BannerVisibility: Equatable, Sendable {
    case hidden
    case demo
    case connecting
    case disconnected
}

public enum BannerPresentationPolicy {
    /// 短时握手 / 重连静默窗口（秒）。在此窗口内不打扰用户。
    public static let quietReconnectSeconds: TimeInterval = 4.0

    public static func visibility(
        kind: BannerConnectionKind,
        stateEnteredAt: Date?,
        now: Date,
        quietWindow: TimeInterval = quietReconnectSeconds,
        hideDemoBanner: Bool = false
    ) -> BannerVisibility {
        switch kind {
        case .demo:
            return hideDemoBanner ? .hidden : .demo
        case .connected, .idle:
            return .hidden
        case .disconnected:
            return .disconnected
        case .connecting, .reconnecting:
            guard let entered = stateEnteredAt else { return .hidden }
            let elapsed = now.timeIntervalSince(entered)
            return elapsed >= quietWindow ? .connecting : .hidden
        }
    }

    /// 如果当前仍处于静默窗口内，返回还需等待多久再复查；否则返回 nil。
    public static func remainingQuietDelay(
        kind: BannerConnectionKind,
        stateEnteredAt: Date?,
        now: Date,
        quietWindow: TimeInterval = quietReconnectSeconds
    ) -> TimeInterval? {
        guard kind == .connecting || kind == .reconnecting, let entered = stateEnteredAt else {
            return nil
        }
        let remaining = quietWindow - now.timeIntervalSince(entered)
        return remaining > 0 ? remaining : nil
    }
}
