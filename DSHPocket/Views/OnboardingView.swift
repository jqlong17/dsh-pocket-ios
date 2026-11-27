// OnboardingView

import SwiftUI

/// 首次进入的能力介绍（横滑，先讲「能干什么」，再让用户决定扫码还是演示）。
///
/// 为什么必须做（2026-11-27 用户反馈 + 数据）：
/// 原来启动后是 授权页 → 连接页（一个扫码框），新用户不知道这个 App 能做什么，
/// Day 1 留存只有 9%。这里用 4 页 mock 数据先建立预期，再给两条明确出口：
/// 「先体验演示模式」（零门槛）与「扫码连接我的电脑」。
struct OnboardingView: View {
    /// 完成回调：true = 直接进演示模式。
    let onFinish: (Bool) -> Void
    @State private var page = 0

    private let pageCount = 5

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(L10n.t("跳过")) { withAnimation { page = pageCount - 1 } }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 18)
                    .padding(.top, 18)
                    .accessibilityIdentifier("onboarding-skip")
            }

            TabView(selection: $page) {
                welcome.tag(0)
                conversationPage.tag(1)
                workspacePage.tag(2)
                connectPage.tag(3)
                privacyPage.tag(4)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack(spacing: 7) {
                ForEach(0..<pageCount, id: \.self) { index in
                    Capsule()
                        .fill(index == page ? Color(red: 0.08, green: 0.48, blue: 0.37) : Color.secondary.opacity(0.25))
                        .frame(width: index == page ? 18 : 7, height: 7)
                        .animation(.easeInOut(duration: 0.2), value: page)
                }
            }
            .padding(.bottom, 14)

            if page >= pageCount - 2 {
                VStack(spacing: 10) {
                    Button {
                        onFinish(true)
                    } label: {
                        Text(L10n.t("先看看演示")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("onboarding-demo")
                    Button {
                        onFinish(false)
                    } label: {
                        Text(L10n.t("扫码连接我的电脑")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("onboarding-connect")
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 18)
            } else {
                Button {
                    withAnimation { page += 1 }
                } label: {
                    Text(L10n.t("下一步")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, 22)
                .padding(.bottom, 18)
                .accessibilityIdentifier("onboarding-next")
            }
        }
        // 必须有不透明背景：fullScreenCover 默认是透明容器，
        // 不加会直接看到下面的会话列表（2026-11-27 真机截图确认）。
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .tint(Color(red: 0.08, green: 0.48, blue: 0.37))
        .interactiveDismissDisabled()
    }

    // MARK: - 第 1 页

    private var welcome: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "desktopcomputer.and.iphone")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(Color(red: 0.08, green: 0.48, blue: 0.37))
            VStack(spacing: 10) {
                Text(L10n.t("在手机上，接着用你电脑上的 DSH"))
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(L10n.t("电脑继续跑任务、留在原工作区；你出门在外用手机看进度、发指令、收结果。"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
            }
            Spacer()
        }
        .padding(.horizontal, 22)
    }

    // MARK: - 第 2 页（mock 对话）

    private var conversationPage: some View {
        VStack(spacing: 14) {
            pageTitle(L10n.t("任务在电脑上跑，你在手机上看"),
                      subtitle: L10n.t("消息、代码、表格都能正常显示；长任务完成会提醒你。"))
            VStack(alignment: .leading, spacing: 8) {
                mockBubble(isUser: true, text: L10n.t("把 tests 里失败的那三条修一下"))
                mockBubble(isUser: false, text: L10n.t("已定位：2 条断言写反了，1 条超时阈值太紧。改完 12 个测试全绿 ✅"))
                mockTable
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 18)
            Spacer()
        }
        .padding(.top, 10)
    }

    private var mockTable: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array([("测试", "结果"), ("分组 A", "通过"), ("分组 B", "通过")].enumerated()), id: \.offset) { index, row in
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
        VStack(spacing: 14) {
            pageTitle(L10n.t("换设备、换工作区，都不用重来"),
                      subtitle: L10n.t("电脑上的目录可以直接加成工作区；随时切回原来那轮对话。"))
            VStack(spacing: 0) {
                ForEach(Array(["dsh-pocket-ios", "onto", "投资分析"].enumerated()), id: \.offset) { index, name in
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
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 18)
            Spacer()
        }
        .padding(.top, 10)
    }

    // MARK: - 第 4 页（mock 主机 + 出口）

    private var connectPage: some View {
        VStack(spacing: 14) {
            pageTitle(L10n.t("一台手机，连多台电脑"),
                      subtitle: L10n.t("Mac、服务器都能加；局域网、Tailscale、Cloudflare 自动挑最快的一条。"))
            VStack(spacing: 0) {
                ForEach(Array([("Macbook", L10n.t("已连接")), ("阿里云服务器", L10n.t("未连接"))].enumerated()), id: \.offset) { index, row in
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
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 18)
            Spacer()
        }
        .padding(.top, 10)
    }


    // MARK: - 第 5 页（数据与隐私 + 同意）

    /// Apple 5.1.1(i)/5.1.2(i) 要求「发送前说清发什么、发给谁，并取得同意」。
    /// 放在引导最后一页，而不是启动时单独弹一个墙 —— 用户先看到价值，再看到说明。
    private var privacyPage: some View {
        VStack(spacing: 14) {
            pageTitle(L10n.t("你的数据怎么走"),
                      subtitle: L10n.t("继续之前，请了解这一点：内容只发到你自己那台 DSH 主机。"))
            VStack(alignment: .leading, spacing: 10) {
                privacyRow(L10n.t("发什么"), L10n.t("消息文本、你选的图片、会话上下文（含你选的工作区内容）。不发通讯录、定位、相册全量。"))
                privacyRow(L10n.t("发给谁"), L10n.t("只发到你自己运行、扫码配对的那台 DSH 主机；我们不运营中转，也不存你的内容。"))
                privacyRow(L10n.t("之后的 AI"), L10n.t("那台主机上你配置的模型提供方处理内容（例如 DeepSeek），App 无法更改。"))
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 18)
            Link(L10n.t("查看完整隐私政策"),
                 destination: URL(string: "https://dsh-pocket.docs.notta.uk/privacy")!)
                .font(.footnote)
            Button {
                PrivacyConsent.hasAccepted = true
                onFinish(false)
            } label: {
                Text(L10n.t("同意并开始使用")).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal, 22)
            .accessibilityIdentifier("onboarding-accept-privacy")
            Text(L10n.t("你可以随时在「设置 → 数据与隐私」里撤回。"))
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.top, 6)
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
                .padding(.horizontal, 20)
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
        }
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
