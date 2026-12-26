import UIKit

/// Explains how to ready another computer before starting remote pairing.
final class RemotePairingInstructions: MenuScrollPage {
    private let target: RemotePairingTarget
    private let model: RemotePairingModel
    private weak var computerList: UIViewController?
    private var phoneFingerprint: String?
    private var fingerprintTask: Task<Void, Never>?

    init(target: RemotePairingTarget, model: RemotePairingModel, computerList: UIViewController? = nil,
         phoneFingerprint: String? = nil) {
        self.target = target
        self.model = model
        self.computerList = computerList
        self.phoneFingerprint = phoneFingerprint
        super.init()
        close = { [weak self] in self?.back() }
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 16 }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar("Add a computer")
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
        MenuRenderToken(phoneFingerprint)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let card = PairingTrustCard(width: width, category: category)
        let name = target.computer.name
        var children = [card.text("First, on a computer you're at, open Computers and choose Add a phone or app on \(name)'s card, or run the command below. When it says Ready, tap Continue and compare the codes.")]
        if let phoneFingerprint, let command = Self.remoteCommand(computerKey: target.computer.key, phone: phoneFingerprint) {
            children.append(commandBox(command, card: card))
        }
        children.append(card.button("Continue", fullWidth: true) { [weak self] in
            self?.openRemote()
        })
        let heading = legacyTrustText("Confirm on another computer",
            font: PaperText.font(.title3, category: category, weight: .semibold, design: .rounded),
            color: PaperPalette.ink, width: width, header: true)
        return [.column([heading, card.card(children)], gap: 10, width: width)]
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
        return "ck callosum remote-pair add \(FedManagementClient.localDiscoveryFingerprint(key)) \(phone)"
    }
}
