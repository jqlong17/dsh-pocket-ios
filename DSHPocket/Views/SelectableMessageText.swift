// SelectableMessageText
//
// 点一下消息就进入系统原生选择：拖拽跨行、跨段落、跨表格，松手即复制。
// 用 UITextView 而不是 SwiftUI Text：只有前者有真正的系统选择器（放大镜、把手、跨行）。
// 只在「被点中」的那条消息上使用，避免每条都上 UITextView 带来的内存与滚动成本。

import SwiftUI
import UIKit

struct SelectableMessageText: UIViewRepresentable {
    let markdown: String
    let isUser: Bool

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isScrollEnabled = false                 // 高度交给 SwiftUI
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.widthTracksTextView = true
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let color: UIColor = isUser ? .white : .label
        view.attributedText = SelectableMarkdown.attributed(
            markdown,
            style: .init(textColor: color, secondaryColor: isUser ? .white.withAlphaComponent(0.8) : .secondaryLabel)
        )
        view.tintColor = isUser ? .white : UIColor(red: 0.05, green: 0.36, blue: 0.28, alpha: 1)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }
}
