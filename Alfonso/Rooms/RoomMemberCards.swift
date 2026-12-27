import UIKit

@MainActor
enum RoomSheetCard {
    static func wrap(_ inner: UIView) -> PaperSurface {
        let card = PaperSurface(style: .paper, content: inner, insets: .init(top: 16, left: 16, bottom: 16, right: 16))
        card.layer.cornerCurve = .continuous
        return card
    }

    static func text(_ text: String, font: UIFont, color: UIColor) -> UIView {
        wrap(RoomMeasuredLine(text: text, font: font, color: color))
    }

    static func textHeight(_ text: String, font: UIFont, width: CGFloat) -> CGFloat {
        32 + RoomMeasuredLine.size(text: text, font: font, width: width).height
    }
}

private final class RoomMeasuredLine: UIView {
    private let label: UILabel

    init(text: String, font: UIFont, color: UIColor) {
        label = RoomsUI.label(text, font: font, color: color)
        super.init(frame: .zero)
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = CGRect(origin: .zero, size: Self.size(text: label.text ?? "", font: label.font, width: bounds.width))
    }

    static func size(text: String, font: UIFont, width: CGFloat) -> CGSize {
        let size = RoomsUI.textSize(text, font: font, width: width)
        guard size.height > ceil(font.lineHeight) else { return size }
        // Measure wrapped text with UILabel at the same width it will draw in.
        let label = RoomsUI.label(text, font: font)
        let height = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: ceil(max(size.height, height)))
    }
}

final class RoomMemberCard: UIView {
    struct Content: Equatable {
        let id: String
        let author: RoomAuthor
        let detail: String?
        let canRemove: Bool
        /// "Adding Cedar…" or "Removing Cedar…", in place of the name.
        var invitingStatus: String? = nil

        var name: String { invitingStatus ?? author.name }
    }

    private let content: Content
    private let surface: PaperSurface
    private let identity = UIView()
    private let face: UIView
    private let name: UILabel
    private let chip: UILabel?
    private let remove: PaperButton?

    init(_ content: Content, onRemove: @escaping () -> Void) {
        self.content = content
        face = RoomRowView.avatar(content.author, size: 36)
        name = RoomsUI.label(content.name, font: Self.nameFont(.large, content: content),
            color: content.invitingStatus == nil ? RoomsUI.Ink.ink : RoomsUI.Ink.inkSoft)
        chip = content.detail.map { RoomsUI.label($0, font: .systemFont(ofSize: 13), color: RoomsUI.Ink.inkSoft) }
        remove = content.canRemove ? PaperButton(String(localized: .Rooms.memberRemove), symbol: "person.badge.minus", style: .init(kind: .danger, compact: true), action: onRemove) : nil
        surface = RoomSheetCard.wrap(UIView())
        super.init(frame: .zero)
        addSubview(surface)
        surface.content.addSubview(identity)
        identity.addSubview(face)
        identity.addSubview(name)
        if let chip {
            chip.backgroundColor = RoomsUI.Ink.paper
            chip.textAlignment = .center
            chip.clipsToBounds = true
            identity.addSubview(chip)
        }
        identity.isAccessibilityElement = true
        identity.accessibilityTraits = .staticText
        identity.accessibilityLabel = [content.name, content.detail].compactMap { $0 }.joined(separator: ", ")
        if let remove {
            surface.content.addSubview(remove)
            identity.accessibilityCustomActions = [UIAccessibilityCustomAction(name: String(localized: .Rooms.memberRemove)) { _ in onRemove(); return true }]
        }
    }

    required init?(coder: NSCoder) { nil }

    private static let removeStyle = PaperButton.Style(kind: .danger, compact: true)

    private struct Metrics {
        let name: CGSize
        let chip: CGSize
        let remove: CGSize
        var identityHeight: CGFloat { max(36, name.height + (chip == .zero ? 0 : 2 + chip.height)) }
    }

    private static func metrics(_ content: Content, width: CGFloat, category: UIContentSizeCategory, scale: CGFloat) -> Metrics {
        let inside = max(1, width - 32)
        var name = RoomsUI.textSize(content.name, font: nameFont(category, content: content), width: inside - 48)
        func roundedUp(_ height: CGFloat) -> CGFloat {
            let factor = max(1, scale)
            return ceil(height * factor - 0.0001) / factor
        }
        name.height = category.isAccessibilityCategory ? ceil(name.height) : roundedUp(name.height)
        let chip = content.detail.map { text -> CGSize in
            let size = RoomsUI.textSize(text, font: chipFont(category), width: inside - 68)
            let height = category.isAccessibilityCategory ? size.height + 0.33 : roundedUp(size.height)
            return CGSize(width: size.width + 20, height: height + 10)
        } ?? .zero
        let remove = content.canRemove ? PaperButton.size(for: String(localized: .Rooms.memberRemove), width: inside, category: category, style: removeStyle, symbol: "person.badge.minus") : .zero
        return Metrics(name: name, chip: chip, remove: remove)
    }

    private static func nameFont(_ category: UIContentSizeCategory, content: Content) -> UIFont {
        PaperText.font(.body, category: category, weight: content.invitingStatus == nil ? .semibold : .regular)
    }
    private static func chipFont(_ category: UIContentSizeCategory) -> UIFont { PaperText.font(.footnote, category: category, weight: .semibold, design: .rounded) }

    static func height(_ content: Content, width: CGFloat, category: UIContentSizeCategory, scale: CGFloat) -> CGFloat {
        let layout = metrics(content, width: width, category: category, scale: scale)
        return 32 + layout.identityHeight + (content.canRemove ? 12 + layout.remove.height : 0)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        let category = traitCollection.preferredContentSizeCategory
        let layout = Self.metrics(content, width: bounds.width, category: category, scale: traitCollection.displayScale)
        let width = 48 + max(layout.name.width, layout.chip.width)
        identity.frame = CGRect(x: 0, y: 0, width: width, height: layout.identityHeight)
        face.frame = CGRect(x: 0, y: RoomsUI.unit((layout.identityHeight - 36) / 2), width: 36, height: 36)
        let labelHeight = layout.name.height + (chip == nil ? 0 : 2 + layout.chip.height)
        let top = RoomsUI.unit((layout.identityHeight - labelHeight) / 2)
        name.font = Self.nameFont(category, content: content)
        name.frame = RoomsUI.place(layout.name, x: 48, y: top)
        chip?.font = Self.chipFont(category)
        chip?.frame = RoomsUI.place(layout.chip, x: 48, y: name.frame.maxY + 2)
        chip?.layer.cornerRadius = layout.chip.height / 2
        remove?.frame = RoomsUI.place(layout.remove, x: 0, y: layout.identityHeight + 12)
    }
}

final class RoomMemberEmpty: UIView {
    private static let headline = String(localized: .Rooms.membersNone)
    private static let detail = String(localized: .Rooms.membersNoneExplained)
    private let icon = UIImageView()
    private let heading = UILabel()
    private let descriptionLabel = UILabel()
    private lazy var headingAccessibility = UIAccessibilityElement(accessibilityContainer: self)

    init() {
        super.init(frame: .zero)
        heading.text = Self.headline
        heading.isAccessibilityElement = false
        headingAccessibility.accessibilityLabel = Self.headline
        headingAccessibility.accessibilityTraits = .staticText
        heading.textColor = RoomsUI.Ink.ink
        icon.tintColor = RoomsUI.Ink.ink
        icon.contentMode = .center
        heading.numberOfLines = 0
        descriptionLabel.text = Self.detail
        descriptionLabel.textColor = RoomsUI.Ink.inkSoft
        descriptionLabel.numberOfLines = 0
        [icon, heading, descriptionLabel].forEach(addSubview)
        accessibilityElements = [headingAccessibility, descriptionLabel]
    }

    required init?(coder: NSCoder) { nil }

    static func height(width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        let font = RoomFormFont.cardTitle(category)
        let title = RoomsUI.textSize(headline, font: font, width: width - titleLeading(font))
        let message = RoomsUI.textSize(detail, font: RoomFormFont.body(category), width: width)
        return max(22, title.height) + 12 + message.height + (message.height > PaperText.lineHeight(RoomFormFont.body(category)) ? 2.33 : 0)
    }

    private static func titleLeading(_ font: UIFont) -> CGFloat { 40.67 + max(0, font.pointSize - 20) * 1.55 }

    override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        heading.font = RoomFormFont.cardTitle(category)
        descriptionLabel.font = RoomFormFont.body(category)
        let leading = Self.titleLeading(heading.font)
        let title = RoomsUI.textSize(Self.headline, font: heading.font, width: bounds.width - leading)
        icon.image = UIImage(systemName: "person.2", withConfiguration: UIImage.SymbolConfiguration(font: heading.font))
        let iconSize = icon.image?.size ?? .zero
        icon.frame = RoomsUI.place(iconSize, x: category.isAccessibilityCategory ? 0 : 2.33,
                                   y: max(0, (PaperText.lineHeight(heading.font) - iconSize.height) / 2))
        heading.frame = RoomsUI.place(title, x: leading, y: 0)
        headingAccessibility.accessibilityFrameInContainerSpace = CGRect(x: 2.33, y: 0, width: heading.frame.maxX - 2.33, height: title.height)
        var detail = RoomsUI.textSize(Self.detail, font: descriptionLabel.font, width: bounds.width)
        if detail.height > PaperText.lineHeight(descriptionLabel.font) { detail.height += 2.33 }
        descriptionLabel.frame = RoomsUI.place(detail, x: 0, y: max(22, title.height) + 12)
    }
}

final class RoomMemberHeading: UIView {
    private let header: PaperSectionHeader
    init(header: PaperSectionHeader) { self.header = header; super.init(frame: .zero); addSubview(header) }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        let size = PaperSectionHeader.size(for: String(localized: .Rooms.membersCaptionActions), width: bounds.width, category: traitCollection.preferredContentSizeCategory)
        header.frame = RoomsUI.place(size, x: 0, y: 12)
    }
}

final class RoomPendingActionView: UIView {
    private let line: UILabel
    private let button: PaperButton

    init(text: String, title: String, enabled: Bool, action: @escaping () -> Void) {
        line = RoomsUI.label(text, font: .systemFont(ofSize: 15))
        button = PaperButton(title, style: .init(kind: .primary), action: action)
        super.init(frame: .zero)
        button.isEnabled = enabled
        addSubview(line)
        addSubview(button)
    }

    required init?(coder: NSCoder) { nil }

    func size(width: CGFloat, category: UIContentSizeCategory) -> CGSize {
        let text = RoomsUI.textSize(line.text ?? "", font: RoomFormFont.body(category), width: width)
        return CGSize(width: width, height: text.height + 12 + button.measuredSize(width: width, category: category).height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        line.font = RoomFormFont.body(category)
        let text = RoomsUI.textSize(line.text ?? "", font: line.font, width: bounds.width)
        line.frame = CGRect(origin: .zero, size: text)
        button.frame = CGRect(x: 0, y: text.height + 12, width: bounds.width, height: button.measuredSize(width: bounds.width, category: category).height)
    }
}

final class RoomLifecycleActionsView: UIView {
    private static let waiting = String(localized: .Rooms.actionsWait)
    private let state: RoomLifecycleControls.State
    private let leave: PaperButton?
    private let adjourn: PaperButton?
    private let progress = UIActivityIndicatorView(style: .medium)
    private let status = UILabel()

    init(state: RoomLifecycleControls.State, confirm: @escaping (RoomLifecycleControls.Kind) -> Void) {
        self.state = state
        leave = state.canLeave ? PaperButton(String(localized: .Rooms.memberLeave), symbol: "rectangle.portrait.and.arrow.right") { confirm(.leave) } : nil
        adjourn = state.canAdjourn ? PaperButton(String(localized: .Rooms.memberAdjourn), symbol: "moon", style: .init(kind: .danger)) { confirm(.adjourn) } : nil
        super.init(frame: .zero)
        if let leave { leave.isEnabled = !state.leaving; addSubview(leave) }
        if let adjourn { adjourn.isEnabled = !state.adjourning; addSubview(adjourn) }
        if state.running {
            status.text = Self.waiting
            status.textColor = RoomsUI.Ink.ink
            status.numberOfLines = 0
            addSubview(status)
            addSubview(progress)
            progress.startAnimating()
        }
    }

    required init?(coder: NSCoder) { nil }

    struct Metrics {
        let leave: CGRect
        let adjourn: CGRect
        let status: CGRect
        var height: CGFloat { max(leave.maxY, adjourn.maxY, status.maxY) }
    }

    static func metrics(_ state: RoomLifecycleControls.State, width: CGFloat, category: UIContentSizeCategory) -> Metrics {
        var y: CGFloat = 0
        func place(_ height: CGFloat, x: CGFloat = 0, width: CGFloat) -> CGRect {
            defer { y += height + 12 }
            return CGRect(x: x, y: y, width: width, height: height)
        }
        let leave = state.canLeave ? place(PaperButton.height(for: String(localized: .Rooms.memberLeave), width: width, category: category,
            symbol: "rectangle.portrait.and.arrow.right"), width: width) : .zero
        let adjourn = state.canAdjourn ? place(PaperButton.height(for: String(localized: .Rooms.memberAdjourn), width: width, category: category,
            style: .init(kind: .danger), symbol: "moon"), width: width) : .zero
        let statusSize = RoomsUI.textSize(waiting, font: RoomFormFont.footnote(category), width: width - 28)
        let status = state.running ? place(max(20, statusSize.height), x: 28, width: statusSize.width) : .zero
        return Metrics(leave: leave, adjourn: adjourn, status: status)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        let layout = Self.metrics(state, width: bounds.width, category: category)
        leave?.frame = layout.leave
        adjourn?.frame = layout.adjourn
        status.font = RoomFormFont.footnote(category)
        status.frame = layout.status
        progress.center = CGPoint(x: 10, y: layout.status.midY)
    }
}

final class RoomWriteRefusalCard: UIView {
    private let surface = RoomSheetCard.wrap(UIView())
    private let status: UILabel
    private let details: RoomRefusalDetails

    init(_ row: RoomPendingRefusal, dismiss: @escaping () -> Void) {
        status = RoomsUI.label(row.status ?? "", font: RoomFormFont.body(.large))
        status.isHidden = row.status == nil
        details = RoomRefusalDetails(lines: Self.lines(row), mayDismiss: row.write.sendId != nil, dismiss: dismiss)
        super.init(frame: .zero)
        addSubview(surface)
        surface.content.addSubview(status)
        surface.content.addSubview(details)
    }

    required init?(coder: NSCoder) { nil }

    private static func lines(_ row: RoomPendingRefusal) -> [String] {
        [row.reasonLine, row.removalFailure].compactMap { $0 }
    }

    static func height(_ row: RoomPendingRefusal, width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        let inside = width - 32
        // A row without a headline starts with its reason lines.
        let headline = row.status.map { RoomsUI.textSize($0, font: RoomFormFont.body(category), width: inside).height + 12 } ?? 0
        return 32 + headline + RoomRefusalDetails.height(lines: lines(row), width: inside, category: category)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        let width = max(0, bounds.width - 32)
        status.font = RoomFormFont.body(traitCollection.preferredContentSizeCategory)
        let size = RoomsUI.textSize(status.text ?? "", font: status.font, width: width)
        status.frame = RoomsUI.place(size, x: 0, y: 0)
        let headline = status.isHidden ? 0 : size.height + 12
        details.frame = CGRect(x: 0, y: headline, width: width,
            height: max(0, bounds.height - 32 - headline))
    }
}
