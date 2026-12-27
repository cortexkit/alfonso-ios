import UIKit

/// The names offered after an "@", standing just above the input. A sibling
/// of the command suggestions (`CommandOverlayView`): the same card, edge
/// and shadow (`CommandCardView`), the same indented hairlines between rows,
/// and each row a picture, a name and one quiet line.
///
/// Every line has a fixed height, so the list's height for its items is
/// known before it draws (`height(of:)`). Past `visibleRows` rows it scrolls,
/// and the part row showing at its edge says there is more.
@MainActor
final class MentionSuggestionListView: UIView {
    static let rowHeight: CGFloat = 52
    static let headingHeight: CGFloat = 30
    static let creatureSide: CGFloat = 28
    /// Inside the card, above the first row and below the last.
    static let verticalPadding: CGFloat = 4
    /// How many rows show before the list scrolls.
    static let visibleRows: CGFloat = 4.5

    /// A tap on a name.
    var onPick: ((MentionTarget) -> Void)?
    /// What the list shows now.
    private(set) var items: [MentionSuggestionItem] = []
    private var typed = ""

    private let card = CommandCardView()
    private let scroller = UIScrollView()
    private var stack: CommandRowStack?
    private var rows: [String: MentionSuggestionRow] = [:]
    private var headings: [String: MentionSuggestionHeading] = [:]
    /// Counts actual row construction, including rows later hidden by filtering.
    private(set) var rowsCreatedForTesting = 0

    /// The list's height for `items`: all of them, up to `visibleRows` rows.
    static func height(of items: [MentionSuggestionItem]) -> CGFloat {
        guard !items.isEmpty else { return 0 }
        return min(contentHeight(of: items), verticalPadding + visibleRows * rowHeight)
    }

    /// The height every line of `items` takes, padding included.
    static func contentHeight(of items: [MentionSuggestionItem]) -> CGFloat {
        items.reduce(verticalPadding * 2) { total, item in
            switch item {
            case .target, .outsider: total + rowHeight
            case .heading: total + headingHeight
            }
        }
    }

    /// A list standing `sideMargin` in from its own sides, as the command
    /// overlay's card does.
    init(sideMargin: CGFloat = CommandOverlayMetrics.sideMargin) {
        super.init(frame: .zero)
        backgroundColor = .clear
        accessibilityIdentifier = "mention-suggestions"
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        scroller.translatesAutoresizingMaskIntoConstraints = false
        scroller.showsHorizontalScrollIndicator = false
        scroller.alwaysBounceVertical = false
        scroller.layer.cornerRadius = CommandOverlayMetrics.cornerRadius
        scroller.layer.cornerCurve = .continuous
        scroller.clipsToBounds = true
        card.addSubview(scroller)
        card.accessibilityElements = [scroller]
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: sideMargin),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -sideMargin),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroller.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            scroller.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scroller.topAnchor.constraint(equalTo: card.topAnchor),
            scroller.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Draws `items`, with the letters typed after the "@" (`typed`) in full
    /// ink in each name. Items and letters already shown are left alone.
    func show(_ items: [MentionSuggestionItem], typed: String) {
        guard items != self.items || typed != self.typed else { return }
        self.items = items
        self.typed = typed
        if stack == nil {
            let stack = CommandRowStack()
            stack.axis = .vertical
            stack.alignment = .fill
            stack.spacing = 0
            stack.translatesAutoresizingMaskIntoConstraints = false
            scroller.addSubview(stack)
            let content = scroller.contentLayoutGuide
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                stack.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.verticalPadding),
                stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.verticalPadding),
                stack.widthAnchor.constraint(equalTo: scroller.frameLayoutGuide.widthAnchor),
            ])
            self.stack = stack
        }
        guard let stack else { return }
        var visible: [UIView] = []
        var previous: MentionSuggestionItem?
        for item in items {
            switch item {
            case .heading(let title):
                let heading: MentionSuggestionHeading
                if let cached = headings[title] {
                    heading = cached
                } else {
                    heading = MentionSuggestionHeading(title: title)
                    headings[title] = heading
                    addCached(heading, height: Self.headingHeight, to: stack)
                }
                visible.append(heading)
            case .target(let target), .outsider(let target):
                // Rows are parted by a hairline indented to the names, as the
                // command suggestions are; the first row and a row under a
                // heading need none.
                var rule = previous != nil
                if case .heading = previous { rule = false }
                var outsider = false
                if case .outsider = item { outsider = true }
                let key = "\(target.kind):\(target.name)"
                let row: MentionSuggestionRow
                if let cached = rows[key], cached.canShow(target) {
                    row = cached
                    row.replaceCreature(from: target)
                    row.update(typed: typed, rule: rule, outsider: outsider)
                } else {
                    if let old = rows[key] {
                        stack.removeArrangedSubview(old)
                        old.removeFromSuperview()
                    }
                    row = MentionSuggestionRow(target: target, typed: typed, rule: rule, outsider: outsider)
                    rowsCreatedForTesting += 1
                    rows[key] = row
                    row.addAction(UIAction { [weak self, weak row] _ in
                        if let target = row?.target { self?.onPick?(target) }
                    }, for: .touchUpInside)
                    addCached(row, height: Self.rowHeight, to: stack)
                }
                visible.append(row)
            }
            previous = item
        }
        // Filtering keeps the views and their constraints. Only a changed order
        // moves arranged views; a prefix-only edit just updates text colors and visibility.
        let wanted = Set(visible.map(ObjectIdentifier.init))
        for view in stack.arrangedSubviews { view.isHidden = !wanted.contains(ObjectIdentifier(view)) }
        let order = stack.arrangedSubviews.filter { !$0.isHidden }
        if !order.elementsEqual(visible, by: { $0 === $1 }) {
            for (index, view) in visible.enumerated() { stack.insertArrangedSubview(view, at: index) }
        }
        scroller.accessibilityElements = visible
        scroller.contentOffset = .zero
    }

    private func addCached(_ view: UIView, height: CGFloat, to stack: CommandRowStack) {
        let fixedHeight = view.heightAnchor.constraint(equalToConstant: height)
        // A hidden arranged view takes zero height; its visible height must
        // yield to the stack's hiding constraint while it is filtered out.
        fixedHeight.priority = .init(999)
        fixedHeight.isActive = true
        stack.addArrangedSubview(view)
    }

    /// Taps the row naming `name`, as a finger would, for tests.
    func pickForTesting(_ name: String) {
        guard let target = items.lazy.compactMap(\.target).first(where: { $0.name == name }) else { return }
        onPick?(target)
    }
}

/// A group's quiet heading, such as "Not in this room", with a hairline
/// across the card above it.
@MainActor
private final class MentionSuggestionHeading: UIView {
    init(title: String) {
        super.init(frame: .zero)
        let rule = UIView()
        rule.backgroundColor = AgentPagePalette.UIColors.hairline
        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = AgentPagePalette.UIColors.inkFaint
        for view in [rule, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo: leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rule.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            rule.heightAnchor.constraint(equalToConstant: 1),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityTraits = .header
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}

/// One name to mention: the creature, or a mark for the person and for
/// everyone; the name, with what was typed so far in full ink and the rest a
/// shade softer; and one quiet line under it. An agent outside the room is
/// drawn a step quieter throughout: its creature faded, and its name and line
/// in the faint ink.
@MainActor
private final class MentionSuggestionRow: UIControl {
    /// How much of an outside agent's creature shows through.
    static let outsiderFaceAlpha: CGFloat = 0.4
    private(set) var target: MentionTarget
    private let face: UIView
    private let title = UILabel()
    private let detail: UILabel
    private let line = UIView()
    private var followsCreature = false

    init(target: MentionTarget, typed: String, rule: Bool, outsider: Bool) {
        self.target = target
        face = Self.face(target)
        detail = CommandOverlayView.label(
            target.detail, font: .systemFont(ofSize: 13),
            color: outsider ? AgentPagePalette.UIColors.inkFaint : AgentPagePalette.UIColors.inkSoft)
        super.init(frame: .zero)
        title.lineBreakMode = .byTruncatingTail
        let side = MentionSuggestionListView.creatureSide
        for view in [face, title, detail] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            face.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            face.centerYAnchor.constraint(equalTo: centerYAnchor),
            face.widthAnchor.constraint(equalToConstant: side),
            face.heightAnchor.constraint(equalToConstant: side),
            title.leadingAnchor.constraint(equalTo: face.trailingAnchor, constant: 10),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            title.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            detail.topAnchor.constraint(equalTo: centerYAnchor, constant: 3),
        ])
        line.backgroundColor = AgentPagePalette.UIColors.hairline
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12 + side + 10),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.topAnchor.constraint(equalTo: topAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])
        update(typed: typed, rule: rule, outsider: outsider)
        isAccessibilityElement = true
        accessibilityLabel = target.kind == .everyone ? String(localized: .Mentions.writingMentionEverybody) : String(localized: .Mentions.writingMention(name: target.name))
        accessibilityHint = target.detail
        accessibilityTraits = .button
        accessibilityIdentifier = "mention-suggestion-\(target.name)"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func canShow(_ target: MentionTarget) -> Bool {
        self.target.kind == target.kind && self.target.name == target.name && self.target.detail == target.detail
            && (self.target.creature == nil) == (target.creature == nil)
    }

    func replaceCreature(from target: MentionTarget) {
        self.target = target
        if !followsCreature, let imageView = face as? UIImageView, imageView.image !== target.creature {
            imageView.image = target.creature
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !followsCreature, let creature = target.creature, let imageView = face as? UIImageView,
              let agent = AgentCreatureDirectory.shared.entries.values.first(where: {
                  $0.name == target.name && $0.creature === creature
              }) else { return }
        followsCreature = true
        AgentCreatureImages.follow(imageView, agentID: agent.agentID) { view, image in
            if view.image !== image { view.image = image }
        }
    }

    func update(typed: String, rule: Bool, outsider: Bool) {
        face.alpha = outsider ? Self.outsiderFaceAlpha : 1
        title.attributedText = Self.title(
            target, typed: typed,
            ink: outsider ? AgentPagePalette.UIColors.inkSoft : AgentPagePalette.UIColors.ink,
            rest: outsider ? AgentPagePalette.UIColors.inkFaint : AgentPagePalette.UIColors.inkSoft)
        detail.textColor = outsider ? AgentPagePalette.UIColors.inkFaint : AgentPagePalette.UIColors.inkSoft
        line.isHidden = !rule
    }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? AgentPagePalette.UIColors.hairline : .clear }
    }

    /// The name in `ink`, with the part not typed yet in `rest`.
    private static func title(
        _ target: MentionTarget, typed: String, ink: UIColor, rest: UIColor
    ) -> NSAttributedString {
        let name = MentionChip.label(target)
        let font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        let text = NSMutableAttributedString(string: name, attributes: [
            .font: font, .foregroundColor: ink,
        ])
        let prefix = target.kind == .everyone ? "@" + typed : typed
        let matched = (prefix as NSString).length
        if !typed.isEmpty, matched < (name as NSString).length, name.lowercased().hasPrefix(prefix.lowercased()) {
            text.addAttribute(.foregroundColor, value: rest,
                              range: NSRange(location: matched, length: (name as NSString).length - matched))
        }
        return text
    }

    /// The row's picture: the creature on its rounded tile, as the room's
    /// faces are; otherwise a tile in the card's quiet fill with a group mark
    /// for everyone or the person's first letter.
    private static func face(_ target: MentionTarget) -> UIView {
        let side = MentionSuggestionListView.creatureSide
        if let creature = target.creature {
            let image = UIImageView(image: creature)
            image.contentMode = .scaleAspectFill
            image.layer.cornerRadius = side * 0.24
            image.layer.cornerCurve = .continuous
            image.clipsToBounds = true
            image.isAccessibilityElement = false
            return image
        }
        let tile = UIView()
        tile.backgroundColor = AgentPagePalette.UIColors.bubble
        tile.layer.cornerRadius = side * 0.24
        tile.layer.cornerCurve = .continuous
        let mark: UIView
        if target.kind == .everyone {
            let symbol = UIImageView(image: UIImage(
                systemName: "person.3.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
            symbol.tintColor = AgentPagePalette.UIColors.inkSoft
            symbol.contentMode = .center
            mark = symbol
        } else {
            let letter = UILabel()
            letter.text = String(target.name.prefix(1)).uppercased()
            letter.font = .systemFont(ofSize: 13, weight: .bold)
            letter.textColor = AgentPagePalette.UIColors.inkSoft
            letter.textAlignment = .center
            mark = letter
        }
        mark.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(mark)
        NSLayoutConstraint.activate([
            mark.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            mark.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
        ])
        tile.isAccessibilityElement = false
        return tile
    }
}
