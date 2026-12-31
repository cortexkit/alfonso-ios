import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct ApprovalGlanceTests {
    private let studio = "Studio"
    private let unreadable = "This version of Alfonso can’t read this request."

    @Test func recordedRowsShareThePageQuestionExceptWhereTheListHasLessToSay() throws {
        let samples = try RecordedApprovalCards.cards() + RecordedApprovalCards.cards(isSigned: true)
        try #require(samples.count >= 50)
        for sample in samples {
            let object = try sample.object()
            let vault = SignedSample.home(object)
            let page = try ElicitationReplyParser.page(from: ["records": [object]], vault: vault)
            let row = try #require(AgentPagePresentation.attentionApprovals(consents: page.records, unreadable: page.unreadable,
                directory: AgentCreatureDirectory(), computerNames: [studio], facts: [0: facts(vault: vault)]).only, "\(sample.name)")
            if object["kind"] as? String == "vault_recovery_passkey" {
                #expect(row.question == RecoveryPasskeyPhoneCard.title, "\(sample.name)")
                continue
            }
            let phone = try ApprovalPageTestsHelpers.Phone(sample.data, computer: studio, directory: AgentCreatureDirectory(), vault: vault)
            let words = try #require(phone.words, "\(sample.name)")
            let own = words.question ?? words.signed?.question
            let filed = [phone.page?.what?.title, phone.page?.what?.prompt].compactMap { $0 }.map { phone.view.draw($0).string }
            let headings = own.map { [phone.view.plain($0.title)] } ?? (filed.isEmpty ? [phone.view.plain(words.state?.title ?? words.head.title)] : filed)
            if headings.contains(row.question) { continue }
            #expect(isShorterOnPurpose(kind: object["kind"] as? String, row: row.question, page: headings),
                    "\(sample.name): bell: \(row.question), page: \(headings)")
        }
    }

    private func isShorterOnPurpose(kind: String?, row: String, page: [String]) -> Bool {
        let heading = page.first ?? ""
        switch kind {
        case "consent":
            if row == "Spending limit reached." { return heading == "Spending limit reached" || heading.hasPrefix("Allow ") }
            return (row.hasPrefix("Cost: $") || row.hasPrefix("Estimate: $")) && heading.contains(" wants to make ")
        case "flow_install":
            return row.hasPrefix("Install the automation “") && ["New flow", "Flow update", "New automation", "Automation update",
                "Approve Meadow Digest version 2", "Install morning summary", "Install daily-fetch"].contains(heading)
        case "config_plan": return row == "A change to CortexKit’s settings"
        case "grant": return row == unreadable && heading == "This request can only be declined."
        case "vault_recovery_transfer": return row == unreadable && heading == "This request can’t be read here, so it can’t be allowed."
        case "secret_use":
            if row == unreadable { return heading == "A Fonso wants to use a secret" }
            // A page may take more attribution from the card. The bell requires a known name for a signed id.
            let parts = row.components(separatedBy: " wants to ")
            guard parts.count == 2 else { return false }
            return (row.hasPrefix("Something on ") || row.hasPrefix("A Fonso this iPhone doesn’t know ")
                || row.hasPrefix("One of a Fonso’s workers ")) && heading.hasSuffix(" wants to \(parts[1])")
        default: return false
        }
    }

    @Test(arguments: ["local-desktop", "paired-desktop", "paired-phone"])
    func programRowsOnlyUseTheSignedFonsoID(_ route: String) throws {
        let file = SignedSample.fixtures.appendingPathComponent("secret-program-input-v1/routes.json")
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? SignedSample.Object)
        let card = try #require([route, "get", "reply", "result"].reduce(object as Any?) { ($0 as? SignedSample.Object)?[$1] } as? SignedSample.Object)
        let vault = try #require(SignedSample.home(card))
        let record = try ElicitationRecord(wire: card, vault: vault)
        let creature = UIImage()
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "agent-A", name: "Cedar", harness: "claude", session: "s", creature: creature)])
        let known = try row(record, facts(vault: vault, fonsos: ["agent-A": "Cedar"]), directory: directory)
        #expect(known.question == "Cedar wants to run restic on Studio")
        #expect(known.byline == "Cedar asks" && known.creature === creature && known.approvalQuestion == nil)
        // A Fonso that doesn't run, or whose status its computer can't report, keeps its name.
        let idle = AgentCreatureDirectory()
        idle.update([], others: [.init(agentID: "agent-A", name: "Cedar", creature: creature, tint: .neutral)])
        let named = try row(record, facts(vault: vault, fonsos: idle.namesByAgentID), directory: idle)
        #expect(named.question == known.question && named.byline == known.byline && named.creature === creature)
        var tampered = card
        tampered["requesterName"] = "Unsigned requester"
        tampered["title"] = "Unsigned heading"
        tampered["expiresAtMs"] = 1_900_000_000_000 as Int64
        let unknown = try row(ElicitationRecord(wire: tampered, vault: vault), facts(vault: vault))
        #expect(unknown.question == "A Fonso this iPhone doesn’t know wants to run restic on Studio")
        #expect(unknown.byline == "Approval needed" && unknown.creature == nil)
        #expect(known.approvalExpiry == 1_700_000_600_000 && known.approvalExpiry == unknown.approvalExpiry)
        // The page of the Fonso says the same, without the name and the time.
        let read = try ElicitationRecord(wire: tampered, vault: vault)
        let onPage = AgentPagePresentation.pageApprovals(consents: [read], unreadable: [], directory: AgentCreatureDirectory(), facts: [0: facts(vault: vault)])
        #expect(onPage[read.id]?.question == unknown.question && onPage[read.id]?.byline == nil && onPage[read.id]?.options == [])
    }

    @Test func unknownBrokenAndSettledRowsNeverBorrowAnUnprovedQuestion() throws {
        var wire = ConsentFixture.record()
        wire["kind"] = "future_approval"
        let unknown = try row(ElicitationRecord(wire: wire), facts())
        #expect(unknown.question == unreadable && unknown.approvalQuestion == nil)
        let broken = UnreadableElicitationRow(elicitationID: nil, headAgentID: nil, prompt: "Unproved prompt", reason: "broken",
                                             card: Data("{broken".utf8))
        let badRows = AgentPagePresentation.attentionApprovals(consents: [], unreadable: [broken],
            directory: AgentCreatureDirectory(), facts: [0: facts()])
        #expect(badRows.only?.question == unreadable && badRows.only?.opens == false)
        wire["kind"] = "grant"
        wire["grant"] = NSNull()
        let blocked = try ElicitationReplyParser.page(from: ["records": [wire]])
        let rows = AgentPagePresentation.attentionApprovals(consents: blocked.records, unreadable: blocked.unreadable,
                                                           directory: AgentCreatureDirectory(), facts: [0: facts()])
        #expect(rows.only?.question == unreadable && rows.only?.byline == "Approval needed")
        wire = ConsentFixture.record(state: "expired")
        wire["prompt"] = "Open the gate?"
        let settled = try ElicitationRecord(wire: wire)
        let after = try row(settled, facts())
        #expect(after.question == "Open the gate?" && after.approvalQuestion != nil)
        #expect(after.approvalExpiry == settled.expiresAtMs)
    }

    @Test func aChangeThatAComputerReportsNamesItOnce() throws {
        let sample = try #require(try RecordedApprovalCards.cards(isSigned: true).first { try $0.object()["kind"] as? String == "config_plan" })
        let object = try sample.object(), vault = SignedSample.home(object)
        let item = try row(ElicitationRecord(wire: object, vault: vault), facts(vault: vault, computer: "Workshop"), computers: [studio, "Workshop"])
        #expect(item.byline == "From Workshop")
    }

    @Test func cacheFollowsTheBytesNamesLanguageAndSecondComputer() throws {
        let cache = ApprovalGlanceCache()
        var wire = ConsentFixture.record()
        wire["prompt"] = "Open the gate?"
        wire["appliesTo"] = "every_computer"
        var record = try ElicitationRecord(wire: wire)
        record.computer = 1
        let original = try row(record, facts(computer: "Workshop", fonsos: ["agt_pine": "Pine"]), cache: cache, computers: [studio, "Workshop"])
        #expect(original.byline == "Pine asks · Asked on Workshop")
        #expect(original.question == "Open the gate?")
        let renamed = try row(record, facts(computer: "Laptop", fonsos: ["agt_pine": "Maple"]), cache: cache, computers: [studio, "Laptop"])
        #expect(renamed.byline == "Maple asks · Asked on Laptop")
        let french = try row(record, facts(computer: "Laptop", fonsos: ["agt_pine": "Maple"], language: "fr"), cache: cache, computers: [studio, "Laptop"])
        #expect(french.byline != renamed.byline && french.byline?.contains("Maple") == true && french.byline?.contains("Laptop") == true)
        #expect(french.question == renamed.question)
        wire["prompt"] = "Open the window?"
        record = try ElicitationRecord(wire: wire)
        record.computer = 1
        let replaced = try row(record, facts(computer: "Laptop", fonsos: ["agt_pine": "Maple"], language: "fr"), cache: cache, computers: [studio, "Laptop"])
        #expect(replaced.byline == french.byline && replaced.question == "Open the window?")
    }

    private func facts(vault: String? = nil, computer: String = "Studio", fonsos: [String: String] = [:], language: String = "en") -> ApprovalGlance.Facts {
        .init(names: .init(computer: computer, vaults: vault.map { [.init(id: $0, name: computer)] } ?? [],
                           computers: .init(thisComputer: .notKnown, thisVault: vault, ownNames: [],
                                            ownFonsos: fonsos.map { .init(agentID: $0.key, name: $0.value) })),
              app: .init(languages: [language], device: .iphone, check: .faceID, computers: ["studio": computer], fonsos: fonsos))
    }

    private func row(_ record: ElicitationRecord, _ facts: ApprovalGlance.Facts, directory: AgentCreatureDirectory = AgentCreatureDirectory(),
                     cache: ApprovalGlanceCache = ApprovalGlanceCache(), computers: [String] = ["Studio"]) throws -> AgentPagePresentation.NeedsYouItem {
        try #require(AgentPagePresentation.attentionApprovals(consents: [record], unreadable: [], directory: directory,
            computerNames: computers, facts: [record.computer: facts], cache: cache).only)
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
