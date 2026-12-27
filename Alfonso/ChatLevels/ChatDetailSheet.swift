import Observation
import UIKit

/// A chat chooses its own level; Advanced changes that level in every chat.
@MainActor
final class ChatDetailSheet: UIViewController, UIPopoverPresentationControllerDelegate {
    private static let popoverWidth: CGFloat = 380
    private let levelKey: ChatLevelStore.LevelKey
    private let agentName: String
    private let table: ChatLevelsTable
    private let levelStore: ChatLevelStore
    private let tuningStore: ChatLevelTuningStore
    private let computerSavviness: () -> Int?

    private let heading = ChatDetailUI.label(.title2, weight: .semibold)
    private let header = UIStackView()
    private let scroll = UIScrollView()
    private let body = UIStackView()
    private let sentence = ChatDetailUI.label(.subheadline)
    private let reset = ChatDetailUI.textButton(String(localized: .ChatLevels.detailReset), style: .subheadline, id: "chat-detail.reset")
    private let summary = UIStackView()
    private let widthRow = UIStackView()
    private let widthSetting = UIStackView()
    private let advancedButton = UIButton(type: .system)
    private lazy var advanced = ChatDetailAdvancedView(table: table) { [weak self] change in self?.updateValues(change) }
    private lazy var stops = ChatDetailStops(levels: table.levels) { [weak self] id in
        guard let self else { return }
        levelStore.pick(id, forKey: levelKey)
        refresh()
    }
    private var widthButtons: [UIButton] = []
    private var advancedOpen = false
    /// What the sheet last showed. Picking a level refreshes the sheet for
    /// the tap and again when the stores report the change; the second
    /// finds nothing new to show.
    private struct Shown: Equatable {
        let level: String
        let values: ChatLevelsTable.Values
        let changed: Bool
        let width: String
        let textSize: UIContentSizeCategory
    }
    private var shown: Shown?
    private var showsWidth = false
    private weak var host: UIViewController?
    private weak var barGear: UIBarButtonItem?

    init(
        levelKey: ChatLevelStore.LevelKey, agentName: String, table: ChatLevelsTable, levelStore: ChatLevelStore,
        tuningStore: ChatLevelTuningStore, computerSavviness: @escaping () -> Int?
    ) {
        self.levelKey = levelKey
        self.agentName = agentName
        self.table = table
        self.levelStore = levelStore
        self.tuningStore = tuningStore
        self.computerSavviness = computerSavviness
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Present from a gear backed by a view. On regular-width iPad the arrow points at its bounds.
    func present(from host: UIViewController, anchoredTo gear: UIView, animated: Bool = true) {
        present(from: host, animated: animated) { popover in
            popover.sourceView = gear
            popover.sourceRect = gear.bounds
        }
    }

    /// Present from a navigation bar gear. Use its visible frame to put the popover below the gear.
    func present(from host: UIViewController, anchoredTo gear: UIBarButtonItem, animated: Bool = true) {
        barGear = gear
        present(from: host, animated: animated) { positionPopover($0, below: gear, in: host) }
    }

    private func positionPopover(_ popover: UIPopoverPresentationController, below gear: UIBarButtonItem, in host: UIViewController) {
        let anchor = host.view.window ?? host.view!
        guard let frame = gear.frame(in: anchor), !frame.isEmpty else {
            popover.sourceItem = gear
            return
        }
        popover.sourceItem = nil
        popover.sourceView = anchor
        popover.sourceRect = frame
    }

    private func present(
        from host: UIViewController, animated: Bool, anchor: (UIPopoverPresentationController) -> Void
    ) {
        self.host = host
        showsWidth = Self.usesPopover(host.traitCollection)
        modalPresentationStyle = showsWidth ? .popover : .pageSheet
        if let popover = popoverPresentationController {
            popover.delegate = self
            popover.permittedArrowDirections = .up
            popover.backgroundColor = PaperPalette.paper
            anchor(popover)
        }
        loadViewIfNeeded()
        updateWidthVisibility()
        if showsWidth { fitPopover() } else { configureSheet(sheetPresentationController) }
        host.present(self, animated: animated)
    }

    private static func usesPopover(_ traits: UITraitCollection) -> Bool {
        traits.userInterfaceIdiom == .pad && traits.horizontalSizeClass == .regular
    }

    func adaptivePresentationStyle(
        for controller: UIPresentationController, traitCollection: UITraitCollection
    ) -> UIModalPresentationStyle {
        Self.usesPopover(traitCollection) ? .none : .pageSheet
    }

    func presentationController(
        _ presentationController: UIPresentationController, willPresentWithAdaptiveStyle style: UIModalPresentationStyle,
        transitionCoordinator: (any UIViewControllerTransitionCoordinator)?
    ) {
        guard let popover = presentationController as? UIPopoverPresentationController else { return }
        showsWidth = style == .none
        updateWidthVisibility()
        if showsWidth { fitPopover() } else { configureSheet(popover.adaptiveSheetPresentationController) }
    }

    private func configureSheet(_ sheet: UISheetPresentationController?) {
        sheet?.detents = [.medium(), .large()]
        sheet?.selectedDetentIdentifier = advancedOpen ? .large : .medium
        sheet?.prefersGrabberVisible = true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper

        heading.text = String(localized: .ChatLevels.chatDetail)
        heading.accessibilityTraits.insert(.header)
        heading.accessibilityIdentifier = "chat-detail.title"
        heading.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        header.addArrangedSubview(heading)
        header.isLayoutMarginsRelativeArrangement = true

        let intro = ChatDetailUI.label(.subheadline, color: PaperPalette.inkSoft, maximumPointSize: 27)
        intro.text = String(localized: .ChatLevels.chatDetailAbout(agent: agentName))
        reset.configuration?.background.backgroundColor = PaperPalette.card
        reset.configuration?.background.backgroundInsets = .init(top: 7, leading: 0, bottom: 7, trailing: 0)
        reset.configuration?.background.strokeColor = PaperPalette.hairline
        reset.configuration?.background.strokeWidth = 1
        reset.configuration?.contentInsets = .init(top: 0, leading: 9, bottom: 0, trailing: 9)
        reset.setContentHuggingPriority(.required, for: .horizontal)
        reset.setContentCompressionResistancePriority(.required, for: .horizontal)
        reset.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            tuningStore.reset(currentLevelID)
            refresh()
        }, for: .touchUpInside)
        summary.alignment = .center
        summary.spacing = 8
        summary.addArrangedSubview(sentence)
        summary.addArrangedSubview(reset)
        buildWidthRow()
        configureAdvancedButton()

        body.axis = .vertical
        body.spacing = 12
        body.isLayoutMarginsRelativeArrangement = true
        body.directionalLayoutMargins = .init(top: 14, leading: 20, bottom: 24, trailing: 20)
        [intro, stops, summary, ChatDetailUI.rule(), advancedButton].forEach(body.addArrangedSubview)
        body.setCustomSpacing(0, after: advancedButton)
        updateWidthVisibility()

        let barRule = ChatDetailUI.rule()
        for child in [header, barRule, scroll] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        scroll.accessibilityIdentifier = "chat-detail.scroll"
        body.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(body)
        let safe = view.safeAreaLayoutGuide
        let content = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: safe.topAnchor),
            header.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            barRule.topAnchor.constraint(equalTo: header.bottomAnchor),
            barRule.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            barRule.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: barRule.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            body.topAnchor.constraint(equalTo: content.topAnchor),
            body.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            body.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _: UITraitCollection) in
            self.updateTextLayout()
            self.refresh()
        }
        updateTextLayout()
        trackValues()
    }

    override func accessibilityPerformEscape() -> Bool {
        guard presentingViewController != nil else { return false }
        dismiss(animated: true)
        return true
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self else { return }
            if let barGear, let host, let popover = popoverPresentationController {
                positionPopover(popover, below: barGear, in: host)
            }
            fitPopover()
        }
    }

    private func updateWidthVisibility() {
        if showsWidth {
            if widthRow.superview == nil, let index = body.arrangedSubviews.firstIndex(of: advancedButton) {
                body.insertArrangedSubview(widthRow, at: index)
            }
        } else {
            widthRow.removeFromSuperview()
        }
    }

    private func updateTextLayout() {
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        header.directionalLayoutMargins = .init(top: large ? 16 : 12, leading: 20, bottom: large ? 16 : 4, trailing: 12)
        summary.axis = large ? .vertical : .horizontal
        summary.alignment = large ? .leading : .center
        reset.configuration?.attributedTitle = ChatDetailUI.title(String(localized: .ChatLevels.detailReset), font: ChatDetailUI.font(.subheadline, maximum: 27, traits: traitCollection))
        widthSetting.axis = large ? .vertical : .horizontal
        widthSetting.alignment = large ? .fill : .center
    }

    private func buildWidthRow() {
        let label = ChatDetailUI.label(.subheadline, weight: .semibold, maximumPointSize: 27)
        label.text = String(localized: .ChatLevels.detailWidth)
        label.accessibilityTraits.insert(.header)
        widthButtons = table.widths.map { width in
            let button = ChatDetailUI.textButton(width.label, style: .footnote, id: "chat-detail.width.\(width.id)")
            button.accessibilityValue = String(localized: .ChatLevels.detailWidthPoints(points: SentenceValues().number(width.points, decimals: 0...2)))
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                levelStore.setWidth(width.id, forKey: levelKey)
                refresh()
            }, for: .touchUpInside)
            return button
        }
        let choices = UIStackView(arrangedSubviews: widthButtons)
        choices.distribution = .fillProportionally
        choices.backgroundColor = PaperPalette.bubble
        choices.layer.cornerRadius = 12
        widthRow.axis = .vertical
        widthRow.spacing = 4
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        widthSetting.spacing = 12
        widthSetting.addArrangedSubview(label)
        widthSetting.addArrangedSubview(choices)
        widthRow.addArrangedSubview(widthSetting)
        widthRow.addArrangedSubview(ChatDetailUI.rule())
    }

    private func configureAdvancedButton() {
        var config = UIButton.Configuration.plain()
        config.title = String(localized: .ChatLevels.detailAdvanced)
        config.image = UIImage(systemName: advancedOpen ? "chevron.down" : "chevron.right")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        config.imagePlacement = .trailing
        config.imagePadding = 12
        config.baseForegroundColor = PaperPalette.ink
        config.contentInsets = .zero
        advancedButton.configuration = config
        advancedButton.contentHorizontalAlignment = .fill
        advancedButton.accessibilityIdentifier = "chat-detail.advanced"
        advancedButton.accessibilityValue = advancedOpen ? String(localized: .ChatLevels.detailExpanded) : String(localized: .ChatLevels.detailCollapsed)
        advancedButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        advancedButton.addAction(UIAction { [weak self] _ in self?.toggleAdvanced() }, for: .touchUpInside)
    }

    private func toggleAdvanced() {
        advancedOpen.toggle()
        if advancedOpen {
            fillAdvanced()
            body.addArrangedSubview(advanced)
        } else {
            advanced.removeFromSuperview()
        }
        updateAdvancedButton()
        if showsWidth {
            fitPopover()
        } else {
            let sheet = sheetPresentationController ?? popoverPresentationController?.adaptiveSheetPresentationController
            sheet?.animateChanges { sheet?.selectedDetentIdentifier = advancedOpen ? .large : .medium }
        }
    }

    private func updateAdvancedButton() {
        advancedButton.configuration?.image = UIImage(systemName: advancedOpen ? "chevron.down" : "chevron.right")
        advancedButton.configuration?.attributedTitle = ChatDetailUI.title(
            String(localized: .ChatLevels.detailAdvanced), font: ChatDetailUI.font(.headline, weight: .semibold, maximum: 28, traits: traitCollection)
        )
        advancedButton.accessibilityValue = advancedOpen ? String(localized: .ChatLevels.detailExpanded) : String(localized: .ChatLevels.detailCollapsed)
    }

    private func fitPopover() {
        guard showsWidth, isViewLoaded else { return }
        let fitting = body.systemLayoutSizeFitting(CGSize(width: Self.popoverWidth, height: 0),
                                                   withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        let headerHeight = max(44, heading.intrinsicContentSize.height) + header.layoutMargins.top + header.layoutMargins.bottom
        let availableHeight = max(300, (host?.view.bounds.height ?? 820) - 140)
        let size = CGSize(width: Self.popoverWidth, height: min(availableHeight, ceil(fitting.height + headerHeight + 1)))
        if preferredContentSize != size { preferredContentSize = size }
    }

    private var currentLevelID: String { levelStore.level(forKey: levelKey, computerSavviness: computerSavviness()) }

    /// Advanced shows the current level's values. It is made and filled only
    /// while it shows: most visits to the sheet never open it.
    private func fillAdvanced() {
        let id = currentLevelID
        guard let level = table.levels.first(where: { $0.id == id }), let values = tuningStore.values(for: id) else { return }
        advanced.apply(values, levelName: level.name)
    }

    private func updateValues(_ change: (inout ChatLevelsTable.Values) -> Void) {
        let id = currentLevelID
        guard var values = tuningStore.values(for: id) else { return }
        change(&values)
        tuningStore.set(values, for: id)
        refresh()
    }

    private func trackValues() {
        withObservationTracking {
            refresh()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.trackValues() }
        }
    }

    private func refresh() {
        let id = currentLevelID
        guard let level = table.levels.first(where: { $0.id == id }), let values = tuningStore.values(for: id) else { return }
        let changed = tuningStore.changed(id)
        let widthID = levelStore.width(forKey: levelKey)
        let state = Shown(level: id, values: values, changed: changed, width: widthID,
                          textSize: traitCollection.preferredContentSizeCategory)
        guard state != shown else { return }
        shown = state
        let detail = changed ? String(localized: .ChatLevels.detailChanged) : level.sentence.replacingOccurrences(of: "{agent}", with: agentName)
        let font = ChatDetailUI.font(.subheadline, maximum: 27, traits: traitCollection)
        let titleFont = ChatDetailUI.font(.subheadline, weight: .semibold, maximum: 27, traits: traitCollection)
        let text = NSMutableAttributedString(string: "\(level.name): ", attributes: [.font: titleFont, .foregroundColor: PaperPalette.ink])
        text.append(NSAttributedString(string: detail, attributes: [.font: font, .foregroundColor: PaperPalette.inkSoft]))
        sentence.attributedText = text
        reset.isHidden = !changed
        stops.select(id)
        let widthFont = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13, weight: .medium), maximumPointSize: 19, compatibleWith: traitCollection
        )
        for (width, button) in zip(table.widths, widthButtons) {
            ChatDetailUI.select(width.id == widthID, button)
            button.configuration?.attributedTitle = ChatDetailUI.title(width.label, font: widthFont)
            button.configuration?.background.backgroundColor = button.isSelected ? PaperPalette.card : .clear
        }
        if advancedOpen { advanced.apply(values, levelName: level.name) }
        updateAdvancedButton()
        fitPopover()
    }
}

@MainActor
enum ChatDetailUI {
    static func font(_ style: UIFont.TextStyle, weight: UIFont.Weight = .regular, maximum: CGFloat? = nil,
                     traits: UITraitCollection) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        let system = UIFont.systemFont(ofSize: base.pointSize, weight: weight)
        let metrics = UIFontMetrics(forTextStyle: style)
        if let maximum { return metrics.scaledFont(for: system, maximumPointSize: maximum, compatibleWith: traits) }
        return metrics.scaledFont(for: system, compatibleWith: traits)
    }

    static func label(_ style: UIFont.TextStyle, weight: UIFont.Weight = .regular, color: UIColor = PaperPalette.ink,
                      maximumPointSize: CGFloat? = nil) -> UILabel {
        let label = UILabel()
        label.font = font(style, weight: weight, maximum: maximumPointSize, traits: label.traitCollection)
        if let maximumPointSize {
            label.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (label: UILabel, _: UITraitCollection) in
                label.font = font(style, weight: weight, maximum: maximumPointSize, traits: label.traitCollection)
            }
        } else {
            label.adjustsFontForContentSizeCategory = true
        }
        label.textColor = color
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        return label
    }

    static func title(_ text: String, font: UIFont) -> AttributedString {
        var attributes = AttributeContainer()
        attributes.font = font
        return AttributedString(text, attributes: attributes)
    }

    static func textButton(_ text: String, style: UIFont.TextStyle, id: String) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.attributedTitle = title(text, font: .preferredFont(forTextStyle: style))
        config.titleLineBreakMode = .byWordWrapping
        config.baseForegroundColor = PaperPalette.ink
        config.contentInsets = .init(top: 0, leading: 4, bottom: 0, trailing: 4)
        config.background.cornerRadius = 12
        let button = UIButton(configuration: config)
        button.accessibilityIdentifier = id
        let touchHeight = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        touchHeight.priority = .defaultHigh
        touchHeight.isActive = true
        return button
    }

    static func rule() -> UIView {
        let rule = UIView()
        rule.backgroundColor = PaperPalette.hairline
        rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return rule
    }

    static func select(_ selected: Bool, _ button: UIButton) {
        button.isSelected = selected
        if selected { button.accessibilityTraits.insert(.selected) } else { button.accessibilityTraits.remove(.selected) }
    }
}

private final class ChatDetailStops: UIView {
    private struct Stop {
        let id: String
        let button: UIButton
        let dot: UIView
        let name: UILabel
        let contents: UIStackView
    }

    private let row = UIStackView()
    private let track = UIView()
    private let filled = UIView()
    private var stops: [Stop] = []
    private var selection: String?

    init(levels: [ChatLevelsTable.Level], pick: @escaping (String) -> Void) {
        super.init(frame: .zero)
        [track, filled].forEach {
            $0.isUserInteractionEnabled = false
            addSubview($0)
        }
        track.backgroundColor = PaperPalette.hairline
        filled.backgroundColor = PaperPalette.amber
        row.distribution = .equalSpacing
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        stops = levels.map { level in
            let button = UIButton(type: .custom)
            button.accessibilityLabel = level.name
            button.accessibilityIdentifier = "chat-detail.level.\(level.id)"
            button.addAction(UIAction { _ in pick(level.id) }, for: .touchUpInside)
            let name = ChatDetailUI.label(.footnote)
            name.adjustsFontForContentSizeCategory = false
            name.text = level.name
            name.isAccessibilityElement = false
            let dot = UIView()
            let marker = UIView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            marker.addSubview(dot)
            NSLayoutConstraint.activate([
                marker.widthAnchor.constraint(equalToConstant: 16), marker.heightAnchor.constraint(equalToConstant: 16),
                dot.widthAnchor.constraint(equalTo: marker.widthAnchor), dot.heightAnchor.constraint(equalTo: marker.heightAnchor),
                dot.centerXAnchor.constraint(equalTo: marker.centerXAnchor), dot.centerYAnchor.constraint(equalTo: marker.centerYAnchor),
            ])
            let contents = UIStackView(arrangedSubviews: [marker, name])
            contents.axis = .vertical
            contents.alignment = .center
            contents.spacing = 3
            contents.isUserInteractionEnabled = false
            contents.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(contents)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
                button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                contents.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                contents.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                contents.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                contents.topAnchor.constraint(greaterThanOrEqualTo: button.topAnchor),
            ])
            row.addArrangedSubview(button)
            return Stop(id: level.id, button: button, dot: dot, name: name, contents: contents)
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _: UITraitCollection) in
            view.updateFonts()
            view.setNeedsLayout()
        }
        updateFonts()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func select(_ id: String) {
        selection = id
        for stop in stops { ChatDetailUI.select(stop.id == id, stop.button) }
        updateFonts()
        setNeedsLayout()
    }

    private func updateFonts() {
        for stop in stops {
            let selected = stop.id == selection
            stop.name.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
                for: .systemFont(ofSize: 13, weight: selected ? .semibold : .regular),
                maximumPointSize: 20, compatibleWith: traitCollection
            )
            stop.name.textColor = selected ? PaperPalette.ink : PaperPalette.inkSoft
        }
    }

    override func layoutSubviews() {
        let requiredWidth = stops.reduce(0) { $0 + max(44, ceil($1.name.intrinsicContentSize.width)) }
            + row.spacing * CGFloat(max(0, stops.count - 1))
        let horizontal = bounds.width >= requiredWidth
        let axis: NSLayoutConstraint.Axis = horizontal ? .horizontal : .vertical
        if row.axis != axis {
            row.axis = axis
            row.distribution = horizontal ? .equalSpacing : .fill
            for stop in stops {
                stop.contents.axis = horizontal ? .vertical : .horizontal
                stop.contents.spacing = horizontal ? 3 : 8
            }
        }
        super.layoutSubviews()
        row.layoutIfNeeded()
        let selected = stops.firstIndex { $0.id == selection }
        let centers = stops.map { $0.dot.convert(CGPoint(x: 8, y: 8), to: self) }
        for (index, stop) in stops.enumerated() {
            let isSelected = index == selected
            let color = index <= (selected ?? -1) ? PaperPalette.amber : PaperPalette.inkFaint
            stop.dot.transform = isSelected ? .identity : CGAffineTransform(scaleX: 0.56, y: 0.56)
            stop.dot.layer.cornerRadius = 8
            stop.dot.layer.borderWidth = isSelected ? 2.5 : 0
            stop.dot.layer.borderColor = color.resolvedColor(with: traitCollection).cgColor
            stop.dot.backgroundColor = isSelected ? PaperPalette.paper : color
        }
        guard horizontal, let first = centers.first, let last = centers.last else {
            track.frame = .zero
            filled.frame = .zero
            return
        }
        track.frame = CGRect(x: min(first.x, last.x), y: first.y - 0.5, width: abs(last.x - first.x), height: 1)
        let current = selected.map { centers[$0].x } ?? first.x
        filled.frame = CGRect(x: min(first.x, current), y: first.y - 0.5, width: abs(current - first.x), height: 1)
    }
}
