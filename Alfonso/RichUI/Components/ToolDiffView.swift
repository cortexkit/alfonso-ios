import UIKit

@MainActor
final class ToolDiffView: ToolMeasuredView {
    nonisolated static func height(for diff: ToolDiff) -> CGFloat {
        let gaps = CGFloat(max(0, diff.hunks.count - 1)) * RichLayout.gapM
        return diff.hunks.reduce(gaps) { height, hunk in
            let titleHeight = hunk.title == nil ? 0 : RichLayout.lineHeight(.caption1) + RichLayout.gapXS
            return height + titleHeight + ToolDiffScrollView.height(for: hunk)
        }
    }

    convenience init(width: CGFloat, diff: ToolDiff) {
        self.init(box: CGSize(width: width, height: Self.height(for: diff)), diff: diff, scrollByFile: true)
    }

    init(box: CGSize, diff: ToolDiff, scrollByFile: Bool = false, path: String? = nil) {
        super.init(box: box)
        // File boxes scroll all hunks together; tool pages keep their separate hunk boxes.
        let fileScroll = scrollByFile ? ToolDiffScrollView(frame: bounds) : nil
        if let fileScroll { addSubview(fileScroll) }
        var y: CGFloat = 0
        if let path {
            let head = ToolDiffHeadView(path: path, diff: diff)
            head.frame = CGRect(x: 0, y: 0, width: box.width, height: RichLayout.lineHeight(.subheadline))
            addSubview(head)
            y = head.frame.maxY + RichLayout.gapS
        }
        for (index, hunk) in diff.hunks.enumerated() {
            if index > 0 { y += RichLayout.gapM }
            if let title = hunk.title {
                let label = RichTextView(spec: .init(text: title, style: .caption1, maxLines: 1, tone: RichPalette.inkSoft))
                let inset = scrollByFile ? RichLayout.codePad : 0
                label.frame = CGRect(x: inset, y: y, width: max(0, box.width - 2 * inset), height: RichLayout.lineHeight(.caption1))
                if let fileScroll { fileScroll.addSubview(label) } else { addSubview(label) }
                y = label.frame.maxY + RichLayout.gapXS
            }
            let height = ToolDiffScrollView.height(for: hunk)
            if let fileScroll {
                fileScroll.addHunk(hunk, at: y)
            } else {
                let scroll = ToolDiffScrollView(frame: CGRect(x: 0, y: y, width: box.width, height: height))
                scroll.addHunk(hunk, at: 0)
                addSubview(scroll)
            }
            y += height
        }
    }
}

@MainActor
final class ToolDiffHeadView: UIView {
    private let icon = UIImageView(image: UIImage(systemName: "doc"))
    private let name = UILabel()
    private let folder = UILabel()
    private let additions = UILabel()
    private let deletions = UILabel()

    init(path: String, diff: ToolDiff) {
        super.init(frame: .zero)
        let computerPath = ComputerPath(path)
        let counts = diff.hunks.reduce(into: (added: 0, deleted: 0)) { counts, hunk in
            for line in hunk.lines {
                if line.kind == .add { counts.added += 1 }
                if line.kind == .delete { counts.deleted += 1 }
            }
        }
        icon.contentMode = .scaleAspectFit
        icon.tintColor = RichPalette.inkSoft
        name.font = .systemFont(ofSize: RichTextStyleTable.font(for: .subheadline).pointSize, weight: .semibold)
        name.textColor = RichPalette.ink
        name.lineBreakMode = .byTruncatingTail
        name.text = computerPath.name
        folder.font = RichTextStyleTable.font(for: .footnote)
        folder.textColor = RichPalette.inkSoft
        folder.lineBreakMode = .byTruncatingMiddle
        folder.text = computerPath.folder
        additions.text = "+\(counts.added)"
        deletions.text = "−\(counts.deleted)"
        additions.textColor = AgentPagePalette.UIColors.moss
        deletions.textColor = AgentPagePalette.UIColors.brick
        for label in [additions, deletions] {
            label.font = .monospacedDigitSystemFont(ofSize: RichTextStyleTable.font(for: .footnote).pointSize, weight: .regular)
            label.lineBreakMode = .byClipping
        }
        [icon, name, folder, additions, deletions].forEach(addSubview)
        isAccessibilityElement = true
        accessibilityLabel = "\(path), +\(counts.added), −\(counts.deleted)"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gap = RichLayout.gapS
        let height = bounds.height
        func width(_ label: UILabel) -> CGFloat { ceil(label.intrinsicContentSize.width) }
        let minus = width(deletions), plus = width(additions)
        deletions.frame = CGRect(x: bounds.width - minus, y: 0, width: minus, height: height)
        additions.frame = CGRect(x: deletions.frame.minX - gap - plus, y: 0, width: plus, height: height)
        let iconWidth = min(height, max(0, additions.frame.minX - gap))
        icon.frame = CGRect(x: 0, y: (height - iconWidth) / 2, width: iconWidth, height: iconWidth)
        let start = icon.frame.maxX + gap
        let available = max(0, additions.frame.minX - gap - start)
        let nameWidth = min(width(name), available)
        let folderWidth = min(width(folder), max(0, available - nameWidth - gap))
        name.frame = CGRect(x: start, y: 0, width: nameWidth, height: height)
        folder.frame = CGRect(x: name.frame.maxX + gap, y: 0, width: folderWidth, height: height)
    }
}

@MainActor
private final class ToolDiffScrollView: ToolSourceScroller {
    private let pad = RichLayout.codePad
    // The library allocates a .mono line per row, leaving room for the
    // review diff's 13 pt source text with space above and below it.
    private let pitch = RichLayout.lineHeight(.mono)
    private let font = RichTextStyleTable.font(for: .monoFootnote)
    private let signFont = UIFont.monospacedSystemFont(ofSize: 12, weight: .bold)
    private let signWidth: CGFloat = 22
    private let gutterGap: CGFloat = 8

    nonisolated static func height(for hunk: ToolDiff.Hunk) -> CGFloat {
        let lineCount = hunk.lines.count + (hunk.omitted > 0 ? 1 : 0)
        return 2 * RichLayout.codePad + CGFloat(lineCount) * RichLayout.lineHeight(.mono)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = RichPalette.paper
        layer.cornerRadius = AgentCodeBlockScrollView.cornerRadius
        updateBorder()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self]) { (view: ToolDiffScrollView, _) in
            view.updateBorder()
        }
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        isDirectionalLockEnabled = true
        contentSize = bounds.size
    }

    func addHunk(_ hunk: ToolDiff.Hunk, at y: CGFloat) {
        let oldWidth = hunk.hasGutter ? numberWidth(hunk.lines.lazy.compactMap(\.old)) : 0
        let newWidth = hunk.hasGutter ? numberWidth(hunk.lines.lazy.compactMap(\.new)) : 0
        let textX = hunk.hasGutter ? signWidth + oldWidth + newWidth + 2 * gutterGap : 0
        var rows: [UIView] = []
        var widest = max(0, bounds.width - 2 * pad)
        for line in hunk.lines {
            let row = UIView()
            let palette = AgentPagePalette.UIColors.self
            switch line.kind {
            case .add: row.backgroundColor = RichPalette.faint(palette.moss, alpha: 0.14)
            case .delete: row.backgroundColor = RichPalette.faint(palette.brick, alpha: 0.10)
            case .context, .plain: break
            }
            if hunk.hasGutter {
                let sign = line.kind == .add ? "+" : line.kind == .delete ? "−" : ""
                let signLabel = label(sign, color: line.kind == .delete ? palette.brick : palette.moss, font: signFont)
                signLabel.textAlignment = .center
                signLabel.frame = CGRect(x: 0, y: 0, width: signWidth, height: pitch)
                row.addSubview(signLabel)
                row.addSubview(number(line.old, x: signWidth, width: oldWidth))
                row.addSubview(number(line.new, x: signWidth + oldWidth + gutterGap, width: newWidth))
            }
            let ink = line.kind == .delete ? palette.inkSoft : palette.ink
            let text = label(line.text, color: ink)
            if !line.text.isEmpty, line.kind == .delete || !line.marks.isEmpty {
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
                let styled = NSMutableAttributedString(string: line.text, attributes: attributes)
                if line.kind == .delete {
                    styled.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                          .strikethroughColor: RichPalette.faint(palette.brick, alpha: 0.5)],
                                         range: NSRange(location: 0, length: styled.length))
                }
                for mark in line.marks { styled.addAttribute(.backgroundColor, value: palette.amberWash, range: mark) }
                text.attributedText = styled
            }
            widest = max(widest, place(text, at: textX, in: row))
            rows.append(row)
        }
        if hunk.omitted > 0 {
            let row = UIView()
            let text = label(String(localized: .RichUI.cardMoreLines(omitted: String(hunk.omitted), count: hunk.omitted)), color: RichPalette.inkSoft)
            widest = max(widest, place(text, at: 0, in: row))
            rows.append(row)
        }
        for (index, row) in rows.enumerated() {
            row.frame = CGRect(x: pad, y: y + pad + CGFloat(index) * pitch, width: widest, height: pitch)
            addSubview(row)
        }
        contentSize.width = max(contentSize.width, widest + 2 * pad)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func updateBorder() {
        layer.borderWidth = 1 / max(1, traitCollection.displayScale)
        layer.borderColor = RichPalette.hairline.resolvedColor(with: traitCollection).cgColor
    }

    private func numberWidth(_ numbers: some Sequence<Int>) -> CGFloat {
        // Preserve the review gutter at ordinary line numbers, and widen it
        // for long files rather than truncating a number in either column.
        let digits = numbers.map { String($0).count }.max() ?? 0
        let zeroes = String(repeating: "0", count: digits) as NSString
        return max(34, ceil(zeroes.size(withAttributes: [.font: font]).width))
    }

    private func number(_ value: Int?, x: CGFloat, width: CGFloat) -> UILabel {
        let label = label(value.map(String.init) ?? "", color: RichPalette.inkSoft)
        label.textAlignment = .right
        label.frame = CGRect(x: x, y: 0, width: width, height: pitch)
        return label
    }

    private func label(_ text: String, color: UIColor, font: UIFont? = nil) -> UILabel {
        let label = UILabel()
        label.font = font ?? self.font
        label.text = text
        label.textColor = color
        label.numberOfLines = 1
        label.lineBreakMode = .byClipping
        return label
    }

    private func place(_ label: UILabel, at x: CGFloat, in row: UIView) -> CGFloat {
        if let text = label.attributedText, text.length > ToolSourceWindow.chunkLength {
            let run = sourceWindow(text, height: pitch)
            run.frame.origin.x = x
            row.addSubview(run)
            return run.frame.maxX
        }
        let naturalWidth = ceil(label.intrinsicContentSize.width)
        label.frame = CGRect(x: x, y: 0, width: naturalWidth, height: pitch)
        row.addSubview(label)
        return label.frame.maxX
    }
}
