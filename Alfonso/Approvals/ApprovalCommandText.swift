import UIKit

final class SandboxEscapeCodeRow: UIView {
    private let number: UILabel
    private let code: SandboxEscapeCodeText
    private let gutter: CGFloat

    /// The lines of a command, each with its number.
    static func lines(_ lines: [SandboxEscapeCard.CodeText]) -> UIView {
        let gutter = ceil(SandboxEscapeCodeText.columnWidth * CGFloat(String(lines.count).count))
        return ApprovalUI.column(lines.enumerated().map { SandboxEscapeCodeRow(number: $0 + 1, shown: $1, gutter: gutter) }, gap: 0)
    }

    init(number: Int, shown: SandboxEscapeCard.CodeText, gutter: CGFloat) {
        self.gutter = gutter
        self.number = ApprovalUI.text(String(number), SandboxEscapeCodeText.font, ApprovalUI.Palette.inkFaint)
        self.number.textAlignment = .right
        code = SandboxEscapeCodeText(text: shown)
        super.init(frame: .zero)
        addSubview(self.number)
        addSubview(code)
        isAccessibilityElement = true
        accessibilityTraits = []
        accessibilityLabel = "\(number): \(shown.string)"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: code.sizeThatFits(CGSize(width: max(0, size.width - gutter - 12), height: size.height)).height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        number.frame = CGRect(x: 0, y: 0, width: gutter, height: SandboxEscapeCodeText.font.lineHeight)
        code.frame = CGRect(x: gutter + 12, y: 0, width: max(0, bounds.width - gutter - 12), height: bounds.height)
    }
}

/// Lays out the review copy of one real line. Explicit soft breaks keep
/// markers together and leave continuation rows without a gutter number.
final class SandboxEscapeCodeText: UITextView {
    typealias Code = SandboxEscapeCard.CodeText
    private let code: Code
    private let speaksValue: Bool
    private let codeFont: UIFont
    private let continuationIndent: Int
    private var drawnWidth: CGFloat?

    init(text: Code, speaksValue: Bool = false, font: UIFont? = nil, continuationIndent: Int = 0) {
        code = text
        self.speaksValue = speaksValue
        codeFont = font ?? Self.font
        self.continuationIndent = continuationIndent
        super.init(frame: .zero, textContainer: nil)
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        textContainer.lineBreakMode = .byClipping
        // Review punctuation and invisible characters in the marked drawing;
        // do not turn command lines into links or editable fields.
        // The numbered command row speaks its own content. Standalone code
        // follows its caption and speaks the full value without soft breaks.
        isAccessibilityElement = speaksValue
        if speaksValue { accessibilityTraits = .staticText }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override var accessibilityValue: String? {
        get { speaksValue ? code.string : super.accessibilityValue }
        set { super.accessibilityValue = newValue }
    }

    override var accessibilityFrame: CGRect {
        get {
            guard speaksValue, let attributedText else { return super.accessibilityFrame }
            let ink = attributedText.boundingRect(with: bounds.size, options: .usesLineFragmentOrigin, context: nil)
            return UIAccessibility.convertToScreenCoordinates(ink, in: self)
        }
        set { super.accessibilityFrame = newValue }
    }

    static var font: UIFont {
        .monospacedSystemFont(ofSize: AskPageFonts.body.pointSize, weight: .regular)
    }

    static var columnWidth: CGFloat { columnWidth(font) }

    private static func columnWidth(_ font: UIFont) -> CGFloat {
        (" " as NSString).size(withAttributes: [.font: font]).width
    }

    private static func attributed(_ rows: [[Code.Token]], font: UIFont, continuationIndent: CGFloat = 0) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping
        paragraph.baseWritingDirection = .leftToRight
        let override = NSWritingDirection.leftToRight.rawValue | NSWritingDirectionFormatType.override.rawValue
        let base: [NSAttributedString.Key: Any] = [
            .font: font, .paragraphStyle: paragraph, .ligature: 0,
            .writingDirection: [NSNumber(value: override)], .foregroundColor: AgentPagePalette.UIColors.ink,
        ]
        // Indent the displayed rows without adding spaces to the text people can select.
        var continuation = base
        if continuationIndent > 0 {
            let indented = NSMutableParagraphStyle()
            indented.setParagraphStyle(paragraph)
            indented.firstLineHeadIndent = continuationIndent
            indented.headIndent = continuationIndent
            continuation[.paragraphStyle] = indented
        }
        let result = NSMutableAttributedString()
        for (index, row) in rows.enumerated() {
            let rowAttributes = index == 0 ? base : continuation
            for token in row {
                var attributes = rowAttributes
                switch token.style {
                case .marker: attributes[.foregroundColor] = AgentPagePalette.UIColors.brick
                case .underline:
                    attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    attributes[.underlineColor] = AgentPagePalette.UIColors.amber
                case .visibleWhitespace: attributes[.foregroundColor] = AgentPagePalette.UIColors.inkSoft
                default: break
                }
                result.append(NSAttributedString(string: token.text, attributes: attributes))
            }
            if index < rows.count - 1 { result.append(NSAttributedString(string: "\n", attributes: rowAttributes)) }
        }
        return result
    }

    private static func wrapped(_ text: Code, width: CGFloat, font: UIFont, continuationIndent: Int) -> NSAttributedString {
        let pitch = columnWidth(font)
        let widths = text.tokens.map { token in
            switch token.style {
            case .marker, .underline:
                let measured = (token.text as NSString).size(withAttributes: [.font: font]).width
                return max(1, Int(ceil(measured / pitch - 0.0001)))
            default: return 1
            }
        }
        let minimumColumns = (widths.max() ?? 1) + continuationIndent
        let columns = max(minimumColumns, Int(min(width / pitch, CGFloat(Int32.max)).rounded(.down)))
        // Even after the indent, a narrow row must fit one complete token.
        let scale = min(1, width / (CGFloat(minimumColumns) * pitch))
        let rows = wrappedRows(text.tokens, widths: widths, columns: columns, continuationIndent: continuationIndent)
        let drawnFont = scale < 1 ? font.withSize(font.pointSize * scale) : font
        return attributed(rows, font: drawnFont, continuationIndent: CGFloat(continuationIndent) * columnWidth(drawnFont))
    }

    private static func wrappedRows(_ tokens: [Code.Token], widths: [Int], columns: Int, continuationIndent: Int) -> [[Code.Token]] {
        var rows: [[Code.Token]] = [[]]
        var rowColumn = 0
        var realColumn = 0
        func append(_ token: Code.Token, width: Int) {
            if rowColumn + width > columns {
                rows.append([])
                rowColumn = continuationIndent
            }
            rows[rows.count - 1].append(token)
            rowColumn += width
            realColumn += width
        }

        for (token, width) in zip(tokens, widths) {
            if token.style == .tab {
                let advance = 8 - realColumn % 8
                append(.init(text: "→", style: .visibleWhitespace), width: 1)
                for _ in 1..<advance { append(.init(text: " ", style: .padding), width: 1) }
            } else {
                append(token, width: width)
            }
        }

        for index in rows.indices {
            let positions = Array(rows[index].indices)
            if index > 0 { markEdgeSpaces(in: &rows[index], from: positions) }
            markEdgeSpaces(in: &rows[index], from: positions.reversed())
        }
        return rows
    }

    private static func markEdgeSpaces(in row: inout [Code.Token], from positions: some Sequence<Int>) {
        for index in positions {
            switch row[index].style {
            case .space: row[index] = .init(text: "·", style: .visibleWhitespace)
            case .padding: continue
            case .visibleWhitespace:
                if row[index].text == "→" { continue }
            default: return
            }
        }
    }

    private func drawText(width: CGFloat) {
        guard width.isFinite, width > 0, drawnWidth != width else { return }
        drawnWidth = width
        attributedText = Self.wrapped(code, width: width, font: codeFont, continuationIndent: continuationIndent)
    }

    override func layoutSubviews() {
        drawText(width: bounds.width)
        super.layoutSubviews()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        Self.proposedSize(width: size.width, lineHeight: codeFont.lineHeight) { width in
            drawText(width: width)
            return super.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        } ?? .zero
    }

    static func proposedSize(width: CGFloat?, lineHeight: CGFloat = font.lineHeight, measure: (CGFloat) -> CGFloat) -> CGSize? {
        guard let width, width.isFinite, width >= 0 else { return nil }
        return CGSize(width: width, height: ceil(max(measure(width), lineHeight)))
    }
}
