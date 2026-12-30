import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Light and dark snapshots of settings cards with details included in only some recorded samples.
@MainActor
@Suite(.serialized)
struct ConfigPlanCardRenderTests {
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

    @Test func aCardWithoutAnEndIsOpen() async throws {
        let phone = try SignedApprovalTestPage.phone(ConfigConsentSamples.typedCard { $0["expiresAtMs"] = nil })
        phone.advance(1_000)
        try #require(phone.page?.signed?.yes != nil)
        let yes = ApprovalText(now: phone.now).plain(try #require(phone.words?.signed?.yes))
        try await SignedApprovalTestPage.host(phone) { _ in
            let texts = UIKitComparison.visibleTexts(in: phone.view)
            let buttons = SignedApprovalTestPage.buttons(in: phone.view).compactMap(\.accessibilityLabel)
            #expect(buttons.contains { $0.hasPrefix(yes) })
            #expect(buttons.contains("Don’t use the new settings"), "the card doesn't say what a no does to the file")
            #expect(!texts.contains { $0.localizedCaseInsensitiveContains("xpire") })
        }
    }

    private func render(_ name: String, card: [String: Any], registered: Bool = true,
                        height: CGFloat = 1_300, width: CGFloat? = nil) async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let phone = try SignedApprovalTestPage.phone(card, registered: registered)
            try await SignedApprovalTestPage.host(phone, style: style, size: .init(width: width ?? 402, height: height)) { window in
                #expect(!UIKitComparison.visibleTexts(in: phone.view).isEmpty, "\(name) drew no card text")
                let cut = UIKitComparison.truncations(in: window)
                #expect(cut.isEmpty, "\(name): \(cut.map(\.text))")
                if let folder = try TestRenders.folder("settings-approvals") {
                    let suffix = style == .dark ? "dark" : "light"
                    try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(
                        UIKitComparison.capture(window).png, named: "\(name)-\(suffix)")
                }
            }
        }
    }
}

extension ApprovalSignedPageTests {
    @Test func settingsIdentifiersWrapWithoutChangingTheText() async throws {
        let identifier = "settings." + String(repeating: "intentionally_long_", count: 8) + "value"
        let literal = "[x](https://a) a_b_c"
        var wire = try ConfigConsentSamples.typedCard()
        var plan = try #require(wire["configPlan"] as? [String: Any])
        var rows = try #require(plan["changes"] as? [[String: Any]])
        try #require(!rows.isEmpty)
        rows[0]["path"] = identifier
        rows[0]["new"] = literal
        plan["changes"] = rows
        wire["configPlan"] = plan
        let phone = try SignedApprovalTestPage.phone(wire)
        try await SignedApprovalTestPage.host(phone, size: .init(width: 320, height: 1_600), category: .accessibilityExtraExtraExtraLarge) { window in
            let labels = UIKitComparison.visibleTexts(in: phone.view)
            #expect(labels.contains(identifier), "The exact identifier must be readable and selectable without inserted hyphens")
            #expect(labels.contains { $0.contains(literal) }, "Setting values must not be interpreted as Markdown")
            #expect(UIKitComparison.truncations(in: window).isEmpty)
        }
    }
}
