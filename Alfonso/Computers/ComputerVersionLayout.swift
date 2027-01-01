import SignedKit
import UIKit

/// Keeps version reads running while a page showing them is on screen, including while pushing another version page.
@MainActor
class ComputerVersionPage: MenuScrollPage {
    let versions: ComputerVersions?
    private let visit = UUID()
    private let showsUpdates: Bool

    init(versions: ComputerVersions?, showsUpdates: Bool = false, clock: MenuPageClock = MenuPageClock()) {
        self.versions = versions
        self.showsUpdates = showsUpdates
        super.init(clock: clock, cadence: .periodic(60))
    }

    required init?(coder: NSCoder) { nil }
    isolated deinit { versions?.leave(visit) }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard versions != nil else { return }
        let pull = UIRefreshControl()
        pull.addAction(UIAction { [weak self, weak pull] _ in
            self?.versions?.refresh()
            pull?.endRefreshing()
        }, for: .valueChanged)
        scroll.refreshControl = pull
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        versions?.appear(visit, updates: showsUpdates)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        versions?.leave(visit)
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        // Home swaps its section controllers inside an already visible screen.
        guard parent != nil else { versions?.leave(visit); return }
        guard viewIfLoaded?.window != nil else { return }
        if let navigationController {
            var screen: UIViewController = self
            while let owner = screen.parent, owner !== navigationController { screen = owner }
            guard navigationController.topViewController === screen else { return }
        }
        versions?.appear(visit, updates: showsUpdates)
    }
}

@MainActor
struct ComputerVersionLayout {
    let width: CGFloat
    let category: UIContentSizeCategory
    let words: CauseText
    let style = PaperSurface.Style.warm(radius: 18)

    func title(_ text: String, width: CGFloat) -> MenuBox {
        .text(text, PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded), PaperPalette.ink, width: width)
    }

    func detail(_ text: String, width: CGFloat, color: UIColor = PaperPalette.inkSoft, weight: UIFont.Weight = .regular) -> MenuBox {
        .text(text, PaperText.font(.footnote, category: category, weight: weight), color, width: width, bodyLeading: true)
    }

    func detail(_ text: SharedSentence, width: CGFloat, color: UIColor = PaperPalette.inkSoft, weight: UIFont.Weight = .regular) -> MenuBox {
        detail(words.string(text), width: width, color: color, weight: weight).speaking(text.language)
    }

    func quote(_ text: String, width: CGFloat) -> MenuBox {
        detail("“\(text)”", width: width).speaking("en")
    }

    func disclosure(_ title: String, below: SharedSentence? = nil, tone: AllComputers.Tone? = nil,
                    version versionText: String? = nil, language: String? = nil, open: (() -> Void)? = nil) -> MenuBox {
        let arrow = open.map { _ in MenuBox.icon("chevron.forward", size: 12, weight: .semibold) }
        let version = versionText.map { detail($0, width: width - 32) }
        let inside = max(1, width - 32 - (arrow.map { $0.size.width + 8 } ?? 0))
        let heading = self.title(title, width: inside)
        var lines = below.map { [detail($0, width: inside, color: tone == .attention ? PaperPalette.amber : PaperPalette.inkSoft)] } ?? []
        var first = heading
        if let version {
            if heading.size.width + version.size.width + 10 <= inside {
                let height = max(heading.size.height, version.size.height)
                first = .positioned([(heading, .zero), (version, CGPoint(x: inside - version.size.width, y: (height - version.size.height) / 2))],
                                    width: inside, height: height)
            } else {
                lines.insert(version, at: 0)
            }
        }
        let copy = MenuBox.column([first] + lines, gap: 3, width: inside)
        var pieces = [(copy, CGPoint(x: 16, y: 12))]
        if let arrow { pieces.append((arrow, CGPoint(x: width - 16 - arrow.size.width, y: 12 + (first.size.height - arrow.size.height) / 2))) }
        let box = MenuBox.positioned(pieces, width: width, height: copy.size.height + 24).card(style)
        guard let open else { return box }
        let label = [title, versionText, below.map(words.string)].compactMap { $0 }.joined(separator: ", ")
        return box.action(label, perform: open).speaking(language ?? below?.language)
    }

    func computerCard(_ status: ComputerStatus, detail: String, brief: AllComputers.Line?,
                      reserveBrief: Bool, open: @escaping () -> Void) -> MenuBox {
        let dot: MenuBox = switch status.state {
        case .checking: .dot(9, color: PaperPalette.inkFaint, ring: 1.5)
        case .answering, .comingBack: .dot(9, color: PaperPalette.moss)
        case .notAnswering: .dot(9, color: PaperPalette.inkFaint)
        case .unconfirmed, .unpaired: .dot(9, color: PaperPalette.amber)
        }
        let arrow = MenuBox.icon("chevron.right", size: 13, weight: .semibold)
        let left: CGFloat = 37
        let right = width - 16 - arrow.size.width - 8
        let textWidth = max(1, right - left - 16)
        let headline = category.isAccessibilityCategory
            ? PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded)
            : PaperText.font(16, weight: .semibold, design: .rounded)
        let small = category.isAccessibilityCategory
            ? PaperText.font(.caption1, category: category, weight: .medium, design: .rounded)
            : PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true)
        let name = MenuBox.text(status.title, headline, PaperPalette.ink, width: textWidth)
        let sub = MenuBox.text(detail, small, PaperPalette.inkSoft, width: textWidth)
        let copy = MenuBox.column([name, sub], gap: 4)
        let bottom = 16 + copy.size.height
        // The lower line is reserved even before a reading arrives; measuring the brief never changes the card's height.
        let lowerLines: CGFloat = category.isAccessibilityCategory ? 3 : textWidth < 220 ? 2 : 1
        let reserve = reserveBrief ? max(16, 2 + ceil(small.lineHeight) * lowerLines) : 16
        var pieces = [(dot, CGPoint(x: 16, y: 22)), (copy, CGPoint(x: left, y: 16)),
                      (arrow, CGPoint(x: width - 16 - arrow.size.width, y: 20))]
        let briefText = brief.map { words.string($0.says) }
        if let brief, let briefText {
            let color = brief.tone == .attention ? PaperPalette.amber : PaperPalette.inkSoft
            let mark = MenuBox.text(briefText, small, color, width: textWidth).speaking(brief.says.language)
            let fits = copy.size.width + mark.size.width + 8 <= right - left && mark.size.height <= ceil(small.lineHeight)
            let y = fits ? 16 + (copy.size.height - mark.size.height) / 2 : bottom + 2
            pieces.append((mark, CGPoint(x: fits ? right - mark.size.width : left, y: y)))
        }
        let label = [status.title, detail, briefText].compactMap { $0 }.joined(separator: ", ")
        return MenuBox.positioned(pieces, width: width, height: bottom + reserve).card(style).action(label, perform: open)
    }

}
