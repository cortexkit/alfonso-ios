import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ConfigurationAbilityChangesTests {
    private typealias Samples = AbilityChangesRecordings
    private static let calendar = "@cortexkit/ability-calendar"
    private static let reminders = "@cortexkit/ability-reminders"
    private static let tick = "It can make changes"
    private static let stayedOff = "Reading is on. Changes couldn’t be turned on. Try again."

    @Test func recordingsMatchTheProducerManifest() throws {
        let data = try Data(contentsOf: Samples.folder.appendingPathComponent("SHA256SUMS"))
        func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        #expect(digest(data) == Samples.manifestSHA256)
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ")
            try #require(parts.count == 2)
            #expect(try digest(Data(contentsOf: Samples.folder.appendingPathComponent(String(parts[1])))) == parts[0])
        }
    }

    @Test(arguments: ["unsupported", "supported without a grant", "reading only", "changes on"])
    func theRecordedListDecidesWhetherAndHowToTick(_ name: String) async throws {
        let fixture = try Fixture("only turns changes on")
        let run = try await prepare(fixture, list: name, savedPicks: fixture.items[0].picks)
        let page = show(run.model)
        let row = try calendar(in: run.model)
        let supported = name != "unsupported", granted = name == "reading only" || name == "changes on"
        #expect(row.changes == (supported ? name == "changes on" : nil))
        #expect(ticks(in: page).count == (granted ? 1 : 0))
        if !granted {
            run.model.switchAbility(row)
            try await ConfigurationModelTests().waitForChoices(run.model, id: row.ability)
        }
        if supported {
            let tick = try #require(ticks(in: page).first)
            #expect(tick.accessibilityTraits.contains(.selected) == (name == "changes on"))
            #expect(labels(in: page).contains("Only in the calendars you picked. Ada asks first, unless you allowed that kind of change before."))
        } else {
            // The unsupported recording already advertises the change operations.
            #expect(ticks(in: page).isEmpty)
        }
    }

    @Test(arguments: ["only turns changes on", "only turns changes off", "a mixed batch",
                      "an older client saves while changes are on", "the access is saved but changes stay off"])
    func eachRecordedSaveMatchesTheRequestAndShowsTheReply(_ name: String) async throws {
        let fixture = try Fixture(name)
        let legacy = name == "an older client saves while changes are on"
        let turningOff = name == "only turns changes off"
        let run = try await prepare(fixture, list: turningOff ? "changes on" : "reading only",
                                    savedPicks: legacy ? ["calendar": ["other"]] : fixture.items[0].picks, legacy: legacy)
        let page = show(run.model)
        if legacy {
            let section = try #require(run.model.abilityEdits[Self.calendar]?.choices.sections.first)
            run.model.togglePick("other", section: section, ability: Self.calendar)
            run.model.togglePick(try #require(fixture.items[0].picks[section.key]?.first), section: section, ability: Self.calendar)
        } else {
            try #require(ticks(in: page).first).sendActions(for: .touchUpInside)
        }
        if name == "a mixed batch" {
            let row = try #require(run.model.abilities?.first { $0.ability == Self.reminders })
            run.model.switchAbility(row)
            try await ConfigurationModelTests().waitForChoices(run.model, id: row.ability)
            let section = try #require(run.model.abilityEdits[row.ability]?.choices.sections.first)
            run.model.togglePick(try #require(fixture.items[1].picks[section.key]?.first), section: section, ability: row.ability)
        }
        #expect(run.model.draft.needsCheck == !turningOff)
        let save = try #require(buttons(in: page).first { $0.configuration?.title == "Save" })
        #expect(save.accessibilityLabel == (turningOff ? "Save" : "Save, then verify it’s you"))
        #expect((save.configuration?.image != nil) == !turningOff)
        try #require(run.model.canSave)
        await run.model.save()
        #expect(await run.host.writes == [fixture.request])

        if legacy {
            #expect(labels(in: page).contains(ConfigurationWords.notSaved))
            #expect(ticks(in: page).isEmpty)
        } else {
            let changes = !turningOff && name != "the access is saved but changes stay off"
            #expect(try calendar(in: run.model).changes == changes)
            #expect(try #require(ticks(in: page).first).accessibilityTraits.contains(.selected) == changes)
            #expect(labels(in: page).contains(Self.stayedOff) == (!turningOff && !changes))
            #expect(labels(in: page).contains { $0.hasSuffix(changes ? "It can read and make changes." : "It can read.") })
            if name == "a mixed batch" {
                #expect(run.model.abilities?.first { $0.ability == Self.reminders }?.changes == false)
                #expect(ticks(in: page).count == 2)
            }
        }
    }

    @Test func changingOnlyACalendarPickKeepsChangesOn() async throws {
        let fixture = try Fixture("only turns changes on")
        let picks = fixture.items[0].picks.mapValues { $0 + ["other"] }
        let run = try await prepare(fixture, list: "changes on", savedPicks: picks)
        let section = try #require(run.model.abilityEdits[Self.calendar]?.choices.sections.first)
        run.model.togglePick("other", section: section, ability: Self.calendar)
        #expect(run.model.draft.saveTitle() == "Save")
        try #require(run.model.canSave)

        await run.model.save()

        #expect(await run.host.writes == [fixture.request])
        #expect(try calendar(in: run.model).changes == true)
        #expect(run.model.savedPicks[Self.calendar] == fixture.items[0].picks)
    }

    @Test func anUnconfirmedSaveReadsTheListRatherThanLeavingTheRequestedTick() async throws {
        let fixture = try Fixture("only turns changes on")
        let notice = "The result of the save isn’t known."
        let reply = try Samples.json(["outcome": "save_unconfirmed", "message": notice])
        let run = try await prepare(fixture, list: "reading only", savedPicks: fixture.items[0].picks, reply: reply)
        let page = show(run.model)
        run.model.switchAbilityChanges(Self.calendar)
        #expect(try #require(ticks(in: page).first).accessibilityTraits.contains(.selected))

        await run.model.save()

        #expect(await run.host.listReads == 2)
        #expect(await run.host.writes == [fixture.request])
        #expect(try calendar(in: run.model).changes == false)
        #expect(try #require(ticks(in: page).first).accessibilityTraits.contains(.selected) == false)
        #expect(labels(in: page).contains(notice))
    }

    @Test func aPartialRecordedBatchConfirmsNoneOfTheItems() async throws {
        let fixture = try Fixture("a mixed batch")
        let result = try #require(fixture.replyObject["result"] as? [String: Any])
        let items = try #require(result["items"] as? [[String: Any]])
        let partial = try Samples.json(["result": ["items": Array(items.prefix(1))]])
        let run = try await prepare(fixture, list: "reading only", savedPicks: fixture.items[0].picks, reply: partial)
        run.model.switchAbilityChanges(Self.calendar)
        let reminders = try #require(run.model.abilities?.first { $0.ability == Self.reminders })
        run.model.switchAbility(reminders)
        try await ConfigurationModelTests().waitForChoices(run.model, id: reminders.ability)
        let section = try #require(run.model.abilityEdits[reminders.ability]?.choices.sections.first)
        run.model.togglePick(try #require(fixture.items[1].picks[section.key]?.first), section: section, ability: reminders.ability)

        await run.model.save()

        #expect(await run.host.writes == [fixture.request])
        #expect(await run.host.listReads == 2)
        #expect(try calendar(in: run.model).changes == false)
        #expect(run.model.abilities?.first { $0.ability == Self.reminders }?.state == "none")
        #expect(run.model.draft.count == 2)
    }

    @Test func theChangesRowRendersWholeAtStandardAndLargestTextInBothAppearances() throws {
        for style: UIUserInterfaceStyle in [.light, .dark] {
            for category: UIContentSizeCategory in [.large, .accessibilityExtraExtraExtraLarge] {
                let traits = UITraitCollection(traitsFrom: [.init(userInterfaceStyle: style), .init(preferredContentSizeCategory: category)])
                traits.performAsCurrent {
                    let row = ConfigurationAbilityChangesRow(checked: true, kind: "calendar", fonso: "Ada", enabled: true) {}
                    row.backgroundColor = PaperPalette.paper
                    let width: CGFloat = 288
                    let fitted = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                                            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
                    row.frame = CGRect(x: 0, y: 0, width: width, height: ceil(fitted.height))
                    row.layoutIfNeeded()
                    let labels = descendants(row).compactMap { $0 as? UILabel }
                    #expect(labels.count == 2)
                    for label in labels {
                        #expect(label.font.pointSize > (category == .large ? 0 : 20))
                        #expect(row.bounds.insetBy(dx: -1, dy: -1).contains(label.convert(label.bounds, to: row)))
                        #expect(label.bounds.height + 1 >= label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height)
                    }
                    let image = UIGraphicsImageRenderer(bounds: row.bounds).image { row.layer.render(in: $0.cgContext) }
                    #expect(image.size.width == width && image.size.height > 44)
                }
            }
        }
    }
}

private extension ConfigurationAbilityChangesTests {
    struct Fixture {
        let items: [GrantItem]
        let request: Data
        let replyObject: [String: Any]
        let reply: Data

        init(_ name: String) throws {
            let sample = try Samples.sample(name, in: "settings-save")
            let call = try #require(sample["request"] as? [String: Any])
            let params = try #require(call["params"] as? [String: Any])
            let items = params["items"] as? [[String: Any]] ?? [params]
            self.items = try JSONDecoder().decode([GrantItem].self, from: Samples.json(items))
            request = try Samples.json(call)
            replyObject = try #require(sample["reply"] as? [String: Any])
            reply = try Samples.json(replyObject)
        }
    }

    func prepare(_ fixture: Fixture, list: String, savedPicks: [String: [String]], legacy: Bool = false,
                 reply: Data? = nil) async throws -> (model: ConfigurationModel, host: OrganizerSettingsHost) {
        let sample = try Samples.sample(list, in: "settings-list")
        var body = try #require(sample["reply"] as? [String: Any])
        if legacy {
            // Replay the old request against a list without the member; a supported row cannot send it.
            var result = try #require(body["result"] as? [String: Any])
            let abilities = try #require(result["abilities"] as? [[String: Any]])
            result["abilities"] = abilities.map { $0.filter { $0.key != "changes" } }
            body["result"] = result
        }
        let host = OrganizerSettingsHost(list: try Samples.json(body), grant: reply ?? fixture.reply,
                                         items: fixture.items, saved: [Self.calendar: savedPicks])
        let model = ConfigurationModel(client: .init(management: host),
                                       agent: .init(id: "settings-agent", name: "Ada", computer: "Studio", elsewhere: false))
        await model.refresh()
        if try calendar(in: model).state == "granted" {
            try await ConfigurationModelTests().waitForChoices(model, id: Self.calendar)
        }
        return (model, host)
    }

    func calendar(in model: ConfigurationModel) throws -> ConfigurationWire.Ability {
        try #require(model.abilities?.first { $0.ability == Self.calendar })
    }

    func show(_ model: ConfigurationModel) -> ConfigurationPage {
        let page = ConfigurationPage(model: model, startRead: false, initialTab: .abilities)
        page.loadViewIfNeeded()
        return page
    }

    func descendants(_ view: UIView) -> [UIView] { ConfigurationModelTestsHelpers.descendants(view) }
    func labels(in page: ConfigurationPage) -> [String] { descendants(page.view).compactMap { ($0 as? UILabel)?.text } }
    func buttons(in page: ConfigurationPage) -> [UIButton] { descendants(page.view).compactMap { $0 as? UIButton } }
    func ticks(in page: ConfigurationPage) -> [UIButton] { buttons(in: page).filter { $0.accessibilityLabel == Self.tick } }
}

private actor OrganizerSettingsHost: ManagementClient {
    private let fallback = ConfigurationTestHost()
    let list: Data
    let grant: Data
    let items: [GrantItem]
    let saved: [String: [String: [String]]]
    private(set) var writes: [Data] = []
    private(set) var listReads = 0

    init(list: Data, grant: Data, items: [GrantItem], saved: [String: [String: [String]]]) {
        self.list = list
        self.grant = grant
        self.items = items
        self.saved = saved
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .abilityAccessList:
            listReads += 1
            return try FedManagementClient.decodeReply(body: list, method: method)
        case .abilityAccessChoices:
            let id = try #require(params["ability"] as? String)
            let item = try #require(items.first { $0.ability == id })
            let sections: [[String: Any]] = item.picks.map { key, options in
                let all = Set(options + saved[id, default: [:]][key, default: []]).sorted()
                return ["key": key, "item_noun": key, "label": key.capitalized, "min": 1, "max": 2,
                        "options": all.map { ["id": $0, "label": $0] }]
            }
            var result: [String: Any] = ["reach_digest": item.reach_digest, "sections": sections]
            if let picks = saved[id] { result["picks"] = picks }
            return try FedManagementClient.decodeReply(body: AbilityChangesRecordings.json(["result": result]), method: method)
        default: return try await fallback.call(method: method, params: params)
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        #expect(method == FedOperation.abilityAccessGrant.rawValue)
        let wire = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                      callerDirectory: "unused", method: method)
        writes.append(try AbilityChangesRecordings.json(["method": method, "params": JSONSerialization.jsonObject(with: wire.jsonData())]))
        let body = try FedManagementClient.decodeReply(body: grant, method: method)
        return ManagementTrackedReply(body: body, effect: nil)
    }
}
