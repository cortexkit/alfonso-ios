import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized) struct FolderApprovalsPageTests {
    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge], [false, true])
    func thePageAndConfirmationDrawWholePathsAndDistinguishTheSpaceMark(_ category: UIContentSizeCategory, literalMark: Bool) async throws {
        let path = "/orchard/greenhouse/winter-seeds/smallbeds/old-shed/field-notes/seedlings/fern" + (literalMark ? "␠" : " ")
        let client = PretendFolders(try PretendFolders.list(workspaces: [PretendFolders.workspace(path)]))
        let driver = FolderDriver(languages: ["en"])
        driver.know([.init(key: PretendFolders.key, name: "Orchard", client: client)])
        let page = FolderApprovalsPage(driver: driver, computerKey: PretendFolders.key, computerLabel: { "Orchard" },
                                       sceneState: .foregroundActive, navigator: .init(open: { _ in }, close: {}))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, category: category, make: { page }) { window, _ in
            defer { page.closeVisit() }
            try await readTestProgress {
                window.layoutIfNeeded()
                let end = max(0, page.scroll.contentSize.height - page.scroll.bounds.height)
                page.scroll.setContentOffset(CGPoint(x: 0, y: end), animated: false)
                window.layoutIfNeeded()
                return self.control("Approve…", in: page.view) != nil
            }
            let shown = path.dropLast() + "␠"
            try checkPath(String(shown), literalMark: literalMark, in: page.view)
            #expect(UIKitComparison.truncations(in: window).isEmpty)
            let approve = try #require(control("Approve…", in: page.view))
            #expect(approve.accessibilityValue?.contains(literalMark ? "fern␠" : "fern space") == true)
            approve.sendActions(for: .touchUpInside)
            try await readTestProgress {
                window.layoutIfNeeded()
                return page.presentedViewController.map { self.control("Approve", in: $0.view) != nil } == true
            }
            let sheet = try #require(page.presentedViewController)
            try checkPath(String(shown), literalMark: literalMark, in: sheet.view)
            #expect(UIKitComparison.truncations(in: window).isEmpty)
            let yes = try #require(control("Approve", in: sheet.view))
            yes.sendActions(for: .touchUpInside)
            try await readTestProgress { await client.frames.count == 1 }
            #expect(await client.frames.first?.params["expected_root"] == Data(path.utf8))
        }
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func aLookalikePartInTheNameIsUnderlinedWithoutLosingCharacters(_ category: UIContentSizeCategory) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, category: category, make: { UIViewController() }) { window, host in
            let name = FolderMarkedText.name([.words(text: "Seed tray "), .lookalike(text: #"\u202e"#)],
                                             font: PaperText.font(.subheadline, category: category), color: .label, width: 250)
            let view = name.make()
            view.frame = CGRect(x: 12, y: 120, width: 250, height: name.size.height)
            host.view.addSubview(view)
            window.layoutIfNeeded()
            let lines = labels(in: view).compactMap(\.attributedText)
            #expect(lines.map(\.string).joined() == #"Seed tray \u202e"#)
            let mark = try #require(lines.first { $0.string.contains(#"\u202e"#) })
            let range = (mark.string as NSString).range(of: #"\u202e"#)
            #expect(mark.attribute(.underlineStyle, at: range.location, effectiveRange: nil) as? Int == NSUnderlineStyle.single.rawValue)
            #expect(UIKitComparison.truncations(in: window).isEmpty)
        }
    }

    /// Two folders can begin alike for longer than a line. All of a name stands in sight, and nothing has to be scrolled sideways.
    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func aFolderNameThatIsLongerThanTheLineGoesOnInTheNext(_ category: UIContentSizeCategory) async throws {
        let rules = try FolderRules(start: .init(languages: ["en"]))
        let folder = "/orchard/" + String(repeating: "greenhouse-notes-", count: 6) + "copy/seeds"
        let steps = try rules.path(folder)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, category: category, make: { UIViewController() }) { window, host in
            let path = FolderMarkedText.path(steps, font: PaperText.font(.subheadline, category: category), color: .label, width: 300)
            let view = path.make()
            view.frame = CGRect(x: 12, y: 120, width: 300, height: path.size.height)
            host.view.addSubview(view)
            window.layoutIfNeeded()
            let lines = labels(in: view)
            #expect(lines.compactMap(\.attributedText?.string).joined() == folder)
            #expect(lines.count > 3 && lines.allSatisfy { $0.frame.width <= 300 && !($0.superview is UIScrollView) })
            #expect(view.accessibilityLabel == nil || view.accessibilityLabel == folder)
        }
    }

    private func checkPath(_ shown: String, literalMark: Bool, in view: UIView) throws {
        let lines = labels(in: view).compactMap(\.attributedText)
        let first = try #require(lines.firstIndex { $0.string.hasPrefix("/orchard/") })
        let end = try #require(lines[first...].firstIndex { $0.string.hasSuffix("fern␠") })
        let path = lines[first...end]
        #expect(path.map(\.string).joined() == shown)
        #expect(path.dropLast().allSatisfy { $0.string.hasSuffix("/") })
        let last = try #require(path.last)
        let mark = last.attribute(.foregroundColor, at: last.length - 1, effectiveRange: nil) as? UIColor
        #expect((mark == AgentPagePalette.UIColors.brick) != literalMark)
    }

    private func labels(in view: UIView) -> [UILabel] {
        if let label = view as? UILabel { return [label] }
        return view.subviews.flatMap { labels(in: $0) }
    }

    private func control(_ title: String, in view: UIView) -> UIControl? {
        if let control = view as? UIControl, control.accessibilityLabel == title { return control }
        return view.subviews.lazy.compactMap { self.control(title, in: $0) }.first
    }
}
