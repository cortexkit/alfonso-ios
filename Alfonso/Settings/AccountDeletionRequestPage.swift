import Observation
import UIKit

@MainActor
final class AccountDeletionRequestPage: SettingsMenuSurfacePage {
    private struct RenderState: Equatable {
        let step: AccountDeletionRequestFlow.Step
        let busy: Bool
        let failure: String?
        let provider: LoginMethod?
        let appearance: UIUserInterfaceStyle
    }

    private let flow: AccountDeletionRequestFlow
    private let availability: LoginAvailability
    private let makePrompt: ((LoginMethod) -> LoginProviderPrompt)?
    private var proof: Task<Void, Never>?
    private let returnToSettings: () -> Void
    private weak var onlyAdmin: UIViewController?

    init(flow: AccountDeletionRequestFlow, availability: LoginAvailability = .emailOnly,
         makePrompt: ((LoginMethod) -> LoginProviderPrompt)? = nil, close: @escaping () -> Void) {
        self.flow = flow
        self.availability = availability
        self.makePrompt = makePrompt
        returnToSettings = close
        super.init(title: String(localized: .Settings.setDelete), onBack: close)
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 24 }

    override func viewDidLoad() {
        super.viewDidLoad()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (page: Self, _) in page.refresh() }
        observe()
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { proof?.cancel() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyStep()
    }

    private func observe() {
        let again: @MainActor @Sendable () -> Void = { [weak self] in
            self?.observe()
            self?.refresh()
        }
        withObservationTracking {
            _ = renderToken()
        } onChange: {
            Task { @MainActor in again() }
        }
    }

    func submitFromHold() async {
        await flow.confirmHold()
        applyStep()
    }

    private func applyStep() {
        guard viewIfLoaded?.window != nil else { return }
        switch flow.step {
        case .hold: view.endEditing(true)
        case .finished: returnToSettings()
        case .onlyAdmin:
            guard onlyAdmin == nil, presentedViewController == nil else { return }
            let sheet = OnlyAdminDeletionPage { [weak self] in
                self?.dismiss(animated: true) { [weak self] in
                    self?.flow.acknowledgeOnlyAdmin()
                    self?.applyStep()
                }
            }
            onlyAdmin = sheet
            present(sheet, animated: true)
        case .overview, .code, .addressHasAccount, .chooseWay: break
        }
    }

    private func prove(with method: LoginMethod) {
        guard !flow.isWorking, let window = viewIfLoaded?.window else { return }
        guard method != .email else {
            Task { [flow] in await flow.begin() }
            return
        }
        guard let prompt = makePrompt?(method) ?? .live(method, from: self, in: window), prompt.method == method else { return }
        proof?.cancel()
        proof = Task { [weak self, flow] in
            await flow.prove(with: prompt)
            self?.applyStep()
        }
    }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken(RenderState(step: flow.step, busy: flow.isWorking, failure: flow.failureSentence, provider: flow.provider,
                                    appearance: traitCollection.userInterfaceStyle))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        var boxes: [MenuBox]
        switch flow.step {
        case .overview: boxes = overview(width: width, category: category)
        case .code:
            let menu = PairingPaperMenu(width: width, category: category)
            let entry = PairingTextEntry.box(.code, menu: menu, enabled: !flow.isWorking,
                value: { [flow] in flow.code }) { [weak self, flow] value in
                    Task {
                        await flow.editCode(value)
                        self?.applyStep()
                    }
                }
            boxes = [Self.heading(String(localized: .Settings.delCodeTitle), width: width, category: category),
                     Self.prose(String(localized: .Settings.deleteCodeSent(address: flow.email)), width: width, category: category).inset(top: 12),
                     menu.card([entry], retainRows: true).inset(top: 24)]
        case .addressHasAccount, .chooseWay:
            let menu = PairingPaperMenu(width: width, category: category)
            let known: (sentence: String, methods: [LoginMethod]) = if case let .addressHasAccount(refusal) = flow.step {
                (refusal.sentence, refusal.methods)
            } else {
                (String(localized: .Settings.deleteNoEmail),
                 LoginMethod.allCases.filter { $0 != .email })
            }
            boxes = [Self.heading(String(localized: .Settings.delCodeTitle), width: width, category: category),
                     Self.prose(known.sentence, width: width, category: category).inset(top: 12)]
            let ways = PhoneSignInMethodButton.boxes(known.methods.filter(availability.methods.contains), menu: menu,
                dark: traitCollection.userInterfaceStyle == .dark, enabled: !flow.isWorking,
                working: flow.provider) { [weak self] in self?.prove(with: $0) }
            boxes += ways.enumerated().map { index, button in button.inset(top: index == 0 ? 24 : PairingPaperMenu.gap) }
        case .hold, .onlyAdmin, .finished:
            let size = CGSize(width: width, height: PaperHoldButton.height(width: width, category: category))
            boxes = [Self.heading(String(localized: .Settings.delHoldTitle), width: width, category: category), .empty(24),
                     MenuBox(size: size) { [weak self, flow] in
                         let button = PaperHoldButton(String(localized: .Settings.delHold), symbol: "person.crop.circle.badge.xmark") { [weak self] in
                             Task { await self?.submitFromHold() }
                         }
                         button.isEnabled = !flow.isWorking && flow.step != .finished
                         return button
                     }]
        }
        if let failure = flow.failureSentence {
            boxes.append(Self.prose(failure, width: width, category: category, color: PaperPalette.brick).inset(top: 16))
        }
        return boxes
    }

    private func overview(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let title = Self.heading(String(localized: .Settings.delTitle), width: width, category: category)
        let email = SettingsRows.text(flow.email.replacingOccurrences(of: "@", with: "@\u{200B}"),
            font: PaperText.font(.title3, category: category), color: PaperPalette.inkSoft, width: width).combined(flow.email)
        let paragraphs = [
            String(localized: .Settings.delWhat),
            String(localized: .Settings.delNot),
            String(localized: .Settings.delStays),
            flow.email.isEmpty
                ? String(localized: .Settings.deleteWhenNoEmail)
                : String(localized: .Settings.delWhen),
        ]
        let inset: CGFloat = category.isAccessibilityCategory ? 16 : 20
        let inner = width - 2 * inset
        let card = MenuBox.column(paragraphs.map { Self.prose($0, width: inner, category: category) }, gap: 24, width: inner)
            .inset(x: inset, top: 22, bottom: 22, width: width).card(SettingsRows.cardStyle)
        let button = Self.button(String(localized: .Settings.deleteContinue), width: width, category: category, enabled: !flow.isWorking) { [flow] in
            Task { await flow.begin() }
        }
        return [title] + (flow.email.isEmpty ? [] : [email.inset(top: 10)]) + [card.inset(top: 24), button.inset(top: 20)]
    }

    private static func heading(_ title: String, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        .text(title, PaperText.font(.largeTitle, category: category, weight: .semibold, design: .rounded),
              PaperPalette.ink, width: width, header: true)
    }

    fileprivate static func prose(_ text: String, width: CGFloat, category: UIContentSizeCategory,
                                  color: UIColor = PaperPalette.ink) -> MenuBox {
        func label() -> UILabel {
            let label = PaperText.label(text, color: color)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 5
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.lineBreakStrategy = .standard
            label.attributedText = NSAttributedString(string: text, attributes: [
                .font: PaperText.font(.body, category: category), .foregroundColor: color, .paragraphStyle: paragraph,
            ])
            label.numberOfLines = 0
            return label
        }
        let height = label().sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return MenuBox(size: CGSize(width: width, height: ceil(height))) { label() }
    }

    fileprivate static func button(_ title: String, width: CGFloat, category: UIContentSizeCategory,
                                    enabled: Bool = true, action: @escaping () -> Void) -> MenuBox {
        let style = PaperButton.Style(kind: .primary)
        let height = max(44, PaperButton.size(for: title, width: width, category: category, style: style).height)
        return MenuBox(size: .init(width: width, height: height)) {
            let button = PaperButton(title, style: style, action: action)
            button.isEnabled = enabled
            return button
        }
    }
}

@MainActor
private final class OnlyAdminDeletionPage: SettingsMenuSurfacePage {
    private let acknowledge: () -> Void

    init(acknowledge: @escaping () -> Void) {
        self.acknowledge = acknowledge
        super.init(title: "")
        navigationItem.title = nil
        isModalInPresentation = true
        PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { 236 }])
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 44 }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        [AccountDeletionRequestPage.prose(
            String(localized: .Settings.delOnlyAdmin),
            width: width, category: category),
         AccountDeletionRequestPage.button(String(localized: .Settings.delOk), width: width, category: category, action: acknowledge).inset(top: 20)]
    }
}
