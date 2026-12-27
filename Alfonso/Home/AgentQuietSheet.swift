import UIKit

@MainActor final class AgentQuietSheet: UIViewController {
    private let kind: AgentQuiet.Kind
    private let name: String
    private let creature: UIImage?
    private let category: UIContentSizeCategory
    private let choices: [AgentQuietWords.Choice]
    private let now: () -> Date
    private let apply: (AgentQuietChange) -> Void
    private let stack = UIStackView()
    private var contentHeight: CGFloat = 240
    private var chose = false

    init(kind: AgentQuiet.Kind, name: String, creature: UIImage? = nil, state: AgentQuiet.State?, category: UIContentSizeCategory,
         now: @escaping () -> Date = Date.init,
         apply: @escaping (AgentQuietChange) -> Void) {
        self.kind = kind
        self.name = name
        self.creature = creature
        self.category = category
        choices = AgentQuietWords.choices(state: state)
        self.now = now
        self.apply = apply
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        sheetPresentationController?.prefersGrabberVisible = true
        sheetPresentationController?.preferredCornerRadius = 34
        sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
        sheetPresentationController?.detents = [.custom(identifier: .init("agent-quiet")) { [weak self] context in
            min(self?.contentHeight ?? 240, context.maximumDetentValue)
        }]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        traitOverrides.preferredContentSizeCategory = category
        view.backgroundColor = PaperPalette.paper
        view.accessibilityIdentifier = "agent-quiet-sheet-\(kind.rawValue)"
        let scroll = UIScrollView()
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 25),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -18),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36),
        ])
        let title = label(kind == .sleep ? String(localized: .Home.quietSheetSleep) : String(localized: .Home.quietSheetDisturb), style: .title3, weight: .semibold, color: PaperPalette.ink)
        title.accessibilityTraits.insert(.header)
        let subtitle = label(name, style: .subheadline, color: PaperPalette.inkSoft)
        InlineCreature.show(name: name, creature: creature, in: subtitle,
                            side: InlineCreature.scaled(InlineCreature.side, .subheadline, category))
        stack.addArrangedSubview(title)
        stack.setCustomSpacing(4, after: title)
        stack.addArrangedSubview(subtitle)
        stack.setCustomSpacing(16, after: subtitle)
        for choice in choices { stack.addArrangedSubview(button(choice)) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.width > 40 else { return }
        let size = stack.systemLayoutSizeFitting(CGSize(width: view.bounds.width - 36, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        let height = ceil(size.height) + 52
        guard contentHeight != height else { return }
        contentHeight = height
        sheetPresentationController?.invalidateDetents()
    }

    private func label(_ text: String, style: UIFont.TextStyle, weight: UIFont.Weight = .regular, color: UIColor) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = color
        label.numberOfLines = 0
        label.font = PaperText.font(style, category: category, weight: weight)
        return label
    }

    private func button(_ choice: AgentQuietWords.Choice) -> UIButton {
        let title = choice.title(for: kind, name: name)
        var config = UIButton.Configuration.filled()
        config.attributedTitle = AttributedString(title, attributes: AttributeContainer.font(
            PaperText.font(.subheadline, category: category, weight: .semibold)))
        config.titleAlignment = .center
        config.titleLineBreakMode = .byWordWrapping
        config.baseForegroundColor = PaperPalette.ink
        config.baseBackgroundColor = PaperPalette.card
        config.background.strokeWidth = 1
        config.background.strokeColor = PaperPalette.hairline
        config.cornerStyle = .capsule
        config.contentInsets = .init(top: 10, leading: 18, bottom: 10, trailing: 18)
        let button = UIButton(configuration: config)
        button.accessibilityLabel = title
        button.titleLabel?.numberOfLines = 0
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { [weak self] _ in
            guard let self, !chose, let change = choice.change(for: kind, now: now()) else { return }
            chose = true
            apply(change)
            dismiss(animated: true)
        }, for: .touchUpInside)
        return button
    }
}
