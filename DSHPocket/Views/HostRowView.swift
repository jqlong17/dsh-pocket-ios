// HostRowView

import SwiftUI
import DSHKit

/// 主机行：**连接页与设置页共用同一个结构**（2026-11-25 用户反馈两页不一致）。
///
/// 之前两页各写一套：连接页是「图标 + 名字 + 地址 + 铅笔/垃圾桶」，设置页是
/// 「勾选框 + 名字 + 地址 + 状态」。同一个东西两种长相，用户要在两处学两遍。
/// 现在统一为：**勾选框 + 名字（+地址数）+ 最优地址 / 右侧状态 / 重命名 + 删除**，
/// 当前主机的地址铺在下面，每条地址单独删除。
///
/// 交互约定：
/// - 整行点按 = 切换（失败要明示，见调用方）
/// - 行内按钮（重命名/删除/删地址）用 `.borderless`，**外层不用 Button 包**——
///   SwiftUI 里按钮套按钮，内层永远收不到点击（实测点了没反应）。
struct HostRowView: View {
    @Bindable var model: ConnectionModel
    let host: DSHHost
    let isCurrent: Bool
    /// 正在切换到这台（显示转圈 + 文案）。
    let isSwitching: Bool
    /// 是否铺开地址子行（任意主机都能展开，用户点箭头控制）。
    let showsAddresses: Bool
    var onTap: () -> Void
    /// 展开/收起自己的地址列表。
    var onToggleAddresses: () -> Void
    var onRename: () -> Void
    var onDeleteHost: () -> Void
    var onDeleteEndpoint: (SavedEndpoint) -> Void
    var onSelectEndpoint: (SavedEndpoint) -> Void

    /// 勾选框列宽：主机行与地址子行共用，保证左边缘对齐。

    /// 同机多实例时名称加「· 端口 NNNN」：这是唯一能分清「哪台是刚扫的那台」的线索。
    private var displayName: String {
        guard let port = host.port else { return host.name }
        let hasSibling = model.hostStore.hosts.contains {
            $0.id != host.id && $0.machine == host.machine && $0.instanceId != host.instanceId
        }
        return hasSibling ? "\(host.name) · \(L10n.t("端口")) \(port)" : host.name
    }
    private let checkColumn: CGFloat = PocketSettingsMetrics.badgeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            mainRow
            if showsAddresses, host.endpoints.count > 1 {
                ForEach(host.endpoints) { endpoint in
                    addressRow(endpoint, isActive: endpoint.address == model.connection.serverAddress)
                        .padding(.leading, PocketSettingsMetrics.separatorLeadingInset)
                }
                .padding(.bottom, 4)
            }
        }
    }

    private var mainRow: some View {
        HStack(spacing: PocketSettingsMetrics.rowSpacing) {
            Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 20))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isCurrent ? PocketTheme.brandText : Color.secondary.opacity(0.45))
                .frame(width: checkColumn, alignment: .center)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(displayName).font(.body.weight(.medium))
                    if host.degraded {
                        Label(L10n.t("端口被占用，已换端口"), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    if host.endpoints.count > 1 {
                        Text(L10n.tf("%d 条地址", host.endpoints.count))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if let endpoint = host.preferredEndpoint {
                    Text("\(endpoint.transportLabel) · \(endpoint.address)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 6)

            if isSwitching {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("正在切换…")).font(.caption).foregroundStyle(.secondary)
                }
            } else if isCurrent {
                Text(model.connection.isConnected ? L10n.t("已连接") : L10n.t("未连接"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(model.connection.isConnected ? PocketTheme.brandText : Color.secondary)
            }

            if host.endpoints.count > 1 {
                Button(action: onToggleAddresses) {
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(showsAddresses ? 180 : 0))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(showsAddresses ? L10n.t("收起地址") : L10n.t("展开地址"))
                .accessibilityIdentifier("host-expand-\(host.name)")
            }

            Button(action: onRename) {
                Image(systemName: "pencil")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.t("重命名这台主机"))
            .accessibilityIdentifier("host-rename-\(host.name)")

            Button(action: onDeleteHost) {
                Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.t("删除这台主机"))
            .accessibilityIdentifier("host-delete-\(host.name)")
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }

    private func addressRow(_ endpoint: SavedEndpoint, isActive: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                .font(.subheadline)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isActive ? PocketTheme.brandText : Color.secondary.opacity(0.45))
                .frame(width: 20, alignment: .center)
            Text(endpoint.transportLabel)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            Text(endpoint.address)
                .font(.caption.monospaced())
                .foregroundStyle(isActive ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if !isActive {
                Button {
                    onDeleteEndpoint(endpoint)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L10n.t("删除这条地址"))
                .accessibilityIdentifier("endpoint-delete-\(endpoint.address)")
            }
        }
        .frame(minHeight: 36)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isActive else { return }
            onSelectEndpoint(endpoint)
        }
        .contextMenu {
            Button(role: .destructive) {
                onDeleteEndpoint(endpoint)
            } label: {
                Label(L10n.t("删除这条地址"), systemImage: "trash")
            }
        }
    }
}
