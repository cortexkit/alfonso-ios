import UIKit

/// One arrival in an arrivals box, as the desktop draws it in a narrow pane
/// (`src/chat/draw.rs`, `arrival_brief` and `arrival_full`). Kept short, it
/// is one line: who it is from, what it is about and its first words, then
/// when. In full, who it is from and what it is about are a small line over
/// its words, which take at most two lines; a worker's or a sidekick's title
/// goes over the words instead.
///
/// Placed by frame from `plan(for:width:size:)`, which `height(for:width:size:)`
/// also answers from, so the row draws at exactly the height it was given.
@MainActor
final class ChatArrivalLineView: UIControl {
    private static let inset: CGFloat = 16
    private static let gap: CGFloat = 6
    private static let briefLine: CGFloat = 36
    private static let creatureSide: CGFloat = 16
    private static let signSide: CGFloat = 15

    private var row: ChatFoldLine
    private var action: () -> Void
    private let how = UIImageView()
    private let fromPicture = UIImageView()
    private let fromName = UILabel()
    private let subject = UILabel()
    private let when = UILabel()
    private let title = UILabel()
    private let words = UILabel()
    // Parts most arrivals don't show are made the first time one shows them,
    // as in `ChatCallLineView`: each view a line holds costs its share when
    // the line joins the window.
    private var highlight: UIView?
    private var rule: UIView?
    private var arrow: UIImageView?
    private var toPicture: UIImageView?
    private var toName: UILabel?
    private var above: UILabel?
    private var placedFor: (size: CGSize, textSize: UIContentSizeCategory)?

    static func draws(_ row: ChatFoldLine) -> Bool { row.style == .arrival && row.arrival != nil }

    init(_ row: ChatFoldLine, action: @escaping () -> Void) {
        self.row = row
        self.action = action
        super.init(frame: .zero)
        addAction(UIAction { [weak self] _ in self?.action() }, for: .touchUpInside)
        for image in [how, fromPicture] {
            image.contentMode = .scaleAspectFit
            image.tintColor = PaperPalette.inkSoft
        }
        how.tintColor = PaperPalette.inkFaint
        for label in [fromName, subject, when, title, words] {
            label.textColor = PaperPalette.inkSoft
        }
        title.textColor = PaperPalette.ink
        words.lineBreakMode = .byTruncatingTail
        subject.lineBreakMode = .byTruncatingTail
        for view in [how, fromPicture, fromName, subject, when, title, words] as [UIView] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        isAccessibilityElement = true
        accessibilityIdentifier = "chat-arrival"
        configure(row, action: action)
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted || highlight != nil else { return }
            madeHighlight().alpha = isHighlighted ? 1 : 0
        }
    }

    // MARK: Parts made on first use

    /// Adds a part made on first use under `below`, where the line's views
    /// stack. Its frame comes from the next layout pass.
    private func place(_ part: UIView, below: UIView) {
        part.isUserInteractionEnabled = false
        insertSubview(part, belowSubview: below)
        placedFor = nil
        setNeedsLayout()
    }

    private func madeHighlight() -> UIView {
        if let highlight { return highlight }
        let view = UIView()
        view.backgroundColor = PaperPalette.hover
        view.layer.cornerRadius = 12
        view.layer.cornerCurve = .continuous
        view.alpha = 0
        place(view, below: how)
        // The touch band is the line's bottom view, under the rule too.
        sendSubviewToBack(view)
        highlight = view
        return view
    }

    private func madeRule() -> UIView {
        if let rule { return rule }
        let view = UIView()
        view.backgroundColor = PaperPalette.hairline
        place(view, below: how)
        rule = view
        return view
    }

    /// The arrow, the other Alfonso's picture and name, for a message between two.
    private func madeTo() -> (arrow: UIImageView, picture: UIImageView, name: UILabel) {
        if let arrow, let toPicture, let toName { return (arrow, toPicture, toName) }
        let arrow = UIImageView(image: ChatLineSymbols.image("arrow.right", pointSize: 10, weight: .unspecified))
        let picture = UIImageView()
        for image in [arrow, picture] {
            image.contentMode = .scaleAspectFit
        }
        arrow.tintColor = PaperPalette.inkFaint
        picture.tintColor = PaperPalette.inkSoft
        let name = UILabel()
        name.textColor = PaperPalette.inkSoft
        for part in [arrow, picture, name] as [UIView] {
            place(part, below: subject)
        }
        (self.arrow, toPicture, toName) = (arrow, picture, name)
        return (arrow, picture, name)
    }

    private func madeAbove() -> UILabel {
        if let above { return above }
        let label = UILabel()
        label.textColor = PaperPalette.inkSoft
        place(label, below: when)
        above = label
        return label
    }

    func configure(_ row: ChatFoldLine, action: @escaping () -> Void) {
        self.row = row
        self.action = action
        guard let arrival = row.arrival else { return }
        // A message this Alfonso sent opens its call, which shows the
        // conversation it belongs to.
        let opens = arrival.opens != nil || row.call != nil
        accessibilityTraits = opens ? .button : .staticText
        isUserInteractionEnabled = opens
        let fonts = Self.fonts(at: traitCollection.preferredContentSizeCategory)
        how.image = row.symbol.flatMap { ChatLineSymbols.image($0, pointSize: 12) }
        how.isHidden = how.image == nil
        switch arrival.from {
        case .alfonso(let name, let id):
            let agent = Self.agent(id: id, name: name)
            fromPicture.image = Self.creature(agent)
            fromName.font = fonts.name
            if let agent { follow(fromPicture, agentID: agent) }
        case .mark(let mark, _):
            fromPicture.image = ChatLineSymbols.image(mark.symbol, pointSize: 12, weight: .unspecified)
            fromName.font = fonts.markName
        }
        fromName.text = arrival.from.name
        if case .alfonso(let name, let id)? = arrival.to {
            let agent = Self.agent(id: id, name: name)
            let to = madeTo()
            to.picture.image = Self.creature(agent)
            to.name.text = name
            to.name.font = fonts.name
            if let agent { follow(to.picture, agentID: agent) }
            for view in [to.arrow, to.picture, to.name] as [UIView] { view.isHidden = false }
        } else {
            toPicture?.image = nil
            toName?.text = nil
            for view in [arrow, toPicture, toName] as [UIView?] { view?.isHidden = true }
        }
        subject.font = fonts.small
        subject.text = row.short ? Self.briefWords(arrival) : (arrival.title == nil ? arrival.subject : nil)
        subject.textColor = row.short ? PaperPalette.inkSoft : PaperPalette.inkFaint
        if arrival.urgent {
            let above = madeAbove()
            above.isHidden = false
            above.font = fonts.aboveFont
            above.text = String(localized: .ChatLevels.arrivalUrgent)
            above.textColor = PaperPalette.warning
        } else if let ended = arrival.ended {
            let above = madeAbove()
            above.isHidden = false
            above.font = fonts.aboveFont
            above.text = ended.text
            above.textColor = switch ended.tone {
            case .success: PaperPalette.moss
            case .danger: PaperPalette.brick
            case .muted: PaperPalette.inkSoft
            }
        } else {
            above?.text = nil
            above?.isHidden = true
        }
        when.font = fonts.figures
        when.text = arrival.time
        title.font = fonts.title
        title.text = row.short ? nil : arrival.title
        words.font = fonts.words
        words.attributedText = row.short ? nil : Self.words(arrival, fonts: fonts)
        words.numberOfLines = 2
        if row.separator { madeRule().isHidden = false } else { rule?.isHidden = true }
        accessibilityLabel = Self.spoken(arrival)
        placedFor = nil
        setNeedsLayout()
    }

    private func follow(_ view: UIImageView, agentID: String) {
        AgentCreatureImages.follow(view, agentID: agentID) { view, image in
            if view.image !== image { view.image = image }
        }
    }

    private static func creature(_ agentID: String?) -> UIImage? {
        AgentCreatureDirectory.shared.entry(agentID: agentID)?.creature
            ?? UIImage(systemName: "person.crop.circle.fill")
    }

    /// An Alfonso by its id, or else by the name a message names it by.
    private static func agent(id: String?, name: String) -> String? {
        id ?? AgentCreatureDirectory.shared.agentID(named: name)
    }

    /// One line's words: what it is about, then who wrote it and what it says.
    static func briefWords(_ arrival: ChatArrival) -> String {
        let said = [arrival.lead, arrival.text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        return [arrival.subject, said].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{b7} ")
    }

    /// Its words, the lead set heavier.
    private static func words(_ arrival: ChatArrival, fonts: Fonts) -> NSAttributedString {
        let text = NSMutableAttributedString()
        if let lead = arrival.lead, !lead.isEmpty {
            text.append(NSAttributedString(string: lead + " ", attributes: [.font: fonts.lead, .foregroundColor: PaperPalette.ink]))
        }
        text.append(NSAttributedString(string: arrival.text, attributes: [.font: fonts.words, .foregroundColor: PaperPalette.ink]))
        return text
    }

    private static func spoken(_ arrival: ChatArrival) -> String {
        let who = arrival.to.map { String(localized: .ChatLevels.arrivalFromTo(from: arrival.from.name, to: $0.name)) }
            ?? arrival.from.name
        return [who, arrival.subject, [arrival.lead, arrival.text].compactMap { $0 }.joined(separator: " "),
                arrival.urgent ? String(localized: .ChatLevels.arrivalUrgent) : arrival.ended?.text, arrival.time]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = traitCollection.preferredContentSizeCategory
        guard bounds.width > 0, placedFor?.size != bounds.size || placedFor?.textSize != size else { return }
        placedFor = (bounds.size, size)
        let plan = Self.plan(for: row, width: bounds.width, size: size)
        rule?.frame = plan.rule ?? .zero
        highlight?.frame = CGRect(x: 0, y: plan.rule == nil ? 0 : 1, width: bounds.width,
                                  height: bounds.height - (plan.rule == nil ? 0 : 1))
        how.frame = plan.how ?? .zero
        fromPicture.frame = plan.fromPicture
        fromName.frame = plan.fromName
        arrow?.frame = plan.arrow ?? .zero
        toPicture?.frame = plan.toPicture ?? .zero
        toName?.frame = plan.toName ?? .zero
        subject.frame = plan.subject ?? .zero
        above?.frame = plan.above ?? .zero
        when.frame = plan.when
        title.frame = plan.title ?? .zero
        words.frame = plan.words ?? .zero
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            configure(row, action: action)
        }
    }

    // MARK: Measuring

    struct Fonts {
        let name: UIFont
        let markName: UIFont
        let small: UIFont
        let aboveFont: UIFont
        let figures: UIFont
        let title: UIFont
        let words: UIFont
        let lead: UIFont
    }

    private static var fontCache: [UIContentSizeCategory: Fonts] = [:]

    static func fonts(at size: UIContentSizeCategory) -> Fonts {
        if let fonts = fontCache[size] { return fonts }
        let traits = UITraitCollection(preferredContentSizeCategory: size)
        func scaled(_ font: UIFont) -> UIFont {
            UIFontMetrics(forTextStyle: .caption1).scaledFont(for: font, compatibleWith: traits)
        }
        let fonts = Fonts(name: scaled(.systemFont(ofSize: 10, weight: .semibold)),
                          markName: scaled(.systemFont(ofSize: 11, weight: .medium)),
                          small: scaled(.systemFont(ofSize: 12)),
                          aboveFont: scaled(.systemFont(ofSize: 11, weight: .medium)),
                          figures: scaled(.monospacedDigitSystemFont(ofSize: 11, weight: .regular)),
                          title: scaled(.systemFont(ofSize: 14, weight: .medium)),
                          words: scaled(.systemFont(ofSize: 14)),
                          lead: scaled(.systemFont(ofSize: 14, weight: .medium)))
        fontCache[size] = fonts
        return fonts
    }

    struct Plan {
        var height: CGFloat
        var rule: CGRect?
        var how: CGRect?
        var fromPicture: CGRect
        var fromName: CGRect
        var arrow: CGRect?
        var toPicture: CGRect?
        var toName: CGRect?
        var subject: CGRect?
        var above: CGRect?
        var when: CGRect
        var title: CGRect?
        var words: CGRect?
    }

    private static func textWidth(_ text: String?, _ font: UIFont) -> CGFloat {
        guard let text, !text.isEmpty else { return 0 }
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Where everything in a row goes, at a width and a text size.
    static func plan(for row: ChatFoldLine, width: CGFloat, size: UIContentSizeCategory) -> Plan {
        let fonts = fonts(at: size)
        let arrival = row.arrival
        let top: CGFloat = row.separator ? 1 : 0
        func line(_ font: UIFont) -> CGFloat { ceil(font.lineHeight) }
        let alfonso = if case .alfonso = arrival?.from { true } else { false }
        let nameFont = alfonso ? fonts.name : fonts.markName
        // The small line: who it is from, then what it is about, then how it
        // stands and when, at the row's end.
        let over = max(line(nameFont), line(fonts.small), line(fonts.figures), creatureSide)
        let band = row.short ? max(briefLine, over + 18) : over
        let lineTop = row.short ? top : top + 8
        let mid = lineTop + band / 2
        var x = inset
        var plan = Plan(height: 0, rule: row.separator ? CGRect(x: inset, y: 0, width: width - inset * 2, height: 1) : nil,
                        fromPicture: .zero, fromName: .zero, when: .zero)
        if row.symbol != nil {
            plan.how = CGRect(x: x, y: mid - signSide / 2, width: signSide, height: signSide)
            x += signSide + gap
        }
        var right = width - inset
        let whenWidth = textWidth(arrival?.time, fonts.figures)
        plan.when = CGRect(x: right - whenWidth, y: mid - line(fonts.figures) / 2, width: whenWidth, height: line(fonts.figures))
        right -= whenWidth + (whenWidth > 0 ? gap : 0)
        let aboveText = arrival?.urgent == true ? String(localized: .ChatLevels.arrivalUrgent) : arrival?.ended?.text
        let aboveWidth = textWidth(aboveText, fonts.aboveFont)
        if aboveWidth > 0 {
            plan.above = CGRect(x: right - aboveWidth, y: mid - line(fonts.aboveFont) / 2, width: aboveWidth,
                                height: line(fonts.aboveFont))
            right -= aboveWidth + gap
        }
        let picture = alfonso ? creatureSide : signSide
        plan.fromPicture = CGRect(x: x, y: mid - picture / 2, width: picture, height: picture)
        x += picture + 4
        let fromWidth = min(textWidth(arrival?.from.name, nameFont), max(0, (right - x) / 2))
        plan.fromName = CGRect(x: x, y: mid - line(nameFont) / 2, width: fromWidth, height: line(nameFont))
        x += fromWidth + gap
        if case .alfonso(let name, _)? = arrival?.to {
            plan.arrow = CGRect(x: x, y: mid - 6, width: 12, height: 12)
            x += 12 + gap
            plan.toPicture = CGRect(x: x, y: mid - creatureSide / 2, width: creatureSide, height: creatureSide)
            x += creatureSide + 4
            let toWidth = min(textWidth(name, fonts.name), max(0, right - x))
            plan.toName = CGRect(x: x, y: mid - line(fonts.name) / 2, width: toWidth, height: line(fonts.name))
            x += toWidth + gap
        }
        if right - x > 12 {
            plan.subject = CGRect(x: x, y: mid - line(fonts.small) / 2, width: right - x, height: line(fonts.small))
        }
        var height = lineTop + band
        if !row.short {
            height += 4
            let textWidth = max(1, width - inset * 2)
            if arrival?.title != nil {
                plan.title = CGRect(x: inset, y: height, width: textWidth, height: line(fonts.title))
                height += line(fonts.title)
            }
            let text = arrival.map { words($0, fonts: fonts) } ?? NSAttributedString()
            let full = ceil(text.boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
            let shown = text.length == 0 ? 0 : min(full, ceil(fonts.words.lineHeight * 2))
            if shown > 0 {
                plan.words = CGRect(x: inset, y: height, width: textWidth, height: shown)
                height += shown
            }
            height += 8
        }
        plan.height = height
        return plan
    }

    static func height(for row: ChatFoldLine, width: CGFloat, size: UIContentSizeCategory) -> CGFloat {
        plan(for: row, width: width, size: size).height
    }
}
