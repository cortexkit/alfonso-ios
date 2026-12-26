import UIKit

/// The words a row shows for its time while the reader drags the conversation
/// left: the time alone for a message from today, and the date on a line
/// above it for an earlier day. A date in an earlier year is written in
/// numbers, which fit the same narrow column. All in the phone's own formats.
enum TranscriptTimeStamp {
    static func text(
        for date: Date, now: Date = Date(), calendar: Calendar = .current,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        var time = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar)
        time.timeZone = calendar.timeZone
        let clock = date.formatted(time)
        if calendar.isDate(date, inSameDayAs: now) { return clock }
        var day = Date.FormatStyle(locale: locale, calendar: calendar)
        day.timeZone = calendar.timeZone
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let dayText = sameYear
            ? date.formatted(day.month(.abbreviated).day())
            : date.formatted(day.year(.twoDigits).month(.defaultDigits).day())
        return dayText + "\n" + clock
    }
}

/// A view in the transcript that slides when the reader drags the
/// conversation left, and shows its message's time as it does.
@MainActor
protocol TranscriptTimeRevealing: AnyObject {
    /// Slides the view `offset` points to the left; zero puts it back. `now`
    /// decides whether a time is today's.
    func setTimeReveal(_ offset: CGFloat, now: Date)
}

/// Shows each message's time when the reader drags the conversation left.
///
/// Every row on screen slides left with the finger, up to `width`, and each
/// message's time comes in from the right edge beside it. Letting go springs
/// everything back. No row changes height: a time sits past its row's
/// trailing edge, outside what the row measures.
///
/// Pulled farther, past the times, the drag can open the conversation's
/// session details page (`openDetails`): a hint at the top says what letting
/// go will do, and the phone gives a tap when the pull crosses the point where
/// it will.
///
/// Only a drag that starts leftward and more sideways than up or down takes
/// it. Any other drag fails it at once, and the transcript's own scrolling
/// and the scroll view around the transcript (the home screen's board and
/// chat pager) wait for it to fail, so they carry on as before. A drag that
/// starts on a code block or table wider than its row scrolls that instead.
@MainActor
final class TranscriptTimeReveal: NSObject, UIGestureRecognizerDelegate {
    /// How far the rows slide before the drag starts to resist: room for the
    /// widest time, a date over a clock time such as "12:45 PM".
    static let width: CGFloat = 76
    /// The space between a time and the screen's edge, and between a time and
    /// its row's slid trailing edge.
    static let gap: CGFloat = 8

    /// How far the finger moves left before letting go opens the session
    /// details page: past the times and well into the resistance, so a reader
    /// checking a time doesn't open the page by accident.
    static let openDistance: CGFloat = 180

    /// Opens the conversation's session details page. Nil leaves the drag
    /// showing the times only, with no hint.
    var openDetails: (() -> Void)?
    /// The hint that says what letting go will do, once a pull has made it.
    private(set) weak var hint: TranscriptDetailsHint?
    /// Makes the hint and places it on the screen. Called at the first pull
    /// that reaches it, so a chat that is never pulled that far never builds
    /// it.
    var makeHint: (() -> TranscriptDetailsHint)?
    /// Whether letting go now would open the details page.
    private(set) var armed = false

    private(set) var offset: CGFloat = 0
    private(set) var now = Date()
    /// The clock a drag reads `now` from; replaced in tests.
    var clock: () -> Date = Date.init
    private weak var collectionView: UICollectionView?
    private(set) lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))

    func install(on collectionView: UICollectionView) {
        self.collectionView = collectionView
        pan.delegate = self
        collectionView.addGestureRecognizer(pan)
    }

    /// How far the rows slide for a drag `distance` points to the left: as
    /// far as the finger up to `width`, then a third of each point the finger
    /// moves past it. A drag to the right slides nothing.
    static func offset(forDrag distance: CGFloat) -> CGFloat {
        guard distance > 0 else { return 0 }
        guard distance > width else { return distance }
        return width + (distance - width) / 3
    }

    /// How far the hint has come in for a drag `distance` points to the left:
    /// nothing until the times are fully out, then growing to 1 at
    /// `openDistance`.
    static func hintProgress(forDrag distance: CGFloat) -> CGFloat {
        guard distance > width else { return 0 }
        return min(1, (distance - width) / (openDistance - width))
    }

    /// Whether letting go after a drag `distance` points to the left opens
    /// the details page.
    static func opensDetails(afterDrag distance: CGFloat) -> Bool {
        distance >= openDistance
    }

    /// Whether a drag moving at `velocity` takes the reveal: leftward, and
    /// more sideways than up or down.
    static func takesDrag(velocity: CGPoint) -> Bool {
        velocity.x < 0 && abs(velocity.x) > abs(velocity.y)
    }

    /// Whether `view`, the deepest view under the finger, sits in a scroll
    /// view inside `transcript` that is wider than it shows, such as a long
    /// code line, which the drag should scroll instead.
    static func startsInSideScroller(_ view: UIView?, within transcript: UIView) -> Bool {
        var current = view
        while let candidate = current, candidate !== transcript {
            if let scroller = candidate as? UIScrollView,
               scroller.contentSize.width > scroller.bounds.width + 0.5 {
                return true
            }
            current = candidate.superview
        }
        return false
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        let distance = -pan.translation(in: pan.view).x
        switch pan.state {
        case .began:
            now = clock()
            apply(Self.offset(forDrag: distance))
            follow(distance)
        case .changed:
            apply(Self.offset(forDrag: distance))
            follow(distance)
        case .ended, .cancelled, .failed:
            // Only a finger lifted past the point opens the page; a drag the
            // system cancels never does.
            let opens = pan.state == .ended && armed
            armed = false
            hint?.hide()
            if opens { openDetails?() }
            UIView.animate(
                withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.apply(0)
            }
        default:
            break
        }
    }

    /// Moves the hint with the finger, and taps once each time the pull
    /// crosses the point where letting go opens the details page, either way.
    private func follow(_ distance: CGFloat) {
        guard openDetails != nil else { return }
        let nowArmed = Self.opensDetails(afterDrag: distance)
        if nowArmed != armed {
            armed = nowArmed
            Haptics.play(.medium)
        }
        let progress = Self.hintProgress(forDrag: distance)
        guard let hint = hint ?? (progress > 0 ? madeHint() : nil) else { return }
        hint.show(progress: progress, armed: armed)
    }

    private func madeHint() -> TranscriptDetailsHint? {
        let made = makeHint?()
        hint = made
        return made
    }

    /// Slides every row on screen, and the reply still being written, to
    /// `offset`.
    func apply(_ newOffset: CGFloat) {
        offset = newOffset
        guard let collectionView else { return }
        for cell in collectionView.visibleCells {
            (cell as? TranscriptTimeRevealing)?.setTimeReveal(offset, now: now)
        }
        for view in collectionView.visibleSupplementaryViews(
            ofKind: UICollectionView.elementKindSectionFooter) {
            (view as? TranscriptTimeRevealing)?.setTimeReveal(offset, now: now)
        }
    }

    /// Brings a row coming on screen to where the others stand, so a message
    /// arriving mid-drag slides in with them.
    func prepare(_ view: UIView) {
        (view as? TranscriptTimeRevealing)?.setTimeReveal(offset, now: now)
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pan, let view = pan.view else { return true }
        guard Self.takesDrag(velocity: pan.velocity(in: view)) else { return false }
        let hit = view.hitTest(pan.location(in: view), with: nil)
        return !Self.startsInSideScroller(hit, within: view)
    }

    /// The transcript's own scrolling, and any scroll view around the
    /// transcript, wait for this drag to fail. A scroll view inside a row
    /// (a wide code block) doesn't: a drag that starts on one fails this
    /// one instead.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === pan, let collectionView,
              otherGestureRecognizer is UIPanGestureRecognizer,
              let otherView = otherGestureRecognizer.view as? UIScrollView
        else { return false }
        return otherView === collectionView || collectionView.isDescendant(of: otherView)
    }
}

/// The capsule at the top of a conversation that comes in as the reader pulls
/// past the message times: "Pull for details", then "Release for details" once letting go opens it.
@MainActor
final class TranscriptDetailsHint: UIView {
    static let pullText = "Pull for details"
    static let releaseText = "Release for details"

    private let icon = UIImageView(image: UIImage(systemName: "gauge.with.dots.needle.67percent"))
    let label = UILabel()
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        alpha = 0
        layer.cornerCurve = .continuous
        layer.borderWidth = 1 / UIScreen.main.scale
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        label.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        label.adjustsFontForContentSizeCategory = false
        label.text = Self.pullText
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(label)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
        style(armed: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        // A border colour is a CGColor, which holds one appearance; resolving
        // it here keeps it right after a switch to dark mode.
        layer.borderColor = AgentPagePalette.UIColors.hairline.resolvedColor(with: traitCollection).cgColor
    }

    /// Shows the hint `progress` of the way in (0 hidden, 1 fully shown), in
    /// its released style once letting go opens the page.
    func show(progress: CGFloat, armed: Bool) {
        alpha = progress
        let scale = 0.9 + 0.1 * progress
        transform = CGAffineTransform(scaleX: scale, y: scale)
        style(armed: armed)
    }

    /// Fades the hint out as the rows spring back.
    func hide() {
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = 0
            self.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        }
    }

    private func style(armed: Bool) {
        label.text = armed ? Self.releaseText : Self.pullText
        backgroundColor = armed ? AgentPagePalette.UIColors.ink : AgentPagePalette.UIColors.card
        let ink = armed ? AgentPagePalette.UIColors.paper : AgentPagePalette.UIColors.inkSoft
        label.textColor = ink
        icon.tintColor = ink
    }
}
