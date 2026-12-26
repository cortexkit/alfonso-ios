import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// The settings-change card hosted on its approval page and drawn to PNG in
/// light and dark, into `/private/tmp/config-plan-renders`, for review: a typed
/// plan, a plan that can only be declined, a card reopened after the computer
/// couldn't verify an approval, and a computer without this phone's key.
@MainActor
@Suite(.serialized)
struct ConfigPlanCardRenderTests {
    private static let folder = URL(fileURLWithPath: "/private/tmp/config-plan-renders", isDirectory: true)
    private static let expiry = Int64(Date().timeIntervalSince1970 * 1_000) + 240_000

    private static func open(_ card: [String: Any]) -> [String: Any] {
        var card = card
        card["expiresAtMs"] = expiry
        var plan = card["configPlan"] as! [String: Any]
        var changes = plan["changes"] as! [[String: Any]]
        var second = changes[0]
        second["path"] = "limits.max_parallel_runs"
        second["old"] = 2
        second["new"] = 4
        second["old_source"] = "user"
        second["new_source"] = "project"
        second["apply"] = "daemon_restart"
        changes.append(second)
        plan["changes"] = changes
        card["configPlan"] = plan
        return card
    }

    @Test func aTypedPlan() async throws {
        try await render("typed", card: Self.open(ConfigConsentSamples.typedCard()))
    }

    @Test func productionFilings() async throws {
        for name in ["plain-change", "unknown-transition"] {
            var card = try ConfigConsentSamples.filingCard(name)
            card["expiresAtMs"] = Self.expiry
            try await render("production-\(name)", card: card)
        }
    }

    @Test func jsonValuePlans() async throws {
        for name in ["json-object", "number-layout"] {
            var card = try ConfigConsentSamples.filingCard(name, in: ConfigConsentSamples.displayConsent)
            card["expiresAtMs"] = Self.expiry
            try await render(name, card: card, height: name == "number-layout" ? 1_700 : 1_300, width: 402)
        }
    }

    @Test func hardenedValuePlans() async throws {
        func card(_ values: [(String, Any)], declarations: [[String: Any]] = []) throws -> [String: Any] {
            try ConfigConsentSamples.typedCard { card in
                card["expiresAtMs"] = Self.expiry
                var plan = card["configPlan"] as! [String: Any]
                let sample = (plan["changes"] as! [[String: Any]])[0]
                plan["changes"] = values.map { path, value in
                    var change = sample
                    change["path"] = path
                    change["new"] = value
                    return change
                }
                if !declarations.isEmpty { plan["policy_changes"] = declarations }
                card["configPlan"] = plan
            }
        }
        try await render("literal-settings", card: card([
            ("settings.a_b_c", "[x](https://a) a_b_c"),
            ("settings.label", "a” → “b"),
        ]), width: 402)
        let explicitNull: [String: Any] = ["kind": "declaration", "module_id": "example-module",
                                          "old": NSNull(), "new": ["scope": NSNull()]]
        try await render("declaration-null", card: card([], declarations: [explicitNull]), width: 402)
        let empty: [String: Any] = ["kind": "declaration", "module_id": "example-module",
                                    "old": NSNull(), "new": [String: Any]()]
        try await render("hidden-values", card: card([
            ("settings.invisible", ["allow": false, "allow\u{FE00}": true]),
            ("settings.not_nfc", ["e\u{301}": 1]),
            ("settings.integer", 9_007_199_254_740_992),
        ], declarations: [empty]), width: 402)
    }

    @Test func programChangePlans() async throws {
        for name in ["rollback", "flag-only", "route-rebind"] {
            var card = try ConfigPlanV4Samples.card(name)
            card["expiresAtMs"] = Self.expiry
            try await render("v4-\(name)", card: card, height: name == "rollback" ? 2_200 : 1_300)
        }
    }

    /// Every typed section: how it applies, projects, permissions and
    /// programs, and how modules start. Without the hidden Subconscious
    /// settings file it can be approved; with it, only declined.
    @Test func aPlanWithEverySection() async throws {
        let card = try ConfigConsentSamples.phoneCard("change-all-sections")
        try await render("sections", card: Self.open(Self.withoutHiddenFile(card)))
        try await render("sections-decline-only", card: Self.open(card))
    }

    private static func withoutHiddenFile(_ card: [String: Any]) -> [String: Any] {
        var card = card
        var plan = card["configPlan"] as! [String: Any]
        plan["policy_changes"] = (plan["policy_changes"] as! [[String: Any]]).filter { $0["kind"] as? String != "subc_jsonc" }
        card["configPlan"] = plan
        return card
    }

    /// A recorded plan that writes files, changes the safety level and replaces settings that can't be read.
    @Test func aPlanWithFilesAndASafetyLevel() async throws {
        let sample = try ConfigConsentSamples.json(ConfigConsentSamples.fixtures.appendingPathComponent("config-plan-files-v1"), "phone-approve.json")
        let reads = try #require(sample["operator_reads"] as? [[String: Any]])
        let read = try #require(reads.first { $0["method"] as? String == "consent.get" })
        var card = try #require((read["reply"] as? [String: Any])?["result"] as? [String: Any])
        card["expiresAtMs"] = Self.expiry
        try await render("files", card: card, width: 402)
    }

    /// The same nineteen changes in words, those that loosen a protection first.
    @Test func aPlanInWords() async throws {
        try await render("words", card: ConfigPlanTextsTests.card { $0["expiresAtMs"] = Self.expiry }, height: 1_900, width: 402)
    }

    @Test func aPlanThatCanOnlyBeDeclined() async throws {
        try await render("decline-only", card: Self.open(ConfigConsentSamples.card("phone-get")))
    }

    @Test func aCardReopenedAfterAFailedVerification() async throws {
        try await render("reopened", card: Self.open(ConfigConsentSamples.typedCard { card in
            card["round"] = 1
            card["answerSeq"] = 1
            card["unverified"] = ["code": "signature", "reported_at_ms": 10_000]
        }))
    }

    @Test func aComputerWithoutThisPhonesKey() async throws {
        try await render("no-key", card: Self.open(ConfigConsentSamples.typedCard()), registered: false)
    }

    /// It shows no end, and both answers.
    @Test func aCardWithoutAnEndIsOpen() async throws {
        let (registry, _) = try ConfigConsentKeyTests.registry()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
        await registry.sessionReady(computerID: ConfigConsentKeyTests.computer, client: client)
        let store = ElicitationStore(clients: [client], configConsent: registry)
        let record = try ElicitationRecord(wire: ConfigConsentSamples.typedCard { $0["expiresAtMs"] = nil })
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"],
                                                      sleep: { _ in try? await Task.sleep(for: .seconds(60)) })
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let labels = SecretUseSamples.accessibilityLabels(in: window)
        #expect(labels.contains { $0.contains("approve") || $0.contains("Approve") }, "\(labels)")
        #expect(labels.contains("Decline"))
        #expect(!labels.contains { $0.contains("xpire") })
    }

    private func render(_ name: String, card: [String: Any], registered: Bool = true,
                        height: CGFloat = 1_300, width: CGFloat? = nil) async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let (registry, _) = try ConfigConsentKeyTests.registry()
            let client = ConfigConsentClient()
            if registered {
                await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
                await registry.sessionReady(computerID: ConfigConsentKeyTests.computer, client: client)
            }
            let store = ElicitationStore(clients: [client], configConsent: registry)
            let record = try ElicitationRecord(wire: card)
            store.apply(page: ElicitationListPage(records: [record], unreadable: []))
            // `consent.get` stays unscripted: the page's own read fails and it
            // keeps the copy the store holds.
            let screen = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"],
                                           sleep: { _ in try? await Task.sleep(for: .seconds(60)) })
            try await draw(screen, name: "\(name)-\(style == .dark ? "dark" : "light")", style: style, height: height, width: width)
        }
    }

    private func draw(_ view: UIViewController, name: String, style: UIUserInterfaceStyle, height: CGFloat, width: CGFloat?) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        var frame = scene.screen.bounds
        if let width { frame.size.width = width }
        frame.size.height = height
        window.frame = frame
        window.overrideUserInterfaceStyle = style
        window.rootViewController = view
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1.2))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(data.count > 10_000, "\(name) drew almost nothing")
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let url = Self.folder.appendingPathComponent("config-plan-\(name).png")
        try data.write(to: url, options: .atomic)
        print("config plan render: \(url.path)")
    }
}
