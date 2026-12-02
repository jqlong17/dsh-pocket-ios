import SwiftUI

/// 「记忆是怎么运作的」：给用户看的说明页。
///
/// 为什么单独一页而不是塞在设置 footer：记忆改写了用户发送的每一个 query，
/// 属于需要解释清楚才敢打开的功能；footer 只能放一句话。
struct MemoryExplainerView: View {
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label(L10n.t("实验功能"), systemImage: "flask")
                        .font(.headline)
                    Text(L10n.t("记忆只保存「结论」，不保存聊天记录。它跨会话存在，由你随时修改或删除。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section(L10n.t("开启后发生什么")) {
                Text(L10n.t("每次请求前，全局记忆和当前项目的记忆会被拼成一段系统提示，一起发给你配置的模型。"))
                Text(L10n.t("关掉开关后，完全不注入；已保存的条目会保留，但不再影响回答。"))
            }

            Section(L10n.t("存在哪")) {
                Text(L10n.t("记忆只存在你自己的电脑上：fact.json 保存当前事实，journey.jsonl 保存变化过程。"))
                Text(L10n.t("记忆页底部会显示 fact.json 的绝对路径，可以复制。"))
            }

            Section(L10n.t("作用域")) {
                Text(L10n.t("全局：任何会话都生效。"))
                Text(L10n.t("工作区：只在该项目里生效。"))
                Text(L10n.t("会话：只在当前这个会话里生效，适合临时约定。"))
            }

            Section(L10n.t("有什么用")) {
                Text(L10n.t("不用每次重复交代你的习惯和背景。"))
                Text(L10n.t("项目约定会自动带上，换一个会话也不丢。"))
                Text(L10n.t("它自己也能记：你明确说「记住」时，它会写进这里。"))
            }

            Section(L10n.t("注意")) {
                Text(L10n.t("记忆会随请求发给你配置的模型，不要存密码、密钥或身份证号。"))
                Text(L10n.t("它可能记错或记旧；看到不对就改掉或删掉。"))
                Text(L10n.t("这是实验功能，行为和上限都可能调整。"))
            }
        }
        .navigationTitle(L10n.t("记忆是怎么运作的"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
