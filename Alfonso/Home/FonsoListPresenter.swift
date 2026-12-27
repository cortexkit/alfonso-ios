import UIKit

/// Turns the dock into the list of all agents and back.
///
/// The page goes up and fades, and in the same moment every creature flies from its place on the strip to its row. The creatures in
/// flight are copies: the strip and the rows keep their own hidden until the copies land exactly on them.
@MainActor
final class FonsoListPresenter {
    private let card: UIView
    private let pages: UIView
    private let titleRow: UIView
    private let dock: AlfonsoDockView

    private(set) var list: FonsoListView?
    var isOpen: Bool { list != nil }

    /// A row was tapped.
    var onPick: ((String) -> Void)?
    /// The list opened, or began to close.
    var onChange: (() -> Void)?

    private let flights = UIView()
    /// Tells the end of one movement from that of an earlier one that it interrupted.
    private var movement = 0

    /// How far the page moves while it fades.
    static let pageTravel: CGFloat = 110
    private static let flightDuration: TimeInterval = 0.5
    private static let flightBounce: CGFloat = 0.2
    /// Each creature leaves a little after the one in the row above.
    private static let stagger: TimeInterval = 0.012
    /// On the way back no creature swings: a spring looks settled long before it is, and the strip can only take over once it is.
    private static let returnDuration: TimeInterval = 0.42
    private static let returnStagger: TimeInterval = 0.008
    /// The last part of the way back, in which the strip's badges and the fade at its ends come, and all of it is there with the landing.
    private static let settling: TimeInterval = 0.2

    init(card: UIView, pages: UIView, titleRow: UIView, dock: AlfonsoDockView) {
        self.card = card
        self.pages = pages
        self.titleRow = titleRow
        self.dock = dock
        flights.isUserInteractionEnabled = false
        flights.accessibilityElementsHidden = true
    }

    // MARK: opening

    func open(_ items: [DockItem], topInset: CGFloat, bottomInset: CGFloat) {
        guard list == nil, !items.isEmpty else { return }
        movement += 1
        let starts = dock.faceFrames(in: card)
        let lens = dock.lensFrame(in: card)
        let list = FonsoListView(items: items, topInset: topInset, bottomInset: bottomInset)
        self.list = list
        list.onPick = { [weak self] in self?.onPick?($0) }
        list.onClose = { [weak self] in self?.close() }
        list.onDrag = { [weak self] in self?.land() }
        list.frame = card.bounds
        card.insertSubview(list, belowSubview: titleRow)
        list.layoutIfNeeded()
        list.table.contentOffset = CGPoint(x: 0, y: -topInset)
        list.table.layoutIfNeeded()
        let side = FonsoListView.closeButtonSize
        list.closeButton.frame = CGRect(x: lens.midX - side / 2, y: lens.midY - side / 2, width: side, height: side)

        pages.accessibilityElementsHidden = true
        dock.isUserInteractionEnabled = false
        dock.accessibilityElementsHidden = true
        onChange?()

        guard !UIAccessibility.isReduceMotionEnabled else {
            list.alpha = 0
            UIView.animate(withDuration: 0.2) {
                list.alpha = 1
                self.pages.alpha = 0
                self.dock.setAvatarsShown(false)
                self.dock.setGlassShown(false)
            }
            UIAccessibility.post(notification: .screenChanged, argument: list)
            return
        }

        fly(list.items, from: { starts[$0] }, to: { list.creatureFrame(of: $0, in: self.card) }, appearing: true)
        dock.showsFaces = false
        UIView.animate(withDuration: 0.12) { self.dock.setAvatarsShown(false) }
        list.ground.alpha = 0
        list.closeButton.alpha = 0
        list.closeButton.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
        slidePages(up: true)
        UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseOut) {
            self.pages.alpha = 0
            self.dock.setGlassShown(false)
        }
        UIView.animate(withDuration: 0.26, delay: 0.04, options: .curveEaseOut) { list.ground.alpha = 1 }
        UIView.animate(springDuration: 0.45, bounce: 0.35, delay: 0.16, options: .allowUserInteraction) {
            list.closeButton.alpha = 1
            list.closeButton.transform = .identity
        }
        for (index, cell) in list.visibleCells.sorted(by: { $0.frame.minY < $1.frame.minY }).enumerated() {
            for view in [cell.nameLabel, cell.countLabel] {
                view.alpha = 0
                view.transform = CGAffineTransform(translationX: view === cell.countLabel ? 0 : -18, y: 0)
            }
            UIView.animate(springDuration: 0.4, bounce: 0, delay: 0.14 + Double(index) * Self.stagger, options: .allowUserInteraction) {
                for view in [cell.nameLabel, cell.countLabel] {
                    view.alpha = 1
                    view.transform = .identity
                }
            }
        }
        UIAccessibility.post(notification: .screenChanged, argument: list)
    }

    /// Puts every creature in its row at once, because the list moves now.
    private func land() {
        guard let list, !flights.subviews.isEmpty else { return }
        movement += 1
        clearFlights()
        list.travelling = []
    }

    // MARK: closing

    /// The strip has to stand where it will rest before this is called: the creatures fly to where it is now.
    func close(animated: Bool = true) {
        guard let list else { return }
        movement += 1
        self.list = nil
        pages.accessibilityElementsHidden = false
        dock.isUserInteractionEnabled = true
        dock.accessibilityElementsHidden = false
        list.isUserInteractionEnabled = false
        clearFlights()
        pages.layer.removeAnimation(forKey: Self.slideKey)
        onChange?()

        guard animated else {
            list.removeFromSuperview()
            pages.alpha = 1
            dock.showsFaces = true
            dock.setAvatarsShown(true)
            dock.setGlassShown(true)
            return
        }
        guard !UIAccessibility.isReduceMotionEnabled else {
            dock.showsFaces = true
            UIView.animate(withDuration: 0.2) {
                list.alpha = 0
                self.pages.alpha = 1
                self.dock.setAvatarsShown(true)
                self.dock.setGlassShown(true)
            } completion: { _ in list.removeFromSuperview() }
            return
        }

        let rows = Dictionary(list.items.compactMap { item in
            list.creatureFrame(of: item.agentID, in: card).map { (item.agentID, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let places = dock.faceFrames(in: card)
        dock.showsFaces = false
        let landing = fly(list.items, from: { rows[$0] }, to: { places[$0] }, appearing: false) { [weak self] in
            self?.dock.showsFaces = true
        }
        UIView.animate(withDuration: Self.settling, delay: max(0, landing - Self.settling)) { self.dock.setAvatarsShown(true) }
        slidePages(up: false)
        UIView.animate(withDuration: 0.12) { list.table.alpha = 0 }
        UIView.animate(withDuration: 0.2) {
            list.closeButton.alpha = 0
            list.ground.alpha = 0
        } completion: { _ in list.removeFromSuperview() }
        UIView.animate(withDuration: 0.28, delay: 0.06, options: .curveEaseOut) {
            self.pages.alpha = 1
            self.dock.setGlassShown(true)
        }
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    // MARK: moving

    private static let slideKey = "fonso-list-slide"

    /// Moves the pages without touching their frame, which the screen sets in every layout pass.
    private func slidePages(up: Bool) {
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.preferredFrameRateRange = AppFrameRate.standard
        slide.fromValue = up ? 0 : -Self.pageTravel
        slide.toValue = up ? -Self.pageTravel : 0
        slide.duration = up ? 0.24 : 0.36
        slide.timingFunction = CAMediaTimingFunction(name: up ? .easeIn : .easeOut)
        pages.layer.add(slide, forKey: Self.slideKey)
    }

    /// Sends a copy of every creature that starts or lands on screen from one place to the other. Returns when the last one lands on its way
    /// back to the strip.
    @discardableResult
    private func fly(_ items: [DockItem], from start: (String) -> CGRect?, to end: (String) -> CGRect?, appearing: Bool,
                     landed: (() -> Void)? = nil) -> TimeInterval {
        clearFlights()
        flights.frame = card.bounds
        card.addSubview(flights)
        let (mask, ends) = dock.edgeFadeMask(in: flights)
        flights.layer.mask = mask
        let screen = card.bounds
        var copies: [(view: UIImageView, end: CGRect, fades: Bool)] = []
        var travelling: Set<String> = []
        let strip = screen.insetBy(dx: AlfonsoDockView.edgeFadeClearance, dy: 0)
        for item in items {
            guard let from = start(item.agentID), let to = end(item.agentID) else { continue }
            let row = appearing ? to : from, place = appearing ? from : to
            let rowShows = row.intersects(screen), placeShows = place.midX > strip.minX && place.midX < strip.maxX
            guard rowShows || placeShows else { continue }
            let copy = UIImageView(image: item.avatar)
            copy.contentMode = .scaleAspectFit
            if item.avatar == nil {
                copy.backgroundColor = .tertiarySystemFill
                copy.layer.cornerRadius = AlfonsoDockView.restingDiameter / 2
            }
            // One that has no place in sight on the strip comes from just past its end, and one without a row in sight goes past the bottom.
            let near = CGRect(x: min(max(place.minX, -place.width), screen.maxX), y: place.minY, width: place.width, height: place.height)
            let far = CGRect(x: row.minX, y: min(max(row.minY, -row.height), screen.maxY + row.height), width: row.width, height: row.height)
            let alpha = item.quietMark.map(\.faceAlpha) ?? 1
            copy.frame = appearing ? near : far
            copy.alpha = (appearing ? placeShows : rowShows) ? alpha : 0
            flights.addSubview(copy)
            let fades = !(appearing ? rowShows : placeShows)
            copies.append((copy, appearing ? far : near, fades))
            travelling.insert(item.agentID)
        }
        // The agent whose page comes is in front of the others on its way.
        if let picked = dock.focusedAgentID, let index = items.firstIndex(where: { $0.agentID == picked }),
           let copy = copies.first(where: { $0.view.image === items[index].avatar })?.view {
            flights.bringSubviewToFront(copy)
        }
        list?.travelling = travelling
        let current = movement
        var left = copies.count
        // Down in a list, those nearest to the strip leave first, so that none has to pass through the others.
        if !appearing { copies.reverse() }
        for (index, copy) in copies.enumerated() {
            let shown = items.first { $0.avatar === copy.view.image }?.quietMark.map(\.faceAlpha) ?? 1
            let place = Double(min(index, 16))
            func move() {
                copy.view.frame = copy.end
                copy.view.alpha = copy.fades ? 0 : shown
            }
            func arrive() {
                left -= 1
                guard left == 0, movement == current else { return }
                list?.travelling = []
                landed?()
                clearFlights()
            }
            if appearing {
                UIView.animate(springDuration: Self.flightDuration, bounce: Self.flightBounce, delay: place * Self.stagger,
                               options: .curveEaseInOut, animations: move) { _ in arrive() }
            } else {
                let way = UIViewPropertyAnimator(duration: Self.returnDuration, controlPoint1: CGPoint(x: 0.3, y: 0),
                                                 controlPoint2: CGPoint(x: 0.35, y: 1), animations: move)
                way.addCompletion { _ in arrive() }
                way.startAnimation(afterDelay: place * Self.returnStagger)
            }
        }
        let landing = Self.returnDuration + Double(min(max(copies.count - 1, 0), 16)) * Self.returnStagger
        AlfonsoDockView.fadeEnds(ends, faded: !appearing, delay: appearing ? 0 : landing - Self.settling,
                                 duration: appearing ? 0.12 : Self.settling)
        if copies.isEmpty { landed?() }
        return landing
    }

    private func clearFlights() {
        flights.subviews.forEach { $0.removeFromSuperview() }
        flights.removeFromSuperview()
    }
}
