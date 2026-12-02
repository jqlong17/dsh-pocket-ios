// DisconnectedBanner
//
// 断线时不再把整页换成「连接页」——会话列表保持在原位，只在顶部提示条里说明状态。
// 为什么：连接页会丢掉用户正在看的会话上下文；而「掉线」绝大多数是暂时的，
// 自动重连成功后提示条自己消失即可（2026-12-02 用户反馈）。

import SwiftUI

struct DisconnectedBanner: View {
    let isReconnecting: Bool
    let onRetry: () -> Void
    let onOpenConnect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if isReconnecting {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "wifi.slash")
                    .foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(isReconnecting ? L10n.t("正在重连…") : L10n.t("未连接"))
                    .font(.footnote.weight(.semibold))
                Text(L10n.t("会话还在，连上后会自动刷新"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !isReconnecting {
                Button(L10n.t("重试"), action: onRetry)
                    .font(.footnote.weight(.semibold))
                Button(L10n.t("换连接"), action: onOpenConnect)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
    }
}
