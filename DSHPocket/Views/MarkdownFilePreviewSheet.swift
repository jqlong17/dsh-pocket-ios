// MarkdownFilePreviewSheet

import SwiftUI
import DSHKit

/// 点到本地 Markdown 文件链接时要预览的文件（绝对路径）。
struct MarkdownFilePreviewRequest: Identifiable, Equatable {
    let path: String
    var id: String { path }
    var name: String { MarkdownFileLink.displayName(for: path) }
}

/// 本地 Markdown 文件预览：从电脑的 `api/file` 读原文，用现有的 MarkdownRenderer 渲染。
///
/// 触发：消息里的 Markdown 链接指向本地 `.md` 文件（绝对路径 / file:// / 相对会话 cwd）。
/// 读取失败（404、超时、非 UTF-8）时会说清楚原因，可以重试。
struct MarkdownFilePreviewSheet: View {
    let file: MarkdownFilePreviewRequest
    @Bindable var model: ConnectionModel
    @Environment(\.dismiss) private var dismiss
    @State private var text: String?
    @State private var errorMessage: String?
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Group {
                if let text {
                    ScrollView {
                        MarkdownBody(text: text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                    }
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label(L10n.t("打不开这个文件"), systemImage: "doc.text.magnifyingglass")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button(L10n.t("重试")) { Task { await load() } }
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(file.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("完成")) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        guard let text else { return }
                        UIPasteboard.general.string = text
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                    .disabled(text == nil)
                    .accessibilityLabel(L10n.t("复制全文"))
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard text == nil else { return }
        errorMessage = nil
        guard let url = model.markdownImageURL(for: file.path) else {
            errorMessage = L10n.t("这个文件不在电脑上，或者地址已经不可用。")
            return
        }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            // 选中继要用中继 transport（dsh-relay:// 是自定义 scheme，URLSession 不认）。
            let (data, response) = try await httpTransport(for: url).data(for: request)
            let status = response.statusCode
            guard (200..<300).contains(status) else {
                errorMessage = L10n.tf("电脑回了 HTTP %d：文件可能已经被删除或改名。", status)
                return
            }
            guard let decoded = String(data: data, encoding: .utf8) else {
                errorMessage = L10n.t("这个文件不是 UTF-8 文本。")
                return
            }
            text = decoded
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
