import os
import UIKit

/// Supplies the three per-agent pages: details, board and chat, in that order
/// from left to right. Production hands back the real controllers; fixtures
/// hand back stand-ins, which keeps this shell drivable on a simulator with no
/// daemon behind it.
@MainActor
protocol HomePageProviding: AnyObject {
    func boardController(for agentID: String) -> UIViewController
    func chatController(for agentID: String) -> UIViewController
    /// The page left of the board.
    func detailsController(for agentID: String) -> UIViewController
    func prepareBoards(near agentIDs: [String], rowWidth: CGFloat, category: UIContentSizeCategory)
    func boardDidDetach()
    func detailsDidDetach()
    func agentPageRobotInput(for agentID: String) -> AgentPageRobotInput?
}

extension HomePageProviding {
    func agentPageRobotInput(for agentID: String) -> AgentPageRobotInput? { nil }
}

extension HomeViewController: HomeShell {
    var selection: HomeShellSelection {
        HomeShellSelection(agentID: focusedAgentID, section: section,
                           pane: detailsProgress >= 0.5 ? .details : chatProgress >= 0.5 ? .chat : .board)
    }

    func restoreSelection(_ selection: HomeShellSelection) {
        if let agentID = selection.agentID, agentID == focusedAgentID {
            view.setNeedsLayout()
            view.layoutIfNeeded()
            switch selection.pane {
            case .board: break
            case .chat: _ = openChat(agentID)
            case .details:
                mountDetails(for: agentID)
                pager.setContentOffset(CGPoint(x: -pager.bounds.width, y: 0), animated: false)
            }
        }
        show(selection.section)
    }

    func releasePages() {
        releaseAgentPages()
        let page = sectionPage
        sectionPage = nil
        if let page { detachPage(page) }
    }

    private func releaseAgentPages() {
        sidePageMountTask?.cancel()
        sidePageMountTask = nil
        boardPreparationTask?.cancel()
        boardPreparationTask = nil
        boardResets.values.forEach { $0.cancel() }
        boardResets.removeAll()
        let pages = [boardPage, chatPage, detailsPage].compactMap { $0 }
        (boardPage as? HomeBoardPage)?.isInView = false
        (chatPage as? HomeChatPage)?.isInView = false
        (chatPage as? AlfonChatViewController)?.onSearchAvailabilityChanged = nil
        (detailsPage as? HomeDetailsPage)?.isInView = false
        boardPage = nil
        chatPage = nil
        chatDetail.follow(nil)
        checkingTitle.stopFollowing()
        refreshChatFreshness()
        detailsPage = nil
        mountedBoardAgentID = nil
        mountedChatAgentID = nil
        mountedDetailsAgentID = nil
        pages.forEach(detachPage)
        pageProvider?.boardDidDetach()
        pageProvider?.detailsDidDetach()
    }

    private func detachPage(_ page: UIViewController) {
        page.willMove(toParent: nil)
        page.view.removeFromSuperview()
        page.removeFromParent()
    }
}

extension HomePageProviding {
    /// Stand-ins with no details page of their own show an empty one.
    func detailsController(for agentID: String) -> UIViewController { UIViewController() }
    func prepareBoards(near agentIDs: [String], rowWidth: CGFloat, category: UIContentSizeCategory) {}
    func boardDidDetach() {}
    func detailsDidDetach() {}
}

/// A chat page the home screen tells whether the reader can see it.
///
/// The chat's message bar is part of the page, so it comes and goes with the
/// page by itself. The keyboard doesn't: it is drawn above every screen. When
/// the page goes out of view, behind the board, a drawer or another section,
/// the page lets the keyboard go.
@MainActor
protocol HomeChatPage: AnyObject {
    var isInView: Bool { get set }
    /// Whether a newly built chat measures its first rows a few at a time.
    /// Set when the chat is built off screen, beside the board.
    var paintsFirstPageGradually: Bool { get set }
    /// Whether the chat has drawn what it holds since it was built.
    var hasFirstPaint: Bool { get }
    /// Calls `action` once the chat has drawn what it holds.
    func whenFirstPainted(_ action: @escaping () -> Void)
}

extension HomeChatPage {
    /// A page that draws as it is built has drawn what it holds.
    var hasFirstPaint: Bool { true }
    func whenFirstPainted(_ action: @escaping () -> Void) { action() }
}

extension AlfonChatViewController: HomeChatPage {}

/// A board or details list exists before its first layout gives it a size.
/// The dock and title row can attach their effects without measuring it.
@MainActor
private protocol DockPage: AnyObject {
    var collectionView: UICollectionView { get }
}

extension AgentBoardPageController: DockPage {}
extension AgentDetailsPageController: DockPage {}

/// The shell knows when a board in the pager is actually visible.
@MainActor
protocol HomeBoardPage: AnyObject {
    var isInView: Bool { get set }
}

/// A details page the home screen tells whether the reader can see it, so
/// the page reads only while it shows.
@MainActor
protocol HomeDetailsPage: AnyObject {
    var isInView: Bool { get set }
}

/// What the home screen shows: the agents, each with its board and chat and
/// the dock to move between them, or one of the pages the menu opens in
/// their place.
enum HomeSection: Equatable {
    /// The Fonsos listed in the menu.
    case alfonsos
    case rooms
    /// The paired computers, each with whether it answers.
    case computers
    /// The flows (small automations) that basal, the module that runs them,
    /// runs on each paired computer.
    case flows
    /// The providers' quota readings, as `ck quota` shows them.
    case quotas

    /// The title the screen's title row shows. Nil for the agents, whose row
    /// shows the focused agent's name.
    var title: String? {
        switch self {
        case .alfonsos: nil
        case .rooms: String(localized: .Home.menuRooms)
        case .computers: String(localized: .Home.menuComputers)
        case .flows: String(localized: .Home.menuFlows)
        case .quotas: String(localized: .Home.menuQuotas)
        }
    }
}

/// The Alfonso-centric home: one agent owns the screen, its Board and Chat
/// sit side by side in a horizontal pager, and the fleet dock along the
/// bottom is the navigation.
/// The home screen's pager: an agent's details, board and chat side by side.
/// It moves only when the reader swipes it or the home screen sets its
/// offset.
///
/// A text view that doesn't scroll itself, like the chat's message field
/// while its text fits, keeps its caret in view by asking the scroll view
/// around it to show the caret (`scrollRectToVisible`), and for a field on a
/// home page that scroll view is this pager. The pager reaches the details
/// page through a left inset one page wide, and `UIScrollView` worked out
/// that scroll without the inset: focusing the message field moved the pager
/// back toward the board by the caret's distance from the chat page's left
/// edge. A page holding a focused field is already the page on screen, so the
/// pager takes no such scroll.
final class HomePager: UIScrollView {
    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {}
}

final class HomeViewController: UIViewController, AlfonsoDockViewDelegate, UIScrollViewDelegate {

    var onEmptyAction: ((HomeEmptyState.Action) -> Void)?
    /// Why there is no Fonso to show. It isn't drawn while there is one.
    var emptyState: HomeEmptyState? {
        didSet {
            if oldValue != emptyState, isViewLoaded { updateAgentVisibility() }
        }
    }
    private let emptySurface = UIView()
    private var emptyView: HomeEmptyView?

    private(set) lazy var keyboardShortcuts = HomeKeyboardCommandTarget(
        agentIDs: { [weak self] in self?.fleet.map(\.agentID) ?? [] },
        focusedAgentID: { [weak self] in self?.focusedAgentID },
        openAgent: { [weak self] in self?.openBoard($0) },
        openBell: { [weak self] in self?.onBell?() })
    override var keyCommands: [UIKeyCommand]? { keyboardShortcuts.commands }

    /// The Board and Chat pages, side by side. Not private, so tests can
    /// scroll it toward the chat page.
    let pager = HomePager()
    /// The creature strip. Not private, so tests can move its focus to
    /// another agent.
    let dock = AlfonsoDockView()
    /// Holds everything this screen draws, so the menu can slide the whole
    /// screen aside as one card and uncover the menu beneath it
    /// (`HomeDrawerPresenter`).
    private let card = UIView()
    /// Holds the title row: the agent's name and the glass buttons beside it. The page in view softens whatever scrolls beneath
    /// this view with iOS's soft scroll edge effect (`aimTitleRowEdge`),
    /// which keeps the row readable over the page.
    private let titleRow = HomeTitleRow()
    private let titleRowEdge = UIScrollEdgeElementContainerInteraction()
    /// The page whose scroll view the title row's edge was last aimed at.
    private weak var titleRowEdgePage: UIViewController?
    /// The dock softens the bottom of the board or details page it floats
    /// over in the same way, so the page fades under it rather than reading
    /// through it (`aimTitleRowEdge`).
    private let dockEdge = UIScrollEdgeElementContainerInteraction()
    private let titleLabel = UILabel()
    /// The focused agent's name opens the same details as a full pull.
    let agentTitleButton: UIButton = {
        var configuration = UIButton.Configuration.glass()
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = .label
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
        configuration.titleLineBreakMode = .byTruncatingMiddle
        let button = UIButton(configuration: configuration)
        button.isHidden = true
        return button
    }()
    private let checkingTitle = ConversationFreshnessTitleView(frame: .zero)
    private let menuButton = HomeViewController.titleRowButton(symbol: "line.3.horizontal")
    /// Drawn in ink at the title row's symbol size, like every other title-row
    /// icon, rather than in the system tint.
    let callButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(
            systemName: "phone", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        configuration.baseForegroundColor = .label
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = String(localized: .Home.callStart)
        button.isHidden = true
        return button
    }()
    /// Whether this Fonso can be called now, as its chat knows it. The button
    /// stands beside the name on all of the Fonso's pages: details, board and
    /// chat.
    var callOffered: ((String) -> Bool)?
    var onCall: ((String) -> Void)?

    #if DEBUG
    // A recording can show the call furniture even for a turn served as prose.
    var showsFixtureCall = false
    #endif

    private func refreshCallOffer() {
        let wasHidden = callButton.isHidden
        updateCallButton()
        guard wasHidden != callButton.isHidden else { return }
        layoutTitleRow(animated: wasHidden && !agentTitleButton.isHidden && view.window != nil)
    }

    private var callSlotWidth: CGFloat { callButton.isHidden ? 0 : 44 }

    private func updateCallButton() {
        let offered = section == .alfonsos && !fonsoList.isOpen && focusedAgentID.map { agentID in
            #if DEBUG
            if showsFixtureCall { return mountedChatAgentID == agentID }
            #endif
            return callOffered?(agentID) == true
        } == true
        callButton.isHidden = !offered
        callButton.isAccessibilityElement = !callButton.isHidden
        agentTitleButton.configuration?.contentInsets.trailing = 16 + callSlotWidth
    }
    let searchButton = HomeViewController.capsuleButton(symbol: "magnifyingglass")
    /// One piece of glass behind the trailing buttons. The agents' filter
    /// stays at the right edge; Secrets puts its add action left of the bell.
    private let trailingGroup: UIVisualEffectView = {
        let glass = UIGlassEffect()
        glass.isInteractive = true
        let group = UIVisualEffectView(effect: glass)
        group.cornerConfiguration = .capsule()
        return group
    }()
    /// Opens the attention list: computers that need a look, approval cards
    /// and asks. Not private, so tests can press it.
    let bellButton = HomeViewController.capsuleButton(symbol: "bell")
    /// The number on the bell: approval cards and computer problems.
    private let bellBadge = UILabel()
    /// Whether the bell shows; see `setAttention`.
    private(set) var showsBell = false
    let sectionAddButton = HomeViewController.capsuleButton(symbol: "plus")
    private var sectionAddAction: (() -> Void)?
    private let filterButton = HomeViewController.capsuleButton(symbol: FilterDot.symbol(.none))
    private let filterDot = FilterDot()
    private var filterMark = FilterMark.none
    /// On the chat page the trailing button chooses what the conversation
    /// shows instead. The dock filter has nothing to act on there, because
    /// the chat page doesn't show the dock.
    private let detailButton = HomeViewController.capsuleButton(symbol: ChatDetailGear.symbol)
    private lazy var chatDetail = ChatDetailGear(button: detailButton, host: self)
    /// Whether a drawer covers this screen; see `setCovered(_:)`.
    private var isCovered = false
    /// What the screen shows; see `show(_:)`.
    private(set) var section: HomeSection = .alfonsos
    /// The page the menu opened in place of the agents, while one is open.
    private var sectionPage: UIViewController?
    /// Builds the page for a section other than the agents. Set by whoever
    /// owns this screen, because those pages read data this screen doesn't
    /// hold. Nil leaves such a section empty under its title.
    var makeSectionPage: ((HomeSection) -> UIViewController?)?

    private weak var pageProvider: HomePageProviding?
    private var fleet: [DockItem] = []
    private var mainAgentID: String?
    /// Turns the dock into the list of all agents when it's pulled up. Not private, so tests can open and close it.
    private(set) lazy var fonsoList: FonsoListPresenter = {
        let presenter = FonsoListPresenter(card: card, pages: pager, titleRow: titleRow, dock: dock)
        presenter.onPick = { [weak self] in self?.pickFromList($0) }
        presenter.onChange = { [weak self] in self?.listChanged() }
        return presenter
    }()
    private var boardPage: UIViewController?
    private var chatPage: UIViewController?
    private var detailsPage: UIViewController?

    /// Invoked by the burger and funnel buttons; the drawer containers are
    /// owned one level up so the drawers can overlay the whole home surface.
    var onMenu: (() -> Void)?
    var onFilter: (() -> Void)?
    /// Invoked when the reader taps the bell in the title row. The screen
    /// that mounts this one owns the attention list (`AttentionModel`) and
    /// presents it.
    var onBell: (() -> Void)?
    var onChatDetails: ((String) -> Void)?
    /// Fleet reads start when this home appears and stop when it disappears,
    /// even if its controller stays alive in a navigation stack.
    var onVisibilityChanged: ((Bool) -> Void)?
    /// Invoked after the screen switches to another section.
    var onSectionChanged: ((HomeSection) -> Void)?
    var onChatMounted: ((String) -> Void)?
    /// A finger has come to the dock, or the dock rests again.
    var onDockTouched: ((Bool) -> Void)?
    var onPresenceChatChanged: ((String?) -> Void)?
    var onChatLeft: ((String) -> Void)?
    private var shownChat: String?
    private var presenceVisible = false
    private var presenceChat: String?

    /// A partially swiped chat is not the page on screen. Home-level covers
    /// clear focus through their visibility events; sheets opened by the chat
    /// are still part of that agent's chat.
    var presenceAgentID: String? {
        guard presenceVisible, section == .alfonsos, !isCovered,
              chatProgress >= 0.999, let focusedID = dock.focusedAgentID,
              mountedChatAgentID == focusedID else { return nil }
        return focusedID
    }

    func updatePresenceChat() {
        // Any part of the chat still showing counts, so a swipe toward the
        // board that springs back doesn't leave it.
        let shown = chatPageInView ? dock.focusedAgentID : nil
        if shown != shownChat {
            let left = shownChat
            shownChat = shown
            if let left { onChatLeft?(left) }
        }
        let next = presenceAgentID
        guard next != presenceChat else { return }
        presenceChat = next
        onPresenceChatChanged?(next)
    }

    private static let dockHeight: CGFloat = 76
    /// The title row's height below the top of the safe area.
    private static let titleRowHeight: CGFloat = 44
    /// The round buttons' size, and their inset from the screen's edges.
    private static let buttonSize: CGFloat = 44
    private static let buttonInset: CGFloat = 16
    /// The bell's badge keeps this far inside the bell's button at its top
    /// and trailing sides, where it covers only the bell's shoulder.
    private static let badgeInset: CGFloat = 4
    /// The agent whose pages are currently mounted, so poll refreshes that
    /// change nothing do not remount children.
    private var mountedBoardAgentID: String?
    private var mountedChatAgentID: String?
    private var mountedDetailsAgentID: String?
    /// The travelling copy of the focused creature: hidden while the board
    /// page rests, it lifts out of the dock as the chat page slides in and
    /// lands where the composer's identity control sits. A container carries
    /// the shadow because the face view must clip to its circle, and a
    /// clipping layer cannot cast one.
    private let heroContainer = UIView()
    private let heroFace = UIImageView()
    /// How far the chat page has slid in: 0 on the board, 1 on the chat.
    private var chatProgress: CGFloat = 0
    /// How far the details page has slid in: 0 on the board, 1 on the details.
    private var detailsProgress: CGFloat = 0
    /// The travelling copy of the agent's own creature between its board and
    /// its details page; see `updateCreatureMorph(progress:)`.
    private let creatureHero = UIImageView()
    private var creatureMorphImage: UIImage?
    private var robotHomeVisible = false
    private var robotSceneForeground = true
    private var robotRefreshPending = false
    private let greetings: AgentPageGreetings
    private lazy var pageRobot = {
        let host = AgentPageRobotHost(greetings: greetings)
        host.onFrameChange = { [weak self] in self?.updateCreatureHeroImage() }
        return host
    }()
    #if DEBUG
    var robotFixtureOptIn: Bool?
    var robotFixtureReduceMotion: Bool? { didSet { refreshAgentRobot() } }
    var robotFixtureHasFrame: Bool { pageRobot.hasFrame }
    var robotFixtureIsTravelling: Bool {
        !creatureHero.isHidden && pageRobot.hasFrame && creatureHero.subviews.contains { $0 is AvatarStageView }
    }
    func robotFixtureFocus(_ agentID: String) {
        guard let index = fleet.firstIndex(where: { $0.agentID == agentID }) else { return }
        dock.focus(index: index, animated: false, notify: true)
    }
    func robotFixturePoke() { pageRobot.poke() }
    func robotFixtureFrames(_ report: @escaping @MainActor @Sendable (Int, Int?) -> Void) { pageRobot.readFrames(report) }
    #endif
    /// Whether the creature travels during the current swipe between the board
    /// and the details page. Set when the swipe leaves a resting page, from
    /// whether both pages' creatures were ready and in view then; nil while
    /// the pager rests.
    private var creatureMorphRuns: Bool?
    /// The pages' own creatures, hidden while the travelling copy is drawn.
    private var concealedCreatures: [CreatureAnchor] = []
    /// Returns to the top waiting to run, by agent, for boards off screen;
    /// see `boardResetDelay`.
    private var boardResets: [String: Task<Void, Never>] = [:]

    /// How long an agent's board stays off screen before it goes back to
    /// its top: the reader moved to another agent, to the chat, or to
    /// another section. Coming back after that finds the top of the board,
    /// which says what the agent is doing; a quick look elsewhere keeps the
    /// reader's place.
    static let boardResetDelay: Duration = .seconds(3)

    init(pageProvider: HomePageProviding, greetings: AgentPageGreetings = .shared) {
        self.pageProvider = pageProvider
        self.greetings = greetings
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        robotHomeVisible = true
        refreshAgentRobot()
        presenceVisible = true
        updatePresenceChat()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        robotHomeVisible = false
        refreshAgentRobot()
        // Full-screen chat tools still belong to the chat. RootView reports
        // home-level covers separately through its navigation and sheet flags.
        guard presentedViewController == nil else { return }
        presenceVisible = false
        updatePresenceChat()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        onVisibilityChanged?(true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        onVisibilityChanged?(false)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        card.backgroundColor = .systemBackground
        view.addSubview(card)

        pager.isPagingEnabled = true
        // Full bleed depends on the pager not re-insetting its content by the
        // safe area: pages draw edge-to-edge and receive the unsafe regions
        // as safe-area insets instead.
        pager.contentInsetAdjustmentBehavior = .never
        pager.showsHorizontalScrollIndicator = false
        pager.delegate = self
        card.addSubview(pager)

        emptySurface.backgroundColor = AgentPagePalette.UIColors.paper
        emptySurface.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(emptySurface)
        NSLayoutConstraint.activate([
            emptySurface.topAnchor.constraint(equalTo: card.topAnchor),
            emptySurface.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            emptySurface.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            emptySurface.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ])
        updateAgentVisibility()

        // Above the pager. A section's page goes just above the pager
        // (`show`), so it lies under the title row too.
        titleRowEdge.edge = .top
        titleRow.addInteraction(titleRowEdge)
        card.addSubview(titleRow)
        dockEdge.edge = .bottom
        dock.addInteraction(dockEdge)

        // Above the pager and below the title row: the same layer as the
        // creatures the board and details pages draw, so the travelling copy
        // passes under the title row as they do.
        creatureHero.contentMode = .scaleAspectFit
        creatureHero.isHidden = true
        creatureHero.isUserInteractionEnabled = false
        creatureHero.isAccessibilityElement = false
        card.insertSubview(creatureHero, belowSubview: titleRow)
        for name in [AgentPageRobotSettings.didChange, UIAccessibility.reduceMotionStatusDidChangeNotification,
                     UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification,
                     CreatureAnchor.movedInWindow] {
            NotificationCenter.default.addObserver(self, selector: #selector(robotEnvironmentChanged(_:)),
                                                   name: name, object: nil)
        }

        // The rounded font the agent page uses for its own labels, so the
        // agent's name reads as part of the page rather than system chrome.
        let headline = UIFont.preferredFont(forTextStyle: .headline)
        titleLabel.font = Self.roundedTitleFont(headline)
        titleLabel.textAlignment = .center
        titleRow.addSubview(titleLabel)
        let titleFont = Self.roundedTitleFont(.preferredFont(forTextStyle: .headline,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)))
        agentTitleButton.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var attributes = $0
            attributes.font = titleFont
            return attributes
        }
        agentTitleButton.addAction(UIAction { [weak self] _ in
            guard let self, self.section == .alfonsos, let agentID = self.focusedAgentID else { return }
            Haptics.play(.light)
            self.onChatDetails?(agentID)
        }, for: .touchUpInside)
        titleRow.addSubview(agentTitleButton)
        installCheckingTitle(nameFont: titleFont)
        // Siblings stay separate VoiceOver controls while sharing one glass capsule.
        titleRow.addSubview(callButton)
        callButton.addAction(UIAction { [weak self] _ in
            guard let self, !self.callButton.isHidden, let agentID = self.focusedAgentID else { return }
            self.onCall?(agentID)
        }, for: .touchUpInside)

        menuButton.accessibilityLabel = String(localized: .Home.menu)
        menuButton.addAction(UIAction { [weak self] _ in self?.onMenu?() }, for: .touchUpInside)
        titleRow.addSubview(menuButton)
        searchButton.isHidden = true
        searchButton.accessibilityLabel = String(localized: .Home.chatSearchButton)
        searchButton.accessibilityIdentifier = "chat-history-search"
        searchButton.addAction(UIAction { [weak self] _ in
            (self?.chatPage as? AlfonChatViewController)?.openHistorySearch()
        }, for: .touchUpInside)
        searchButton.place(in: trailingGroup.contentView, slot: 1)

        titleRow.addSubview(trailingGroup)
        bellButton.accessibilityLabel = String(localized: .Home.bellTitle)
        bellButton.addAction(UIAction { [weak self] _ in self?.onBell?() }, for: .touchUpInside)
        bellButton.isHidden = true
        bellButton.place(in: trailingGroup.contentView, slot: 2)

        sectionAddButton.accessibilityLabel = String(localized: .Home.newRoom)
        sectionAddButton.isHidden = true
        sectionAddButton.addAction(UIAction { [weak self] _ in self?.sectionAddAction?() }, for: .touchUpInside)
        sectionAddButton.place(in: trailingGroup.contentView, slot: 0)

        // Drawn over the glass rather than in it, at the bell's top trailing
        // corner, inside the bell's own button.
        bellBadge.font = .systemFont(ofSize: 10, weight: .bold)
        bellBadge.textColor = AgentPagePalette.UIColors.onAmber
        bellBadge.textAlignment = .center
        bellBadge.backgroundColor = AgentPagePalette.UIColors.amber
        bellBadge.layer.cornerRadius = 8
        bellBadge.clipsToBounds = true
        bellBadge.isHidden = true
        bellBadge.isAccessibilityElement = false
        titleRow.addSubview(bellBadge)

        filterButton.accessibilityLabel = String(localized: .Home.homeFilter)
        filterButton.addAction(UIAction { [weak self] _ in self?.onFilter?() }, for: .touchUpInside)
        filterButton.place(in: trailingGroup.contentView, slot: 3)
        titleRow.addSubview(filterDot)

        chatDetail.follow(nil)
        detailButton.isHidden = true
        detailButton.place(in: trailingGroup.contentView, slot: 4)

        dock.delegate = self
        card.addSubview(dock)

        // Wild creature rasters are transparent art with their own baked
        // ground shadow, so the hero neither clips nor casts; it is purely
        // the creature in flight.
        heroFace.contentMode = .scaleAspectFit
        heroContainer.isHidden = true
        heroContainer.isUserInteractionEnabled = false
        heroContainer.addSubview(heroFace)
        card.addSubview(heroContainer)
    }

    // MARK: fleet

    /// Rearranges the dock. Callers invoke this at quiet moments only — screen
    /// arrival, app foreground, an explicit refresh — never on live attention
    /// changes, so the strip cannot reshuffle under a thumb.
    func setFleet(_ items: [DockItem], focusedID: String?, mainAgentID: String?) {
        defer { refreshAgentRobot() }
        defer { updatePresenceChat() }
        let wasEmpty = fleet.isEmpty
        fleet = items
        if wasEmpty != items.isEmpty, emptyState != nil, isViewLoaded { updateAgentVisibility() }
        self.mainAgentID = mainAgentID
        dock.setItems(items, focusedID: focusedID)
        if fonsoList.isOpen {
            if items.isEmpty { fonsoList.close(animated: false) } else { fonsoList.list?.update(items) }
        }
        // Pages remount only when focus actually moved: tearing down the board
        // and chat children on every poll cycle resets their scroll state and
        // flashes the pane.
        let target = dock.focusedAgentID
        mountBoard(for: target)
        // Building hidden side pages here delays the board's first frame.
        // Keep the mounted pane current if the reader can already see it;
        // otherwise the chat and details pages wait for the same rest as a dock change.
        if chatPageShowing { mountChat(for: target) }
        if detailsPageShowing { mountDetails(for: target) }
        scheduleSidePageMount(for: target)
        scheduleBoardPreparation(around: target)
        updateTitle()
    }

    var focusedAgentID: String? { dock.focusedAgentID }

    /// The title the top bar shows: the focused agent's name while the agents
    /// show, otherwise the shown section's title.
    var titleText: String? { titleLabel.text }

    // MARK: dock delegate

    func dock(_ dock: AlfonsoDockView, didFocus agentID: String) {
        defer { refreshAgentRobot() }
        updatePresenceChat()
        // The glance half: title and BOARD flip immediately, for each avatar
        // the lens passes under a scrubbing finger or during a flick, so the
        // page reads name after name and status after status, board by board.
        // The strip precomputes rows for nearby boards once it is at rest.
        if section == .alfonsos {
            updateTitle()
        }
        // On the details page the dock flips details pages instead, so a
        // reader can compare agents there; the board follows once the strip
        // rests.
        if detailsPageShowing {
            mountDetails(for: agentID)
        } else {
            mountBoard(for: agentID)
        }
    }

    func dockDidSettle(_ dock: AlfonsoDockView) {
        onDockTouched?(false)
        mountBoard(for: dock.focusedAgentID)
        // The heavy half: the chat is built only once the strip has rested a
        // moment. Building it takes enough main-thread time to make a flick
        // that starts right then stick, and a reader scrubbing the dock passes
        // over most agents without opening their chat.
        scheduleSidePageMount(for: dock.focusedAgentID)
        scheduleBoardPreparation(around: dock.focusedAgentID)
    }

    func dockWillBeginDragging(_ dock: AlfonsoDockView) {
        onDockTouched?(true)
        sidePageMountTask?.cancel()
        sidePageMountTask = nil
        boardPreparationTask?.cancel()
        boardPreparationTask = nil
    }

    /// Jumps home to the main agent, the first in the dock's order, and rests
    /// on its board, through `openBoard`, the same path a tap on an agent's
    /// heading in the attention list takes.
    func dockDidRequestMainAlfonso(_ dock: AlfonsoDockView) {
        guard let mainAgentID else { return }
        openBoard(mainAgentID)
    }

    // MARK: the list of all agents

    func dockDidPullOpen(_ dock: AlfonsoDockView) {
        guard section == .alfonsos, !fleet.isEmpty else { return }
        fonsoList.open(fleet, topInset: view.safeAreaInsets.top + Self.titleRowHeight + 10,
                       bottomInset: Self.dockHeight + view.safeAreaInsets.bottom)
    }

    /// Goes to the board of the agent in the tapped row. The strip rests on it first, so its creature lands under the lens.
    private func pickFromList(_ agentID: String) {
        Haptics.play(.selection)
        if let index = fleet.firstIndex(where: { $0.agentID == agentID }) {
            dock.focus(index: index, animated: false, notify: false)
            pager.setContentOffset(.zero, animated: false)
            mountBoard(for: agentID)
            scheduleSidePageMount(for: agentID)
            scheduleBoardPreparation(around: agentID)
            view.layoutIfNeeded()
        }
        fonsoList.close()
    }

    private func listChanged() {
        aimTitleRowEdge()
        refreshAgentRobot()
        UIView.transition(with: titleRow, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            self.updateTitle()
        }
    }

    // MARK: pages

    /// How long the strip must rest on an agent before the pages beside its
    /// board, its chat and its details page, are built.
    static let sidePageRestDelay: Duration = .milliseconds(600)
    /// Waits out the rest delay. Tests replace it to decide when the wait ends.
    var restSleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    private var sidePageMountTask: Task<Void, Never>?

    /// Builds the focused agent's chat and details page once the strip has
    /// rested for `sidePageRestDelay`. A new drag on the strip cancels the
    /// wait, and a swipe on the pager ends it at once.
    private func scheduleSidePageMount(for agentID: String?) {
        sidePageMountTask?.cancel()
        sidePageMountTask = nil
        guard let agentID,
              agentID != mountedChatAgentID || chatPage == nil
                || agentID != mountedDetailsAgentID || detailsPage == nil else { return }
        let sleep = restSleep
        sidePageMountTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await sleep(Self.sidePageRestDelay)
            guard !Task.isCancelled, let self, self.dock.focusedAgentID == agentID else { return }
            self.sidePageMountTask = nil
            self.mountChat(for: agentID)
            self.mountDetails(for: agentID)
        }
    }

    /// The wait before an off-screen board goes back to its top; replaced in
    /// tests.
    var boardResetSleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    /// Whether any part of the mounted board is on screen.
    private var boardOnScreen: Bool {
        section == .alfonsos && boardPage != nil
            && (pager.bounds.width == 0 || abs(pager.contentOffset.x) < pager.bounds.width)
    }

    /// Starts the mounted board's wait to go back to its top as it leaves the
    /// screen, and drops the wait if it comes back first.
    private func updateBoardReset() {
        guard let agentID = mountedBoardAgentID, let board = boardPage else { return }
        (board as? HomeBoardPage)?.isInView = boardOnScreen && !isCovered
        if boardOnScreen {
            boardResets.removeValue(forKey: agentID)?.cancel()
        } else {
            scheduleBoardReset(for: agentID, board: board)
        }
    }

    /// Puts `board` back at its top once it has been off screen for
    /// `boardResetDelay`, while it is still off screen, so the reader never
    /// sees it move. A wait already running is kept: the board has been off
    /// screen since it started.
    private func scheduleBoardReset(for agentID: String, board: UIViewController) {
        guard boardResets[agentID] == nil else { return }
        let sleep = boardResetSleep
        boardResets[agentID] = Task { [weak self, weak board] in
            await sleep(Self.boardResetDelay)
            guard !Task.isCancelled, let self else { return }
            self.boardResets[agentID] = nil
            guard let board, !(agentID == self.mountedBoardAgentID && self.boardOnScreen) else { return }
            Self.scrollToTop(board)
        }
    }

    /// Scrolls a page to the top of its content.
    static func scrollToTop(_ page: UIViewController) {
        guard let scrollView = pageScrollView(in: page.view) else { return }
        scrollView.setContentOffset(
            CGPoint(x: scrollView.contentOffset.x, y: -scrollView.adjustedContentInset.top), animated: false)
    }

    /// Whether any part of the chat page is on screen.
    private var chatPageShowing: Bool {
        pager.bounds.width > 0 && pager.contentOffset.x > 0
    }

    /// Whether any part of the details page is on screen. It lies left of
    /// the board, at negative offsets (see `viewDidLayoutSubviews`).
    private var detailsPageShowing: Bool {
        pager.bounds.width > 0 && pager.contentOffset.x < 0
    }

    /// Whether an agent's board fills the screen: the agents section, with
    /// the pager resting on the board. The filter opens by a swipe from the
    /// right edge only then: on the chat page that corner offers the
    /// conversation choices, and on the details page a swipe from the right
    /// edge goes back to the board.
    var boardPageShowing: Bool {
        section == .alfonsos && boardPage != nil && !chatPageShowing && !detailsPageShowing
    }

    private func mountBoard(for agentID: String?) {
        guard let agentID else {
            releaseAgentPages()
            pager.setContentOffset(.zero, animated: false)
            updateTitle()
            updatePresenceChat()
            return
        }
        guard let provider = pageProvider,
              agentID != mountedBoardAgentID || boardPage == nil else { return }
        let outgoingAgentID = mountedBoardAgentID
        mountedBoardAgentID = agentID
        // Another section keeps its own title; the agent's is shown again
        // with the agents.
        if section == .alfonsos {
            updateTitle()
        }
        let outgoing = boardPage
        let next = provider.boardController(for: agentID)
        (outgoing as? HomeBoardPage)?.isInView = false
        // The property settles BEFORE any UIKit call: adding a child can
        // synchronously re-enter viewDidLayoutSubviews, which reads this
        // property, and an in-flight inout access there is an exclusivity
        // abort, not a visual glitch.
        boardPage = next
        swapChild(from: outgoing, to: next)
        provider.boardDidDetach()
        if let outgoingAgentID, let outgoing, outgoing !== next {
            scheduleBoardReset(for: outgoingAgentID, board: outgoing)
        }
        updateBoardReset()
    }

    /// Replaces an agent's mounted chat with the one the provider builds now,
    /// after the provider dropped the old one: the agent moved to another
    /// computer, and the old chat reads from the one it left. Does nothing
    /// when another agent's chat is mounted; that agent's chat is built anew
    /// when the reader reaches it.
    func rebuildChat(for agentID: String) {
        guard agentID == mountedChatAgentID else { return }
        mountChat(for: agentID, replacing: true)
    }

    private func mountChat(for agentID: String?, replacing: Bool = false) {
        defer { updatePresenceChat() }
        guard let agentID, let provider = pageProvider,
              replacing || agentID != mountedChatAgentID || chatPage == nil else { return }
        #if DEBUG
        let profile = AgentBoardFixture.mountSignposter
        let start = profile.map { _ in DispatchTime.now().uptimeNanoseconds }
        let interval = profile?.beginInterval("Chat companion attachment")
        defer {
            if let interval, let start {
                profile?.endInterval("Chat companion attachment", interval)
                AgentBoardFixture.recordMount("chat", since: start)
            }
        }
        #endif
        mountedChatAgentID = agentID
        let outgoing = chatPage
        let next = provider.chatController(for: agentID)
        chatPage = next
        chatDetail.follow(next as? AlfonChatViewController)
        checkingTitle.follow((next as? AlfonChatViewController)?.freshness) { [weak self] in
            self?.refreshChatFreshness()
        }
        if let chat = next as? AlfonChatViewController {
            chat.onCallOfferChange = { [weak self] in self?.refreshCallOffer() }
            chat.onSearchAvailabilityChanged = { [weak self] in
                guard let self else { return }
                self.updateTrailingButton(progress: self.chatProgress)
                self.view.setNeedsLayout()
            }
        }
        updateTrailingButton(progress: chatProgress)
        (next as? HomeChatPage)?.isInView = chatPageInView
        // A chat built while its page is off screen, beside the board,
        // measures its rows gradually, so the build never holds a frame the
        // dock or the pager is moving in. A chat page already showing paints
        // at once.
        (next as? HomeChatPage)?.paintsFirstPageGradually = !chatPageShowing
        if chatPageShowing, let outgoing, outgoing !== next, outgoing.parent === self, next.parent !== self,
           let page = next as? HomeChatPage, !page.hasFirstPaint {
            showChat(next, over: outgoing, page: page)
        } else {
            finishRetiringChat()
            swapChild(from: outgoing, to: next)
        }
        onChatMounted?(agentID)
    }

    // MARK: replacing a showing chat

    /// The chat page being replaced while the chat page shows. It stays on
    /// screen, above the chat replacing it, until that one has drawn what it
    /// holds: added to the screen at once, a chat shows no rows for two or
    /// three frames while it reads its saved copy and works out its rows.
    private var retiringChat: UIViewController?
    private var retiringChatTask: Task<Void, Never>?
    /// The longest a replaced chat stays on screen waiting for the new one.
    static let chatReplacementLimit: Duration = .milliseconds(500)
    /// Waits out `chatReplacementLimit`. Tests replace it to decide when the
    /// wait ends.
    var chatReplacementSleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    private func showChat(_ next: UIViewController, over outgoing: UIViewController, page: HomeChatPage) {
        finishRetiringChat()
        retiringChat = outgoing
        // Seen but no longer the reader's chat: taps and VoiceOver go to
        // nothing until it leaves.
        outgoing.view.isUserInteractionEnabled = false
        outgoing.view.accessibilityElementsHidden = true
        (outgoing as? HomeChatPage)?.isInView = false
        addChild(next)
        pager.insertSubview(next.view, belowSubview: outgoing.view)
        next.didMove(toParent: self)
        view.setNeedsLayout()
        page.whenFirstPainted { [weak self, weak outgoing] in
            guard let self, let outgoing, self.retiringChat === outgoing else { return }
            self.finishRetiringChat()
        }
        let sleep = chatReplacementSleep
        retiringChatTask = Task { [weak self, weak outgoing] in
            await sleep(Self.chatReplacementLimit)
            guard !Task.isCancelled, let self, let outgoing, self.retiringChat === outgoing else { return }
            self.finishRetiringChat()
        }
    }

    /// Takes the replaced chat off the screen, if one waits.
    private func finishRetiringChat() {
        retiringChatTask?.cancel()
        retiringChatTask = nil
        guard let outgoing = retiringChat else { return }
        retiringChat = nil
        outgoing.view.isUserInteractionEnabled = true
        outgoing.view.accessibilityElementsHidden = false
        // The reader came back to its agent before it left: it is the chat
        // page again, and stays.
        guard outgoing !== chatPage else { return }
        outgoing.willMove(toParent: nil)
        outgoing.view.removeFromSuperview()
        outgoing.removeFromParent()
    }

    private func mountDetails(for agentID: String?) {
        guard let agentID, let provider = pageProvider,
              agentID != mountedDetailsAgentID || detailsPage == nil else { return }
        #if DEBUG
        let profile = AgentBoardFixture.mountSignposter
        let start = profile.map { _ in DispatchTime.now().uptimeNanoseconds }
        let interval = profile?.beginInterval("Details companion attachment")
        defer {
            if let interval, let start {
                profile?.endInterval("Details companion attachment", interval)
                AgentBoardFixture.recordMount("details", since: start)
            }
        }
        #endif
        mountedDetailsAgentID = agentID
        let outgoing = detailsPage
        let next = provider.detailsController(for: agentID)
        // Set before any UIKit call: adding a child can lay this screen out
        // at once, and that layout reads `detailsPage` (see `mountBoard`).
        detailsPage = next
        // The page leaving stops reading; the one arriving reads only if it
        // shows, as it does when the dock moves while the details page is open.
        if outgoing !== next { (outgoing as? HomeDetailsPage)?.isInView = false }
        (next as? HomeDetailsPage)?.isInView = detailsPageInView
        swapChild(from: outgoing, to: next)
        provider.detailsDidDetach()
    }

    private func swapChild(from outgoing: UIViewController?, to next: UIViewController) {
        if let outgoing, outgoing !== next {
            outgoing.willMove(toParent: nil)
            outgoing.view.removeFromSuperview()
            outgoing.removeFromParent()
        }
        guard next.parent !== self else {
            if next.view.superview !== pager { pager.addSubview(next.view) }
            view.setNeedsLayout()
            return
        }
        addChild(next)
        pager.addSubview(next.view)
        next.didMove(toParent: self)
        view.setNeedsLayout()
    }

    // MARK: nearby board preparation

    private var boardPreparationTask: Task<Void, Never>?
    var boardPreparationSleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    /// Nearby rows are warmed only after the dock rests, and never by mounting
    /// another controller or starting a read on its source.
    private func scheduleBoardPreparation(around agentID: String?) {
        boardPreparationTask?.cancel()
        boardPreparationTask = nil
        guard let agentID else { return }
        let sleep = boardPreparationSleep
        boardPreparationTask = Task { [weak self] in
            await sleep(Self.sidePageRestDelay + .milliseconds(120))
            guard !Task.isCancelled, let self, self.boardPageShowing, self.view.window != nil,
                  self.dock.focusedAgentID == agentID else { return }
            let width = self.pager.bounds.width - 2 * AgentBoardPageController.rowInset
            guard width > 1 else { return }
            let order = Self.nearbyBoardIDs(order: self.fleet.map(\.agentID), around: agentID)
            self.pageProvider?.prepareBoards(near: order, rowWidth: width,
                                             category: self.traitCollection.preferredContentSizeCategory)
        }
    }

    /// Only the closest four boards are prepared. A tie goes to the left.
    static func nearbyBoardIDs(order: [String], around agentID: String) -> [String] {
        guard let center = order.firstIndex(of: agentID) else { return [] }
        return order.indices.filter { $0 != center }
            .sorted { (abs($0 - center), $0) < (abs($1 - center), $1) }
            .prefix(4).map { order[$0] }
    }

    /// Brings an agent's board up, as a tap on the agent's heading in the
    /// bell's list asks: the agents come back if another section shows, the
    /// dock focuses the agent, and the pager rests on its board, whichever
    /// page it rested on before. An agent the dock doesn't hold is left alone.
    func openBoard(_ agentID: String) {
        guard let index = fleet.firstIndex(where: { $0.agentID == agentID }) else { return }
        fonsoList.close(animated: false)
        show(.alfonsos)
        // `focus`, not `setItems`: the dock already holds these agents, and
        // `setItems` leaves an unchanged strip, and its focus, alone.
        dock.focus(index: index, animated: false, notify: false)
        updateTitle()
        pager.setContentOffset(.zero, animated: false)
        mountBoard(for: agentID)
        scheduleSidePageMount(for: agentID)
        scheduleBoardPreparation(around: agentID)
    }

    func openChat(_ agentID: String) -> AlfonChatViewController? {
        if section != .alfonsos || focusedAgentID != agentID { openBoard(agentID) }
        guard focusedAgentID == agentID else { return nil }
        view.layoutIfNeeded()
        mountChat(for: agentID)
        revealChat(animated: false)
        return chatPage as? AlfonChatViewController
    }

    /// Board shows first; a rightward swipe (or the board's embedded chat
    /// preview) reveals the full chat.
    func revealChat(animated: Bool) {
        mountChat(for: focusedAgentID)
        pager.setContentOffset(CGPoint(x: pager.bounds.width, y: 0), animated: animated)
    }

    /// Whether a drawer covers this screen.
    ///
    /// The keyboard is drawn above every screen, so it would sit on top of an
    /// open drawer. While one is open the chat page lets the keyboard go.
    func setCovered(_ covered: Bool) {
        isCovered = covered
        refreshAgentRobot()
        updatePresenceChat()
        (chatPage as? HomeChatPage)?.isInView = chatPageInView
        (detailsPage as? HomeDetailsPage)?.isInView = detailsPageInView
        updateBoardReset()
    }

    /// Whether the reader can see the chat page: some of it shows in the
    /// pager, nothing covers it, and the agents are what the screen shows.
    private var chatPageInView: Bool {
        section == .alfonsos && chatPageShowing && !isCovered
    }

    /// Whether the reader can see the details page, by the same rule as the
    /// chat page.
    private var detailsPageInView: Bool {
        section == .alfonsos && detailsPageShowing && !isCovered
    }

    /// Shows `next` in place of what the screen shows now. The agents' pages
    /// stay built under another section, hidden, so coming back to them is
    /// immediate and finds each where it was left.
    func show(_ next: HomeSection) {
        guard next != section else { return }
        fonsoList.close(animated: false)
        // The new section is recorded, and the old page forgotten, before any
        // UIKit call: removing the old page's view can start layout, which
        // reads both `section` and `sectionPage`.
        section = next
        updatePresenceChat()
        setSectionAddAction(nil)
        let outgoing = sectionPage
        sectionPage = nil
        if let outgoing {
            outgoing.willMove(toParent: nil)
            outgoing.view.removeFromSuperview()
            outgoing.removeFromParent()
        }
        if next != .alfonsos, let page = makeSectionPage?(next) {
            sectionPage = page
            addChild(page)
            // Above the pages, below the title row.
            card.insertSubview(page.view, aboveSubview: pager)
            page.didMove(toParent: self)
        }
        let onAgents = next == .alfonsos
        updateAgentVisibility()
        if !onAgents {
            heroContainer.isHidden = true
            dock.setFocusedAvatarHidden(false)
            endCreatureMorph()
        }
        applySectionChrome()
        aimTitleRowEdge()
        (chatPage as? HomeChatPage)?.isInView = chatPageInView
        (detailsPage as? HomeDetailsPage)?.isInView = detailsPageInView
        updateBoardReset()
        // Back on the agents, the dock's fade and the travelling creature are
        // derived again from where the pager rests.
        if onAgents { scrollViewDidScroll(pager) }
        view.setNeedsLayout()
        onSectionChanged?(next)
    }

    private func updateAgentVisibility() {
        let onAgents = section == .alfonsos
        let empty = fleet.isEmpty ? emptyState : nil
        pager.isHidden = !onAgents || empty != nil
        dock.isHidden = !onAgents || empty != nil
        if onAgents, let empty { installEmptyViewIfNeeded().state = empty }
        emptySurface.isHidden = !onAgents || empty == nil
        refreshAgentRobot()
    }

    private func installEmptyViewIfNeeded() -> HomeEmptyView {
        if let emptyView { return emptyView }
        let empty = HomeEmptyView { [weak self] in self?.onEmptyAction?($0) }
        emptyView = empty
        empty.translatesAutoresizingMaskIntoConstraints = false
        emptySurface.addSubview(empty)
        let safe = card.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            empty.topAnchor.constraint(equalTo: safe.topAnchor, constant: Self.titleRowHeight),
            empty.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            empty.leadingAnchor.constraint(equalTo: emptySurface.leadingAnchor),
            empty.trailingAnchor.constraint(equalTo: emptySurface.trailingAnchor),
        ])
        return empty
    }

    /// The title row's title and trailing button for the section shown: the
    /// focused agent's name on the agents, the section's title otherwise.
    private func applySectionChrome() {
        sectionAddButton.isHidden = section != .rooms || sectionAddAction == nil
        updateTitle()
        if section.title != nil {
            filterButton.isHidden = true
            detailButton.isHidden = true
            return
        }
    }

    /// Every button of the trailing capsule, shown or not. A hidden one is out
    /// of the view tree (`TitleRowCapsuleButton`), so code that looks a button
    /// up by its label, such as tests, finds it here.
    var titleRowCapsuleButtons: [UIButton] {
        [sectionAddButton, searchButton, bellButton, filterButton, detailButton]
    }

    /// Rooms supplies the title row's add action while visible.
    func setSectionAddAction(_ action: (() -> Void)?) {
        sectionAddAction = action
        sectionAddButton.isHidden = section != .rooms || action == nil
        view.setNeedsLayout()
    }

    /// Which button the title row's trailing corner shows: the filter for the
    /// dock while the board shows, the Chat detail gear on the chat page,
    /// and neither while another section, such as Rooms, is shown.
    private func updateTrailingButton(progress: CGFloat) {
        updateCallButton()
        refreshChatFreshness()
        view.setNeedsLayout()
        searchButton.isHidden = !(section == .alfonsos && progress >= 0.5 &&
            (chatPage as? AlfonChatViewController)?.searchAvailability.isVisible == true)
        guard section == .alfonsos else {
            filterButton.isHidden = true
            detailButton.isHidden = true
            return
        }
        let onChat = progress >= 0.5 && (chatPage is AlfonChatViewController || chatPage is EmptyChatPane)
        filterButton.isHidden = onChat
        detailButton.isHidden = !onChat
    }

    func setFilterMark(_ mark: FilterMark) {
        guard mark != filterMark else { return }
        filterMark = mark
        view.setNeedsLayout()
    }

    /// Shows the bell while the attention list has anything (`showsBell`),
    /// with `count`, its approval cards and computer problems, as its
    /// number; a count of zero shows no number. The capsule grows or shrinks
    /// for the bell with a short spring.
    func setAttention(count: Int, showsBell: Bool) {
        bellBadge.text = count > 9 ? "9+" : "\(count)"
        bellBadge.isHidden = !showsBell || count == 0
        bellButton.accessibilityValue = count == 0 ? nil : "\(count)"
        guard showsBell != self.showsBell else { return }
        self.showsBell = showsBell
        bellButton.isHidden = !showsBell
        guard view.window != nil else { return view.setNeedsLayout() }
        view.setNeedsLayout()
        UIView.animate(springDuration: 0.35, bounce: 0.1) { self.view.layoutIfNeeded() }
    }

    /// Called by the screen's owner after each poll of the agent list, when
    /// the title row's edge is checked again, in case a page has rebuilt its
    /// scroll view since this screen was laid out.
    func fleetPolled() {
        aimTitleRowEdge()
    }

    // MARK: title row

    private static func roundedTitleFont(_ font: UIFont) -> UIFont {
        font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: font.pointSize) } ?? font
    }

    private func updateTitle() {
        updateCallButton()
        let name = fleet.first { $0.agentID == focusedAgentID }?.displayName
        let showsAgent = section == .alfonsos && focusedAgentID != nil && !fonsoList.isOpen
        let text = section.title ?? (fonsoList.isOpen ? String(localized: .Home.menuFonsos) : name)
        let previous = titleLabel.text
        // There is nothing to animate before the first title has been drawn.
        let animates = showsAgent && !agentTitleButton.isHidden && previous != nil && previous != text && view.window != nil
        titleLabel.text = text
        titleLabel.isHidden = showsAgent
        agentTitleButton.isHidden = !showsAgent
        checkingTitle.nameLabel.text = name
        let freshnessChanged = updateChatFreshnessVisibility()
        let buttonTitle = checkingTitle.isHidden ? name : nil
        if agentTitleButton.configuration?.title != buttonTitle { agentTitleButton.configuration?.title = buttonTitle }
        agentTitleButton.accessibilityLabel = name.map { String(localized: .Home.titleButtonSpoken(name: $0)) }
        checkingTitle.updateAccessibility(of: agentTitleButton)
        layoutTitleRow(animated: animates || (freshnessChanged && view.window != nil))
    }

    private func installCheckingTitle(nameFont: UIFont) {
        checkingTitle.nameLabel.font = nameFont
        checkingTitle.nameLabel.lineBreakMode = .byTruncatingMiddle
        updateCheckingCaptionFont()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.updateCheckingCaptionFont()
        }
        titleRow.addInteraction(UILargeContentViewerInteraction())
        agentTitleButton.addSubview(checkingTitle)
    }

    private func updateCheckingCaptionFont() {
        checkingTitle.updateCaptionFont(compatibleWith: traitCollection)
        agentTitleButton.showsLargeContentViewer = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        view.setNeedsLayout()
    }

    private func updateChatFreshnessVisibility() -> Bool {
        let shows = section == .alfonsos && chatProgress >= 0.5
            && mountedChatAgentID == focusedAgentID
            && (chatPage as? AlfonChatViewController)?.freshness.isCheckingConversationFreshness == true
        guard checkingTitle.isHidden == shows else { return false }
        checkingTitle.isHidden = !shows
        checkingTitle.updateAccessibility(of: agentTitleButton)
        return true
    }

    private func refreshChatFreshness() {
        guard isViewLoaded, updateChatFreshnessVisibility() else { return }
        agentTitleButton.configuration?.title = checkingTitle.isHidden ? checkingTitle.nameLabel.text : nil
        layoutTitleRow(animated: view.window != nil)
    }

    private func layoutTitleRow(animated: Bool) {
        view.setNeedsLayout()
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.view.layoutIfNeeded()
            }
        }
    }

    /// A round glass button for the title row.
    private static func titleRowButton(symbol: String) -> UIButton {
        UIButton(configuration: .glassCircle(
            symbol: symbol, pointSize: 17, weight: .medium, foreground: .label))
    }

    /// A button inside the title row's trailing capsule (`trailingGroup`).
    /// The capsule draws the glass behind its buttons, so each button is
    /// plain.
    private static let capsuleSymbolSize = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)

    private static func capsuleButton(symbol: String) -> TitleRowCapsuleButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol, withConfiguration: capsuleSymbolSize)
        configuration.baseForegroundColor = .label
        return TitleRowCapsuleButton(configuration: configuration)
    }

    /// The scroll view whose top edge lies under the title row, and so
    /// softens what scrolls beneath it: a shown section's page's, or the
    /// chat's once the chat fills half the screen, else the board's.
    var titleRowEdgeScrollView: UIScrollView? { titleRowEdge.scrollView }
    var dockEdgeScrollView: UIScrollView? { dockEdge.scrollView }

    /// How many more times the page in view is looked at again for a scroll
    /// view it doesn't have yet, one look at a time; see `aimTitleRowEdge`.
    private var titleRowEdgeRetries = 0
    private var titleRowEdgeRetryPending = false

    /// Aims both soft edges at the scroll view of the page in view.
    ///
    /// Called after every layout pass, pager move and poll of the agent list,
    /// and cheap when nothing changed: the scroll view is looked up again only
    /// for another page, or once the last one has left its window. Only pages
    /// without a known list need the size search and its delayed retries.
    private func aimTitleRowEdge() {
        if let list = fonsoList.list {
            titleRowEdgePage = nil
            list.table.topEdgeEffect.style = .soft
            titleRowEdge.scrollView = list.table
            dockEdge.scrollView = nil
            return
        }
        let page = sectionPage
            ?? (chatProgress >= 0.5 ? chatPage : detailsProgress >= 0.5 ? detailsPage : boardPage)
        if page === titleRowEdgePage, titleRowEdge.scrollView?.window != nil { return }
        if page !== titleRowEdgePage { titleRowEdgeRetries = 5 }
        titleRowEdgePage = page
        let target = (page as? DockPage)?.collectionView ?? page.flatMap { Self.pageScrollView(in: $0.view) }
        target?.topEdgeEffect.style = .soft
        titleRowEdge.scrollView = target
        // The dock floats over the board and details pages only. A chat has
        // its message field at the bottom, and a section's page has no dock.
        let underDock = page != nil && (page === boardPage || page === detailsPage) ? target : nil
        underDock?.bottomEdgeEffect.style = .soft
        dockEdge.scrollView = underDock
        guard target == nil, page != nil, titleRowEdgeRetries > 0, !titleRowEdgeRetryPending
        else { return }
        titleRowEdgeRetries -= 1
        titleRowEdgeRetryPending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            self?.titleRowEdgeRetryPending = false
            self?.aimTitleRowEdge()
        }
    }

    /// The scroll view holding a page's content: the largest one in the
    /// page, not counting those inside another scroll view.
    static func pageScrollView(in root: UIView) -> UIScrollView? {
        var best: UIScrollView?
        var bestArea: CGFloat = 0
        var pending = [root]
        while let view = pending.popLast() {
            if let scrollView = view as? UIScrollView {
                let area = scrollView.bounds.width * scrollView.bounds.height
                if area > bestArea {
                    best = scrollView
                    bestArea = area
                }
                continue
            }
            pending.append(contentsOf: view.subviews)
        }
        return best
    }

    // MARK: layout

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Set through bounds and center rather than frame, which is undefined
        // while the menu has the card moved aside.
        card.bounds = view.bounds
        card.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let safe = view.safeAreaInsets
        let barY = safe.top
        let size = Self.buttonSize
        let inset = Self.buttonInset
        let width = view.bounds.width
        titleRow.frame = CGRect(x: 0, y: 0, width: width, height: barY + Self.titleRowHeight)
        let menuInset = max(inset, view.homeWindowCornerMargins().left)
        menuButton.frame = CGRect(x: menuInset, y: barY, width: size, height: size)
        // Secrets adds to the left of the bell. The agents' controls keep
        // their existing order, with the bell left of the filter or menu.
        let showsControl = !filterButton.isHidden || !detailButton.isHidden
        let addWidth = sectionAddButton.isHidden ? 0 : size
        let bellWidth = showsBell ? size : 0
        let searchWidth = searchButton.isHidden ? 0 : size
        let groupWidth = addWidth + bellWidth + searchWidth + (showsControl ? size : 0)
        trailingGroup.isHidden = groupWidth == 0
        trailingGroup.frame = CGRect(
            x: width - inset - max(groupWidth, size), y: barY, width: max(groupWidth, size), height: size)
        sectionAddButton.frame = CGRect(x: 0, y: 0, width: size, height: size)
        searchButton.frame = CGRect(x: addWidth, y: 0, width: size, height: size)
        bellButton.frame = CGRect(x: addWidth + searchWidth, y: 0, width: size, height: size)
        filterButton.frame = CGRect(x: addWidth + bellWidth + searchWidth, y: 0, width: size, height: size)
        detailButton.frame = filterButton.frame
        filterDot.show(filterMark, on: filterButton, size: Self.capsuleSymbolSize)
        filterDot.place(onButtonAt: filterButton.frame.offsetBy(dx: trailingGroup.frame.minX, dy: barY))
        let badgeWidth: CGFloat = (bellBadge.text?.count ?? 1) > 1 ? 21 : 16
        bellBadge.frame = CGRect(
            x: trailingGroup.frame.minX + bellButton.frame.maxX - badgeWidth - Self.badgeInset,
            y: barY + Self.badgeInset,
            width: badgeWidth, height: 16)
        // Section labels stay centred with equal clearance on both sides.
        let titleX = max(menuButton.frame.maxX, inset + groupWidth) + 8
        let titleWidth = max(0, width - 2 * titleX)
        titleLabel.frame = CGRect(x: titleX, y: barY, width: titleWidth, height: size)
        let nameWidth = checkingTitle.nameLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: size)).width
        // Keep the agent capsule centred when it fits; otherwise slide it into
        // the free space before shortening the name.
        let capsuleMinX = menuButton.frame.maxX + 8
        let capsuleMaxX = trailingGroup.isHidden ? width - inset : trailingGroup.frame.minX - 8
        let checkingSize = checkingTitle.isHidden ? .zero : checkingTitle.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let capsuleWidth = min(max(0, capsuleMaxX - capsuleMinX), max(size, ceil(max(nameWidth, checkingSize.width)) + 32 + callSlotWidth))
        let capsuleX = max(capsuleMinX, min((width - capsuleWidth) / 2, capsuleMaxX - capsuleWidth))
        agentTitleButton.frame = CGRect(x: capsuleX, y: barY, width: capsuleWidth, height: size)
        if !checkingTitle.isHidden {
            let contentWidth = max(0, capsuleWidth - 32 - callSlotWidth)
            checkingTitle.frame = CGRect(x: 16, y: (size - checkingSize.height) / 2,
                                         width: contentWidth, height: checkingSize.height)
        }
        callButton.frame = CGRect(x: capsuleX + capsuleWidth - 48, y: barY, width: 44, height: size)

        // The dock sits over the home indicator band: its own content clears
        // the indicator internally, so no opaque strip is reserved below it.
        let dockTop = view.bounds.height - safe.bottom - Self.dockHeight
        dock.frame = CGRect(
            x: 0, y: dockTop, width: view.bounds.width,
            height: Self.dockHeight + safe.bottom)

        // Full bleed: pages own the entire screen, drawing under the dynamic
        // island and to the physical bottom. The title row and the dock band
        // are expressed to children as safe-area, never as frames, so their
        // content lays out clear while their backgrounds run edge-to-edge.
        // Assigning even the same frame clamps the offset while the pager is
        // rubber-banding. Only resize it when its frame actually changes.
        if pager.frame != view.bounds { pager.frame = view.bounds }
        for child in [detailsPage, boardPage, chatPage].compactMap({ $0 }) {
            child.additionalSafeAreaInsets.top = Self.titleRowHeight
        }
        // The dock stays over the details page, so a reader can move between
        // agents' details there.
        detailsPage?.additionalSafeAreaInsets.bottom = Self.dockHeight
        boardPage?.additionalSafeAreaInsets.bottom = Self.dockHeight
        // The chat page hosts its own composer; the dock dissolves on its way
        // in, so it reserves nothing for the dock band.
        chatPage?.additionalSafeAreaInsets.bottom = 0
        // Details, board, chat, left to right. The details page sits left of
        // the content's origin, reached through a left inset of one page, so
        // the board keeps offset zero and the chat page offset one width.
        let pageWidth = pager.bounds.width
        if pager.contentInset.left != pageWidth {
            // A new inset moves an offset resting at the old left edge to the
            // new one, which would open the details page; the pager keeps the
            // page it rests on instead.
            let resting = pager.contentOffset
            pager.contentInset = UIEdgeInsets(top: 0, left: pageWidth, bottom: 0, right: 0)
            pager.contentOffset = resting
        }
        pager.contentSize = CGSize(width: pageWidth * 2, height: pager.bounds.height)
        detailsPage?.view.frame = CGRect(origin: CGPoint(x: -pageWidth, y: 0), size: pager.bounds.size)
        boardPage?.view.frame = CGRect(origin: .zero, size: pager.bounds.size)
        chatPage?.view.frame = CGRect(
            origin: CGPoint(x: pageWidth, y: 0), size: pager.bounds.size)
        // A section's page runs full bleed like the agents' pages, and is
        // told about the title row above it as safe area.
        if let sectionPage {
            sectionPage.view.frame = view.bounds
            sectionPage.additionalSafeAreaInsets.top = Self.titleRowHeight
        }
        fonsoList.list?.frame = view.bounds
        aimTitleRowEdge()
        refreshAgentRobot()
    }

    // MARK: chat transition

    /// Drives the board-to-chat handoff from the pager's live offset so the
    /// transition tracks the finger: the strip dissolves, and the focused
    /// creature lifts out of its slot and lands on the composer's identity
    /// slot, arriving exactly when the chat page does.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === pager, pager.bounds.width > 0 else { return }
        let previousPane = selection.pane
        let wasMorphing = creatureMorphRuns == true
        let progress = max(0, min(1, pager.contentOffset.x / pager.bounds.width))
        let details = max(0, min(1, -pager.contentOffset.x / pager.bounds.width))
        if progress != chatProgress || details != detailsProgress {
            chatProgress = progress
            detailsProgress = details
            updatePresenceChat()
            aimTitleRowEdge()
        }
        updateCreatureMorph(progress: details)
        if previousPane != selection.pane || (wasMorphing && creatureMorphRuns != true) {
            refreshAgentRobot()
        }
        // Once the board is back over the chat page, the keyboard goes with
        // the page. Told only when it changes: each telling lays out the
        // chat's message bar, and the pager scrolls a frame at a time.
        if let chat = chatPage as? HomeChatPage, chat.isInView != chatPageInView {
            chat.isInView = chatPageInView
        }
        if let details = detailsPage as? HomeDetailsPage, details.isInView != detailsPageInView {
            details.isInView = detailsPageInView
        }
        updateBoardReset()
        updateTrailingButton(progress: progress)
        // Under another section the pager is hidden, and the dock and the
        // travelling creature with it.
        guard section == .alfonsos else { return }
        // The strip finishes fading by mid-transition so the second half of
        // the gesture belongs to the travelling creature alone; a strip that
        // lingers to the end reads as clutter under the hero.
        dock.alpha = max(0, 1 - progress * 2)

        guard progress > 0, let start = dock.focusedAvatarFrame(in: card) else {
            heroContainer.isHidden = true
            dock.setFocusedAvatarHidden(false)
            return
        }
        let end = composerAvatarDestination()
        heroContainer.isHidden = false
        dock.setFocusedAvatarHidden(true)
        // The composer's own copy of the creature stays hidden while the hero
        // is in flight, one creature on screen at every instant, and its glass
        // button fades in with the page for the hero to land in.
        (chatPage as? AlfonChatViewController)?.setComposerIdentityArrival(progress)
        heroFace.image = dock.focusedAvatar
        let frame = CGRect(
            x: start.minX + (end.minX - start.minX) * progress,
            y: start.minY + (end.minY - start.minY) * progress,
            width: start.width + (end.width - start.width) * progress,
            height: start.height + (end.height - start.height) * progress)
        heroContainer.frame = frame
        heroFace.frame = heroContainer.bounds
        // Fully arrived: the composer's own identity control takes over and
        // the hero retires, so there are never two creatures on screen.
        if progress >= 1 {
            heroContainer.isHidden = true
            dock.setFocusedAvatarHidden(false)
            (chatPage as? AlfonChatViewController)?.setComposerIdentityArrival(nil)
        }
    }

    /// Back on the board, preparing nearby rows can resume.
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === pager, !chatPageShowing else { return }
        scheduleBoardPreparation(around: dock.focusedAgentID)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === pager, !decelerate, !chatPageShowing else { return }
        scheduleBoardPreparation(around: dock.focusedAgentID)
    }

    /// A swipe on the pager builds the focused agent's board, chat and details
    /// page now, without waiting out the dock's rest delay
    /// (`sidePageRestDelay`), so the page that slides in is never empty. They
    /// are laid out at once, so the details page's creature is in place when
    /// the swipe decides whether the creature travels
    /// (`updateCreatureMorph(progress:)`).
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === pager else { return }
        sidePageMountTask?.cancel()
        sidePageMountTask = nil
        let focused = dock.focusedAgentID
        mountBoard(for: focused)
        mountChat(for: focused)
        mountDetails(for: focused)
        view.layoutIfNeeded()
    }

    // MARK: details transition

    /// Carries the agent's creature between its board and its details page,
    /// from the pager's live offset so it tracks the finger: the board's big
    /// creature shrinks into the details page's header while the rest of each
    /// page slides. One travelling copy is drawn and both pages' own creatures
    /// are hidden meanwhile, so there is one creature on screen at every
    /// instant.
    ///
    /// It runs only when both creatures show where they rest; otherwise the
    /// pages just slide, creatures and all. That is decided once, as the swipe
    /// leaves a resting page, so the creature never jumps out of its page
    /// halfway through a swipe.
    private func updateCreatureMorph(progress: CGFloat) {
        guard section == .alfonsos, progress > 0, progress < 1 else {
            endCreatureMorph()
            return
        }
        if creatureMorphRuns == nil { creatureMorphRuns = creatureMorphEnds() != nil }
        guard creatureMorphRuns == true else { return }
        // No ends mid-swipe means a page was remounted, for example for an
        // agent that moved to another computer: the swipe finishes without
        // the travelling copy, with the pages' own creatures shown again.
        guard let ends = creatureMorphEnds() else {
            endCreatureMorph()
            creatureMorphRuns = false
            return
        }
        for anchor in [ends.board, ends.details] where !anchor.isConcealed {
            anchor.setConcealed(true)
            concealedCreatures.append(anchor)
        }
        creatureMorphImage = ends.from.width >= ends.to.width ? ends.board.image : ends.details.image
        creatureHero.frame = CGRect(
            x: ends.from.minX + (ends.to.minX - ends.from.minX) * progress,
            y: ends.from.minY + (ends.to.minY - ends.from.minY) * progress,
            width: ends.from.width + (ends.to.width - ends.from.width) * progress,
            height: ends.from.height + (ends.to.height - ends.from.height) * progress)
        creatureHero.isHidden = false
        pageRobot.travel(in: creatureHero)
        updateCreatureHeroImage()
    }

    /// Puts the pages' own creatures back and retires the travelling copy.
    private func endCreatureMorph() {
        creatureMorphRuns = nil
        creatureHero.isHidden = true
        creatureMorphImage = nil
        for anchor in concealedCreatures { anchor.setConcealed(false) }
        concealedCreatures = []
    }

    private func updateCreatureHeroImage() {
        creatureHero.image = pageRobot.hasFrame ? nil : creatureMorphImage
    }

    @objc private func robotEnvironmentChanged(_ notification: Notification) {
        switch notification.name {
        case UIApplication.didEnterBackgroundNotification:
            robotSceneForeground = false
        case UIApplication.willEnterForegroundNotification:
            robotSceneForeground = true
        case CreatureAnchor.movedInWindow:
            // A collection view can move several cells in one pass. Find the
            // new anchor after UIKit finishes mounting the page, not mid-pass.
            guard agentRobotsOptedIn, !robotRefreshPending else { return }
            robotRefreshPending = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.robotRefreshPending = false
                self.refreshAgentRobot()
            }
            return
        default: break
        }
        refreshAgentRobot()
    }

    private var agentRobotsOptedIn: Bool {
        #if DEBUG
        if let robotFixtureOptIn { return robotFixtureOptIn }
        #endif
        return AgentPageRobotSettings.shared.isOn
    }

    private func refreshAgentRobot() {
        guard agentRobotsOptedIn, robotSceneForeground else {
            pageRobot.release()
            return
        }
        guard robotHomeVisible, !isCovered, section == .alfonsos, !pager.isHidden, !fonsoList.isOpen,
              let agentID = focusedAgentID, let input = pageProvider?.agentPageRobotInput(for: agentID), input.supported else {
            pageRobot.detach()
            return
        }
        let role: CreatureAnchor.Role
        let page: UIViewController?
        switch selection.pane {
        case .board:
            role = .board
            page = mountedBoardAgentID == agentID ? boardPage : nil
        case .details:
            role = .details
            page = mountedDetailsAgentID == agentID ? detailsPage : nil
        case .chat:
            pageRobot.detach()
            return
        }
        let anchor = page?.viewIfLoaded.flatMap { CreatureAnchor.find(role, in: $0) }
        var reduceMotion = UIAccessibility.isReduceMotionEnabled
        #if DEBUG
        if let fixture = robotFixtureReduceMotion { reduceMotion = fixture }
        #endif
        pageRobot.show(input, in: anchor?.window == nil ? nil : anchor, enabled: true, foreground: true,
                       reduceMotion: reduceMotion,
                       travellingIn: creatureMorphRuns == true && !creatureHero.isHidden ? creatureHero : nil)
    }

    /// The board's creature (`board`) and the details page's (`details`) that
    /// a swipe between those pages joins, with the screen frame each rests at
    /// (`from` and `to`).
    private struct CreatureMorphEnds {
        let board: CreatureAnchor
        let details: CreatureAnchor
        let from: CGRect
        let to: CGRect
    }

    private func creatureMorphEnds() -> CreatureMorphEnds? {
        guard let boardPage, let detailsPage,
              let board = CreatureAnchor.find(.board, in: boardPage.view),
              let details = CreatureAnchor.find(.details, in: detailsPage.view),
              (board.image != nil && details.image != nil) || pageRobot.hasFrame else { return nil }
        // A creature's place in its own page is where it shows on screen when
        // that page rests, since every page fills the screen.
        let from = board.convert(board.bounds, to: boardPage.view)
        let to = details.convert(details.bounds, to: detailsPage.view)
        guard showsAtRest(from), showsAtRest(to) else { return nil }
        return CreatureMorphEnds(board: board, details: details, from: from, to: to)
    }

    /// Whether a creature resting at `frame` shows at least half of itself
    /// between the title row and the dock. One scrolled up under the title
    /// row, or further, stays in its page.
    private func showsAtRest(_ frame: CGRect) -> Bool {
        let shown = min(frame.maxY, dock.frame.minY) - max(frame.minY, titleRow.frame.maxY)
        return shown >= frame.height / 2
    }

    /// Where the travelling creature between the board and the details page
    /// is drawn, nil while it isn't; for tests.
    var creatureHeroFrame: CGRect? { creatureHero.isHidden ? nil : creatureHero.frame }
    var creatureHeroImage: UIImage? { creatureHero.isHidden ? nil : creatureHero.image }

    /// Where the travelling creature lands: the composer's leading control
    /// slot, derived from the same metrics the composer lays out with rather
    /// than measured from a view that may not exist mid-transition.
    private func composerAvatarDestination() -> CGRect {
        let diameter = ComposerMetrics.attachControlDiameter
        let x = ComposerMetrics.sideMargin(editing: false)
        let y = view.bounds.height - view.safeAreaInsets.bottom
            - ComposerMetrics.bottomGap - diameter
        return CGRect(x: x, y: y, width: diameter, height: diameter)
    }
}

extension HomeViewController: HomeDrawerHost {
    var drawerCard: UIView { card }
}

/// The home screen's title row over the top of the page. Only its controls
/// take touches: a drag that starts on the row's empty area, or on its
/// labels, belongs to the page beneath and still scrolls it.
final class HomeTitleRow: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// A button in the title row's trailing glass capsule that leaves the capsule
/// while it is hidden.
///
/// The capsule is an interactive glass view, and its hidden buttons stayed in
/// the accessibility tree: on the simulator, VoiceOver's tree listed "Add a
/// secret" and "Search chat" over the bell, and "Chat detail" over
/// Filter. Neither hiding the buttons nor giving the capsule or its content
/// view an explicit `accessibilityElements` list removed them; taking them
/// out of the view tree did. So a hidden button is removed from the capsule,
/// and a shown one goes back in at its slot, which keeps the left-to-right
/// order VoiceOver reads.
final class TitleRowCapsuleButton: UIButton {
    private weak var capsule: UIView?
    private var slot = 0

    override var isHidden: Bool {
        didSet { syncPlacement() }
    }

    /// Makes this button a member of `capsule` at `slot`, counted from the
    /// left; it is in the capsule only while it isn't hidden.
    func place(in capsule: UIView, slot: Int) {
        self.capsule = capsule
        self.slot = slot
        syncPlacement()
    }

    private func syncPlacement() {
        guard let capsule else { return }
        if isHidden {
            if superview != nil { removeFromSuperview() }
            return
        }
        guard superview !== capsule else { return }
        let index = capsule.subviews.firstIndex { ($0 as? TitleRowCapsuleButton).map { $0.slot > slot } ?? false }
        capsule.insertSubview(self, at: index ?? capsule.subviews.count)
    }
}
