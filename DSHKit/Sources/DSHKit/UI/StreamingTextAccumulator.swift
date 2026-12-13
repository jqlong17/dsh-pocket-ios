import Foundation

/// 单个会话的实时助手流式文本累积器（纯逻辑、无 UI 依赖、可单测）。
///
/// 职责：
/// - 接收 `assistant-stream` 的 `start` / `text-delta` / `end`；
/// - 避免跨 attempt 拼接串字；
/// - 正式持久化 `assistant/message` 或 `turn/end` 到达时立即清零，保证流式气泡与正式气泡无缝切换不重复。
public struct StreamingTextAccumulator: Equatable, Sendable {
    public private(set) var attemptId: String?
    public private(set) var turn: Int?
    public private(set) var text: String = ""

    public init() {}

    public var isActive: Bool {
        attemptId != nil && !text.isEmpty
    }

    public mutating func begin(attemptId: String, turn: Int) {
        guard !attemptId.isEmpty else { return }
        if self.attemptId != attemptId {
            self.attemptId = attemptId
            self.turn = turn > 0 ? turn : nil
            self.text = ""
        } else if turn > 0 {
            self.turn = turn
        }
    }

    /// 追加一段增量文本；若该 chunk 被接受返回 `true`。
    @discardableResult
    public mutating func append(attemptId: String, delta: String) -> Bool {
        guard !delta.isEmpty else { return false }
        if let current = self.attemptId {
            // 新 attempt 直接来 delta（漏了 start 帧）时平滑切换，不丢失文本。
            if !attemptId.isEmpty && attemptId != current {
                self.attemptId = attemptId
                self.text = delta
                return true
            }
        } else {
            self.attemptId = attemptId.isEmpty ? "live" : attemptId
        }
        self.text += delta
        return true
    }

    /// 收到 `assistant-stream end` 时结束对应 attempt；返回是否有内容被清理。
    @discardableResult
    public mutating func end(attemptId: String) -> Bool {
        guard let current = self.attemptId else { return false }
        guard attemptId.isEmpty || attemptId == current else { return false }
        let hadContent = !text.isEmpty
        reset()
        return hadContent
    }

    public mutating func reset() {
        attemptId = nil
        turn = nil
        text = ""
    }
}
