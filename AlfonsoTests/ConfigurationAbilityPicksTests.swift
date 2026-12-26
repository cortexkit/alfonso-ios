import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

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
        let reply = try Self.choices("messages/choices")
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
        guard case let .turnOn(_, picks) = earlier else { Issue.record("Expected a grant"); return }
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
        guard case let .turnOn(_, picks) = peopleGrant else { Issue.record("Expected a grant"); return }
        let people = try #require(picks[section.key])
        var edit = ConfigurationAbilityEdit(choices: choices, picks: [:], newGrant: true)

        for person in people { edit.pick(person, in: section.key) }
        #expect(edit.change == peopleGrant)
        edit.pick(all.id, in: section.key)
        #expect(edit.picks[section.key] == [all.id])
        edit.pick(people[0], in: section.key)
        #expect(edit.picks[section.key] == [people[0]])
        edit.pick(people[0], in: section.key)
        #expect(edit.picks[section.key] == [])
    }

    @Test func aConflictingReplyCannotBecomeAGrant() throws {
        let conflict = try Self.grant("messages/exclusive_conflict")
        guard case let .turnOn(_, conflictingPicks) = conflict else { Issue.record("Expected a grant"); return }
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
        list.configure(picked: ["person-0"], enabled: true) { _ in }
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
            let base = ConfigurationAbilityPickList.rowHeight(plain, width: width, category: category)
            let withDetail = ConfigurationAbilityPickList.rowHeight(detailed, width: width, category: category)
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
