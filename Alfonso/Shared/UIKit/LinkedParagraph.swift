import UIKit

/// A paragraph that ends in a sentence with a link that leaves the app, such as
/// "Anthropic’s terms apply." with the terms as the link.
final class LinkedParagraph: UITextView, UITextViewDelegate {
    struct Link: Equatable {
        let name: String
        /// The sentence that ends the paragraph. The words of `name` in it become the link.
        let sentence: String
        let url: URL
    }

    private var openURL: (@MainActor (URL) -> Void)?

    static func box(_ text: String, link: Link, color: UIColor = PaperPalette.inkSoft, font: UIFont, width: CGFloat,
                    openURL: @escaping @MainActor (URL) -> Void) -> MenuBox {
        let height = make(text, link, color, font, openURL).sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return MenuBox(size: CGSize(width: width, height: ceil(height))) { make(text, link, color, font, openURL) }
    }

    private static func make(_ text: String, _ link: Link, _ color: UIColor, _ font: UIFont,
                             _ openURL: @escaping @MainActor (URL) -> Void) -> LinkedParagraph {
        let view = LinkedParagraph(usingTextLayoutManager: true)
        view.openURL = openURL
        view.delegate = view
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.isEditable = false
        view.textDragInteraction?.isEnabled = false
        view.linkTextAttributes = [.foregroundColor: color, .underlineStyle: NSUnderlineStyle.single.rawValue]
        let words = NSMutableAttributedString(string: "\(text) \(link.sentence)",
                                              attributes: [.font: font, .foregroundColor: PaperPalette.inkSoft])
        let sentence = NSRange(location: words.length - link.sentence.utf16.count, length: link.sentence.utf16.count)
        let name = (words.string as NSString).range(of: link.name, options: .backwards, range: sentence)
        // A translation may bend the words inside its sentence. The whole sentence is the link then.
        words.addAttribute(.link, value: link.url, range: name.location == NSNotFound ? sentence : name)
        view.attributedText = words
        view.accessibilityCustomActions = [UIAccessibilityCustomAction(name: link.name) { _ in
            openURL(link.url)
            return true
        }]
        return view
    }

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case .link(let url) = textItem.content else { return defaultAction }
        return UIAction { [openURL] _ in openURL?(url) }
    }
}
