// AppSettingsSheet+Sections
//
// 设置根页的核心分组（Apple 原生「列表总览 + 二级详情」结构）：
// - connectionSection：已保存主机（一键切换）+ 扫码添加电脑 + 当前连接详情入口
// - preferencesSection：外观与阅读 / 提醒与发送 / 调整工作区顺序 / 语言 / [实验]记忆

import SwiftUI
import DSHKit

extension AppSettingsSheet {

    // MARK: - 组 1：电脑与连接

    /// 置顶独占第一组：主机列表一键切换，同一卡片内收纳扫码添加与当前连接详情入口。
    @ViewBuilder
    var connectionSection: some View {
        Section {
            ForEach(model.hosts) { host in
                hostRow(host)
                    .settingsRowSeparatorInset()
            }

            SettingsActionRow(
                title: L10n.t("扫码添加机器或连接方式"),
                icon: "qrcode.viewfinder",
                iconColor: PocketTheme.brand
            ) {
                model.recordDiagnostic("settings: 点击扫码，即将弹出扫码器 showScanner=true")
                showingScanner = true
            }

            NavigationLink {
                CurrentConnectionSettingsView(
                    model: model,
                    connectionKindLabel: connectionKindLabel,
                    connectionStatusColor: connectionStatusColor,
                    stability: stability,
                    onDisconnected: { dismissAfterDisconnect() }
                )
            } label: {
                SettingsNavRow(
                    title: L10n.t("当前连接"),
                    icon: "network",
                    iconColor: connectionStatusColor,
                    value: currentConnectionSummary,
                    statusDotColor: connectionStatusColor
                )
            }
            .settingsRowSeparatorInset()
        } header: {
            Text(L10n.t("电脑与连接"))
        } footer: {
            Text(L10n.t("点一行即切换；点右侧箭头展开多条地址，左滑可重命名或删除整台。"))
        }
    }

    // MARK: - 组 2：体验与偏好

    /// 统一采用 Apple 原生图标徽章 + 右侧当前值摘要的二级入口列表，不加多余标题与冗长脚注。
    @ViewBuilder
    var preferencesSection: some View {
        Section {
            NavigationLink {
                AppearanceSettingsView(model: model)
            } label: {
                SettingsNavRow(
                    title: L10n.t("外观与阅读"),
                    icon: "paintbrush.fill",
                    iconColor: PocketTheme.brand,
                    value: appearanceSummary
                )
            }
            .settingsRowSeparatorInset()

            NavigationLink {
                AlertsAndSendSettingsView(model: model)
            } label: {
                SettingsNavRow(
                    title: L10n.t("提醒与发送"),
                    icon: "bell.badge.fill",
                    iconColor: .orange,
                    value: busyEnterSummary
                )
            }
            .settingsRowSeparatorInset()

            SettingsActionRow(
                title: L10n.t("调整工作区顺序"),
                icon: "folder.fill",
                iconColor: .indigo
            ) {
                openReorder()
            }

            NavigationLink {
                LanguageSettingsView()
            } label: {
                SettingsNavRow(
                    title: L10n.t("语言"),
                    icon: "globe",
                    iconColor: .blue,
                    value: LanguageStore.shared.code.title()
                )
            }
            .settingsRowSeparatorInset()

            if FeatureFlags.memory {
                NavigationLink {
                    Form {
                        memorySection
                    }
                    .navigationTitle(L10n.t("记忆"))
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    SettingsNavRow(
                        title: L10n.t("记忆"),
                        icon: "brain",
                        iconColor: .purple
                    )
                }
                .settingsRowSeparatorInset()
            }
        }
    }

    // MARK: - 右侧摘要文案

    private var currentConnectionSummary: String {
        if model.connection.isConnected {
            return "\(connectionKindLabel) · \(L10n.t("已连接"))"
        }
        return model.liveConnectionState
    }

    private var appearanceSummary: String {
        let appearance = AppearancePreference(rawValue: appearanceRaw) ?? .system
        let textSize = TextSizePreference(rawValue: textSizeRaw) ?? .small
        return "\(appearance.title) · \(textSize.title)"
    }

    private var busyEnterSummary: String {
        model.busyEnterPreference == .steer ? L10n.t("插话发送") : L10n.t("排队发送")
    }
}
