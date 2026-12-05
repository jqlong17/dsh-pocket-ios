// ApprovalCard

import SwiftUI
import DSHKit

/// 电脑端 `approval/request`（跨目录写盘、越权工具执行等）等待授权时显示的审批卡片。
///
/// 视觉语言对齐 `UserQuestionCard`：圆角卡片、语义图标、品牌绿主按钮，
/// 挂在当前会话输入栏上方（`ConversationActivityBar`），也支持在找不到目标会话时于 sheet 中就地审批。
struct ApprovalCard: View {
    let request: PendingApprovalRequest
    @Bindable var model: ConnectionModel

    private var isSubmitting: Bool {
        model.approvalInbox.isSubmitting(request.eventId)
    }

    private var reasonText: String {
        if let resolved = request.resolvedReason(preferEnglish: LanguageStore.shared.isEnglish),
           !resolved.isEmpty {
            return resolved
        }
        return L10n.tf("工具 %@ 请求越权执行", request.toolName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(.orange)
                Text(L10n.t("需要授权"))
                    .font(.footnote.weight(.semibold))
                Spacer()
                Text(L10n.t("来自电脑端 DSH"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button {
                    model.deferApproval(request)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting)
                .accessibilityLabel(L10n.t("留给电脑端处理"))
            }

            HStack(spacing: 6) {
                Image(systemName: "wrench.and.screwdriver")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(request.toolName)
                    .font(.caption.monospaced().weight(.medium))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(uiColor: .tertiarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Text(reasonText)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button {
                    model.answerApproval(request, decision: .reject)
                } label: {
                    Text(L10n.t("拒绝"))
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .foregroundStyle(.primary)
                        .background(Color(uiColor: .tertiarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting)
                .accessibilityIdentifier("approval-reject-button")

                Button {
                    model.answerApproval(request, decision: .allowOnce)
                } label: {
                    HStack(spacing: 6) {
                        if isSubmitting {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.75)
                        }
                        Text(isSubmitting ? L10n.t("提交中…") : L10n.t("允许一次"))
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .foregroundStyle(.white)
                    .background(Color(red: 0.08, green: 0.48, blue: 0.37).opacity(isSubmitting ? 0.6 : 1),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting)
                .accessibilityIdentifier("approval-allow-once-button")
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.8)
        )
        .padding(.horizontal)
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("approval-card")
    }
}

/// 当用户在会话列表或其它会话中时，顶部置顶提示有挂起中的授权请求，避免漏看。
struct PendingApprovalBanner: View {
    let request: PendingApprovalRequest
    let sessionTitle: String?
    var onOpen: () -> Void

    private var headline: String {
        if let title = sessionTitle, !title.isEmpty {
            return "\(L10n.t("等待授权")) · \(title)"
        }
        return "\(L10n.t("等待授权")) · \(request.toolName)"
    }

    private var subtitle: String {
        if let resolved = request.resolvedReason(preferEnglish: LanguageStore.shared.isEnglish),
           !resolved.isEmpty {
            return resolved
        }
        return L10n.tf("工具 %@ 请求越权执行", request.toolName)
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(L10n.t("去处理"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(red: 0.08, green: 0.48, blue: 0.37), in: Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.orange.opacity(0.10))
            .overlay(alignment: .bottom) {
                Divider()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("pending-approval-banner")
    }
}

/// 当待审批请求的会话尚未出现在本地会话列表中时，用独立 sheet 就地展示审批卡，保证绝不阻塞用户操作。
struct ApprovalFallbackSheet: View {
    let request: PendingApprovalRequest
    @Bindable var model: ConnectionModel
    var onClose: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ApprovalCard(request: request, model: model)
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .navigationTitle(L10n.t("权限审批"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("关闭"), action: onClose)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
