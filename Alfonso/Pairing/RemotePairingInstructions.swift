import SignedKit
import UIKit

/// Explains how to ready another computer before starting remote pairing.
final class RemotePairingInstructions: MenuScrollPage {
    private let target: RemotePairingTarget
    private let model: RemotePairingModel
    private weak var computerList: UIViewController?
    /// Without another computer that could confirm it, only a scan pairs this one.
    private let canConfirm: Bool
    private var phoneFingerprint: String?
    private var fingerprintTask: Task<Void, Never>?
    private let canRemove: () -> Bool
    private let removeComputer: OpenComputerRemoval?
    private let removalFooter = UIView()
    private var footerWidth: CGFloat = 0
    private var footerCategory: UIContentSizeCategory?
    private var drawsOffer = false

    init(target: RemotePairingTarget, model: RemotePairingModel, canConfirm: Bool = true, computerList: UIViewController? = nil,
         phoneFingerprint: String? = nil, canRemove: @escaping () -> Bool = { false }, removeComputer: OpenComputerRemoval? = nil) {
        self.target = target
        self.model = model
        self.canConfirm = canConfirm
        self.computerList = computerList
        self.phoneFingerprint = phoneFingerprint
        self.canRemove = canRemove
        self.removeComputer = removeComputer
        super.init()
        close = { [weak self] in self?.back() }
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 16 }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(String(localized: .Pairing.addComputer))
        view.addSubview(removalFooter)
        // The bar has listed the page's parts for VoiceOver, and the footer isn't one of them.
        view.accessibilityElements = (view.accessibilityElements ?? []) + [removalFooter]
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if phoneFingerprint == nil && fingerprintTask == nil {
            fingerprintTask = Task { [weak self] in
                let fingerprint = await QRPairingModel.phoneFingerprint()
                guard let self, !Task.isCancelled else { return }
                phoneFingerprint = fingerprint
                fingerprintTask = nil
                refresh()
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        fingerprintTask?.cancel()
        fingerprintTask = nil
    }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken([phoneFingerprint, offersRemoval ? "remove" : nil])
    }

    private var offersRemoval: Bool { removeComputer != nil && canRemove() }

    override func scrollFrame(in content: CGRect) -> CGRect {
        let category = traitCollection.preferredContentSizeCategory
        let width = max(1, content.width - 2 * sides)
        let offered = offersRemoval
        if width != footerWidth || category != footerCategory || offered != drawsOffer {
            (footerWidth, footerCategory, drawsOffer) = (width, category, offered)
            drawRemovalFooter(width: width, category: category)
        }
        guard let row = removalFooter.subviews.first else { return content }
        let y = view.safeAreaLayoutGuide.layoutFrame.maxY - row.bounds.height
        removalFooter.frame = CGRect(x: content.minX + sides, y: y, width: width, height: row.bounds.height)
        return CGRect(x: content.minX, y: content.minY, width: content.width, height: max(0, y - content.minY))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        if offersRemoval != drawsOffer { view.setNeedsLayout() }
        guard canConfirm else {
            let menu = PairingPaperMenu(width: width, category: category)
            return [menu.card([menu.row(menu.body(target.computer.listName)), menu.row(menu.command(PairingCommand.instructions))])]
        }
        let card = PairingTrustCard(width: width, category: category)
        let name = target.computer.name
        var children = [card.text(String(localized: .Pairing.confirmFirstHere(computer: name)))]
        if let phoneFingerprint, let command = Self.remoteCommand(computerKey: target.computer.key, phone: phoneFingerprint) {
            children.append(commandBox(command, card: card))
        }
        children.append(card.button(String(localized: .Pairing.continueToCode), fullWidth: true) { [weak self] in
            self?.openRemote()
        })
        let heading = legacyTrustText(String(localized: .Pairing.confirmTitle),
            font: PaperText.font(.title3, category: category, weight: .semibold, design: .rounded),
            color: PaperPalette.ink, width: width, header: true)
        return [.column([heading, card.card(children)], gap: 10, width: width)]
    }

    private func drawRemovalFooter(width: CGFloat, category: UIContentSizeCategory) {
        removalFooter.subviews.forEach { $0.removeFromSuperview() }
        guard drawsOffer, let text = RemoveComputerOffer.word(.unpaired), let link = RemoveComputerOffer.word(.unpairedLink) else { return }
        let font = PaperText.font(.footnote, category: category)
        let caption = MenuBox.text(text.text, font, PaperPalette.inkSoft, width: width, alignment: .center)
            .speaking(text.language).inset(width: width, centered: true)
        let strong = PaperText.font(.footnote, category: category, weight: .semibold)
        let label = MenuBox.text(link.text, strong, PaperPalette.ink, width: width, alignment: .center).speaking(link.language)
        let underlined = MenuBox(size: label.size) {
            let view = label.make()
            if let text = view as? UILabel {
                let words = NSMutableAttributedString(attributedString: text.attributedText ?? NSAttributedString(string: link.text))
                words.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: words.length))
                text.attributedText = words
            }
            return view
        }
        let action = underlined.inset(top: 6, bottom: 14, width: width, centered: true).action(link.text) { [weak self] in
            guard let self, offersRemoval else { return }
            removeComputer?(.init(id: target.computer.key, name: target.computer.name)) { [weak self] in self?.back() }
        }.speaking(link.language)
        let content = MenuBox.column([caption, action], gap: 0, width: width)
        let row = content.make()
        row.frame = CGRect(origin: .zero, size: content.size)
        removalFooter.addSubview(row)
    }

    private func commandBox(_ command: String, card: PairingTrustCard) -> MenuBox {
        let font = PaperText.font(.footnote, category: card.category, design: .monospaced)
        let text = legacyTrustText(command, font: font, color: PaperPalette.ink, width: card.inner - 60, selectable: true,
                                   lineSpacing: Self.captionLineSpacing(card.category))
        let height = max(44, text.size.height) + 8
        return MenuBox(size: CGSize(width: card.inner, height: height)) {
            let words = text.make()
            words.frame = CGRect(origin: CGPoint(x: 12, y: (height - text.size.height) / 2), size: text.size)
            return PairingCommandText(command: command, text: words)
        }.card(.init(radius: 12, fill: PaperPalette.bubble, border: .init(width: 0, color: .clear), shadow: nil))
    }

    private static func captionLineSpacing(_ category: UIContentSizeCategory) -> CGFloat {
        category.isAccessibilityCategory ? 2 / 3 : 2.5
    }

    private func back() {
        if let navigationController, navigationController.topViewController === self,
           navigationController.viewControllers.count > 1 {
            navigationController.popViewController(animated: true)
        } else if navigationController == nil {
            dismiss(animated: true)
        }
    }

    private func openRemote() {
        guard let navigationController, navigationController.canOpenPairingRoute(from: self),
              let list = computerList, navigationController.viewControllers.contains(where: { $0 === list }),
              model.start(target) != nil else { return }
        let remote = RemotePairingScreen(model: model, onGranted: { [weak navigationController, weak list] in
            guard let list, let navigationController,
                  navigationController.viewControllers.contains(where: { $0 === list }) else { return }
            navigationController.popToViewController(list, animated: true)
        })
        navigationController.pushViewController(remote, animated: true)
    }

    /// Names both devices by the fingerprints of their keys. The computer's name comes from the account's list, so somebody else
    /// can have chosen it, and shells don't agree on how to quote one: what is safe in bash can run something else in fish. The
    /// command itself says the names before it shows a code. Nil without a readable key.
    static func remoteCommand(computerKey: String, phone: String) -> String? {
        guard let key = HexEncoding.decode(computerKey), key.count == 32 else { return nil }
        return "ck callosum remote-pair add \(ComputerFingerprint.of(key)) \(phone)"
    }
}
