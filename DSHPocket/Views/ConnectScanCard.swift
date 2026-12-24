// ConnectScanCard

import SwiftUI
import UIKit

/// 连接页的极简两步扫码卡：
/// 1. 电脑端安装 `dsh-pocket-ios` 并打开「手机访问（iOS）」二维码
/// 2. 在电脑端选好方式（默认仅露 2 项：Pocket 中继 E2EE 与 局域网；Cloudflare/Tailscale/EasyTier 折叠在「更多连接方式」里），再扫码连接。
struct ConnectScanCard: View {
    @Binding var showingScanner: Bool
    var isConnecting: Bool = false
    @State private var showMoreModes = false
    @State private var copiedPluginName = false

    private var brand: Color { PocketTheme.brand }
    private var card: Color { Color(uiColor: .secondarySystemGroupedBackground) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "qrcode.viewfinder")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(brand)
                Text(L10n.t("扫码连接电脑"))
                    .font(.headline)
                Spacer()
                Text(L10n.t("推荐"))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(brand.opacity(0.12), in: Capsule())
                    .foregroundStyle(brand)
            }

            // Step 1 — 在电脑端打开二维码
            VStack(alignment: .leading, spacing: 8) {
                stepHeader("1", L10n.t("在电脑端打开二维码"))
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("在电脑 DSH → 设置 → 内置插件 安装连接器："))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .center, spacing: 8) {
                        Text("dsh-pocket-ios")
                            .font(.footnote.monospaced().weight(.medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                        Button {
                            UIPasteboard.general.string = "dsh-pocket-ios"
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            copiedPluginName = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedPluginName = false
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: copiedPluginName ? "checkmark" : "doc.on.doc")
                                Text(copiedPluginName ? L10n.t("已复制") : L10n.t("复制"))
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(brand)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(brand.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.t("复制插件名 dsh-pocket-ios"))
                        Spacer(minLength: 0)
                    }
                    Text(L10n.t("然后在 设置 → 手机访问（iOS） 打开配对二维码。"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 26)
            }

            Divider()

            // Step 2 — 在电脑端选好方式，再扫码
            VStack(alignment: .leading, spacing: 8) {
                stepHeader("2", L10n.t("在电脑端选好方式，再扫码"))
                VStack(alignment: .leading, spacing: 8) {
                    modeRow(
                        icon: "lock.shield",
                        title: L10n.t("Pocket 中继 (E2EE)"),
                        detail: L10n.t("跨网免 VPN，不冲突代理"),
                        highlighted: true
                    )
                    modeRow(
                        icon: "wifi",
                        title: L10n.t("局域网"),
                        detail: L10n.t("同 Wi-Fi 最快，手机不用装其他 App")
                    )

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showMoreModes.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(L10n.t("更多连接方式"))
                                .font(.caption.weight(.medium))
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .rotationEffect(.degrees(showMoreModes ? 180 : 0))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)

                    if showMoreModes {
                        VStack(alignment: .leading, spacing: 8) {
                            modeRow(
                                icon: "cloud",
                                title: L10n.t("Cloudflare"),
                                detail: L10n.t("免装 App 远程直连，首次需下载约 20MB")
                            )
                            modeRow(
                                icon: "network",
                                title: L10n.t("Tailscale"),
                                detail: L10n.t("双端登录同一账号，地址固定")
                            )
                            modeRow(
                                icon: "point.3.connected.trianglepath.dotted",
                                title: L10n.t("EasyTier"),
                                detail: L10n.t("需先在手机代理（如 Shadowrocket）加载订阅配置")
                            )
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(.leading, 26)
            }

            Button {
                showingScanner = true
            } label: {
                HStack(spacing: 8) {
                    if isConnecting {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "qrcode.viewfinder")
                    }
                    Text(isConnecting ? L10n.t("正在连接") : L10n.t("扫一扫，连接电脑"))
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .foregroundStyle(.white)
                .background(brand, in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(isConnecting)
            .opacity(isConnecting ? 0.82 : 1)
            .buttonStyle(.plain)
            .accessibilityIdentifier("scan-connect-button")
        }
        .padding(14)
        .background(card, in: RoundedRectangle(cornerRadius: 14))
    }

    private func stepHeader(_ number: String, _ title: String) -> some View {
        HStack(spacing: 8) {
            Text(number)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(brand, in: Circle())
            Text(title)
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 0)
        }
    }

    private func modeRow(icon: String, title: String, detail: String, highlighted: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: icon)
                .font(.caption.weight(.medium))
                .foregroundStyle(highlighted ? brand : .secondary)
                .frame(width: 24, height: 24)
                .background((highlighted ? brand : Color.secondary).opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.footnote.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}
