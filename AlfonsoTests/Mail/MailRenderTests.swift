import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct MailRenderTests {
    /// New boxes can come above what is in sight, while the person types further down. They don't count as read then, and the button leads there.
    @Test func boxesThatComeAboveWhatIsInSightAreReadFirst() async throws {
        let rig = try MailTestRig()
        defer { rig.mails.stop() }
        let list = try await rig.open()
        rig.driver.send(.pressed(button: list.assign.number))
        try #require(await WatchTestSupport.eventually { rig.driver.pick?.rows.contains(where: \.canPick) == true })
        rig.driver.send(.picked(address: try #require(rig.driver.pick?.rows.first { $0.canPick && $0.source == .gmail }).number))
        try #require(await WatchTestSupport.eventually { rig.driver.rule?.boxes != nil })
        let unread = try #require(rig.driver.rule), number = try #require(unread.boxes)
        rig.driver.send(.sawEnd(boxes: number))
        try #require(await WatchTestSupport.eventually { rig.driver.rule.map { $0.boxes == nil } == true })

        var read: [UInt64] = []
        let page = MailPageController(.init(fonso: MailSamples.fonso.id, step: .rule), send: { if case .sawEnd(let boxes) = $0 { read.append(boxes) } }, back: {})
        page.show(.rule(try #require(rig.driver.rule)))
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 480)
        window.traitOverrides.preferredContentSizeCategory = .extraExtraExtraLarge
        window.rootViewController = UINavigationController(rootViewController: page)
        defer { window.isHidden = true; window.rootViewController = nil }
        window.makeKeyAndVisible()
        func all<View: UIView>(_ type: View.Type, in view: UIView) -> [View] {
            ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
        }
        try #require(await WatchTestSupport.eventually { window.layoutIfNeeded(); return page.view.window != nil && page.transitionCoordinator == nil })
        let scroll = try #require(all(UIScrollView.self, in: page.view).max { $0.contentSize.height < $1.contentSize.height })
        let bottom = scroll.contentSize.height - scroll.bounds.height
        try #require(bottom > 200)
        scroll.contentOffset.y = bottom
        page.show(.rule(unread))
        window.layoutIfNeeded()
        #expect(read.isEmpty && scroll.contentOffset.y > 200)

        // Boxes that are taller than the window take a second press, which leads to their end.
        for _ in 0..<3 where read.isEmpty {
            let button = try #require(all(UIControl.self, in: page.view).filter { $0.bounds.width > 300 && !$0.isDescendant(of: scroll) }.last)
            try #require(button.isEnabled)
            button.sendActions(for: .touchUpInside)
            // The page scrolls there with an animation, which begins a moment later.
            var last = scroll.contentOffset.y, since = ContinuousClock.now
            try #require(await WatchTestSupport.eventually {
                window.layoutIfNeeded()
                if last != scroll.contentOffset.y { (last, since) = (scroll.contentOffset.y, .now) }
                return !read.isEmpty || ContinuousClock.now - since > .milliseconds(600)
            })
        }
        #expect(read == [number])
    }

    @Test func drawsTheSixMailScreens() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        let folder = try TestRenders.folder(tablet ? "mail-ipad" : "mail-iphone")
        let variants: [(String, [String], UIUserInterfaceStyle, UIContentSizeCategory)] = [
            ("light", ["en"], .light, .large), ("dark", ["en"], .dark, .large),
            ("large-text", ["en"], .light, .accessibilityExtraExtraExtraLarge), ("tr", ["tr"], .light, .large),
        ]
        for (name, languages, style, size) in variants {
            let window = UIWindow(windowScene: scene)
            window.frame = scene.screen.bounds
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = size
            defer { window.isHidden = true; window.rootViewController = nil }
            func host(_ controller: UIViewController) {
                window.rootViewController = controller
                window.makeKeyAndVisible()
                window.layoutIfNeeded()
            }
            func capture(_ label: String) throws {
                window.layoutIfNeeded()
                let picture = try UIKitComparison.capture(window)
                #expect(!picture.png.isEmpty)
                guard let folder else { return }
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(picture.png, named: "\(label)-\(name)")
                try picture.writeAccessibility(to: folder, named: "\(label)-\(name)")
            }
            func show(_ page: MailPage.Page, step: MailRoute.Step, sheet: Bool = false) -> MailPageController {
                let controller = MailPageController(.init(fonso: MailSamples.fonso.id, step: step), sheet: sheet, send: { _ in }, back: {})
                controller.show(page)
                return controller
            }

            let assigned = try MailTestRig(withAssignments: true, languages: languages, tablet: tablet)
            defer { assigned.mails.stop() }
            _ = try await assigned.open()
            try #require(await WatchTestSupport.eventually { assigned.driver.list?.rows.isEmpty == false })
            let list = try #require(assigned.driver.list)

            let setup = DetailsScreen(route: .init(computerKey: MailSamples.key, harness: "opencode", session: "example",
                                                   agentName: MailSamples.fonso.name, tint: .neutral, agentID: MailSamples.fonso.id),
                                      steps: nil, context: nil, tab: .setup)
            setup.visitMail = { MailSetupVisit(assigned.mails, fonso: $0, open: {}) }
            host(setup)
            try capture("1-setup")
            host(show(.list(list), step: .list))
            try capture("2-list")

            let empty = try MailTestRig(languages: languages, tablet: tablet)
            defer { empty.mails.stop() }
            let before = try await empty.open()
            empty.driver.send(.pressed(button: before.assign.number))
            try #require(await WatchTestSupport.eventually { empty.driver.pick?.rows.isEmpty == false })
            host(show(.pick(try #require(empty.driver.pick)), step: .pick))
            try capture("3-pick")
            let address = try #require(empty.driver.pick?.rows.first { $0.canPick && $0.source == .gmail })
            empty.driver.send(.picked(address: address.number))
            try #require(await WatchTestSupport.eventually { empty.driver.rule?.boxes != nil })
            let assignment = try #require(empty.driver.rule)
            empty.driver.send(.sawEnd(boxes: try #require(assignment.boxes)))
            host(show(.rule(try #require(empty.driver.rule)), step: .rule))
            try capture("4-new-rule")

            assigned.driver.send(.pressed(button: try #require(list.rows.first).open.number))
            let rule = try #require(assigned.driver.rule)
            let controller = show(.rule(rule), step: .rule)
            host(controller)
            try capture("5-assigned-rule")
            assigned.driver.send(.pressed(button: try #require(rule.unassign).number))
            let presented = try #require(assigned.driver.turn.page)
            guard case .unassign = presented else { Issue.record("Expected the Unassign sheet"); return }
            controller.present(show(presented, step: .rule, sheet: true), animated: false)
            try #require(await WatchTestSupport.stands(window))
            #expect(controller.presentedViewController?.viewIfLoaded?.window != nil)
            try capture("6-unassign")
            controller.dismiss(animated: false)
        }
    }
}
