import MermaidKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Code and tables in a reply: their colors, and the beginning of a very long one.
@MainActor @Suite(.serialized) struct LongReplyBlocksTests {
    private static func code(_ lines: Int) -> String { (1...lines).map { "let a\($0) = \($0)" }.joined(separator: "\n") }

    private static func rows(_ count: Int) -> [[String]] { (1...count).map { ["Path \($0)", "\($0) km"] } }

    private static func host<T>(_ view: UIView, height: CGFloat, _ body: (UIViewController) async throws -> T) async throws -> T {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        view.frame = CGRect(x: 16, y: 60, width: 340, height: height)
        controller.view.addSubview(view)
        window.layoutIfNeeded()
        return try await body(controller)
    }

    private static func descendants<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { ([$0 as? T].compactMap { $0 }) + descendants(type, in: $0) }
    }

    @Test func aLongBlockIsCutAtAWholeLine() throws {
        #expect(LongReplyBlock.cut(Self.code(200)) == nil && LongReplyBlock.cut("") == nil)
        let cut = try #require(LongReplyBlock.cut(Self.code(1_240)))
        #expect(cut.lines == 1_240 && cut.shown == Self.code(200))
    }

    /// The transcript gives a row its height before its views exist.
    @Test func theHeightIsKnownBeforeTheViewExists() {
        for text in [Self.code(3), Self.code(200), Self.code(201), Self.code(5_000)] {
            let view = AgentCodeBlockScrollView(code: text, language: "swift", pointSize: 16, lineSpacing: 3)
            #expect(view.intrinsicContentSize.height == AgentCodeBlockScrollView.height(for: text, pointSize: 16, lineSpacing: 3))
        }
        #expect(AgentCodeBlockScrollView.height(for: Self.code(201), pointSize: 16, lineSpacing: 3)
                == AgentCodeBlockScrollView.height(for: Self.code(5_000), pointSize: 16, lineSpacing: 3))
        for count in [3, 100, 101, 900] {
            let rows = Self.rows(count)
            let view = AgentTableBlockScrollView(header: ["Path", "Length"], rows: rows, alignments: [.unspecified, .trailing],
                                                 pointSize: 16, lineSpacing: 3)
            #expect(view.height(at: 340) == AgentTableBlockScrollView.height(
                header: ["Path", "Length"], rows: rows, width: 340, pointSize: 16, lineSpacing: 3))
        }
    }

    @Test func aLongCodeBlockOpensWholeAndCopiesWhole() async throws {
        let code = Self.code(1_240)
        let view = AgentCodeBlockScrollView(code: code, language: "swift", pointSize: 16, lineSpacing: 3)
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        view.copyDestination = TextCopyDestination(pasteboard: board)
        try await Self.host(view, height: view.intrinsicContentSize.height) { controller in
            let labels = Self.descendants(UILabel.self, in: view).compactMap(\.text)
            #expect(labels.contains("swift") && labels.contains(Self.code(200)))
            let button = try #require(Self.descendants(ShowAllButton.self, in: view).first)
            #expect(button.title == "Show all 1,240 lines" || button.title.contains("1240") || button.title.contains("1.240"))
            #expect(button.frame.maxY == view.bounds.maxY && button.bounds.height >= 44)
            let copy = try #require(Self.descendants(UIButton.self, in: view).first { $0.accessibilityLabel == "Copy code" })
            copy.sendActions(for: .touchUpInside)
            #expect(board.string == code)
            button.sendActions(for: .touchUpInside)
            let page = try #require(controller.presentedViewController as? LongCodePage)
            page.view.layoutIfNeeded()
            #expect(Self.descendants(UITextView.self, in: page.view).contains { $0.text == code })
            controller.dismiss(animated: false)
        }
    }

    @Test func aLongTableOpensWhole() async throws {
        let rows = Self.rows(900)
        let view = AgentTableBlockScrollView(header: ["Path", "Length"], rows: rows, alignments: [.unspecified, .trailing],
                                             pointSize: 16, lineSpacing: 3)
        try await Self.host(view, height: view.height(at: 340)) { controller in
            let texts = Self.descendants(UILabel.self, in: view).compactMap(\.attributedText?.string)
            #expect(texts.contains("Path 100") && !texts.contains("Path 101"))
            // VoiceOver reads the table as one element, so the button is an action of it.
            let action = try #require(view.accessibilityCustomActions?.last)
            #expect(action.name == "Show all 900 rows")
            #expect(action.actionHandler?(action) == true)
            let page = try #require(controller.presentedViewController as? LongTablePage)
            page.view.layoutIfNeeded()
            let list = try #require(Self.descendants(UITableView.self, in: page.view).first)
            #expect(list.numberOfRows(inSection: 0) == 900 && list.visibleCells.count < 60)
            #expect(list.visibleCells.first?.contentView.subviews.first?.accessibilityLabel == "Path: Path 1, Length: 1 km")
            controller.dismiss(animated: false)
        }
    }

    @Test func codeHasColorsAndTheSameSize() throws {
        let code = "// A note\nfunc walk() -> Int { return 42 }"
        let text = NSMutableAttributedString(string: code, attributes: [
            .font: UIFont.monospacedSystemFont(ofSize: 14, weight: .regular), .foregroundColor: UIColor.label])
        let plain = text.size()
        CodeInk.color(text, language: "swift")
        func ink(_ word: String) -> UIColor? {
            text.attribute(.foregroundColor, at: (code as NSString).range(of: word).location, effectiveRange: nil) as? UIColor
        }
        #expect(ink("// A") == CodeInk.color(of: .comment) && ink("func") == CodeInk.color(of: .keyword))
        #expect(ink("walk") == CodeInk.color(of: .name) && ink("42") == CodeInk.color(of: .number))
        #expect(ink("{") == .label && text.size() == plain)
        // No colors without a language, for one nobody knows, or for something endless.
        for (language, limit) in [(nil, 1_000), ("klingon", 1_000), ("swift", 10)] as [(String?, Int)] {
            let same = NSMutableAttributedString(string: code)
            CodeInk.color(same, language: language, limit: limit)
            #expect(same == NSAttributedString(string: code))
        }
    }

    /// On a code block's ground, on the page and in a bubble, light and dark.
    @Test func everyColorCanBeRead() {
        func parts(_ color: UIColor, _ traits: UITraitCollection) -> [CGFloat] {
            var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            color.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            return [red, green, blue, alpha]
        }
        func over(_ top: [CGFloat], _ ground: [CGFloat]) -> [CGFloat] { (0..<3).map { top[$0] * top[3] + ground[$0] * (1 - top[3]) } + [1] }
        func light(_ color: [CGFloat]) -> CGFloat {
            zip(color, [0.2126, 0.7152, 0.0722]).reduce(0) { $0 + ($1.0 <= 0.04045 ? $1.0 / 12.92 : pow(($1.0 + 0.055) / 1.055, 2.4)) * $1.1 }
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            for page in [PaperPalette.paper, PaperPalette.card] {
                let ground = light(over(parts(AgentCodeBlockScrollView.codeBackground, traits), parts(page, traits)))
                for kind in CodeColors.Kind.allCases {
                    let ink = light(parts(CodeInk.color(of: kind), traits))
                    let contrast = (max(ink, ground) + 0.05) / (min(ink, ground) + 0.05)
                    #expect(contrast >= 4.5, "\(kind) \(style.rawValue): \(contrast)")
                }
            }
        }
    }
}
