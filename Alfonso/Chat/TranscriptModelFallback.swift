import UIKit
import Observation

extension SessionRouteClient {
    /// Details can open before the chat has its first reply. A newer read
    /// wins even if it reported that the temporary model is no longer active.
    @MainActor func readInitialFallback(harness: String, session: String) async {
        let presentation = lifetime.readPresentation
        guard presentation.headRevision == 0, !presentation.isDenied, lifetime.permitsReads,
              let data = try? await call(method: FedOperation.sessionDetails.rawValue,
                                         params: ["session": session, "harness": harness]),
              !Task.isCancelled, lifetime.permitsReads, !presentation.isDenied,
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        presentation.acceptHead(ModelFallbackRound.decode(fields["fallback"]), ifUnchangedSince: 0)
    }
}

/// A temporary substitution for the plan, not an attribution on a saved reply.
/// The runner can extend or end it, so neither the idle clock nor the number
/// of replies left predicts when the plan will answer again.
struct ModelFallbackRound: Equatable, Sendable {
    let requested: String
    let answered: String
    enum Refusal: String, Sendable { case bio, cyber }
    var refusal: Refusal? = nil

    static func decode(_ raw: Any?) -> Self? {
        guard let fields = raw as? [String: Any],
              let requested = fields["requested"] as? String, !requested.isEmpty,
              let answered = fields["answered"] as? String, !answered.isEmpty, requested != answered,
              let until = fields["until"] as? String, !until.isEmpty,
              timestamp(fields["sinceMs"]), until != "idle" || timestamp(fields["untilMs"])
        else { return nil }
        return Self(requested: requested, answered: answered,
                    refusal: (fields["category"] as? String).flatMap(Refusal.init(rawValue:)))
    }

    private static func timestamp(_ raw: Any?) -> Bool {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let ms = Int64(exactly: number.doubleValue) else { return false }
        return ms >= 0
    }

    struct Words: Equatable {
        let requested: String
        let answered: String
        let refusal: Refusal?
        var line: String { String(localized: .Chat.fallbackLine(model: answered)) }
        var explanation: String {
            switch refusal {
            case .cyber: String(localized: .Chat.fallbackExplainedCyber(model: answered, chosen: requested))
            case .bio: String(localized: .Chat.fallbackExplainedRefused(model: answered, chosen: requested))
            case nil: String(localized: .Chat.fallbackExplained(model: answered))
            }
        }
    }

    @MainActor func words(names: ModelNamesStore?) -> Words {
        func label(_ id: String) -> String {
            if let answer = names?.answer(for: id) { return answer.name ?? id }
            return AgentHistoryPresentation.modelName(id: id).model
        }
        return Words(requested: label(requested), answered: label(answered), refusal: refusal)
    }
}

/// Stands under the title, outside the scrolling rows. A name from the model
/// catalog can arrive later without moving the conversation.
@MainActor final class ModelFallbackBadge: UIControl {
    private let name = UILabel()
    private let flag = UILabel()
    var round: ModelFallbackRound?
    var openContext: (() -> Void)? {
        didSet {
            isUserInteractionEnabled = openContext != nil
            accessibilityTraits = isUserInteractionEnabled ? .button : .staticText
            accessibilityHint = isUserInteractionEnabled ? String(localized: .Chat.fallbackOpens) : nil
        }
    }
    private var category: UIContentSizeCategory?
    var clearance: CGFloat { bounds.height + 8 }

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "chat-model-fallback"
        addTarget(self, action: #selector(open), for: .touchUpInside)
        backgroundColor = PaperPalette.card
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.75
        name.textColor = PaperPalette.ink
        name.lineBreakMode = .byTruncatingMiddle
        flag.text = String(localized: .Chat.fallbackFlag)
        flag.textAlignment = .center
        flag.textColor = PaperPalette.warning
        flag.backgroundColor = PaperPalette.amberWash
        flag.clipsToBounds = true
        addSubview(name)
        addSubview(flag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    @objc private func open() { openContext?() }

    override func accessibilityActivate() -> Bool {
        guard let openContext else { return false }
        openContext()
        return true
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: 0, dy: min(0, (bounds.height - 44) / 2)).contains(point)
    }

    func show(_ words: ModelFallbackRound.Words) {
        name.text = words.answered + " ·"
        accessibilityLabel = "\(words.answered), \(String(localized: .Chat.fallbackFlag))"
    }

    func place(in bounds: CGRect, top: CGFloat) {
        layer.borderColor = PaperPalette.amberLine.resolvedColor(with: traitCollection).cgColor
        if category != traitCollection.preferredContentSizeCategory {
            category = traitCollection.preferredContentSizeCategory
            let metrics = UIFontMetrics(forTextStyle: .caption1)
            name.font = metrics.scaledFont(for: .systemFont(ofSize: 12, weight: .medium), compatibleWith: traitCollection)
            flag.font = metrics.scaledFont(for: .systemFont(ofSize: 11, weight: .semibold), compatibleWith: traitCollection)
        }
        let height = ceil(max(name.font.lineHeight, flag.font.lineHeight)) + 8
        let flagWidth = ceil(flag.intrinsicContentSize.width) + 12
        let width = min(max(0, bounds.width - 24), ceil(name.intrinsicContentSize.width) + flagWidth + 24)
        let right = min(flagWidth, max(0, width - 10))
        frame = CGRect(x: bounds.midX - width / 2, y: top + 2, width: width, height: height)
        layer.cornerRadius = height / 2
        name.frame = CGRect(x: 10, y: 0, width: max(0, width - 22 - right), height: height)
        flag.frame = CGRect(x: width - 4 - right, y: 3, width: right, height: height - 6)
        flag.layer.cornerRadius = flag.bounds.height / 2
    }
}

extension AlfonChatViewController {
    func observeModelFallback() {
        guard let lifetime = routeLifetime, lifetime.permitsReads else {
            updateModelFallback(nil)
            return
        }
        let words = withObservationTracking {
            lifetime.readPresentation.fallback?.words(names: fallbackNames)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeModelFallback() }
        }
        if let round = lifetime.readPresentation.fallback, fallbackBadge?.round != round {
            fallbackNames.noteAppeared(round.requested)
            fallbackNames.noteAppeared(round.answered)
        }
        updateModelFallback(words)
    }

    private func updateModelFallback(_ words: ModelFallbackRound.Words?) {
        guard words != nil || fallbackBadge != nil else { return }
        if let words {
            let badge = fallbackBadge ?? ModelFallbackBadge()
            if badge.superview == nil { view.insertSubview(badge, aboveSubview: emptyStateView) }
            fallbackBadge = badge
            badge.openContext = openAgentContext
            badge.round = routeLifetime?.readPresentation.fallback
            badge.show(words)
            placeModelFallback()
        } else {
            fallbackBadge?.openContext = nil
            fallbackBadge?.removeFromSuperview()
            fallbackBadge = nil
            placeModelFallback()
        }
        showCreaturePanelData()
        _ = collectionController.updateInsets(
            topInset: bannerHeight + TranscriptCollectionMetrics.edgePadding + view.safeAreaInsets.top,
            bottomInset: transcriptBottomInset)
    }

    func placeModelFallback() {
        fallbackBadge?.place(in: view.bounds, top: view.safeAreaInsets.top + unreadableHeight)
        if let detailsHintTop, detailsHintTop.constant != bannerHeight + 12 {
            detailsHintTop.constant = bannerHeight + 12
        }
    }
}

/// The model requested for a reply and the different model that answered it.
struct TranscriptModelFallback: Codable, Equatable, Hashable, Sendable {
    let requested: String
    let answered: String
    let by: String?
    let category: String?
    let cause: String?

    init(requested: String, answered: String, by: String? = nil, category: String? = nil, cause: String? = nil) {
        self.requested = requested
        self.answered = answered
        self.by = by
        self.category = category
        self.cause = cause
    }

    static func decode(_ raw: Any?) -> Self? {
        guard let object = raw as? [String: Any],
              let requested = object["requested"] as? String,
              let answered = object["answered"] as? String,
              requested != answered else { return nil }
        return Self(requested: requested, answered: answered, by: object["by"] as? String,
                    category: object["category"] as? String, cause: object["cause"] as? String)
    }

    @MainActor
    func sentence(names: ModelNamesStore?) -> String {
        func label(_ id: String) -> String {
            guard let answer = names?.answer(for: id), answer.name != nil else { return id }
            return answer.line
        }
        let (model, chosen) = (label(answered), label(requested))
        let words: LocalizedStringResource = switch (cause, category == "cyber") {
        case ("refused_here", false): .Chat.fallbackRefusedThis(model: model, chosen: chosen)
        case ("refused_here", true): .Chat.fallbackRefusedThisCyber(model: model, chosen: chosen)
        case ("round", false): .Chat.fallbackRefusedEarlier(model: model, chosen: chosen)
        case ("round", true): .Chat.fallbackRefusedEarlierCyber(model: model, chosen: chosen)
        default: .Chat.fallbackAnswered(model: model, chosen: chosen)
        }
        return String(localized: words)
    }
}

/// Catalog answers replace only the words, never the box reserved before insertion.
@MainActor
final class TranscriptModelFallbackView: UILabel {
    private static let noteFont = UIFont.systemFont(ofSize: 12)
    private static let lineHeight = ceil(noteFont.lineHeight)
    private let fallback: TranscriptModelFallback
    private let names: ModelNamesStore?

    static func height(for fallback: TranscriptModelFallback, width: CGFloat) -> CGFloat {
        // Size the raw IDs so a catalog answer can replace the words without moving the row.
        let raw = fallback.sentence(names: nil) as NSString
        let bounds = raw.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: noteFont], context: nil)
        return bounds.height > lineHeight ? 2 * lineHeight : lineHeight
    }

    init(fallback: TranscriptModelFallback, names: ModelNamesStore?) {
        self.fallback = fallback
        self.names = names
        super.init(frame: .zero)
        font = Self.noteFont
        textColor = .secondaryLabel
        numberOfLines = 2
        lineBreakMode = .byTruncatingTail
        isAccessibilityElement = true
        accessibilityIdentifier = "transcript-model-fallback"
        followNames()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        followNames()
        names?.noteAppeared(fallback.requested)
        names?.noteAppeared(fallback.answered)
    }

    private func followNames() {
        withObservationTracking {
            let sentence = fallback.sentence(names: names)
            text = sentence
            accessibilityLabel = sentence
        } onChange: { [weak self] in
            Task { @MainActor in self?.followNames() }
        }
    }
}
