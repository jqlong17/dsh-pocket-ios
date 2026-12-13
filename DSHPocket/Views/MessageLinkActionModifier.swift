// MessageLinkActionModifier

import SwiftUI
import UIKit
import DSHKit

/// 对话消息中的链接底部操作抽屉：
/// 避免 iOS 26 `confirmationDialog` 在无局部锚点时弹出到屏幕中央带偏移箭头，
/// 统一改用贴底自适应高度的原生底部 Sheet，单手拇指即可完成「打开链接」或「复制链接」。
struct MessageLinkActionModifier: ViewModifier {
    @Binding var activeURL: URL?
    let onCopied: (String) -> Void

    private struct PresentedLink: Identifiable {
        let url: URL
        var id: String { url.absoluteString }
    }

    private var presentedLink: Binding<PresentedLink?> {
        Binding(
            get: { activeURL.map(PresentedLink.init(url:)) },
            set: { activeURL = $0?.url }
        )
    }

    func body(content: Content) -> some View {
        content.sheet(item: presentedLink) { item in
            MessageLinkActionSheet(
                descriptor: MarkdownLinkDetector.actionDescriptor(for: item.url),
                onDismiss: { activeURL = nil },
                onCopied: { message in
                    activeURL = nil
                    onCopied(message)
                }
            )
        }
    }
}

private struct MessageLinkActionSheet: View {
    let descriptor: MarkdownLinkDetector.ActionDescriptor
    let onDismiss: () -> Void
    let onCopied: (String) -> Void

    @State private var contentHeight: CGFloat = 220

    private var iconName: String {
        if descriptor.isFileURL { return "doc.text.fill" }
        let scheme = descriptor.url.scheme?.lowercased()
        if scheme == "mailto" { return "envelope.fill" }
        if scheme == "tel" { return "phone.fill" }
        return "globe"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: iconName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(PocketTheme.brandText)
                    .frame(width: 36, height: 36)
                    .background(
                        PocketTheme.brand.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: PocketTheme.Radius.control, style: .continuous)
                    )
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(descriptor.shortTitle)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(descriptor.displayTitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(spacing: 10) {
                if descriptor.canOpenExternally {
                    primaryButton(title: L10n.t("打开链接"), systemImage: "safari") {
                        let target = descriptor.url
                        onDismiss()
                        UIApplication.shared.open(target)
                    }
                    secondaryButton(title: L10n.t("复制链接"), systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = descriptor.primaryCopyText
                        onCopied(L10n.t("已复制链接"))
                    }
                } else if descriptor.isFileURL {
                    primaryButton(title: L10n.t("复制文件路径"), systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = descriptor.primaryCopyText
                        onCopied(L10n.t("已复制路径"))
                    }
                    if let secondary = descriptor.secondaryCopyText {
                        secondaryButton(title: L10n.t("复制完整链接"), systemImage: "link") {
                            UIPasteboard.general.string = secondary
                            onCopied(L10n.t("已复制链接"))
                        }
                    }
                } else {
                    primaryButton(title: L10n.t("复制链接"), systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = descriptor.primaryCopyText
                        onCopied(L10n.t("已复制链接"))
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { measured in
            guard measured > 100 else { return }
            contentHeight = ceil(measured)
        }
        .presentationDetents([.height(contentHeight)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
    }

    @ViewBuilder
    private func primaryButton(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(PocketTheme.brand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func secondaryButton(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

extension View {
    func messageLinkActions(activeURL: Binding<URL?>,
                            onCopied: @escaping (String) -> Void) -> some View {
        modifier(MessageLinkActionModifier(activeURL: activeURL, onCopied: onCopied))
    }
}
