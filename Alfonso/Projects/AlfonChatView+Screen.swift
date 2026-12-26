import Observation
import UIKit
/// Softens the conversation into the screen's bottom edge.
///
/// The conversation runs the full height of the screen and scrolls BEHIND the
/// message bar, so without this a line of text is cut in half by the display's
/// edge and another sits at full strength beside the bar, competing with it.
///
/// A gradient rather than a hard edge, and deliberately NOT opaque: the bar is
/// glass, and glass draws what is behind it. Fading all the way to solid would
/// leave the capsule sampling a flat fill and reading as a grey slab, which is
/// the defect that made this bar look like plastic. The fade lands around nine
/// tenths, quieting the text without erasing the variation the capsule refracts.
final class TranscriptEdgeScrim: UIView {
    private let gradient = CAGradientLayer()

    init() {
        super.init(frame: .zero)
        // Decoration over a scrolling list: a touch here belongs to the
        // conversation underneath.
        isUserInteractionEnabled = false
        layer.addSublayer(gradient)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        // CGColor carries no appearance of its own, so a colour resolved once
        // stays light after a switch to dark. Resolved on every layout, which is
        // also when a style change arrives.
        let page = AgentPagePalette.UIColors.paper.resolvedColor(with: traitCollection)
        // Stops well short of solid at the bottom edge. Reaching nine tenths
        // turned the last strip of screen into a white band: text was still
        // scrolling through it, and none of it could be seen. A fade is meant to
        // say the conversation continues past the edge, which it cannot do if
        // nothing is left to continue.
        gradient.colors = [
            page.withAlphaComponent(0).cgColor,
            page.withAlphaComponent(0.3).cgColor,
            page.withAlphaComponent(0.65).cgColor,
        ]
        gradient.locations = [0, 0.5, 1]
        // Placed without animation: the height follows the bar, which moves with
        // the keyboard, and an implicitly animated gradient lags behind the bar
        // it is meant to sit under.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }
}

/// Sizes the chat before its collection measures rows, keeping the composer and transcript aligned.
@MainActor
final class ChatDetailColumn {
    private weak var host: UIViewController?
    private weak var wiring: ChatLevelWiring?
    private let limit: NSLayoutConstraint
    private let sizing: [NSLayoutConstraint]
    private var preferredWidth: CGFloat?

    init(chat: AlfonChatViewController, in host: UIViewController, available: UILayoutGuide) {
        self.host = host
        wiring = chat.levelWiring
        let body = chat.view!
        limit = body.widthAnchor.constraint(lessThanOrEqualToConstant: 0)
        let fill = body.widthAnchor.constraint(equalTo: available.widthAnchor)
        fill.priority = .defaultHigh
        sizing = [
            body.centerXAnchor.constraint(equalTo: available.centerXAnchor),
            body.widthAnchor.constraint(lessThanOrEqualTo: available.widthAnchor),
            fill,
        ]
        NSLayoutConstraint.activate(sizing)
        observeWidth()
    }

    private func observeWidth() {
        let points = withObservationTracking {
            let id = wiring?.width
            return wiring?.table?.widths.first { $0.id == id }?.points
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeWidth() }
        }
        preferredWidth = points.map { CGFloat($0) }
        updateLimit()
    }

    func updateLimit() {
        let traits = host?.traitCollection
        if traits?.userInterfaceIdiom == .pad, traits?.horizontalSizeClass == .regular, let preferredWidth {
            // Rows already inset their content on both sides. Cap what is drawn between those margins.
            limit.constant = preferredWidth + 2 * TranscriptRowView.horizontalPadding
            limit.isActive = true
        } else {
            limit.isActive = false
        }
    }

    func detach() {
        NSLayoutConstraint.deactivate(sizing + [limit])
    }
}

/// Keeps the title visible until both the delayed read and any stream switch finish.
@MainActor
@Observable
final class ConversationFreshness {
    var checkingRead = false
    var switchingTranscript = false
    var isCheckingConversationFreshness: Bool { checkingRead || switchingTranscript }
}

enum ConversationTitleTypography {
    static func nameFont(compatibleWith traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold),
            maximumPointSize: 21, compatibleWith: traits)
    }
}

/// The two-line title used by the home shells while a chat checks its held copy.
final class ConversationFreshnessTitleView: UIStackView {
    let nameLabel = UILabel()
    private let caption = UILabel()
    private var observation = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        nameLabel.textAlignment = .center
        caption.text = AlfonChatViewController.freshnessIndicatorText
        caption.textColor = .secondaryLabel

        let spinner = UIActivityIndicatorView(style: .medium)
        let spinnerBox = UIView()
        spinner.center = CGPoint(x: 6, y: 6)
        spinner.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        spinner.startAnimating()
        spinnerBox.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinnerBox.widthAnchor.constraint(equalToConstant: 12),
            spinnerBox.heightAnchor.constraint(equalToConstant: 12),
        ])
        let line = UIStackView(arrangedSubviews: [spinnerBox, caption])
        line.alignment = .center
        line.spacing = 4
        axis = .vertical
        alignment = .center
        addArrangedSubview(nameLabel)
        addArrangedSubview(line)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        isHidden = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not from a nib") }

    func updateCaptionFont(compatibleWith traits: UITraitCollection) {
        let standard = UIFont.preferredFont(forTextStyle: .caption2,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        let largest = UIFont.preferredFont(forTextStyle: .caption2,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .extraExtraExtraLarge))
        caption.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
            for: standard, maximumPointSize: largest.pointSize, compatibleWith: traits)
    }

    func updateAccessibility(of button: UIButton) {
        button.accessibilityValue = isHidden ? nil : caption.text
        button.largeContentTitle = nameLabel.text.map { name in
            isHidden ? name : "\(name), \(AlfonChatViewController.freshnessIndicatorText)"
        }
    }

    func stopFollowing() { observation += 1 }

    func follow(_ freshness: ConversationFreshness?, onChange: @escaping @MainActor () -> Void) {
        stopFollowing()
        if let freshness { observe(freshness, generation: observation, onChange: onChange) }
    }

    private func observe(_ freshness: ConversationFreshness, generation: Int, onChange: @escaping @MainActor () -> Void) {
        withObservationTracking {
            _ = freshness.isCheckingConversationFreshness
        } onChange: { [weak self, weak freshness] in
            Task { @MainActor in
                guard let self, let freshness, self.observation == generation else { return }
                self.observe(freshness, generation: generation, onChange: onChange)
                onChange()
            }
        }
    }
}

/// Owns the delayed reveal independently of the transcript read implementation.
/// Completion always cancels the pending reveal, so success and failure retire the
/// same transient state before either terminal result is rendered.
@MainActor
final class ConversationFreshnessOverrun {
    private let delay: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let onVisibilityChange: (Bool) -> Void
    private var revealTask: Task<Void, Never>?
    private var generation = 0
    private(set) var isVisible = false

    init(delay: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         onVisibilityChange: @escaping (Bool) -> Void = { _ in }) {
        self.delay = delay
        self.sleep = sleep
        self.onVisibilityChange = onVisibilityChange
    }

    func begin() {
        finish()
        generation += 1
        revealTask = Task { [weak self, delay, sleep] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            isVisible = true
            onVisibilityChange(true)
        }
    }

    func finish() {
        revealTask?.cancel()
        revealTask = nil
        guard isVisible else { return }
        isVisible = false
        onVisibilityChange(false)
    }
}
