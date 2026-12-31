import AvatarKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct FlowBrowserReferenceTests {
    @Test func recordTheFlowPagesAtPhoneAndPadSizes() async throws {
        guard let folder = try TestRenders.folder("built") else { return }
        let avatars = await Self.creatures()
        for (index, style) in [UIUserInterfaceStyle.light, .dark, .light].enumerated() {
            let large = index == 2
            let category: UIContentSizeCategory = large ? .accessibilityExtraExtraExtraLarge : .large
            let host = try await TestPage(client: FlowBrowserFixture(holdNextRemoved: true), style: style, category: category,
                                          avatar: { $0.flatMap { avatars[$0] } })
            defer { host.close() }
            let size = host.window.bounds.size
            let label = "\(Int(size.width))x\(Int(size.height))-\(large ? "largest" : style == .dark ? "dark" : "light")"
            func capture(_ state: String) async throws {
                try await Task.sleep(for: .milliseconds(state == "filter-menu" ? 350 : 90))
                let capture = try UIKitComparison.capture(host.window)
                let name = "\(state)-\(label)"
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: name)
                try capture.writeAccessibility(to: folder, named: name)
                #expect(!capture.accessibility.isEmpty, "\(name) didn't expose accessibility")
                if state == "filter-menu" { return }
                for control in host.visibleViews.compactMap({ $0 as? UIButton }) where control.isEnabled {
                    let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: host.window)
                    if host.window.hitTest(center, with: nil)?.isDescendant(of: control) == true { continue }
                    // Navigation and sheet transitions can leave underlying views
                    // mounted, but those aren't controls on the visible page.
                    let current = host.sheet?.view ?? host.top?.view
                    if let current, control.isDescendant(of: current), control.frame.height >= 8,
                       center.y >= current.safeAreaInsets.top, center.y < host.window.bounds.maxY - 5 {
                        if let scroll = (host.sheet ?? host.top as? MenuScrollPage)?.scroll,
                           control.isDescendant(of: scroll), !scroll.convert(scroll.bounds, to: host.window).contains(center) { continue }
                        Issue.record("\(name) doesn't hit \(control.accessibilityLabel ?? control.currentTitle ?? "a control")")
                    }
                }
            }

            try await capture("flows-rest")
            try host.reveal("Tidy this Fonso's board,", prefix: true)
            try host.tap("Tidy this Fonso's board,", prefix: true)
            try await host.wait { host.top is AutomationKindPage }
            try await capture("kind-persona")
            try host.reveal("Tidy ACE's board", prefix: true, topAligned: large)
            if large { try await capture("kind-persona-turned-off") }
            if large { try host.reveal("Tidy ACE's board", prefix: true) }
            try host.tap("Tidy ACE's board", prefix: true)
            try await host.wait { host.sheet != nil && host.labels.contains { $0.hasPrefix("Turned off for ACE") } }
            try await capture("sheet-persona")
            try await host.closeSheet()
            try host.tap("Back")
            try await host.wait { host.top === host.page }

            host.page.scroll.setContentOffset(.zero, animated: false)
            try host.reveal("Reminders,", prefix: true)
            try host.tap("Reminders,", prefix: true)
            try await host.wait { host.top is AutomationKindPage }
            try await capture("kind-reminders")
            try host.reveal(TestPage.firstReminder + ",", prefix: true)
            try host.tap(TestPage.firstReminder + ",", prefix: true)
            try await host.wait { host.sheet != nil && host.labels.contains { $0.hasPrefix("Set up by, ") } }
            try await capture("sheet-copy")
            try await host.closeSheet()
            try host.tap("Back")
            try await host.wait { host.top === host.page }

            try await host.openTemplates()
            try await capture("templates")
            try host.tap("Reminders,", prefix: true)
            try await host.wait { host.top is FlowTemplatePage }
            try await capture("template-page")
            try host.tap("Back")
            try await host.wait { host.top is AutomationTemplatesPage }
            try host.tap("Back")
            try await host.wait { host.top === host.page }

            host.page.scroll.setContentOffset(.zero, animated: false)
            let field = try #require(host.visibleViews.compactMap { $0 as? UITextField }.first)
            field.text = "gate"
            field.sendActions(for: .editingChanged)
            try await capture("search")
            try host.tap("Clear search")
            if size.width == 402 && index == 0 {
                let button = try host.button("Filter: Every Fonso")
                button.performPrimaryAction()
                try await capture("filter-menu")
                button.contextMenuInteraction?.dismissMenu()
                try await Task.sleep(for: .milliseconds(350))
            }
            host.scrollToEnd()
            try host.tap("Paused, 3")
            try await host.wait { host.top is PausedAutomationsPage }
            try await capture("paused")
            try host.tap("Back")
            try await host.wait { host.top === host.page }
            host.scrollToEnd()
            try host.tap("Removed")
            try await host.wait { host.top is RemovedFlowsPage && host.labels.contains { $0.hasPrefix("Remind") } }
            try await capture("removed")
            host.scrollToEnd()
            try await capture("removed-bottom")
            try host.tap("Back")
            try await host.wait { host.top === host.page }
        }
    }

    /// The four pictures of the design and the moments around them. A run with `TEST_RUNNER_MOCK_RENDER_DIR` keeps them. The largest
    /// letters wrap everywhere, so there nothing may be cut.
    @Test(arguments: [("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large), ("dark", .dark, .large),
                      ("largest", .light, .accessibilityExtraExtraExtraLarge), ("largest-dark", .dark, .accessibilityExtraExtraExtraLarge)])
    func thePagesOfTheDesign(_ looks: String, _ style: UIUserInterfaceStyle, _ category: UIContentSizeCategory) async throws {
        let folder = try TestRenders.folder("automations-short"), isLarge = category.isAccessibilityCategory
        let avatars = await Self.creatures(AutomationPictures.fonsos)

        func open(_ state: AutomationPictures.State) async throws -> TestPage {
            try await TestPage(pictures: state, style: style, category: category) { $0.flatMap { avatars[$0] } }
        }
        /// Walks down the whole page: rows away from the screen aren't made, so they can't be looked at.
        func look(at name: String, _ host: TestPage) throws {
            let page = try #require(host.front?.scroll)
            page.setContentOffset(.zero, animated: false)
            host.window.layoutIfNeeded()
            if let folder {
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(host.window).png, named: "\(name)-\(looks)")
            }
            guard isLarge else { return }
            let end = max(0, page.contentSize.height - page.bounds.height + page.adjustedContentInset.bottom)
            for offset in stride(from: CGFloat(0), through: min(end, 6_000), by: page.bounds.height / 2) {
                page.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
                host.window.layoutIfNeeded()
                let cut = UIKitComparison.truncations(in: host.window)
                #expect(cut.isEmpty, "\(name) at \(offset): \(cut.map(\.text))")
            }
            page.setContentOffset(.zero, animated: false)
            host.window.layoutIfNeeded()
        }

        do {
            let host = try await open(.full)
            defer { host.close() }
            #expect(host.page.model.lists.first.map { $0.flows.count > 200 } == true)
            try look(at: "1-main", host)
            if !isLarge {
                #expect(host.labels.contains("Search") || host.visibleViews.contains { ($0 as? UITextField)?.placeholder == "Search" })
                #expect(host.labels.filter { ["NEEDS YOU", "RUNNING"].contains($0) } == ["NEEDS YOU", "RUNNING"])
            }
            try host.reveal("Processor watch, Wakes", prefix: true)
            try host.tap("Processor watch, Wakes", prefix: true)
            try await host.wait { host.top is AutomationKindPage && host.labels.contains { $0.hasPrefix("Web server, Failed ") } }
            try look(at: "2-kind", host)
            try host.reveal("Mail, ", prefix: true)
            try host.tap("Mail, ", prefix: true)
            try await host.wait { host.sheet != nil && host.labels.contains("Last 50 runs, 1 failed") }
            try look(at: "4-one", host)
            for (title, name) in [("All runs", "5-runs"), ("Details", "6-details")] {
                try host.reveal(title, prefix: false)
                try host.tap(title)
                try await host.wait { host.sheet?.presentedViewController is FlowSheetPart }
                try look(at: name, host)
                try host.tap("Back")
                try await host.wait { host.sheet != nil && host.sheet?.presentedViewController == nil }
            }
            host.sheet?.scroll.setContentOffset(.zero, animated: false)
            try await host.closeSheet()
            try host.tap("Back")
            try await host.wait { host.top === host.page }
            try host.reveal("Reminders, ", prefix: true)
            try host.tap("Reminders, ", prefix: true)
            try await host.wait { host.top is AutomationKindPage && host.labels.contains("TODAY") }
            try look(at: "3-reminders", host)
            try host.tap("Back")
            try await host.wait { host.top === host.page }
            for (title, name) in [("Paused, 9", "7-paused"), ("Removed", "8-removed"), ("What Fonsos can set up", "9-templates")] {
                host.scrollToEnd()
                try host.tap(title)
                try await host.wait { host.top !== host.page && host.visibleViews.contains { $0 is UIImageView } }
                if title == "Removed" { try await host.wait { host.labels.contains { $0.hasPrefix("Tickets for the harbour concert") } } }
                try look(at: name, host)
                try host.tap("Back")
                try await host.wait { host.top === host.page }
            }
        }
        for (state, name, words) in [(AutomationPictures.State.empty, "empty", "No automations yet."), (.unread, "unread", "Try again"),
                                     (.needing, "needs-you", "Letters from the landlord, Waiting for approval, Maple")] {
            let host = try await open(state)
            defer { host.close() }
            #expect(host.labels.contains(words), "\(host.labels)")
            try look(at: name, host)
        }
    }

    private static func creatures(_ ids: [String] = FlowBrowserFixture.agentIDs) async -> [String: UIImage] {
        let renderer = AvatarRenderer(resources: AvatarRenderResources(notificationCenter: NotificationCenter()))
        let patterns = ["9874ac90a64ce488cbf0ac1a21a3ce95", "3c26bc4c33162fd980c1529a746c8fa1",
                        "2cd4c74755348b2d3604a81104afde91", "9c1e39a2efd5402031aad9fbd74b82cc"]
        var result: [String: UIImage] = [:]
        for (index, id) in ids.enumerated() {
            let avatar = ResolvedAgentAvatar(agentId: id, fingerprint: id,
                genome: String(repeating: patterns[index % patterns.count], count: 64), type: classicAvatarType, version: 2)
            result[id] = await renderer.render(.init(avatar: avatar, size: CGSize(width: 30, height: 30), scale: 3, mood: .neutral))
        }
        return result
    }
}
