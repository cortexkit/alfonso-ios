import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite struct SpendingCardScopeTests {
    @Test func namesDrawWithTheRequestedMark() throws {
        let view = try #require(SpendingCardScope.view([
            .init(title: "For ALE", mark: .creature(UIImage(systemName: "person.circle"))),
            .init(title: "CortexKit", mark: .folder),
            .init(title: "OpenRouter · work", mark: .provider("openrouter")),
        ]))
        view.frame = .init(x: 0, y: 0, width: 320, height: view.sizeThatFits(.init(width: 320, height: CGFloat.greatestFiniteMagnitude)).height)
        view.layoutIfNeeded()
        func views(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(views) }
        let descendants = views(view)
        #expect(descendants.compactMap { ($0 as? UILabel)?.text } == ["For ALE", "CortexKit", "OpenRouter · work"])
        #expect(descendants.contains { $0 is ProviderLogoView && !$0.frame.isEmpty })
        #expect(descendants.compactMap { $0 as? AskPageLine }.count == 3)
    }

    @Test func unrelatedConsentWithAIdenticalScopeDoesNotGetBudgetLines() throws {
        let reply = try object("consent-requester-astrocyte-v1", "alfonso-limit-paired-get-reply")
        var payload = try #require(reply["result"] as? [String: Any])
        payload["requesterLabel"] = "reserved:other"
        let phone = try ApprovalPageTestsHelpers.Phone(ElicitationRecord(wire: payload))
        try #require(phone.page?.what != nil)
        #expect(phone.page?.what?.spending == nil)
    }

    private let searchSet = "consent-requester-astrocyte-card-wait-v1"

    @Test func searchCardExplainsResumingAndClosesOnWithdrawal() async throws {
        let source = try object("budget-card-wait-v1", "search-card")
        let filing = try #require(source["filing"] as? NSDictionary)
        #expect(try object(searchSet, "filing-search") as NSDictionary == filing)
        let fields = try #require(filing["params"] as? [String: Any])
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTestsHelpers.filedAt })
        let card = try await SpendingMediaCardTestsHelpers.pending(BudgetsTestsHelpers.sample(searchSet, "search-phone-list-reply"),
                                                            client: client, store: store)
        #expect(card.isPending && card.requirePresence)
        #expect((fields["scope"] as? [String: Any])?["limit"] as? String == "overall")
        #expect(!card.spendingMediaMarked)
        #expect(card.options.map(card.shownLabel) == ["Allow once", "Don't allow"])
        #expect(card.facts.map(\.value) == ["$1.00", "$0.00", "$2.00"])
        #expect(card.expiresAtMs == 86_410_000)
        let prompt = try #require(fields["prompt"] as? String)
        #expect(prompt.hasSuffix("Allow once runs this search. If the agent has stopped waiting, it runs when the agent resumes it."))
        #expect(card.prompt == prompt)
        let phone = try ApprovalPageTestsHelpers.Phone(card, at: 10_000)
        let view = try #require(phone.view)
        view.frame = .init(x: 0, y: 0, width: 280, height: 900)
        view.layoutIfNeeded()
        func labels(_ root: UIView) -> [UILabel] { ((root as? UILabel).map { [$0] } ?? []) + root.subviews.flatMap(labels) }
        let drawn = labels(view)
        try #require(drawn.contains { $0.text == "Spending limit reached" })
        let explanation = try #require(drawn.first { $0.text == prompt })
        #expect(explanation.numberOfLines == 0)
        #expect(explanation.bounds.height >= explanation.sizeThatFits(.init(width: explanation.bounds.width, height: .greatestFiniteMagnitude)).height)

        for suffix in ["", "-withdrawn"] {
            let watch = try BudgetsTestsHelpers.sample(searchSet, "search-phone-watch\(suffix)")
            let notice = try JSONDecoder().decode(ConsentWatchNotice.self, from: watch)
            #expect(notice.type == ConsentWatchNotice.changed)
            let item = try object(searchSet, "search-phone-watch\(suffix)")
            await client.enqueue(.consentGet, try BudgetsTestsHelpers.sample(searchSet, "search-phone-get\(suffix)-reply"))
            let fetched = try #require(await client.elicitation(id: card.elicitationID))
            #expect(try ElicitationRecord(wire: #require(item["card"])) == fetched)
            if suffix.isEmpty {
                #expect(fetched == card)
            } else {
                #expect(!fetched.isPending && fetched.answeredChoiceID == nil)
                phone.tell(.came(.init(computer: "studio", card: try #require(fetched.served?.json), age: phone.age)))
                guard case let .settled(settled)? = phone.page?.state, case .withdrawn = settled.how else {
                    Issue.record("The shared page did not show the withdrawal")
                    return
                }
            }
        }
        #expect(await client.answers.isEmpty)
    }

    @Test func allowingOneSearchMatchesTheRecordedPhoneAnswer() async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTestsHelpers.filedAt })
        let card = try await SpendingMediaCardTestsHelpers.pending(BudgetsTestsHelpers.sample(searchSet, "search-phone-list-reply"),
                                                            client: client, store: store)
        let request = try object(searchSet, "search-answered-phone-answer-request")
        let params = try #require(request["params"] as? [String: String])
        #expect(params["userPresence"] == "verified")
        let phone = try ApprovalPageTestsHelpers.Phone(card, at: 10_000)
        phone.advance(1_000)
        try phone.tap("allow_once")
        guard case let .check(number, _)? = phone.asked.last else {
            Issue.record("The approval did not ask for the device owner's check")
            return
        }
        #expect(phone.asked.allSatisfy { if case .answer = $0 { false } else { true } })
        phone.tell(.checked(number: number, end: .verified, at: phone.now.steady))
        let calls: [(UInt64, ApprovalPageTestsHelpers.Rules.Call)] = phone.asked.compactMap { action in
            if case let .answer(number, call, _, _, _, _) = action { return (number, call) }
            return nil
        }
        let (answer, call) = try #require(calls.first)
        try #require(calls.count == 1)
        #expect(call.operation == request["method"] as? String)
        let actual = try #require(JSONSerialization.jsonObject(with: Data(call.params.utf8)) as? [String: Any])
        let features = ElicitationWireKeys.paramClientFeatures
        #expect((actual[features] as? [String])?.contains(ElicitationWireKeys.featureServedTime) == true)
        let otherFields = actual.filter { $0.key != features }
        #expect(otherFields as? [String: String] == params)
        let reply = try #require(object(searchSet, "search-answered-phone-answer-reply")["result"])
        phone.tell(.answered(number: answer, end: .answered(body: try JSONSerialization.data(withJSONObject: reply), age: phone.age)))
        guard case .settled? = phone.page?.state else {
            Issue.record("The recorded answer did not settle the shared page")
            return
        }
        await client.enqueue(.consentGet, try BudgetsTestsHelpers.sample(searchSet, "search-answered-phone-get-reply"))
        let settled = try #require(await client.elicitation(id: card.elicitationID))
        #expect(settled.answeredChoiceID == "allow_once")
    }

    private func object(_ set: String, _ file: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: BudgetsTestsHelpers.sample(set, file)) as? [String: Any])
    }

}
