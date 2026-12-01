// AppTab
//
// 1.2.0 的主导航：会话 / 机器 / 设置。
// 之所以单独成类型而不是散落的 Int：深链（通知点开会话）需要「跳到某个 tab」，
// 用枚举避免各处写 tab 下标。

import Foundation

enum AppTab: String, CaseIterable, Identifiable {
    case sessions
    case hosts
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sessions: return L10n.t("会话")
        case .hosts: return L10n.t("机器")
        case .settings: return L10n.t("设置")
        }
    }

    var symbol: String {
        switch self {
        case .sessions: return "bubble.left.and.bubble.right"
        case .hosts: return "desktopcomputer"
        case .settings: return "gearshape"
        }
    }
}
