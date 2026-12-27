import Observation
import UIKit

/// One Alfonso's New plan sheet, opened from the creature panel's New plan
/// row and from Details → Setup: what the waiting plan changes, what the
/// Alfonso sees now, and when the plan can start.
///
/// The phone's large paper sheet, with the close control leading and the
/// title centred. The content scrolls; the actions stay at the bottom under
/// the paper fade, or become the last section of the scroll view at the
/// accessibility text sizes, where fixed actions would leave no room to read.
/// Opening reads the plan; nothing is sent on opening or closing.
@MainActor
final class NextPlanSheet: UIViewController {
    private let model: NextPlanModel
    private let scroll = UIScrollView()
    private let contentStack = UIStackView()
    private let actionsStack = UIStackView()
    private let actionsBackground = UIView()
    private let fade = CAGradientLayer()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private lazy var bar = PaperSheetBarView(
        title: NextPlanWords.title(model.name),
        leading: .init(title: String(localized: .Home.pkgClose), symbol: "xmark", style: .init(compact: true)) { [weak self] in
            self?.dismiss(animated: true)
        })
    private var labels: [UILabel] = []
    private var buttons: [(PaperButton, NSLayoutConstraint)] = []
    private var actionsInScroll = false
    private var hasActions = false
    private var shown: NextPlanSheetContent?
    /// Rows the person expanded, by row id, kept while the sheet shows.
    private var expanded: Set<String> = []
    private var opened = false

    init(model: NextPlanModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        PaperSheetStyle.apply(to: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private var category: UIContentSizeCategory { traitCollection.preferredContentSizeCategory }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        view.accessibilityIdentifier = "next-plan-sheet"
        view.addSubview(bar)

        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = false
        scroll.accessibilityIdentifier = "next-plan-scroll"
        view.addSubview(scroll)
        contentStack.axis = .vertical
        contentStack.spacing = 18
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 14),
            contentStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -22),
            contentStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            contentStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            contentStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
        ])

        actionsStack.axis = .vertical
        actionsStack.spacing = 10
        actionsStack.accessibilityIdentifier = "next-plan-actions"
        actionsBackground.layer.addSublayer(fade)
        actionsBackground.isUserInteractionEnabled = false
        view.addSubview(actionsBackground)
        view.addSubview(actionsStack)
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)
        refreshFade()
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (sheet: Self, _) in
            sheet.refreshFade()
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (sheet: Self, _) in
            sheet.shown = nil
            sheet.render()
        }
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !opened else { return }
        opened = true
        model.sheetOpened()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { model.sheetClosed() }
    }

    private func observe() {
        let content = withObservationTracking { model.content() } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        display(content)
    }

    private func display(_ content: NextPlanSheetContent) {
        guard content != shown else { return }
        shown = content
        render()
    }

    // MARK: - Building

    private func render() {
        let content = shown ?? model.content()
        shown = content
        labels = []
        buttons = []
        contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        actionsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if content.state == .loading { spinner.startAnimating() } else { spinner.stopAnimating() }
        switch content.state {
        case .loading:
            break
        case .unreadable, .latest:
            contentStack.addArrangedSubview(spacer(height: 88))
            let message = label(content.intro ?? "", style: .body, color: PaperPalette.ink)
            message.textAlignment = .center
            message.accessibilityIdentifier = "next-plan-message"
            contentStack.addArrangedSubview(message)
            if content.offersTryAgain {
                let retry = button(NextPlanWords.tryAgain, primary: false, id: "next-plan-retry") { [weak self] in
                    self?.model.retry()
                }
                retry.isEnabled = content.actionsEnabled
                contentStack.addArrangedSubview(retry)
            }
        case .plan:
            buildPlan(content)
        }
        buildActions(content)
        view.setNeedsLayout()
    }

    private func buildPlan(_ content: NextPlanSheetContent) {
        if let intro = content.intro {
            let sentence = label(intro, style: .body, color: PaperPalette.ink)
            sentence.accessibilityIdentifier = "next-plan-intro"
            contentStack.addArrangedSubview(sentence)
        }
        contentStack.addArrangedSubview(heading(NextPlanWords.whatChanges))
        for group in content.groups {
            if let title = group.title { contentStack.addArrangedSubview(subheading(title)) }
            if let sentence = group.sentence {
                contentStack.addArrangedSubview(card([label(sentence, style: .body, color: PaperPalette.ink)]))
            } else {
                var rows: [UIView] = []
                for row in group.rows {
                    if !rows.isEmpty { rows.append(separator()) }
                    rows.append(changeRow(row))
                }
                contentStack.addArrangedSubview(card(rows))
            }
        }
        if content.currentModel != nil || content.currentNote != nil {
            contentStack.addArrangedSubview(heading(NextPlanWords.whatSeesNow(model.name), secondary: true))
            var current: [UIView] = []
            if let name = content.currentModel {
                current.append(label(name, style: .body, weight: .semibold, color: PaperPalette.ink))
            }
            if let note = content.currentNote {
                current.append(label(note, style: .subheadline, color: PaperPalette.inkSoft))
            }
            contentStack.addArrangedSubview(card(current))
        }
        if !content.timing.isEmpty {
            contentStack.addArrangedSubview(heading(NextPlanWords.timing, secondary: true))
            let timing = UIStackView()
            timing.axis = .vertical
            timing.spacing = 10
            for (index, line) in content.timing.enumerated() {
                let emphasized = index == content.emphasizedTiming
                timing.addArrangedSubview(label(line, style: .subheadline, weight: emphasized ? .semibold : .regular,
                                                color: emphasized ? PaperPalette.ink : PaperPalette.inkSoft))
            }
            contentStack.addArrangedSubview(timing)
        }
    }

    private func buildActions(_ content: NextPlanSheetContent) {
        hasActions = !content.actions.isEmpty || content.failure != nil || content.selected != nil
        if let failure = content.failure {
            let line = label(failure, style: .subheadline, weight: .semibold, color: PaperPalette.brick)
            line.accessibilityIdentifier = "next-plan-failure"
            actionsStack.addArrangedSubview(line)
        }
        if let selected = content.selected {
            let line = label(selected, style: .subheadline, weight: .semibold, color: PaperPalette.info)
            line.accessibilityIdentifier = "next-plan-selected-timing"
            actionsStack.addArrangedSubview(line)
        }
        if let footnote = content.footnote {
            actionsStack.addArrangedSubview(label(footnote, style: .footnote, color: PaperPalette.inkSoft))
        }
        let seen = shownChanges
        for action in content.actions {
            let id = switch (action.when, action.title) {
            case (.nextView, _): "next-plan-apply-reduction"
            case (.now, NextPlanWords.applyWithNextMessage): "next-plan-apply-next-message"
            case (.now, _): "next-plan-apply-now"
            }
            let control = button(action.title, primary: action.primary, id: id) { [weak self] in
                guard let self, let seen else { return }
                Task { await self.model.apply(action.when, seen: seen) }
            }
            control.isEnabled = content.actionsEnabled
            actionsStack.addArrangedSubview(control)
        }
    }

    /// The plan on screen, which a tap acts on.
    private var shownChanges: NextPlanChanges? {
        if case let .read(changes) = model.read { return changes }
        return nil
    }

    private func heading(_ text: String, secondary: Bool = false) -> UILabel {
        label(text, style: secondary ? .subheadline : .title3, weight: .semibold,
              color: secondary ? PaperPalette.inkSoft : PaperPalette.ink, design: .rounded, header: true)
    }

    private func subheading(_ text: String) -> UILabel {
        label(text, style: .subheadline, weight: .semibold, color: PaperPalette.inkSoft, header: true)
    }

    private func label(_ text: String, style: UIFont.TextStyle, weight: UIFont.Weight = .regular,
                       color: UIColor, design: UIFontDescriptor.SystemDesign = .default,
                       header: Bool = false) -> UILabel {
        let result = PaperText.label(text, color: color, header: header)
        result.font = PaperText.font(style, category: category, weight: weight, design: design)
        result.lineBreakMode = .byWordWrapping
        result.lineBreakStrategy = .standard
        labels.append(result)
        return result
    }

    private func button(_ title: String, primary: Bool, id: String, perform: @escaping () -> Void) -> PaperButton {
        let control = PaperButton(title, style: .init(kind: primary ? .primary : .quiet), action: perform)
        control.accessibilityIdentifier = id
        let height = control.heightAnchor.constraint(equalToConstant: 44)
        height.isActive = true
        buttons.append((control, height))
        return control
    }

    private func spacer(height: CGFloat) -> UIView {
        let view = UIView()
        view.heightAnchor.constraint(equalToConstant: height).isActive = true
        return view
    }

    private func separator() -> UIView {
        let line = UIView()
        line.backgroundColor = PaperPalette.hairline
        line.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)).isActive = true
        return line
    }

    private func card(_ arranged: [UIView]) -> UIView {
        let stack = UIStackView(arrangedSubviews: arranged)
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let insets = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        let surface = PaperSurface(style: .paper, content: stack, insets: insets)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: insets.top),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -insets.bottom),
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: insets.left),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -insets.right),
        ])
        return surface
    }

    /// One change: its name and provider, a short word at the right, and,
    /// for a row with more to show, a chevron that expands it in place.
    private func changeRow(_ row: NextPlanSheetContent.Row) -> UIView {
        let words = UIStackView()
        words.axis = .vertical
        words.spacing = 3
        words.addArrangedSubview(label(row.title, style: .body, weight: .semibold, color: PaperPalette.ink))
        if let detail = row.detail {
            words.addArrangedSubview(label(detail, style: .subheadline, color: PaperPalette.inkSoft))
        }
        var accessories: [UIView] = []
        if let word = row.statusWord {
            let color = switch row.status {
            case .added: PaperPalette.moss
            case .removed: PaperPalette.brick
            case .changed, .none: PaperPalette.info
            }
            let status = label(word, style: .subheadline, weight: .semibold, color: color)
            status.setContentCompressionResistancePriority(.required, for: .horizontal)
            status.setContentHuggingPriority(.required, for: .horizontal)
            accessories.append(status)
        }
        let expandable = !row.expanded.isEmpty
        let isOpen = expandable && expanded.contains(row.id)
        if expandable {
            let chevron = UIImageView(image: UIImage(systemName: isOpen ? "chevron.down" : "chevron.right",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
            chevron.tintColor = PaperPalette.inkFaint
            chevron.contentMode = .center
            chevron.setContentHuggingPriority(.required, for: .horizontal)
            accessories.append(chevron)
        }
        let trailing = UIStackView(arrangedSubviews: accessories)
        trailing.axis = .horizontal
        trailing.alignment = .center
        trailing.spacing = 10
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        let main = UIStackView(arrangedSubviews: [words] + (accessories.isEmpty ? [] : [trailing]))
        main.spacing = 12
        if category.isAccessibilityCategory {
            // The status stays at the right without squeezing a large title
            // into a narrow column beside it.
            main.axis = .vertical
            main.alignment = .trailing
            words.alignment = .leading
            words.widthAnchor.constraint(equalTo: main.widthAnchor).isActive = true
        } else {
            main.axis = .horizontal
            main.alignment = .center
        }
        main.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        let column = UIStackView(arrangedSubviews: [main])
        column.axis = .vertical
        column.spacing = 8
        column.isUserInteractionEnabled = false
        var spoken = [row.title, row.detail, row.statusWord].compactMap { $0 }
        if isOpen {
            for line in row.expanded {
                let view: UILabel
                switch line {
                case let .deletion(text):
                    view = label("\u{2212} " + text, style: .subheadline, color: PaperPalette.brick)
                    spoken.append(String(localized: .Home.planSpokenMinus(text: text)))
                case let .addition(text):
                    view = label("+ " + text, style: .subheadline, color: PaperPalette.moss)
                    spoken.append(String(localized: .Home.planSpokenPlus(text: text)))
                case let .label(text):
                    view = label(text, style: .footnote, weight: .semibold, color: PaperPalette.inkSoft)
                    spoken.append(text)
                case let .code(text):
                    view = label(text, style: .footnote, color: PaperPalette.ink)
                    view.font = UIFont.monospacedSystemFont(
                        ofSize: PaperText.font(.footnote, category: category).pointSize, weight: .regular)
                    view.lineBreakMode = .byCharWrapping
                    spoken.append(text)
                case let .note(text):
                    view = label(text, style: .subheadline, color: PaperPalette.inkSoft)
                    spoken.append(text)
                }
                column.addArrangedSubview(view)
            }
        }
        guard expandable else {
            column.isAccessibilityElement = true
            column.accessibilityLabel = spoken.joined(separator: ", ")
            column.accessibilityTraits = .staticText
            return column
        }
        let control = UIControl()
        control.accessibilityIdentifier = "next-plan-row-\(row.id)"
        control.isAccessibilityElement = true
        control.accessibilityLabel = spoken.joined(separator: ", ")
        control.accessibilityValue = isOpen ? String(localized: .Home.rowExpanded) : String(localized: .Home.rowCollapsed)
        control.accessibilityTraits = .button
        column.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: control.topAnchor),
            column.bottomAnchor.constraint(equalTo: control.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: control.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: control.trailingAnchor),
        ])
        control.addAction(UIAction { [weak self] _ in self?.toggle(row.id) }, for: .touchUpInside)
        return control
    }

    private func toggle(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        render()
    }

    // MARK: - Layout

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width
        guard width > 0 else { return }
        let actionWidth = max(1, width - 40)
        for (button, height) in buttons {
            height.constant = max(44, PaperButton.height(for: button.title, width: actionWidth,
                                                         category: category, style: button.style))
        }
        for label in labels where label.bounds.width > 0
            && abs(label.preferredMaxLayoutWidth - label.bounds.width) > 0.5 {
            label.preferredMaxLayoutWidth = label.bounds.width
            label.invalidateIntrinsicContentSize()
        }
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let barHeight = bar.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        bar.frame = CGRect(x: 0, y: safe.minY + 4, width: width, height: barHeight)

        let scrollsActions = hasActions && category.isAccessibilityCategory
        if scrollsActions != actionsInScroll {
            actionsInScroll = scrollsActions
            actionsStack.removeFromSuperview()
            if scrollsActions {
                contentStack.addArrangedSubview(actionsStack)
            } else {
                view.addSubview(actionsStack)
            }
        } else if scrollsActions, contentStack.arrangedSubviews.last !== actionsStack {
            // A rebuilt content keeps the actions as its last section.
            contentStack.addArrangedSubview(actionsStack)
        }
        let fixedActions = hasActions && !scrollsActions
        actionsBackground.isHidden = !fixedActions
        actionsStack.isHidden = !hasActions
        scroll.contentInset.bottom = 0
        if fixedActions {
            let fitting = actionsStack.systemLayoutSizeFitting(
                CGSize(width: actionWidth, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            let actionHeight = ceil(fitting.height)
            let actionY = view.bounds.height - view.safeAreaInsets.bottom - 16 - actionHeight
            actionsStack.frame = CGRect(x: 20, y: actionY, width: actionWidth, height: actionHeight)
            actionsBackground.frame = CGRect(x: 0, y: actionY - 28, width: width,
                                             height: view.bounds.height - actionY + 28)
            fade.frame = actionsBackground.bounds
            scroll.contentInset.bottom = actionHeight + 48
        }
        let scrollBottom = fixedActions ? view.bounds.height - view.safeAreaInsets.bottom : safe.maxY
        scroll.frame = CGRect(x: 0, y: bar.frame.maxY, width: width, height: max(0, scrollBottom - bar.frame.maxY))
        spinner.center = CGPoint(x: width / 2, y: bar.frame.maxY + 120)
        view.bringSubviewToFront(scroll)
        if fixedActions {
            view.bringSubviewToFront(actionsBackground)
            view.bringSubviewToFront(actionsStack)
        }
        view.bringSubviewToFront(spinner)
        view.bringSubviewToFront(bar)
    }

    private func refreshFade() {
        let paper = PaperPalette.paper.resolvedColor(with: traitCollection)
        fade.colors = [paper.withAlphaComponent(0).cgColor, paper.cgColor]
        fade.locations = [0, 0.16]
        actionsBackground.backgroundColor = .clear
    }
}
