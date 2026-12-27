import UIKit

final class PairingBatchSheet: UIViewController {
    enum Action {
        case accept(Set<Data>), decline, done
        case check(PairingBatchReceipt)
    }

    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private var copy: PairingBatchCopy
    private var checking: Set<Data>
    private let action: (Action) -> Void
    private var measuredHeight: CGFloat = 340
    private var needsSizing = true
    private var lastWidth: CGFloat = 0
    private var tablet = false

    init(copy: PairingBatchCopy, checking: Set<Data> = [], action: @escaping (Action) -> Void) {
        self.copy = copy
        self.checking = checking
        self.action = action
        super.init(nibName: nil, bundle: nil)
        isModalInPresentation = true
    }

    required init?(coder: NSCoder) { nil }

    func present(from presenter: UIViewController, animated: Bool, completion: (() -> Void)? = nil) {
        tablet = presenter.traitCollection.userInterfaceIdiom == .pad
            && presenter.traitCollection.horizontalSizeClass == .regular
        if tablet {
            modalPresentationStyle = .formSheet
            loadViewIfNeeded()
            preferredContentSize = CGSize(width: 420, height: contentHeight(width: 420))
        } else {
            PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { [weak self] in
                self?.measuredHeight ?? 340
            }])
            sheetPresentationController?.prefersGrabberVisible = false
            sheetPresentationController?.preferredCornerRadius = 36
            sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
            let width = presenter.view.window?.bounds.width ?? presenter.view.bounds.width
            if width > 0 { measuredHeight = contentHeight(width: width) }
        }
        presenter.present(self, animated: animated, completion: completion)
    }

    func update(copy: PairingBatchCopy, checking: Set<Data>) {
        guard self.copy.snapshot != copy.snapshot || self.copy.attemptedCount != copy.attemptedCount
                || self.copy.pinnedKeys != copy.pinnedKeys || self.checking != checking else { return }
        let changedPhase = self.copy.snapshot.phase != copy.snapshot.phase
        self.copy = copy
        self.checking = checking
        if isViewLoaded { rebuild() }
        if changedPhase { scroll.setContentOffset(.zero, animated: false) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        view.accessibilityViewIsModal = true
        scroll.contentInsetAdjustmentBehavior = .never
        stack.axis = .vertical
        view.addSubview(scroll)
        scroll.addSubview(stack)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) { (sheet: PairingBatchSheet, _) in
            sheet.rebuild()
        }
        rebuild()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.setFrameKeepingBounce(tablet ? view.bounds : view.safeAreaLayoutGuide.layoutFrame)
        let width = scroll.bounds.width
        guard width > 0, needsSizing || lastWidth != width else { return }
        needsSizing = false
        lastWidth = width
        let height = contentHeight(width: width)
        stack.frame = CGRect(x: 0, y: 0, width: width, height: height)
        scroll.contentSize = stack.bounds.size
        if scroll.contentOffset.y > max(0, height - scroll.bounds.height) {
            scroll.contentOffset.y = max(0, height - scroll.bounds.height)
        }
        if abs(measuredHeight - height) > 0.5 {
            measuredHeight = height
            if tablet {
                preferredContentSize = CGSize(width: 420, height: height)
            } else {
                sheetPresentationController?.invalidateDetents()
            }
        }
    }

    private func contentHeight(width: CGFloat) -> CGFloat {
        ceil(stack.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                          withHorizontalFittingPriority: .required,
                                          verticalFittingPriority: .fittingSizeLevel).height)
    }

    private func rebuild() {
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        let category = traitCollection.preferredContentSizeCategory
        let largestText = category == .accessibilityExtraExtraExtraLarge
        let heading = label(copy.title, size: largestText ? 25 : 22, style: .title2, weight: .semibold)
        heading.accessibilityTraits.insert(.header)
        let ended = copy.snapshot.phase == .ended || copy.snapshot.phase == .noEligible
        let trailing: CGFloat? = ended && !tablet && !category.isAccessibilityCategory ? 88 : nil
        stack.addArrangedSubview(inset(heading, horizontal: 19, top: 23, bottom: 13, trailing: trailing))
        stack.addArrangedSubview(rule())

        let content = column(spacing: 14)
        if let intro = copy.introduction { content.addArrangedSubview(label(intro)) }
        for text in copy.alarms { content.addArrangedSubview(warning(text, alarm: true)) }
        if !copy.rows.isEmpty { content.addArrangedSubview(rows(copy.rows)) }
        for text in copy.leftOut { content.addArrangedSubview(warning(text, alarm: false)) }
        if let footnote = copy.footnote { content.addArrangedSubview(label(footnote, color: PaperPalette.inkSoft)) }
        if let primary = copy.primaryAction {
            let controls = column(spacing: 10)
            let offered = copy.snapshot.phase == .offered
            controls.addArrangedSubview(button(primary, filled: true,
                action: offered ? .accept(copy.snapshot.eligibleKeys) : .done))
            if offered { controls.addArrangedSubview(button(String(localized: .Pairing.notNow), filled: false, action: .decline)) }
            content.addArrangedSubview(controls)
        }
        stack.addArrangedSubview(inset(content, horizontal: 19, top: 14, bottom: 19))
        needsSizing = true
        view.setNeedsLayout()
    }

    private func rows(_ targets: [PairingBatchSnapshot.Target]) -> UIView {
        let list = column(spacing: 0)
        for (index, target) in targets.enumerated() {
            if index > 0 { list.addArrangedSubview(rule()) }
            let row = column(spacing: 5)
            let headline = UIStackView()
            let largeText = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            headline.axis = largeText ? .vertical : .horizontal
            headline.alignment = largeText ? .leading : .center
            headline.spacing = 8
            let name = label(nil)
            name.setContentCompressionResistancePriority(.required, for: .horizontal)
            let dimmed = target.state == .alreadyPaired
            let identity = NSMutableAttributedString()
            if let title = target.name {
                identity.append(NSAttributedString(string: VisibleCodes.display(title), attributes: [
                    .font: font(size: 15, weight: .semibold),
                    .foregroundColor: dimmed ? PaperPalette.inkSoft : PaperPalette.ink,
                ]))
            }
            let markFont = UIFontMetrics(forTextStyle: .footnote).scaledFont(
                for: .monospacedSystemFont(ofSize: 13, weight: .regular), compatibleWith: traitCollection)
            if !largeText || target.name == nil {
                let mark = target.name == nil ? target.fingerprint : " · \(target.fingerprint)"
                identity.append(NSAttributedString(string: mark, attributes: [
                    .font: markFont, .foregroundColor: PaperPalette.inkSoft,
                ]))
            }
            name.attributedText = identity
            headline.addArrangedSubview(name)
            if largeText, target.name != nil {
                let mark = label(target.fingerprint, color: PaperPalette.inkSoft)
                mark.font = markFont
                headline.addArrangedSubview(mark)
            }
            if let text = copy.status(target) {
                headline.addArrangedSubview(status(text, target: target, wraps: largeText))
            }
            row.addArrangedSubview(headline)
            if let detail = PairingBatchCopy.detail(target, confirmer: copy.confirmer) {
                row.addArrangedSubview(label(detail, color: PaperPalette.inkSoft))
            }
            if target.state == .resultUnknown {
                let receipt = PairingBatchReceipt(key: target.key, name: target.name ?? target.fingerprint, fingerprint: target.fingerprint,
                                                  confirmer: copy.confirmer, batchID: copy.snapshot.id)
                let action = button(String(localized: .Pairing.deviceCheckAgain), filled: false, action: .check(receipt), compact: true)
                action.isEnabled = !checking.contains(target.key)
                let controls = column(spacing: 0)
                controls.alignment = .leading
                controls.addArrangedSubview(action)
                action.widthAnchor.constraint(lessThanOrEqualTo: controls.widthAnchor).isActive = true
                row.addArrangedSubview(controls)
            }
            let item = inset(row, horizontal: 0, top: 13, bottom: 13)
            item.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true
            list.addArrangedSubview(item)
        }
        return card(inset(list, horizontal: 15, top: 0, bottom: 0))
    }

    private func status(_ text: String, target: PairingBatchSnapshot.Target, wraps: Bool) -> UIView {
        let label = label(text, size: 13, style: .footnote, color: PaperPalette.inkSoft, weight: .medium)
        if !wraps {
            // A short status keeps one line; a long one wraps before the
            // computer's name and key do.
            label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.textAlignment = .right
        }
        let icon: UIView
        switch target.state {
        case .paired:
            icon = symbol("checkmark", color: PaperPalette.moss)
        case .pairing:
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.color = PaperPalette.inkSoft
            spinner.widthAnchor.constraint(equalToConstant: 20).isActive = true
            spinner.startAnimating()
            icon = spinner
        default: return label
        }
        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.alignment = .center
        stack.spacing = 5
        stack.setContentHuggingPriority(.required, for: .horizontal)
        return stack
    }

    private func warning(_ text: String, alarm: Bool) -> UIView {
        let color = alarm ? PaperPalette.brick : PaperPalette.warning
        let stack = UIStackView(arrangedSubviews: [symbol("exclamationmark.triangle", color: color),
                                                   label(text, color: color)])
        stack.spacing = 9
        stack.alignment = .center
        let container = inset(stack, horizontal: 14, top: 14, bottom: 14)
        container.backgroundColor = alarm ? PaperPalette.card : PaperPalette.amberWash
        container.layer.cornerRadius = 17
        container.layer.cornerCurve = .continuous
        container.layer.borderWidth = 0.75
        container.layer.borderColor = (alarm ? PaperPalette.hairline : PaperPalette.amberLine)
            .resolvedColor(with: traitCollection).cgColor
        return container
    }

    private func label(_ text: String?, size: CGFloat = 15, style: UIFont.TextStyle = .body,
                       color: UIColor = PaperPalette.ink, weight: UIFont.Weight = .regular) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = font(size: size, style: style, weight: weight)
        label.textColor = color
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        return label
    }

    private func font(size: CGFloat, style: UIFont.TextStyle = .body, weight: UIFont.Weight) -> UIFont {
        let largestBody = style == .body && traitCollection.preferredContentSizeCategory == .accessibilityExtraExtraExtraLarge
        return UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: largestBody ? size * 1.13 : size, weight: weight),
                                                            compatibleWith: traitCollection)
    }

    private func button(_ title: String, filled: Bool, action command: Action, compact: Bool = false) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.attributedTitle = AttributedString(title, attributes: AttributeContainer([
            .font: font(size: compact ? 13 : 15, weight: .semibold)
        ]))
        config.titleLineBreakMode = .byWordWrapping
        config.titleAlignment = .center
        config.cornerStyle = .capsule
        config.baseForegroundColor = filled ? PaperPalette.paper : PaperPalette.ink
        config.background.backgroundColor = filled ? PaperPalette.ink : PaperPalette.card
        config.background.strokeWidth = filled ? 0 : 0.75
        config.background.strokeColor = PaperPalette.inkFaint
        config.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 12, bottom: 11, trailing: 12)
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.action(command) })
        button.titleLabel?.numberOfLines = 0
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    private func symbol(_ name: String, color: UIColor) -> UIImageView {
        let image = UIImageView(image: UIImage(systemName: name))
        image.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        image.tintColor = color
        image.setContentHuggingPriority(.required, for: .horizontal)
        image.setContentCompressionResistancePriority(.required, for: .horizontal)
        image.isAccessibilityElement = false
        return image
    }

    private func card(_ content: UIView) -> UIView {
        content.backgroundColor = PaperPalette.card
        content.layer.cornerRadius = 17
        content.layer.cornerCurve = .continuous
        content.layer.borderWidth = 0.75
        content.layer.borderColor = PaperPalette.hairline.resolvedColor(with: traitCollection).cgColor
        return content
    }

    private func rule() -> UIView {
        let view = UIView()
        view.backgroundColor = PaperPalette.hairline
        view.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        return view
    }

    private func column(spacing: CGFloat) -> UIStackView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = spacing
        return stack
    }

    private func inset(_ child: UIView, horizontal: CGFloat, top: CGFloat, bottom: CGFloat, trailing: CGFloat? = nil) -> UIView {
        let container = UIView()
        child.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: horizontal),
            child.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -(trailing ?? horizontal)),
            child.topAnchor.constraint(equalTo: container.topAnchor, constant: top),
            child.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -bottom),
        ])
        return container
    }
}
