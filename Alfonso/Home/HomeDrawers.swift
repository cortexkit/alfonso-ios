import UIKit

/// A screen the menu can slide aside. Everything it draws sits in
/// `drawerCard`, so one picture of that view is the whole screen.
@MainActor
protocol HomeDrawerHost: UIViewController {
    var drawerCard: UIView { get }
}

/// Drawer content with its own close control. The presenter hands it the
/// action that closes the drawer.
@MainActor
protocol ClosableDrawer: AnyObject {
    var requestClose: (() -> Void)? { get set }
}

/// Presents the home screen's two side drawers, and reports while either
/// covers the screen.
///
/// Both drawers lie beneath the home screen. Opening one slides the screen
/// aside as a card with rounded corners, while the drawer grows a little and
/// its shade lifts, so the screen seems to move aside rather than the drawer
/// to arrive on top of it. The menu, on the leading side, slides the card off
/// to the right. The filter, on the trailing side, slides it left by the
/// filter's width and leaves a strip of it in view, which closes the filter on
/// a tap or a drag back to the right.
///
/// Each drawer opens from its button, or by a swipe in from its edge of the
/// screen, which slides the card under the finger. The filter's edge swipe
/// works only while the board page shows, as the filter button does. A drawer's
/// close button, or a drag on the open drawer back toward the card's place,
/// closes it. The card is a picture of the screen, not the screen itself, so
/// the pages under it are never moved or laid out again while a drawer is open.
@MainActor
final class HomeDrawerPresenter: NSObject, UIGestureRecognizerDelegate {
    enum Side { case leading, trailing }

    /// Where the card and the drawer under it stand at one point of a slide.
    struct MenuPose: Equatable {
        /// How far the card has moved: right for the menu, left (negative)
        /// for the filter.
        var cardOffset: CGFloat
        /// The drawer's size, as a share of its full size.
        var menuScale: CGFloat
        /// How dark the shade over the drawer is.
        var shadeAlpha: CGFloat
    }

    /// The drawer's size while the card covers it, so it seems to sit a little
    /// deeper than the screen.
    static let coveredMenuScale: CGFloat = 0.92
    /// The shade over the drawer while the card covers it.
    static let coveredShadeAlpha: CGFloat = 0.5
    /// The card's corner radius while it is moved aside.
    static let cardCornerRadius: CGFloat = 48
    /// How far past the screen's edge the card goes when the menu is open,
    /// so its shadow leaves the screen with it.
    static let cardShadowReach: CGFloat = 48

    /// The menu's pose at `progress`: 0 is the card over the whole screen, 1
    /// is the card off to the right and the menu at full size.
    static func menuPose(progress: CGFloat, width: CGFloat) -> MenuPose {
        let p = min(max(progress, 0), 1)
        return MenuPose(
            cardOffset: (width + cardShadowReach) * p,
            menuScale: coveredMenuScale + (1 - coveredMenuScale) * p,
            shadeAlpha: coveredShadeAlpha * (1 - p))
    }

    /// The filter's pose at `progress`: 0 is the card over the whole screen,
    /// 1 is the card moved left by the filter's width and the filter at full
    /// size.
    static func filterPose(progress: CGFloat, filterWidth: CGFloat) -> MenuPose {
        let p = min(max(progress, 0), 1)
        return MenuPose(
            cardOffset: -filterWidth * p,
            menuScale: coveredMenuScale + (1 - coveredMenuScale) * p,
            shadeAlpha: coveredShadeAlpha * (1 - p))
    }

    /// The filter's width: most of the screen, capped, so a strip of the card
    /// stays in view beside it as the way back.
    static func filterWidth(for bounds: CGRect) -> CGFloat {
        min(bounds.width - 56, 360)
    }

    /// Told true as a drawer starts to open, and false once the last one has
    /// finished closing. The home screen uses it to clear the chat's message
    /// bar and keyboard away: both are drawn above the app's window and would
    /// otherwise cover the drawer.
    var onCoverChange: ((Bool) -> Void)?
    /// Builds the menu a swipe from the left edge opens. Without it the swipe
    /// does nothing.
    var makeMenu: (() -> UIViewController?)?
    /// Builds the filter a swipe from the right edge opens. Without it the
    /// swipe does nothing.
    var makeFilter: (() -> UIViewController?)?
    /// Whether a swipe from the right edge may open the filter now. The home
    /// screen answers true only while the board page shows.
    var filterEdgeSwipeAllowed: (() -> Bool)?

    /// The swipe in from the left edge that opens the menu. Only a swipe that
    /// starts at the edge: one that starts further in still moves whatever is
    /// under it, such as the pager between an agent's board and chat. Not
    /// private, so tests can check how it is wired.
    ///
    /// A plain drag that takes only touches starting in the edge strip, not a
    /// `UIScreenEdgePanGestureRecognizer`: on the home screen that one fails
    /// as soon as a touch begins, even one at x = 1, while the navigation
    /// stack's own back swipe recognizes the same drag.
    let menuEdgeSwipe = UIPanGestureRecognizer()
    /// The swipe in from the right edge that opens the filter, made the same
    /// way as the menu's.
    let filterEdgeSwipe = UIPanGestureRecognizer()
    /// How far in from either edge a touch may start and still open a drawer:
    /// about a fingertip.
    static let edgeWidth: CGFloat = 20
    /// The side whose edge swipe opened the drawer on screen, while the drawer
    /// still follows that swipe.
    private var edgeSwipeSide: Side?

    private weak var host: (any HomeDrawerHost)?
    private var content: UIViewController?
    private var side: Side = .leading
    /// The layer holding the open drawer under the card, and the shade on it.
    private var drawerLayer: UIView?
    private var shade: UIView?
    /// The picture of the screen that slides aside. Not private, so tests can
    /// check where it stands.
    private(set) var cardStandIn: UIView?
    private var cardShadow: UIView?
    /// Over the strip of the card the filter leaves in view: a tap there
    /// closes the filter, and a drag there slides the card back. Not private,
    /// so tests can tap it.
    private(set) var cardCatcher: UIView?

    init(host: any HomeDrawerHost) {
        self.host = host
        super.init()
        for swipe in [menuEdgeSwipe, filterEdgeSwipe] {
            swipe.maximumNumberOfTouches = 1
            swipe.delegate = self
            swipe.addTarget(self, action: #selector(edgeSwiped(_:)))
            host.view.addGestureRecognizer(swipe)
        }
    }

    var isPresenting: Bool { drawerLayer != nil }

    func present(_ controller: UIViewController, from side: Side) {
        guard let host, !isPresenting else { return }
        onCoverChange?(true)
        install(controller, side: side, over: host, animated: true)
    }

    /// Closes the open drawer. `afterChange` says the screen under it has just
    /// changed, as it does when the menu switches the screen to another
    /// section: the picture that slides back is then drawn from the screen as
    /// it is now, rather than as it was when the drawer opened.
    func dismiss(afterChange: Bool = false) {
        guard let host, let layer = drawerLayer, let content else { return }
        let slide = installStandIn(over: host, afterScreenUpdates: afterChange)
        let card = host.drawerCard
        let picture = cardStandIn
        let shadow = cardShadow
        let catcher = cardCatcher
        catcher?.isUserInteractionEnabled = false
        let close = {
            if slide { self.apply(progress: 0) }
            self.drawerLayer = nil
            self.shade = nil
            self.cardShadow = nil
            self.cardStandIn = nil
            self.cardCatcher = nil
            self.content = nil
        }
        let finish = { [weak self] in
            content.willMove(toParent: nil)
            content.view.removeFromSuperview()
            content.removeFromParent()
            layer.removeFromSuperview()
            shadow?.removeFromSuperview()
            picture?.removeFromSuperview()
            catcher?.removeFromSuperview()
            // A drawer opened while this one was closing still covers the
            // screen, so only the last closing reports it uncovered.
            guard let self, !self.isPresenting else { return }
            card.accessibilityElementsHidden = false
            if card.window != nil { UIAccessibility.post(notification: .screenChanged, argument: nil) }
            self.onCoverChange?(false)
        }
        if slide {
            UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 1,
                           initialSpringVelocity: 0, options: [.beginFromCurrentState],
                           animations: close) { _ in finish() }
        } else {
            close()
            finish()
        }
    }

    // MARK: Opening and closing

    /// Sets up `controller` under the screen on `side`. Animated, it slides
    /// open by itself; otherwise it stays closed, for a swipe to slide open.
    private func install(
        _ controller: UIViewController, side: Side, over host: any HomeDrawerHost, animated: Bool
    ) {
        self.side = side
        content = controller
        (controller as? ClosableDrawer)?.requestClose = { [weak self] in self?.dismiss() }
        let bounds = host.view.bounds
        let layer = UIView(frame: bounds)
        host.addChild(controller)
        switch side {
        case .leading:
            controller.view.frame = layer.bounds
        case .trailing:
            let width = Self.filterWidth(for: bounds)
            controller.view.frame = CGRect(
                x: bounds.width - width, y: 0, width: width, height: bounds.height)
        }
        layer.backgroundColor = controller.view.backgroundColor
        layer.addSubview(controller.view)
        controller.didMove(toParent: host)

        let shade = UIView(frame: layer.bounds)
        shade.backgroundColor = .black
        shade.isUserInteractionEnabled = false
        layer.addSubview(shade)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(drawerPanned(_:)))
        pan.delegate = self
        layer.addGestureRecognizer(pan)
        // A sideways drag closes the drawer instead of moving its list.
        controller.view.layoutIfNeeded()
        for list in Self.scrollViews(in: controller.view) {
            list.panGestureRecognizer.require(toFail: pan)
        }
        host.view.insertSubview(layer, aboveSubview: host.drawerCard)
        // VoiceOver reads only the drawer while it is open: the screen under
        // it stays in place, and would otherwise still be read.
        layer.accessibilityViewIsModal = true
        host.drawerCard.accessibilityElementsHidden = true
        UIAccessibility.post(notification: .screenChanged, argument: controller.view)

        let shadow = UIView(frame: bounds)
        shadow.isUserInteractionEnabled = false
        shadow.layer.shadowColor = UIColor.black.cgColor
        shadow.layer.shadowOpacity = 0.2
        shadow.layer.shadowRadius = 24
        shadow.layer.shadowOffset = .zero
        shadow.layer.shadowPath = UIBezierPath(
            roundedRect: CGRect(origin: .zero, size: bounds.size),
            cornerRadius: Self.cardCornerRadius).cgPath
        host.view.insertSubview(shadow, aboveSubview: layer)

        drawerLayer = layer
        self.shade = shade
        cardShadow = shadow
        installStandIn(over: host)
        if side == .trailing { installCatcher(over: host) }
        apply(progress: 0)
        guard animated else { return }
        UIView.animate(
            withDuration: 0.42, delay: 0, usingSpringWithDamping: 1,
            initialSpringVelocity: 0, options: [.allowUserInteraction]
        ) {
            self.apply(progress: 1)
        }
    }

    /// Every scroll view in `view`'s tree.
    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }

    /// Puts a fresh picture of the screen where the card stands, since the
    /// screen may have changed while the drawer was open. `afterScreenUpdates`
    /// draws changes made in this same turn too, at the cost of a render.
    @discardableResult
    private func installStandIn(over host: any HomeDrawerHost, afterScreenUpdates: Bool = false) -> Bool {
        // A pushed page can close the menu before popping back to Home.
        // Snapshotting a detached card moves its child controllers' views
        // into a temporary window without their parent. UIKit rejects that.
        let card = host.drawerCard
        guard let window = card.window else { return false }
        let picture: UIView
        if !afterScreenUpdates, let current = card.snapshotView(afterScreenUpdates: false) {
            picture = current
        } else {
            // An attached card may not have drawn its first frame yet.
            // Ask UIKit to render it before taking a fresh snapshot.
            host.view.layoutIfNeeded()
            guard card.window === window,
                  let fresh = card.snapshotView(afterScreenUpdates: true) else { return false }
            picture = fresh
        }
        picture.frame = host.view.bounds
        picture.layer.cornerRadius = Self.cardCornerRadius
        picture.layer.cornerCurve = .continuous
        picture.layer.masksToBounds = true
        picture.isUserInteractionEnabled = false
        if let old = cardStandIn {
            // Where the old picture is on screen, which mid-slide differs from
            // where it is headed.
            picture.transform = old.layer.presentation()?.affineTransform() ?? old.transform
            host.view.insertSubview(picture, aboveSubview: old)
            old.removeFromSuperview()
        } else if let cardShadow {
            host.view.insertSubview(picture, aboveSubview: cardShadow)
        }
        cardStandIn = picture
        return true
    }

    /// Covers the strip of the card left in view beside the open filter.
    private func installCatcher(over host: any HomeDrawerHost) {
        let bounds = host.view.bounds
        let catcher = UIView(frame: CGRect(
            x: 0, y: 0, width: bounds.width - Self.filterWidth(for: bounds), height: bounds.height))
        catcher.backgroundColor = .clear
        catcher.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(catcherTapped)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(drawerPanned(_:)))
        pan.delegate = self
        catcher.addGestureRecognizer(pan)
        host.view.addSubview(catcher)
        cardCatcher = catcher
    }

    @objc private func catcherTapped() { dismiss() }

    private func apply(progress: CGFloat) {
        guard let host, let content else { return }
        let bounds = host.view.bounds
        let pose = switch side {
        case .leading: Self.menuPose(progress: progress, width: bounds.width)
        case .trailing: Self.filterPose(progress: progress, filterWidth: Self.filterWidth(for: bounds))
        }
        let move = CGAffineTransform(translationX: pose.cardOffset, y: 0)
        cardStandIn?.transform = move
        cardShadow?.transform = move
        content.view.transform = CGAffineTransform(scaleX: pose.menuScale, y: pose.menuScale)
        shade?.alpha = pose.shadeAlpha
    }

    private func settleOpen() {
        UIView.animate(
            withDuration: 0.3, delay: 0, usingSpringWithDamping: 1,
            initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.apply(progress: 1)
        }
    }

    /// How far open a drawer is while a drag of `translation` points slides
    /// its card back: the menu closes with a drag to the left, the filter with
    /// a drag to the right.
    static func closingProgress(side: Side, translation: CGFloat, bounds: CGRect) -> CGFloat {
        let progress = switch side {
        case .leading: 1 + translation / max(bounds.width, 1)
        case .trailing: 1 - translation / max(filterWidth(for: bounds), 1)
        }
        return min(max(progress, 0), 1)
    }

    /// Whether letting go of that drag closes the drawer: a flick toward the
    /// card's place, or a release past halfway that isn't a flick back open.
    static func closingDragCloses(side: Side, progress: CGFloat, velocity: CGFloat) -> Bool {
        let towardClosed = side == .leading ? -velocity : velocity
        return towardClosed > 300 || (progress < 0.5 && towardClosed > -300)
    }

    @objc private func drawerPanned(_ pan: UIPanGestureRecognizer) {
        guard let host, drawerLayer != nil else { return }
        let progress = Self.closingProgress(
            side: side, translation: pan.translation(in: host.view).x, bounds: host.view.bounds)
        switch pan.state {
        case .began:
            installStandIn(over: host)
        case .changed:
            apply(progress: progress)
        case .ended:
            let velocity = pan.velocity(in: host.view).x
            if Self.closingDragCloses(side: side, progress: progress, velocity: velocity) {
                dismiss()
            } else {
                settleOpen()
            }
        case .cancelled, .failed:
            settleOpen()
        default:
            break
        }
    }

    // MARK: Opening by edge swipe

    /// Where an edge swipe is in its life.
    enum EdgeSwipePhase { case began, changed, ended, cancelled }

    /// How far open the menu is for a swipe `translation` points in from the
    /// left edge. The card's leading edge stays under the finger: the card
    /// moves exactly as far as the finger has, never further.
    static func edgeSwipeProgress(translation: CGFloat, width: CGFloat) -> CGFloat {
        min(max(translation / max(width + cardShadowReach, 1), 0), 1)
    }

    /// Whether letting go of a menu edge swipe opens the menu: a flick to the
    /// right, or a release past halfway that isn't a flick back to the left.
    static func edgeSwipeOpens(progress: CGFloat, velocity: CGFloat) -> Bool {
        velocity > 300 || (progress > 0.5 && velocity > -300)
    }

    /// Whether the menu's edge swipe takes a touch that starts at `point`, in
    /// the home screen's coordinates: only one at the left edge, while no
    /// drawer is open and there is a menu to open.
    func takesEdgeTouch(at point: CGPoint) -> Bool {
        !isPresenting && makeMenu != nil && point.x <= Self.edgeWidth
    }

    /// Whether a drag that started at the left edge is a menu edge swipe: one
    /// that goes mostly right. A vertical scroll that happens to start at the
    /// edge still scrolls.
    static func edgeSwipeBegins(velocity: CGPoint) -> Bool {
        velocity.x > 0 && abs(velocity.x) > abs(velocity.y)
    }

    /// How far open the filter is for a swipe `translation` points in from the
    /// right edge (negative, as the finger moves left). The card's trailing
    /// edge stays under the finger until the filter is fully open.
    static func filterEdgeSwipeProgress(translation: CGFloat, filterWidth: CGFloat) -> CGFloat {
        min(max(-translation / max(filterWidth, 1), 0), 1)
    }

    /// Whether letting go of a filter edge swipe opens the filter: a flick to
    /// the left, or a release past halfway that isn't a flick back to the right.
    static func filterEdgeSwipeOpens(progress: CGFloat, velocity: CGFloat) -> Bool {
        velocity < -300 || (progress > 0.5 && velocity < 300)
    }

    /// Whether the filter's edge swipe takes a touch that starts at `point`:
    /// only one at the right edge, while no drawer is open, there is a filter
    /// to open, and the home screen allows it.
    func takesFilterEdgeTouch(at point: CGPoint) -> Bool {
        guard let host, !isPresenting, makeFilter != nil,
              filterEdgeSwipeAllowed?() == true
        else { return false }
        return point.x >= host.view.bounds.width - Self.edgeWidth
    }

    /// Whether a drag that started at the right edge is a filter edge swipe:
    /// one that goes mostly left.
    static func filterEdgeSwipeBegins(velocity: CGPoint) -> Bool {
        velocity.x < 0 && abs(velocity.x) > abs(velocity.y)
    }

    @objc private func edgeSwiped(_ swipe: UIPanGestureRecognizer) {
        guard let host else { return }
        let phase: EdgeSwipePhase
        switch swipe.state {
        case .began: phase = .began
        case .changed: phase = .changed
        case .ended: phase = .ended
        case .cancelled, .failed: phase = .cancelled
        default: return
        }
        let translation = swipe.translation(in: host.view).x
        let velocity = swipe.velocity(in: host.view).x
        if swipe === menuEdgeSwipe {
            followMenuEdgeSwipe(phase, translation: translation, velocity: velocity)
        } else {
            followFilterEdgeSwipe(phase, translation: translation, velocity: velocity)
        }
    }

    /// Moves the menu with a swipe from the left edge. Not private, so tests
    /// can drive a swipe point by point.
    func followMenuEdgeSwipe(_ phase: EdgeSwipePhase, translation: CGFloat, velocity: CGFloat) {
        guard let host else { return }
        let progress = Self.edgeSwipeProgress(
            translation: translation, width: host.view.bounds.width)
        follow(.leading, phase, progress: progress) {
            Self.edgeSwipeOpens(progress: $0, velocity: velocity)
        }
    }

    /// Moves the filter with a swipe from the right edge. Not private, so
    /// tests can drive a swipe point by point.
    func followFilterEdgeSwipe(_ phase: EdgeSwipePhase, translation: CGFloat, velocity: CGFloat) {
        guard let host else { return }
        let progress = Self.filterEdgeSwipeProgress(
            translation: translation, filterWidth: Self.filterWidth(for: host.view.bounds))
        follow(.trailing, phase, progress: progress) {
            Self.filterEdgeSwipeOpens(progress: $0, velocity: velocity)
        }
    }

    private func follow(
        _ side: Side, _ phase: EdgeSwipePhase, progress: CGFloat, opens: (CGFloat) -> Bool
    ) {
        guard let host else { return }
        if phase == .began {
            let drawer = side == .leading ? makeMenu?() : makeFilter?()
            guard !isPresenting, let drawer else { return }
            onCoverChange?(true)
            install(drawer, side: side, over: host, animated: false)
            edgeSwipeSide = side
        }
        guard edgeSwipeSide == side, drawerLayer != nil else { return }
        switch phase {
        case .began, .changed:
            apply(progress: progress)
        case .ended:
            edgeSwipeSide = nil
            if opens(progress) { settleOpen() } else { dismiss() }
        case .cancelled:
            edgeSwipeSide = nil
            dismiss()
        }
    }

    // MARK: Gesture rules

    /// Each edge swipe takes only touches that start at its own edge, while it
    /// may open its drawer. A touch it doesn't take leaves it out of that
    /// touch's gestures entirely, so nothing waits on it.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gesture === menuEdgeSwipe || gesture === filterEdgeSwipe else { return true }
        guard let host else { return false }
        let point = touch.location(in: host.view)
        return gesture === menuEdgeSwipe ? takesEdgeTouch(at: point) : takesFilterEdgeTouch(at: point)
    }

    /// An edge swipe begins only in its drawer's direction. A drag on an open
    /// drawer, or on the strip of card beside the filter, begins only toward
    /// closing: left for the menu, right for the filter.
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: pan.view)
        if gesture === menuEdgeSwipe {
            return !isPresenting && makeMenu != nil && Self.edgeSwipeBegins(velocity: velocity)
        }
        if gesture === filterEdgeSwipe {
            return !isPresenting && makeFilter != nil && filterEdgeSwipeAllowed?() == true
                && Self.filterEdgeSwipeBegins(velocity: velocity)
        }
        let towardClosed = side == .leading ? -velocity.x : velocity.x
        return towardClosed > 0 && abs(velocity.x) > abs(velocity.y)
    }

    /// Every other drag on the home screen waits for an edge swipe to fail
    /// first, so a touch that starts at an edge opens the drawer instead of
    /// also scrolling the page or the dock under it. A touch that starts away
    /// from the edges never reaches the edge swipes, so nothing waits on them.
    func gestureRecognizer(
        _ gesture: UIGestureRecognizer,
        shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        guard gesture === menuEdgeSwipe || gesture === filterEdgeSwipe,
              other !== menuEdgeSwipe, other !== filterEdgeSwipe,
              other is UIPanGestureRecognizer, let host,
              let view = other.view
        else { return false }
        return view.isDescendant(of: host.view)
    }
}

/// The burger menu, reached from the home screen. It chooses what the screen
/// shows: Fonsos, with the dock along the bottom to move between
/// them, and sections such as Rooms, Flows and Computers. The one shown now is
/// marked. What waits on the reader is behind the title row's bell instead. At
/// the bottom are the account this phone is signed in to and the gear that
/// opens Settings. Open, it fills the screen under the app's name and a close
/// button.
final class MenuDrawerViewController: UIViewController, UITableViewDataSource,
    UITableViewDelegate, ClosableDrawer {
    /// Where a menu row, or the gear, goes.
    ///
    /// Workspaces are planned and have no screen yet, so they have no row: a
    /// row that answers a tap with nothing reads as a broken app.
    enum Destination: Hashable, CaseIterable {
        /// The agents, each with its board and chat.
        case alfonsos
        case rooms
        case computers
        case flows
        case catalog
        case signIns
        case quotas
        case budgets
        case permissions
        /// Opened by the gear at the bottom, over the open menu.
        case settings

        /// The section of the home screen this destination shows, if it is
        /// one.
        var section: HomeSection? {
            switch self {
            case .alfonsos: .alfonsos
            case .rooms: .rooms
            case .computers: .computers
            case .flows: .flows
            case .catalog: nil
            case .signIns: nil
            case .quotas: .quotas
            case .budgets: nil
            case .permissions: nil
            case .settings: nil
            }
        }
    }

    struct Entry {
        var title: String
        var systemImage: String
        var destination: Destination
    }

    var onSelect: ((Destination) -> Void)?
    private var onHire: (() -> Void)?

    /// Gives the Fonsos row a plus that opens the page for a new Fonso.
    func offerHiring(_ open: @escaping () -> Void) {
        onHire = open
        tableView.reloadData()
    }
    /// Closes the menu. `HomeDrawerPresenter` sets it when it presents the
    /// menu.
    var requestClose: (() -> Void)?

    /// The rows. Not private, so tests can read them.
    let tableView = UITableView(frame: .zero, style: .plain)
    /// The app's name and the close button, above the rows rather than in the
    /// list's own header, which VoiceOver met twice.
    private let header = UIView()
    private var headerHeight: CGFloat = 84
    /// The account and the gear, under the rows. Not private, so tests can
    /// read the account and press the gear.
    let footer = UIView()
    let accountLabel = UILabel()
    let settingsButton = UIButton(configuration: .glass())
    private let accountBadge = UILabel()
    private static let footerHeight: CGFloat = 72

    private let entries: [Entry]
    /// The section the screen shows now, marked in the list.
    private let current: HomeSection
    /// The email of the account this phone is signed in to. Nil hides the
    /// account and leaves only the gear: the phone may not know it yet, and
    /// the account's internal id would mean nothing to the reader.
    private var account: String?

    init(current: HomeSection = .alfonsos, account: String? = nil, pages: Set<Destination> = Set(Destination.allCases)) {
        entries = [
            Entry(title: String(localized: .Home.menuFonsos), systemImage: "person.2", destination: .alfonsos),
            Entry(title: String(localized: .Home.menuRooms), systemImage: "number", destination: .rooms),
            Entry(title: String(localized: .Home.menuFlows), systemImage: "flowchart", destination: .flows),
            Entry(title: String(localized: .Home.menuCatalog), systemImage: "shippingbox", destination: .catalog),
            Entry(title: String(localized: .Home.menuComputers), systemImage: "desktopcomputer", destination: .computers),
            Entry(title: SignInsWords.title, systemImage: "key", destination: .signIns),
            Entry(title: String(localized: .Home.menuQuotas), systemImage: "gauge.with.dots.needle.50percent", destination: .quotas),
            Entry(title: String(localized: .Home.menuBudgets), systemImage: "wallet.bifold", destination: .budgets),
            Entry(title: String(localized: .Home.menuPermissions), systemImage: "checkmark.shield", destination: .permissions),
        ].filter { pages.contains($0.destination) }
        self.current = current
        self.account = account.flatMap { $0.isEmpty ? nil : $0 }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Self.paper
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "entry")
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.alwaysBounceVertical = false
        // Placed from the window's insets instead, in viewDidLayoutSubviews.
        tableView.contentInsetAdjustmentBehavior = .never
        buildHeader()
        buildFooter()
        view.addSubview(header)
        view.addSubview(tableView)
        view.addSubview(footer)
    }

    /// Clears the status bar, a notice strip below it and the home indicator,
    /// using the safe area of the window's root page: `AppWindow` adds the
    /// strip's room there. This view's own safe area moves while the presenter
    /// scales it during the slide, which would shift the menu as it moves.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let insets = view.window?.rootViewController?.viewIfLoaded?.safeAreaInsets ?? .zero
        let width = view.bounds.width
        header.frame = CGRect(x: 0, y: insets.top, width: width, height: headerHeight)
        let footerTop = view.bounds.height - insets.bottom - Self.footerHeight
        footer.frame = CGRect(x: 0, y: footerTop, width: width, height: Self.footerHeight)
        let listTop = insets.top + headerHeight
        tableView.setFrameKeepingBounce(CGRect(x: 0, y: listTop, width: width, height: max(0, footerTop - listTop)))
    }

    /// The logo with its name, and the button that closes the menu.
    private func buildHeader() {
        let logo = UIImage(named: "AlfonsoWordmark")
        let title = UIImageView(image: logo)
        title.contentMode = .scaleAspectFit
        title.isAccessibilityElement = true
        title.accessibilityLabel = "Alfonso"
        title.accessibilityTraits = .header
        // The logo stands for text, so it grows with the text size.
        let size = logo?.size ?? CGSize(width: 1, height: 1)
        let height = UIFontMetrics(forTextStyle: .title1).scaledValue(for: size.height)
        let titleHeight = title.heightAnchor.constraint(equalToConstant: height)
        // The close button keeps its place; a very large logo shrinks instead.
        titleHeight.priority = .defaultHigh

        let close = UIButton(configuration: .glassCircle(
            symbol: "xmark", pointSize: 16, weight: .semibold, foreground: Self.ink))
        close.accessibilityLabel = String(localized: .Home.menuClose)
        close.accessibilityIdentifier = "menu.close"
        close.addAction(UIAction { [weak self] _ in self?.requestClose?() }, for: .touchUpInside)

        headerHeight = max(84, height + 40)
        // Started at a phone's width; layout sets the real width.
        header.frame = CGRect(x: 0, y: 0, width: 390, height: headerHeight)
        for view in [title, close] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 26),
            title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            titleHeight,
            title.widthAnchor.constraint(equalTo: title.heightAnchor, multiplier: size.width / size.height),
            title.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -12),
            close.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            close.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 48),
            close.heightAnchor.constraint(equalToConstant: 48),
        ])
    }

    /// Shows `email` as the account, or hides the account for nil. The menu
    /// opens with the email stored on the phone and is told here when the
    /// account service answers with a different one.
    func setAccount(_ email: String?) {
        let email = email.flatMap { $0.isEmpty ? nil : $0 }
        guard email != account else { return }
        account = email
        applyAccount()
    }

    private func applyAccount() {
        accountBadge.text = account.map { String($0.prefix(1)).uppercased() }
        accountLabel.text = account
        accountLabel.accessibilityLabel = account.map { String(localized: .Home.menuSignedIn(account: $0)) }
        accountBadge.isHidden = account == nil
        accountLabel.isHidden = account == nil
    }

    /// The account on the left, as its first letter in a round badge and its
    /// email, and the gear that opens Settings on the right.
    private func buildFooter() {
        accountBadge.font = Self.rounded(15, .bold)
        accountBadge.textColor = Self.amber
        accountBadge.textAlignment = .center
        accountBadge.backgroundColor = Self.amberWash
        accountBadge.layer.cornerRadius = 17
        accountBadge.clipsToBounds = true
        accountBadge.isAccessibilityElement = false

        accountLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: Self.rounded(15, .medium))
        accountLabel.textColor = Self.ink
        // An email keeps both its start and its domain when it doesn't fit.
        accountLabel.lineBreakMode = .byTruncatingMiddle
        applyAccount()

        settingsButton.configuration = .glassCircle(
            symbol: "gearshape", pointSize: 18, weight: .regular, foreground: Self.ink)
        settingsButton.accessibilityLabel = String(localized: .Home.menuSettings)
        settingsButton.accessibilityIdentifier = "menu.settings"
        settingsButton.addAction(UIAction { [weak self] _ in self?.onSelect?(.settings) }, for: .touchUpInside)

        for view in [accountBadge, accountLabel, settingsButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(view)
        }
        NSLayoutConstraint.activate([
            accountBadge.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 24),
            accountBadge.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            accountBadge.widthAnchor.constraint(equalToConstant: 34),
            accountBadge.heightAnchor.constraint(equalToConstant: 34),
            accountLabel.leadingAnchor.constraint(equalTo: accountBadge.trailingAnchor, constant: 12),
            accountLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            accountLabel.trailingAnchor.constraint(lessThanOrEqualTo: settingsButton.leadingAnchor, constant: -12),
            settingsButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -16),
            settingsButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            settingsButton.widthAnchor.constraint(equalToConstant: 48),
            settingsButton.heightAnchor.constraint(equalToConstant: 48),
        ])
    }

    override func accessibilityPerformEscape() -> Bool {
        requestClose?()
        return true
    }

    func numberOfSections(in tableView: UITableView) -> Int { 1 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        entries.count
    }

    /// Whether `entry` is the section the screen shows now.
    private func isCurrent(_ entry: Entry) -> Bool {
        entry.destination.section == current
    }

    func tableView(
        _ tableView: UITableView, cellForRowAt indexPath: IndexPath
    ) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: indexPath)
        let entry = entries[indexPath.row]
        let current = isCurrent(entry)
        var config = cell.defaultContentConfiguration()
        config.text = entry.title
        config.textProperties.font = UIFontMetrics(forTextStyle: .body)
            .scaledFont(for: Self.rounded(18, current ? .semibold : .regular))
        config.textProperties.color = Self.ink
        config.image = UIImage(systemName: entry.systemImage)
        config.imageProperties.preferredSymbolConfiguration =
            UIImage.SymbolConfiguration(pointSize: 19, weight: current ? .semibold : .regular)
        config.imageProperties.tintColor = Self.ink
        config.imageProperties.reservedLayoutSize = CGSize(width: 28, height: 0)
        config.imageToTextPadding = 18
        config.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: 15, leading: 28, bottom: 15, trailing: 28)
        cell.contentConfiguration = config
        cell.backgroundColor = .clear
        // Let the configuration draw the highlight without UIKit's full-width selection fill.
        cell.selectionStyle = .none
        // The section shown now and a pressed row each sit on a rounded band.
        cell.configurationUpdateHandler = { cell, state in
            var background = UIBackgroundConfiguration.clear()
            background.cornerRadius = 25
            background.backgroundInsets = NSDirectionalEdgeInsets(
                top: 2, leading: 12, bottom: 2, trailing: 12)
            if state.isHighlighted || state.isSelected {
                background.backgroundColor = Self.ink.withAlphaComponent(0.1)
            } else if current {
                background.backgroundColor = Self.ink.withAlphaComponent(0.06)
            }
            cell.backgroundConfiguration = background
        }
        cell.accessibilityTraits = current ? [.button, .selected] : [.button]
        cell.accessoryView = onHire != nil && entry.destination == .alfonsos ? hireButton : nil
        return cell
    }

    /// Stands under the close button and above the gear.
    private lazy var hireButton: UIButton = {
        var look = UIButton.Configuration.plain()
        look.image = UIImage(systemName: "plus")
        look.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        look.baseForegroundColor = Self.ink
        // The table keeps an accessory 20 points from its edge, and the round buttons are 16 from it.
        look.contentInsets = .init(top: 0, leading: 8, bottom: 0, trailing: 0)
        let button = UIButton(configuration: look)
        button.frame.size = CGSize(width: 48, height: 48)
        button.accessibilityLabel = String(localized: .Home.menuHire)
        button.accessibilityIdentifier = "menu.hire"
        button.addAction(UIAction { [weak self] _ in self?.onHire?() }, for: .touchUpInside)
        return button
    }()

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        onSelect?(entries[indexPath.row].destination)
    }

    /// The agent page's paper, ink and amber, so the menu reads as part of
    /// the same place, in either appearance.
    private static let paper = AgentPagePalette.UIColors.paper
    private static let ink = AgentPagePalette.UIColors.ink
    private static let amber = AgentPagePalette.UIColors.amber
    private static let amberWash = AgentPagePalette.UIColors.amberWash

    /// The rounded system face the app uses for its own labels.
    private static func rounded(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(.rounded)
            .map { UIFont(descriptor: $0, size: size) } ?? base
    }
}
