// TextSizePreference
//
// 字号偏好（设置里可调）。用系统 Dynamic Type 档位而不是硬编码 pt：
// SwiftUI 所有语义字号（.body/.headline/…）会自动跟着缩放，
// 我们的视图里没有 .system(size:) 硬编码，所以一处设置全站生效。

import SwiftUI

enum TextSizePreference: String, CaseIterable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: return L10n.t("小")
        case .medium: return L10n.t("标准")
        case .large: return L10n.t("大")
        }
    }

    /// 系统档位：标准＝.medium（比系统默认 .large 小一档，收紧后更像微信）。
    var dynamicTypeSize: DynamicTypeSize {
        switch self {
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        }
    }

    static let storageKey = "dsh-pocket.text-size"
}
