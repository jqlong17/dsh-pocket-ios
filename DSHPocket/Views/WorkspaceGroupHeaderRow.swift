// WorkspaceGroupHeaderRow

import SwiftUI

/// 会话列表的工作区 / 置顶 / 其他分组头：
/// 以 `.headline` 主标题 + 柔和图标徽标 + 计数胶囊 + 折叠态状态点构建清晰层级，
/// 无论全部折叠还是展开浏览都具备一眼可扫的视觉结构。
struct WorkspaceGroupHeaderRow: View {
    enum Kind {
        case pinned
        case workspace
        case other

        var iconName: String {
            switch self {
            case .pinned: return "pin.fill"
            case .workspace: return "folder.fill"
            case .other: return "tray.fill"
            }
        }

        var iconColor: Color {
            switch self {
            case .pinned, .workspace: return PocketTheme.brandText
            case .other: return .secondary
            }
        }

        var badgeBackground: Color {
            switch self {
            case .pinned: return PocketTheme.brand.opacity(0.14)
            case .workspace: return PocketTheme.brand.opacity(0.11)
            case .other: return Color.secondary.opacity(0.10)
            }
        }
    }

    let title: String
    let sessionCount: Int
    let kind: Kind
    let isCollapsed: Bool
    let hasApproval: Bool
    let hasRunning: Bool
    let hasFinishedAwaiting: Bool
    let onTap: () -> Void

    private var collapsedStatusColor: Color? {
        guard isCollapsed else { return nil }
        if hasApproval { return .orange }
        if hasRunning { return .green }
        if hasFinishedAwaiting { return .red }
        return nil
    }

    var body: some View {
        // 必须用 Button：onTapGesture 会吃掉外层 contextMenu 的长按。
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: kind.iconName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(kind.iconColor)
                    .frame(width: PocketChrome.listIconSize, height: PocketChrome.listIconSize)
                    .background(kind.badgeBackground,
                                in: RoundedRectangle(cornerRadius: PocketChrome.listIconRadius, style: .continuous))
                    .accessibilityHidden(true)

                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textCase(nil)
                    .layoutDebug("S3", text: LayoutDebug.font(.headline))

                Spacer(minLength: 8)

                if let statusColor = collapsedStatusColor {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }

                Text("\(sessionCount)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.10), in: Capsule())
                    .layoutDebug("S5", text: LayoutDebug.font(.caption))

                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                    .animation(.snappy(duration: 0.2), value: isCollapsed)
                    .layoutDebug("S4", text: LayoutDebug.font(.caption))
            }
            .contentShape(Rectangle())
            .layoutDebug("S1", text: LayoutDebug.font(.headline))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("workspace-group-header-\(title)")
    }
}
