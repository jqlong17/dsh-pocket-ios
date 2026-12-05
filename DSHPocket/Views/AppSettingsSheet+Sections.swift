// AppSettingsSheet+Sections
//
// 设置页的各分组。从 AppSettingsSheet.swift 拆出（2026-12-02），两个原因：
//
// 1. **文件长度**：这些段并进主文件后到 814 行，超过 app 层 600 行阈值；
// 2. **类型检查时限**（更要紧）：全部塞进一个 Form 闭包时，整体表达式超过 Swift
//    类型检查时限，构建直接失败——`unable to type-check this expression in
//    reasonable time`，报错指向「自动切换连接」那一行（2026-12-02 实测）。
//    每段独立成 `some View` 属性后，单个表达式足够小，秒过。
//
// 分组顺序的理由见 `AppSettingsSheet.body` 顶部的四条原则。

import SwiftUI
import DSHKit

// 注意：这些属性**不能是 private**——它们与 `body` 不在同一个文件里，
// private 跨文件不可见（2026-12-02 首轮构建就是踩了这个：inaccessible due to 'private'）。
// internal 在这里足够：整个扩展只服务于 AppSettingsSheet。
extension AppSettingsSheet {

    // MARK: - 连接

    /// 哪台机器。置顶独占一组：连不上就什么都看不到。
    ///
    /// 三块职责分开：主机（哪台机器）→ 地址（这台机器怎么连）→ 添加（新的）。
    /// 之前把「当前连接」和「主机列表」拆成两块，同一件事说了两遍。
    @ViewBuilder
    var connectionSection: some View {
        Section {
            ForEach(model.hosts) { host in
                hostRow(host)
            }
        } header: {
            Text(L10n.t("连接"))
        } footer: {
            Text(L10n.t("点一行即切换；点右侧箭头可展开这台机器的地址，直接选一条连。左滑可重命名或删除整台。"))
        }
    }

    /// 添加新的机器或新的连接方式。紧跟在连接列表后面，是这一组的收尾动作。
    @ViewBuilder
    var addSection: some View {
        Section {
            Button {
                // 埋点：区分「按钮没触发」和「扫码器弹了又秒退」。
                model.recordDiagnostic("settings: 点击扫码，即将弹出扫码器 showScanner=true")
                showingScanner = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.body)
                        .foregroundStyle(.tint)
                        .frame(width: 28)
                    Text(L10n.t("扫码添加机器或连接方式"))
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
        } header: {
            Text(L10n.t("添加"))
        } footer: {
            Text(L10n.t("同一台机器再扫一次是加地址（局域网 / Tailscale / Cloudflare 会自动并入那台主机）；扫新机器先连上才切换——连不上会留在原来那台，并明确提示，不会静默切换到别的地址。"))
        }
    }

    /// 当前连接的细节：方式 / 状态 / 地址 / 稳定性 / 自动选路。
    ///
    /// 自动选路放在这里而不是「调试」：它直接决定走局域网还是切到别处，
    /// 是这个页面最有影响的开关，埋在调试里等于让人找不到。
    @ViewBuilder
    var currentConnectionSection: some View {
        // 断开之前最该确认的就是「我现在连的是哪条路」，所以「断开」放在这一段末尾。
        Section {
            LabeledContent(L10n.t("连接方式")) {
                Text(connectionKindLabel)
            }
            LabeledContent(L10n.t("状态")) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(connectionStatusColor)
                        .frame(width: 8, height: 8)
                    // 用 isConnected（HTTP 已连）而不是 liveConnection（实时流）：
                    // 后者要等用户点进某个会话才开始，停在设置页时会一直显示「未连接」，
                    // 明明会话列表都已经拉到了（实测：点切换后 HTTP 通，UI 仍显示未连接）。
                    Text(model.connection.isConnected ? L10n.t("已连接") : model.liveConnectionState)
                }
            }
            LabeledContent(L10n.t("地址")) {
                Text(model.connection.serverAddress)
                    .font(.footnote)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            LabeledContent(L10n.t("稳定性")) {
                HStack(spacing: 6) {
                    Sparkline(series: model.probeLatency[model.connection.serverAddress])
                        .frame(width: 46, height: 14)
                    Circle()
                        .fill(stability.color)
                        .frame(width: 8, height: 8)
                    Text(stability.label)
                }
            }
            Toggle(isOn: Binding(
                get: { model.autoRouteEnabled },
                set: { enabled in
                    model.autoRouteEnabled = enabled
                    if enabled { Task { await model.autoRouteIfEnabled() } }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("自动切换连接"))
                    Text(L10n.t("局域网可用时优先用它（更快），不可用时切到最快的一条"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            // 断开放这里而不是页面最末：它是「当前连接」的反操作，用户要找它时，
            // 就是在看「我连的是哪台、哪条路」。防误触靠下面那个确认弹窗——
            // 藏到屏幕底部挡不住误触，只是把寻找成本转嫁给用户。
            Button(role: .destructive) {
                showingDisconnectConfirm = true
            } label: {
                Text(L10n.t("断开连接"))
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        } header: {
            Text(L10n.t("当前连接"))
        } footer: {
            Text(L10n.t("断开后需要重新扫码或输入访问密码。"))
        }
    }

    // MARK: - 外观

    /// 外观与阅读：字号、列表形态、工具过程——都是「界面上看到什么」。
    ///
    /// 三项合成一段：拆成两段时中间夹着「断开连接」，视觉上把同一类事情割开了。
    @ViewBuilder
    var appearanceSection: some View {
        Section {
            Picker(L10n.t("外观"), selection: $appearanceRaw) {
                ForEach(AppearancePreference.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
            Picker(L10n.t("字号"), selection: $textSizeRaw) {
                ForEach(TextSizePreference.allCases) { size in
                    Text(size.title).tag(size.rawValue)
                }
            }
            .pickerStyle(.segmented)
            Picker(L10n.t("显示方式"), selection: $sessionListModeRaw) {
                ForEach(SessionListMode.allCases) { mode in
                    Text(mode.title()).tag(mode.rawValue)
                }
            }
            Toggle(isOn: Binding(
                get: { model.showToolProcess },
                set: { model.showToolProcess = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("显示工具过程"))
                    Text(L10n.t("关闭时为精简模式：不显示过程、最近的回复完整排版、更早的纯文本；开启后显示每轮的工具调用并全部完整排版"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(L10n.t("外观与阅读"))
        } footer: {
            Text(L10n.t("字号只影响对话正文，不影响列表与按钮。"))
        }
    }

    // MARK: - 提醒与发送

    /// 消息怎么到我、怎么发出去。与「界面上看到什么」不是一件事。
    ///
    /// 合成一段的理由：两项各自只有一行，分成两段时页面上出现两个一行高的组，
    /// 视觉上很碎，而它们服务的是同一个场景（生成中 / 生成完）。
    @ViewBuilder
    var alertsAndSendSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.completionAlertsEnabled },
                set: { _ in model.toggleCompletionAlerts() }
            )) {
                Text(L10n.t("完成提醒"))
            }
            Picker(selection: Binding(
                get: { model.busyEnterPreference },
                set: { mode in
                    Task { await model.setBusyEnterPreference(mode) }
                }
            )) {
                Text(L10n.t("插话发送")).tag(PromptMode.steer)
                Text(L10n.t("排队发送")).tag(PromptMode.queue)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("繁忙时的发送行为"))
                    Text(L10n.t("智能体运行时按下发送键的投递方式"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(L10n.t("提醒与发送"))
        } footer: {
            Text(L10n.t("发送方式与电脑端共用同一份设置。空闲时总是新开一轮，此设置只在生成中生效。"))
        }
    }

    // MARK: - 工作区

    /// 工作区：低频的维护动作。
    @ViewBuilder
    var workspaceSection: some View {
        Section(L10n.t("工作区")) {
            Button {
                openReorder()
            } label: {
                HStack {
                    Text(L10n.t("调整工作区顺序"))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.primary)
        }
    }
}
