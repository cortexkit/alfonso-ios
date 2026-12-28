import UIKit

final class RoomCardView: UIControl {
    struct Content: Equatable {
        let roomID: String
        let title: String
        let subtitle: String
        let meeting: Bool
        let ended: Bool
        let syncNote: String?
        let counts: [Count]

        struct Count: Equatable {
            let amount: Int
            let mentions: Bool
            var text: String { (mentions ? "@" : "") + (amount > 99 ? "99+" : String(amount)) }
            var accessibilityLabel: String { String(localized: mentions ? .Rooms.mentionsCount(count: amount) : .Rooms.unreadCount(count: amount)) }
        }

        init(_ row: RoomsListRow, isEnded: Bool = false, now: Date) {
            roomID = row.room.roomId
            title = row.room.title ?? String(localized: .Rooms.roomUntitled)
            meeting = row.room.mode == "meeting"
            ended = isEnded
            syncNote = row.hubFault == nil ? nil : SharedRoomWording.notSyncing
            var parts = [meeting ? String(localized: .Rooms.roomMeeting) : String(localized: .Rooms.roomChannel)]
            let state = row.room.state.lowercased()
            switch state {
            case "active": break
            case "adjourned": parts.append(String(localized: .Rooms.roomStateAdjourned))
            case "cancelled", "canceled": parts.append(String(localized: .Rooms.roomStateCancelled))
            default: parts.append(state)
            }
            if let activity = RoomWording.lastActivity(row.lastActivityDate, now: now) { parts.append(activity) }
            subtitle = parts.joined(separator: " · ")
            counts = [(row.mentionCount, true), (row.unreadCount, false)].compactMap { amount, mentions in
                guard let amount, amount > 0 else { return nil }
                return Count(amount: amount, mentions: mentions)
            }
        }

        var accessibilityLabel: String { ([title, subtitle, syncNote].compactMap { $0 } + counts.map(\.accessibilityLabel)).joined(separator: ", ") }
    }

    private typealias Ink = AgentPagePalette.UIColors
    private static let badgeFont = PaperText.font(12, weight: .bold, design: .rounded, monoDigits: true)
    private let card = PaperSurface(style: .warm(radius: 18))
    private let data: Content
    private let mark: UIView
    private let title: UILabel
    private let subtitle: UILabel
    private let syncNote: UILabel?
    private let counts: [UILabel]

    convenience init(row: RoomsListRow, isEnded: Bool = false) {
        self.init(content: Content(row, isEnded: isEnded, now: Date()), action: nil)
    }

    init(content: Content, action: (() -> Void)?) {
        data = content
        title = RoomsUI.label(content.title, font: RoomStyle.title, color: content.ended ? Ink.inkSoft : Ink.ink, lines: 2)
        subtitle = RoomsUI.label(content.subtitle, font: RoomStyle.meta, color: Ink.inkSoft, lines: 1)
        syncNote = content.syncNote.map { RoomsUI.label($0, font: RoomStyle.meta, color: Ink.inkSoft) }
        counts = content.counts.map { count in
            let label = RoomsUI.label(count.text, font: Self.badgeFont, color: count.mentions ? Ink.onAmber : Ink.inkSoft, lines: 1)
            label.layer.cornerCurve = .continuous
            label.clipsToBounds = true
            label.textAlignment = .center
            label.backgroundColor = count.mentions ? Ink.amber : Ink.bubble
            return label
        }
        mark = RoomListGlyph(roomID: content.roomID, meeting: content.meeting, ended: content.ended)
        super.init(frame: .zero)
        card.isUserInteractionEnabled = false
        card.accessibilityElementsHidden = true
        addSubview(card)
        for element in [mark, title, subtitle] + counts { card.content.addSubview(element) }
        if let syncNote { card.content.addSubview(syncNote) }
        isAccessibilityElement = true
        accessibilityLabel = content.accessibilityLabel
        accessibilityTraits = action == nil ? .staticText : .button
        if let action { addAction(UIAction { _ in action() }, for: .touchUpInside) }
    }

    required init?(coder: NSCoder) { nil }

    private static func countSizes(_ content: Content) -> [CGSize] {
        content.counts.map { count in
            let size = RoomsUI.textSize(count.text, font: badgeFont, width: 100, lines: 1)
            return CGSize(width: size.width + 14, height: size.height + 6)
        }
    }

    private static func textSizes(_ content: Content, width: CGFloat, counts: [CGSize]) -> (CGSize, CGSize, CGSize) {
        // Keep the gaps between the mark, text, spacer and pill group even
        // when there are no counts on the card.
        let available = max(1, width - 28 - 42 - 3 * 12 - 6 - counts.reduce(0) { $0 + $1.width }
            - CGFloat(max(0, counts.count - 1)) * 6)
        var title = RoomsUI.textSize(content.title, font: RoomStyle.title, width: available, lines: 2)
        // A wrapping/truncating label needs its original line width. The
        // measured ink width of an untruncated line can be narrower.
        if title.height > PaperText.lineHeight(RoomStyle.title) { title.width = available }
        let subtitle = RoomsUI.textSize(content.subtitle, font: RoomStyle.meta, width: available, lines: 1)
        let note = content.syncNote.map { RoomsUI.textSize($0, font: RoomStyle.meta, width: available) } ?? .zero
        return (title, subtitle, note)
    }

    static func height(_ content: Content, width: CGFloat) -> CGFloat {
        let (title, subtitle, note) = textSizes(content, width: width, counts: countSizes(content))
        return max(42, title.height + 3 + subtitle.height + (note == .zero ? 0 : 3 + note.height)) + 24
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        card.frame = bounds
        mark.frame = CGRect(x: 14, y: RoomsUI.unit(bounds.midY - 21), width: 42, height: 42)
        let sizes = Self.countSizes(data)
        let (primary, secondary, note) = Self.textSizes(data, width: bounds.width, counts: sizes)
        let top = RoomsUI.unit(bounds.midY - (primary.height + 3 + secondary.height + (note == .zero ? 0 : 3 + note.height)) / 2)
        title.frame = RoomsUI.place(primary, x: 68, y: top)
        subtitle.frame = RoomsUI.place(secondary, x: 68, y: top + primary.height + 3)
        syncNote?.frame = RoomsUI.place(note, x: 68, y: subtitle.frame.maxY + 3)
        var x = bounds.width - 14
        for (label, size) in zip(counts, sizes).reversed() {
            x -= size.width
            label.frame = RoomsUI.place(size, x: x, y: RoomsUI.unit(bounds.midY - size.height / 2))
            label.layer.cornerRadius = size.height / 2
            x -= 6
        }
    }

    override func accessibilityActivate() -> Bool {
        guard accessibilityTraits.contains(.button) else { return false }
        sendActions(for: .touchUpInside)
        return true
    }
}

private final class RoomListGlyph: UIView {
    private let border: PaperBorder
    private let mark: UIView

    init(roomID: String, meeting: Bool, ended: Bool = false) {
        let tint = RoomStyle.tint(for: roomID)
        let accent = ended ? Self.grey(tint.accentColor) : tint.accentColor
        border = PaperBorder(width: 1, color: accent.withAlphaComponent(0.22))
        if meeting {
            mark = RoomsUI.symbol("person.2.fill", size: 42 * 0.36, color: accent)
        } else {
            let label = RoomsUI.label("#", font: PaperText.font(21, weight: .bold, design: .rounded), color: accent)
            label.textAlignment = .center
            mark = label
        }
        super.init(frame: .zero)
        backgroundColor = ended ? Self.grey(tint.washColor) : tint.washColor
        alpha = ended ? 0.6 : 1
        layer.cornerRadius = 21
        addSubview(mark)
        accessibilityElementsHidden = true
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.refreshBorder() }
        refreshBorder()
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() { super.layoutSubviews(); mark.frame = bounds }

    private func refreshBorder() { border.apply(to: layer, traits: traitCollection) }

    private static func grey(_ color: UIColor) -> UIColor {
        UIColor { traits in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            return UIColor(white: 0.2126 * r + 0.7152 * g + 0.0722 * b, alpha: a)
        }
    }
}

final class RoomUnreachableCard: UIView {
    private let surface = PaperSurface(style: .warm(radius: 18))
    private let title: UILabel
    private let detail: UILabel
    private let icon: UIImageView

    init(note: RoomsViewModel.UnreachableNote) {
        title = RoomsUI.label(note.title, font: RoomStyle.author)
        detail = RoomsUI.label(note.detail, font: RoomStyle.meta, color: RoomsUI.Ink.inkSoft)
        icon = RoomsUI.symbol(note.symbol, size: 15, color: RoomsUI.Ink.inkSoft)
        super.init(frame: .zero)
        icon.backgroundColor = RoomsUI.Ink.hairline.withAlphaComponent(0.7)
        icon.layer.cornerRadius = 21
        isAccessibilityElement = true
        accessibilityLabel = "\(note.title), \(note.detail)"
        accessibilityTraits = .staticText
        addSubview(surface)
        [icon, title, detail].forEach(surface.content.addSubview)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        icon.frame = CGRect(x: 14, y: bounds.midY - 21, width: 42, height: 42)
        let first = RoomsUI.textSize(title.text ?? "", font: title.font, width: bounds.width - 82)
        let next = RoomsUI.textSize(detail.text ?? "", font: detail.font, width: bounds.width - 82)
        let top = bounds.midY - (first.height + 3 + next.height) / 2
        title.frame = RoomsUI.place(first, x: 68, y: top)
        detail.frame = RoomsUI.place(next, x: 68, y: top + first.height + 3)
    }
}

/// The room is not in the live list until its create reaches the hub.
final class RoomCreationCard: UIView {
    private final class Heading: UIControl {
        override func accessibilityActivate() -> Bool {
            guard accessibilityTraits.contains(.button) else { return false }
            sendActions(for: .touchUpInside)
            return true
        }
    }

    private let row: RoomPendingCreation
    private let surface = PaperSurface(style: .paper, insets: .init(top: 16, left: 16, bottom: 16, right: 16))
    private let heading = Heading()
    private let glyph: RoomListGlyph
    private let title: UILabel
    private let status: UILabel
    private let refusal: RoomRefusalDetails?

    init(row: RoomPendingCreation, showCreating: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.row = row
        let statusText = row.statusLine
        glyph = RoomListGlyph(roomID: row.create.roomId, meeting: row.create.kind == "meeting")
        title = RoomsUI.label(row.create.title, font: RoomStyle.title)
        status = RoomsUI.label(statusText, font: RoomStyle.meta, color: RoomsUI.Ink.inkSoft)
        refusal = row.reasonLine.map {
            RoomRefusalDetails(lines: [$0, row.removalFailure].compactMap { $0 }, mayDismiss: row.create.sendId != nil, dismiss: dismiss)
        }
        super.init(frame: .zero)
        addSubview(surface)
        [glyph, title, status].forEach { element in
            element.isUserInteractionEnabled = false
            heading.addSubview(element)
        }
        heading.isAccessibilityElement = true
        heading.accessibilityLabel = "\(row.create.title), \(statusText)"
        if let refusal {
            surface.content.addSubview(heading)
            heading.accessibilityTraits = .staticText
            surface.content.addSubview(refusal)
        } else {
            addSubview(heading)
            heading.accessibilityTraits = .button
            heading.addAction(UIAction { _ in showCreating() }, for: .touchUpInside)
        }
    }

    required init?(coder: NSCoder) { nil }

    private static func sizes(_ row: RoomPendingCreation, width: CGFloat) -> (title: CGSize, status: CGSize, height: CGFloat) {
        let available = max(1, width - 54)
        let title = RoomsUI.textSize(row.create.title, font: RoomStyle.title, width: available)
        let status = RoomsUI.textSize(row.statusLine, font: RoomStyle.meta, width: available)
        return (title, status, max(42, title.height + 3 + status.height))
    }

    static func height(_ row: RoomPendingCreation, width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        let inside = width - 32
        let details = row.reasonLine.map {
            12 + RoomRefusalDetails.height(lines: [$0, row.removalFailure].compactMap { $0 }, width: inside, category: category)
        } ?? 0
        return 32 + sizes(row, width: inside).height + details
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        surface.layoutIfNeeded()
        let width = max(0, bounds.width - 32)
        let size = Self.sizes(row, width: width)
        // The entire pending card is a button; a refused card only offers Dismiss.
        if refusal == nil {
            heading.frame = bounds
        } else {
            heading.frame = CGRect(x: 0, y: 0, width: width, height: size.height)
        }
        let inset: CGFloat = refusal == nil ? 16 : 0
        glyph.frame = CGRect(x: inset, y: inset + (size.height - 42) / 2, width: 42, height: 42)
        let top = inset + (size.height - size.title.height - 3 - size.status.height) / 2
        title.frame = RoomsUI.place(size.title, x: inset + 54, y: top)
        status.frame = RoomsUI.place(size.status, x: inset + 54, y: title.frame.maxY + 3)
        refusal?.frame = CGRect(x: 0, y: size.height + 12, width: width,
            height: max(0, surface.content.bounds.height - size.height - 12))
    }
}

/// The quiet reason line and action beneath a rejected room write.
final class RoomRefusalDetails: UIView {
    private let labels: [UILabel]
    private let button: PaperButton
    private static let buttonStyle = PaperButton.Style(compact: true)

    init(lines: [String], mayDismiss: Bool, dismiss: @escaping () -> Void) {
        labels = lines.map { RoomsUI.label($0, font: RoomStyle.meta, color: RoomsUI.Ink.inkSoft) }
        button = PaperButton(String(localized: .Rooms.roomRefusalDismiss), style: Self.buttonStyle, action: dismiss)
        super.init(frame: .zero)
        button.isEnabled = mayDismiss
        labels.forEach(addSubview)
        addSubview(button)
    }

    required init?(coder: NSCoder) { nil }

    static func height(lines: [String], width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        lines.reduce(CGFloat.zero) { $0 + RoomsUI.textSize($1, font: RoomStyle.meta, width: width).height + 12 }
            + PaperButton.height(for: String(localized: .Rooms.roomRefusalDismiss), width: width, category: category, style: buttonStyle)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var y: CGFloat = 0
        for label in labels {
            let size = RoomsUI.textSize(label.text ?? "", font: RoomStyle.meta, width: bounds.width)
            label.frame = RoomsUI.place(size, x: 0, y: y)
            y += size.height + 12
        }
        button.frame = RoomsUI.place(button.measuredSize(width: bounds.width, category: traitCollection.preferredContentSizeCategory), x: 0, y: y)
    }
}
