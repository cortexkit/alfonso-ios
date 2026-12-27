import Testing
import UIKit
@testable import Alfonso

struct ModuleNamesTests {
    @Test func moduleNamesMatchTheCatalog() {
        let expected = [
            "aft": "Agent Foundational Toolkit",
            "astrocyte": "Spending Tracker",
            "basal": "Automations",
            "broca": "Model Runner",
            "callosum": "Connected Devices",
            "cerebellum": "Browser and Computer Use",
            "cingulate": "Approvals",
            "ckbus": "Message Bus",
            "claustrum": "Credential Vault",
            "colliculus": "Voice and Media",
            "engram": "Backup and Restore",
            "entorhinal": "Fonsos and Projects",
            "fusiform": "Model Catalog",
            "inspect": "Process Inspector",
            "insula": "Usage Limits",
            "magic-context": "Context and Memory Manager",
            "motor": "Remote Builds",
            "nats-hub": "Message Bus Hub",
            "nats-server": "Message Bus Server",
            "occipital": "Chat Views",
            "plexus": "Service Connections",
            "prefrontal": "Agent Coordination",
            "prefrontal-core": "Agent Coordination",
            "reserved:prefrontal-core": "Agent Coordination",
            "striatum": "AI Model Routing",
            "subc-mcp": "MCP Gateway",
            "synapse": "Local AI Engine",
            "thalamus-harness": "Third-Party Harnesses",
            "thalamus": "Thalamus",
            "wernicke": "Chat Bots",
            "unknown-module_id": "Unknown module id",
        ]
        for (id, name) in expected {
            #expect(ModuleNames.name(for: id) == name, "Module ID: \(id)")
        }
    }
}

@MainActor
@Suite(.serialized)
struct ModuleNameRenderTests {
    @Test func commandHeaderFitsAtBothTextSizes() throws {
        let command = UserCommand(module: "magic-context", commandID: "flush", title: "Flush context",
                                  summary: "", subjectKind: "session", args: [], effects: [], declaresRun: true)
        #expect(CommandPalette.suggestions(for: "/memory", in: [command]) == [command])
        let content = CommandOverlayContent.preview(.init(command: command,
            body: .unavailable(CommandWording.unavailable("not_managed", module: command.module)),
            waitingForApproval: false, notice: nil, tableExpanded: false))
        try ModuleNameRender.check("01-command", label: { $0 == "Flush context  Context and Memory Manager" }) {
            let overlay = CommandOverlayView()
            overlay.show(content, width: $0)
            return (overlay, CommandOverlayLayout.height(of: content, width: $0))
        }
    }

    @Test func markAndFoldedNoticeFitAtBothTextSizes() throws {
        let body: [String: Any] = ["ordinal": 1, "role": "user", "text": "The history has been refreshed."]
        for (key, mark, name, label) in [
            ("origin", ["module": "magic-context"], "02-relay", "Relayed by Context and Memory Manager"),
            ("notice", ["sender": "magic-context"], "03-notice", "Notice from Context and Memory Manager"),
        ] {
            var raw = body
            raw[key] = mark
            let message = try #require(AgentTranscriptDecoder.decode(["messages": [raw]]).messages.first)
            let entry = AlfonChatEntry.turn(message)
            try ModuleNameRender.check(name, label: { $0 == label }) { width in
                let row = TranscriptRowView()
                row.render(entry: entry) { _ in }
                return (row, TranscriptRowView.height(entry: entry, width: width))
            }
        }
    }

    @Test func settingsCardHeadingFitsAtBothTextSizes() async throws {
        let now = Date()
        let wire = try ConfigConsentSamples.typedCard { card in
            card["expiresAtMs"] = Int64(now.timeIntervalSince1970 * 1_000) + 600_000
            var plan = card["configPlan"] as! [String: Any]
            var changes = plan["changes"] as! [[String: Any]]
            changes[0]["module_id"] = "magic-context"
            plan["changes"] = changes
            card["configPlan"] = plan
        }
        let store = ElicitationStore(clients: [ConfigConsentClient()])
        let record = try ElicitationRecord(wire: wire)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        // It's the heading over the changes, which is drawn in capitals.
        try await ModuleNameRender.checkScreen("04-settings", label: { $0.caseInsensitiveCompare("Context and Memory Manager") == .orderedSame }) {
            ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], clock: { now })
        }
    }
}

@MainActor
enum ModuleNameRender {
    private static let sizes: [(String, UIContentSizeCategory)] = [
        ("default", .large), ("largest", .accessibilityExtraExtraExtraLarge),
    ]

    static func check(_ name: String, label matches: (String) -> Bool,
                      make: (CGFloat) -> (UIView, CGFloat)) throws {
        for (size, category) in sizes {
            let window = try window(category: category)
            let controller = UIViewController()
            controller.view.backgroundColor = AgentPagePalette.UIColors.paper
            window.rootViewController = controller
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            let width = controller.view.bounds.width
            let (view, height) = make(width)
            view.frame = CGRect(x: 0, y: controller.view.safeAreaInsets.top + 16, width: width, height: height)
            controller.view.addSubview(view)
            try check(window, named: "\(name)-\(size)", category: category, label: matches)
        }
    }

    static func checkScreen<Screen: UIViewController>(_ name: String, label matches: (String) -> Bool,
                            also additionalLabels: Set<String> = [], afterLayout: (Screen) -> Void = { _ in },
                            make: () -> Screen) async throws {
        for (size, category) in sizes {
            let window = try window(category: category)
            let screen = make()
            window.rootViewController = screen
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            try await Task.sleep(for: .milliseconds(300))
            // A slow machine needs longer for a page at the largest text size.
            _ = await WatchTestSupport.eventually {
                window.layoutIfNeeded()
                afterLayout(screen)
                return Self.labels(in: window).contains { $0.text.map(matches) == true }
            }
            try check(window, named: "\(name)-\(size)", category: category, label: matches, also: additionalLabels)
        }
    }

    private static func window(category: UIContentSizeCategory) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = category
        return window
    }

    private static func labels(in view: UIView) -> [UILabel] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        return (view as? UILabel).map { [$0] } ?? view.subviews.flatMap(labels)
    }

    private static func check(_ window: UIWindow, named name: String, category: UIContentSizeCategory,
                              label matches: (String) -> Bool, also additionalLabels: Set<String> = []) throws {
        window.layoutIfNeeded()
        let visibleLabels = labels(in: window)
        if !visibleLabels.contains(where: { $0.text.map(matches) == true }), let folder = try TestRenders.folder("light") {
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(try UIKitComparison.capture(window).png, named: name + "-missing")
        }
        let primary = try #require(visibleLabels.first { $0.text.map(matches) == true }, "Missing label in \(name)")
        let required = try additionalLabels.map { text in
            try #require(visibleLabels.first { $0.text == text }, "Missing \(text) in \(name)")
        }
        for label in [primary] + required {
            let frame = label.convert(label.bounds, to: window)
            #expect(!frame.isEmpty && window.bounds.contains(frame), "Label is outside \(name): \(label.text ?? "")")
            #expect(label.traitCollection.preferredContentSizeCategory == category)
        }
        let cuts = UIKitComparison.truncations(in: window).filter { matches($0.text) || additionalLabels.contains($0.text) }
        #expect(cuts.isEmpty, "\(name): \(cuts.map(\.description))")
        if let folder = try TestRenders.folder("light") {
            let capture = try UIKitComparison.capture(window)
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: name)
        }
    }
}
