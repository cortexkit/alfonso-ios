import CryptoKit
import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// These are transport examples only. Replaying a recorded signature checks
/// the answer fields without accepting the sample issuer or using a device key.
@MainActor
struct GrantAnswerRoutingTests: AsyncPredicateTestWaits {
    private typealias Object = [String: Any]

    private func recording(_ version: String) throws -> Object {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/grant-card-\(version)/cases.json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? Object)
    }

    private func phone(_ name: String = "use-one-repository", version: String = "v2.3") throws -> Object {
        let cases = try #require(try recording(version)["cases"] as? [Object])
        return try #require(cases.first { $0["case"] as? String == name })
    }

    private func pending(_ sample: Object) throws -> Object {
        let get = try #require(sample["get"] as? Object)
        let reply = try #require(get["reply"] as? Object)
        return try #require(reply["result"] as? Object)
    }

    private func body(_ value: Any) throws -> ConfigConsentClient.Reply {
        .body(try JSONSerialization.data(withJSONObject: value))
    }

    private func setup(_ wire: Object, registered: Bool = true) async throws -> (ConfigPlanCardTests.Harness, ElicitationRecord) {
        let harness = try await ConfigPlanCardTests.harness(registered: registered)
        harness.clock.date = Date(timeIntervalSince1970: 1_800_000_001)
        let record = try ConfigPlanCardTests.show(wire, in: harness)
        try #require(harness.store.canAnswer(record))
        return (harness, record)
    }

    private func controls(_ root: UIView) -> [AskPageButton] {
        root.subviews.flatMap { view in
            if let button = view as? AskPageButton { return [button] }
            return controls(view)
        }
    }

    @Test func bellAndApprovalUseTheSameVerifiedPermissionWithoutWaitingForAnExecutionReport() async throws {
        let sample = try phone("use-mixed")
        var wire = try pending(sample)
        wire["title"] = "Not the title"
        wire["prompt"] = "Not the question"
        let (h, record) = try await setup(wire)
        let summary = ElicitationScreen.attentionSummary(record, directory: .shared,
            members: h.store.secretVaultMembers, computerNames: ["Studio", "Laptop"])
        #expect(summary.asker == "Service Connections asks")
        let rows = try #require(record.permissionCard).rows
        try #require(rows.count > 1)
        #expect(summary.title == "Allow this access? \(rows.count) permissions.")
        #expect(summary.question == nil && summary.expiresAtMs == record.expiresAtMs)
        let read = try body(["result": wire])
        // The page reads once when it opens. The store reads again before
        // and after the test signer signs the approval.
        for _ in 0..<3 { await h.client.script(.consentGet, read) }
        let approval = try #require(sample["approve"] as? Object)
        let reply = try #require(approval["reply"])
        await h.client.script(.consentAnswer, try body(reply))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let page = ElicitationScreen(elicitationID: record.id, store: h.store, clock: { h.clock.date })
        try await AppearanceProbe.withWindow(in: scene, make: { page }) { _, _ in
            try await readTestProgress { await h.client.calls(.consentGet).count == 1 }
            let card = try #require(page.view.subviews.compactMap { $0 as? GrantCardBody }.first)
            let buttons = controls(card)
            let approve = try #require(buttons.first { $0.accessibilityLabel?.hasPrefix("Verify it’s you to approve") == true })
            let decline = try #require(buttons.first { $0.accessibilityLabel == "Decline" })
            approve.sendActions(for: .touchUpInside)
            decline.sendActions(for: .touchUpInside)
            approve.sendActions(for: .touchUpInside)
            try await readTestProgress { h.store.localState(id: record.id) == .answeredHere && !card.record.isPending }
            #expect(ElicitationScreen.isFinal(card.record))
            #expect(card.record.execution == nil)
            // The grant is complete but the person can still inspect its details.
            #expect(controls(card).map(\.accessibilityLabel) == ["Details"])
            #expect(h.maker.signatures == 1)
            #expect(await h.client.calls(.consentAnswer).count == 1)
            #expect(await h.client.calls(.consentKeyRegister).isEmpty)
        }
    }

    @Test(arguments: ["unregistered", "unreadable"])
    func aPermissionWithoutAUsableKeyOrReviewOffersOnlyDecline(_ reason: String) async throws {
        let wire = try pending(phone(version: reason == "unreadable" ? "v2.1" : "v2.3"))
        let (h, record) = try await setup(wire, registered: reason != "unregistered")
        #expect((record.permissionCard == nil) == (reason == "unreadable"))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let page = ElicitationScreen(elicitationID: record.id, store: h.store, clock: { h.clock.date })
        try await AppearanceProbe.withWindow(in: scene, make: { page }) { _, _ in
            let card = try #require(page.view.subviews.compactMap { $0 as? GrantCardBody }.first)
            let labels = reason == "unreadable" ? ["Decline"] : ["Decline", "Details"]
            #expect(controls(card).map { $0.accessibilityLabel ?? "" }.sorted() == labels)
            let retained = try #require(controls(card).first { $0.accessibilityLabel == "Decline" })
            page.setSceneState(.background)
            page.setSceneState(.foregroundActive)
            retained.sendActions(for: .touchUpInside)
            let current = try #require(controls(card).first { $0.accessibilityLabel == "Decline" })
            #expect(current !== retained)
            #expect(current.accessibilityLabel == "Decline")
            current.sendActions(for: .touchUpInside)
            try await readTestProgress { await h.client.calls(.consentAnswer).count == 1 }
            let sent = await h.client.calls(.consentAnswer)
            #expect(sent.first?["choiceId"] as? String == "decline")
            #expect(sent.first?["grantSignature"] == nil)
            #expect(h.maker.signatures == 0)
            #expect(await h.client.calls(.consentKeyRegister).isEmpty)
        }
    }

    @Test(arguments: ["background", "leave"])
    func leavingTheReviewStopsAQueuedPermissionDecline(_ transition: String) async throws {
        let wire = try pending(phone())
        let data = try JSONSerialization.data(withJSONObject: wire)
        let client = GatedCardComputer(cards: [data])
        await client.queueGet(.bytes(data))
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_800_000_001) })
        try #require(await store.refresh())
        let record = try #require(store.pending.first)
        await client.hold(.consentAnswer)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let page = ElicitationScreen(elicitationID: record.id, store: store)
        try await AppearanceProbe.withWindow(in: scene, make: { page }) { window, _ in
            let card = try #require(page.view.subviews.compactMap { $0 as? GrantCardBody }.first)
            let decline = try #require(controls(card).first { $0.accessibilityLabel == "Decline" })
            decline.sendActions(for: .touchUpInside)
            let held = await eventually { await client.held(.consentAnswer) == 1 }
            if transition == "background" { page.setSceneState(.background) }
            else {
                page.beginAppearanceTransition(false, animated: false)
                page.endAppearanceTransition()
            }
            #expect(page.view.window === window && controls(card).isEmpty)
            await client.open(.consentAnswer)
            try #require(held)
            try await readTestProgress { store.submittingID == nil }
            #expect(await client.vetoes == 1)
            #expect(await client.answers.isEmpty)
        }
    }

    @Test func noGenericButtonCanAnswerAPermissionReview() async throws {
        let wire = try pending(phone())
        for id in ["approve", "decline"] {
            let (h, record) = try await setup(wire)
            let option = try #require(record.option(id: id))
            await h.store.tap(option, on: record)
            #expect(!h.store.isArmed(choiceID: id, cardKey: record.id))
            await h.store.tap(option, on: record)
            #expect(await h.client.calls(.consentAnswer).isEmpty)
            #expect(h.maker.signatures == 0)
        }
    }

    @Test(arguments: ["use-one-repository", "use-mixed", "keep-existing-37-rows"])
    func theRegisteredConsentKeySignsOnlyTheDisplayedPermission(_ name: String) async throws {
        let sample = try phone(name)
        let wire = try pending(sample)
        let (h, record) = try await setup(wire)
        let nested = try #require(wire["grant"] as? Object)
        let approved = try #require(sample["approve"] as? Object)
        let signedRecord = try #require(SignedPermission.Served(nested)).record
        let priorKeys = h.maker.keysMade
        let reread = try body(["result": wire])
        await h.client.script(.consentGet, reread)
        await h.client.script(.consentGet, reread)
        await h.client.script(.consentAnswer, try body(#require(approved["reply"])))
        await h.store.approveGrant(record)
        #expect(h.maker.signatures == 1)
        #expect(h.maker.keysMade == priorKeys)
        #expect(await h.client.calls(.consentKeyRegister).isEmpty)
        #expect(await h.client.calls(.consentGet).count == 2)
        let calls = await h.client.calls(.consentAnswer)
        try #require(calls.count == 1)
        let sent = calls[0]
        #expect(Set(sent.keys) == ["choiceId", "clientFeatures", "elicitationId", "grantSignature"])
        #expect(sent["clientFeatures"] as? [String] == ConsentFixture.answerFeatures(GrantAnswer.features))
        #expect(sent["choiceId"] as? String == "approve")
        #expect(sent["elicitationId"] as? String == record.elicitationID)
        let proof = try #require(sent["grantSignature"] as? [String: String])
        #expect(Set(proof.keys) == ["signer", "signature_b64url"])
        let signer = try #require(proof["signer"])
        let key = try SecretSoftwareSigner(seed: h.maker.seed).publicKeyX963()
        #expect(signer == ConfigConsentKeyStore.fingerprint(publicKey: key))
        let bytes = try #require(SecretCanonicalJSON.encode([
            "kind": "fleet-signature/v1", "record_digest": Hex.lowercase(Data(SHA256.hash(data: signedRecord))),
            "signer": ["key": "device", "fingerprint": signer],
        ] as Object))
        let signature = try #require(proof["signature_b64url"].flatMap(Base64URL.decode))
        #expect(SecretSignature.isValid(signature, for: bytes, publicKey: key))
        #expect(!SecretSignature.isValid(signature, for: signedRecord, publicKey: key))
        #expect(h.store.localState(id: record.id) == .answeredHere)
    }

    @Test func aDifferentRequestWithTheSameIDCannotUseTheDisplayedApproval() async throws {
        let first = try pending(phone())
        let second = try pending(phone("keep-existing-37-rows"))
        try #require(first["elicitationId"] as? String == second["elicitationId"] as? String)
        for beforeUnlock in [true, false] {
            let (h, record) = try await setup(first)
            if !beforeUnlock { await h.client.script(.consentGet, try body(["result": first])) }
            await h.client.script(.consentGet, try body(["result": second]))
            await h.store.approveGrant(record)
            #expect(h.maker.signatures == (beforeUnlock ? 0 : 1))
            #expect(await h.client.calls(.consentAnswer).isEmpty)
            #expect(h.store.records[record.id]?.permissionCard != nil)
            #expect(h.store.records[record.id]?.permissionCard != record.permissionCard)
        }
    }

    @Test func permissionApprovalNeedsAPairedRegisteredKeyAndSuccessfulOwnerCheck() async throws {
        let wire = try pending(phone())
        for registered in [true, false] {
            let (h, record) = try await setup(wire, registered: registered)
            h.maker.signingRefusal = .authenticationRefused
            await h.client.script(.consentGet, try body(["result": wire]))
            await h.store.approveGrant(record)
            #expect(await h.client.calls(.consentGet).count == (registered ? 1 : 0))
            #expect(await h.client.calls(.consentKeyRegister).isEmpty)
            #expect(h.maker.signatures == 0)
            #expect(await h.client.calls(.consentAnswer).isEmpty)
            #expect(h.store.canAnswer(record))
        }
    }

    @Test func aGrantWithAContradictoryFilerCanOnlyBeDeclined() async throws {
        let wire = try pending(phone(version: "v2.1"))
        let (h, record) = try await setup(wire)
        #expect(record.permissionCard == nil)
        await h.store.approveGrant(record)
        #expect(h.maker.signatures == 0)
        #expect(await h.client.calls(.consentAnswer).isEmpty)
        await h.client.script(.consentAnswer, .timedOut)
        await h.store.declineGrant(record)
        let calls = await h.client.calls(.consentAnswer)
        try #require(calls.count == 1)
        #expect(sameJSON(calls[0], ["choiceId": "decline", "elicitationId": record.elicitationID,
                                    "clientFeatures": ConsentFixture.answerFeatures(GrantAnswer.features)] as Object))
        #expect(h.maker.signatures == 0)
    }

    @Test func unrelatedOrIncompleteGrantControlsNeverReachUnlock() async throws {
        let original = try pending(phone())
        let options = try #require(original["options"] as? [Object])
        try #require(options.count == 2)
        let changes: [(String, Any)] = [
            ("requesterLabel", "reserved:plexus"), ("target", ["kind": "other", "label": "Grant"]),
            ("options", options + [options[0]]), ("options", [options[1]]),
            ("default", "approve"), ("onExpiry", "allow"), ("requirePresence", true),
            ("expiresAtMs", true), ("expiresAtMs", "1800000600000"),
            ("inputs", [Any]()), ("cardPicks", [String: String]())
        ]
        for (field, value) in changes {
            var wire = original
            wire[field] = value
            let (h, record) = try await setup(wire)
            #expect(record.permissionCard == nil, "Unexpectedly accepted \(field)")
            await h.store.approveGrant(record)
            #expect(await h.client.calls(.consentGet).isEmpty)
            #expect(h.maker.signatures == 0)
            #expect(await h.client.calls(.consentAnswer).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func aRefreshedNameDoesNotChangeTheReviewedPermissions(duringRegistrationRead: Bool) async throws {
        let sample = try phone()
        var wire = try pending(sample)
        let (h, record) = try await setup(wire)
        let original = try #require(record.permissionCard)
        await h.client.script(.consentGet, try body(["result": wire]))
        var grant = try #require(wire["grant"] as? Object)
        var card = try #require(grant["card"] as? Object)
        var computers = try #require(card["computers"] as? [Object])
        try #require(!computers.isEmpty)
        computers[0]["name"] = "Studio"
        computers[0]["name_source"] = "paired"
        card["computers"] = computers
        grant["card"] = card
        wire["grant"] = grant
        wire["blockUntilMs"] = 1_800_000_010_000
        let refreshed = try ElicitationRecord(wire: wire)
        let review = try #require(refreshed.permissionCard)
        try #require(review != original && review.asksTheSame(as: original))
        try #require(record.keepsGrantReviewOpen(with: refreshed))
        if duringRegistrationRead {
            let store = h.store
            await h.client.onNextSessionRead {
                store.apply(page: ElicitationListPage(records: [refreshed], unreadable: []))
            }
        }
        await h.client.script(.consentGet, try body(["result": wire]))
        let approval = try #require(sample["approve"] as? Object)
        await h.client.script(.consentAnswer, try body(#require(approval["reply"])))
        await h.store.approveGrant(record)
        #expect(h.maker.signatures == 1)
        #expect(await h.client.calls(.consentAnswer).count == 1)
        #expect(h.store.localState(id: record.id) == .answeredHere)
    }

    /// Names may change while the person decides, but the card that is read after the check must still be one that can be
    /// allowed. One whose permission can't be read any more can only be declined.
    @Test func aCardThatCantBeReadAfterTheCheckSendsNothing() async throws {
        var wire = try pending(phone())
        let (h, record) = try await setup(wire)
        await h.client.script(.consentGet, try body(["result": wire]))
        var grant = try #require(wire["grant"] as? Object)
        grant["record_b64url"] = "e30"
        wire["grant"] = grant
        let unreadable = try ElicitationRecord(wire: wire)
        try #require(unreadable.permissionCard == nil && unreadable.inputsUnreadable)
        await h.client.script(.consentGet, try body(["result": wire]))
        await h.store.approveGrant(record)
        #expect(h.maker.signatures == 1)
        #expect(await h.client.calls(.consentAnswer).isEmpty)
        #expect(h.store.failure?.text == ConfigPlanCard.changed)
        // The page shows the card as it is now, which can only be declined.
        let shown = try #require(h.store.records[record.id])
        #expect(shown == unreadable && h.store.canAnswer(shown))
        #expect(GrantCardState.of(shown, store: h.store, nowMs: 1_800_000_000_000, isSending: false, computerName: "Studio")
            == .declineOnly(ConfigPlanCard.changed))
    }

    @Test func anUnreachableReviewDoesNotClaimThePermissionsChanged() async throws {
        let (h, record) = try await setup(pending(phone()))
        await h.client.script(.consentGet, .timedOut)
        await h.store.approveGrant(record)
        #expect(h.store.failure?.text == "Couldn't confirm this request. Nothing was sent.")
        #expect(h.maker.signatures == 0)
        #expect(await h.client.calls(.consentAnswer).isEmpty)
    }

    @Test func aFreshPendingReadAfterAFinalLostDeclineRestoresTheReadableCard() async throws {
        let (h, shown) = try await setup(pending(phone(version: "v2.1")))
        try #require(shown.permissionCard == nil)
        let readable = try pending(phone())
        let fresh = try ElicitationRecord(wire: readable)
        try #require(fresh.id == shown.id && fresh.permissionCard != nil)
        await h.client.script(.consentAnswer, .lost)
        await h.client.script(.consentGet, try body(["result": readable]))
        await h.store.declineGrant(shown)
        #expect(h.store.records[shown.id] == fresh)
        #expect(h.store.canAnswer(fresh))
        #expect(h.store.localState(id: shown.id) == .none)
        #expect(h.store.failure?.text == ElicitationFailure.notAnsweredLine)
        await h.store.resolveAwaitedAnswer(id: shown.id)
        #expect(await h.client.calls(.consentGet).count == 1)
        #expect(await h.client.calls(.consentAnswer).count == 1)
        #expect(h.maker.signatures == 0)
    }

    @Test func aLateDeclineReceiptCannotRemoveADifferentPendingReview() async throws {
        var wire = try pending(phone())
        let first = try ElicitationRecord(wire: wire)
        let secondWire = try pending(phone("keep-existing-37-rows"))
        let second = try ElicitationRecord(wire: secondWire)
        try #require(first.id == second.id && !first.sameGrantStatement(as: second))
        let client = GatedCardComputer(cards: [try JSONSerialization.data(withJSONObject: wire)])
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_800_000_001) })
        try #require(await store.refresh())
        wire["state"] = "answered"
        wire["answeredChoiceId"] = "decline"
        wire["answeredAtMs"] = 1_800_000_001_000
        let reply = try JSONSerialization.data(withJSONObject: ["ok": true, "alreadyAnswered": false, "elicitation": wire] as Object)
        let receipt = try ElicitationReplyParser.answerOutcome(data: reply)
        try #require(receipt.record?.answeredChoiceID == "decline")
        try #require(receipt.record?.sameGrantStatement(as: first) == true)
        await client.queueAnswer(.afterDispatch(reply))
        await client.hold(.consentAnswer)
        let task = Task { await store.declineGrant(first) }
        let waiting = await eventually { await client.held(.consentAnswer) == 1 }
        let replacement = try JSONSerialization.data(withJSONObject: secondWire)
        await client.list([replacement])
        let refreshed = await store.refresh()
        #expect(store.records[first.id] == second)
        await client.queueGet(.bytes(replacement))
        await client.open(.consentAnswer)
        await task.value
        try #require(waiting && refreshed)
        #expect(store.records[first.id] == second && store.pending == [second])
        #expect(store.localState(id: first.id) == .none)
        #expect(await client.answers == ["decline"])
    }

    @Test func aBatchIsAnsweredAsAWholeAndOnlyDeclinedWhenThePhoneCantReadIt() async throws {
        let fixtures = try BatchFixtures()
        let entries = try fixtures.pair()
        for malformed in [false, true] {
            var wire = fixtures.batch(entries)
            if malformed { wire["grant"] = ["records": NSNull()] }
            let (h, record) = try await setup(wire)
            #expect((record.permissionCard != nil) == !malformed)
            #expect(record.inputsUnreadable == malformed)
            #expect(h.store.canAnswer(record))
            if !malformed { #expect(h.store.currentGrant(for: record) == record) }
            let page = try presentation(record, in: h)
            let labels = controls(page.choicesView).compactMap(\.accessibilityLabel)
            if malformed {
                #expect(labels == ["Decline"])
            } else {
                try #require(labels.count == 2)
                #expect(labels[0].hasPrefix("Keep all \(entries.count) permissions") && labels[1] == "Decline")
            }
            #expect(text(page).contains("You can still decline.") == malformed)
            let summary = ElicitationScreen.attentionSummary(record, directory: .shared,
                members: h.store.secretVaultMembers, computerNames: ["Studio"])
            #expect(summary.title == (malformed ? "The phone can't read this request." : "Keep these permissions? \(entries.count) permissions."))
            #expect(summary.asker == (malformed ? "Approval needed" : "Credential Vault asks"))
        }

        var brokenEntry = entries[0]
        brokenEntry["record_b64url"] = NSNull()
        var singleWire = fixtures.outer
        singleWire["grant"] = brokenEntry
        let (h, single) = try await setup(singleWire, registered: false)
        #expect(single.inputsUnreadable && single.permissionCard == nil)
        let page = try presentation(single, in: h)
        #expect(controls(page.choicesView).map(\.accessibilityLabel) == ["Decline"])
        #expect(text(page).contains("You can still decline."))
    }

    private func presentation(_ record: ElicitationRecord, in h: ConfigPlanCardTests.Harness) throws -> GrantReviewView {
        let body = GrantCardBody(record: record, store: h.store, computerName: "Studio", clock: { h.clock.date })
        // The review mounts its header and actions only after it knows whether
        // the page is tall enough to pin them outside the scrolling list.
        body.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        body.present(in: .foregroundActive)
        body.layoutIfNeeded()
        let review = try #require(body.subviews.compactMap { $0 as? GrantReviewView }.first)
        review.layoutIfNeeded()
        try #require(review.headingView.isDescendant(of: review) && !review.headingView.bounds.isEmpty)
        return review
    }

    private func text(_ root: UIView) -> [String] {
        if let label = root as? UILabel, let value = label.text { return [value] }
        return root.subviews.flatMap(text)
    }

    @Test func localTimeAloneNeverReportsAnUnansweredPermission() async throws {
        var wire = try pending(phone())
        let (h, record) = try await setup(wire)
        h.clock.date = Date(timeIntervalSince1970: 1_800_000_600)
        let page = try presentation(record, in: h)
        #expect(text(page).contains("The time to answer has passed."))
        #expect(!text(page).contains("Expired without an answer"))
        #expect(controls(page.choicesView).isEmpty)
        wire["state"] = "expired"
        let expired = try ElicitationRecord(wire: wire)
        #expect(try text(presentation(expired, in: h)).contains("Expired without an answer"))
    }

    @Test func aRefusedDeclineIsVisibleEvenWithoutRegistration() async throws {
        let (h, shown) = try await setup(pending(phone()), registered: false)
        await h.client.script(.consentAnswer, .refusal("consent_unavailable"))
        await h.store.declineGrant(shown)
        let page = try presentation(shown, in: h)
        #expect(text(page).contains("This request is unavailable. Try again later."))
        #expect(controls(page.choicesView).map(\.accessibilityLabel) == ["Decline"])
        #expect(await h.client.calls(.consentAnswer).count == 1)
    }

    @Test func anExpiredCardOffersNeitherAction() async throws {
        let wire = try pending(phone())
        let (h, record) = try await setup(wire)
        h.clock.date = Date(timeIntervalSince1970: 1_800_000_600)
        await h.store.approveGrant(record)
        await h.store.declineGrant(record)
        #expect(await h.client.calls(.consentAnswer).isEmpty)
        #expect(h.maker.signatures == 0)
    }

    @Test func aReceiptForAnotherGrantRequiresReadBackAndNeverResends() async throws {
        let wire = try pending(phone())
        let (other, shown) = try await setup(wire)
        let swapped = try #require(try phone("keep-existing-37-rows")["approve"] as? Object)
        let receipt = try #require(swapped["reply"] as? Object)
        for _ in 0..<2 { await other.client.script(.consentGet, try body(["result": wire])) }
        await other.client.script(.consentAnswer, try body(receipt))
        await other.client.script(.consentGet, .timedOut)
        await other.store.approveGrant(shown)
        #expect(other.maker.signatures == 1)
        #expect(await other.client.calls(.consentAnswer).count == 1)
        #expect(await other.client.calls(.consentGet).count == 3)
        #expect(other.store.localState(id: shown.id) == .settling)
        #expect(!other.store.canAnswer(shown))
        let page = try presentation(shown, in: other)
        #expect(text(page).contains { $0.contains("could not be confirmed") })
        #expect(controls(page.choicesView).isEmpty)
    }

    @Test func withdrawingAPermissionReviewCancelsAQueuedDecline() async throws {
        let wire = try pending(phone())
        let computer = GatedCardComputer(cards: [try JSONSerialization.data(withJSONObject: wire)])
        let store = ElicitationStore(clients: [computer], now: { Date(timeIntervalSince1970: 1_800_000_001) })
        try #require(await store.refresh())
        let shown = try #require(store.pending.first)
        try #require(shown.permissionCard != nil)
        await computer.hold(.consentAnswer)
        let sending = Task { await store.declineGrant(shown) }
        let waiting = await eventually { await computer.held(.consentAnswer) == 1 }
        await computer.list([])
        let read = await store.refresh()
        await computer.open(.consentAnswer)
        await sending.value
        #expect(waiting && read)
        #expect(await computer.vetoes == 1)
        #expect(await computer.answers.isEmpty)
        #expect(!store.canAnswer(shown))
    }

    @Test func onlyADeviceRequestsBothKindsOfPermissionCard() async throws {
        let grouped = try phone("use-mixed")
        let wire = try pending(grouped)
        let client = ConfigConsentClient()
        await client.script(.consentListPending, try body(["result": ["records": [], "revision": "empty"]]))
        await client.script(.consentGet, try body(["result": wire]))
        _ = try await client.pendingConsents()
        _ = try await client.elicitation(id: #require(wire["elicitationId"] as? String))
        let reads = await client.requests
        try #require(reads.map(\.method) == [FedOperation.consentListPending.rawValue, FedOperation.consentGet.rawValue])
        let list = try #require(grouped["list"] as? Object)
        let params = try #require(list["params"] as? Object)
        let features = try #require(params["clientFeatures"] as? [String])
        try #require(Set(features) == ["grant-card", "grant-card-groups"])
        // A card with saved keys, with several records or with a choice of how long needs its own feature in every read.
        for flag in features + ["grant-card-secrets", "grant-card-batch", "grant-card-alternatives"] {
            #expect(CingulateClientFeatures.device.filter { $0 == flag }.count == 1)
        }
        for read in reads {
            let declared = try #require(read.params["clientFeatures"] as? [String])
            #if targetEnvironment(simulator)
            #expect(declared == ["option-group", "served-time"])
            #else
            #expect(declared == CingulateClientFeatures.device + ["transient-preview", "transient-preview-once"])
            #endif
        }
        #expect(await client.calls(.consentAnswer).isEmpty)
    }

    /// The recorded phones have keys of their own, so only their signatures and fingerprints differ.
    @Test func everyVersionIsAnsweredWithTheRecordedFields() async throws {
        let cases = try #require(try recording("v2.3")["cases"] as? [Object])
        func frame(_ name: String, _ operation: String) throws -> Object {
            try #require(cases.first { $0["case"] as? String == name }?[operation] as? Object)
        }
        let frames = try [frame("v1-main-paired-desktop-approve", "answer"), frame("v1-main-paired-desktop-decline", "answer"),
                          frame("keep-existing-37-rows", "approve")]
        for frame in frames {
            var expected = try #require(frame["params"] as? Object)
            expected["clientFeatures"] = GrantAnswer.features
            let reply = try #require(frame["reply"] as? Object)
            let result = try #require(reply["result"] as? Object)
            let answered = try #require(result["elicitation"] as? Object)
            let approves = expected["choiceId"] as? String == "approve"
            let answer: GrantAnswer
            if approves {
                expected["grantSignature"] = ["signer": SignedPhone.fingerprint, "signature_b64url": PermissionReading.signature]
                let card = try SignedCard(JSONSerialization.data(withJSONObject: answered), place: .init(thisComputer: nil, fonsos: .judgedByApp))
                try #require(card.contents.onlyNo.isEmpty, "\(card.contents.onlyNo)")
                answer = .approve(try #require(try PermissionReading.approval(of: card, choice: "approve", nowMs: 1_800_000_000_000)))
            } else {
                answer = .decline
            }
            let id = try #require(expected["elicitationId"] as? String)
            let client = ConfigConsentClient()
            await client.script(.consentAnswer, .body(try JSONSerialization.data(withJSONObject: reply)))
            let outcome = try await client.answerGrant(id: id, answer: answer, dispatchAllowed: { true })
            #expect(outcome.record?.elicitationID == id)
            #expect(outcome.record?.answeredChoiceID == answer.choiceID)
            let sent = await client.requests
            try #require(sent.count == 1)
            #expect(sent[0].method == frame["method"] as? String)
            let wire = try FedManagementClient.wireParams(sent[0].params, harness: "unused", sessionID: "unused",
                callerDirectory: "/unused", method: sent[0].method).jsonData()
            var params = try #require(JSONSerialization.jsonObject(with: wire) as? Object)
            if approves {
                var proof = try #require(params["grantSignature"] as? [String: String])
                #expect(proof["signature_b64url"].flatMap(Base64URL.decode)?.isEmpty == false)
                proof["signature_b64url"] = PermissionReading.signature
                params["grantSignature"] = proof
            }
            #expect(sameJSON(params, try ConsentFixture.answerParams(expected)))
        }
    }

    @Test func decliningNeedsNothingOfTheCard() {
        #expect(sameJSON(GrantAnswer.decline.params, ["choiceId": "decline", "clientFeatures": GrantAnswer.features] as Object))
    }

    @Test func losingTheReviewBeforeDispatchSendsNothing() async throws {
        let client = ConfigConsentClient()
        let check = ElicitationDispatchCheck(expiresAtMs: nil, nowMs: 0)
        check.invalidate()
        let sample = try #require(try SignedSample.served().first { $0.name.hasPrefix("grant-card-v2.3/") })
        let card = try SignedCard(sample.data, place: .init(thisComputer: nil, fonsos: .judgedByApp))
        let approval = try #require(try PermissionReading.approval(of: card, choice: "approve", nowMs: SignedPhone(sample.object()).now))
        for answer in [GrantAnswer.approve(approval), .decline] {
            do {
                _ = try await client.answerGrant(id: "test", answer: answer, dispatchAllowed: { check.allowsWrite() })
                Issue.record("A withdrawn answer went out")
            } catch let error as ManagementTrackedCallError {
                #expect(error.underlying is UndispatchedCallError)
                #expect(error.effect == nil)
            }
        }
        #expect(await client.requests.isEmpty)
    }
}
