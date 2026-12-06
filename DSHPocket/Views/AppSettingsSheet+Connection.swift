// AppSettingsSheet+Connection

import SwiftUI
import DSHKit

/// 设置页里「主机 / 地址」相关的行视图。
///
/// 拆出来的原因：AppSettingsSheet 本身已经 690 行（app 阈值 600），
/// 而连接这块的视图与其它设置项（语言、工作区、调试）没有耦合，
/// 放在一起只会让「这一页有哪些设置」变得难读。
extension AppSettingsSheet {
    /// 当前主机（顶部那块用）。
    /// 当前连接的主机：**由实际地址反推**，不是「上次选中的主机」。
    /// 两者在回滚/兜底时会分叉，用它才能保证「界面显示的那台 == 会话列表那台」。
    var currentHost: DSHHost? {
        model.connectedHost
    }


    /// 设置页极简电脑行（Wi-Fi / 蓝牙风格）：一机一行，点整行切换（当前主机进详情），点 ⓘ 进连接与地址详情页，左滑快捷重命名/删除。
    @ViewBuilder
    func hostRow(_ host: DSHHost) -> some View {
        let isCurrent = host.id == model.connectedHost?.id
        SettingsHostRow(
            name: hostDisplayName(host),
            subtitle: hostSubtitle(host, isCurrent: isCurrent),
            isCurrent: isCurrent,
            isConnected: model.connection.isConnected,
            isSwitching: switchingTo == host.id,
            statusDotColor: isCurrent ? connectionStatusColor : nil,
            onSelect: {
                if isCurrent {
                    inspectedHostId = host.id
                } else {
                    switchTo(host)
                }
            },
            onInspect: { inspectedHostId = host.id }
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingHostDelete = host
            } label: {
                Label(L10n.t("删除整台"), systemImage: "trash")
            }
            Button {
                renamingHostId = host.id
                renameHostText = host.name
            } label: {
                Label(L10n.t("重命名"), systemImage: "pencil")
            }
            .tint(.blue)
        }
    }

    /// 同机多实例时追加端口区分，其它情况直接显示主机名。
    private func hostDisplayName(_ host: DSHHost) -> String {
        guard let port = host.port else { return host.name }
        let hasSibling = model.hosts.contains {
            $0.id != host.id && $0.machine == host.machine && $0.instanceId != host.instanceId
        }
        return hasSibling ? "\(host.name) · \(L10n.t("端口")) \(port)" : host.name
    }

    /// 首页极简副标题：不展示原始 URL，只用人类可读的方式说明连接状态或地址概要。
    private func hostSubtitle(_ host: DSHHost, isCurrent: Bool) -> String {
        if isCurrent {
            if model.connection.isConnected {
                return "\(connectionKindLabel) · \(L10n.t("已连接"))"
            }
            return model.liveConnectionState
        }
        let kind = host.preferredEndpoint?.kind.label ?? L10n.t("未连接")
        if host.endpoints.count > 1 {
            return "\(kind) · \(L10n.tf("%d 条地址", host.endpoints.count))"
        }
        return kind
    }

    /// 点主机即切换；失败明示，不静默回退。
    func switchTo(_ host: DSHHost) {
        guard host.id != model.currentHostId, switchingTo == nil else { return }
        switchingTo = host.id
        Task {
            let ok = await model.switchHost(to: host.id)
            switchingTo = nil
            if !ok {
                switchError = L10n.t("连不上 ") + host.name
                    + L10n.t("，已保持原连接不变。检查那台机器的 DSH 是否在运行。")
            }
        }
    }
}
