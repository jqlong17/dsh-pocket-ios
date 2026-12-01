// LayoutLoopGuard
//
// 布局回路的「探针」：某个视图只要在「测量 → 写回状态 → 又改变测量」的环里，
// 就会以远高于正常重排的频率反复 tick。这里按名字计数，超阈值就判定为回路。
//
// 纯逻辑、不依赖 UIKit，便于单测；DEBUG 才接线（Release 下调用方不调用或返回 false）。
//
// 阈值依据：120Hz 屏幕最坏情况下一帧一次重排 = 120 次/秒；
// 动画/滚动再密也远低于 480/秒。超过它基本只可能是回路。

import Foundation

public struct LayoutLoopGuard: Sendable {
    /// 1 秒窗口内允许的最大 tick 次数。
    public let limit: Int
    /// 统计窗口（秒）。
    public let window: TimeInterval

    private var current: String?
    private var windowStart: TimeInterval = 0
    private var count: Int = 0
    /// 本次窗口是否已经报过，避免同一窗口重复刷日志。
    public private(set) var reported = false

    public init(limit: Int = 480, window: TimeInterval = 1.0) {
        self.limit = limit
        self.window = window
    }

    /// 记录一次 tick。返回 true 表示「本窗口内已超过阈值」（调用方据此打一条 fault）。
    /// - Parameters:
    ///   - name: 稳定的名字（同一个测量点用同一个名字）。
    ///   - now: 当前时间（秒）；测试可注入。
    public mutating func tick(_ name: String, now: TimeInterval) -> Bool {
        if current != name {
            current = name
            windowStart = now
            count = 0
            reported = false
        }
        // 窗口过期 → 重新计数（名字不变也要重置，否则长跑会永远超阈值）
        if now - windowStart >= window {
            windowStart = now
            count = 0
            reported = false
        }
        count += 1
        guard count > limit else { return false }
        guard !reported else { return true }
        reported = true
        return true
    }
}
