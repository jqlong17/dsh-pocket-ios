// ReviewPromptPolicy
//
// 温和原生好评引导判定策略（纯逻辑、无 UI / StoreKit 依赖，可单测）。
// 仅在非 Demo 模式、累计成功完成 >= 5 轮真实远程回复、当前无错误、不在输入态、
// 距上次请求 >= 90 天且同版本不重复时，才允许调用系统原生 StoreKit requestReview。

import Foundation

public enum ReviewPromptPolicy {
    public static let minimumCompletedTurns = 5
    public static let minimumCooldownDays = 90
    public static let cooldownInterval: TimeInterval = TimeInterval(minimumCooldownDays) * 24 * 60 * 60

    public struct State: Equatable, Sendable {
        public var completedRealTurns: Int
        public var lastPromptedAt: Date?
        public var lastPromptedVersion: String?

        public init(
            completedRealTurns: Int = 0,
            lastPromptedAt: Date? = nil,
            lastPromptedVersion: String? = nil
        ) {
            self.completedRealTurns = completedRealTurns
            self.lastPromptedAt = lastPromptedAt
            self.lastPromptedVersion = lastPromptedVersion
        }
    }

    public struct Context: Equatable, Sendable {
        public let isDemoMode: Bool
        public let hasActiveError: Bool
        public let isComposing: Bool
        public let currentVersion: String
        public let now: Date

        public init(
            isDemoMode: Bool,
            hasActiveError: Bool,
            isComposing: Bool,
            currentVersion: String,
            now: Date = Date()
        ) {
            self.isDemoMode = isDemoMode
            self.hasActiveError = hasActiveError
            self.isComposing = isComposing
            self.currentVersion = currentVersion
            self.now = now
        }
    }

    /// 记录一次远程回复完成（Demo 模式或失败轮次不计入）。
    public static func recordCompletedTurn(state: inout State, isDemoMode: Bool, hadFailure: Bool) {
        guard !isDemoMode, !hadFailure else { return }
        state.completedRealTurns += 1
    }

    /// 判定当前时刻是否满足触发系统原生好评引导的全部条件。
    public static func shouldRequestReview(state: State, context: Context) -> Bool {
        guard !context.isDemoMode else { return false }
        guard !context.hasActiveError else { return false }
        guard !context.isComposing else { return false }
        let version = context.currentVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty else { return false }
        guard state.completedRealTurns >= minimumCompletedTurns else { return false }
        if let lastVersion = state.lastPromptedVersion, lastVersion == version {
            return false
        }
        if let lastPromptedAt = state.lastPromptedAt {
            let elapsed = context.now.timeIntervalSince(lastPromptedAt)
            if elapsed < cooldownInterval {
                return false
            }
        }
        return true
    }

    /// 记录已调用过系统好评请求（同一版本不重复、且 90 天内不再请求）。
    public static func markPrompted(state: inout State, version: String, at now: Date = Date()) {
        state.lastPromptedAt = now
        state.lastPromptedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
