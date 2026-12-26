import Foundation
import Testing
import UIKit
@testable import Alfonso

/// A settings card in words. The words are the settings service's recorded
/// ones for nineteen changes, put on a card with those same changes. The
/// recording is a preview (`-pretag`) that the service may still change, so
/// `project.yml` doesn't pin it.
@MainActor @Suite(.serialized)
struct ConfigPlanTextsTests {
    typealias Object = [String: Any]

    static func card(edit: (inout Object) -> Void = { _ in }) throws -> Object {
        let view = try #require(try ConfigConsentSamples.json(
            ConfigConsentSamples.fixtures.appendingPathComponent("config-field-texts-pretag"), "plan-field-texts.json")["reply"] as? Object)["view"]
        let recorded = try #require(view as? Object)
        let changeset = try #require((recorded["plan"] as? Object)?["changeset"] as? Object)
        let changes = try #require(changeset["fields"] as? [Object]).map { field -> Object in
            func value(_ key: String) -> Any {
                let side = field[key] as? Object
                return side?["kind"] as? String == "value" ? side?["value"] ?? NSNull() : side ?? NSNull()
            }
            var change = field
            change["reasons"] = nil
            change["old"] = value("old")
            change["new"] = value("new")
            return change
        }
        return try ConfigConsentSamples.typedCard { card in
            var plan = card["configPlan"] as! Object
            plan["changes"] = changes
            card["configPlan"] = plan
            card["fieldTexts"] = recorded["field_texts"]
            card["fieldDirections"] = recorded["field_directions"]
            card["expiresAtMs"] = nil
            edit(&card)
        }
    }

    private static func record(edit: (inout Object) -> Void = { _ in }) throws -> ElicitationRecord {
        try ElicitationRecord(wire: card(edit: edit))
    }

    private static func rows(_ card: inout Object, _ key: String, _ edit: (inout [Object]) -> Void) {
        var rows = card[key] as! [Object]
        edit(&rows)
        card[key] = rows
    }

    @Test func everyChangeHasItsWordsAndTheLooserOnesComeFirst() throws {
        let record = try Self.record()
        let words = try #require(record.configPlanTexts)
        #expect(record.configPlan?.changes.count == 19 && words.modules.map(\.name) == ["Example Tools"])
        let rows = words.modules[0].rows
        #expect(rows.count == 19 && rows.map(\.loosens) == Array(repeating: true, count: 3) + Array(repeating: false, count: 16))
        #expect(rows.prefix(4).map(\.title) == ["Sending messages", "Share of the day's budget", "Threads", "Work in the background"])
        #expect(rows[0] == .init(title: "Sending messages", old: "Ask me first", new: "Don't ask", projectID: nil, loosens: true))
        #expect(rows[2].projectID == "A" && rows.last?.new == "not set")
    }

    /// A module with a looser setting comes before the others, which keep their order.
    @Test func aModuleThatLoosensComesFirst() throws {
        let record = try Self.record { card in
            var plan = card["configPlan"] as! Object
            var changes = plan["changes"] as! [Object]
            // Three modules: the first two changes, then all but the last two, then those.
            func module(_ index: Int) -> String { index < 2 ? "one" : index < 17 ? "two" : "three" }
            for index in changes.indices { changes[index]["module_id"] = module(index) }
            plan["changes"] = changes
            card["configPlan"] = plan
            for key in ["fieldTexts", "fieldDirections"] {
                Self.rows(&card, key) { rows in
                    for index in rows.indices {
                        rows[index]["module_id"] = module(index)
                        if key == "fieldTexts" { rows[index]["module_name"] = module(index).capitalized }
                    }
                }
            }
        }
        #expect(record.configPlanTexts?.modules.map(\.name) == ["Two", "Three", "One"])
    }

    /// Words that don't fit the plan are dropped, all of them, and the card
    /// shows the exact values at once. The plan stays what can be approved.
    @Test(arguments: ["one less", "another path", "another project", "another order", "no title", "a hidden character", "no list"])
    func wordsThatDontFitAreDropped(_ fault: String) throws {
        let record = try Self.record { card in
            Self.rows(&card, "fieldTexts") { rows in
                switch fault {
                case "one less": rows.removeLast()
                case "another path": rows[3]["path"] = "/other"
                case "another project": rows[17]["project_id"] = "B"
                case "another order": rows.swapAt(0, 1)
                case "no title": rows[5]["title"] = ""
                case "a hidden character": rows[5]["to"] = "Good\u{202E}morning"
                default: break
                }
            }
            if fault == "no list" { card["fieldTexts"] = "words" }
        }
        #expect(record.configPlanTexts?.modules == [] && record.configPlanTexts?.loosening == [13, 14, 17])
        #expect(record.configPlan.map(ConfigPlanCard.isFullyShown) == true)
    }

    @Test func directionsThatDontFitMarkNothing() throws {
        let record = try Self.record { card in Self.rows(&card, "fieldDirections") { $0[13]["path"] = "/other" } }
        #expect(record.configPlanTexts?.loosening == [] && record.configPlanTexts?.modules.first?.rows.first?.title == "Work in the background")
        #expect(try Self.record { $0["fieldTexts"] = nil; $0["fieldDirections"] = nil }.configPlanTexts == nil)
    }

    /// Nice words don't make a card approvable whose value can't be shown.
    @Test func theWordsNeverDecideWhetherItCanBeApproved() throws {
        let record = try Self.record { card in
            var plan = card["configPlan"] as! Object
            var changes = plan["changes"] as! [Object]
            changes[0]["new"] = "a\u{200B}b"
            plan["changes"] = changes
            card["configPlan"] = plan
        }
        #expect(record.configPlanTexts?.modules.first?.rows.count == 19)
        #expect(record.configPlan.map(ConfigPlanCard.isFullyShown) == false)
    }

    /// The exact paths and values come with one tap, for all changes at once.
    @Test func theExactValuesAreOneTapAway() throws {
        let record = try Self.record()
        let view = ConfigPlanCardView(store: ElicitationStore(clients: [FixtureManagementClient()]), record: record, computerName: "studio")
        view.refreshContent()
        func texts() -> String {
            view.frame = CGRect(x: 0, y: 0, width: 402, height: 6_000)
            view.layoutIfNeeded()
            return UIKitComparison.visibleTexts(in: view).joined(separator: "\n")
        }
        let words = texts()
        #expect(words.contains("30 min → 2 h 15 min") && words.contains("Only in A") && words.contains(ConfigPlanTexts.loosens))
        #expect(!words.contains("/search/rerank_candidates"))
        func button(_ view: UIView) -> UIControl? {
            if let control = view as? UIControl, control.accessibilityLabel == ConfigPlanTexts.exactValues { return control }
            return view.subviews.lazy.compactMap(button).first
        }
        try #require(button(view)).sendActions(for: .touchUpInside)
        let exact = texts()
        #expect(exact.contains("/search/rerank_candidates") && exact.contains("30 min → 2 h 15 min"))
    }
}

/// Settings cards with their changes in words, as Approvals serves them. `ConfigPlanTextsTests` covers the words themselves.
@MainActor
struct ConfigPlanTextsServedTests {
    private typealias Samples = ServedSampleFolder
    private typealias Row = ConfigPlanTexts.Row
    private static let samples = Samples(name: "config-plan-texts-v1",
                                         manifest: "852f2c0b66622fe06ce43fcbc9a98fec6c93571b4360ca9ed1e8d9cae8ad8558")
    private static let sending = Row(title: "Ask before sending", old: "On", new: "Off", projectID: nil, loosens: true)

    @Test func theSamplesAreTheRecordedOnes() throws { try Self.samples.checkManifest() }

    @Test(arguments: ["both-lists", "project-setting", "directions-only"])
    func theListTheReadAndTheWatchSayTheSame(_ file: String) throws {
        let reads = try #require(Self.samples.object(file)["operator_reads"] as? [Samples.Object]).filter { $0["route"] as? String == "phone" }
        func read(_ method: String) throws -> Samples.Object { try #require(reads.first { $0["method"] as? String == "consent.\(method)" }) }
        let card = try Samples.card(get: #require(read("get")["reply"] as? Samples.Object))
        #expect(try Samples.cards(list: #require(read("list_pending")["reply"] as? Samples.Object)) == [card])
        #expect(try Samples.card(watch: #require(read("watch_pending")["item"] as? Samples.Object)) == card)

        let words = try #require(card.configPlanTexts)
        #expect(words.loosening == [0])
        let waiting = Row(title: "Waiting time", old: "30 min", new: "2 h 15 min",
                          projectID: file == "project-setting" ? "garden" : nil, loosens: false)
        #expect(words.modules == (file == "directions-only" ? [] : [
            .init(id: "example-tools", name: "Example Tools", rows: [Self.sending, waiting]),
        ]))
    }

    /// The same plan filed again with other words stays one card, and the page has to show the new ones.
    @Test func otherWordsForTheSamePlanReplaceTheFirst() throws {
        let sample = try Self.samples.object("changed-in-place")
        let items = try #require((sample["open_page"] as? Samples.Object)?["items"] as? [Samples.Object])
        let cards = try items.map(Samples.card(watch:))
        try #require(cards.count == 2)
        #expect(cards[0].id == cards[1].id && cards[0].configPlan == cards[1].configPlan)
        #expect(cards[0] != cards[1] && !cards[0].hasSameTerms(as: cards[1]))
        #expect(cards[1].configPlanTexts?.modules.first?.rows == [
            Self.sending, Row(title: "How long to wait", old: "30 min", new: "2 hours 15 minutes", projectID: nil, loosens: false),
        ])
        #expect(try Samples.cards(list: #require((sample["list_now"] as? Samples.Object)?["reply"] as? Samples.Object)) == [cards[1]])
    }
}
