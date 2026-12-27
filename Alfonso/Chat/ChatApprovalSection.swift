import UIKit

/// Pending requests appear at every chat detail level, even when tool calls
/// are hidden. They sit above the activity line and never enter saved history.
struct ChatApprovalSection: Sendable, Equatable {
    let rows: [ChatApproval]
    let activity: String?

    static func take(_ rows: [ChatApproval], from entries: inout [AlfonChatEntry]) -> Self? {
        guard !rows.isEmpty else { return nil }
        var activity: String?
        if case .fold(let line)? = entries.last, line.style == .now {
            activity = line.title
            entries.removeLast()
        }
        return Self(rows: rows, activity: activity)
    }
}

@MainActor
final class ChatApprovalSectionView: UIView {
    private static let heading = String(localized: .Chat.approvalHeading)

    struct Layout {
        struct Button {
            let approval: ChatApproval
            let frame: CGRect
            let title: CGRect
            let detail: CGRect
            let caption: String
        }

        let content: ChatApprovalSection
        let width: CGFloat
        let category: UIContentSizeCategory
        let headingFont: UIFont
        let titleFont: UIFont
        let detailFont: UIFont
        let heading: CGRect
        let buttons: [Button]
        let activity: (entry: AlfonChatEntry, frame: CGRect)?
        let height: CGFloat

        @MainActor init(_ content: ChatApprovalSection, width: CGFloat, category: UIContentSizeCategory) {
            self.content = content
            self.width = width
            self.category = category
            headingFont = PaperText.font(.subheadline, category: category, weight: .semibold)
            titleFont = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
                for: .systemFont(ofSize: 14, weight: .medium),
                compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
            detailFont = PaperText.font(.footnote, category: category)
            let headingWidth = max(1, width - 48)
            heading = CGRect(x: 24, y: 12, width: headingWidth, height: ceil(PaperText.size(
                ChatApprovalSectionView.heading, font: headingFont, width: headingWidth).height))
            var y = heading.maxY + 10
            let words = max(1, width - 110)
            var buttons: [Button] = []
            for item in content.rows {
                let caption = item.detail
                let title = CGRect(x: 44, y: 14, width: words, height: ceil(PaperText.size(
                    item.title, font: titleFont, width: words).height))
                let detail = CGRect(x: 44, y: title.maxY + 5, width: words, height: ceil(PaperText.size(
                    caption, font: detailFont, width: words).height))
                let frame = CGRect(x: 16, y: y, width: max(1, width - 32), height: max(67, detail.maxY + 14))
                buttons.append(Button(approval: item, frame: frame, title: title, detail: detail, caption: caption))
                y = frame.maxY + 8
            }
            self.buttons = buttons
            if let text = content.activity {
                let entry = ChatFoldApplier.nowLine(text)
                let height = TranscriptRowView.height(entry: entry, width: width, runOutcomeSize: category)
                activity = (entry, CGRect(x: 0, y: y, width: width, height: height))
                y += height
            } else {
                activity = nil
            }
            height = y
        }
    }

    init(layout: Layout, open: @escaping (ChatApproval) -> Void) {
        super.init(frame: CGRect(x: 0, y: 0, width: layout.width, height: layout.height))
        let heading = PaperText.label(Self.heading, header: true)
        heading.font = layout.headingFont
        heading.frame = layout.heading
        addSubview(heading)
        for item in layout.buttons {
            let request = item.approval
            let button = UIControl(frame: item.frame)
            button.backgroundColor = PaperPalette.sunken
            button.layer.cornerRadius = 12
            button.layer.cornerCurve = .continuous
            button.isAccessibilityElement = true
            button.accessibilityTraits = .button
            button.accessibilityLabel = "\(request.title), \(item.caption)"
            button.addAction(UIAction { _ in open(request) }, for: .touchUpInside)
            let title = PaperText.label(request.title)
            title.font = layout.titleFont
            title.frame = item.title
            let detail = PaperText.label(item.caption, color: PaperPalette.inkSoft)
            detail.font = layout.detailFont
            detail.frame = item.detail
            let symbol = BudgetMediaPresentation.kinds.first { $0.key == request.kind }?.symbol ?? "photo"
            let icon = UIImageView(image: UIImage(systemName: symbol))
            icon.frame = CGRect(x: 14, y: item.title.minY, width: 20, height: 19)
            let chevron = UIImageView(image: UIImage(systemName: "chevron.forward"))
            chevron.frame = CGRect(x: item.frame.width - 24, y: item.frame.height / 2 - 7, width: 9, height: 14)
            for image in [icon, chevron] {
                image.tintColor = PaperPalette.inkSoft
                image.contentMode = .scaleAspectFit
                button.addSubview(image)
            }
            button.addSubview(title)
            button.addSubview(detail)
            addSubview(button)
        }
        if let activity = layout.activity {
            let row = TranscriptRowView()
            row.frame = activity.frame
            row.render(entry: activity.entry, onSelectCall: { _ in })
            addSubview(row)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}
