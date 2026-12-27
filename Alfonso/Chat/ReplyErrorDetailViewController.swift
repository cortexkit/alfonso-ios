import UIKit

/// The phone's explanation stays separate from the provider's recorded words.
@MainActor
final class ReplyErrorDetailViewController: UIViewController {
    private let explanation: String
    private let message: String
    private let statusCode: Int?
    private let sourceLabel: String?

    convenience init(error: AgentTranscriptError) {
        self.init(explanation: error.reportingText(), message: error.message,
                  statusCode: error.statusCode, sourceLabel: nil)
    }

    convenience init(waitingMessage: TranscriptLastRun.Awaits.Message, title: String) {
        self.init(explanation: title, message: waitingMessage.text ?? "", statusCode: nil,
                  sourceLabel: waitingMessage.label)
    }

    private init(explanation: String, message: String, statusCode: Int?, sourceLabel: String?) {
        self.explanation = explanation
        self.message = message
        self.statusCode = statusCode
        self.sourceLabel = sourceLabel
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        sheetPresentationController?.prefersGrabberVisible = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = explanation
        view.backgroundColor = AgentPagePalette.UIColors.paper

        let heading = UILabel()
        heading.text = title
        heading.numberOfLines = 0
        heading.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .semibold))
        heading.adjustsFontForContentSizeCategory = true
        heading.textColor = AgentPagePalette.UIColors.ink
        heading.accessibilityTraits = .header

        let done = UIButton(type: .system)
        var configuration = UIButton.Configuration.filled()
        configuration.title = String(localized: .Chat.replyErrorDone)
        configuration.baseBackgroundColor = AgentPagePalette.UIColors.ink
        configuration.baseForegroundColor = AgentPagePalette.UIColors.paper
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18)
        done.configuration = configuration
        done.setContentHuggingPriority(.required, for: .horizontal)
        done.setContentCompressionResistancePriority(.required, for: .horizontal)
        done.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)

        let bar = UIStackView(arrangedSubviews: [heading, done])
        bar.spacing = 12
        bar.alignment = .top
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        if let statusCode {
            let status = UILabel()
            status.text = String(localized: .Chat.replyErrorStatus(code: String(statusCode)))
            status.font = .preferredFont(forTextStyle: .subheadline)
            status.adjustsFontForContentSizeCategory = true
            status.textColor = AgentPagePalette.UIColors.inkSoft
            stack.addArrangedSubview(status)
        }

        if let sourceLabel {
            let source = UILabel()
            source.text = sourceLabel
            source.numberOfLines = 0
            source.font = .preferredFont(forTextStyle: .subheadline)
            source.adjustsFontForContentSizeCategory = true
            source.textColor = AgentPagePalette.UIColors.inkSoft
            stack.addArrangedSubview(source)
        }

        let quote = UITextView()
        quote.text = message
        quote.font = .preferredFont(forTextStyle: .body)
        quote.adjustsFontForContentSizeCategory = true
        quote.textColor = AgentPagePalette.UIColors.ink
        quote.backgroundColor = .clear
        quote.isEditable = false
        quote.isSelectable = true
        quote.isScrollEnabled = false
        quote.textContainerInset = .zero
        quote.textContainer.lineFragmentPadding = 0
        let rule = UIView()
        rule.backgroundColor = AgentPagePalette.UIColors.inkSoft
        rule.translatesAutoresizingMaskIntoConstraints = false
        let quoted = UIView()
        quoted.addSubview(rule)
        quote.translatesAutoresizingMaskIntoConstraints = false
        quoted.addSubview(quote)
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo: quoted.leadingAnchor),
            rule.topAnchor.constraint(equalTo: quoted.topAnchor),
            rule.bottomAnchor.constraint(equalTo: quoted.bottomAnchor),
            rule.widthAnchor.constraint(equalToConstant: 2),
            quote.leadingAnchor.constraint(equalTo: rule.trailingAnchor, constant: 10),
            quote.trailingAnchor.constraint(equalTo: quoted.trailingAnchor),
            quote.topAnchor.constraint(equalTo: quoted.topAnchor),
            quote.bottomAnchor.constraint(equalTo: quoted.bottomAnchor),
        ])
        stack.addArrangedSubview(quoted)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 14),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
        ])
    }
}
