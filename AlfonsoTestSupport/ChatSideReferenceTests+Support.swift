import Testing
import UIKit
@testable import Alfonso

/// Hosts a measured native card in the same test windows as the pushed pages.
@MainActor
final class ChatSideCardTestHost: UIViewController {
    let card: UIView
    let inset: CGFloat
    let heading: PaperSectionHeader?

    init(_ card: UIView, inset: CGFloat = 0, title: String? = nil) {
        self.card = card
        self.inset = inset
        heading = title.map { PaperSectionHeader($0) }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        if let heading { view.addSubview(heading) }
        view.addSubview(card)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = max(1, view.bounds.width - 2 * inset)
        var top = view.safeAreaInsets.top + inset
        if let heading {
            let size = PaperSectionHeader.size(for: heading.text ?? "CONTEXT", width: width,
                                               category: view.traitCollection.preferredContentSizeCategory)
            heading.frame = CGRect(x: inset + 2, y: top, width: size.width, height: size.height)
            top += size.height + 8
        }
        let size = card.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        card.frame = CGRect(x: inset, y: top, width: size.width, height: size.height)
        card.layoutIfNeeded()
    }
}
