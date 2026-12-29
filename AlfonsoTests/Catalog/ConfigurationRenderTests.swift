import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct ConfigurationRenderTests {
    typealias S = ConfigurationSamples
    typealias Wire = ConfigurationWire

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MOCK_RENDER_DIR"] != nil))
    func drawTheUIKitPages() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .large
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        window.rootViewController = try setup(width: max(scene.screen.bounds.width - 32, 320))
        window.makeKeyAndVisible()
        try await draw("01-setup-tab", window: window, check: "Made of")

        let host = ConfigurationTestHost()
        let model = ConfigurationModelTestsHelpers.makeModel(host)
        await model.refresh()
        let tint = CreatureTint(hue: 0.785, accentSaturation: 0.50)
        let root = ConfigurationPage(model: model, startRead: false, tint: tint)
        let nav = UINavigationController(rootViewController: root)
        nav.setNavigationBarHidden(true, animated: false)
        window.rootViewController = nav
        window.makeKeyAndVisible()
        try await draw("02-page-tools", window: window, check: "SWE head persona")
        try #require(firstScroll(in: root).bounds.height > 100)
        let help = try #require(all(root.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "How tools work" })
        help.sendActions(for: .primaryActionTriggered)
        try await draw("02b-how-tools-work", window: window, check: ConfigurationWords.notAPermission)
        try #require(all(root.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "How tools work" })
            .sendActions(for: .primaryActionTriggered)
        try move(root, to: "OTHER TOOLS  1")
        try await draw("03-tools-scrolled", window: window, check: "Code search")
        for (tab, name, check) in [("Automations", "04-page-flows", "Available to CORAL, 3"), ("Skills", "04a-skills", ConfigurationWords.skillsUnavailable),
                                   ("Workers", "04b-workers", "Masons"), ("Plugins", "04c-plugins", "Plugins, 1 of 2"),
                                   ("Abilities", "16-abilities-off", "Calendar"), ("Memory", "04e-memory", "Memory profile")] {
            try ConfigurationModelTestsHelpers.tapTab(tab, in: root)
            try await draw(name, window: window, check: check)
        }
        try ConfigurationModelTestsHelpers.tapTab("Tools", in: root)
        try await draw("03b-tools-kept-its-place", window: window, check: "Code search")

        let title = try #require(model.snapshot?.allCapabilities.first { $0.key.id == "code.read/v1" })
        root.showCapability(title.key)
        try await draw("05-capability-outline", window: window, check: title.title)
        model.change(title.key) { $0.untickedTools = ["outline"] }
        try await draw("05b-capability-unsaved", window: window, check: "1 change")
        model.discard()
        nav.popViewController(animated: false)

        let mandatory = try #require(model.snapshot?.capabilities.first { $0.locked })
        root.showCapability(mandatory.key)
        try await draw("09-capability-mandatory-unavailable", window: window, check: "Not available on home-mac.")
        nav.popViewController(animated: false)

        let served = ConfigurationPage(model: ConfigurationModelTestsHelpers.makeModel(host, snapshot: try ConfigurationTabsTests().availableMandatory()),
                                       startRead: false, tint: tint)
        // In a stack of its own: a page that is taken out of its stack counts as left, and its model stops.
        let servedNav = UINavigationController(rootViewController: served)
        servedNav.setNavigationBarHidden(true, animated: false)
        window.rootViewController = servedNav
        served.showCapability(.init(kind: .capability, id: "board/v1"))
        try await draw("09b-capability-mandatory", window: window, check: "Always in the tool list.")
        window.rootViewController = nav

        let shell = try #require(model.snapshot?.capabilities.first { $0.tag == "shell.exec/v1" })
        model.change(shell.key) { $0.checked = true }
        let ability = try #require(model.abilities?.first { $0.title == "Calendar" })
        model.switchAbility(ability)
        try await ConfigurationModelTests().waitForChoices(model, id: ability.ability)
        let section = try #require(model.abilityEdits[ability.ability]?.choices.sections.first)
        model.togglePick(try #require(section.options.first?.id), section: section, ability: ability.ability)
        try ConfigurationModelTestsHelpers.tapTab("Abilities", in: root)
        try await draw("17-abilities-editing", window: window, check: "Choose up to 2")
        try ConfigurationModelTestsHelpers.tapTab("Plugins", in: root)
        try await draw("17b-unsaved-on-another-tab", window: window, check: "2 changes")
        window.overrideUserInterfaceStyle = .dark
        try ConfigurationModelTestsHelpers.tapTab("Tools", in: root)
        try await draw("17c-unsaved-dark", window: window, check: "2 changes")
        window.overrideUserInterfaceStyle = .light
        root.back()
        try await draw("13-discard", window: window, check: "Keep editing")
        await withCheckedContinuation { continuation in
            root.dismiss(animated: false) { continuation.resume() }
        }

        await model.save()
        try await draw("12-after-save", window: window, check: "Saved")
        try ConfigurationModelTestsHelpers.tapTab("Abilities", in: root)
        try await draw("18-abilities-granted", window: window, check: "Calendar")

        let otherModel = ConfigurationModel(client: .init(management: host),
            agent: .init(id: "agent_00000002", name: "CORAL", persona: "SWE head", computer: "home-mac", elsewhere: true),
            snapshot: try S.snapshot())
        let other = ConfigurationPage(model: otherModel, startRead: false, tint: tint)
        nav.setViewControllers([other], animated: false)
        try ConfigurationModelTestsHelpers.tapTab("Workers", in: other)
        try await draw("04d-elsewhere", window: window, check: "Not read yet")

        let grouped = ConfigurationPage(model: ConfigurationModelTestsHelpers.makeModel(host, snapshot: try ConfigurationTabsTests().overlay { result in
            var flows = result["flows"] as? [[String: Any]] ?? []
            let runs = ["board-tidy": "automatic", "remind-at": "on_demand"]
            for index in flows.indices { flows[index]["runs"] = runs[flows[index]["package"] as? String ?? ""] }
            result["flows"] = flows
        }), startRead: false, tint: tint)
        nav.setViewControllers([grouped], animated: false)
        try ConfigurationModelTestsHelpers.tapTab("Automations", in: grouped)
        try await draw("04f-flows-grouped", window: window, check: "Other automations, 1")

        let preview = ConfigurationPage(model: .init(preview: try S.snapshot("persona_defaults"), personaTitle: "SWE head", name: "CORAL"), startRead: false)
        nav.setViewControllers([preview], animated: false)
        try await draw("15-hire-preview", window: window, check: "SWE head persona · nothing is made until you hire")
        try ConfigurationModelTestsHelpers.tapTab("Automations", in: preview)
        try await draw("15-hire-preview-flows", window: window, check: "Available to CORAL, 10")
        try ConfigurationModelTestsHelpers.tapTab("Tools", in: preview)
        preview.showCapability(.init(kind: .capability, id: "code.read/v1"))
        try await draw("15b-hire-preview-capability", window: window, check: "read")

        let large = ConfigurationPage(model: ConfigurationModelTestsHelpers.makeModel(host, snapshot: try S.snapshot()), startRead: false, tint: tint)
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        nav.setViewControllers([large], animated: false)
        try await draw("19-largest-text", window: window, check: "How tools work")
        let shellKey = Wire.ItemKey(kind: .capability, id: "shell.exec/v1")
        large.model.change(shellKey) { $0.checked = true }
        let full = window.frame
        window.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        try await draw("20-largest-text-short-phone-unsaved", window: window, check: "Save")
        window.frame = full
        window.traitOverrides.preferredContentSizeCategory = .large
    }

    private func setup(width: CGFloat) throws -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = PaperPalette.paper
        let rows = DetailsTabRows(width: width, category: .large, scale: 3)
        let runs = try #require(rows.setup(.init(harness: "OpenCode", model: "Claude Opus 5.5", canStart: true), open: {}))
        let persona = ConfigurationPersona(title: "SWE head", source: .init(kind: "builtin", package: nil, version: nil))
        let summary = ConfigurationWords.counts(try S.snapshot()) + ", its memory profile"
        let madeOf = rows.configuration(persona, summary: summary, open: {})
        let tab = UISegmentedControl(items: ["Team", "Setup", "Context"])
        tab.selectedSegmentIndex = 1
        let heading = ConfigurationViews.stack([
            ConfigurationViews.label("CORAL", style: .title2, weight: .semibold),
            ConfigurationViews.label("Claude Opus 5.5 · Anthropic", style: .caption1, color: PaperPalette.inkSoft),
        ], gap: 4)
        let sections = [runs, madeOf].map { row in
            let view = row.make()
            view.heightAnchor.constraint(equalToConstant: row.size.height).isActive = true
            return view
        }
        let stack = ConfigurationViews.stack([ConfigurationPage.header("Details", back: {}), heading, tab] + sections, gap: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(stack)
        let safe = controller.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: safe.topAnchor, constant: 5),
            stack.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
        ])
        return controller
    }

    private func move(_ page: UIViewController, to text: String) throws {
        page.view.layoutIfNeeded()
        let scroll = try firstScroll(in: page)
        try #require(scroll.bounds.height > 100)
        let label = try #require(all(scroll).compactMap { $0 as? UILabel }.first { $0.text == text })
        let position = label.convert(label.bounds, to: scroll).minY
        let maxOffset = max(0, scroll.contentSize.height - scroll.bounds.height)
        scroll.setContentOffset(CGPoint(x: 0, y: max(0, min(position - 12, maxOffset))), animated: false)
    }

    /// The shown tab's scroll view, not the tab item's own.
    private func firstScroll(in page: UIViewController) throws -> UIScrollView {
        try #require(all(page.view).compactMap { $0 as? UIScrollView }.first {
            !$0.isHidden && $0.accessibilityIdentifier?.hasPrefix("configuration-") == true
        })
    }

    private func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }

    private func draw(_ name: String, window: UIWindow, check: String? = nil) async throws {
        try await Task.sleep(for: .milliseconds(600))
        window.layoutIfNeeded()
        let snapshot = try UIKitComparison.capture(window)
        if let check {
            #expect(snapshot.accessibility.compactMap(\.label).contains { $0.contains(check) }, "\(name) is missing \(check)")
        }
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MOCK_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try snapshot.png.write(to: output.appendingPathComponent("\(name).png"))
    }
}
