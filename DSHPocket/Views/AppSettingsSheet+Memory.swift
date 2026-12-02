import SwiftUI
import DSHKit

/// 设置里的「记忆（实验）」：总开关 + 说明入口。
///
/// 为什么开关在设置、列表在 tab：记忆会改写每一轮请求，属于「行为开关」；
/// 具体记了什么属于「内容」，放在第三个 tab 里看和改。
extension AppSettingsSheet {
    @ViewBuilder
    var memorySection: some View {
        Section {
            Toggle(isOn: memoryEnabledBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("记忆（实验）"))
                    Text(L10n.t("跨会话记住你的偏好和项目约定"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            NavigationLink {
                MemoryExplainerView()
            } label: {
                Label(L10n.t("记忆是怎么运作的"), systemImage: "questionmark.circle")
            }
            if let memoryToggleError {
                Text(memoryToggleError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text(L10n.t("记忆"))
        } footer: {
            Text(L10n.t("开启后，记忆会在每次对话前注入。它会改写你看到的回答，所以默认关闭。"))
        }
        .task { await loadMemorySetting() }
    }

    /// 乐观切换：先动开关，失败再回滚并说明原因。
    var memoryEnabledBinding: Binding<Bool> {
        Binding(
            get: { memoryEnabled },
            set: { newValue in
                let previous = memoryEnabled
                memoryEnabled = newValue
                memoryToggleError = nil
                Task {
                    guard let client = try? model.rpcClient else {
                        memoryEnabled = previous
                        memoryToggleError = L10n.t("没有连接到电脑")
                        return
                    }
                    do {
                        memoryEnabled = try await client.setMemoryEnabled(newValue)
                    } catch {
                        memoryEnabled = previous
                        memoryToggleError = error.localizedDescription
                    }
                }
            }
        )
    }

    func loadMemorySetting() async {
        guard let client = try? model.rpcClient else { return }
        if let snapshot = try? await client.memory() {
            memoryEnabled = snapshot.enabled
        }
    }
}
