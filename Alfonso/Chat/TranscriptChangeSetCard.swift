import UIKit

/// A set of changes an Alfonso sent, drawn as the desktop draws it: a head
/// with the repository, which change it is and its totals, then up to four of
/// its files with their own totals, then how many more there are. The whole
/// card opens the changes. Its sizes are fixed, so its height is known before
/// it is drawn and never changes.
@MainActor
final class TranscriptChangeSetCard: UIControl {
    static let shownFiles = 4
    private static let inset: CGFloat = 10
    private static let headHeight: CGFloat = 30
    private static let rowHeight: CGFloat = 18
    private static let bottom: CGFloat = 6
    private static let headFont = UIFont.systemFont(ofSize: 12.5, weight: .medium)
    private static let pathFont = UIFont.systemFont(ofSize: 11.5)
    private static let figureFont = UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
    private static let letterFont = UIFont.monospacedSystemFont(ofSize: 10, weight: .regular)

    static func height(for diff: TranscriptSpokenMessage.Diff) -> CGFloat {
        let rows = min(shownFiles, diff.files.count) + (diff.files.count > shownFiles ? 1 : 0)
        return headHeight + (rows == 0 ? 0 : 1 + CGFloat(rows) * rowHeight + bottom)
    }

    /// Which change it is, as the desktop names it.
    static func changeLabel(_ changes: TranscriptSpokenMessage.Diff.Changes) -> String {
        switch changes {
        case let .pullRequest(number, _): String(localized: .Chat.diffPullRequest(number: String(number)))
        case let .commit(sha): String(localized: .Chat.diffCommit(commit: String(sha.prefix(7))))
        case let .range(base, head): String(localized: .Chat.diffRange(from: String(base.prefix(7)), to: String(head.prefix(7))))
        }
    }

    private let icon = UIImageView(image: UIImage(systemName: "plus.forwardslash.minus"))
    private let head = UILabel()
    private let totals = UILabel()
    private let rule = UIView()
    private var rows: [(letter: UILabel, path: UILabel, totals: UILabel)] = []
    private let more = UILabel()

    init(diff: TranscriptSpokenMessage.Diff) {
        super.init(frame: .zero)
        backgroundColor = PaperPalette.card
        layer.cornerRadius = 8
        layer.borderWidth = 1
        icon.tintColor = PaperPalette.inkFaint
        icon.preferredSymbolConfiguration = .init(pointSize: 13)
        head.font = Self.headFont
        head.textColor = PaperPalette.ink
        head.lineBreakMode = .byTruncatingMiddle
        head.text = "\(diff.repository.displayName) \u{b7} \(Self.changeLabel(diff.changes))"
        totals.attributedText = Self.figures(added: diff.added, removed: diff.removed)
        rule.backgroundColor = PaperPalette.hairline
        rule.isHidden = diff.files.isEmpty
        for file in diff.files.prefix(Self.shownFiles) {
            let letter = UILabel()
            letter.font = Self.letterFont
            letter.textColor = PaperPalette.inkFaint
            letter.text = file.from != nil ? "R" : file.binary ? "B" : "M"
            let path = UILabel()
            path.lineBreakMode = .byTruncatingMiddle
            path.attributedText = Self.path(file)
            let figures = UILabel()
            figures.attributedText = Self.figures(added: file.added, removed: file.removed)
            rows.append((letter, path, figures))
        }
        let hidden = diff.files.count - Self.shownFiles
        more.font = Self.pathFont
        more.textColor = PaperPalette.inkFaint
        more.text = hidden > 0 ? String(localized: .Chat.diffMoreFiles(number: String(hidden), count: hidden)) : nil
        more.isHidden = hidden <= 0
        for view in [icon, head, totals, rule, more] + rows.flatMap({ [$0.letter, $0.path, $0.totals] as [UIView] }) {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = diff.spokenLabel
        accessibilityIdentifier = "transcript-message-diff"
        updateBorder()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// "+12 −3" in green and red; a total the producer didn't give is left out.
    private static func figures(added: Int?, removed: Int?) -> NSAttributedString {
        let text = NSMutableAttributedString()
        if let added {
            text.append(.init(string: "+\(added)", attributes: [.font: figureFont, .foregroundColor: PaperPalette.moss]))
        }
        if let removed {
            if text.length > 0 { text.append(.init(string: " ", attributes: [.font: figureFont])) }
            text.append(.init(string: "\u{2212}\(removed)", attributes: [.font: figureFont, .foregroundColor: PaperPalette.brick]))
        }
        return text
    }

    /// A file's path; a renamed one reads "old → new" with the old part quiet.
    private static func path(_ file: TranscriptSpokenMessage.Diff.File) -> NSAttributedString {
        let text = NSMutableAttributedString()
        if let from = file.from {
            text.append(.init(string: "\(from) \u{2192} ", attributes: [.font: pathFont, .foregroundColor: PaperPalette.inkFaint]))
        }
        text.append(.init(string: file.path, attributes: [.font: pathFont, .foregroundColor: PaperPalette.ink]))
        return text
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        let inset = Self.inset
        icon.frame = CGRect(x: inset, y: (Self.headHeight - 16) / 2, width: 16, height: 16)
        let totalsWidth = ceil(totals.intrinsicContentSize.width)
        totals.frame = CGRect(x: width - inset - totalsWidth, y: 0, width: totalsWidth, height: Self.headHeight)
        let headX = icon.frame.maxX + 8
        head.frame = CGRect(x: headX, y: 0, width: max(0, totals.frame.minX - 8 - headX), height: Self.headHeight)
        rule.frame = CGRect(x: 0, y: Self.headHeight, width: width, height: 1)
        var y = Self.headHeight + 1
        for row in rows {
            row.letter.frame = CGRect(x: inset, y: y, width: 12, height: Self.rowHeight)
            let figures = ceil(row.totals.intrinsicContentSize.width)
            row.totals.frame = CGRect(x: width - inset - figures, y: y, width: figures, height: Self.rowHeight)
            let pathX = inset + 18
            row.path.frame = CGRect(x: pathX, y: y, width: max(0, row.totals.frame.minX - 8 - pathX), height: Self.rowHeight)
            y += Self.rowHeight
        }
        more.frame = CGRect(x: inset + 18, y: y, width: max(0, width - inset * 2 - 18), height: Self.rowHeight)
    }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? PaperPalette.hairline : PaperPalette.card }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        updateBorder()
    }

    private func updateBorder() {
        layer.borderColor = PaperPalette.hairline.resolvedColor(with: traitCollection).cgColor
    }
}
