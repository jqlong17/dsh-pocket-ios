import UIKit

extension SelectableMessageText.Coordinator {
    func textViewDidChangeSelection(_ textView: UITextView) {
        let range = textView.selectedRange
        let text = range.length > 0
            ? (textView.text as NSString).substring(with: range)
            : ""
        onSelectionChange?(text)
    }

    /// iOS 16+：选中文本后的系统编辑菜单里加一项「引用」，只引用当前选区。
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                  suggestedActions: [UIMenuElement]) -> UIMenu? {
        let selected = (textView.text as NSString).substring(with: range)
        guard !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return UIMenu(children: suggestedActions)
        }
        let quote = UIAction(title: L10n.t("引用"),
                             image: UIImage(systemName: "quote.bubble")) { [weak self] _ in
            self?.onQuoteSelection?(selected)
        }
        return UIMenu(children: suggestedActions + [quote])
    }
}
