// AppTab
//
// 底部主导航。当前只有两个：会话 / 设置。
// 用枚举而不是下标：以后加深链跳转（通知点开会话）时，不用到处写 tab 下标。

import Foundation

enum AppTab: String, CaseIterable, Identifiable {
    case sessions
    case memory
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sessions: return L10n.t("会话")
        case .memory: return L10n.t("记忆")
        case .settings: return L10n.t("设置")
        }
    }

    var symbol: String {
        switch self {
        case .sessions: return "bubble.left.and.bubble.right"
        case .memory: return "brain"
        case .settings: return "gearshape"
        }
    }
}
