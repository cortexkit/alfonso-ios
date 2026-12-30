import SignedKit
import UIKit

/// Says why something didn't work and what the person can do: at the top of a page or a sheet as a card, or without its own card
/// inside another one.
///
/// VoiceOver reads all sentences as one element, in their order, and each button by itself.
final class TroubleView: UIView {
    enum Look: Equatable {
        case card
        /// Below a control in a card that is there already.
        case plain
        /// In the place of a page's own quiet sentence, in its font and color and without a sign. `isCentered` is for a page whose
        /// sentence stands in the middle: every line and every button does, too.
        case line(UIFont.TextStyle, UIColor, UIFont.Weight = .regular, isCentered: Bool = false)
    }

    /// - Parameters:
    ///   - lead: What the page itself says before the reason, such as what became of the request, with the space or mark that
    ///     follows it. It stands on the same line in ``Look/line(_:_:_:isCentered:)`` and nowhere else.
    ///   - place: Where the page knows that the step leads, when it's more exact than what the reason says.
    ///   - open: Opens a place of the app. Without it there's no button for a step.
    ///   - openPage: Opens a web page that helps, in the person's browser.
    ///   - tryAgain: Sends the same request again. The button only shows when that does no harm.
    static func box(_ trouble: Trouble, look: Look = .card, after lead: String? = nil, width: CGFloat, category: UIContentSizeCategory,
                    text: CauseText = CauseText(), place: TroublePlace? = nil, open: ((TroublePlace) -> Void)? = nil,
                    openPage: @escaping (URL) -> Void = { UIApplication.shared.open($0) }, tryAgain: (() -> Void)? = nil,
                    copyDestination: TextCopyDestination? = nil) -> MenuBox {
        let padding: CGFloat = look == .card ? 16 : 0
        var layout = Layout(look: look, width: max(1, width - 2 * padding), category: category, text: text)
        layout.add(trouble, after: lead, copyDestination: copyDestination)
        if let link = trouble.first.link, let page = URL(string: link.text) {
            layout.addButton(layout.text.string(link.title)) { openPage(page) }
        }
        if let page = trouble.first.page.flatMap(URL.init(string:)) {
            layout.addButton(String(localized: .Trouble.openProviderPage)) { openPage(page) }
        }
        if let open, let place = place ?? trouble.first.step?.place { layout.addButton(place.title) { open(place) } }
        if let tryAgain, trouble.first.canTryAgain { layout.addButton(String(localized: .Trouble.tryAgain), action: tryAgain) }
        let content = MenuBox(size: CGSize(width: layout.width, height: layout.height)) { [layout] in TroubleView(layout) }
        guard look == .card else { return content }
        // A button brings its own room below the text of its title.
        return content.inset(x: padding, top: padding, bottom: padding - layout.roomBelow).card(.warm(radius: 18))
    }

    private init(_ layout: Layout) {
        super.init(frame: .zero)
        let buttons = layout.controls.map { box, origin -> UIView in
            let view = box.make()
            view.frame = CGRect(origin: origin, size: box.size)
            addSubview(view)
            return view
        }
        // The command stands above its box, so taps have to go through the texts.
        let texts = MenuBox.positioned(layout.texts, width: layout.width, height: layout.textHeight).make()
        texts.frame = CGRect(x: 0, y: 0, width: layout.width, height: layout.textHeight)
        texts.isUserInteractionEnabled = false
        addSubview(texts)
        let sentences = UIAccessibilityElement(accessibilityContainer: self)
        sentences.accessibilityAttributedLabel = layout.spoken
        sentences.accessibilityTraits = .staticText
        sentences.accessibilityFrameInContainerSpace = texts.frame
        accessibilityElements = [sentences as Any] + buttons.map { $0 as Any }
    }

    required init?(coder: NSCoder) { nil }

    @MainActor
    private struct Layout {
        let width: CGFloat
        private(set) var texts: [(MenuBox, CGPoint)] = []
        private(set) var controls: [(MenuBox, CGPoint)] = []
        private(set) var height: CGFloat = 0
        private(set) var textHeight: CGFloat = 0
        /// How much of ``height`` is empty because a button is taller than its title.
        private(set) var roomBelow: CGFloat = 0
        let spoken = NSMutableAttributedString()

        private let look: Look
        private let category: UIContentSizeCategory
        let text: CauseText
        /// Where the texts begin, beside the sign.
        private let leading: CGFloat
        private var column: CGFloat { max(1, width - leading) }
        /// The font and the color of all sentences in ``Look/line(_:_:_:isCentered:)``.
        private var quiet: (style: UIFont.TextStyle, color: UIColor, weight: UIFont.Weight)? {
            if case let .line(style, color, weight, _) = look { (style, color, weight) } else { nil }
        }
        private var isCentered: Bool { if case .line(_, _, _, isCentered: true) = look { true } else { false } }
        private var alignment: NSTextAlignment { isCentered ? .center : .natural }

        init(look: Look, width: CGFloat, category: UIContentSizeCategory, text: CauseText) {
            (self.look, self.width, self.category, self.text) = (look, width, category, text)
            if case .line = look {
                leading = 0
                return
            }
            let font = PaperText.font(.subheadline, category: category, weight: .semibold)
            let sign = MenuBox.icon(look == .card ? "exclamationmark.triangle" : "info.circle", size: font.pointSize, weight: .medium,
                                    color: look == .card ? PaperPalette.amber : PaperPalette.ink)
            // At the largest sizes the words need the whole width.
            if category.isAccessibilityCategory {
                leading = 0
                texts = [(sign, .zero)]
                height = sign.size.height + 6
            } else {
                leading = sign.size.width + 10
                texts = [(sign, CGPoint(x: 0, y: MenuFurnitureLayout.align((font.lineHeight - sign.size.height) / 2)))]
            }
        }

        mutating func add(_ trouble: Trouble, after lead: String?, copyDestination: TextCopyDestination?) {
            let line = trouble.first
            if let quiet {
                let says = NSMutableAttributedString(string: lead ?? "")
                says.append(text.attributed(line.says))
                place(.text(says.string, PaperText.font(quiet.style, category: category, weight: quiet.weight), quiet.color, width: column,
                            alignment: alignment), gap: 0)
                say(says)
                for sentence in [line.help, trouble.reason?.says].compactMap(\.self) {
                    add(sentence, quiet.style, quiet.weight, quiet.color, gap: 4)
                }
            } else {
                add(line.says, .subheadline, .semibold, PaperPalette.ink, gap: 0)
                if let help = line.help { add(help, .subheadline, .regular, PaperPalette.inkSoft, gap: 4) }
                if let reason = trouble.reason { add(reason.says, .footnote, .regular, PaperPalette.inkSoft, gap: 8) }
            }
            for quote in line.quotes + (trouble.reason?.quotes ?? []) { add(quote) }
            if let doubt = line.doubt {
                add(doubt, quiet?.style ?? .subheadline, quiet?.weight ?? .regular, quiet?.color ?? PaperPalette.ink, gap: quiet == nil ? 8 : 4)
            }
            if let command = line.command { add(command, copyDestination: copyDestination) }
            if let code = trouble.unknownCode { addUnknown(code, details: trouble.details, copyDestination: copyDestination) }
            textHeight = height
        }

        mutating func addButton(_ title: String, action: @escaping () -> Void) {
            let words = MenuBox.text(title, PaperText.font(.subheadline, category: category, weight: .semibold), PaperPalette.info,
                                     width: column, alignment: alignment)
            let room = max(0, (44 - words.size.height) / 2)
            let button = words.inset(top: room, bottom: room).action(title, perform: action)
            controls.append((button, CGPoint(x: start(of: button), y: height)))
            height += button.size.height
            roomBelow = min(room, 12)
        }

        private mutating func add(_ sentence: SharedSentence, _ style: UIFont.TextStyle, _ weight: UIFont.Weight, _ color: UIColor,
                                  gap: CGFloat) {
            place(.text(text.string(sentence), PaperText.font(style, category: category, weight: weight), color, width: column,
                        alignment: alignment), gap: gap)
            say(text.attributed(sentence))
        }

        /// Words from outside stand by themselves and in quotation marks, with who said them below.
        private mutating func add(_ quote: CauseWords.Quote) {
            let marks = text.region
            let words = (marks.quotationBeginDelimiter ?? "“") + quote.text + (marks.quotationEndDelimiter ?? "”")
            place(.text(words, PaperText.font(.footnote, category: category), PaperPalette.ink, width: column, alignment: alignment), gap: 8)
            say(NSAttributedString(string: words))
            guard let from = quote.from else { return }
            place(.text(from, PaperText.font(.caption1, category: category), PaperPalette.inkSoft, width: column, alignment: alignment), gap: 2)
            say(NSAttributedString(string: from))
        }

        private mutating func add(_ command: CauseWords.Command, copyDestination: TextCopyDestination?) {
            add(command.title, .footnote, .regular, PaperPalette.inkSoft, gap: 12)
            let words = MenuBox.text(command.text, PaperText.font(.footnote, category: category, design: .monospaced), PaperPalette.ink,
                                     width: column - 60)
            let size = CGSize(width: column, height: max(44, words.size.height + 8) + 8)
            let y = height + 6
            controls.append((MenuBox(size: size) { PairingCommandText(command: command.text, copyDestination: copyDestination) }
                .card(.init(radius: 12, fill: PaperPalette.bubble, border: .init(width: 0, color: .clear), shadow: nil)),
                CGPoint(x: leading, y: y)))
            texts.append((words, CGPoint(x: leading + 12, y: y + (size.height - words.size.height) / 2)))
            height = y + size.height
            say(NSAttributedString(string: command.text))
        }

        private mutating func addUnknown(_ code: String, details: String, copyDestination: TextCopyDestination?) {
            let words = MenuBox.text(code, PaperText.font(.caption1, category: category, design: .monospaced), PaperPalette.inkSoft,
                                     width: column, alignment: alignment)
            let button = TroubleCopyButton.box(details, category: category, width: column, copyDestination: copyDestination)
            if !isCentered, words.size.width + 12 + button.size.width <= column {
                texts.append((words, CGPoint(x: leading, y: height + (button.size.height - words.size.height) / 2)))
                controls.append((button, CGPoint(x: width - button.size.width, y: height)))
            } else {
                place(words, gap: 8)
                controls.append((button, CGPoint(x: start(of: button), y: height)))
            }
            height += button.size.height
            let title = PaperText.lineHeight(PaperText.font(.subheadline, category: category, weight: .semibold))
            roomBelow = min(max(0, (button.size.height - title) / 2), 12)
            say(NSAttributedString(string: code))
        }

        private mutating func place(_ box: MenuBox, gap: CGFloat) {
            height += gap
            texts.append((box, CGPoint(x: start(of: box), y: height)))
            height += box.size.height
        }

        private func start(of box: MenuBox) -> CGFloat {
            isCentered ? MenuFurnitureLayout.align((width - box.size.width) / 2) : leading
        }

        private func say(_ words: NSAttributedString) {
            if spoken.length > 0 { spoken.append(NSAttributedString(string: "\n")) }
            spoken.append(words)
        }
    }
}

/// Copies the details of a fault and says so in its own place for a moment.
private final class TroubleCopyButton: UIButton {
    private let details: String
    private let copyDestination: TextCopyDestination?
    private let words: UILabel
    private var feedback: Task<Void, Never>?

    static func box(_ details: String, category: UIContentSizeCategory, width: CGFloat, copyDestination: TextCopyDestination?) -> MenuBox {
        let font = PaperText.font(.subheadline, category: category, weight: .semibold)
        let sizes = [String(localized: .Trouble.copyDetails), String(localized: .Trouble.copied)]
            .map { MenuBox.text($0, font, PaperPalette.info, width: width).size }
        let size = CGSize(width: sizes.map(\.width).max() ?? 0, height: max(44, sizes.map(\.height).max() ?? 0))
        return MenuBox(size: size) { TroubleCopyButton(details, font: font, copyDestination: copyDestination) }
    }

    private init(_ details: String, font: UIFont, copyDestination: TextCopyDestination?) {
        (self.details, self.copyDestination) = (details, copyDestination)
        words = PaperText.label("", color: PaperPalette.info)
        words.font = font
        super.init(frame: .zero)
        addSubview(words)
        addAction(UIAction { [weak self] _ in self?.copyDetails() }, for: .touchUpInside)
        show(copied: false)
    }

    required init?(coder: NSCoder) { nil }

    deinit { feedback?.cancel() }

    override func layoutSubviews() {
        super.layoutSubviews()
        words.frame = bounds
    }

    private func show(copied: Bool) {
        let title = copied ? String(localized: .Trouble.copied) : String(localized: .Trouble.copyDetails)
        words.text = title
        accessibilityLabel = title
    }

    private func copyDetails() {
        (copyDestination ?? TextCopyDestination()).copy(details)
        Haptics.play(.light)
        show(copied: true)
        feedback?.cancel()
        feedback = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            self?.show(copied: false)
        }
    }
}
