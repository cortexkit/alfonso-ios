import UIKit

/// Measured once at the row width; both the bell and the board draw this note.
final class NeedsYouNoteView: UIControl {
    struct Content: Equatable {
        let item: AgentPagePresentation.NeedsYouItem
        let question: NSAttributedString
        var age: String?
        var approvalStyle = false
    }

    struct Layout {
        let byline: CGSize?
        let questionHeight: CGFloat
        let advice: CGSize?
        let news: CGSize?
        let parkNote: CGSize?
        let footerHeight: CGFloat
        let height: CGFloat

        @MainActor init(_ content: Content, width: CGFloat, approvalStyle: Bool? = nil) {
            let approval = approvalStyle ?? content.approvalStyle
            let w = max(1, width - NeedsYouNoteView.left(approval) - 16)
            let gap = NeedsYouNoteView.gap(approval)
            byline = content.item.byline.map { BellDrawing.size($0, BellDrawing.meta, w) }
            questionHeight = BellDrawing.proseSize(content.question, width: w, font: BellDrawing.question,
                                                    lines: NeedsYouNoteView.headlineLines(approval, item: content.item)).height
            advice = content.item.opens ? nil : BellDrawing.size(AgentPagePresentation.unreadableAdvice, BellDrawing.meta, max(1, w - 18))
            news = content.item.news.map { BellDrawing.size($0.text, AgentBoardRow.Font.note.ui, w - NeedsYouNoteView.newsInset) }
            parkNote = content.item.parkMark?.listNote.map { BellDrawing.size($0, AgentBoardRow.Font.note.ui, w) }
            footerHeight = advice?.height ?? BellDrawing.line(BellDrawing.meta) + (content.item.showsTag ? 6 : 0)
            height = 32 + (byline.map { $0.height + gap } ?? 0) + questionHeight + gap + footerHeight
                + (news.map { $0.height + 4 } ?? 0) + (parkNote.map { $0.height + 4 } ?? 0)
        }
    }

    private let surface: PaperSurface
    private let column = NoteProseColumn()
    private let ageLabel = UILabel()
    private var content: Content?
    private var open: ((AgentPagePresentation.NeedsYouItem) -> Void)?
    private var width: CGFloat = 0
    private var footerY: CGFloat = 0
    private var footerHeight: CGFloat = 0
    private var stakesEnd: CGFloat = 0
    private let approvalStyle: Bool
    private typealias Ink = AgentPagePalette.UIColors
    var bringIntoViewOnFocus: ((CGRect) -> Void)?

    init(approvalStyle: Bool = false) {
        self.approvalStyle = approvalStyle
        surface = PaperSurface(style: .warm(radius: 18, fill: approvalStyle ? Ink.card : Ink.amberWash,
                                            border: PaperBorder(width: 0.75, color: Ink.amberLine)))
        super.init(frame: .zero)
        surface.isUserInteractionEnabled = false
        addSubview(surface)
        if approvalStyle {
            let stripe = UIView()
            stripe.frame = CGRect(x: 0, y: 0, width: 4, height: 0)
            stripe.autoresizingMask = [.flexibleHeight]
            stripe.backgroundColor = Ink.amber
            surface.content.layer.cornerRadius = 18
            surface.content.layer.cornerCurve = .continuous
            surface.content.clipsToBounds = true
            surface.content.addSubview(stripe)
        }
        addSubview(column)
        ageLabel.font = BellDrawing.meta
        ageLabel.textColor = Ink.amber.withAlphaComponent(0.8)
        ageLabel.textAlignment = .right
        addTarget(self, action: #selector(activate), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not from a nib") }

    /// The dot before the line about the documents, as beside a new reply on the Fonso's page.
    static let newsInset: CGFloat = 12
    private static func left(_ approval: Bool) -> CGFloat { approval ? 56 : 16 }
    private static func gap(_ approval: Bool) -> CGFloat { approval ? 8 : 10 }
    private static func headlineLines(_ approval: Bool, item: AgentPagePresentation.NeedsYouItem) -> Int {
        approval && item.opens ? 2 : 3
    }

    static func height(_ content: Content, width: CGFloat) -> CGFloat {
        Layout(content, width: width).height
    }

    func configure(_ content: Content, width: CGFloat, layout: Layout? = nil,
                   open: @escaping (AgentPagePresentation.NeedsYouItem) -> Void) {
        self.open = open
        guard self.content != content || self.width != width else { return }
        self.content = content
        self.width = width
        column.subviews.forEach { $0.removeFromSuperview() }
        isAccessibilityElement = true
        accessibilityTraits = content.item.opens ? [.button, .staticText] : .staticText
        setNeedsLayout()
        layoutContent(content, width: width, layout: layout ?? Layout(content, width: width, approvalStyle: approvalStyle))
    }

    func updateAge(_ age: String?) {
        guard var content, content.age != age else { return }
        content.age = age
        self.content = content
        placeAge(content)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        column.frame = bounds
    }

    private func layoutContent(_ content: Content, width: CGFloat, layout: Layout) {
        let x = Self.left(approvalStyle)
        let w = max(1, width - x - 16)
        let gap = Self.gap(approvalStyle)
        var y: CGFloat = 16
        if approvalStyle, let creature = content.item.creature {
            let face = UIImageView(image: creature)
            face.contentMode = .scaleAspectFit
            face.frame = CGRect(x: 15, y: 14, width: 32, height: 32)
            column.addSubview(face)
        } else if approvalStyle {
            column.addSubview(BellDrawing.symbol(content.item.approvalSymbol ?? "checkmark.shield", font: .systemFont(ofSize: 18, weight: .semibold),
                color: Ink.amber, frame: CGRect(x: 20, y: 16, width: 24, height: 22)))
        }
        if let byline = content.item.byline, let size = layout.byline {
            column.addSubview(BellDrawing.label(byline, font: BellDrawing.meta, color: Ink.inkSoft,
                frame: CGRect(origin: CGPoint(x: x, y: y), size: size)))
            y += size.height + gap
        }
        let rect = CGRect(x: x, y: y, width: w, height: layout.questionHeight)
        let lines = Self.headlineLines(approvalStyle, item: content.item)
        if BellDrawing.hasLinks(content.question) {
            column.addSubview(BellProseView(text: content.question, frame: rect, lines: lines))
        } else {
            let label = BellProseLabel(text: content.question, font: BellDrawing.question, measuredFrame: rect, layoutWidth: w, lines: lines)
            column.addSubview(label)
        }
        y += layout.questionHeight + gap
        if let news = content.item.news, let size = layout.news {
            let font = AgentBoardRow.Font.note.ui
            let dot = UIView(frame: CGRect(x: x, y: y + (BellDrawing.line(font) - 7) / 2, width: 7, height: 7))
            dot.backgroundColor = Ink.amber
            dot.layer.cornerRadius = 3.5
            column.addSubview(dot)
            column.addSubview(BellDrawing.label(news.text, font: font, color: Ink.ink,
                frame: CGRect(x: x + Self.newsInset, y: y, width: w - Self.newsInset, height: size.height)))
            y += size.height + 4
        }
        if let note = content.item.parkMark?.listNote, let size = layout.parkNote {
            column.addSubview(BellDrawing.label(note, font: AgentBoardRow.Font.note.ui, color: Ink.inkSoft,
                frame: CGRect(x: x, y: y, width: w, height: size.height)))
            y += size.height + 4
        }
        footerY = y
        footerHeight = layout.footerHeight
        stakesEnd = x
        if content.item.opens {
            if content.item.parkMark != nil {
                stake(AskParkMark.title, color: Ink.inkSoft)
            } else {
                if content.item.isBlocking { stake(String(localized: .Home.bellBlocks), color: Ink.brick) }
                if content.item.isHardToUndo { stake(String(localized: .Home.bellHardToUndo), color: Ink.amber) }
                if let label = content.item.previewLabel { stake(label, color: Ink.inkSoft, fitting: true) }
            }
            column.addSubview(BellDrawing.symbol("arrow.right", font: .systemFont(ofSize: 11, weight: .bold),
                color: Ink.amber, frame: CGRect(x: width - 28, y: y, width: 12, height: footerHeight)))
            column.addSubview(ageLabel)
        } else if let size = layout.advice {
            let advice = AgentPagePresentation.unreadableAdvice
            column.addSubview(BellDrawing.symbol("exclamationmark.triangle.fill", font: .systemFont(ofSize: 11, weight: .semibold),
                color: Ink.inkSoft, frame: CGRect(x: x, y: y, width: 12, height: BellDrawing.line(BellDrawing.meta))))
            column.addSubview(BellDrawing.label(advice, font: BellDrawing.meta, color: Ink.inkSoft,
                frame: CGRect(origin: CGPoint(x: x + 18, y: y), size: size)))
        }
        placeAge(content)
    }

    private func stake(_ text: String, color: UIColor, fitting: Bool = false) {
        var size = BellDrawing.size(text, BellDrawing.meta, width)
        // A preview's label is chosen by the card's sender and can be long:
        // it stays on one line, short of the age and the arrow.
        if fitting { size.width = min(size.width, max(0, width - 34 - stakesEnd - 130)) }
        let label = BellDrawing.label(text, font: BellDrawing.meta, color: color,
            frame: CGRect(x: stakesEnd, y: footerY, width: size.width + 16, height: (fitting ? BellDrawing.line(BellDrawing.meta) : size.height) + 6))
        if fitting {
            label.numberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
        }
        label.textAlignment = .center
        label.backgroundColor = color.withAlphaComponent(0.1)
        label.layer.cornerRadius = label.bounds.height / 2
        label.layer.masksToBounds = true
        column.addSubview(label)
        stakesEnd = label.frame.maxX + 6
    }

    private func placeAge(_ content: Content) {
        var labels = [content.item.byline, content.question.string, content.item.news?.text].compactMap { $0 }
        if content.item.opens {
            if let mark = content.item.parkMark {
                if let note = mark.listNote { labels.append(note) }
                labels.append(AskParkMark.title)
            } else {
                if content.item.isBlocking { labels.append(String(localized: .Home.bellBlocks)) }
                if content.item.isHardToUndo { labels.append(String(localized: .Home.bellHardToUndo)) }
                if let label = content.item.previewLabel { labels.append(label) }
            }
            if let age = content.age { labels.append(age) }
        } else {
            labels.append(AgentPagePresentation.unreadableAdvice)
        }
        accessibilityLabel = labels.joined(separator: ", ")
        ageLabel.text = content.age
        ageLabel.frame = CGRect(x: stakesEnd, y: footerY, width: max(0, width - 34 - stakesEnd),
            height: footerHeight)
    }

    @objc private func activate() {
        guard let item = content?.item, item.opens else { return }
        open?(item)
    }

    override func accessibilityActivate() -> Bool {
        guard content?.item.opens == true else { return false }
        activate()
        return true
    }

    override func accessibilityElementDidBecomeFocused() {
        super.accessibilityElementDidBecomeFocused()
        if superview != nil { bringIntoViewOnFocus?(frame) }
    }
}

/// Only a link intercepts the card tap. A plain text or empty part of the
/// note must hit the control itself so UIControl starts tracking the touch.
private final class NoteProseColumn: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}
