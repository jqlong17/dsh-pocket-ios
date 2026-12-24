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
    var badge: String? = nil
    var statusDotColor: Color? = nil

    var body: some View {
        HStack(spacing: PocketSettingsMetrics.rowSpacing) {
            SettingsIconBadge(systemName: icon, color: iconColor)
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if let badge, !badge.isEmpty {
                Text(badge)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(PocketTheme.brandText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(PocketTheme.brand.opacity(0.12), in: Capsule())
            }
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
    var badge: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                SettingsNavRow(title: title, icon: icon, iconColor: iconColor, value: value, badge: badge)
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

/// Wi-Fi / 蓝牙式极简电脑行：一机一行，左侧与设置页统一 29×29pt 图标列，右侧仅留单个 ⓘ 详情入口。
///
/// 首页不铺原始 URL 与成排操作图标；点击整行快速切换（当前主机则直进详情），点击 ⓘ 进入完整连接与地址管理页。
struct SettingsHostRow: View {
    let name: String
    let subtitle: String
    var icon: String = "desktopcomputer"
    let isCurrent: Bool
    let isConnected: Bool
    let isSwitching: Bool
    let statusDotColor: Color?
    let onSelect: () -> Void
    let onInspect: () -> Void

    var body: some View {
        HStack(spacing: PocketSettingsMetrics.rowSpacing) {
            SettingsIconBadge(
                systemName: icon,
                color: (isCurrent && isConnected) ? PocketTheme.brand : Color(uiColor: .systemGray3)
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if isSwitching {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(L10n.t("正在切换…"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    HStack(spacing: 5) {
                        if let statusDotColor {
                            Circle()
                                .fill(statusDotColor)
                                .frame(width: 7, height: 7)
                        }
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 8)

            Button(action: onInspect) {
                Image(systemName: "info.circle")
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(PocketTheme.brandText)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.t("连接详情"))
            .accessibilityIdentifier("host-info-\(name)")
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }
}

/// 纯平设置列表分组头：与会话列表工作区分组头保持同一字号、颜色与 20pt 左右对齐，无吸顶灰条。
struct SettingsPlainSectionHeader: View {
    let title: String
    var topPadding: CGFloat = PocketTabChromeMetrics.sectionHeaderTopPadding

    var body: some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(
                top: topPadding,
                leading: PocketTabChromeMetrics.horizontalPadding,
                bottom: 4,
                trailing: PocketTabChromeMetrics.horizontalPadding
            ))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// 将系统列表分割线的起点对齐到标题文字左边缘（Apple 原生设置页标准对齐方式）。
    func settingsRowSeparatorInset() -> some View {
        alignmentGuide(.listRowSeparatorLeading) { dimensions in
            dimensions[.leading] + PocketSettingsMetrics.separatorLeadingInset
        }
    }

    /// 统一纯平设置行的内边距与透明底色，和会话列表（20pt 左右边距）保持一致。
    func settingsPlainRowInsets() -> some View {
        self
            .listRowInsets(EdgeInsets(
                top: PocketTabChromeMetrics.rowVerticalPadding,
                leading: PocketTabChromeMetrics.horizontalPadding,
                bottom: PocketTabChromeMetrics.rowVerticalPadding,
                trailing: PocketTabChromeMetrics.horizontalPadding
            ))
            .listRowBackground(Color.clear)
    }
}
