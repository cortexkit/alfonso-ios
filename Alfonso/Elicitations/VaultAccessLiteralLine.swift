import CoreText
import UIKit

/// Keeps each statement name intact when it could fit on a line by itself.
/// Visual line breaks don't change the source string VoiceOver reads.
final class VaultAccessLiteralLine: UIView {
    private let label = UILabel()
    private let source: NSAttributedString
    private let code: NSRange
    private let typesetter: CTTypesetter
    private let codeWidth: CGFloat
    private var measuredWidth: CGFloat?

    init(_ words: VaultAccessCardPresentation.Words, code: NSRange, font: UIFont, color: UIColor, weight: UIFont.Weight) {
        self.code = code
        let text = NSMutableAttributedString(string: words.text, attributes: [.font: font, .foregroundColor: color])
        if words.literal?.monospaced == true {
            text.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: font.pointSize, weight: weight), range: code)
        }
        source = text
        typesetter = CTTypesetterCreateWithAttributedString(text)
        codeWidth = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text.attributedSubstring(from: code)), nil, nil, nil)
        super.init(frame: .zero)
        label.font = font
        label.numberOfLines = 0
        label.lineBreakMode = .byClipping
        label.isAccessibilityElement = false
        addSubview(label)
        isAccessibilityElement = true
        accessibilityLabel = words.text
        accessibilityTraits = .staticText
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Word wrapping finds the ordinary prose breaks. Only a break within
    /// the code span needs moving, either to the start of the span or to a
    /// character boundary if even a fresh line isn't wide enough.
    func lines(for width: CGFloat) -> [NSAttributedString] {
        guard width > 0 else { return [] }
        let string = source.string as NSString
        var result: [NSAttributedString] = []
        var start = 0
        while start < source.length {
            var end = start + CTTypesetterSuggestLineBreak(typesetter, start, width)
            if end > code.location, end < NSMaxRange(code) {
                if start < code.location { end = code.location }
                else if codeWidth <= width { end = NSMaxRange(code) }
                else { end = start + CTTypesetterSuggestClusterBreak(typesetter, start, width) }
            }
            if end <= start { end = start + 1 }
            end = NSMaxRange(string.rangeOfComposedCharacterSequence(at: end - 1))
            let range = NSRange(location: start, length: end - start)
            let line = NSMutableAttributedString(attributedString: source.attributedSubstring(from: range))
            let piece = NSIntersectionRange(code, range)
            if piece.length > 0 {
                // Balance each visual line so even an oversized name cannot
                // change the direction of the trusted prose on another line.
                let attributes = source.attributes(at: piece.location, effectiveRange: nil)
                line.insert(NSAttributedString(string: VaultAccessLiteral.endIsolate, attributes: attributes),
                            at: NSMaxRange(piece) - start)
                line.insert(NSAttributedString(string: VaultAccessLiteral.isolate, attributes: attributes), at: piece.location - start)
            }
            result.append(line)
            start = end
        }
        return result
    }

    private func prepare(width: CGFloat) {
        guard measuredWidth != width else { return }
        measuredWidth = width
        let result = NSMutableAttributedString(string: "")
        for line in lines(for: width) {
            if result.length != 0, result.string.last?.isNewline != true {
                result.append(NSAttributedString(string: "\n", attributes: [.font: label.font as Any]))
            }
            result.append(line)
        }
        label.attributedText = result
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        prepare(width: size.width)
        return CGSize(width: size.width, height: label.sizeThatFits(size).height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        prepare(width: bounds.width)
        label.frame = bounds
    }
}
