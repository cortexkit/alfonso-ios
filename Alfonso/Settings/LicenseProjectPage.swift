import UIKit

@MainActor
final class LicenseProjectPage: SettingsMenuSurfacePage {
    private let notice: LicenseNotice
    private let viewport: LicenseTextViewport?

    init(notice: LicenseNotice, onBack: @escaping () -> Void) {
        self.notice = notice
        // Short, plain cards can use the same selectable text and measurement as an ask attachment.
        // Linked or longer text needs a native scrolling text view, not a document-height row.
        let short = notice.body.utf8.count <= 4_000 && notice.body.utf8.lazy.filter { $0 == 10 }.prefix(80).count < 80
        viewport = short && notice.links.isEmpty ? nil : LicenseTextViewport(notice: notice)
        super.init(title: notice.name, onBack: onBack)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let viewport else { return }
        scroll.isHidden = true
        view.insertSubview(viewport, aboveSubview: scroll)
        view.accessibilityElements = view.accessibilityElements?.map { element in
            (element as? UIView) === scroll ? viewport : element
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let viewport else { return }
        viewport.frame = scroll.frame
        viewport.bottomInset = view.safeAreaInsets.bottom
    }

    override func renderToken() -> MenuRenderToken { MenuRenderToken(0) }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard viewport == nil else { return [] }
        let body = AskAttachmentTextView(text: notice.body, font: LicenseProjectLayout.font(category), color: PaperPalette.ink)
        let horizontal = SettingsRows.inset
        let height = body.sizeThatFits(CGSize(width: max(1, width - 2 * horizontal), height: .greatestFiniteMagnitude)).height
        let text = MenuBox(size: CGSize(width: max(1, width - 2 * horizontal), height: height)) { body }
        return [LicenseProjectLayout.metadata(notice, width: width, category: category), .empty(16),
                text.inset(x: horizontal, top: 14, bottom: 14, width: width).card(SettingsRows.cardStyle)]
    }
}

@MainActor
private enum LicenseProjectLayout {
    static func font(_ category: UIContentSizeCategory) -> UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        return UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .monospacedSystemFont(ofSize: 12, weight: .regular), compatibleWith: traits)
    }

    static func metadata(_ notice: LicenseNotice, width: CGFloat, category: UIContentSizeCategory,
                         links: ChatLinks = .shared) -> MenuBox {
        let inset: CGFloat = 4
        let inner = max(1, width - 2 * inset)
        let font = SettingsRows.valueFont(category)
        let version = notice.version.isEmpty ? "" : String(localized: .Settings.catVersionLabel(version: notice.version))
        let terms = [version, notice.licenseLine].filter { !$0.isEmpty }.joined(separator: " · ")
        let summary = MenuBox.text(terms, font, PaperPalette.inkSoft, width: inner)
        let addresses = notice.sources.map { url in
            let address = url.absoluteString
            let display = address.range(of: "://").map { String(address[$0.upperBound...]) } ?? address
            let label = MenuBox.text(display, font, PaperPalette.inkSoft, width: inner)
            guard links.canOpenWeb else { return label }
            let link = label.inset(width: inner).action(display) { links.openWeb(url) }
            return MenuBox(size: link.size) {
                let view = link.make()
                view.accessibilityTraits = .link
                return view
            }
        }
        return MenuBox.column([summary] + addresses, gap: 1, width: inner).inset(x: inset, width: width)
    }
}

/// A scrolling TextKit 2 view lets selection span the entire notice without
/// measuring or drawing text outside the viewport. The heading scrolls in the
/// same view, leaving room to read even when the addresses wrap at large sizes.
@MainActor
private final class LicenseTextViewport: UIView, UITextViewDelegate {
    private let notice: LicenseNotice
    private let links = ChatLinks.shared
    private let reader = UITextView(usingTextLayoutManager: true)
    private let card = PaperSurface(style: SettingsRows.cardStyle)
    private var metadata: UIView?
    private var metadataWidth: CGFloat = 0
    private var category: UIContentSizeCategory = .unspecified
    private var cardTop: CGFloat = 0
    var bottomInset: CGFloat = 0 {
        didSet {
            if oldValue != bottomInset { reader.contentInset.bottom = bottomInset }
        }
    }

    init(notice: LicenseNotice) {
        self.notice = notice
        super.init(frame: .zero)
        clipsToBounds = true
        card.isUserInteractionEnabled = false
        card.accessibilityElementsHidden = true
        addSubview(card)
        reader.backgroundColor = .clear
        reader.isEditable = false
        reader.isSelectable = true
        reader.delegate = self
        reader.contentInsetAdjustmentBehavior = .never
        reader.textContainer.lineFragmentPadding = 0
        reader.linkTextAttributes = [.foregroundColor: PaperPalette.inkSoft, .underlineStyle: NSUnderlineStyle.single.rawValue]
        addSubview(reader)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: LicenseTextViewport, _) in
            view.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        if reader.frame != bounds { reader.frame = bounds }
        let inset = SettingsRows.inset
        let width = bounds.width - 2 * inset
        let newCategory = traitCollection.preferredContentSizeCategory
        if width != metadataWidth || category != newCategory {
            let box = LicenseProjectLayout.metadata(notice, width: width, category: newCategory, links: links)
            metadata?.removeFromSuperview()
            let header = box.make()
            header.frame = CGRect(x: inset, y: 16, width: width, height: box.size.height)
            metadata = header
            reader.addSubview(header)
            accessibilityElements = [header, reader]
            cardTop = header.frame.maxY + 16
            reader.textContainerInset = UIEdgeInsets(top: cardTop + 14, left: inset * 2, bottom: 30, right: inset * 2)
            metadataWidth = width
        }
        if category != newCategory {
            category = newCategory
            let text = NSMutableAttributedString(string: notice.body, attributes: [
                .font: LicenseProjectLayout.font(category), .foregroundColor: PaperPalette.ink,
            ])
            if links.canOpenWeb {
                for link in notice.links { text.addAttribute(.link, value: link.url, range: link.range) }
            }
            reader.attributedText = text
        }
        reader.layoutIfNeeded()
        placeCard()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { placeCard() }

    private func placeCard() {
        // Follow the text view's estimated extent without asking TextKit to lay out the document.
        // Extend beyond the clip by the card radius so a corner is only visible at a true edge.
        let radius = card.style.radius
        let top = max(-radius, cardTop - reader.contentOffset.y)
        let bottom = min(bounds.height + radius, reader.contentSize.height - 16 - reader.contentOffset.y)
        let inset = SettingsRows.inset
        card.frame = CGRect(x: inset, y: top, width: max(0, bounds.width - 2 * inset), height: max(0, bottom - top))
    }

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case let .link(url) = textItem.content else { return nil }
        return UIAction { [links] _ in links.openWeb(url) }
    }
}
