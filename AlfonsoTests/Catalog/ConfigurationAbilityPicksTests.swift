import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ConfigurationAbilityPicksTests {
    private typealias Choices = ConfigurationWire.Choices
    private typealias S = ConfigurationSamples

    @Test func defaultAppliesOnlyToNewGrants() throws {
        let choices = try Self.choices("messages/choices")
        let section = try #require(choices.sections.first)
        let all = try #require(section.options.first)
        #expect(all.label == "All chats")
        #expect(section.default == [all.id])
        #expect(section.exclusive == [all.id])
        #expect(section.searchable == true)
        #expect(ConfigurationAbilityEdit(choices: choices, picks: [:], newGrant: true).change ==
                (try Self.grant("messages/grant.all")))
        #expect(ConfigurationAbilityEdit(choices: choices, picks: [:]).picks.isEmpty)

        let person = try #require(section.options.dropFirst().first)
        for savedIDs in [[person.id], []] {
            let saved = [section.key: savedIDs]
            let granted = try Self.choices("messages/choices") { $0["picks"] = saved }
            #expect(ConfigurationAbilityEdit(choices: granted, picks: saved).picks == saved)
        }
        let missingSection = try Self.choices("messages/choices") { $0["picks"] = [String: [String]]() }
        #expect(ConfigurationAbilityEdit(choices: missingSection, picks: [:], newGrant: true).picks.isEmpty)
    }

    @Test(arguments: ["choices.granted", "messages/choices"])
    func unmappedSavedPicksNeedANewSelection(sample: String) throws {
        let original = try Self.choices(sample)
        let section = try #require(original.sections.first)
        let stale = [section.key: ["retired-option-id"]]
        let reply = try Self.choices(sample) { $0["picks"] = stale }
        let saved = try #require(reply.picks)
        let edit = ConfigurationAbilityEdit(choices: reply, picks: saved)
        #expect(edit.picks[section.key] == [])
        #expect(edit.incomplete != nil)
        #expect(edit.change == .turnOn(reachDigest: reply.reach_digest, picks: [:]))
    }

    /// Saved people whose chats are all gone still have access, so the page lists them and keeps them ticked.
    @Test func savedPeopleWithoutAChatStayListedAndPicked() throws {
        let reply = try Self.choices("messages/choices.saved-gone")
        let section = try #require(reply.sections.first)
        let saved = try #require(reply.picks)
        let people = try #require(saved[section.key])
        #expect(people.count == 2 && people.allSatisfy { id in section.options.contains { $0.id == id } })
        #expect(section.default == nil)
        let edit = ConfigurationAbilityEdit(choices: reply, picks: saved)
        #expect(edit.picks == saved && edit.incomplete == nil)
    }

    @Test func producerRequiresARepickForEarlierOrMissingSelections() throws {
        let reply = try Self.choices("messages/choices.earlier-grant")
        let section = try #require(reply.sections.first)
        let saved = try #require(reply.picks)
        #expect(!section.options.isEmpty)
        #expect(section.default == nil)
        #expect(saved[section.key] == [])
        // Earlier grants appear off in the list, so the turn-on path still has to honour the explicit empty pick.
        let edit = ConfigurationAbilityEdit(choices: reply, picks: saved, newGrant: true)
        #expect(edit.picks[section.key] == [])
        #expect(edit.incomplete != nil)
    }

    @Test func theEmptyLineShowsOnlyWithoutAnythingOfItsOwnToPick() throws {
        let full = try #require(Self.choices("messages/choices").sections.first)
        #expect(full.empty == "No chats yet." && full.emptyLine == nil)
        func section(keeping count: Int) throws -> Choices.Section {
            let reply = try Self.choices("messages/choices") { result in
                var sections = try #require(result["sections"] as? [[String: Any]])
                let options = try #require(sections[0]["options"] as? [Any])
                sections[0]["options"] = Array(options.prefix(count))
                result["sections"] = sections
            }
            return try #require(reply.sections.first)
        }
        #expect(try section(keeping: 1).options.map(\.label) == ["All chats"])
        #expect(try section(keeping: 1).emptyLine == "No chats yet.")
        #expect(try section(keeping: 0).emptyLine == "No chats yet.")
        #expect(try section(keeping: 2).emptyLine == nil)
        #expect(try #require(Self.choices("choices.ungranted").sections.first).emptyLine == nil)
    }

    @Test func honoursTheServedLimitWhenThereAreMoreOfferedOptions() throws {
        // The recorded computer takes as many as it offers.
        let reply = try Self.choices("messages/choices") { choices in
            var sections = choices["sections"] as? [[String: Any]] ?? []
            sections[0]["max"] = 64
            choices["sections"] = sections
        }
        let section = try #require(reply.sections.first)
        #expect(section.max == 64)
        let people = Array(section.options.dropFirst().prefix(65).map(\.id))
        try #require(people.count == 65)
        var edit = ConfigurationAbilityEdit(choices: reply, picks: [:], newGrant: true)
        for id in people { edit.pick(id, in: section.key) }
        let accepted = Array(people.prefix(64))
        #expect(edit.change == .turnOn(reachDigest: reply.reach_digest, picks: [section.key: accepted]))

        edit.pick(people[0], in: section.key)
        edit.pick(people[64], in: section.key)
        #expect(edit.picks[section.key] == Array(people.dropFirst()))

        let overLimit = ConfigurationAbilityEdit(choices: reply, picks: [section.key: people])
        #expect(overLimit.incomplete != nil)
        #expect(overLimit.change == .turnOn(reachDigest: reply.reach_digest, picks: [:]))
    }

    @Test func earlierOfferCannotNameAnOptionInTheNewOffer() throws {
        let reply = try Self.choices("messages/choices.earlier-grant")
        let section = try #require(reply.sections.first)
        let earlier = try Self.grant("messages/grant.earlier-offer")
        guard case let .turnOn(_, picks, _, _) = earlier else { Issue.record("Expected a grant"); return }
        let id = try #require(picks[section.key]?.first)
        var edit = ConfigurationAbilityEdit(choices: reply, picks: try #require(reply.picks), newGrant: true)
        edit.pick(id, in: section.key)
        #expect(edit.picks[section.key] == [])
        #expect(edit.incomplete != nil)

        let refusal = try S.data("\(Self.folder)messages/grant.earlier-offer.reply.json")
        do {
            _ = try FedManagementClient.decodeReply(body: refusal, method: FedOperation.abilityAccessGrant.rawValue)
            Issue.record("Expected the earlier option to be refused")
        } catch {
            #expect(error.managementCode == "invalid_request")
            #expect(error.managementDetail == .object(["field": .string("picks"), "reason": .string("not_offered")]))
        }
    }

    @Test func exclusivePicksReplacePeopleAndPeopleReplaceTheExclusivePick() throws {
        let choices = try Self.choices("messages/choices")
        let section = try #require(choices.sections.first)
        let all = try #require(section.options.first)
        let peopleGrant = try Self.grant("messages/grant.people")
        guard case let .turnOn(_, picks, _, _) = peopleGrant else { Issue.record("Expected a grant"); return }
        let people = try #require(picks[section.key])
        var edit = ConfigurationAbilityEdit(choices: choices, picks: [:], newGrant: true)

        for person in people { edit.pick(person, in: section.key) }
        guard case let .turnOn(_, picked, _, _) = edit.change else { Issue.record("Expected a change"); return }
        #expect(picked.keys.sorted() == picks.keys.sorted() && Set(picked[section.key] ?? []) == Set(people))
        edit.pick(all.id, in: section.key)
        #expect(edit.picks[section.key] == [all.id])
        edit.pick(people[0], in: section.key)
        #expect(edit.picks[section.key] == [people[0]])
        edit.pick(people[0], in: section.key)
        #expect(edit.picks[section.key] == [])
    }

    @Test func aConflictingReplyCannotBecomeAGrant() throws {
        let conflict = try Self.grant("messages/exclusive_conflict")
        guard case let .turnOn(_, conflictingPicks, _, _) = conflict else { Issue.record("Expected a grant"); return }
        let reply = try Self.choices("messages/choices") { $0["picks"] = conflictingPicks }
        let edit = ConfigurationAbilityEdit(choices: reply, picks: try #require(reply.picks))
        #expect(edit.incomplete != nil)
        #expect(edit.change == .turnOn(reachDigest: reply.reach_digest, picks: [:]))
    }

    @Test func matchesLabelAndDetailWithoutCaseOrAccents() throws {
        let choices = try Self.choices("messages/choices") { result in
            var sections = try #require(result["sections"] as? [[String: Any]])
            var options = try #require(sections[0]["options"] as? [[String: String]])
            options[1]["label"] = "Élodie"
            options[2]["label"] = "Jonas"
            options[2]["detail"] = "caFÉ@example.test"
            sections[0]["options"] = options
            result["sections"] = sections
        }
        let section = try #require(choices.sections.first)
        #expect(section.matchingOptions(" ELODIE ").map(\.label) == ["Élodie"])
        #expect(section.matchingOptions("CAFE@EXAMPLE").map(\.label) == ["Jonas"])
        #expect(section.matchingOptions("missing").isEmpty)
        #expect(section.matchingOptions(" ") == section.options)
    }

    @Test func oldAndNoDetailRepliesStillDecodeAndMatchLabels() throws {
        let old = try Self.choices("messages/choices.old-reader")
        let oldSection = try #require(old.sections.first)
        let current = try #require(Self.choices("messages/choices").sections.first)
        #expect(oldSection.options.map(\.id) == current.options.map(\.id))
        #expect(oldSection.options.allSatisfy { $0.detail == nil })
        let person = try #require(current.options.last), address = try #require(person.detail)
        #expect(oldSection.matchingOptions(person.label).contains { $0.id == person.id })
        #expect(current.matchingOptions(address).map(\.id) == [person.id])
        #expect(oldSection.matchingOptions(address).isEmpty)
        #expect(oldSection.default == nil && oldSection.exclusive == nil && oldSection.searchable == nil)
        #expect(ConfigurationAbilityEdit(choices: old, picks: [:], newGrant: true).picks.isEmpty)
    }

    @Test @MainActor func longListDrawsOnlyVisibleRowsAndKeepsItsHeightWhileFiltering() throws {
        let choices = try Self.choices("messages/choices") { result in
            var sections = try #require(result["sections"] as? [[String: Any]])
            sections[0]["options"] = (0..<1_000).map { ["id": "person-\($0)", "label": "Person \($0)"] }
            result["sections"] = sections
        }
        let list = try ConfigurationAbilityPickList(section: #require(choices.sections.first))
        var built = 0
        list.onBuildRow = { built += 1 }
        list.configure(ticked: ["person-0"], enabled: true) { _ in }
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 360, height: 600))
        host.traitOverrides.preferredContentSizeCategory = .large
        host.addSubview(list)
        list.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: host.topAnchor), list.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
        let table = try #require(Self.views(in: list).compactMap { $0 as? UITableView }.first)
        host.layoutIfNeeded()
        table.layoutIfNeeded()
        #expect(table.numberOfRows(inSection: 0) == 1_000)
        #expect(built > 0 && built < 50)
        let originalHeight = list.bounds.height
        #expect(originalHeight > 200)

        list.filter("Person 999")
        host.layoutIfNeeded()
        table.layoutIfNeeded()
        #expect(table.numberOfRows(inSection: 0) == 1)
        #expect(list.bounds.height == originalHeight)
        #expect(Self.views(in: list).compactMap { $0 as? UILabel }.contains { $0.text == "Person 0" })
    }

    @Test @MainActor func rowHeightAccountsForDetailAndTextSize() throws {
        let plain = try #require(Self.choices("messages/choices.old-reader").sections.first?.options.last)
        let detailed = try #require(Self.choices("messages/choices").sections.first?.options.last)
        #expect(plain.id == detailed.id)
        for category: UIContentSizeCategory in [.large, .accessibilityExtraLarge] {
            let width: CGFloat = 340
            let base = ConfigurationAbilityPickList.rowHeight(plain.label, lines: [], width: width, category: category)
            let withDetail = try ConfigurationAbilityPickList.rowHeight(detailed.label, lines: [#require(detailed.detail)], width: width, category: category)
            #expect(base >= 44)
            #expect(withDetail > base)
        }
    }

    @MainActor private static func views(in view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { views(in: $0) }
    }

    private static let folder = "ability-access-v1/management/"

    private static func choices(_ stem: String, edit: ((inout [String: Any]) throws -> Void)? = nil) throws -> Choices {
        let path = "\(folder)\(stem).reply.json"
        let operation = FedOperation.abilityAccessChoices
        if let edit {
            let envelope = try S.dictionary(path)
            var result = try #require(envelope["result"] as? [String: Any])
            try edit(&result)
            return try ConfigurationClient.decode(S.reply(["result": result], operation))
        }
        let body = try FedManagementClient.decodeReply(body: S.data(path), method: operation.rawValue)
        return try ConfigurationClient.decode(body)
    }

    private static func grant(_ stem: String) throws -> ConfigurationClient.AbilityChange {
        let request = try S.dictionary("\(folder)\(stem).request.json")
        let params = try #require(request["params"] as? [String: Any])
        return .turnOn(reachDigest: try #require(params["reach_digest"] as? String),
                       picks: try #require(params["picks"] as? [String: [String]]))
    }
}

/// Mailboxes lie in their account. The account's row stands for all of them, opens in place, and a tap on it follows the rules that all apps
/// share.
@MainActor
struct ConfigurationLayeredPicksTests {
    private typealias Choices = ConfigurationWire.Choices

    /// Options as `ability_access.choices` sends them, for two mail accounts and the mailboxes on the computer itself.
    private static func choices(max: Int = 64, broken: Bool = false) throws -> Choices {
        let options = #"""
        [{"id":"s1","label":"iCloud · all mailboxes except Junk, Spam and Trash","detail":"ada@icloud.example","name":"iCloud"},
         {"id":"s2","label":"iCloud · Inbox","name":"Inbox","in":"s1"},
         {"id":"s3","label":"iCloud · Archive","name":"Archive","in":"s1"},
         {"id":"s4","label":"iCloud · Junk","name":"Junk","in":"s1","stays_out":true},
         {"id":"s5","label":"Google · all mailboxes except Junk, Spam and Trash","detail":"ada@gmail.example","name":"Google","more":120},
         {"id":"s6","label":"Google · Inbox","name":"Inbox","in":"s5"},
         {"id":"s7","label":"Google · Receipts","name":"Receipts","in":"s5"},
         {"id":"s8","label":"On My Mac · Drafts","name":"Drafts"}]
        """#
        let text = broken ? options.replacingOccurrences(of: #""in":"s5""#, with: #""in":"gone""#) : options
        return try JSONDecoder().decode(Choices.self, from: Data(#"""
        {"reach_digest":"d","sections":[{"key":"mailboxes","label":"Mail it may read","item_noun":"mailbox","min":1,"max":\#(max),
         "options":\#(text),"searchable":true}]}
        """#.utf8))
    }

    private struct Shown {
        let list: ConfigurationAbilityPickList, host: UIView, table: UITableView
        @MainActor var titles: [String] {
            host.layoutIfNeeded()
            table.layoutIfNeeded()
            return (0..<table.numberOfRows(inSection: 0)).compactMap { row in
                table.cellForRow(at: IndexPath(row: row, section: 0)).flatMap { Self.all(in: $0).lazy.compactMap { ($0 as? UILabel)?.text }.first }
            }
        }
        @MainActor static func all(in view: UIView) -> [UIView] { [view] + view.subviews.flatMap { all(in: $0) } }
    }

    private static func show(_ choices: Choices, ticked: [String] = [], toggle: @escaping (String) -> Void = { _ in }) throws -> Shown {
        let list = ConfigurationAbilityPickList(section: try #require(choices.sections.first))
        list.configure(ticked: ticked, enabled: true, toggle: toggle)
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 360, height: 800))
        host.traitOverrides.preferredContentSizeCategory = .large
        host.backgroundColor = PaperPalette.card
        host.addSubview(list)
        list.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: host.topAnchor), list.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
        let table = try #require(Shown.all(in: list).lazy.compactMap { $0 as? UITableView }.first)
        return Shown(list: list, host: host, table: table)
    }

    @Test func accountsStartClosedAndOpenInPlace() throws {
        let shown = try Self.show(Self.choices(), ticked: ["s6"])
        #expect(shown.titles == ["iCloud", "Google", "Drafts"])
        let closed = shown.list.bounds.height
        shown.list.setOpen(true, "s1")
        #expect(shown.titles == ["iCloud", "Inbox", "Archive", "Junk", "Google", "Drafts"])
        #expect(shown.list.bounds.height > closed)
        shown.list.setOpen(false, "s1")
        #expect(shown.titles == ["iCloud", "Google", "Drafts"] && shown.list.bounds.height == closed)
    }

    /// Two accounts can each have an "Inbox", so a mailbox that's found stands below its account.
    @Test func aSearchShowsTheAccountOfWhatItFinds() throws {
        let shown = try Self.show(Self.choices())
        shown.list.filter("inbox")
        #expect(shown.titles == ["iCloud", "Inbox", "Google", "Inbox"])
        shown.list.filter("receipts")
        #expect(shown.titles == ["Google", "Receipts"])
        shown.list.filter("")
        #expect(shown.titles == ["iCloud", "Google", "Drafts"])
    }

    @Test func theBoxesSayWhatIsTickedThroughTheAccount() throws {
        let shown = try Self.show(Self.choices(), ticked: ["s1", "s6"])
        shown.list.setOpen(true, "s1")
        _ = shown.titles
        let boxes = Shown.all(in: shown.table).compactMap { $0 as? UIButton }.sorted {
            $0.convert($0.bounds, to: shown.table).minY < $1.convert($1.bounds, to: shown.table).minY
        }
        #expect(boxes.map(\.accessibilityLabel) == ["iCloud", "Inbox", "Archive", "Junk", "Google", "Drafts"])
        #expect(boxes.map(\.accessibilityValue) == ["On", "On", "On", "Off", "Partly on", "Off"])
        if let folder = try TestRenders.folder("mail-accounts") {
            let size = CGSize(width: shown.host.bounds.width, height: shown.list.frame.maxY)
            let image = UIGraphicsImageRenderer(size: size).image { shown.host.layer.render(in: $0.cgContext) }
            try #require(image.pngData()).write(to: folder.appendingPathComponent("list.png"))
        }
    }

    @Test func aTapFollowsTheSharedRules() throws {
        let choices = try Self.choices()
        let section = try #require(choices.sections.first)
        var edit = ConfigurationAbilityEdit(choices: choices, picks: ["mailboxes": ["s4", "s2"]])
        #expect(edit.picks["mailboxes"] == ["s2", "s4"])
        edit.pick("s1", in: "mailboxes")
        #expect(edit.change == .turnOn(reachDigest: "d", picks: ["mailboxes": ["s1", "s4"]]))
        let outLeft = edit.pick("s2", in: "mailboxes")
        let out = try #require(outLeft)
        #expect(edit.picks["mailboxes"] == ["s3", "s4"])
        #expect(ConfigurationWords.pickNote(out, section: section) == "New mailboxes in iCloud no longer come along.")

        edit.pick("s5", in: "mailboxes")
        let cutLeft = edit.pick("s6", in: "mailboxes")
        let cut = try #require(cutLeft)
        #expect(ConfigurationWords.pickNote(cut, section: section)
            == "New mailboxes in Google no longer come along, and neither do the 120 that aren't listed.")

        let few = try Self.choices(max: 2)
        var full = ConfigurationAbilityEdit(choices: few, picks: ["mailboxes": ["s1", "s8"]])
        let refusedLeft = full.pick("s5", in: "mailboxes")
        let refused = try #require(refusedLeft)
        #expect(full.picks["mailboxes"] == ["s1", "s8"])
        #expect(ConfigurationWords.pickNote(refused, section: try #require(few.sections.first)) == "At most 2 can be ticked one by one.")
    }

    // MARK: The answers as the service has recorded them

    private static func recorded(_ name: String) throws -> Choices {
        let body = try Data(contentsOf: SignedSample.fixtures.appendingPathComponent("ability-access-layers-v1/\(name).reply.json"))
        return try ConfigurationClient.decode(FedManagementClient.decodeReply(body: body, method: FedOperation.abilityAccessChoices.rawValue))
    }

    /// What the phone sends after these taps is what the service has recorded as accepted.
    @Test(arguments: [
        ("grant-account", ["iCloud"]), ("grant-account-and-junk", ["iCloud", "iCloud · Junk"]), ("grant-one-box", ["Google · Inbox"]),
    ])
    func tapsBecomeTheRecordedPermission(_ file: String, taps: [String]) throws {
        let choices = try Self.recorded("choices"), section = try #require(choices.sections.first)
        var edit = ConfigurationAbilityEdit(choices: choices, picks: [:], newGrant: true)
        for tap in taps {
            let option = try #require(section.options.first { $0.within == nil ? $0.name == tap : $0.label == tap })
            edit.pick(option.id, in: section.key)
        }
        let request = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: SignedSample.fixtures
            .appendingPathComponent("ability-access-layers-v1/\(file).request.json"))) as? [String: Any])
        let params = try #require(request["params"] as? [String: Any])
        let digest = try #require(params["reach_digest"] as? String), picks = try #require(params["picks"] as? [String: [String]])
        #expect(edit.change == .turnOn(reachDigest: digest, picks: picks))
    }

    /// A permission from before the accounts had a row of their own stays what it was: two mailboxes, and neither account.
    @Test func anEarlierPermissionTicksNoAccount() throws {
        let choices = try Self.recorded("choices-earlier-grant"), section = try #require(choices.sections.first)
        let edit = ConfigurationAbilityEdit(choices: choices, picks: try #require(choices.picks))
        let rows = section.ticks.state(ticked: edit.picks[section.key, default: []]).rows
        let marks = Dictionary(uniqueKeysWithValues: zip(section.options.map(\.label), rows.map(\.mark)))
        #expect(marks["Google · Inbox"] == .on && marks["iCloud · Inbox"] == .on)
        #expect(section.options.filter { $0.within == nil }.compactMap { marks[$0.label] } == [.partly, .partly, .off])
        #expect(edit.picks == choices.picks)
    }

    /// An account with more mailboxes than the answer takes still has its row, and keeps the mailbox that was ticked.
    @Test func aCutListStaysWhole() throws {
        let cut = try Self.recorded("choices-cut"), section = try #require(cut.sections.first)
        let state = section.ticks.state(ticked: try #require(cut.picks?[section.key]))
        #expect(section.options.first?.more == 22 && state.rows.first?.mark == .partly && state.ticked.count == 1)
        let accounts = try #require(try Self.recorded("choices-no-visible-children").sections.first)
        #expect(accounts.options.count == 500 && accounts.options.allSatisfy { $0.within == nil && $0.more == 1 })
        let shown = try Self.show(Self.recorded("choices-cut"), ticked: state.ticked)
        #expect(shown.titles.first == "iCloud")
    }

    /// The full label names the account, so a list whose layers make no sense still says what each tick allows.
    @Test func layersThatMakeNoSenseShowEveryFullLabel() throws {
        let shown = try Self.show(Self.choices(broken: true))
        #expect(shown.table.numberOfRows(inSection: 0) == 8)
        #expect(shown.titles.first == "iCloud · all mailboxes except Junk, Spam and Trash")
    }

    @Test func thingsAreCountedInPlainEnglish() {
        #expect(["mailbox", "chat", "address", "calendar"].map(ConfigurationWords.plural) == ["mailboxes", "chats", "addresses", "calendars"])
    }
}
