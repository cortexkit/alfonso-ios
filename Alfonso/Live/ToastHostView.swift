import Observation
import UIKit

/// Covers the navigation stack without owning navigation or blocking its controls.
@MainActor
final class ToastHostView: UIView {
    private let toasts: ToastCenter
    private let creatures: AgentCreatureDirectory
    private let onOpen: (ToastRoute) -> Void
    private let placementFilter: ToastMessage.Placement?
    private var card: ToastCard?
    private var renderedMessage: ToastMessage?
    private var isObserving = false
    static let clearanceBelowTitleRow: CGFloat = 48

    init(toasts: ToastCenter, creatures: AgentCreatureDirectory = .shared, placement: ToastMessage.Placement? = nil,
         onOpen: @escaping (ToastRoute) -> Void) {
        self.toasts = toasts
        self.creatures = creatures
        self.onOpen = onOpen
        placementFilter = placement
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { observe() }
    }

    private func observe() {
        guard !isObserving else { return }
        isObserving = true
        let (message, agent) = withObservationTracking {
            let current = toasts.isHeld ? nil : toasts.current
            let message = placementFilter == nil || current?.placement == placementFilter ? current : nil
            return (message, message?.subject.flatMap { creatures.entry(for: $0) })
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isObserving = false
                if self.window != nil { self.observe() }
            }
        }
        if message != renderedMessage { render(message, agent: agent) }
        else if let message { card?.configure(message, agent: agent) }
    }

    private func render(_ message: ToastMessage?, agent: AgentCreatureDirectory.Entry?) {
        let previousPlacement = renderedMessage?.placement ?? .top
        renderedMessage = message
        if let old = card {
            old.isAccessibilityElement = false
            old.isUserInteractionEnabled = false
            animate { old.alpha = 0; old.transform = self.offscreenTransform(for: old, placement: previousPlacement) }
                completion: { old.removeFromSuperview() }
        }
        card = nil
        guard let message else { return }
        let next = ToastCard()
        next.configure(message, agent: agent)
        next.open = { [weak self] in
            guard let route = message.route, self?.toasts.current?.id == message.id else { return false }
            self?.onOpen(route)
            return true
        }
        next.dismiss = { [weak self] in self?.toasts.dismiss() }
        next.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(swiped(_:))))
        card = next
        addSubview(next)
        setNeedsLayout()
        layoutIfNeeded()
        next.transform = offscreenTransform(for: next, placement: message.placement)
        next.alpha = 0
        animate { next.transform = .identity; next.alpha = 1 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let card else { return }
        let width = max(0, bounds.width - 24)
        card.bounds = CGRect(x: 0, y: 0, width: width, height: card.height(for: width))
        // The original pinned the host to the top of the safe area and padded
        // its stack by the title-row clearance, so the card hung from that far
        // below the safe area's top.
        let safe = bounds.inset(by: safeAreaInsets)
        let y = renderedMessage?.placement == .bottom
            ? safe.maxY - 16 - card.bounds.height / 2
            : safe.minY + Self.clearanceBelowTitleRow + card.bounds.height / 2
        card.center = CGPoint(x: bounds.midX, y: y)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let card, !toasts.isHeld, toasts.current != nil, window != nil,
              !isHidden, alpha > 0.01, bounds.contains(point) else { return nil }
        let drawn = card.layer.presentation() ?? card.layer
        let region = layer.presentation() ?? layer
        let shape = UIBezierPath(roundedRect: drawn.bounds, cornerRadius: 24)
        // Use the rendered position, not the resting frame, during a swipe
        // or transition. All other touches reach the stack underneath.
        return shape.contains(drawn.convert(point, from: region)) ? card : nil
    }

    @objc private func swiped(_ gesture: UIPanGestureRecognizer) {
        guard let card, gesture.view === card else { return }
        let y = gesture.translation(in: self).y
        let direction: CGFloat = renderedMessage?.placement == .bottom ? 1 : -1
        switch gesture.state {
        case .began, .changed:
            card.transform = CGAffineTransform(translationX: 0, y: max(0, y * direction) * direction)
        case .ended where y * direction > 24 || (y + gesture.velocity(in: self).y * 0.2) * direction > 80:
            toasts.dismiss()
        case .ended, .cancelled, .failed:
            animate { card.transform = .identity }
        default: break
        }
    }

    private func offscreenTransform(for card: UIView, placement: ToastMessage.Placement) -> CGAffineTransform {
        let y = placement == .bottom
            ? bounds.maxY - card.center.y + card.bounds.height / 2 : -card.center.y - card.bounds.height / 2
        return CGAffineTransform(translationX: 0, y: y)
    }

    private func animate(_ changes: @escaping () -> Void, completion: @escaping () -> Void = {}) {
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.4, delay: 0,
                       usingSpringWithDamping: 0.88, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction], animations: changes,
                       completion: { _ in completion() })
    }

    static func headline(_ headline: String, agent: String?) -> String {
        guard let agent, !agent.isEmpty else { return headline }
        return "\(agent) · \(headline)"
    }

    static func spokenLabel(_ toast: ToastMessage, agent: String?) -> String {
        var parts: [String] = []
        if let agent, !agent.isEmpty { parts.append(agent) }
        parts.append(toast.text)
        if let question = toast.subject?.question { parts.append(question) }
        return parts.joined(separator: " ")
    }
}

@MainActor
private final class ToastCard: UIControl {
    private let glass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let badge = UIImageView()
    private let dot = UIView()
    private let headline = UILabel()
    private let question = UILabel()
    private let note = UILabel()
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.right",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
    private var hasSubject = false
    var open: (() -> Bool)?
    var dismiss: (() -> Void)?
    private typealias Palette = AgentPagePalette.UIColors

    init() {
        super.init(frame: .zero)
        glass.cornerConfiguration = .uniformCorners(radius: .fixed(24))
        glass.contentView.layer.cornerRadius = 24
        glass.contentView.layer.cornerCurve = .continuous
        glass.contentView.clipsToBounds = true
        glass.contentView.backgroundColor = Palette.card.withAlphaComponent(0.82)
        glass.isUserInteractionEnabled = false
        addSubview(glass)
        for view in [badge, dot, headline, question, note, chevron] { glass.contentView.addSubview(view) }
        badge.layer.cornerRadius = 18
        dot.layer.cornerRadius = 3.5
        dot.backgroundColor = Palette.amber
        headline.font = .rounded(size: 13, weight: .semibold)
        note.font = .rounded(size: 13, weight: .regular)
        note.textColor = Palette.inkSoft
        question.textColor = Palette.ink
        chevron.tintColor = Palette.inkFaint
        chevron.contentMode = .center
        isAccessibilityElement = true
        accessibilityIdentifier = "live-update-toast"
        accessibilityTraits = .button
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: String(localized: .Live.noticesDismiss)) { [weak self] _ in
            guard let self else { return false }
            self.dismiss?()
            return true
        }]
        addAction(UIAction { [weak self] _ in _ = self?.open?() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityActivate() -> Bool { open?() ?? false }

    func configure(_ toast: ToastMessage, agent: AgentCreatureDirectory.Entry?) {
        let needsYou = toast.tone == .needsYou
        hasSubject = toast.subject != nil
        headline.text = toast.subject.map { ToastHostView.headline($0.headline, agent: agent?.name) }
        headline.textColor = needsYou ? Palette.amber : Palette.inkSoft
        dot.isHidden = !needsYou || !hasSubject
        question.text = toast.subject?.question ?? toast.text
        question.font = hasSubject ? .systemFont(ofSize: 15) : .rounded(size: 15, weight: .medium)
        question.numberOfLines = hasSubject ? 2 : 3
        note.text = toast.subject?.note
        chevron.isHidden = toast.route == nil
        if let creature = agent?.creature {
            badge.image = creature
            badge.backgroundColor = .clear
            badge.contentMode = .scaleAspectFit
        } else {
            badge.image = UIImage(systemName: needsYou ? "hand.raised.fill" : "bubble.left",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
            badge.tintColor = needsYou ? Palette.amber : Palette.inkSoft
            badge.backgroundColor = needsYou ? Palette.card.withAlphaComponent(0.7) : Palette.paper
            badge.contentMode = .center
        }
        accessibilityLabel = ToastHostView.spokenLabel(toast, agent: agent?.name)
        superview?.setNeedsLayout()
        setNeedsLayout()
    }

    /// The chevron's frame is the symbol image's own width, so the text column ends where the symbol really starts.
    private var chevronWidth: CGFloat { chevron.image?.size.width ?? 8 }

    /// The text column starts after the 14-point inset, the 36-point badge and a 12-point gap. A chevron takes
    /// another 12-point gap plus its own width, and sits 14 points from the right edge.
    private func messageWidth(_ width: CGFloat) -> CGFloat {
        max(0, width - 76 - (chevron.isHidden ? 0 : 12 + chevronWidth))
    }

    private func questionHeight(_ width: CGFloat) -> CGFloat {
        question.sizeThatFits(CGSize(width: messageWidth(width), height: .greatestFiniteMagnitude)).height
    }

    func height(for width: CGFloat) -> CGFloat {
        let messageHeight = questionHeight(width) + (hasSubject ? 19 : 0) + (note.text == nil ? 0 : 21)
        return 24 + max(36, messageHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        let width = messageWidth(bounds.width)
        let qHeight = questionHeight(bounds.width)
        badge.frame = CGRect(x: 14, y: hasSubject ? 12 : bounds.midY - 18, width: 36, height: 36)
        if hasSubject {
            let inset: CGFloat = dot.isHidden ? 0 : 13
            dot.frame = CGRect(x: 62, y: 16.5, width: 7, height: 7)
            headline.frame = CGRect(x: 62 + inset, y: 12, width: max(0, width - inset), height: 16)
            question.frame = CGRect(x: 62, y: 31, width: width, height: qHeight)
            note.frame = CGRect(x: 62, y: question.frame.maxY + 5, width: width, height: 16)
        } else {
            headline.frame = .zero
            question.frame = CGRect(x: 62, y: bounds.midY - qHeight / 2, width: width, height: qHeight)
            note.frame = .zero
        }
        chevron.frame = CGRect(x: bounds.width - 14 - chevronWidth, y: bounds.midY - 9, width: chevronWidth, height: 18)
    }
}
