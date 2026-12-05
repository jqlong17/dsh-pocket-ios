// SettingsComponents
//
// Apple 原生设置页统一视觉组件：
// - 29×29pt 连续 7pt 圆角 SF Symbol 图标徽章（遵循 PocketSettingsMetrics）
// - 统一导航行（图标 + 标题 + 可选状态圆点 + 右侧摘要值）
// - 列表分割线与标题文字左边缘精准对齐（不穿过图标徽章）

import SwiftUI
import DSHKit

/// Apple 原生设置风格的圆角方形 SF Symbol 图标徽章。
struct SettingsIconBadge: View {
    let systemName: String
    let color: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: PocketSettingsMetrics.badgeCornerRadius, style: .continuous)
                .fill(color.gradient)
            Image(systemName: systemName)
                .font(.system(size: PocketSettingsMetrics.glyphSize, weight: .medium))
                .foregroundStyle(.white)
                .symbolRenderingMode(.monochrome)
        }
        .frame(width: PocketSettingsMetrics.badgeSize, height: PocketSettingsMetrics.badgeSize)
        .accessibilityHidden(true)
    }
}

/// 统一设置列表行：用于 `NavigationLink` 的 label，保证图标、标题、右侧当前值摘要完全对齐。
struct SettingsNavRow: View {
    let title: String
    let icon: String
    let iconColor: Color
    var value: String? = nil
    var statusDotColor: Color? = nil

    var body: some View {
        HStack(spacing: PocketSettingsMetrics.rowSpacing) {
            SettingsIconBadge(systemName: icon, color: iconColor)
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let value, !value.isEmpty {
                HStack(spacing: 6) {
                    if let statusDotColor {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 7, height: 7)
                    }
                    Text(value)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }
}

/// 用于动作型设置行（弹窗 / 扫码），保持与 `NavigationLink` 行一致的图标徽章与右侧箭头。
struct SettingsActionRow: View {
    let title: String
    let icon: String
    let iconColor: Color
    var value: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                SettingsNavRow(title: title, icon: icon, iconColor: iconColor, value: value)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsRowSeparatorInset()
    }
}

extension View {
    /// 将系统列表分割线的起点对齐到标题文字左边缘（Apple 原生设置页标准对齐方式）。
    func settingsRowSeparatorInset() -> some View {
        alignmentGuide(.listRowSeparatorLeading) { dimensions in
            dimensions[.leading] + PocketSettingsMetrics.separatorLeadingInset
        }
    }
}
