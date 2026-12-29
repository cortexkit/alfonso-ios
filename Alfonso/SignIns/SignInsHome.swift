import UIKit

/// Everything the person's computers keep for signing in, as on the desktop: the sign-ins and keys CortexKit
/// uses itself, and the secrets Fonsos use. Each half stays the page it is; this one holds their shared bar.
@MainActor
final class SignInsHome: UIViewController {
    enum Tab: CaseIterable, Hashable {
        case signIns, secrets

        var title: String {
            switch self {
            case .signIns: SignInsWords.title
            case .secrets: String(localized: .SignIns.signInsTabSecrets)
            }
        }
    }

    let signIns: UnifiedSignInsPage
    private(set) var selected: Tab
    private(set) var secrets: SecretsScreen?
    private let makeSecrets: ((@escaping ((() -> Void)?) -> Void) -> SecretsScreen)?
    private let close: () -> Void
    private var addSecret: (() -> Void)?
    private var shown: UIViewController?
    private var laidOut = CGSize.zero
    private lazy var bar = PaperPageTopBar(title: SignInsWords.title, trailing: .init(title: String(localized: .SignIns.secretAdd), symbol: "plus") {
        [weak self] in self?.addSecret?()
    }, onBack: { [weak self] in self?.close() })
    private lazy var tabs = PaperTabs(Tab.allCases.map(\.title)) { [weak self] in self?.select(Tab.allCases[$0]) }

    /// `makeSecrets` gets a closure that takes the page's add action, or nil while nothing can be added.
    init(signIns: UnifiedSignInsPage, tab: Tab = .signIns,
         makeSecrets: ((@escaping ((() -> Void)?) -> Void) -> SecretsScreen)?, close: @escaping () -> Void) {
        self.signIns = signIns
        selected = makeSecrets == nil ? .signIns : tab
        self.makeSecrets = makeSecrets
        self.close = close
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        view.addSubview(bar)
        if makeSecrets != nil { view.addSubview(tabs) }
        showPage()
        view.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: UIView, _) in view.setNeedsLayout() }
    }

    func setSceneState(_ state: UIScene.ActivationState) { signIns.setSceneState(state) }

    func select(_ tab: Tab) {
        guard tab != selected, tab == .signIns || makeSecrets != nil else { return }
        selected = tab
        guard isViewLoaded else { return }
        showPage()
        view.setNeedsLayout()
    }

    private func page(for tab: Tab) -> UIViewController {
        switch tab {
        case .signIns: return signIns
        case .secrets:
            guard let makeSecrets else { return signIns }
            if let secrets { return secrets }
            let page = makeSecrets { [weak self] action in
                self?.addSecret = action
                self?.updateAdd()
            }
            secrets = page
            return page
        }
    }

    private func showPage() {
        let page = page(for: selected)
        if let shown {
            shown.view.endEditing(true)
            shown.willMove(toParent: nil)
            shown.view.removeFromSuperview()
            shown.removeFromParent()
        }
        shown = page
        addChild(page)
        view.insertSubview(page.view, at: 0)
        page.didMove(toParent: self)
        view.accessibilityElements = (makeSecrets == nil ? [bar] : [bar, tabs]) + [page.view as Any]
        updateAdd()
    }

    private func updateAdd() { bar.trailingIsHidden = selected != .secrets || addSecret == nil }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.bounds.inset(by: view.safeAreaInsets)
        let category = traitCollection.preferredContentSizeCategory
        let barHeight = PaperPageTopBar.height(category: category)
        bar.frame = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: barHeight)
        bar.paperExtensionAbove = safe.minY
        let width = min(safe.width - 32, 560)
        let tabHeight = makeSecrets == nil ? 0 : tabs.configure(selected: Tab.allCases.firstIndex(of: selected) ?? 0,
                                       font: PaperText.font(.subheadline, category: category, weight: .semibold), width: width)
        if makeSecrets != nil {
            tabs.frame = CGRect(x: safe.midX - width / 2, y: bar.frame.maxY, width: width, height: tabHeight)
        }
        // The page scrolls below the tabs and fills the rest of the screen, as it does on its own.
        shown?.additionalSafeAreaInsets.top = barHeight + tabHeight + 4
        shown?.view.frame = view.bounds
    }
}
