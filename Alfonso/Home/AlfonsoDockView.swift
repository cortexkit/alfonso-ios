import UIKit

/// One avatar's worth of dock state.
struct DockItem: Equatable {
    var agentID: String
    var displayName: String
    /// Rendered creature raster, or nil while the genome is still arriving —
    /// a nil face draws as a neutral filled circle rather than a broken image.
    var avatar: UIImage?
    /// Asks and consent cards waiting on the reader. The badge shows only
    /// these: an agent that is merely busy or blocked on something else gets
    /// no mark, so a badge always means "this one needs you".
    var waitingCount: Int
    /// Whether one of them stops the agent until it is answered.
    var isBlocking: Bool
    var quietMark: QuietMark? = nil
    var chatStartLine: String? = nil

    var needsAttention: Bool { waitingCount > 0 }
    var spokenName: String { chatStartLine.map { "\(displayName), \($0)" } ?? displayName }
    /// What VoiceOver reads for this agent, on the strip and in the list: the name, and what waits on the reader.
    var spokenWaiting: String {
        !needsAttention ? spokenName
            : isBlocking ? String(localized: .Home.dockWaitingBlocking(name: spokenName, count: waitingCount))
            : String(localized: .Home.dockWaiting(name: spokenName, count: waitingCount))
    }
}

@MainActor
protocol AlfonsoDockViewDelegate: AnyObject {
    /// The lens is on a new agent: under a dragging finger as it passes over
    /// each avatar, and as a flick's momentum carries the lens over each one;
    /// for a strip moved by code, the agent it moves to, at once. Cheap
    /// reactions only (titles, boards already drawn); anything heavy waits
    /// for the settle.
    func dock(_ dock: AlfonsoDockView, didFocus agentID: String)
    /// The strip came fully to rest on the focused agent. Heavy reactions
    /// (page mounting) belong here, off the animation's frames.
    func dockDidSettle(_ dock: AlfonsoDockView)
    /// A finger started dragging the strip again: work deferred until the
    /// strip rests should wait for the new rest.
    func dockWillBeginDragging(_ dock: AlfonsoDockView)
    /// Double-tap anywhere on the strip: jump home to the main Alfonso.
    func dockDidRequestMainAlfonso(_ dock: AlfonsoDockView)
    /// The strip was pulled up far enough to let go of the glass: every agent goes to its row in the list.
    func dockDidPullOpen(_ dock: AlfonsoDockView)
}

/// The fleet strip at the bottom of the home surface.
///
/// A plain scroll view rather than a collection view: the lens transform is a
/// function of continuous scroll offset evaluated for EVERY visible item on
/// every frame, which is exactly the access pattern cell recycling makes
/// awkward and a flat view array makes trivial. Fleet size is bounded (tens of
/// agents, one small layer each), so recycling buys nothing here.
final class AlfonsoDockView: UIView, UIScrollViewDelegate {

    static let itemWidth: CGFloat = 52
    static let restingDiameter: CGFloat = 44
    /// How opaque the strip's glass is drawn.
    static let stripOpacity: CGFloat = 0.85

    weak var delegate: AlfonsoDockViewDelegate?

    private let scrollView = UIScrollView()
    private var itemViews: [DockItemView] = []
    private var items: [DockItem] = []
    private var focusedIndex: Int = 0
    /// Focus is expressed as a content offset, which depends on bounds — and
    /// items usually arrive before the first layout pass, when bounds are
    /// zero. Remembering the width the offset was computed against lets
    /// layout re-center the focused avatar the moment real bounds exist.
    private var lastFocusLayoutWidth: CGFloat = 0

    /// The strip's material: Liquid Glass in two shapes iOS draws itself, a
    /// capsule band along the strip and a round lens standing out of it at
    /// the centre, which the container merges into one surface.
    /// Glass draws its rim, its bending of the page behind and its shadow
    /// along the edge of its own shape, so the outline has to be that shape:
    /// a mask that cuts a larger pane of glass down to an outline keeps only
    /// the pane's blurred inside, which reads as frosted plastic.
    private let glass = UIVisualEffectView(effect: UIGlassContainerEffect())
    private let glassBand = UIVisualEffectView(effect: UIGlassEffect())
    private let glassLens = UIVisualEffectView(effect: UIGlassEffect())
    /// The band while a pull bends it. Glass takes only rounded rectangles for a shape, so the bent band is a row of short capsules,
    /// each turned along the curve. Drawn as one surface, they have the outline of one bent capsule. They stand in for the band only
    /// while it's bent.
    private let glassLinks = (0..<14).map { _ in UIVisualEffectView(effect: UIGlassEffect()) }
    /// Clips the avatars to the glass's outline, so creatures cannot spill
    /// past the band's ends onto the display corners, and fades them out over
    /// the band's last stretch at each end (`edgeFadeStops`), finishing before
    /// the band's rounded end could cut through a creature or its badge. A
    /// separate layer because the scroll view's coordinate space moves with
    /// its content.
    private let contentMask = CAGradientLayer()
    private let contentOutline = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        for piece in [glassBand] + glassLinks + [glassLens] {
            piece.cornerConfiguration = .capsule()
            glass.contentView.addSubview(piece)
        }
        for link in glassLinks { link.isHidden = true }
        addSubview(glass)
        // A little see-through, so the page shows faintly behind the strip.
        // Regular glass over a light page lets almost none of it through, and
        // the other style, clear, lets it through almost untouched but warps
        // text badly, so regular glass is drawn slightly translucent instead.
        glass.alpha = Self.stripOpacity
        // Only a mask's alpha counts. The gradient is clear near the band's
        // ends and opaque between, and its own mask, the outline's shape,
        // cuts it to the glass.
        contentOutline.fillColor = UIColor.black.cgColor
        contentMask.mask = contentOutline
        contentMask.startPoint = CGPoint(x: 0, y: 0.5)
        contentMask.endPoint = CGPoint(x: 1, y: 0.5)
        contentMask.colors = Self.edgeColors(faded: true)
        scrollView.layer.mask = contentMask
        scrollView.showsHorizontalScrollIndicator = false
        // A flick carries the strip as far as it would carry any scroll view;
        // only the resting point is snapped, in `restingIndex`.
        scrollView.decelerationRate = Self.decelerationRate
        scrollView.delegate = self
        scrollView.clipsToBounds = false
        addSubview(scrollView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(didDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)

        pull.addTarget(self, action: #selector(pulled(_:)))
        pull.delegate = self
        addGestureRecognizer(pull)
        // Whether a drag goes up is known as soon as it moves, so the strip waits for nothing it would feel.
        scrollView.panGestureRecognizer.require(toFail: pull)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: content

    /// A refresh that arrives while a finger owns the strip. Applying it
    /// immediately would rebuild the views and re-center the offset mid-gesture
    /// — a visible jump — so it waits here until the scroll comes to rest.
    private var pendingItems: (items: [DockItem], focusedID: String?)?

    /// Replaces the strip's content, keeping focus on the same agent when it
    /// survives the update. The caller re-arranges at quiet moments only; this
    /// view never reorders on its own.
    func setItems(_ newItems: [DockItem], focusedID: String?) {
        if scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating || lift > 0 {
            pendingItems = (newItems, focusedID)
            return
        }
        // Polls mostly serve identical content; an unchanged strip must not
        // rebuild views or touch the offset at all.
        guard newItems != items else { return }
        applyItems(newItems, focusedID: focusedID)
    }

    private func applyItems(_ newItems: [DockItem], focusedID: String?) {
        // A new pose or badge belongs to the existing slot, not a new view.
        // Replace the strip only when its order or placeholder shapes change.
        if newItems.count == items.count, zip(newItems, items).allSatisfy({ next, old in
            next.agentID == old.agentID && (next.avatar == nil) == (old.avatar == nil)
        }) {
            for index in newItems.indices where newItems[index] != items[index] {
                let view = itemViews[index]
                if view.update(from: items[index], to: newItems[index]) {
                    let scale = view.transform.a
                    view.placeBadge(offset: Self.badgeOffset(scale: scale, badgeSize: view.badgeSize), itemScale: scale)
                }
            }
            items = newItems
            let nextFocus = newItems.firstIndex { $0.agentID == focusedID } ?? 0
            if nextFocus != focusedIndex { focus(index: nextFocus, animated: false, notify: false) }
            return
        }
        items = newItems
        for view in itemViews { view.removeFromSuperview() }
        itemViews = newItems.enumerated().map { index, item in
            let view = DockItemView(item: item)
            view.showsFace = showsFaces
            view.tapHandler = { [weak self] in self?.focus(index: index, animated: true, notify: true) }
            view.listHandler = { [weak self] in
                guard let self else { return }
                self.delegate?.dockDidPullOpen(self)
            }
            scrollView.addSubview(view)
            return view
        }
        focusedIndex = newItems.firstIndex { $0.agentID == focusedID } ?? 0
        setNeedsLayout()
        layoutIfNeeded()
        focus(index: focusedIndex, animated: false, notify: false)
    }

    var focusedAgentID: String? {
        items.indices.contains(focusedIndex) ? items[focusedIndex].agentID : nil
    }

    var focusedAvatar: UIImage? {
        items.indices.contains(focusedIndex) ? items[focusedIndex].avatar : nil
    }

    /// The focused avatar's current frame in the coordinate space of `target`,
    /// so the chat transition can lift the creature from exactly where the
    /// lens drew it.
    func focusedAvatarFrame(in target: UIView) -> CGRect? {
        guard itemViews.indices.contains(focusedIndex) else { return nil }
        let view = itemViews[focusedIndex]
        return view.convert(view.faceFrame, to: target)
    }

    /// Hides the focused avatar's own drawing while a hero copy travels; the
    /// rest of the strip is unaffected.
    func setFocusedAvatarHidden(_ hidden: Bool) {
        guard itemViews.indices.contains(focusedIndex) else { return }
        itemViews[focusedIndex].alpha = hidden ? 0 : 1
    }

    // MARK: layout

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutGlass()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if bounds.width > 0 {
            contentMask.locations = Self.edgeFadeStops(in: bounds)
                .map { NSNumber(value: Double($0 / bounds.width)) }
        }
        CATransaction.commit()
        scrollView.setFrameKeepingBounce(bounds)
        // Half-width gutters let the first and last avatar reach the lens
        // center without the content edge stopping them short.
        let gutter = bounds.width / 2 - Self.itemWidth / 2
        scrollView.contentInset = UIEdgeInsets(top: 0, left: gutter, bottom: 0, right: gutter)
        scrollView.contentSize = CGSize(
            width: CGFloat(items.count) * Self.itemWidth, height: bounds.height)
        if bounds.width != lastFocusLayoutWidth {
            lastFocusLayoutWidth = bounds.width
            focus(index: focusedIndex, animated: false, notify: false)
        }
        applyLens()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        applyLens()
        focusUnderLens()
    }

    /// While a finger drags the strip, and while a flick's momentum carries
    /// it, the agent under the lens becomes the focus as the lens passes over
    /// it, so the page above shows each agent's name, creature and status on
    /// the way rather than only where the strip stops. A strip moved by code,
    /// as a tap on an avatar moves it, is neither, so its page goes straight
    /// to the agent it moves to.
    private func focusUnderLens() {
        let fingerOrMomentum = (scrollView.isTracking && scrollView.isDragging) || scrollView.isDecelerating
        guard fingerOrMomentum else { return }
        focusAgentUnderLens()
    }

    /// Makes the agent under the lens the focus, when it isn't already.
    private func focusAgentUnderLens() {
        guard !items.isEmpty else { return }
        let index = Self.agentUnderLens(
            slotPosition: slotPosition(ofOffset: scrollView.contentOffset.x), count: items.count)
        guard index != focusedIndex else { return }
        focusedIndex = index
        Haptics.play(.selection)
        delegate?.dock(self, didFocus: items[index].agentID)
    }

    /// The avatar nearest the lens centre, given the centre's position in
    /// slots (see `slotPosition(ofOffset:)`).
    static func agentUnderLens(slotPosition: CGFloat, count: Int) -> Int {
        Int(slotPosition.rounded()).clamped(to: 0...(count - 1))
    }

    /// Positions and scales every avatar for the current scroll offset. The
    /// lens lives here: base slot position, plus the magnifier's displacement,
    /// scaled by its curve — all pure functions of offset so a frame never
    /// depends on the previous frame.
    private func applyLens() {
        guard !itemViews.isEmpty else { return }
        let focusX = scrollView.contentOffset.x + bounds.width / 2
        // The mask moves every scroll frame; implicit layer animations would
        // trail the finger.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The scroll view's layer coordinates ride its content offset;
        // re-anchoring the mask to the visible bounds keeps the clip
        // stationary on screen while the creatures move beneath it.
        contentMask.frame = CGRect(x: scrollView.bounds.minX, y: -headroom, width: bounds.width, height: bounds.height + headroom)
        CATransaction.commit()
        for (index, view) in itemViews.enumerated() {
            let slotCenter = CGFloat(index) * Self.itemWidth + Self.itemWidth / 2
            let distance = (slotCenter - focusX) / Self.itemWidth
            let scale = DockMagnifier.scale(atDistance: distance)
            let displaced = slotCenter + DockMagnifier.displacement(
                atDistance: distance, itemWidth: Self.itemWidth)
            view.bounds = CGRect(
                x: 0, y: 0, width: Self.itemWidth, height: bounds.height)
            view.center = CGPoint(x: displaced, y: bounds.height / 2
                - Self.rise(lift: lift, at: displaced - scrollView.contentOffset.x, finger: liftX))
            view.transform = CGAffineTransform(scaleX: scale, y: scale)
            view.placeBadge(
                offset: Self.badgeOffset(scale: scale, badgeSize: view.badgeSize),
                itemScale: scale)
        }
    }

    // MARK: pulling up

    /// Pulls the strip up. It begins only for a drag that goes more up than sideways.
    let pull = UIPanGestureRecognizer()
    /// Where the finger of the pull touched the strip.
    private var pullStart = CGPoint.zero
    /// How far the glass is drawn up at the finger, and where along the strip the finger is.
    private(set) var lift: CGFloat = 0
    private var liftX: CGFloat = 0
    /// Room above the strip for what a pull draws up. There is none at rest, where the glass and the mask end with the strip.
    private var headroom: CGFloat = 0
    private static let pullHeadroom: CGFloat = 90

    /// How far a finger goes up until the glass lets go.
    static let pullToOpen: CGFloat = 124
    /// The release speed, in points a second, that counts as a flick up, once the finger went `flickToOpen`.
    private static let flickUpVelocity: CGFloat = 700
    private static let flickToOpen: CGFloat = 48

    /// The glass follows the finger less and less, as something elastic does.
    static func lift(forPull pull: CGFloat) -> CGFloat {
        guard pull > 0 else { return 0 }
        let reach: CGFloat = 104
        return reach * (1 - 1 / (pull * 0.6 / reach + 1))
    }

    /// How far the strip is up at `x`: most under the finger, and a little everywhere, because the whole band gives.
    static func rise(lift: CGFloat, at x: CGFloat, finger: CGFloat) -> CGFloat {
        let distance = (x - finger) / 88
        return lift * (0.16 + 0.84 * exp(-distance * distance))
    }

    private func setLift(_ lift: CGFloat, at x: CGFloat) {
        self.lift = lift
        liftX = x
        layoutGlass()
        applyLens()
    }

    private func layoutGlass() {
        glass.frame = CGRect(x: 0, y: -headroom, width: bounds.width, height: bounds.height + headroom)
        let band = Self.bandFrame(in: bounds).offsetBy(dx: 0, dy: headroom)
        let lens = Self.lensFrame(in: bounds)
            .offsetBy(dx: 0, dy: headroom - Self.rise(lift: lift, at: bounds.midX, finger: liftX))
        glassBand.frame = band
        glassLens.frame = lens
        if headroom > 0 {
            let radius = band.height / 2, length = (band.width - band.height) / CGFloat(glassLinks.count)
            func joint(_ index: Int) -> CGPoint {
                let x = band.minX + radius + CGFloat(index) * length
                return CGPoint(x: x, y: band.midY - Self.rise(lift: lift, at: x, finger: liftX))
            }
            for (index, link) in glassLinks.enumerated() {
                let from = joint(index), to = joint(index + 1)
                link.bounds = CGRect(x: 0, y: 0, width: hypot(to.x - from.x, to.y - from.y) + band.height, height: band.height)
                link.center = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
                link.transform = CGAffineTransform(rotationAngle: atan2(to.y - from.y, to.x - from.x))
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentOutline.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height + headroom)
        // While the glass bends, the avatars are cut only at the band's ends and below it.
        contentOutline.path = (headroom == 0 ? Self.stripOutline(in: bounds) : UIBezierPath(
            roundedRect: CGRect(x: band.minX, y: 0, width: band.width, height: Self.lensFrame(in: bounds).maxY + headroom),
            cornerRadius: band.height / 2)).cgPath
        CATransaction.commit()
    }

    /// A pull has the glass bend under the finger, and lets go of it once it goes far or fast enough.
    @objc func pulled(_ pan: UIPanGestureRecognizer) {
        let up = -pan.translation(in: self).y
        // The recognizer counts from where it began. A quick flick has gone most of its way by then, so its way counts from the touch.
        let way = pullStart.y - pan.location(in: self).y
        switch pan.state {
        case .began, .changed:
            if pan.state == .began {
                headroom = Self.pullHeadroom
                showBent(true)
                delegate?.dockWillBeginDragging(self)
            }
            setLift(Self.lift(forPull: up), at: pan.location(in: self).x)
            if way >= Self.pullToOpen { letGo() }
        case .ended:
            if way >= Self.flickToOpen, -pan.velocity(in: self).y >= Self.flickUpVelocity { letGo() } else { springBack() }
        default:
            springBack()
        }
    }

    private func showBent(_ bent: Bool) {
        glassBand.isHidden = bent
        for link in glassLinks { link.isHidden = !bent }
    }

    private func letGo() {
        Haptics.play(.rigid)
        delegate?.dockDidPullOpen(self)
        // Ends this drag. The strip goes back to rest behind the avatars that have left it. A flick has ended already, so nothing else
        // would send it back, and it would still be bent when the list closes.
        pull.isEnabled = false
        pull.isEnabled = true
        springBack()
    }

    private func springBack() {
        guard headroom > 0 else { return }
        UIView.animate(springDuration: 0.5, bounce: 0.45, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.setLift(0, at: self.liftX)
        } completion: { _ in
            guard self.lift == 0, self.pull.state != .began, self.pull.state != .changed else { return }
            self.headroom = 0
            self.showBent(false)
            self.layoutGlass()
            self.applyLens()
            self.flushPendingItems()
            self.delegate?.dockDidSettle(self)
        }
    }

    // MARK: handing the avatars to the list

    /// Where every agent's face is now, in the coordinate space of `target`, also of those past the strip's ends.
    func faceFrames(in target: UIView) -> [String: CGRect] {
        Dictionary(zip(items, itemViews).map { ($0.agentID, $1.convert($1.faceFrame, to: target)) }, uniquingKeysWith: { first, _ in first })
    }

    /// Where the lens is, in the coordinate space of `target`.
    func lensFrame(in target: UIView) -> CGRect { convert(Self.lensFrame(in: bounds), to: target) }

    /// The avatars, with their badges, and the glass come and go separately: the avatars are somewhere else while the glass is still fading.
    func setAvatarsShown(_ shown: Bool) {
        // One that still waits for its moment would show them all the same.
        scrollView.layer.removeAnimation(forKey: "opacity")
        scrollView.alpha = shown ? 1 : 0
    }

    /// Whether the creatures themselves are drawn. Without them the badges and the quiet marks can already be there while copies of the
    /// creatures are still on their way.
    var showsFaces = true {
        didSet { for view in itemViews { view.showsFace = showsFaces } }
    }

    /// The fade at the strip's ends for creatures that aren't in the strip: a mask for a view as large as `target`. Above the strip it hides
    /// nothing. `ends` is what `fadeEnds` moves.
    func edgeFadeMask(in target: UIView) -> (mask: CALayer, ends: CAGradientLayer) {
        let strip = convert(bounds, to: target), mask = CALayer(), above = CALayer(), ends = CAGradientLayer()
        mask.frame = target.bounds
        above.backgroundColor = UIColor.black.cgColor
        above.frame = CGRect(x: 0, y: 0, width: target.bounds.width, height: strip.minY)
        ends.frame = CGRect(x: strip.minX, y: strip.minY, width: strip.width, height: max(0, target.bounds.maxY - strip.minY))
        (ends.startPoint, ends.endPoint, ends.locations) = (contentMask.startPoint, contentMask.endPoint, contentMask.locations)
        ends.colors = Self.edgeColors(faded: false)
        mask.addSublayer(above)
        mask.addSublayer(ends)
        return (mask, ends)
    }

    /// Lets the ends of such a mask fade, or show everything again.
    static func fadeEnds(_ ends: CAGradientLayer, faded: Bool, delay: TimeInterval, duration: TimeInterval) {
        let fade = CABasicAnimation(keyPath: "colors")
        fade.preferredFrameRateRange = AppFrameRate.standard
        (fade.fromValue, fade.toValue) = (edgeColors(faded: !faded), edgeColors(faded: faded))
        fade.beginTime = CACurrentMediaTime() + delay
        fade.duration = duration
        fade.fillMode = .backwards
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ends.colors = edgeColors(faded: faded)
        ends.add(fade, forKey: "ends")
        CATransaction.commit()
    }

    private static func edgeColors(faded: Bool) -> [CGColor] {
        let end: UIColor = faded ? .clear : .black
        return [end, .black, .black, end].map(\.cgColor)
    }

    func setGlassShown(_ shown: Bool) { glass.alpha = shown ? Self.stripOpacity : 0 }

    // MARK: focus and snapping

    /// Centres the lens on the agent at `index`, as a tap on its avatar does.
    func focus(index: Int, animated: Bool, notify: Bool) {
        guard items.indices.contains(index) else { return }
        let changed = index != focusedIndex
        focusedIndex = index
        let target = CGFloat(index) * Self.itemWidth + Self.itemWidth / 2
            - bounds.width / 2
        scrollView.setContentOffset(CGPoint(x: target, y: 0), animated: animated)
        if notify, changed { delegate?.dock(self, didFocus: items[index].agentID) }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) {
        if !willDecelerate {
            focusAgentUnderLens()
            flushPendingItems()
            delegate?.dockDidSettle(self)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        // The momentum's last frame normally focuses the resting agent
        // already. Focusing it here as well makes sure it is the focus before
        // a waiting fleet update is applied, which keeps the focus, and
        // before the settle builds the focused agent's chat.
        focusAgentUnderLens()
        flushPendingItems()
        delegate?.dockDidSettle(self)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        // Tap-to-focus drives an animated offset; its completion is the
        // settle for that path.
        delegate?.dockDidSettle(self)
    }

    /// Applies a refresh deferred by an active gesture. The focus the USER
    /// scrolled to wins over the caller's stale focus, so a poll that raced
    /// the gesture cannot yank the lens back to where it was before the swipe.
    private func flushPendingItems() {
        guard let pending = pendingItems else { return }
        pendingItems = nil
        let survivingFocus = focusedAgentID.flatMap { current in
            pending.items.contains { $0.agentID == current } ? current : nil
        }
        guard pending.items != items else { return }
        applyItems(pending.items, focusedID: survivingFocus ?? pending.focusedID)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        delegate?.dockWillBeginDragging(self)
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView, withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        guard !items.isEmpty else { return }
        let index = Self.restingIndex(
            current: slotPosition(ofOffset: scrollView.contentOffset.x),
            projected: slotPosition(ofOffset: targetContentOffset.pointee.x),
            velocity: velocity.x,
            count: items.count)
        // Only where the strip stops is set here. The focus follows the lens
        // over each agent the momentum passes (`focusUnderLens`), so it
        // reaches this one on the momentum's last frame.
        targetContentOffset.pointee.x = CGFloat(index) * Self.itemWidth
            + Self.itemWidth / 2 - bounds.width / 2
    }

    /// Where the lens centre sits for a content offset, counted in slots:
    /// 0 is the first avatar's centre, 1.5 is halfway between the second and
    /// the third.
    private func slotPosition(ofOffset offsetX: CGFloat) -> CGFloat {
        (offsetX + bounds.width / 2) / Self.itemWidth - 0.5
    }

    /// The strip's deceleration after a flick: the system's normal rate, so a
    /// flick feels like any other scroll.
    static let decelerationRate: UIScrollView.DecelerationRate = .normal

    /// The release speed, in points per millisecond, from which a release is a
    /// flick rather than a drag let go.
    static let flickVelocity: CGFloat = 0.3

    /// The avatar a released strip comes to rest on, given the lens centre
    /// now and where momentum alone would leave it, both in slots.
    ///
    /// A flick travels as far as its momentum carries it, then stops on the
    /// last avatar it reached, so the snap only ever stops it a little early
    /// and never pulls it further than the flick went. A flick too gentle to
    /// reach the next avatar still moves one, so every flick lands somewhere
    /// new. A drag let go without a flick settles on the nearest avatar.
    static func restingIndex(
        current: CGFloat, projected: CGFloat, velocity: CGFloat, count: Int
    ) -> Int {
        guard count > 0 else { return 0 }
        let index: Int
        if velocity > flickVelocity {
            index = max(Int(projected.rounded(.down)), Int(current.rounded(.down)) + 1)
        } else if velocity < -flickVelocity {
            index = min(Int(projected.rounded(.up)), Int(current.rounded(.up)) - 1)
        } else {
            index = Int(projected.rounded())
        }
        return index.clamped(to: 0...(count - 1))
    }

    @objc private func didDoubleTap() {
        delegate?.dockDidRequestMainAlfonso(self)
    }

    /// Half the height of the glass band, which is centred on the avatar row.
    /// Pages under the dock read it to know where the dock's content ends.
    static let glassHalfHeight: CGFloat = 27

    /// The band: a capsule along the strip that floats clear of the screen's
    /// edges, centred on the avatar row, which layout puts at half the
    /// strip's height so the band stays clear of the home indicator.
    static func bandFrame(in bounds: CGRect) -> CGRect {
        let sideInset: CGFloat = 10
        return CGRect(
            x: sideInset, y: bounds.height / 2 - glassHalfHeight,
            width: bounds.width - 2 * sideInset, height: 2 * glassHalfHeight)
    }

    /// The lens: a circle around the centre, where the focused avatar sits
    /// enlarged, standing out of the band by the same amount on both edges,
    /// so it reads as a lens caught in the strip rather than a hump on top of
    /// it.
    static func lensFrame(in bounds: CGRect) -> CGRect {
        let rise: CGFloat = 13
        let diameter = 2 * (glassHalfHeight + rise)
        return CGRect(
            x: bounds.width / 2 - diameter / 2, y: bounds.height / 2 - diameter / 2,
            width: diameter, height: diameter)
    }

    /// How far the avatars' fade runs at each end of the band, from clear to
    /// fully drawn.
    static let edgeFadeLength: CGFloat = 40
    /// How far in from each end of the band the avatars have faded out
    /// completely. The band's rounded end starts to cut through a badge's top
    /// edge, 23 points above the band's middle, 12.9 points in from the end,
    /// and through a resting creature's top, 22 points up, 11.3 points in.
    /// Faded out by 14 points in, neither shows where it would be cut.
    static let edgeFadeClearance: CGFloat = 14

    /// Where the avatars' fade runs, left to right: clear, fully drawn, fully
    /// drawn, clear.
    static func edgeFadeStops(in bounds: CGRect) -> [CGFloat] {
        let band = bandFrame(in: bounds)
        return [
            band.minX + edgeFadeClearance, band.minX + edgeFadeClearance + edgeFadeLength,
            band.maxX - edgeFadeClearance - edgeFadeLength, band.maxX - edgeFadeClearance,
        ]
    }

    /// Where a creature's badge sits, measured from the creature's centre on
    /// screen: at its top-right shoulder, clear of its face, since the art is
    /// drawn inset in its raster and the corner of its frame is empty. It
    /// depends on the creature's zoom and nothing else, so a badge rides its
    /// creature wherever the creature is in the strip. As the lens enlarges a
    /// creature its badge moves out sideways, but every badge keeps the same
    /// height: at that height the band holds a badge everywhere, and the lens
    /// is taller still.
    static func badgeOffset(scale: CGFloat, badgeSize: CGSize) -> CGPoint {
        let half = restingDiameter / 2
        return CGPoint(
            x: scale * (half + 2 - badgeSize.width / 2), y: -(half + 1 - badgeSize.height / 2))
    }

    /// The outline the glass draws, band and lens together, for clipping the
    /// avatars to it. Both shapes wind the same way, so the overlap fills too.
    static func stripOutline(in bounds: CGRect) -> UIBezierPath {
        let band = bandFrame(in: bounds)
        let lens = lensFrame(in: bounds)
        let outline = UIBezierPath(roundedRect: band, cornerRadius: band.height / 2)
        outline.append(UIBezierPath(roundedRect: lens, cornerRadius: lens.height / 2))
        return outline
    }

}

/// One avatar: creature face (or neutral placeholder) plus, when something
/// waits on the reader, a small count: amber for asks, brick when one of them
/// blocks the agent.
private final class DockItemView: UIView {
    var tapHandler: (() -> Void)?
    /// Opens the list of all agents, for somebody who can't pull the strip up.
    var listHandler: (() -> Void)?

    private let face: CreatureImageView
    private let badge = UILabel()
    private let quiet = QuietMarkView()

    var faceFrame: CGRect { face.frame }
    var showsFace: Bool {
        get { !face.isHidden }
        set { face.isHidden = !newValue }
    }

    init(item: DockItem) {
        let diameter = AlfonsoDockView.restingDiameter
        // Wild creature rasters are transparent art carrying their own baked
        // ground shadow; a clipping circle and a synthetic view shadow both
        // read as dirt behind them. Only the genome-less placeholder keeps a
        // drawn circle.
        face = CreatureImageView(side: diameter, shape: item.avatar == nil ? .circle : .natural,
                                 image: item.avatar, fill: item.avatar == nil ? .tertiarySystemFill : nil)
        super.init(frame: .zero)
        addSubview(face)
        addSubview(quiet)
        quiet.onFaceAlpha = { [weak face] in face?.alpha = $0 }
        quiet.update(item.quietMark)

        let bold = UIFont.systemFont(ofSize: 9, weight: .bold)
        badge.font = bold.fontDescriptor.withDesign(.rounded)
            .map { UIFont(descriptor: $0, size: 9) } ?? bold
        badge.textColor = AgentPagePalette.UIColors.onAmber
        badge.textAlignment = .center
        badge.layer.cornerRadius = 7
        badge.layer.borderWidth = 1
        badge.clipsToBounds = true
        addSubview(badge)

        isAccessibilityElement = true
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: String(localized: .Home.fonsoListShow)) { [weak self] _ in
            self?.listHandler?()
            return true
        }]
        applyBadge(item)

        let tap = UITapGestureRecognizer(target: self, action: #selector(didTap))
        addGestureRecognizer(tap)
    }

    /// Returns whether the badge's width changed and needs to be positioned again.
    func update(from old: DockItem, to item: DockItem) -> Bool {
        if old.avatar !== item.avatar { face.image = item.avatar }
        quiet.update(item.quietMark)
        guard old.displayName != item.displayName || old.waitingCount != item.waitingCount
                || old.isBlocking != item.isBlocking || old.quietMark != item.quietMark
                || old.chatStartLine != item.chatStartLine else { return false }
        let oldSize = badgeSize
        applyBadge(item)
        return oldSize != badgeSize
    }

    private func applyBadge(_ item: DockItem) {
        badge.text = item.waitingCount > 9 ? "9+" : "\(item.waitingCount)"
        badge.backgroundColor = item.isBlocking
            ? AgentPagePalette.UIColors.brick : AgentPagePalette.UIColors.amber
        badge.isHidden = !item.needsAttention
        accessibilityValue = item.quietMark?.name
        accessibilityLabel = item.spokenWaiting
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let diameter = AlfonsoDockView.restingDiameter
        face.frame = CGRect(
            x: (bounds.width - diameter) / 2, y: (bounds.height - diameter) / 2,
            width: diameter, height: diameter)
        quiet.place(over: face.frame)
        // A layer colour holds one value, so the ring is resolved here, where an
        // appearance change always passes through.
        badge.layer.borderColor = AgentPagePalette.UIColors.onAmber
            .resolvedColor(with: traitCollection).cgColor
    }

    /// The badge's size on screen: a circle, or a short capsule for "9+".
    var badgeSize: CGSize {
        CGSize(width: (badge.text?.count ?? 1) > 1 ? 18 : 14, height: 14)
    }

    /// Puts the badge `offset` points from this view's centre on screen, at
    /// its resting size. The strip draws this view scaled by the lens, so the
    /// badge undoes that scale, and its offset is divided by it, to land
    /// where the strip asks.
    func placeBadge(offset: CGPoint, itemScale: CGFloat) {
        badge.bounds = CGRect(origin: .zero, size: badgeSize)
        badge.center = CGPoint(
            x: bounds.midX + offset.x / itemScale, y: bounds.midY + offset.y / itemScale)
        badge.transform = CGAffineTransform(scaleX: 1 / itemScale, y: 1 / itemScale)
    }

    @objc private func didTap() { tapHandler?() }
}

extension AlfonsoDockView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gesture === pull { pullStart = touch.location(in: self) }
        return true
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === pull else { return super.gestureRecognizerShouldBegin(gesture) }
        let velocity = pull.velocity(in: self)
        return !items.isEmpty && velocity.y < 0 && -velocity.y > abs(velocity.x)
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
