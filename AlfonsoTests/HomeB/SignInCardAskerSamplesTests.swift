import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What Approvals recorded for a card about a saved sign-in that names the
/// Fonso that met the missing permission. `SignInCardTests` covers the page.
@MainActor
struct SignInCardAskerSamplesTests {
    private typealias Samples = ServedSampleFolder
    private static let samples = Samples(name: "consent-sign-in-asked-by-v1",
                                         manifest: "efb167046d203aa1bea6ae2405920b4dbacf73fc3d1e7fd56b939f110629ed51")
    private static let cedar = "agent_5a3e000000000001", birch = "agent_5a3e000000000002", unnamed = "agent_5a3e000000000003"
    private let picture = UIImage()

    private func directory(_ id: String, _ name: String) -> AgentCreatureDirectory {
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: id, name: name, harness: "broca", session: "s", creature: picture)])
        return directory
    }

    @Test func theSamplesAreTheRecordedOnes() throws { try Self.samples.checkManifest() }

    @Test func theCardStandsWithTheFonsoThatAsks() async throws {
        let card = try Samples.card(watch: Self.samples.object("filed", ["watch_item"]))
        for app in ["phone", "paired_desktop", "local_desktop"] {
            #expect(try Samples.card(get: Self.samples.object("filed", ["apps", app, "get", "reply"])) == card, "\(app)")
            #expect(try Samples.cards(list: Self.samples.object("filed", ["apps", app, "list", "reply"])) == [card], "\(app)")
        }
        let asker = AskAsker.resolve(card, in: directory(Self.cedar, "Cedar"))
        #expect(asker.title == "Cedar asks" && asker.creature === picture)
        let phone = try ApprovalPageTestsHelpers.Phone(try #require(card.served?.json), fonsos: [Self.cedar: "Cedar"])
        #expect(shownWords(on: phone).contains("From Service Connections"))
        #expect(AgentPagePresentation.consent(card, belongsTo: Self.cedar) && !AgentPagePresentation.consent(card, belongsTo: Self.birch))
        #expect(card.signIn?.provider == "google-workspace" && card.isPending)
    }

    /// The label then is the module's name, so the picture and the name come
    /// from the id.
    @Test func aFonsoWithoutANameIsFoundByItsID() throws {
        let card = try Samples.card(get: Self.samples.object("no-name", ["apps", "phone", "get", "reply"]))
        #expect(card.subject.label == "Service Connections" && card.subject.headAgentID == Self.unnamed)
        let known = AskAsker.resolve(card, in: directory(Self.unnamed, "Juniper"))
        #expect(known.title == "Juniper asks" && known.creature === picture)
        let unknown = AskAsker.resolve(card, in: AgentCreatureDirectory())
        #expect(unknown.title == "Service Connections asks" && unknown.creature == nil)
    }

    /// Another Fonso meets the same missing permission, then several do.
    @Test func theOpenCardPassesFromOneFonsoToTheNext() async throws {
        let first = try Samples.card(watch: Self.samples.object("filed", ["watch_item"]))
        let steps = try #require(Self.samples.object("passed-on", [])["steps"] as? [[String: Any]])
        var last = first
        for (step, title) in zip(steps, ["Birch asks", "Service Connections asks"]) {
            let card = try Samples.card(watch: #require(step["watch_item"] as? [String: Any]))
            let get = try #require((step["phone_get"] as? [String: Any])?["reply"] as? [String: Any])
            #expect(try Samples.card(get: get) == card)
            #expect(card.id == first.id && !card.hasSameTerms(as: last) && card.prompt != last.prompt)
            let asker = AskAsker.resolve(card, in: directory(Self.birch, "Birch"))
            #expect(asker.title == title && (asker.creature === picture) == (title == "Birch asks"))
            last = card
        }
        let phone = try ApprovalPageTestsHelpers.Phone(last)
        #expect(steps.count == 2 && !shownWords(on: phone).contains { $0.hasPrefix("From ") })
    }

    private func shownWords(on phone: ApprovalPageTestsHelpers.Phone) -> [String] {
        phone.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        phone.view.layoutIfNeeded()
        return UIKitComparison.visibleTexts(in: phone.view)
    }
}
