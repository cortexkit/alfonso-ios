import UIKit

/// Edits the same values that the transcript fold reads. Unsupported controls are omitted, not saved separately.
@MainActor
final class ChatDetailAdvancedView: UIStackView {
    private typealias Values = ChatLevelsTable.Values
    private let intro = ChatDetailUI.label(.footnote, color: PaperPalette.inkSoft, maximumPointSize: 27)
    private let kindHeader = UIStackView()
    private var kinds: [KindRow] = []
    private var stretches: [(ChatLevelsTable.Stretch, UIButton)] = []
    private var switches: [(WritableKeyPath<Values, Bool>, UISwitch)] = []

    init(table: ChatLevelsTable, change: @escaping ((inout ChatLevelsTable.Values) -> Void) -> Void) {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 12
        addArrangedSubview(intro)

        let kindCard = Self.card()
        let group = Self.columnTitle(String(localized: .ChatLevels.detailGroupTitle))
        let collapse = Self.columnTitle(String(localized: .ChatLevels.detailCollapseTitle))
        kindHeader.spacing = KindRow.columnGap
        kindHeader.isLayoutMarginsRelativeArrangement = true
        kindHeader.directionalLayoutMargins = .init(top: 8, leading: 8, bottom: 8, trailing: KindRow.margin)
        [UIView(), group, collapse].forEach(kindHeader.addArrangedSubview)
        kindCard.addArrangedSubview(kindHeader)
        for kind in table.kinds {
            let row = KindRow(kind: kind) { setting, isOn in
                change { $0.kinds[kind.id]?[keyPath: setting] = isOn }
            }
            kindCard.addArrangedSubview(ChatDetailUI.rule())
            kinds.append(row)
            kindCard.addArrangedSubview(row)
        }
        addArrangedSubview(kindCard)

        let stretchTitle = ChatDetailUI.label(.subheadline, weight: .semibold, maximumPointSize: 27)
        stretchTitle.text = String(localized: .ChatLevels.detailStretches)
        stretchTitle.accessibilityTraits.insert(.header)
        addArrangedSubview(stretchTitle)
        setCustomSpacing(6, after: stretchTitle)
        let stretchCard = Self.card()
        for stretch in table.stretches {
            var config = UIButton.Configuration.plain()
            config.title = stretch.title
            config.titleLineBreakMode = .byWordWrapping
            config.imagePadding = 12
            config.contentInsets = .init(top: 6, leading: 12, bottom: 6, trailing: 12)
            // Only the tick marks the chosen stretch. A selected plain button
            // draws a tinted fill behind itself unless it has a background.
            config.background.backgroundColor = .clear
            let button = UIButton(configuration: config)
            button.contentHorizontalAlignment = .leading
            button.accessibilityIdentifier = "chat-detail.stretch.\(stretch.id)"
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.addAction(UIAction { _ in change { $0.stretches = stretch.id } }, for: .touchUpInside)
            Self.appendRow(button, to: stretchCard)
            stretches.append((stretch, button))
        }
        addArrangedSubview(stretchCard)

        let switchCard = Self.card()
        let fields: [(String, String, WritableKeyPath<Values, Bool>)] = [
            ("bubbles", String(localized: .ChatLevels.detailBubbles), \.bubbles),
            ("time", String(localized: .ChatLevels.detailTime), \.time),
            ("tokens", String(localized: .ChatLevels.detailTokens), \.tokens),
            ("seal", String(localized: .ChatLevels.detailSeal), \.seal),
            ("lines", String(localized: .ChatLevels.detailLines), \.lines),
        ]
        for (id, name, key) in fields {
            let label = ChatDetailUI.label(.body, maximumPointSize: 34)
            label.text = name
            label.isAccessibilityElement = false
            let toggle = Self.makeSwitch(label: name, id: "chat-detail.\(id)") { isOn in change { $0[keyPath: key] = isOn } }
            toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = UIStackView(arrangedSubviews: [label, toggle])
            row.alignment = .center
            row.spacing = 12
            row.isLayoutMarginsRelativeArrangement = true
            row.directionalLayoutMargins = .init(top: 4, leading: 12, bottom: 4, trailing: 12)
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            Self.appendRow(row, to: switchCard)
            switches.append((key, toggle))
        }
        addArrangedSubview(switchCard)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _: UITraitCollection) in
            view.updateTextLayout()
        }
        updateTextLayout()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(_ values: ChatLevelsTable.Values, levelName: String) {
        intro.text = String(localized: .ChatLevels.detailAdvancedAbout(level: levelName))
        for kind in kinds {
            if let value = values.kinds[kind.id] { kind.apply(value, allowsGrouping: !values.hidesStretches) }
        }
        for (stretch, button) in stretches {
            let selected = stretch.id == values.stretches
            ChatDetailUI.select(selected, button)
            button.configuration?.image = UIImage(systemName: selected ? "checkmark.circle.fill" : "circle")?
                .withTintColor(selected ? PaperPalette.amber : PaperPalette.inkFaint, renderingMode: .alwaysOriginal)
            button.configuration?.baseForegroundColor = selected ? PaperPalette.ink : PaperPalette.inkSoft
        }
        for (key, toggle) in switches { toggle.setOn(values[keyPath: key], animated: false) }
    }

    private func updateTextLayout() {
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        kindHeader.isHidden = large
        for kind in kinds { kind.useLargeTextLayout(large) }
        let font = ChatDetailUI.font(.subheadline, maximum: 30, traits: traitCollection)
        for (stretch, button) in stretches {
            button.configuration?.attributedTitle = ChatDetailUI.title(stretch.title, font: font)
        }
    }

    private static func card() -> UIStackView {
        let card = UIStackView()
        card.axis = .vertical
        card.backgroundColor = PaperPalette.card
        card.layer.cornerRadius = 16
        card.clipsToBounds = true
        return card
    }

    private static func appendRow(_ row: UIView, to card: UIStackView) {
        if !card.arrangedSubviews.isEmpty { card.addArrangedSubview(ChatDetailUI.rule()) }
        card.addArrangedSubview(row)
    }

    private static func columnTitle(_ text: String) -> UILabel {
        let label = ChatDetailUI.label(.caption2, color: PaperPalette.inkSoft)
        label.text = text
        label.textAlignment = .center
        label.isAccessibilityElement = false
        label.widthAnchor.constraint(equalToConstant: KindRow.columnWidth).isActive = true
        return label
    }

    private static func makeSwitch(label: String, id: String, change: @escaping (Bool) -> Void) -> UISwitch {
        let toggle = UISwitch()
        toggle.onTintColor = PaperPalette.inkSoft
        toggle.accessibilityLabel = label
        toggle.accessibilityIdentifier = id
        toggle.addAction(UIAction { [weak toggle] _ in
            if let toggle { change(toggle.isOn) }
        }, for: .valueChanged)
        return toggle
    }

    private final class KindRow: UIStackView {
        static let columnWidth: CGFloat = 48
        static let columnGap: CGFloat = 15
        static let margin: CGFloat = 12
        private static let eyeColumn: CGFloat = 41
        private static let largeEyeColumn: CGFloat = 48
        private static let labelGap: CGFloat = 6
        private let kind: ChatLevelsTable.Kind
        private let eye = UIButton(type: .system)
        private let name = ChatDetailUI.label(.body)
        private let line = UIStackView()
        private let tuning = UIStackView()
        private let controls: [KindControl]
        private let spacer = UIView()
        private lazy var eyeWidth = eye.widthAnchor.constraint(equalToConstant: Self.eyeColumn)
        private lazy var tuningInset = spacer.widthAnchor.constraint(equalToConstant: Self.largeEyeColumn)
        private var shown = false
        private var usesLargeText = false
        private var controlsLayout: (large: Bool, alongside: Bool)?

        var id: String { kind.id }

        init(kind: ChatLevelsTable.Kind, change: @escaping (WritableKeyPath<ChatLevelsTable.KindValues, Bool>, Bool) -> Void) {
            self.kind = kind
            let prefix = "chat-detail.kind.\(kind.id)"
            let group = KindControl(title: String(localized: .ChatLevels.detailGroup), name: kind.title, id: "\(prefix).group", supported: kind.canStandApart) {
                change(\.group, $0)
            }
            let collapse = KindControl(title: String(localized: .ChatLevels.detailCollapse), name: kind.title, id: "\(prefix).collapse", supported: kind.shortTitle != nil) {
                change(\.short, $0)
            }
            collapse.toggle?.accessibilityHint = kind.shortTitle
            controls = [group, collapse]
            super.init(frame: .zero)
            axis = .vertical
            isLayoutMarginsRelativeArrangement = true
            directionalLayoutMargins = .init(top: 1, leading: 0, bottom: 1, trailing: Self.margin)
            tuning.spacing = Self.columnGap
            for control in controls { tuning.addArrangedSubview(control.stack) }
            name.text = kind.title
            name.isAccessibilityElement = false
            name.adjustsFontForContentSizeCategory = false
            eye.accessibilityLabel = kind.title
            eye.accessibilityIdentifier = "\(prefix).show"
            eye.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                change(\.show, !shown)
            }, for: .touchUpInside)
            eyeWidth.isActive = true
            eye.heightAnchor.constraint(equalToConstant: 40).isActive = true
            line.alignment = .center
            line.addArrangedSubview(eye)
            line.addArrangedSubview(name)
            line.setCustomSpacing(Self.labelGap, after: name)
            line.addArrangedSubview(tuning)
            addArrangedSubview(line)
            let below = UIStackView(arrangedSubviews: [spacer])
            below.alignment = .top
            below.isHidden = true
            tuningInset.isActive = true
            addArrangedSubview(below)
        }

        @available(*, unavailable)
        required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func useLargeTextLayout(_ large: Bool) {
            usesLargeText = large
            tuning.spacing = large ? 8 : Self.columnGap
            eyeWidth.constant = large ? Self.largeEyeColumn : Self.eyeColumn
            eye.setPreferredSymbolConfiguration(.init(pointSize: large ? 20 : 15, weight: .regular), forImageIn: .normal)
            guard let below = arrangedSubviews.last as? UIStackView else { return }
            let container = large ? below : line
            if tuning.superview !== container {
                tuning.removeFromSuperview()
                container.addArrangedSubview(tuning)
            }
            below.isHidden = !large
            updateControls()
        }

        override func layoutSubviews() {
            updateControls()
            fitName()
            super.layoutSubviews()
        }

        private func fitName() {
            let columns = usesLargeText ? 0 : 2 * Self.columnWidth + Self.columnGap + Self.labelGap
            let available = bounds.width - eyeWidth.constant - Self.margin - columns
            let preferred = ChatDetailUI.font(usesLargeText ? .body : .subheadline, maximum: 47, traits: traitCollection)
            let widest = kind.title.split(whereSeparator: \.isWhitespace).map {
                (String($0) as NSString).size(withAttributes: [.font: preferred]).width
            }.max() ?? 0
            let font = available > 1 && widest > available
                ? preferred.withSize(preferred.pointSize * (available - 1) / widest) : preferred
            if name.font != font { name.font = font }
        }

        private func updateControls() {
            let visible = controls.filter { $0.toggle != nil }
            let labelledWidth = visible.reduce(0) { $0 + $1.widthAlongside }
                + tuning.spacing * CGFloat(max(0, visible.count - 1))
            let alongside = usesLargeText && labelledWidth <= bounds.width - eyeWidth.constant - Self.margin
            guard controlsLayout?.large != usesLargeText || controlsLayout?.alongside != alongside else { return }
            controlsLayout = (usesLargeText, alongside)
            for control in controls { control.useLargeTextLayout(usesLargeText, alongside: alongside) }
        }

        func apply(_ value: ChatLevelsTable.KindValues, allowsGrouping: Bool) {
            shown = value.show
            let color = shown ? PaperPalette.inkSoft : PaperPalette.inkFaint
            eye.setImage(UIImage(systemName: shown ? "eye" : "eye.slash"), for: .normal)
            eye.tintColor = color
            eye.accessibilityValue = shown ? String(localized: .ChatLevels.detailShown) : String(localized: .ChatLevels.detailHidden)
            name.textColor = shown ? PaperPalette.ink : color
            controls[0].apply(on: allowsGrouping && value.group, enabled: shown && allowsGrouping)
            controls[1].apply(on: value.short, enabled: shown)
        }

        @MainActor
        private final class KindControl {
            let stack = UIStackView()
            let toggle: UISwitch?
            private let title: UILabel
            private let column: NSLayoutConstraint
            private let switchSlot: SwitchSlot?

            var widthAlongside: CGFloat {
                guard let switchSlot else { return 0 }
                let titleSize = title.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
                return ceil(titleSize.width) + switchSlot.nativeSize.width + 4
            }

            init(title text: String, name: String, id: String, supported: Bool, change: @escaping (Bool) -> Void) {
                title = ChatDetailUI.label(.caption1, color: PaperPalette.inkSoft, maximumPointSize: 20)
                title.text = text
                title.isAccessibilityElement = false
                title.isHidden = true
                title.setContentCompressionResistancePriority(.required, for: .horizontal)
                column = stack.widthAnchor.constraint(equalToConstant: KindRow.columnWidth)
                column.isActive = true
                stack.axis = .vertical
                stack.alignment = .center
                if supported {
                    let toggle = ChatDetailAdvancedView.makeSwitch(label: "\(text): \(name)", id: id, change: change)
                    self.toggle = toggle
                    let slot = SwitchSlot(toggle)
                    switchSlot = slot
                    stack.addArrangedSubview(title)
                    stack.addArrangedSubview(slot)
                } else {
                    toggle = nil
                    switchSlot = nil
                }
            }

            func apply(on: Bool, enabled: Bool) {
                toggle?.setOn(on, animated: false)
                toggle?.isEnabled = enabled
                stack.alpha = enabled ? 1 : 0.45
            }

            func useLargeTextLayout(_ large: Bool, alongside: Bool) {
                stack.axis = large && alongside ? .horizontal : .vertical
                stack.spacing = large ? 4 : 0
                column.isActive = !large
                switchSlot?.useNativeSize(large)
                stack.isHidden = large && toggle == nil
                title.isHidden = !large
                stack.layoutMargins = .init(top: 0, left: 0, bottom: large ? 8 : 0, right: 0)
                stack.isLayoutMarginsRelativeArrangement = true
            }
        }
    }

    /// Scale the native switch to the compact slot, keeping it full-sized at accessibility sizes.
    private final class SwitchSlot: UIView {
        private let toggle: UISwitch
        private lazy var width = widthAnchor.constraint(equalToConstant: KindRow.columnWidth)
        private lazy var height = heightAnchor.constraint(equalToConstant: 21)
        var nativeSize: CGSize { toggle.sizeThatFits(.zero) }

        init(_ toggle: UISwitch) {
            self.toggle = toggle
            super.init(frame: .zero)
            addSubview(toggle)
            NSLayoutConstraint.activate([width, height])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func useNativeSize(_ nativeSize: Bool) {
            let size = nativeSize ? self.nativeSize : CGSize(width: KindRow.columnWidth, height: 21)
            width.constant = size.width
            height.constant = size.height
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let native = toggle.sizeThatFits(bounds.size)
            guard native.width > 0, native.height > 0 else { return }
            toggle.bounds = CGRect(origin: .zero, size: native)
            toggle.transform = CGAffineTransform(scaleX: bounds.width / native.width, y: bounds.height / native.height)
            toggle.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }
}
