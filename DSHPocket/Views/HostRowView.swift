// HostRowView

import SwiftUI
import DSHKit

/// 主机行：**连接页与设置页共用同一个结构**（2026-11-25 用户反馈两页不一致）。
///
/// 布局按「一眼能读」重排（2026-12-01）：
///
/// ```
/// ☑  DSH 2                      已连接   ⋯
///    https://xxx.trycloudflare.com
///    [公网] 3 条地址 ⌄
/// ```
///
/// 之前把「3 条地址 / 转圈 / 箭头 / 铅笔 / 垃圾桶」全部塞在名字右边，
/// 名字一长或状态文字一宽就换行，"3 条地址"被挤成两行。现在：
/// - 状态只留最必要的文字，操作收进右侧「⋯」菜单；
/// - 地址独占一行，等宽字体 + 中间截断，永远单行；
/// - 多地址的主机用一枚胶囊按钮「3 条地址 ⌄」，点开逐条选择。
///
/// 交互约定：
/// - 整行点按 = 切换（失败要明示，见调用方）
/// - 行内按钮用 `.borderless`，**外层不用 Button 包**
struct HostRowView: View {
    @Bindable var model: ConnectionModel
    let host: DSHHost
    let isCurrent: Bool
    let isSwitching: Bool
    let showsAddresses: Bool
    var onTap: () -> Void
    var onToggleAddresses: () -> Void
    var onRename: () -> Void
    var onDeleteHost: () -> Void
    var onDeleteEndpoint: (SavedEndpoint) -> Void
    var onSelectEndpoint: (SavedEndpoint) -> Void

    private let checkColumn: CGFloat = 26

    /// 同机多实例时名称加「· 端口 NNNN」：这是唯一能分清「哪台是刚扫的那台」的线索。
    private var displayName: String {
        guard let port = host.port else { return host.name }
        let hasSibling = model.hosts.contains {
            $0.id != host.id && $0.machine == host.machine && $0.instanceId != host.instanceId
        }
        return hasSibling ? "\(host.name) · \(L10n.t("端口")) \(port)" : host.name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            mainRow
            if showsAddresses, host.endpoints.count > 1 {
                VStack(spacing: 2) {
                    ForEach(host.endpoints) { endpoint in
                        addressRow(endpoint, isActive: endpoint.address == model.connection.serverAddress)
                    }
                }
                .padding(.leading, checkColumn + 10)
                .padding(.bottom, 6)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 主行

    private var mainRow: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isCurrent ? "checkmark.square.fill" : "square")
                .font(.body)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary.opacity(0.45))
                .frame(width: checkColumn, alignment: .center)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 5) {
                titleLine
                addressLine
                if host.endpoints.count > 1 {
                    addressToggle
                }
            }

            Spacer(minLength: 4)
            trailingControls
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }

    /// 名字 + 状态：状态用胶囊，避免和长名字挤在一起换行。
    private var titleLine: some View {
        HStack(spacing: 6) {
            Text(displayName)
                .font(.body.weight(.medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)

            if host.degraded {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }

            if isCurrent, model.connection.isConnected {
                statusChip(L10n.t("已连接"), color: .accentColor)
            } else if isCurrent {
                statusChip(L10n.t("未连接"), color: .secondary)
            }
        }
    }

    private func statusChip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
            .fixedSize()
    }

    /// 当前首选地址：单行、等宽、中间截断，附带一种接入方式的标签。
    private var addressLine: some View {
        HStack(spacing: 6) {
            if let endpoint = host.preferredEndpoint {
                Text(endpoint.address)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(endpoint.kind.label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.1), in: Capsule())
                    .fixedSize()
            }
        }
        .frame(height: 18)
    }

    /// 「3 条地址 ⌄」：胶囊按钮，点开逐条选。
    private var addressToggle: some View {
        Button(action: onToggleAddresses) {
            HStack(spacing: 4) {
                Text(L10n.tf("%d 条地址", host.endpoints.count))
                    .font(.caption2.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(showsAddresses ? 180 : 0))
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
            .fixedSize()
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(showsAddresses ? L10n.t("收起地址") : L10n.t("展开地址"))
        .accessibilityIdentifier("host-expand-\(host.name)")
    }

    /// 右侧：切换进度 / 更多操作。操作收进菜单，避免一行塞四个图标。
    private var trailingControls: some View {
        HStack(spacing: 6) {
            if isSwitching {
                ProgressView().controlSize(.small)
            }
            Menu {
                Button {
                    onRename()
                } label: {
                    Label(L10n.t("重命名这台主机"), systemImage: "pencil")
                }
                Button(role: .destructive) {
                    onDeleteHost()
                } label: {
                    Label(L10n.t("删除这台主机"), systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.t("更多操作"))
            .accessibilityIdentifier("host-more-\(host.name)")
        }
        .padding(.top, 1)
    }

    // MARK: - 地址子行

    private func addressRow(_ endpoint: SavedEndpoint, isActive: Bool) -> some View {
        Button {
            guard !isActive else { return }
            onSelectEndpoint(endpoint)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                    .font(.footnote)
                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary.opacity(0.35))

                Text(endpoint.kind.label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(isActive ? Color.accentColor : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background((isActive ? Color.accentColor : Color.secondary).opacity(0.1), in: Capsule())
                    .fixedSize()

                Text(endpoint.address)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(isActive ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                if isActive {
                    Text(L10n.t("当前"))
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                        .fixedSize()
                } else {
                    Button {
                        onDeleteEndpoint(endpoint)
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(L10n.t("删除这条地址"))
                    .accessibilityIdentifier("endpoint-delete-\(endpoint.address)")
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isActive ? Color.accentColor.opacity(0.08) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                onDeleteEndpoint(endpoint)
            } label: {
                Label(L10n.t("删除这条地址"), systemImage: "trash")
            }
        }
    }
}
