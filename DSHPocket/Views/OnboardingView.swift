// OnboardingView

import SwiftUI

/// 首次进入的能力介绍（横滑 5 页；最后一页是数据说明 + 同意）。
///
/// 为什么这样排（2026-11-27 用户反馈 + D1 留存 9%）：
/// 原来启动就是扫码页，新用户不知道能做什么。这里先讲场景（带 mock 数据），
/// 最后讲数据去哪，再进入真正的连接页 —— 连接动作统一放在连接页，避免重复入口。
struct OnboardingView: View {
    /// 完成回调：true = 直接进演示模式（由连接页承担，这里恒为 false）。
    let onFinish: (Bool) -> Void
    @State private var page = 0

    private let pageCount = 5

    var body: some View {
        VStack(spacing: 0) {
            header
            TabView(selection: $page) {
                welcomePage.tag(0)
                conversationPage.tag(1)
                workspacePage.tag(2)
                hostsPage.tag(3)
                privacyPage.tag(4)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            pageDots
            bottomBar
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .tint(Color(red: 0.08, green: 0.48, blue: 0.37))
        .interactiveDismissDisabled()
    }

    // MARK: - 顶栏

    private var header: some View {
        HStack {
            Button {
                withAnimation { page = max(0, page - 1) }
            } label: {
                Label(L10n.t("上一步"), systemImage: "chevron.left")
                    .labelStyle(.titleAndIcon)
                    .font(.subheadline)
            }
            .opacity(page > 0 ? 1 : 0)
            .disabled(page == 0)
            .accessibilityIdentifier("onboarding-back")

            Spacer()

            Button(L10n.t("跳过")) { withAnimation { page = pageCount - 1 } }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("onboarding-skip")
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    // MARK: - 页码

    private var pageDots: some View {
        HStack(spacing: 7) {
            ForEach(0..<pageCount, id: \.self) { index in
                Capsule()
                    .fill(index == page ? Color(red: 0.08, green: 0.48, blue: 0.37) : Color.secondary.opacity(0.25))
                    .frame(width: index == page ? 18 : 7, height: 7)
                    .animation(.easeInOut(duration: 0.2), value: page)
            }
        }
        .padding(.vertical, 10)
    }

    // MARK: - 底栏（上一步 / 下一步 / 同意）

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if page == pageCount - 1 {
                Button {
                    PrivacyConsent.hasAccepted = true
                    onFinish(false)
                } label: {
                    Text(L10n.t("同意并开始使用")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("onboarding-accept-privacy")
            } else {
                Button {
                    withAnimation { page += 1 }
                } label: {
                    Text(L10n.t("下一步")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("onboarding-next")
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    // MARK: - 第 1 页

    private var welcomePage: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "desktopcomputer.and.iphone")
                    .font(.largeTitle)
                    .imageScale(.large)
                    .foregroundStyle(Color(red: 0.08, green: 0.48, blue: 0.37))
                    .padding(.top, 24)

                VStack(spacing: 10) {
                    Text(L10n.t("在手机上，接着用你电脑上的 DSH"))
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                    Text(L10n.t("电脑继续跑任务、留在原工作区；你出门在外用手机看进度、发指令、收结果。"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 12) {
                    highlightRow("bolt.fill", L10n.t("任务不中断"), L10n.t("Mac 上那轮对话继续跑，手机只是另一个窗口。"))
                    highlightRow("arrow.triangle.2.circlepath", L10n.t("随时切回"), L10n.t("换设备、换网络都不用重来。"))
                    highlightRow("lock.fill", L10n.t("只连你自己的机器"), L10n.t("不经过我们的服务器，内容只到你的 DSH。"))
                }
                .padding(16)
                .background(Color(uiColor: .secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.top, 4)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 12)
        }
    }

    private func highlightRow(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(red: 0.08, green: 0.48, blue: 0.37))
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - 第 2 页（mock 对话）

    private var conversationPage: some View {
        ScrollView {
            VStack(spacing: 14) {
                pageTitle(L10n.t("任务在电脑上跑，你在手机上看"),
                          subtitle: L10n.t("消息、代码、表格都能正常显示；长任务完成会提醒你。"))
                VStack(alignment: .leading, spacing: 8) {
                    mockBubble(isUser: true, text: L10n.t("把 tests 里失败的那三条修一下"))
                    mockBubble(isUser: false, text: L10n.t("已定位：2 条断言写反了，1 条超时阈值太紧。改完 12 个测试全绿 ✅"))
                    mockTable
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)
        }
    }

    private var mockTable: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array([(L10n.t("测试"), L10n.t("结果")), (L10n.t("分组 A"), L10n.t("通过")), (L10n.t("分组 B"), L10n.t("通过"))].enumerated()), id: \.offset) { index, row in
                HStack {
                    Text(row.0).font(.caption2.weight(index == 0 ? .semibold : .regular))
                    Spacer()
                    Text(row.1).font(.caption2)
                        .foregroundStyle(index == 0 ? .secondary : Color(red: 0.08, green: 0.48, blue: 0.37))
                }
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func mockBubble(isUser: Bool, text: String) -> some View {
        HStack {
            if isUser { Spacer() }
            Text(text)
                .font(.footnote)
                .foregroundStyle(isUser ? .white : .primary)
                .padding(.horizontal, 11).padding(.vertical, 8)
                .background(isUser ? Color(red: 0.08, green: 0.48, blue: 0.37) : Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            if !isUser { Spacer() }
        }
    }

    // MARK: - 第 3 页（mock 工作区）

    private var workspacePage: some View {
        ScrollView {
            VStack(spacing: 14) {
                pageTitle(L10n.t("换设备、换工作区，都不用重来"),
                          subtitle: L10n.t("电脑上的目录可以直接加成工作区；随时切回原来那轮对话。"))
                VStack(spacing: 0) {
                    ForEach(Array(["dsh-pocket-ios", "onto", L10n.t("投资分析")].enumerated()), id: \.offset) { index, name in
                        HStack(spacing: 10) {
                            Image(systemName: index == 0 ? "folder.fill" : "folder")
                                .foregroundStyle(index == 0 ? Color(red: 0.08, green: 0.48, blue: 0.37) : .secondary)
                            Text(name).font(.subheadline)
                            Spacer()
                            if index == 0 {
                                Text(L10n.t("当前")).font(.caption2)
                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                    .background(Color(red: 0.08, green: 0.48, blue: 0.37).opacity(0.12), in: Capsule())
                                    .foregroundStyle(Color(red: 0.08, green: 0.48, blue: 0.37))
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        if index < 2 { Divider().padding(.leading, 44) }
                    }
                }
                .background(Color(uiColor: .secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)
        }
    }

    // MARK: - 第 4 页（mock 主机）

    private var hostsPage: some View {
        ScrollView {
            VStack(spacing: 14) {
                pageTitle(L10n.t("一台手机，连多台电脑"),
                          subtitle: L10n.t("Mac、服务器都能加；局域网、Tailscale、Cloudflare 自动挑最快的一条。"))
                VStack(spacing: 0) {
                    ForEach(Array([("MacBook", L10n.t("已连接")), (L10n.t("云服务器"), L10n.t("未连接"))].enumerated()), id: \.offset) { index, row in
                        HStack(spacing: 10) {
                            Image(systemName: index == 0 ? "checkmark.square.fill" : "square")
                                .foregroundStyle(index == 0 ? Color(red: 0.08, green: 0.48, blue: 0.37) : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.0).font(.subheadline)
                                Text(index == 0 ? "https://ruska…ts.net" : "https://dsh-…:8443")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(row.1).font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        if index == 0 { Divider().padding(.leading, 44) }
                    }
                }
                .background(Color(uiColor: .secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)
        }
    }

    // MARK: - 第 5 页（数据与隐私 + 同意）

    /// Apple 5.1.1(i)/5.1.2(i)：发送前说清发什么、发给谁，并取得同意。
    /// 独立成一页（用户反馈：挤在别的页里会与按钮重叠），内容可滚动。
    private var privacyPage: some View {
        ScrollView {
            VStack(spacing: 14) {
                pageTitle(L10n.t("你的数据怎么走"),
                          subtitle: L10n.t("继续之前，请了解这一点：内容只发到你自己那台 DSH 主机。"))
                VStack(alignment: .leading, spacing: 12) {
                    privacyRow(L10n.t("发什么"),
                               L10n.t("消息文本、你选的图片、会话上下文（含你选的工作区内容）。不发通讯录、定位、相册全量。"))
                    privacyRow(L10n.t("发给谁"),
                               L10n.t("只发到你自己运行、扫码配对的那台 DSH 主机；我们不运营中转，也不存你的内容。"))
                    privacyRow(L10n.t("之后的 AI"),
                               L10n.t("那台主机上你配置的模型提供方处理内容（例如 DeepSeek），App 无法更改。"))
                }
                .padding(16)
                .background(Color(uiColor: .secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                Link(L10n.t("查看完整隐私政策"),
                     destination: URL(string: "https://dsh-pocket.docs.notta.uk/privacy")!)
                    .font(.footnote)

                Text(L10n.t("你可以随时在「设置 → 数据与隐私」里撤回。"))
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
    }

    private func privacyRow(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold))
            Text(body).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - 共用

    private func pageTitle(_ title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }
}

/// 是否看过引导（看过后不再自动弹，可在设置里重看）。
enum OnboardingStore {
    private static let key = "onboarding.v1"
    static var hasSeen: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static func reset() { UserDefaults.standard.removeObject(forKey: key) }
}

extension Notification.Name {
    /// 设置里点了「重新查看功能介绍」：由根视图重新弹引导。
    static let replayOnboarding = Notification.Name("dsh.replayOnboarding")
}
