// ReviewPromptStore
//
// 温和原生好评引导的持久化薄封装：所有条件判定完全委托给 DSHKit.ReviewPromptPolicy，
// 这里只负责 UserDefaults 读写与向 StoreKit 原生 requestReview 提供消费门控。

import Foundation
import DSHKit

@MainActor
final class ReviewPromptStore {
    static let shared = ReviewPromptStore()

    private enum Keys {
        static let completedTurns = "dsh-pocket.review.completed-turns"
        static let lastPromptedAt = "dsh-pocket.review.last-prompted-at"
        static let lastPromptedVersion = "dsh-pocket.review.last-prompted-version"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func loadState() -> ReviewPromptPolicy.State {
        let turns = defaults.integer(forKey: Keys.completedTurns)
        let timestamp = defaults.object(forKey: Keys.lastPromptedAt) as? Double
        let version = defaults.string(forKey: Keys.lastPromptedVersion)
        return ReviewPromptPolicy.State(
            completedRealTurns: turns,
            lastPromptedAt: timestamp.map(Date.init(timeIntervalSince1970:)),
            lastPromptedVersion: version
        )
    }

    private func saveState(_ state: ReviewPromptPolicy.State) {
        defaults.set(state.completedRealTurns, forKey: Keys.completedTurns)
        if let date = state.lastPromptedAt {
            defaults.set(date.timeIntervalSince1970, forKey: Keys.lastPromptedAt)
        }
        if let version = state.lastPromptedVersion {
            defaults.set(version, forKey: Keys.lastPromptedVersion)
        }
    }

    /// 记录一次远程回复完成（Demo 模式或失败轮次自动忽略）。
    func recordCompletedTurn(isDemoMode: Bool, hadFailure: Bool) {
        var state = loadState()
        let before = state.completedRealTurns
        ReviewPromptPolicy.recordCompletedTurn(state: &state, isDemoMode: isDemoMode, hadFailure: hadFailure)
        if state.completedRealTurns != before {
            saveState(state)
        }
    }

    /// 满足全部温和引导条件时登记本次触发并返回 true，由调用方触发原生 StoreKit requestReview。
    func consumeIfEligible(
        isDemoMode: Bool,
        hasActiveError: Bool,
        isComposing: Bool,
        currentVersion: String = AppInfo.version,
        now: Date = Date()
    ) -> Bool {
        var state = loadState()
        let context = ReviewPromptPolicy.Context(
            isDemoMode: isDemoMode,
            hasActiveError: hasActiveError,
            isComposing: isComposing,
            currentVersion: currentVersion,
            now: now
        )
        guard ReviewPromptPolicy.shouldRequestReview(state: state, context: context) else {
            return false
        }
        ReviewPromptPolicy.markPrompted(state: &state, version: currentVersion, at: now)
        saveState(state)
        return true
    }
}
