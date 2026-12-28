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
                try await Task.sleep(for: .milliseconds(state == "failed-menu" ? 350 : 90))
                let capture = try UIKitComparison.capture(host.window)
                let name = "\(state)-\(label)"
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: name)
                try capture.writeAccessibility(to: folder, named: name)
                #expect(!capture.accessibility.isEmpty, "\(name) didn't expose accessibility")
                if state == "failed-menu" { return }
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
            try await host.wait { host.top is FlowGroupPage }
            try await capture("group-persona")
            try host.reveal("Tidy ACE's board,", prefix: true, topAligned: large)
            if large { try await capture("group-persona-turned-off") }
            if large { try host.reveal("Tidy ACE's board,", prefix: true) }
            try host.tap("Tidy ACE's board,", prefix: true)
            try await host.wait { host.sheet != nil && host.labels.contains("Manifest") }
            try await capture("sheet-persona")
            try host.tap("Close")
            try await host.wait { host.sheet == nil }
            try host.tap("Back")
            try await host.wait { host.top === host.page }

            try host.reveal("Reminders,", prefix: true)
            try host.tap("Reminders,", prefix: true)
            try await host.wait { host.top is FlowGroupPage }
            try await capture("group-reminders")
            try host.reveal(TestPage.firstReminder + ",", prefix: true)
            try host.tap(TestPage.firstReminder + ",", prefix: true)
            try await host.wait { host.sheet != nil && host.labels.contains { $0.hasPrefix("Came from, Made from Reminders") } }
            try await capture("sheet-copy")
            try host.tap("Close")
            try await host.wait { host.sheet == nil }
            try host.tap("Back")
            try await host.wait { host.top === host.page }

            host.page.scroll.setContentOffset(.zero, animated: false)
            try host.tap("Templates")
            try await capture("templates")
            try host.reveal("Reminders,", prefix: true)
            try host.tap("Reminders,", prefix: true)
            try await host.wait { host.top is FlowTemplatePage }
            try await capture("template-page")
            try host.tap("Back")
            try await host.wait { host.top === host.page }
            try host.tap("Automations")

            let field = try #require(host.visibleViews.compactMap { $0 as? UITextField }.first { !$0.isHidden })
            field.text = "gate"
            field.sendActions(for: .editingChanged)
            try await capture("search")
            try host.tap("Clear search")
            host.page.selectState(.failed)
            try await capture("failed")
            if size.width == 402 && index == 0 {
                let button = try host.button("Filter: Failed")
                button.performPrimaryAction()
                try await capture("failed-menu")
                button.contextMenuInteraction?.dismissMenu()
                try await Task.sleep(for: .milliseconds(350))
            }
            host.page.selectState(.all)
            host.scrollToEnd()
            try host.tap("Removed · 369")
            try await host.wait { host.top is RemovedFlowsPage && host.labels.contains { $0.hasPrefix("Remind") } }
            try await capture("removed")
            host.scrollToEnd()
            try await capture("removed-bottom")
            try host.tap("Back")
            try await host.wait { host.top === host.page }
        }
    }

    private static func creatures() async -> [String: UIImage] {
        let renderer = AvatarRenderer(resources: AvatarRenderResources(notificationCenter: NotificationCenter()))
        let patterns = ["9874ac90a64ce488cbf0ac1a21a3ce95", "3c26bc4c33162fd980c1529a746c8fa1",
                        "2cd4c74755348b2d3604a81104afde91", "9c1e39a2efd5402031aad9fbd74b82cc"]
        var result: [String: UIImage] = [:]
        for (index, id) in FlowBrowserFixture.agentIDs.enumerated() {
            let avatar = ResolvedAgentAvatar(agentId: id, fingerprint: id,
                genome: String(repeating: patterns[index % patterns.count], count: 64), type: classicAvatarType, version: 2)
            result[id] = await renderer.render(.init(avatar: avatar, size: CGSize(width: 30, height: 30), scale: 3, mood: .neutral))
        }
        return result
    }
}
