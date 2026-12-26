import UIKit

enum HomeAgentPane: Equatable {
    case details, board, chat
}

struct HomeShellSelection: Equatable {
    var agentID: String?
    var section: HomeSection
    var pane: HomeAgentPane
    var showsGrid = false
}

/// The active surface receives the same fleet and navigation from the live coordinator.
@MainActor
protocol HomeShell: HomeDrawerHost {
    var focusedAgentID: String? { get }
    var section: HomeSection { get }
    var selection: HomeShellSelection { get }
    var boardPageShowing: Bool { get }
    var makeSectionPage: ((HomeSection) -> UIViewController?)? { get set }
    var onMenu: (() -> Void)? { get set }
    var onFilter: (() -> Void)? { get set }
    var onBell: (() -> Void)? { get set }
    var onVisibilityChanged: ((Bool) -> Void)? { get set }
    var onSectionChanged: ((HomeSection) -> Void)? { get set }
    var onChatMounted: ((String) -> Void)? { get set }
    var onPresenceChatChanged: ((String?) -> Void)? { get set }
    /// Invoked with the agent whose chat was showing when the reader goes to
    /// its board, another agent, another section or a drawer. A page pushed
    /// over the home screen doesn't leave the chat.
    var onChatLeft: ((String) -> Void)? { get set }

    func setFleet(_ items: [DockItem], focusedID: String?, mainAgentID: String?)
    func setAttention(count: Int, showsBell: Bool)
    /// Whether the filter leaves out any Fonsos by its choices.
    func setFilterIsOn(_ isOn: Bool)
    func setCovered(_ covered: Bool)
    func setSectionAddAction(_ action: (() -> Void)?)
    func show(_ next: HomeSection)
    func openBoard(_ agentID: String)
    func openDetails(_ agentID: String)
    func openChat(_ agentID: String) -> AlfonChatViewController?
    func rebuildChat(for agentID: String)
    func fleetPolled()
    func restoreSelection(_ selection: HomeShellSelection)
    func releasePages()
}

extension HomeShell {
    func openDetails(_ agentID: String) {
        openBoard(agentID)
        guard focusedAgentID == agentID else { return }
        restoreSelection(HomeShellSelection(agentID: agentID, section: .alfonsos, pane: .details))
    }
}

extension UIView {
    /// Returns a margin only where a system window control enlarged it.
    /// Full-screen layouts keep their original spacing.
    func homeWindowCornerMargins() -> UIEdgeInsets {
        guard traitCollection.userInterfaceIdiom == .pad else { return .zero }
        let ordinary = edgeInsets(for: .margins())
        let horizontal = edgeInsets(for: .margins(cornerAdaptation: .horizontal))
        let vertical = edgeInsets(for: .margins(cornerAdaptation: .vertical))
        return UIEdgeInsets(top: vertical.top > ordinary.top ? vertical.top : 0,
                            left: horizontal.left > ordinary.left ? horizontal.left : 0,
                            bottom: 0,
                            right: horizontal.right > ordinary.right ? horizontal.right : 0)
    }
}

/// Chooses a surface by available width. Only the active surface may parent the
/// coordinator's pages, and both surfaces receive the same coordinator.
final class HomeShellContainerViewController: UIViewController {
    private let makePhone: () -> HomeViewController
    private let makePad: () -> PadShellViewController
    private let configure: (any HomeShell, HomeShellSelection?) -> Void
    private(set) var shell: (any HomeShell)?
    private var compactGridBaseline: HomeShellSelection?
    private enum Appearance { case offscreen, appearing, onscreen, disappearing }
    private var appearance: Appearance = .offscreen
    #if DEBUG
    var isOnscreenForTesting: Bool { appearance == .onscreen }
    #endif

    init(makePhone: @escaping () -> HomeViewController,
         makePad: @escaping () -> PadShellViewController,
         configure: @escaping (any HomeShell, HomeShellSelection?) -> Void) {
        self.makePhone = makePhone
        self.makePad = makePad
        self.configure = configure
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _) in
            self.updateShell()
        }
        updateShell()
    }

    override var shouldAutomaticallyForwardAppearanceMethods: Bool { false }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateShell()
        appearance = .appearing
        shell?.beginAppearanceTransition(true, animated: animated)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        shell?.endAppearanceTransition()
        appearance = .onscreen
        updateShell()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        appearance = .disappearing
        shell?.beginAppearanceTransition(false, animated: animated)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        shell?.endAppearanceTransition()
        appearance = .offscreen
        updateShell()
    }

    func updateShell() {
        guard appearance != .appearing, appearance != .disappearing,
              traitCollection.horizontalSizeClass != .unspecified else { return }
        let usePad = traitCollection.horizontalSizeClass == .regular
        let outgoing = shell
        guard outgoing == nil || usePad != (outgoing is PadShellViewController) else { return }

        ChatDetailGear.dismiss(from: self)
        var selection = outgoing?.selection
        let returningFromGrid = selection?.showsGrid == true
        if usePad, let current = selection {
            selection?.showsGrid = current == compactGridBaseline
            compactGridBaseline = nil
        }
        let visible = appearance == .onscreen
        if let outgoing {
            // The container stayed visible; this swap must not restart the home poll.
            outgoing.onVisibilityChanged = nil
            outgoing.onPresenceChatChanged?(nil)
            outgoing.onPresenceChatChanged = nil
            outgoing.onChatLeft = nil
            if visible { outgoing.beginAppearanceTransition(false, animated: false) }
            outgoing.willMove(toParent: nil)
            outgoing.releasePages()
            outgoing.view.removeFromSuperview()
            if visible { outgoing.endAppearanceTransition() }
            outgoing.removeFromParent()
        }

        let next: any HomeShell = usePad ? makePad() : makePhone()
        shell = next
        addChild(next)
        next.view.frame = view.bounds
        next.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(next.view)
        configure(next, selection)
        if !usePad, returningFromGrid { compactGridBaseline = next.selection }
        if visible { next.beginAppearanceTransition(true, animated: false) }
        next.didMove(toParent: self)
        if visible { next.endAppearanceTransition() }
    }
}
