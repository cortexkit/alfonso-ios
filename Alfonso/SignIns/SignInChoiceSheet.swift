import UIKit

/// A sheet with a short list of choices, one primary button and Cancel:
/// Desktop's version chooser and cost dialog, as phone page sheets. The
/// primary button stays dimmed until something is chosen.
@MainActor
final class SignInChoiceSheet: MenuScrollPage {
    struct Choice: Equatable {
        /// How a choice is marked: a radio circle, as Desktop's chooser and
        /// cost dialog draw it, or the first letter of its name on a small
        /// tile, as Desktop's plan picker does.
        enum Mark: Equatable { case radio, letter }

        let id: String
        let title: String
        let detail: String?
        let badge: String?
        var mark: Mark = .radio
    }

    private let heading: String
    private let intro: String?
    private let choices: [Choice]
    private let footer: [String]
    /// A line in amber for the chosen option, when saving it loses something.
    private let warning: (@MainActor (String) -> String?)?
    /// A soft line under the choices (and any warning), in place of a footer.
    private let note: String?
    private let confirmTitle: String
    private let onConfirm: @MainActor (String) -> Void
    private let extra: (title: String, perform: @MainActor () -> Void)?
    /// Whether a choice can be saved now. One that can't is dimmed and never
    /// marked as the current one.
    private let available: (@MainActor (String) -> Bool)?
    /// Why a choice is dimmed, shown under the choices.
    private let unavailableLine: String?
    /// Whether what the choices were drawn from still holds. Once it doesn't,
    /// the sheet closes without saving and calls `onStale`.
    private let isLive: (@MainActor () -> Bool)?
    private let onStale: (@MainActor () -> Void)?
    private var closing = false
    /// The choice the sheet opened on. The primary button stays dimmed until
    /// another is chosen.
    private let initial: String?
    private(set) var selected: String?

    init(title: String, intro: String?, choices: [Choice], selected: String?, footer: [String], confirm: String,
         warning: (@MainActor (String) -> String?)? = nil, note: String? = nil,
         extra: (title: String, perform: @MainActor () -> Void)? = nil,
         available: (@MainActor (String) -> Bool)? = nil, unavailableLine: String? = nil,
         isLive: (@MainActor () -> Bool)? = nil, onStale: (@MainActor () -> Void)? = nil,
         onConfirm: @escaping @MainActor (String) -> Void) {
        heading = title
        self.intro = intro
        self.choices = choices
        self.selected = selected
        initial = selected
        self.footer = footer
        self.warning = warning
        self.note = note
        confirmTitle = confirm
        self.extra = extra
        self.available = available
        self.unavailableLine = unavailableLine
        self.isLive = isLive
        self.onStale = onStale
        self.onConfirm = onConfirm
        super.init()
        PaperSheetStyle.apply(to: self, detents: [.medium(), .large()])
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 24 }
    override var topPadding: CGFloat { 31 }
    override var bottomPadding: CGFloat { 12 }

    /// A key's name with its label, kept on one line: "DeepSeek · work".
    static func displayName(_ row: SignInRow) -> String {
        guard let label = row.label, !label.isEmpty else { return row.name }
        return "\(row.name)\u{00A0}·\u{00A0}\(label)"
    }

    func choose(_ id: String) {
        guard choices.contains(where: { $0.id == id }), isAvailable(id) else { return }
        selected = id
        refresh()
    }

    private func isAvailable(_ id: String) -> Bool { available?(id) != false }

    var canConfirm: Bool {
        guard !closing, isLive?() != false, let selected else { return false }
        return selected != initial && isAvailable(selected)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // A dismissal asked for while the sheet was still opening is ignored.
        if closing { dismiss(animated: true) }
    }

    private func closeIfStale() {
        guard !closing, isLive?() == false else { return }
        closing = true
        // Closing changes the page behind, so it can't happen during a render.
        Task { @MainActor [weak self, onStale] in
            self?.dismiss(animated: true)
            onStale?()
        }
    }

    func confirm() {
        guard canConfirm, let selected else { return }
        closing = true
        let onConfirm = onConfirm
        dismiss(animated: true) { onConfirm(selected) }
    }

    func performExtra() {
        guard !closing, let perform = extra?.perform else { return }
        closing = true
        dismiss(animated: true) { perform() }
    }

    override func renderToken() -> MenuRenderToken? { nil }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        closeIfStale()
        let body = PaperText.font(.body, category: category)
        var rows = [MenuBox.text(heading, PaperSheetStyle.titleFont(category), PaperPalette.ink, width: width, header: true)]
        if let intro { rows.append(MenuBox.text(intro, body, PaperPalette.ink, width: width).inset(top: 12)) }
        let options = choices.enumerated().map { index, choice in
            Self.option(choice, isChosen: choice.id == selected, isAvailable: isAvailable(choice.id), width: width,
                        category: category, divider: index < choices.count - 1) { [weak self] in self?.choose(choice.id) }
        }
        rows.append(MenuBox.column(options, gap: 0, width: width).card(.paper).inset(top: 16))
        if let unavailableLine, choices.contains(where: { !isAvailable($0.id) }) {
            rows.append(MenuBox.text(unavailableLine, SignInsLayout.detailFont(category), PaperPalette.inkSoft, width: width,
                                     bodyLeading: true).inset(top: 8))
        }
        if let selected, isAvailable(selected), let warning = warning?(selected) {
            rows.append(MenuBox.text(warning, body, PaperPalette.warning, width: width).inset(top: 16))
        }
        if let note {
            rows.append(MenuBox.text(note, SignInsLayout.detailFont(category), PaperPalette.inkSoft, width: width,
                                     bodyLeading: true).inset(top: 8))
        }
        for (index, line) in footer.enumerated() {
            let font = index == 0 ? body : SignInsLayout.detailFont(category)
            rows.append(MenuBox.text(line, font, index == 0 ? PaperPalette.ink : PaperPalette.inkSoft, width: width,
                                     bodyLeading: index > 0).inset(top: index == 0 ? 16 : 6))
        }
        rows.append(Self.button(confirmTitle, style: .init(kind: .primary), width: width, category: category,
                           enabled: canConfirm) { [weak self] in self?.confirm() }.inset(top: 20))
        if let extra {
            rows.append(Self.button(extra.title, style: .init(), width: width, category: category,
                               enabled: true) { [weak self] in self?.performExtra() }.inset(top: 9))
        }
        rows.append(Self.button(SignInsWords.cancel, style: .init(), width: width, category: category,
                           enabled: true) { [weak self] in self?.dismiss(animated: true) }.inset(top: 9))
        return rows
    }

    /// One choice as this sheet and the one for a computer draw it.
    static func option(_ choice: Choice, isChosen: Bool, isAvailable enabled: Bool, width: CGFloat,
                       category: UIContentSizeCategory, divider: Bool, choose: @escaping () -> Void) -> MenuBox {
        let inset = SignInsLayout.inset
        let inner = max(1, width - 2 * inset)
        let chosen = enabled && isChosen
        let mark: MenuBox = switch choice.mark {
        case .radio:
            MenuBox.icon(chosen ? "circle.inset.filled" : "circle", size: 20,
                         color: chosen ? PaperPalette.ink : PaperPalette.inkFaint)
        case .letter:
            letterTile(choice.title, category: category)
        }
        let badgeFont = SignInsLayout.detailFont(category)
        let badge = choice.badge.map { text -> MenuBox in
            let words = MenuBox.text(text, badgeFont, PaperPalette.inkSoft, width: SignInsLayout.natural(text, badgeFont) + 1, lines: 1)
            guard choice.mark == .radio else { return words }
            return words.inset(x: 8, top: 3, bottom: 3)
                .card(.init(radius: 10, fill: PaperPalette.bubble, border: PaperBorder(width: 0, color: .clear), shadow: nil))
        }
        let textWidth = max(1, inner - mark.size.width - 14 - (badge.map { $0.size.width + 8 } ?? 0))
        let titleFont = choice.mark == .radio ? SignInsLayout.labelFont(category) : PaperText.font(.body, category: category)
        var lines = [MenuBox.text(choice.title, titleFont, PaperPalette.ink, width: textWidth)]
        if let detail = choice.detail {
            lines.append(MenuBox.text(detail, SignInsLayout.detailFont(category), PaperPalette.inkSoft, width: textWidth,
                                      bodyLeading: true))
        }
        let words = MenuBox.column(lines, gap: 3, width: textWidth)
        let vertical: CGFloat = 14
        let height = max(words.size.height, mark.size.height) + 2 * vertical
        var pieces: [(MenuBox, CGPoint)] = [
            (mark, CGPoint(x: inset, y: choice.mark == .radio ? vertical : (height - mark.size.height) / 2)),
            (words, CGPoint(x: inset + mark.size.width + 14, y: (height - words.size.height) / 2)),
        ]
        if let badge { pieces.append((badge, CGPoint(x: inset + inner - badge.size.width, y: (height - badge.size.height) / 2))) }
        if divider { pieces.append((SignInsLayout.rule(width: inner), CGPoint(x: inset, y: height - 0.5))) }
        let content = MenuBox.positioned(pieces, width: width, height: height)
        let label = [choice.title, choice.detail, choice.badge].compactMap { $0 }.joined(separator: ", ")
        return MenuBox(size: content.size) {
            let view = content.make()
            view.frame = CGRect(origin: .zero, size: content.size)
            view.isUserInteractionEnabled = false
            let button = UIButton(type: .custom)
            button.backgroundColor = chosen ? PaperPalette.hover : .clear
            button.addSubview(view)
            button.accessibilityLabel = label
            button.isEnabled = enabled
            button.accessibilityTraits = chosen ? [.button, .selected] : enabled ? .button : [.button, .notEnabled]
            view.alpha = enabled ? 1 : 0.4
            button.addAction(UIAction { _ in choose() }, for: .touchUpInside)
            return button
        }
    }

    /// The first letter of a plan's name on a small tile.
    private static func letterTile(_ title: String, category: UIContentSizeCategory) -> MenuBox {
        let side: CGFloat = 28
        let letter = ProviderLogo.letter(for: title)
        return MenuBox(size: CGSize(width: side, height: side)) {
            let label = UILabel(frame: CGRect(x: 0, y: 0, width: side, height: side))
            label.text = letter
            label.textAlignment = .center
            label.textColor = PaperPalette.inkSoft
            label.font = PaperText.font(12, weight: .semibold)
            label.backgroundColor = PaperPalette.bubble
            label.layer.cornerRadius = 7
            label.layer.cornerCurve = .continuous
            label.clipsToBounds = true
            label.isAccessibilityElement = false
            return label
        }
    }

    static func button(_ title: String, style: PaperButton.Style, width: CGFloat, category: UIContentSizeCategory,
                       enabled: Bool, action: @escaping () -> Void) -> MenuBox {
        let height = max(44, PaperButton.height(for: title, width: width, category: category, style: style))
        return MenuBox(size: CGSize(width: width, height: height)) {
            let button = PaperButton(title, style: style, action: action)
            button.isEnabled = enabled
            return button
        }
    }
}
