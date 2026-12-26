import Observation
import SubcChatAskSupport
import UIKit

/// The line above words that the Fonso wrote into the thread of an ask: which question they belong to. A tap opens the ask.
///
/// The question is read by the ask's id and can arrive after the row was drawn, so the line is always one line high.
@MainActor
final class TranscriptOnAskLine: UIControl {
    static let height: CGFloat = 20
    private let glyph = UIImageView(image: UIImage(systemName: "arrow.right",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
    private let label = UILabel()
    private var readQuestion: (@MainActor () -> String?)?
    private var fetch: (@MainActor () async -> Void)?
    private var hasFetched = false

    init(askID: String, open: ((String) -> Void)?) {
        super.init(frame: .zero)
        glyph.tintColor = AgentPagePalette.UIColors.inkFaint
        glyph.contentMode = .center
        label.font = .systemFont(ofSize: 13)
        label.textColor = AgentPagePalette.UIColors.inkSoft
        label.lineBreakMode = .byTruncatingTail
        addSubview(glyph)
        addSubview(label)
        isAccessibilityElement = true
        accessibilityIdentifier = "transcript-on-ask"
        accessibilityTraits = open == nil ? .staticText : .button
        accessibilityHint = open == nil ? nil : "Double-tap to open."
        isUserInteractionEnabled = open != nil
        addAction(UIAction { _ in open?(askID) }, for: .touchUpInside)
        show(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func observe(_ question: @escaping @MainActor () -> String?, fetch: @escaping @MainActor () async -> Void) {
        readQuestion = question
        self.fetch = fetch
        update()
    }

    private func update() {
        guard let readQuestion else { return }
        let question = withObservationTracking { readQuestion() } onChange: { [weak self] in
            Task { @MainActor in self?.update() }
        }
        show(question)
        if question == nil, !hasFetched, let fetch {
            hasFetched = true
            Task { await fetch() }
        }
    }

    private func show(_ question: String?) {
        let words = question?.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        label.text = words.isEmpty ? "On an ask" : "On the ask: \(words)"
        accessibilityLabel = label.text
    }

    override func accessibilityActivate() -> Bool {
        guard isUserInteractionEnabled else { return false }
        sendActions(for: .touchUpInside)
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glyph.frame = CGRect(x: 0, y: 0, width: 16, height: bounds.height)
        label.frame = CGRect(x: 22, y: 0, width: max(0, bounds.width - 22), height: bounds.height)
    }
}
