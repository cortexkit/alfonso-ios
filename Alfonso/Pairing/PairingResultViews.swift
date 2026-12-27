import UIKit

final class PairingPairedController: UIViewController {
    private let titleText = String(localized: .Pairing.pairingDoneTitle)
    private let message: String
    private let scroll = UIScrollView()
    private var content: UIView?
    private var width: CGFloat = 0
    private var category: UIContentSizeCategory = .unspecified
    private(set) var viewsConfigured = 0

    init(model: PairingFlowModel) {
        message = String(localized: .Pairing.pairingDoneText(computer: model.pairedComputerName))
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        scroll.contentInsetAdjustmentBehavior = .never
        view.addSubview(scroll)
        view.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: UIView, _) in view.setNeedsLayout() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.setFrameKeepingBounce(view.bounds)
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let width = max(1, safe.width - 40)
        let category = traitCollection.preferredContentSizeCategory
        if self.width != width || self.category != category {
            self.width = width
            self.category = category
            viewsConfigured += 1
            let menu = PairingPaperMenu(width: width, category: category)
            let font = menu.scaled(MenuFurnitureLayout.rounded(22, .semibold), .title2)
            let box = MenuBox.column([
                .icon("checkmark.seal.fill", size: 40, color: PaperPalette.moss),
                .text(titleText, font, PaperPalette.ink, width: width, alignment: .center),
                .text(message, menu.bodyFont, PaperPalette.inkSoft, width: width, alignment: .center),
            ], gap: PairingPaperMenu.gap, centered: true, width: width)
            content?.removeFromSuperview()
            let next = box.make()
            next.frame.size = box.size
            content = next
            scroll.addSubview(next)
        }
        guard let content else { return }
        content.frame.origin = CGPoint(x: safe.midX - width / 2, y: max(safe.minY, safe.midY - content.bounds.height / 2))
        scroll.contentSize = CGSize(width: view.bounds.width, height: max(view.bounds.height, content.frame.maxY + view.safeAreaInsets.bottom))
    }
}

final class PairingRevokedController: PairingPaperPage {
    private let model: PairingFlowModel

    init(model: PairingFlowModel) {
        self.model = model
        super.init(title: String(localized: .Pairing.deviceRemovedTitle))
    }

    required init?(coder: NSCoder) { nil }
    override func renderToken() -> MenuRenderToken { MenuRenderToken(true) }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = PairingPaperMenu(width: width, category: category)
        let status = menu.status(PairingFlowModel.revokedMessage, symbol: "person.crop.circle.badge.xmark",
                                 color: PaperPalette.brick, textColor: PaperPalette.ink, symbolSize: 20)
        return menu.advance([menu.card([status])], String(localized: .Pairing.readdPhone)) { [weak model] in model?.restartFromRevoked() }
    }
}
