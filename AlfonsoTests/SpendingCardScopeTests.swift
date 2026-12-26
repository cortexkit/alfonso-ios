import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
@Suite struct SpendingCardScopeTests {
    @Test(arguments: ["alfonso", "overall"])
    func cingulateServesTheSameScopeTheTrackerFiled(_ limit: String) async throws {
        let name = limit == "alfonso" ? "card-consent-request" : "card-consent-request-overall"
        let filing = try object("budget-owner-v1.4", name)
        let params = try #require(filing["params"] as? [String: Any])
        let filed = try #require(SpendingCardScope(wire: params["scope"]))
        let reply = try object("consent-requester-astrocyte-v1", "\(limit)-limit-paired-get-reply")
        let payload = try #require(reply["result"] as? [String: Any])
        let client = Client(body: try JSONSerialization.data(withJSONObject: payload))
        let card = try #require(await client.elicitation(id: "el_1"))
        #expect(card.spendingScope == filed)
        #expect(card.spendingScope?.limit == limit)
        #expect(card.spendingScope?.agentID == "alfa")
        #expect(card.requirePresence)
        #expect(card.options.map(\.label) == ["Allow once", "Don't allow"])

        let names = BudgetNames()
        names.agents["alfa"] = .init(name: "ALF", creature: UIImage(systemName: "person.circle"))
        let first = try #require(card.spendingScope?.lines(names: names, directory: AgentCreatureDirectory()).first)
        #expect(first.title == "For ALF")
        if case .creature(let image) = first.mark { #expect(image === names.agents["alfa"]?.creature) }
        else { Issue.record("The ready creature should be used in the card") }
    }

    @Test func projectsAndSignInsUseNamesWithoutLeakingUnresolvedIDs() throws {
        let names = BudgetNames()
        let empty = AgentCreatureDirectory()
        names.agents["alfa"] = .init(name: "ALF", creature: nil)
        names.staffedProjects["private-project"] = .init(name: "CortexKit")
        let project = try #require(SpendingCardScope(wire: ["limit": "project", "agent_id": "alfa", "project_id": "private-project"]))
        let projectLines = project.lines(names: names, directory: empty)
        #expect(projectLines.map(\.title) == ["For ALF", "CortexKit"])
        if case .folder? = projectLines.last?.mark {} else { Issue.record("A project needs its folder mark") }

        let id = "apikey:openrouter:work"
        let signIn = try #require(SpendingCardScope(wire: ["limit": "sign_in", "credential_id": id, "agent_id": "unknown-id"]))
        #expect(signIn.lines(names: names, directory: empty).map(\.title) == ["OpenRouter"])
        names.signIns[id] = .init(provider: "openrouter", name: "OpenRouter", label: "work")
        let signInLines = signIn.lines(names: names, directory: empty)
        #expect(signInLines.map(\.title) == ["OpenRouter · work"])
        if case .provider("openrouter")? = signInLines.first?.mark {} else { Issue.record("Missing provider's mark") }

        let unknown = try #require(SpendingCardScope(wire: ["limit": "sign_in", "credential_id": "unknown-id"]))
        #expect(unknown.lines(names: names, directory: empty).isEmpty)
    }

    @Test func unrelatedConsentWithAIdenticalScopeDoesNotGetBudgetLines() throws {
        let reply = try object("consent-requester-astrocyte-v1", "alfonso-limit-paired-get-reply")
        var payload = try #require(reply["result"] as? [String: Any])
        payload["requesterLabel"] = "reserved:other"
        #expect(try ElicitationRecord(wire: payload).spendingScope == nil)
    }

    private let searchSet = "consent-requester-astrocyte-card-wait-v1"

    @Test func searchCardExplainsResumingAndClosesOnWithdrawal() async throws {
        let source = try object("budget-card-wait-v1", "search-card")
        let filing = try #require(source["filing"] as? NSDictionary)
        #expect(try object(searchSet, "filing-search") as NSDictionary == filing)
        let fields = try #require(filing["params"] as? [String: Any])
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        let card = try await SpendingMediaCardTests.pending(BudgetsTests.sample(searchSet, "search-phone-list-reply"),
                                                            client: client, store: store)
        #expect(card.isPending && card.requirePresence)
        #expect(card.spendingScope == SpendingCardScope(wire: fields["scope"]))
        #expect(card.spendingScope?.limit == "overall")
        #expect(!card.spendingMediaMarked)
        #expect(card.options.map(card.shownLabel) == ["Allow once", "Don't allow"])
        #expect(card.facts.map(\.value) == ["$1.00", "$0.00", "$2.00"])
        #expect(card.expiresAtMs == 86_410_000)
        #expect(ElicitationCardPresentation.defaultLine(card) == "The spend stays blocked while it exceeds the limit.")
        let prompt = try #require(fields["prompt"] as? String)
        #expect(prompt.hasSuffix("Allow once runs this search. If the agent has stopped waiting, it runs when the agent resumes it."))
        #expect(card.prompt == prompt)
        let header = ApprovalPrompt(card, traits: UITraitCollection())
        header.frame.size = header.sizeThatFits(CGSize(width: 280, height: CGFloat.greatestFiniteMagnitude))
        header.layoutIfNeeded()
        #expect(header.showsTitle)
        let column = try #require(header.subviews.first)
        let labels = column.subviews.compactMap { $0 as? UILabel }
        try #require(labels.map(\.text) == ["Spending limit reached", prompt])
        let explanation = labels[1]
        #expect(explanation.numberOfLines == 0)
        #expect(explanation.frame.maxY <= column.bounds.height)
        #expect(explanation.bounds.height >= explanation.sizeThatFits(column.bounds.size).height)

        for suffix in ["", "-withdrawn"] {
            let watch = try BudgetsTests.sample(searchSet, "search-phone-watch\(suffix)")
            let notice = try JSONDecoder().decode(ConsentWatchNotice.self, from: watch)
            #expect(notice.type == ConsentWatchNotice.changed)
            let item = try object(searchSet, "search-phone-watch\(suffix)")
            await client.enqueue(.consentGet, try BudgetsTests.sample(searchSet, "search-phone-get\(suffix)-reply"))
            let fetched = try #require(await client.elicitation(id: card.elicitationID))
            #expect(try ElicitationRecord(wire: #require(item["card"])) == fetched)
            if suffix.isEmpty {
                #expect(fetched == card)
            } else {
                #expect(!fetched.isPending && fetched.answeredChoiceID == nil)
                #expect(ElicitationCardPresentation.outcomeLine(fetched, local: .none) == "Withdrawn before you answered")
            }
        }
        #expect(await client.answers.isEmpty)
    }

    @Test func allowingOneSearchMatchesTheRecordedPhoneAnswer() async throws {
        // The answered recording has its own store and reuses the pending ID.
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt },
                                     consentAuthenticator: AcceptOperatorAuthentication())
        let card = try await SpendingMediaCardTests.pending(BudgetsTests.sample(searchSet, "search-phone-list-reply"),
                                                            client: client, store: store)
        let request = try object(searchSet, "search-answered-phone-answer-request")
        let params = try #require(request["params"] as? [String: String])
        #expect(params["userPresence"] == "verified")
        await client.enqueue(.consentAnswer, try BudgetsTests.sample(searchSet, "search-answered-phone-answer-reply"))
        await store.tap(try #require(card.option(id: "allow_once")), on: card)
        let calls = await client.answers
        try #require(calls.count == 1)
        #expect(calls[0].method == request["method"] as? String)
        let features = ElicitationWireKeys.paramClientFeatures
        #expect(calls[0].params[features] as? [String] == CingulateClientFeatures.declared)
        let otherFields = calls[0].params.filter { $0.key != features }
        #expect(otherFields as? [String: String] == params)
        await client.enqueue(.consentGet, try BudgetsTests.sample(searchSet, "search-answered-phone-get-reply"))
        let settled = try #require(await client.elicitation(id: card.elicitationID))
        #expect(settled.answeredChoiceID == "allow_once")
        #expect(store.localState(id: card.id) == .answeredHere)
        #expect(store.record(id: card.id) == settled)
    }

    private func object(_ set: String, _ file: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: BudgetsTests.sample(set, file)) as? [String: Any])
    }

    private struct Client: ManagementClient {
        let body: Data
        func call(method: String, params: [String: any Sendable]) async throws -> Data { body }
    }
}
