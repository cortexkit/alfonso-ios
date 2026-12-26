import SignedKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct GrantPageRouteTests {
    private typealias Object = [String: Any]
    private let fixtureTime = Date(timeIntervalSince1970: 1_800_000_001)

    @Test(arguments: ["approve", "decline"])
    func aQueuedPermissionTapSurvivesOnlyACallerWaitChange(_ choice: String) async throws {
        let sample = try vector("v2-use-one-repository-paired-desktop-\(choice)")
        let pending = try result(reply("operator_get_pending", in: sample))
        for changeExpiry in [true, false] {
            let h = try await ConfigPlanCardTests.harness()
            h.clock.date = fixtureTime
            let shown = try ConfigPlanCardTests.show(pending, in: h)
            try #require(shown.permissionCard != nil && h.store.canAnswer(shown))
            var updated = pending
            updated["blockUntilMs"] = 1_800_000_010_000 as Int64
            if changeExpiry { updated["expiresAtMs"] = 1_800_000_030_000 as Int64 }
            let next = try ElicitationRecord(wire: updated)
            try #require(next.id == shown.id && next != shown && next.permissionCard != nil)
            for _ in 0..<2 { await h.client.script(.consentGet, try body(["result": updated])) }
            await h.client.script(.consentAnswer, try body(reply("answer", in: sample)))

            // The button captured `shown`. A list refresh wins the main actor
            // before the task that calls the store gets its first turn.
            h.store.apply(page: ElicitationListPage(records: [next], unreadable: []))
            try #require(h.store.records[shown.id] == next && h.store.canAnswer(next))
            if choice == "approve" { await h.store.approveGrant(shown) }
            else { await h.store.declineGrant(shown) }

            let writes = await h.client.calls(.consentAnswer)
            if changeExpiry {
                #expect(writes.isEmpty)
                #expect(await h.client.calls(.consentGet).isEmpty)
                #expect(h.maker.signatures == 0)
                #expect(h.store.records[shown.id] == next)
            } else {
                try #require(writes.count == 1)
                #expect(writes[0]["choiceId"] as? String == choice)
                #expect(h.maker.signatures == (choice == "approve" ? 1 : 0))
                #expect(h.store.localState(id: shown.id) == .answeredHere)
            }
        }
    }

    @Test func ordinaryPermissionCanBeApprovedFromTheMountedPageWithTheRegisteredKey() async throws {
        let sample = try vector("v1-main-paired-desktop-approve")
        let read = try reply("operator_get_pending", in: sample)
        let harness = try await ConfigPlanCardTests.harness()
        harness.clock.date = fixtureTime
        let record = try ConfigPlanCardTests.show(result(read), in: harness)
        let asked = try #require(record.permissionCard)
        try #require(harness.store.configPlanRegistration(record) != nil)
        let keysBefore = harness.maker.keysMade
        // Opening the page reads once; signing checks the displayed card before and after the owner check.
        for _ in 0..<3 { await harness.client.script(.consentGet, try body(read)) }
        await harness.client.script(.consentAnswer, try body(reply("answer", in: sample)))

        var didOpen = false
        let page = ElicitationScreen(elicitationID: record.id, store: harness.store, clock: { harness.clock.date }, sleep: { delay in
            didOpen = true
            try? await Task.sleep(for: delay)
        })
        try await AppearanceProbe.withWindow(in: windowScene(), make: { page }) { window, _ in
            try await readTestProgress("The permission page did not finish its opening read") { didOpen }
            let card = try grantBody(in: page)
            try #require(card.record == record)
            let allow = try control(in: card, matching: { $0 == "Verify it’s you to approve" })
            try bringIntoViewAndRequireHit(allow, in: window)
            allow.sendActions(for: .touchUpInside)

            try await readTestProgress("The page did not show the recorded approval") {
                harness.store.localState(id: record.id) == .answeredHere && card.record.answeredChoiceID == "approve"
            }
            #expect(ElicitationScreen.isFinal(card.record))
            #expect(card.record.execution == nil)
            #expect(descendants(of: card, as: UIControl.self).map(\.accessibilityLabel) == ["Details"])

            let writes = await harness.client.calls(.consentAnswer)
            try #require(writes.count == 1)
            let sent = writes[0]
            #expect(Set(sent.keys) == ["elicitationId", "choiceId", "clientFeatures", "grantSignature"])
            #expect(sent["elicitationId"] as? String == record.elicitationID)
            #expect(sent["choiceId"] as? String == "approve")
            #expect(sent["clientFeatures"] as? [String] == ConsentFixture.answerFeatures(GrantAnswer.features))
            let proof = try #require(sent["grantSignature"] as? [String: String])
            #expect(Set(proof.keys) == ["signer", "signature_b64url"])
            let publicKey = try SecretSoftwareSigner(seed: harness.maker.seed).publicKeyX963()
            let fingerprint = ConfigConsentKeyStore.fingerprint(publicKey: publicKey)
            #expect(proof["signer"] == fingerprint)
            let signature = try #require(proof["signature_b64url"].flatMap(Base64URL.decode))
            let nowMs = Int64(fixtureTime.timeIntervalSince1970 * 1_000)
            let signedBytes = try #require(asked.prepare(PermissionCard.approve, key: fingerprint, nowMs: nowMs, clock: .phone)).bytes
            #expect(SecretSignature.isValid(signature, for: signedBytes, publicKey: publicKey))
            #expect(harness.maker.signatures == 1)
            #expect(harness.maker.keysMade == keysBefore)
            #expect(await harness.client.calls(.consentKeyRegister).isEmpty)
        }
    }

    @Test func openingTheSecondBellRowDeclinesOnlyThatComputersCardAfterTheFirstUpdates() async throws {
        let sample = try vector("v1-main-paired-desktop-decline")
        let read = try reply("operator_get_pending", in: sample)
        let secondWire = try result(read)
        var firstWire = secondWire
        firstWire["createdAtMs"] = 1_799_999_999_000
        let first = try ElicitationRecord(wire: firstWire)
        var second = try ElicitationRecord(wire: secondWire)
        second.computer = 1
        try #require(first.elicitationID == second.elicitationID && first.id != second.id)
        try #require(first.permissionCard != nil && second.permissionCard != nil)

        let firstClient = ConfigConsentClient()
        let secondClient = ConfigConsentClient(computerID: String(repeating: "02", count: 32))
        let (registry, maker) = try ConfigConsentKeyTests.registry()
        let now = fixtureTime
        let store = ElicitationStore(clients: [firstClient, secondClient], now: { now }, configConsent: registry)
        store.apply(page: ElicitationListPage(records: [first, second], unreadable: []))
        await secondClient.script(.consentGet, try body(read))
        await secondClient.script(.consentAnswer, try body(reply("answer", in: sample)))

        let domain = "GrantPageRouteTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = AttentionModel(defaults: defaults)
        let names = ["Study", "Travel"]
        model.tab = .approvals
        model.approvals = AgentPagePresentation.attentionApprovals(consents: store.pending, unreadable: [], computerNames: names)
        try #require(model.shownApprovals.map(\.source) == [.consent(cardKey: first.id), .consent(cardKey: second.id)])
        let nav = UINavigationController()
        nav.setNavigationBarHidden(true, animated: false)
        let clock = AttentionClock(now: { now }, sleep: { try await Task.sleep(for: $0) })
        var didOpen = false
        // Keep the bell's rows and route mapper. The test host replaces the sheet's AppEnvironment
        // wiring so the destination can use two simulated clients and an isolated key registry.
        let list = AttentionListController(model: model, clock: clock, open: { [weak nav] item in
            guard case let .elicitation(route)? = AttentionRoute(item) else { return }
            let page = ElicitationScreen(elicitationID: route.elicitationID, store: store,
                verifiedComputerID: route.verifiedComputerID, computerNames: names, clock: { now }, underSheetHandle: true,
                sleep: { delay in
                    didOpen = true
                    try? await Task.sleep(for: delay)
                })
            nav?.pushViewController(page, animated: false)
        }, openAgent: { _ in })
        nav.setViewControllers([list], animated: false)

        try await AppearanceProbe.withWindow(in: windowScene(), make: { nav }) { window, _ in
            let rows = descendants(of: list.view, as: NeedsYouNoteView.self).sorted {
                $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY
            }
            try #require(rows.count == 2)
            try bringIntoViewAndRequireHit(rows[1], in: window)
            rows[1].sendActions(for: .touchUpInside)

            let page = try #require(nav.topViewController as? ElicitationScreen)
            #expect(page.elicitationID == second.id)
            try await readTestProgress("The bell destination did not finish its opening read") { didOpen }
            let card = try grantBody(in: page)
            try #require(card.record == second)
            #expect(await firstClient.calls(.consentGet).isEmpty)
            #expect(await secondClient.calls(.consentGet).map { $0["elicitationId"] as? String } == [second.elicitationID])

            // A newer detail read changes the first computer's terms without touching the displayed card.
            let update = try reply("get", in: vector("keep-existing-37-rows"))
            await firstClient.script(.consentGet, try body(update))
            let updatedFirst = try #require(await store.loadRecord(id: first.id))
            try #require(updatedFirst.id == first.id && updatedFirst.permissionCard?.rows.count == 37)
            try #require(updatedFirst.isPending && updatedFirst != first)
            try #require(card.record == second)

            let decline = try control(in: card, matching: { $0 == "Decline" })
            try bringIntoViewAndRequireHit(decline, in: window)
            decline.sendActions(for: .touchUpInside)
            try await readTestProgress("The bell destination did not show the recorded decline") {
                store.localState(id: second.id) == .answeredHere && card.record.answeredChoiceID == "decline"
            }
            #expect(card.record.id == second.id && ElicitationScreen.isFinal(card.record))
            #expect(store.records[first.id] == updatedFirst && store.localState(id: first.id) == .none)
            #expect(store.pending.map(\.id) == [first.id])
            #expect(await firstClient.calls(.consentAnswer).isEmpty)
            let writes = await secondClient.calls(.consentAnswer)
            try #require(writes.count == 1)
            #expect(sameJSON(writes[0], ["elicitationId": second.elicitationID, "choiceId": "decline",
                                        "clientFeatures": ConsentFixture.answerFeatures(GrantAnswer.features)] as Object))
            #expect(maker.signatures == 0)
        }
    }

    @Test func groupedPermissionActionsAreReachableInTheTabletPageAtTheLargestTextSize() async throws {
        let sample = try vector("keep-existing-37-rows")
        let read = try reply("get", in: sample)
        let harness = try await ConfigPlanCardTests.harness()
        harness.clock.date = fixtureTime
        let record = try ConfigPlanCardTests.show(result(read), in: harness)
        await harness.client.script(.consentGet, try body(read))
        let page = ElicitationScreen(elicitationID: record.id, store: harness.store, clock: { harness.clock.date })
        let scene = try windowScene()
        let previous = try #require(scene.keyWindow)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous.makeKey() }
        let size = CGSize(width: 1180, height: 820)
        let category = UIContentSizeCategory.accessibilityExtraExtraExtraLarge
        window.frame = CGRect(origin: .zero, size: size)
        window.traitOverrides.preferredContentSizeCategory = category
        window.traitOverrides.horizontalSizeClass = .regular
        window.traitOverrides.verticalSizeClass = .regular
        try await AppearanceProbe().show(page, in: window)

        try #require(page.view.bounds.size == size)
        let card = try grantBody(in: page)
        try #require(card.traitCollection.preferredContentSizeCategory == category)
        let views = descendants(of: card, as: UIView.self)
        let rows = views.compactMap(\.accessibilityIdentifier).filter { $0.hasPrefix("grantReview.permission.") }
        #expect(rows == (1...37).map { "grantReview.permission.\($0)/37" })
        let scroll = try #require(descendants(of: card, as: UIScrollView.self).first { $0.accessibilityIdentifier == "grantReview.body" })
        let last = try #require(views.first { $0.accessibilityIdentifier == "grantReview.permission.37/37" })
        // Ask for space around the row so the last pixel isn't rounded to
        // the far side of the viewport when UIKit aligns the scroll offset.
        let target = last.convert(last.bounds, to: scroll).insetBy(dx: 0, dy: -1)
        scroll.scrollRectToVisible(target, animated: false)
        window.layoutIfNeeded()
        #expect(scroll.contentOffset.y > 0)
        #expect(scroll.bounds.contains(last.convert(last.bounds, to: scroll)))
        for label in ["Keep all 37 permissions", "Decline"] {
            let button = try control(in: card, matching: { $0.hasPrefix(label) })
            try bringIntoViewAndRequireHit(button, in: window)
        }
        #expect(await harness.client.calls(.consentAnswer).isEmpty)
    }

    private func vector(_ name: String) throws -> Object {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/grant-card-v2.3/cases.json")
        let fixture = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object)
        let cases = try #require(fixture["cases"] as? [Object])
        return try #require(cases.first { $0["case"] as? String == name })
    }

    private func reply(_ operation: String, in sample: Object) throws -> Object {
        let exchange = try #require(sample[operation] as? Object)
        return try #require(exchange["reply"] as? Object)
    }

    private func result(_ reply: Object) throws -> Object {
        try #require(reply["result"] as? Object)
    }

    private func body(_ value: Object) throws -> ConfigConsentClient.Reply {
        .body(try JSONSerialization.data(withJSONObject: value))
    }

    private func windowScene() throws -> UIWindowScene {
        try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    }

    private func descendants<T: UIView>(of root: UIView, as type: T.Type) -> [T] {
        root.subviews.flatMap { view in ((view as? T).map { [$0] } ?? []) + descendants(of: view, as: type) }
    }

    private func grantBody(in page: ElicitationScreen) throws -> GrantCardBody {
        try #require(descendants(of: page.view, as: GrantCardBody.self).first)
    }

    private func control(in root: UIView, matching label: (String) -> Bool) throws -> UIControl {
        let matches = descendants(of: root, as: UIControl.self).filter { $0.accessibilityLabel.map(label) == true }
        try #require(matches.count == 1)
        return matches[0]
    }

    private func bringIntoViewAndRequireHit(_ control: UIControl, in window: UIWindow) throws {
        window.layoutIfNeeded()
        var ancestor = control.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView {
                scroll.scrollRectToVisible(control.convert(control.bounds, to: scroll), animated: false)
                window.layoutIfNeeded()
            }
            ancestor = view.superview
        }
        try #require(control.window === window && control.isEnabled && !control.bounds.isEmpty)
        try #require(window.bounds.contains(control.convert(control.bounds, to: window)))
        let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        let hit = window.hitTest(center, with: nil)
        try #require(hit === control || hit?.isDescendant(of: control) == true, "\(control.accessibilityLabel ?? "Control") is not reachable")
    }
}
