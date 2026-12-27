import UIKit

/// A receipt for one of the person's own entries, drawn alongside its time.
///
/// The thread comes from prefrontal, the module on the computer that keeps
/// asks, so an entry that appears in it has reached the computer: it shows one
/// green tick. A second green tick joins it once `deliveredMs` says the
/// Alfonso's chat has the words. The desktop draws the same rule.
final class AskClarificationReceipt: UIView {
    private let time: UILabel
    private let ticks = UIImageView()
    private let button = UIButton(type: .custom)
    private let recipient: AskClarificationRecipient
    private let locale: Locale
    private let calendar: Calendar
    private let now: () -> Date
    private weak var presenter: UIViewController?
    private weak var bubble: AskClarificationReceiptBubble?
    private let markWidth = AskPageFonts.meta.pointSize
    private let gap: CGFloat = 5
    private var deliveredMs: Int64?

    convenience init(atMs: Int64, deliveredMs: Int64?, alfonsoName: String, locale: Locale,
                     calendar: Calendar = .autoupdatingCurrent, now: @escaping () -> Date, presenter: UIViewController? = nil) {
        self.init(atMs: atMs, deliveredMs: deliveredMs, recipient: .fonso(alfonsoName), locale: locale,
                  calendar: calendar, now: now, presenter: presenter)
    }

    init(atMs: Int64, deliveredMs: Int64?, recipient: AskClarificationRecipient, locale: Locale,
         calendar: Calendar = .autoupdatingCurrent, now: @escaping () -> Date, presenter: UIViewController? = nil) {
        self.recipient = recipient
        self.locale = locale
        self.calendar = calendar
        self.now = now
        self.presenter = presenter
        time = AskPageUI.text(Self.clock(atMs, locale: locale, calendar: calendar),
                             AskPageFonts.meta, AskPageUI.Palette.inkFaint)
        super.init(frame: .zero)
        accessibilityElementsHidden = true
        addSubview(time)
        ticks.tintColor = .systemGreen
        ticks.tintAdjustmentMode = .normal
        ticks.accessibilityIdentifier = "ask-clarification-ticks"
        addSubview(ticks)
        button.accessibilityIdentifier = "ask-clarification-receipt"
        button.addAction(UIAction { [weak self] _ in self?.showReceipt() }, for: .touchUpInside)
        update(deliveredMs: deliveredMs)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    func update(deliveredMs: Int64?) {
        self.deliveredMs = deliveredMs
        ticks.image = deliveredMs == nil ? Self.singleTick : Self.doubleTick
        let words = words()
        button.accessibilityLabel = "\(time.text ?? ""), \(words.prefix(1).lowercased())\(words.dropFirst())"
        bubble?.setWords(words)
    }

    /// Keep a full touch target inside the card without making the timestamp
    /// row measure taller or changing where the stamp sits.
    func installButton(in card: UIView) {
        let width = sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: 44)).width
        button.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(button)
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            button.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            button.widthAnchor.constraint(equalToConstant: max(44, width + 16)),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let stamp = time.sizeThatFits(CGSize(width: max(0, size.width - markWidth - gap), height: size.height))
        return CGSize(width: stamp.width + gap + markWidth, height: stamp.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let font = AskPageFonts.meta
        let baseline = bounds.midY + (font.ascender + font.descender) / 2
        time.frame = CGRect(x: 0, y: 0, width: max(0, bounds.width - markWidth - gap), height: bounds.height)
        ticks.frame = CGRect(x: bounds.width - markWidth, y: baseline - markWidth * 0.6,
                             width: markWidth, height: markWidth * 0.6)
    }

    private func showReceipt() {
        guard let presenter, presenter.presentedViewController == nil, ticks.window != nil else { return }
        let bubble = AskClarificationReceiptBubble(words: words())
        self.bubble = bubble
        bubble.modalPresentationStyle = .popover
        if let popover = bubble.popoverPresentationController {
            popover.sourceView = ticks
            popover.sourceRect = ticks.bounds
            popover.permittedArrowDirections = .up
            popover.backgroundColor = SendProblemCard.popoverTint
            popover.delegate = bubble.popoverDelegate
        }
        presenter.present(bubble, animated: true)
    }

    private func words() -> String {
        Self.words(deliveredMs: deliveredMs, alfonsoName: recipient, now: now(), locale: locale, calendar: calendar)
    }

    static func words(deliveredMs: Int64?, alfonsoName: String, now: Date, locale: Locale, calendar: Calendar) -> String {
        words(deliveredMs: deliveredMs, alfonsoName: .fonso(alfonsoName), now: now, locale: locale, calendar: calendar)
    }

    static func words(deliveredMs: Int64?, alfonsoName: AskClarificationRecipient, now: Date, locale: Locale, calendar: Calendar) -> String {
        guard let deliveredMs else { return String(localized: .Asks.talkSent) }
        let date = Date(timeIntervalSince1970: TimeInterval(deliveredMs) / 1_000)
        let time = clock(deliveredMs, locale: locale, calendar: calendar)
        if calendar.isDate(date, inSameDayAs: now) {
            let resource: LocalizedStringResource = switch alfonsoName {
            case let .fonso(name): .Asks.talkReached(name: name, time: time)
            case let .workerOf(name): .Asks.talkReachedWorkerOf(lead: name, time: time)
            case .unnamedWorker: .Asks.talkReachedTheWorker(time: time)
            case .unnamedFonso: .Asks.talkReachedTheFonso(time: time)
            }
            return String(localized: resource)
        }
        let day = formatter(locale: locale, calendar: calendar)
        day.setLocalizedDateFormatFromTemplate("MMMd")
        let stamp = day.string(from: date)
        let resource: LocalizedStringResource = switch alfonsoName {
        case let .fonso(name): .Asks.talkReachedDay(name: name, day: stamp, time: time)
        case let .workerOf(name): .Asks.talkReachedDayWorkerOf(lead: name, day: stamp, time: time)
        case .unnamedWorker: .Asks.talkReachedDayTheWorker(day: stamp, time: time)
        case .unnamedFonso: .Asks.talkReachedDayTheFonso(day: stamp, time: time)
        }
        return String(localized: resource)
    }

    private static func clock(_ ms: Int64, locale: Locale, calendar: Calendar) -> String {
        let format = formatter(locale: locale, calendar: calendar)
        format.timeStyle = .short
        return format.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1_000))
    }

    private static func formatter(locale: Locale, calendar: Calendar) -> DateFormatter {
        let format = DateFormatter()
        format.locale = locale
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        return format
    }

    // Both marks are template images of the same size, so the second tick
    // arriving never changes the width, the timestamp's baseline, or the height
    // of the turn. The single tick sits where the double's right-hand tick ends.
    static let singleTick: UIImage = tickImage { width, height, path in
        path.move(to: CGPoint(x: width * 0.33, y: height * 0.53))
        path.addLine(to: CGPoint(x: width * 0.53, y: height * 0.88))
        path.addLine(to: CGPoint(x: width * 0.93, y: height * 0.12))
    }

    static let doubleTick: UIImage = tickImage { width, height, path in
        path.move(to: CGPoint(x: width * 0.07, y: height * 0.53))
        path.addLine(to: CGPoint(x: width * 0.27, y: height * 0.88))
        path.addLine(to: CGPoint(x: width * 0.67, y: height * 0.12))
        path.move(to: CGPoint(x: width * 0.46, y: height * 0.68))
        path.addLine(to: CGPoint(x: width * 0.58, y: height * 0.88))
        path.addLine(to: CGPoint(x: width * 0.93, y: height * 0.12))
    }

    private static func tickImage(_ strokes: (CGFloat, CGFloat, UIBezierPath) -> Void) -> UIImage {
        let width = AskPageFonts.meta.pointSize
        let height = width * 0.6
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { _ in
            UIColor.black.setStroke()
            let path = UIBezierPath()
            path.lineWidth = width * 0.09
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            strokes(width, height, path)
            path.stroke()
        }.withRenderingMode(.alwaysTemplate)
    }
}

private final class AskClarificationReceiptBubble: UIViewController {
    // A popover holds its delegate weakly.
    let popoverDelegate = SendProblemPopoverDelegate()
    private let words = AskPageUI.text("", .systemFont(ofSize: 13), AskPageUI.Palette.ink)
    private let insets = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)

    init(words: String) {
        super.init(nibName: nil, bundle: nil)
        setWords(words)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = SendProblemCard.popoverTint
        view.addSubview(words)
    }

    func setWords(_ text: String) {
        words.text = text
        let fit = words.sizeThatFits(CGSize(width: 256, height: CGFloat.greatestFiniteMagnitude))
        preferredContentSize = CGSize(width: ceil(fit.width) + insets.left + insets.right,
                                      height: ceil(fit.height) + insets.top + insets.bottom)
        viewIfLoaded?.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        words.frame = view.bounds.inset(by: insets)
    }
}
