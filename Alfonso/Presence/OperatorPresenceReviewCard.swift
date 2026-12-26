import UIKit

/// A single card backdrop with independently mounted, already measured rows.
@MainActor
struct OperatorPresenceReviewCard {
    let box: MenuBox
    /// Measured from the start of the box, including its top margin. Trailing
    /// empty sections do not move the point the reader must reach to approve.
    let lastEntryBottom: CGFloat

    init(_ review: OperatorPresenceReview, width: CGFloat, category: UIContentSizeCategory, top: CGFloat) {
        let roomy = !category.isAccessibilityCategory
        let inset: CGFloat = roomy ? 14 : 12
        let inner = max(1, width - 2 * inset)
        let headline = PaperText.font(.headline, category: category, weight: .semibold)
        let sectionFont = PaperText.font(.footnote, category: category, weight: .semibold)
        let body = PaperText.font(.body, category: category)
        let supporting = PaperText.font(.subheadline, category: category)
        let padding: CGFloat = roomy ? 14 : 9
        var rows: [MenuBox] = []
        var bottom = top
        var last: CGFloat?
        let sizingLabel = Self.makeLabel("", font: body, color: PaperPalette.ink, header: false)

        func text(_ text: String, font: UIFont, color: UIColor = PaperPalette.ink, header: Bool = false) -> MenuBox {
            // Reuse a single unattached label to measure with UIKit's own
            // wrapping rules, without creating row views or caching review text.
            sizingLabel.text = text
            sizingLabel.font = font
            let size = sizingLabel.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude))
            return MenuBox(size: CGSize(width: inner, height: ceil(size.height))) {
                Self.makeLabel(text, font: font, color: color, header: header)
            }
        }

        func append(_ row: MenuBox, gap: CGFloat) {
            let padded = row.inset(x: inset, top: gap, width: width)
            rows.append(padded)
            bottom += padded.size.height
        }

        append(text(review.title, font: headline, header: true), gap: padding)
        for section in review.sections {
            append(text(section.heading, font: sectionFont, header: true), gap: roomy ? 12 : 9)
            for entry in section.entries {
                let label = text(entry.label, font: body)
                if let detail = entry.detail {
                    let detailBox = text(detail, font: supporting, color: PaperPalette.inkSoft)
                    append(MenuBox.column([label, detailBox], gap: 1, width: inner)
                        .combined("\(entry.label), \(detail)"), gap: roomy ? 4 : 6)
                } else {
                    append(label, gap: roomy ? 4 : 6)
                }
                last = bottom
            }
        }
        rows.append(.empty(padding))
        lastEntryBottom = last ?? bottom
        box = .scrollGroup(rows, width: width, top: top, style: .paper)
    }

    private static func makeLabel(_ text: String, font: UIFont, color: UIColor, header: Bool) -> UILabel {
        let label = PaperText.label(text, color: color, header: header)
        label.font = font
        label.lineBreakMode = .byWordWrapping
        label.lineBreakStrategy = .standard
        return label
    }
}
