import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct ConfigurationSkillsTests {
    typealias S = ConfigurationSamples
    typealias Wire = ConfigurationWire
    typealias Row = ConfigurationSkillRow

    private func item(_ row: [String: Any]) throws -> Wire.Skill {
        try #require(try snapshot([row]).skillInventory?.items.first)
    }

    private func snapshot(_ rows: [[String: Any]]) throws -> Wire.Snapshot {
        try ConfigurationClient.decode(S.skillBody(S.skillInventory("inventory-1", rows)))
    }

    private func row(_ skill: [String: Any], pending: String? = nil) throws -> Row {
        try Row(item(skill), pending: pending, persona: "SWE head")
    }

    @Test func aSkillThatFollowsItsDefaultSaysOnlyWhereItComesFrom() throws {
        let row = try row(S.skill())
        #expect(row.selected == .search && row.offered == [.off, .search, .pinned])
        #expect(!row.locked && row.resetTo == nil && row.confirm == nil)
        #expect(row.lines == ["Shared folder"])
    }

    @Test func aSavedChoiceOffersAResetUntilOneWaits() throws {
        let saved = S.skill(effective: "pinned", saved: "pinned", pin: "pending_add", need: "recommended")
        let row = try row(saved)
        #expect(row.selected == .pinned && row.resetTo == .search)
        #expect(row.lines == ["Shared folder", "Recommended by SWE head", "Waiting to add the shortcut to the prompt."])
        let resetting = try self.row(saved, pending: "default")
        #expect(resetting.selected == .search && resetting.resetTo == nil)
    }

    /// The recorded rows of older saved choices that disagree have no override, so the choice in effect must
    /// still count as something to save.
    @Test func disagreeingChoicesAreSettledByAnyPickTheOneInEffectIncluded() async throws {
        let says = "Older saved choices for this skill disagree. Choose again to settle it."
        let skill = S.skill(effective: "off", reason: "conflicting_choices", says: says)
        let shown = try row(skill)
        #expect(shown.selected == .off && shown.confirm == .init(delivery: .off, title: "Keep Off"))
        #expect(shown.lines == ["Shared folder", says])
        #expect(try row(skill, pending: "off").confirm == nil)

        let host = ConfigurationTestHost()
        await host.serveConfiguration(try S.skillBody(S.skillInventory("inventory-1", [skill])))
        let model = ConfigurationModelTestsHelpers.makeModel(host)
        await model.refresh()
        let key = Wire.ItemKey(kind: .skill, id: "fixture-notes")
        model.changeSkill(key, to: "off", reviewedRevision: "inventory-1")
        #expect(model.draft.items[key]?.delivery == "off")
        await model.save()
        let sent = try #require(await host.configureRequests.first)
        guard case let .array(changes)? = sent["changes"], changes.count == 1, case let .object(change) = changes[0] else {
            Issue.record("Expected one skill change")
            return
        }
        #expect(change.dictionary == ["kind": .string("skill"), "id": .string("fixture-notes"), "delivery": .string("off")])
    }

    @Test func aPinOverTheLimitNeverOffersPinned() throws {
        let row = try row(S.skill(saved: "pinned", reason: "pin_limit"))
        #expect(row.offered == [.off, .search], "even if the row lists Pinned")
        #expect(row.confirm == .init(delivery: .search, title: "Use Search"))
        #expect(row.lines == ["Shared folder", "Saved as Pinned. The limit of pinned skills is reached."])
    }

    @Test(arguments: ["persona_required", "permission_required", "source_unavailable", "not_installed", "a_later_reason"])
    func everyOtherReasonHoldsTheSkill(_ code: String) throws {
        let row = try row(S.skill(saved: "search", reason: code))
        #expect(row.locked && row.offered.isEmpty && row.resetTo == nil && row.confirm == nil)
        #expect(row.selected == .search)
    }

    @Test(arguments: [("not_installed", "This skill isn't installed on this computer."),
                      ("source_unavailable", "This package couldn’t be checked.")])
    func aSkillThatCantBeUsedSaysSoOnce(reason: String, says: String) throws {
        let row = try row(S.skill(effective: nil, allowed: [], pin: "unknown", reason: reason, says: says))
        #expect(row.selected == nil && row.locked)
        #expect(row.lines == ["Shared folder", "Unavailable. \(says)"])
    }

    @Test func aLockWithoutAReasonSaysThatItHolds() throws {
        #expect(try row(S.skill(allowed: [])).lines == ["Shared folder", "This choice can’t be changed now."])
        #expect(try row(S.skill(allowed: [], need: "mandatory")).lines == ["Shared folder", "Required by SWE head"])
    }

    @Test func pickingWhatStandsAlreadySavesNothing() throws {
        let following = try item(S.skill())
        #expect(!following.changes(with: "search", pending: nil))
        #expect(!following.changes(with: "search", pending: "off"), "going back takes the waiting choice away")
        #expect(following.changes(with: "off", pending: nil))
        let saved = try item(S.skill(effective: "off", saved: "off"))
        #expect(!saved.changes(with: "off", pending: "default"))
        let capped = try item(S.skill(saved: "pinned", reason: "pin_limit"))
        #expect(capped.changes(with: "search", pending: nil))
    }

    /// The three states of the tab, for review beside the desktop app's pictures of the same skills.
    @Test(.enabled(if: TestRenders.isEnabled)) func pictures() async throws {
        let folder = try #require(try TestRenders.folder("skills"))
        let pages: [(String, [[String: Any]])] = [
            ("list", [
                S.skill("a", title: "Harbour charts", need: "recommended"),
                S.skill("b", title: "Lighthouse letters", source: "This project", kind: "project", effective: "pinned", saved: "pinned", pin: "present"),
                S.skill("c", title: "Tide tables", source: "Example Press · Package", kind: "package", effective: "off", saved: "off"),
                S.skill("d", title: "Knots and splices", source: "Example Rigging · Plugin package", kind: "plugin_package",
                        effective: "pinned", saved: "pinned", pin: "pending_add"),
            ]),
            ("limit", [
                S.skill("b", title: "Lighthouse letters", source: "This project", kind: "project", effective: "pinned", saved: "pinned", pin: "present"),
                S.skill("e", title: "Folding maps", allowed: ["off", "search"], saved: "pinned", reason: "pin_limit",
                        says: "Only 8 skills can be pinned at once."),
                S.skill("c", title: "Tide tables", source: "Example Press · Package", kind: "package", effective: "off", saved: "off"),
            ]),
            ("locked", [
                S.skill("a", title: "Harbour charts", effective: "pinned", allowed: ["pinned"], defaultDelivery: "pinned", pin: "present",
                        reason: "persona_required", says: "The persona can’t work without this skill.", need: "mandatory"),
                S.skill("b", title: "Lighthouse letters", source: "This project", kind: "project", effective: "pinned", saved: "pinned", pin: "present"),
                S.skill("d", title: "Knots and splices", source: "Example Rigging · Plugin package", kind: "plugin_package", allowed: []),
                S.skill("e", title: "Folding maps", source: "Example Press · Package", kind: "package", effective: nil, allowed: [], pin: "unknown",
                        reason: "source_unavailable", says: "This package couldn’t be checked."),
            ]),
        ]
        for (name, rows) in pages {
            for (suffix, category, style) in [("", UIContentSizeCategory.large, UIUserInterfaceStyle.light), ("-dark", .large, .dark),
                                              ("-large-text", .accessibilityExtraLarge, .light)] {
                let model = ConfigurationModelTestsHelpers.makeModel(ConfigurationTestHost(), snapshot: try snapshot(rows))
                let hosted = try await Hosted(page: ConfigurationPage(model: model, startRead: false, initialTab: .skills),
                                              category: category, style: style)
                defer { hosted.close() }
                let picture = UIGraphicsImageRenderer(bounds: hosted.window.bounds).pngData { _ in
                    hosted.window.drawHierarchy(in: hosted.window.bounds, afterScreenUpdates: true)
                }
                try picture.write(to: folder.appendingPathComponent("skills-\(name)\(suffix).png"))
            }
        }
    }
}
