import SubcFed
import UIKit

struct RemotePairingMessage: Equatable {
    enum Action: Equatable { case back, tryAgain, checkAgain, none }

    let text: String
    let action: Action

    static let mismatch = Self(text: String(localized: .Pairing.codesDidNotMatch), action: .back)
    static let cancelled = Self(text: String(localized: .Pairing.pairingCancelled), action: .tryAgain)

    static func stoppedWaiting(_ target: String, canCheck: Bool) -> Self {
        stoppedWaiting(target, action: canCheck ? .checkAgain : .back)
    }

    static func stoppedWaiting(_ target: String, action: Action) -> Self {
        Self(text: String(localized: .Pairing.stoppedWaiting(computer: target)), action: action)
    }

    static func notGranted(_ target: String?) -> Self {
        Self(text: String(localized: .Pairing.confirmDeclined(computer: target)), action: .tryAgain)
    }

    static func answerLost(_ target: String?) -> Self {
        Self(text: String(localized: .Pairing.confirmNoReply(computer: target)), action: .checkAgain)
    }

    static let allowCommand = "ck callosum remote-pair allow \(String(localized: .Pairing.thatComputer)) --classes phone"

    private static func notAllowed(_ target: String?) -> String {
        guard let target else { return String(localized: .Pairing.confirmNotAllowedTheComputer(command: allowCommand)) }
        return String(localized: .Pairing.confirmNotAllowed(computer: target, again: target, command: allowCommand))
    }

    static func failure(_ error: FedRemotePairingError, target: String?) -> Self? {
        switch error {
        case .refused(code: FedPushServiceRefusal.accountDeletionPending.rawValue):
            Self(text: AccountDeletionPresentation.joinRefused, action: .none)
        case .refused(code: "fed_not_allowed"):
            Self(text: notAllowed(target), action: .none)
        case .refused(code: "fed_class_not_allowed"):
            Self(text: String(localized: .Pairing.computerNoPhones(computer: target)), action: .none)
        case .refused:
            Self(text: String(localized: .Pairing.confirmRefusedPhone(computer: target)), action: .none)
        case .cancelled:
            .cancelled
        case .unavailable:
            Self(text: String(localized: .Pairing.confirmNotStarted(computer: target)), action: .tryAgain)
        case .storageUnavailable:
            Self(text: String(localized: .Pairing.pairingNotSaved), action: .tryAgain)
        case .protocolViolation, .wrongClass, .wrongTargetKey, .invalidTarget, .matchRequired, .alreadyAnswered:
            Self(text: String(localized: .Pairing.pairingFailed(computer: target)), action: .tryAgain)
        case .statusUnavailable:
            nil
        case .noReceipt:
            Self(text: String(localized: .Pairing.nothingToCheck), action: .back)
        }
    }
}


final class RemotePairingScreen: MenuScrollPage {
    private struct State: Equatable {
        let step: RemotePairingModel.Step?
        let isWorking: Bool
        let isChecking: Bool
    }

    private let model: RemotePairingModel
    private let onGranted: () -> Void
    private var reportedGrant = false
    private var retired = false

    init(model: RemotePairingModel, onGranted: @escaping () -> Void) {
        self.model = model
        self.onGranted = onGranted
        super.init()
        close = { [weak self] in self?.back() }
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 16 }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar("")
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        model.leave()
        if navigationController == nil || isMovingFromParent { retire() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard isMovingFromParent else { return }
        if let coordinator = transitionCoordinator, coordinator.isInteractive {
            coordinator.notifyWhenInteractionChanges { [weak self] transition in
                if !transition.isCancelled { self?.retire() }
            }
        } else {
            retire()
        }
    }

    private func retire() {
        guard !retired else { return }
        retired = true
        model.pageHidden()
    }

    private func back() {
        retire()
        if let navigationController, navigationController.viewControllers.count > 1 {
            navigationController.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken(State(step: model.step, isWorking: model.isWorking, isChecking: model.isChecking))
    }

    override func refresh() {
        super.refresh()
        guard isViewLoaded else { return }
        let background = model.step == nil ? UIColor.systemBackground : PaperPalette.paper
        if view.backgroundColor != background { view.backgroundColor = background }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard let step = model.step else { return [] }
        if step == .granted {
            if !reportedGrant {
                reportedGrant = true
                Task { @MainActor [weak self] in self?.onGranted() }
            }
            return []
        }
        let card = PairingTrustCard(width: width, category: category)
        let boxes: [MenuBox]
        switch step {
        case let .connecting(target):
            boxes = [card.progress(String(localized: .Pairing.pairingConnectingTo(computer: target))), cancel(card)]
        case let .compare(code, target, confirmer):
            let digits = MenuBox.text(code, PaperText.font(.largeTitle, category: category, weight: .semibold, design: .monospaced),
                PaperPalette.ink, width: card.inner, alignment: .center).inset(top: 12, bottom: 12, width: card.inner, centered: true)
                .card(.init(radius: 12, fill: PaperPalette.bubble, border: .init(width: 0, color: .clear), shadow: nil))
                .combined(Self.spokenCode(code))
            boxes = [card.title(String(localized: .Pairing.compareTitle), style: .title2, rounded: false), card.text(String(localized: .Pairing.compareBetween(target: target, confirmer: confirmer)), color: PaperPalette.inkSoft),
                     digits, card.text(String(localized: .Pairing.compareText(confirmer: confirmer))),
                     card.button(String(localized: .Pairing.compareYes), .primary, fullWidth: true) { [weak model] in model?.confirm(true) },
                     card.button(String(localized: .Pairing.compareNo), .danger, fullWidth: true) { [weak model] in model?.confirm(false) }]
        case let .waiting(target, confirmer):
            boxes = [card.progress(String(localized: .Pairing.pairingWaiting(computer: target))), card.text(String(localized: .Pairing.confirmThereToo(confirmer: confirmer)), color: PaperPalette.inkSoft), cancel(card)]
        case let .message(message):
            var rows = [card.markdown(message.text, commands: [RemotePairingMessage.allowCommand, "--classes phone,app"],
                                      codeFont: PaperText.font(.body, category: category, design: .monospaced),
                                      lineSpacing: category.isAccessibilityCategory ? 0.125 : nil)]
            switch message.action {
            case .back:
                rows.append(card.button(String(localized: .Pairing.hireBack), enabled: !model.isWorking) { [weak self] in self?.back() })
            case .tryAgain:
                rows.append(card.button(String(localized: .Pairing.tryAgain), .primary, enabled: !model.isWorking) { [weak self] in
                    guard let self else { return }
                    if !model.retry() { back() }
                })
            case .checkAgain:
                let button = card.button(String(localized: .Pairing.deviceCheckAgain), .primary, enabled: !model.isChecking) { [weak model] in model?.checkAgain() }
                rows.append(model.isChecking ? .line([button, .spinner(category: category)], gap: 12) : button)
            case .none: break
            }
            boxes = rows
        case .saving:
            boxes = [.spinner(category: category)]
        case .granted:
            return []
        }
        return [card.card(boxes)]
    }

    private func cancel(_ card: PairingTrustCard) -> MenuBox {
        card.button(String(localized: .Pairing.cancel)) { [weak model] in model?.cancel() }
    }

    static func spokenCode(_ code: String) -> String {
        code.split(separator: " ").map { $0.map(String.init).joined(separator: " ") }.joined(separator: ", ")
    }
}

/// The typed-code and remote confirmation cards share their spacing and controls.
@MainActor
struct PairingTrustCard {
    let width: CGFloat
    let category: UIContentSizeCategory
    var inner: CGFloat { max(1, width - 32) }
    var bodyFont: UIFont { PaperText.font(.subheadline, category: category) }

    func text(_ text: String, color: UIColor = PaperPalette.ink, font: UIFont? = nil, lineSpacing: CGFloat? = nil) -> MenuBox {
        legacyTrustText(text, font: font ?? bodyFont, color: color, width: inner, lineSpacing: lineSpacing)
    }

    func title(_ text: String, style: UIFont.TextStyle = .title3, rounded: Bool = true) -> MenuBox {
        legacyTrustText(text, font: PaperText.font(style, category: category, weight: .semibold,
                                                  design: rounded ? .rounded : .default),
                        color: PaperPalette.ink, width: inner, header: true)
    }

    func card(_ rows: [MenuBox]) -> MenuBox {
        MenuBox.column(rows, gap: 12, width: inner).inset(x: 16, top: 16, bottom: 16, width: width)
            .card(.init(radius: 18, fill: PaperPalette.card,
                        border: .init(width: 0.75, color: PaperPalette.hairline), shadow: nil))
    }

    func button(_ title: String, _ kind: PaperButton.Kind = .quiet, fullWidth: Bool = false, enabled: Bool = true,
                action: @escaping () -> Void) -> MenuBox {
        let style = PaperButton.Style(kind: kind)
        var size = PaperButton.size(for: title, width: inner, category: category, style: style)
        if fullWidth { size.width = inner }
        return MenuBox(size: size) {
            let control = PaperButton(title, style: style, action: action)
            control.isEnabled = enabled
            return control
        }
    }

    func progress(_ title: String) -> MenuBox {
        let icon = MenuBox.spinner(PaperPalette.ink, category: category)
        let label = legacyTrustText(title, font: PaperText.font(.title3, category: category, weight: .semibold, design: .rounded),
                                    color: PaperPalette.ink, width: inner)
        let gap: CGFloat = category.isAccessibilityCategory ? 16 : 7.5
        return MenuBox.column([icon, label], gap: gap, centered: true).combined(title, traits: .updatesFrequently)
            .withProgressValue()
    }

    func markdown(_ text: String, commands: [String], codeFont: UIFont, lineSpacing: CGFloat? = nil) -> MenuBox {
        legacyTrustText(text, font: bodyFont, color: PaperPalette.ink, width: inner, commands: commands, codeFont: codeFont,
                        lineSpacing: lineSpacing)
    }
}

/// Measures wrapping text with extra leading between lines.
@MainActor
func legacyTrustText(_ text: String, font: UIFont, color: UIColor, width: CGFloat, header: Bool = false,
                     alignment: NSTextAlignment = .natural, commands: [String] = [], codeFont: UIFont? = nil,
                     selectable: Bool = false, lineSpacing: CGFloat? = nil) -> MenuBox {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = lineSpacing ?? (font.pointSize >= 27 ? 0 : 2)
    paragraph.alignment = alignment
    paragraph.lineBreakStrategy = .standard
    let attributed = NSMutableAttributedString(string: text, attributes: [
        .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
    ])
    for command in commands {
        let range = (text as NSString).range(of: command)
        if range.location != NSNotFound { attributed.addAttribute(.font, value: codeFont ?? font, range: range) }
    }
    let limit = max(1, width)
    let size = attributed.boundingRect(with: CGSize(width: limit, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size
    let scale = max(1, UITraitCollection.current.displayScale)
    let drawn = CGSize(width: min(limit, (size.width * scale).rounded(.up) / scale),
                       height: (size.height * scale).rounded(.up) / scale)
    return MenuBox(size: drawn) {
        if selectable {
            let view = PairingSelectableText()
            view.backgroundColor = .clear
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            view.isEditable = false
            view.isScrollEnabled = false
            view.accessibilityTraits = .staticText
            view.spokenText = text
            view.attributedText = attributed
            return view
        }
        let label = PaperText.label(text, color: color, header: header)
        label.font = font
        label.attributedText = attributed
        label.numberOfLines = 0
        label.lineBreakStrategy = .standard
        return label
    }
}

private final class PairingSelectableText: UITextView {
    var spokenText: String?

    override var accessibilityLabel: String? {
        get { spokenText }
        set { spokenText = newValue }
    }

    override var accessibilityValue: String? {
        get { nil }
        set { }
    }
}

private extension MenuBox {
    func withProgressValue() -> Self {
        Self(size: size) {
            let view = make()
            view.accessibilityValue = "1"
            return view
        }
    }
}

final class PairingCommandText: UIView {
    let command: String
    private let copyDestination: TextCopyDestination?
    private let button = UIButton(type: .system)
    private var feedback: Task<Void, Never>?

    init(command: String, copyDestination: TextCopyDestination? = nil, text: UIView? = nil) {
        self.command = command
        self.copyDestination = copyDestination
        super.init(frame: .zero)
        if let text { addSubview(text) }
        button.tintColor = PaperPalette.ink
        button.addAction(UIAction { [weak self] _ in self?.copyTapped() }, for: .touchUpInside)
        addSubview(button)
        showCopied(false)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.frame = CGRect(x: bounds.maxX - 44, y: bounds.midY - 22, width: 44, height: 44)
    }

    private func showCopied(_ copied: Bool) {
        button.setImage(UIImage(systemName: copied ? "checkmark" : "doc.on.doc",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)), for: .normal)
        button.accessibilityLabel = copied ? String(localized: .Pairing.commandCopied) : String(localized: .Pairing.copyCommand)
    }

    private func copyTapped() {
        copyCommand()
        Haptics.play(.light)
        showCopied(true)
        feedback?.cancel()
        feedback = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            self?.showCopied(false)
        }
    }

    func copyCommand() { (copyDestination ?? TextCopyDestination()).copy(command) }
}
