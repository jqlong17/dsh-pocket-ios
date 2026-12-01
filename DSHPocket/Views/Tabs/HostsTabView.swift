// HostsTabView
//
// 1.2.0 的「机器」tab：所有已配对的 DSH 实例，点卡片即切换（原来要 4 步）。

import SwiftUI
import DSHKit

struct HostsTabView: View {
    @Bindable var model: ConnectionModel
    @State private var showingPairing = false
    @State private var switchingHostId: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.hosts) { host in
                        Button {
                            switchTo(host)
                        } label: {
                            row(for: host)
                        }
                        .buttonStyle(.plain)
                        .disabled(switchingHostId != nil)
                    }
                } header: {
                    Text(L10n.t("已配对的电脑"))
                } footer: {
                    Text(L10n.t("点一下即切换；会话与发送都跟随当前机器。"))
                }
            }
            .navigationTitle(AppTab.hosts.title)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingPairing = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel(L10n.t("添加机器"))
                }
            }
            .sheet(isPresented: $showingPairing) {
                NavigationStack {
                    ConnectView(model: model, connection: model.connection)
                        .navigationTitle(L10n.t("添加机器"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(L10n.t("取消")) { showingPairing = false }
                            }
                        }
                }
            }
        }
    }

    @ViewBuilder
    private func row(for host: DSHHost) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "desktopcomputer")
                .foregroundStyle(host.id == model.currentHostId ? PocketChrome.brandText : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(host.name).font(.body.weight(.medium))
                Text(host.machine ?? host.endpoints.first?.address ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if switchingHostId == host.id {
                ProgressView()
            } else if host.id == model.currentHostId {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(PocketChrome.brandText)
                    .accessibilityLabel(L10n.t("当前使用"))
            }
        }
        .contentShape(Rectangle())
    }

    private func switchTo(_ host: DSHHost) {
        guard host.id != model.currentHostId else { return }
        switchingHostId = host.id
        Task { @MainActor in
            _ = await model.switchHost(to: host.id)
            switchingHostId = nil
        }
    }
}
