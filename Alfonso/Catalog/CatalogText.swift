import SignedKit
import UIKit

/// Draws what the shared rules say about packages. A sentence of the app is spoken in its own language. What a publisher has written stands as
/// plain text and never as Markdown.
@MainActor
struct CatalogText {
    typealias Rules = CatalogRules

    let layout: HiringLayout
    var text = CauseText()

    // MARK: As text

    func string(_ sentence: SharedSentence) -> String { text.string(sentence) }

    func string(_ line: Rules.Line) -> String {
        switch line {
        case let .ours(sentence): string(sentence)
        case let .own(text): text
        case let .prose(prose): Self.string(prose)
        case .other: ""
        }
    }

    static func string(_ prose: Rules.Prose) -> String { prose.paragraphs.map(string).joined(separator: "\n") }

    static func string(_ paragraph: Rules.Paragraph) -> String {
        paragraph.parts.map { part in
            switch part {
            case let .words(text), let .code(text), let .lookalike(text): text
            case .other: ""
            }
        }.joined()
    }

    func string(_ by: Rules.Publisher) -> String { [string(by.name), by.certified.map(string)].compactMap { $0 }.joined(separator: ", ") }

    // MARK: On the page

    func words(_ sentence: SharedSentence, width: CGFloat? = nil, style: UIFont.TextStyle = .subheadline, weight: UIFont.Weight = .regular,
               color: UIColor = PaperPalette.ink) -> MenuBox {
        layout.words(string(sentence), width: width ?? layout.inside, style: style, weight: weight, color: color).speaking(sentence.language)
    }

    func note(_ sentence: SharedSentence, width: CGFloat? = nil, color: UIColor = PaperPalette.inkSoft) -> MenuBox {
        words(sentence, width: width, style: .caption1, color: color)
    }

    func words(_ line: Rules.Line, width: CGFloat? = nil, style: UIFont.TextStyle = .subheadline, weight: UIFont.Weight = .regular,
               color: UIColor = PaperPalette.ink) -> MenuBox {
        if case let .ours(sentence) = line { return words(sentence, width: width, style: style, weight: weight, color: color) }
        return layout.words(string(line), width: width ?? layout.inside, style: style, weight: weight, color: color)
    }

    /// Who has published it, with CortexKit's seal beside a name that has it.
    func publisher(_ by: Rules.Publisher, width: CGFloat? = nil) -> MenuBox {
        let width = width ?? layout.inside
        guard by.certified != nil else { return words(by.name, width: width, style: .caption1, color: PaperPalette.inkSoft) }
        let seal = MenuBox.icon("checkmark.seal.fill", size: 12, color: PaperPalette.inkSoft)
        let name = words(by.name, width: width - seal.size.width - 4, style: .caption1, color: PaperPalette.inkSoft)
        return .line([name, seal], gap: 4).combined(string(by))
    }

    /// The label on the left and its values beside it, or below it with large letters.
    func fact(_ fact: Rules.Fact) -> MenuBox {
        let left = layout.inside * 0.36, isStacked = layout.category.isAccessibilityCategory
        let room = isStacked ? layout.inside : layout.inside - left - 12
        let label = words(fact.label, width: isStacked ? layout.inside : left, color: PaperPalette.inkSoft)
        let values = MenuBox.column(fact.values.map { words($0, width: room) }, gap: 3, width: room)
        if isStacked { return .column([label, values], gap: 4, width: layout.inside) }
        return .positioned([(label, .zero), (values, .init(x: left + 12, y: 0))], width: layout.inside, height: max(label.size.height, values.size.height))
    }

    func warning(_ sentence: SharedSentence) -> MenuBox {
        CatalogPageLayout.warning(layout) { words(sentence, width: $0) }
    }

    func warning(_ text: String) -> MenuBox { CatalogPageLayout.warning(layout) { layout.words(text, width: $0) } }

    func warning(_ line: Rules.Line) -> MenuBox { leading("exclamationmark.triangle.fill", color: PaperPalette.amber) { words(line, width: $0) } }

    func heading(_ sentence: SharedSentence) -> MenuBox { heading(string(sentence)).speaking(sentence.language) }

    func heading(_ title: String) -> MenuBox {
        .text(title, PaperText.font(.caption1, category: layout.category, weight: .semibold), PaperPalette.inkSoft, width: layout.width, header: true)
    }

    func section(_ title: MenuBox, _ rows: [MenuBox]) -> MenuBox {
        .column([title, layout.group(rows, ruleStart: layout.cardInset)], gap: 6, width: layout.width)
    }

    /// A picture that stands beside the first line of what it belongs to.
    func leading(_ symbol: String, width: CGFloat? = nil, color: UIColor = PaperPalette.ink, picture: String? = nil, store: CatalogLogoStore = .shared,
                 body: (CGFloat) -> MenuBox) -> MenuBox {
        let width = width ?? layout.inside
        let icon = MenuBox.catalogLogo(picture.flatMap(CatalogLogoHash.init), symbol: symbol, size: 16, color: color, store: store)
        let y = max(0, (PaperText.font(.subheadline, category: layout.category).lineHeight - icon.size.height) / 2)
        let x = icon.size.width + layout.leadingGap
        let text = body(max(1, width - x))
        return .positioned([(icon, CGPoint(x: 0, y: y)), (text, CGPoint(x: x, y: 0))], width: width, height: max(y + icon.size.height, text.size.height))
    }

    func action(_ sentence: SharedSentence, enabled: Bool = true, perform: @escaping () -> Void) -> MenuBox {
        let title = string(sentence)
        return layout.row(title, trailing: enabled ? layout.chevron() : nil).action(title, enabled: enabled, perform: perform).speaking(sentence.language)
    }

    /// A box that the person ticks. `hint` tells VoiceOver which list it belongs to, because two lists can have a choice of the same name.
    func tick(_ title: String, below: SharedSentence? = nil, weight: UIFont.Weight = .regular, isOn: Bool, enabled: Bool, hint: String? = nil,
              set: @escaping (Bool) -> Void) -> MenuBox {
        let row = leading(isOn ? "checkmark.circle.fill" : "circle", color: enabled ? PaperPalette.ink : PaperPalette.inkFaint) { width in
            let words = layout.words(title, width: width, weight: weight)
            guard let below else { return words }
            return .column([words, note(below, width: width)], gap: 3, width: width)
        }
        let button = row.action([title, below.map(string)].compactMap { $0 }.joined(separator: ", "), enabled: enabled) { set(!isOn) }
        return MenuBox(size: button.size) {
            let view = button.make()
            if isOn { view.accessibilityTraits.insert(.selected) }
            view.accessibilityHint = hint
            return view
        }
    }

    func capsule(_ title: String, symbol: String? = nil, primary: Bool = false, enabled: Bool = true, perform: @escaping () -> Void) -> MenuBox {
        let button = PaperButton(title, symbol: symbol, style: .init(kind: primary ? .primary : .quiet), action: perform)
        button.isEnabled = enabled
        button.traitOverrides.preferredContentSizeCategory = layout.category
        return layout.box(button, width: layout.width, height: max(44, button.measuredSize(width: layout.width, category: layout.category).height))
    }

    func capsule(_ sentence: SharedSentence, symbol: String? = nil, primary: Bool = false, enabled: Bool = true, perform: @escaping () -> Void) -> MenuBox {
        capsule(string(sentence), symbol: symbol, primary: primary, enabled: enabled, perform: perform).speaking(sentence.language)
    }

    /// A program or a comparison can be longer than UIKit can paint as one label. TextKit 1 lays out its last line even before it scrolls into view.
    func listing(_ text: String) -> MenuBox {
        let view = UITextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = false
        view.isScrollEnabled = false
        view.dataDetectorTypes = []
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.heightTracksTextView = false
        view.textContainer.lineBreakMode = .byWordWrapping
        view.backgroundColor = .clear
        view.font = PaperText.font(.caption1, category: layout.category, design: .monospaced)
        view.textColor = PaperPalette.ink
        view.text = text
        view.isAccessibilityElement = true
        view.accessibilityTraits = .staticText
        let size = view.sizeThatFits(CGSize(width: layout.inside, height: .greatestFiniteMagnitude))
        return layout.box(view, width: layout.inside, height: ceil(size.height))
    }

    func code(_ line: Rules.Line, width: CGFloat? = nil) -> MenuBox { code(string(line), width: width) }

    func code(_ text: String, width: CGFloat? = nil) -> MenuBox {
        .text(text, PaperText.font(.caption1, category: layout.category, design: .monospaced), PaperPalette.inkSoft, width: width ?? layout.inside,
              selectable: true)
    }
}

extension CatalogRules.PackageKey {
    /// The picture of its kind, until its own is there.
    var symbol: String {
        switch kind {
        case "plugin": "puzzlepiece.extension"
        case "skill": "book"
        case "flow": "flowchart"
        case "persona": "person"
        case "memory-profile": "brain"
        case "ability": "cursorarrow.rays"
        default: "shippingbox"
        }
    }
}

/// The picture of a category, which is this app's own. The rules have its name.
enum CatalogShelfSymbol {
    static func name(_ code: String) -> String {
        switch code {
        case "ai_models": "sparkles"
        case "browser_and_desktop": "macwindow"
        case "calendar": "calendar"
        case "code": "chevron.left.forwardslash.chevron.right"
        case "communication": "envelope"
        case "data": "cylinder.split.1x2"
        case "design": "pencil.and.ruler"
        case "documents": "doc.text"
        case "finance": "creditcard"
        case "infrastructure": "server.rack"
        case "lifestyle": "house"
        case "media": "play.rectangle"
        case "meetings": "person.2"
        case "observability": "waveform.path.ecg"
        case "sales_and_marketing": "megaphone"
        case "search": "text.magnifyingglass"
        case "tasks": "checklist"
        default: "puzzlepiece.extension"
        }
    }
}

extension CatalogRules.Filter {
    static let shown: [Self] = [.all, .plugins, .skills, .flows, .personas, .memoryPacks, .abilities]

    var title: String {
        switch self {
        case .all: String(localized: .Catalog.catFilterAll)
        case .plugins: String(localized: .Catalog.catFilterPlugins)
        case .skills: String(localized: .Catalog.catFilterSkills)
        case .flows: String(localized: .Catalog.catFilterFlows)
        case .personas: String(localized: .Catalog.catFilterPersonas)
        case .memoryPacks: String(localized: .Catalog.catFilterMemoryPacks)
        case .abilities: String(localized: .Catalog.catFilterAbilities)
        }
    }
}
