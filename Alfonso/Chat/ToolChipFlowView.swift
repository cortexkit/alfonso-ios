import UIKit
import Observation

/// One tool-activity chip: an icon beside the tool's name.
///
/// The icon and the name are explicit sibling views rather than one composite
/// glyph or a labelled image, because the SwiftUI original learned this the hard
/// way: a `Label` collapses to icon-only wherever an ambient label style says so,
/// and a hosting cell applied one — silently squeezing every chip to one width
/// and dropping the name it exists to show. Two views cannot collapse into one.
@MainActor
final class ToolChipView: UIControl {
    /// The call this chip opens, when the page carried one for it.
    ///
    /// Absent against daemons that do not send calls, in which case the chip is a
    /// plain label rather than a control — a tappable chip that
    /// opens a screen saying only the tool's name is worse than one that does not
    /// invite the tap.
    private(set) var call: AgentToolCall?

    /// The name the chip shows, for tests that assert the text survived layout.
    var name: String { (nameLabel.text ?? "") + (argumentLabel.text ?? "") + (noticeLabel.text ?? "") }

    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    private let argumentLabel = UILabel()
    private let noticeLabel = UILabel()
    private var toolName = ""
    private var baseTitle = ""
    private var argumentText = ""
    private var naturalSize = CGSize.zero
    private var baseAccessibilityLabel = ""
    private var noticeStore: SessionNoticesStore?
    private static let toolIcon = UIImage(
        systemName: "wrench.and.screwdriver",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11))
    private static let nameFont = UIFont.systemFont(ofSize: 11)
    private static let noticeFont = UIFont.systemFont(ofSize: 10)
    private static let noticeCountWidth = ceil((" · \(SessionNotice.countLabel(99) ?? "")" as NSString).size(withAttributes: [.font: noticeFont]).width)
    private static let pixelScale = UIGraphicsImageRendererFormat.default().scale
    #if DEBUG
    static var didCreateForTesting: (() -> Void)?
    #endif

    /// Space between the icon and the name, matching the SwiftUI chip.
    static let innerSpacing: CGFloat = 3
    /// Padding inside the capsule, matching the SwiftUI chip.
    static let horizontalPadding: CGFloat = 8
    static let verticalPadding: CGFloat = 3

    init(name: String, call: AgentToolCall? = nil, notices: SessionNoticesStore? = nil) {
        super.init(frame: .zero)
        #if DEBUG
        Self.didCreateForTesting?()
        #endif
        self.call = call
        // Arguments stay on one line. The flow caps a long chip's width, and
        // the label truncates instead of making the row taller after insertion.
        let title = ToolChipPresentation.text(name: name, call: call)
        let unanswered = call?.unanswered != nil
        baseTitle = Self.labelText(title, unanswered: unanswered)
        nameLabel.text = baseTitle
        nameLabel.font = Self.nameFont
        nameLabel.textColor = .secondaryLabel
        nameLabel.numberOfLines = 1
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        nameLabel.setContentHuggingPriority(.required, for: .horizontal)
        toolName = title.hasPrefix(name) ? name : title
        argumentText = String(baseTitle.dropFirst(toolName.count))

        let failed = !unanswered && call?.isError == true
        iconView.image = (failed || unanswered) ? UIImage(
            systemName: unanswered ? "minus.circle" : "exclamationmark.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11)) : Self.toolIcon
        iconView.tintColor = failed ? .systemRed : .secondaryLabel
        iconView.contentMode = .scaleAspectFit

        addSubview(iconView)
        addSubview(nameLabel)
        argumentLabel.font = nameLabel.font
        argumentLabel.textColor = nameLabel.textColor
        argumentLabel.numberOfLines = 1
        argumentLabel.lineBreakMode = .byTruncatingTail
        addSubview(argumentLabel)
        noticeLabel.font = Self.noticeFont
        noticeLabel.textColor = nameLabel.textColor
        noticeLabel.numberOfLines = 1
        addSubview(noticeLabel)

        isUserInteractionEnabled = false
        accessibilityLabel = switch call?.unanswered {
        case "not_executed": String(localized: .Chat.chipStepLimit(title: title))
        case "denied": String(localized: .Chat.chipDenied(title: title))
        case .some: String(localized: .Chat.chipNotRunSaid(title: title))
        case .none: failed ? String(localized: .Chat.chipFailed(title: title)) : title
        }
        naturalSize = Self.naturalSize(text: baseTitle, reservesNoticeSpace: call?.callKey != nil && notices != nil)
        baseAccessibilityLabel = accessibilityLabel ?? ""
        noticeStore = notices
        observeNotices()
    }

    private func observeNotices() {
        guard let noticeStore, let call else { return }
        let count = withObservationTracking {
            noticeStore.notices(for: call).count
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeNotices() }
        }
        let countLabel = SessionNotice.countLabel(count)
        nameLabel.text = countLabel == nil ? baseTitle : toolName
        argumentLabel.text = countLabel == nil ? nil : argumentText
        noticeLabel.text = countLabel.map { " · " + $0 }
        accessibilityLabel = baseAccessibilityLabel + (countLabel.map { ", " + $0 } ?? "")
        setNeedsLayout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Makes this chip open the given call. Chips without one stay plain labels.
    func attach(call: AgentToolCall, target: Any, action: Selector) {
        self.call = call
        isUserInteractionEnabled = true
        addTarget(target, action: action, for: .touchUpInside)
    }

    /// The chip's natural size: as wide as its parts, and no wider.
    ///
    /// The flow caps this width to its offered line width. The argument then
    /// truncates on one line, without changing the chip's height.
    override var intrinsicContentSize: CGSize { naturalSize }

    private static func labelText(_ title: String, unanswered: Bool) -> String {
        unanswered ? "\(title) · \(String(localized: .Chat.chipNotRun))" : title
    }

    static func naturalSize(name: String, call: AgentToolCall?, reservesNoticeSpace: Bool) -> CGSize {
        let title = ToolChipPresentation.text(name: name, call: call)
        return naturalSize(text: labelText(title, unanswered: call?.unanswered != nil),
                           reservesNoticeSpace: call?.callKey != nil && reservesNoticeSpace)
    }

    private static func naturalSize(text: String, reservesNoticeSpace: Bool) -> CGSize {
        // Match the footprint of a detached single-line UILabel: measure its
        // first line and round up to whole pixels, not whole points.
        let line = text.firstIndex(where: \.isNewline).map { String(text[..<$0]) } ?? text
        let size = text.isEmpty ? .zero : (line as NSString).size(withAttributes: [.font: nameFont])
        // Reserve the count before insertion so late notices can't move row breaks.
        let nameWidth = ceil(size.width * pixelScale) / pixelScale + (reservesNoticeSpace ? noticeCountWidth : 0)
        let nameHeight = ceil(size.height * pixelScale) / pixelScale
        // Every outcome uses the normal icon's slot, so its mark cannot reflow a row.
        let icon = toolIcon?.size ?? .zero
        return CGSize(
            width: horizontalPadding * 2 + icon.width + innerSpacing + nameWidth,
            height: max(icon.height, nameHeight) + verticalPadding * 2)
    }

    func size(fitting width: CGFloat) -> CGSize {
        Self.size(naturalSize, fitting: width)
    }

    static func size(_ natural: CGSize, fitting width: CGFloat) -> CGSize {
        return CGSize(width: min(natural.width, max(0, width)), height: natural.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A capsule whatever the size: the corner radius follows the height rather
        // than being a constant that fits only one height.
        layer.cornerRadius = bounds.height / 2
        layer.backgroundColor = UIColor.gray.withAlphaComponent(0.12).cgColor

        let icon = Self.toolIcon?.size ?? .zero
        let name = nameLabel.intrinsicContentSize
        iconView.frame = CGRect(
            x: Self.horizontalPadding,
            y: (bounds.height - icon.height) / 2,
            width: icon.width, height: icon.height)
        // Only the argument gives up space when the offered line is narrow.
        // Separate labels keep the tool's name and notice count intact.
        let available = max(0, bounds.width - iconView.frame.maxX - Self.innerSpacing - Self.horizontalPadding)
        let noticeWidth = min(available, max(0, noticeLabel.intrinsicContentSize.width))
        nameLabel.frame = CGRect(
            x: iconView.frame.maxX + Self.innerSpacing,
            y: (bounds.height - name.height) / 2,
            width: min(name.width, max(0, available - noticeWidth)), height: name.height)
        let argumentWidth = min(max(0, argumentLabel.intrinsicContentSize.width),
                                max(0, available - noticeWidth - nameLabel.frame.width))
        argumentLabel.frame = CGRect(x: nameLabel.frame.maxX, y: nameLabel.frame.minY,
                                     width: argumentWidth, height: name.height)
        noticeLabel.frame = CGRect(x: argumentLabel.frame.maxX, y: nameLabel.frame.minY,
                                   width: noticeWidth, height: name.height)
    }
}

/// A run of tool-activity chips that fills a line and wraps onto the next.
///
/// The UIKit row component behind what `ToolChipFlow` draws in SwiftUI. Chips
/// keep their natural widths and wrap; they never shrink to fit, because a tool
/// name truncated to fit a row names no tool.
///
/// The height for a width is computed from the chips' sizes alone, before
/// anything is on screen, and the laid-out view renders at exactly that height:
/// the transcript chooses each row's height ahead of insertion and forbids the
/// cell to revise it.
@MainActor
final class ToolChipFlowView: UIView {
    /// Gap between chips and between rows, matching the SwiftUI layout.
    static let spacing: CGFloat = 4

    private(set) var chips: [ToolChipView] = []
    private var detailViews: [ToolDetailsView] = []
    private var items: [UIView] { detailViews.isEmpty ? chips : detailViews }
    private var onSelect: ((AgentToolCall) -> Void)?

    private let rowsStack = UIStackView()
    /// The width the current row stacks were built for. Rebuilding rows is a
    /// function of width alone, so it happens only when the width changes.
    private var builtWidth: CGFloat = 0
    private var chipWidthLimits: [NSLayoutConstraint] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        rowsStack.axis = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = Self.spacing
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowsStack)
        NSLayoutConstraint.activate([
            rowsStack.topAnchor.constraint(equalTo: topAnchor),
            rowsStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Builds the chips for one run of activity.
    ///
    /// A chip is matched to its call by the call's own recorded position, NOT by
    /// its position in the array. The two lists describe the same activity in the
    /// same order, but a call the decoder rejected leaves a summary with no call —
    /// and position-in-array matching would then hand that chip the NEXT call,
    /// opening a screen describing something the reader did not tap.
    func configure(
        names: [String], calls: [AgentToolCall],
        notices: SessionNoticesStore? = nil,
        toolDetails: ToolContextDetailsStore? = nil,
        messageIDs: [String?] = [],
        onSelect: ((AgentToolCall) -> Void)?
    ) {
        self.onSelect = onSelect
        for item in items { item.removeFromSuperview() }
        chips = names.enumerated().map { offset, name in
            ToolChipView(name: name, call: calls.first { $0.index == offset }, notices: notices)
        }
        for (offset, chip) in chips.enumerated() {
            if let call = calls.first(where: { $0.index == offset }), onSelect != nil {
                chip.attach(
                    call: call, target: self,
                    action: #selector(chipTapped(_:)))
            }
        }
        detailViews = toolDetails.map { store in
            chips.enumerated().map { index, chip in
                ToolDetailsView(chip: chip, messageID: index < messageIDs.count ? messageIDs[index] : nil, store: store)
            }
        } ?? []
        // The row stacks were built for whatever chips existed before; they are
        // rebuilt on the next layout at the current width.
        builtWidth = 0
        setNeedsLayout()
    }

    func visibleToolMessageIDs(in viewport: CGRect, relativeTo view: UIView) -> [String] {
        detailViews.compactMap { detail in
            guard detail.chip.call != nil, viewport.intersects(detail.convert(detail.bounds, to: view)) else { return nil }
            return detail.messageID
        }
    }

    private func itemSizes(fitting width: CGFloat) -> [CGSize] {
        chips.map { detailViews.isEmpty ? $0.size(fitting: width) : ToolDetailsView.size(chip: $0.intrinsicContentSize, width: width) }
    }

    @objc private func chipTapped(_ sender: ToolChipView) {
        guard let call = sender.call else { return }
        onSelect?(call)
    }

    /// The height the chips need at the offered width, exact and side-effect free.
    ///
    /// Answered from the chips' sizes and the row-breaking rule alone — no view is
    /// laid out and nothing on screen is read, so this can run before insertion,
    /// which is when the transcript chooses a row's height.
    func height(for width: CGFloat) -> CGFloat {
        guard width > 0, chips.isEmpty == false else { return 0 }
        let rows = FlowLayout.rows(
            sizes: itemSizes(fitting: width),
            availableWidth: width, spacing: Self.spacing)
        var total: CGFloat = 0
        for row in rows { total += row.height }
        total += Self.spacing * CGFloat(max(rows.count - 1, 0))
        return ceil(total)
    }

    /// The height a run of chips with the given names needs at the offered width.
    ///
    /// Answered the same way the laid-out flow answers — from chip sizes and the
    /// row-breaking rule — without building any views before insertion.
    static func height(names: [String], calls: [AgentToolCall] = [], width: CGFloat,
                       notices: SessionNoticesStore? = nil, showsToolDetails: Bool = false) -> CGFloat {
        guard width > 0, names.isEmpty == false else { return 0 }
        let sizes = names.enumerated().map { offset, name in
            let chip = ToolChipView.naturalSize(name: name, call: calls.first { $0.index == offset },
                                                reservesNoticeSpace: notices != nil)
            return showsToolDetails ? ToolDetailsView.size(chip: chip, width: width) : ToolChipView.size(chip, fitting: width)
        }
        let rows = FlowLayout.rows(sizes: sizes, availableWidth: width, spacing: spacing)
        var total: CGFloat = 0
        for row in rows { total += row.height }
        total += spacing * CGFloat(max(rows.count - 1, 0))
        return ceil(total)
    }

    /// The width the flow naturally occupies: its widest row of chips, capped at
    /// the offered width. The row stacks are leading-aligned, so a flow given
    /// exactly this width places every chip where a filled flow would, and a
    /// trailing row can hand the flow back the space it does not use.
    func naturalWidth(for width: CGFloat) -> CGFloat {
        guard width > 0, chips.isEmpty == false else { return 0 }
        let rows = FlowLayout.rows(
            sizes: itemSizes(fitting: width),
            availableWidth: width, spacing: Self.spacing)
        let widest = rows.map(\.width).max() ?? 0
        return min(ceil(widest), width)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.width != builtWidth else { return }
        buildRows(at: bounds.width)
        builtWidth = bounds.width
    }

    /// Groups the chips into one horizontal stack per row.
    ///
    /// The grouping is the same `FlowLayout.rows` rule the measurement uses, so a
    /// chip lands on the same row in both and the height promised before insertion
    /// is the height the laid-out view renders.
    private func buildRows(at width: CGFloat) {
        NSLayoutConstraint.deactivate(chipWidthLimits)
        chipWidthLimits = items.map { $0.widthAnchor.constraint(lessThanOrEqualToConstant: width) }
        NSLayoutConstraint.activate(chipWidthLimits)
        for case let row as UIStackView in rowsStack.arrangedSubviews {
            rowsStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        let rows = FlowLayout.rows(
            sizes: itemSizes(fitting: width),
            availableWidth: width, spacing: Self.spacing)
        for row in rows {
            let line = UIStackView()
            line.axis = .horizontal
            line.alignment = .center
            line.spacing = Self.spacing
            for index in row.indices {
                line.addArrangedSubview(items[index])
            }
            rowsStack.addArrangedSubview(line)
        }
    }
}
