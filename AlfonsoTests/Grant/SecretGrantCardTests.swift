import CryptoKit
import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

/// The recorded cards with a choice of how long, and one that is changed in a place.
private enum Lengths {
    typealias Object = [String: Any]
    /// The vault that the recorded card's own request names.
    static let vault = "fed-computer:10000000000000000000000000000000"
    static let hour = "grant:16161616161616161616161616161616"
    static let lasting = "grant:23232323232323232323232323232323"
    static let withWorkers = "grant:24242424242424242424242424242424"

    static func recording() throws -> Object {
        let file = SignedSample.fixtures.appendingPathComponent("grant-card-alternatives-v1/cases.json")
        return try BatchFixtures.object(Data(contentsOf: file))
    }

    static func object(_ value: Any?, _ path: String...) throws -> Object {
        try #require(path.reduce(value) { ($0 as? Object)?[$1] } as? Object, "\(path)")
    }

    static func served() throws -> Object { try object(recording(), "served", "get", "reply", "result") }

    /// The card without these choices.
    static func served(without gone: Set<String>) throws -> Object {
        var card = try served()
        card["options"] = try #require(card["options"] as? [Object]).filter { !gone.contains($0["id"] as? String ?? "") }
        var grant = try object(card["grant"])
        grant["alternatives"] = try #require(grant["alternatives"] as? [Object]).filter { entry in
            let record = try BatchFixtures.object(#require((entry["record_b64url"] as? String).flatMap(Base64URL.decode)))
            return !gone.contains("grant:\(record["id"] ?? "")")
        }
        card["grant"] = grant
        return card
    }

    /// The recorded answers of the paired phone, by the id of the choice.
    static func answers() throws -> [String: Object] {
        var found: [String: Object] = [:]
        for entry in try #require(recording()["answers"] as? [Object]) where entry["route"] as? String == "paired-phone" {
            let answer = try object(entry["answer"])
            found[try #require(object(answer["params"])["choiceId"] as? String)] = answer
        }
        return found
    }

    @MainActor static func directory(creature: UIImage? = nil) -> AgentCreatureDirectory { SecretUseSamples.directory(creature: creature) }

    /// A `secret_use` card for the same secret, Fonso and place. The vault that files these for a fleet offers only "Once"
    /// and "For a day", so the lasting one is a statement of a vault for one computer.
    static func secretUse(allLengths: Bool = false) throws -> Object {
        let card = try served()
        let grant = try object(card["grant"])
        var statement = try BatchFixtures.object(#require((grant["local_statement_b64url"] as? String).flatMap(Base64URL.decode)))
        if allLengths {
            statement["v"] = SecretUseStatement.extendedTag
            statement["mode"] = nil
            statement["durations"] = ["once", "hour", "session", "permanent"]
        }
        let bytes = try #require(SecretCanonicalJSON.encode(statement))
        var wire = try SecretUseSamples.recordObject(items: [(statement["request_id"] as? String, bytes)])
        wire["elicitationId"] = "el_9"
        for name in ["createdAtMs", "expiresAtMs"] { wire[name] = card[name] }
        return wire
    }
}

/// A Fonso asks for a saved secret, and the vault offers permissions of different lengths for it.
@MainActor @Suite(.serialized)
struct SecretGrantCardTests: AsyncPredicateTestWaits {
    private typealias Object = Lengths.Object
    private typealias Harness = GrantBatchAnswerTests.Harness
    private nonisolated static let start = BatchFixtures.start

    private func setup(_ wire: Object? = nil, vault: String? = Lengths.vault, registered: Bool = true) async throws -> Harness {
        try await GrantBatchAnswerTests.harness(wire ?? Lengths.served(), vault: vault, registered: registered, nowMs: Self.start)
    }

    private func data(_ wire: Object) throws -> Data { try JSONSerialization.data(withJSONObject: wire) }

    private func page(_ h: Harness, _ record: ElicitationRecord? = nil) throws -> SecretGrantCardView {
        SecretGrantCardView(store: h.store, record: record ?? h.shown, computerName: "Studio", directory: Lengths.directory(),
                            clock: { h.clock.date }, ownerCheck: .faceID)
    }

    private func views<T: UIView>(_ type: T.Type, in root: UIView) -> [T] {
        ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(type, in: $0) }
    }

    private func texts(_ root: UIView) -> [String] {
        views(UILabel.self, in: root).compactMap(\.text) + views(UITextView.self, in: root).compactMap(\.text)
    }

    /// The names of the buttons on the page, without the switch.
    private func buttons(_ root: UIView) -> [String] { views(AskPageButton.self, in: root).compactMap(\.accessibilityLabel) }

    private func button(_ label: String, in root: UIView) throws -> AskPageButton {
        try #require(views(AskPageButton.self, in: root).first { $0.accessibilityLabel == label }, "\(label) in \(buttons(root))")
    }

    private func workersSwitch(_ root: UIView) -> UISwitch? { views(UISwitch.self, in: root).first }

    private func scene() throws -> UIWindowScene {
        try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    }

    private func inWindow(_ page: UIView, _ body: () async throws -> Void) async throws {
        let window = UIWindow(windowScene: try scene())
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 1_400)
        window.rootViewController = UIViewController()
        window.isHidden = false
        page.frame = window.bounds
        window.rootViewController?.view.addSubview(page)
        window.layoutIfNeeded()
        defer {
            page.removeFromSuperview()
            window.isHidden = true
        }
        try await body()
    }

    private static let allow = ApprovalUI.choiceLabel("Allow", check: .faceID, inline: true)

    // MARK: What the page says

    @Test func thePageAsksTheQuestionOfASecretUseCard() async throws {
        let h = try await setup()
        let page = try page(h)
        page.refreshContent()
        let said = texts(page)

        let other = try await setup(Lengths.secretUse())
        let today = SecretUseCardView(store: other.store, record: other.shown, computerName: "Studio", directory: Lengths.directory(),
                                      clock: { h.clock.date })
        today.refreshContent()
        let wanted = texts(today)
        try #require(wanted.contains("github-token") && wanted.contains("HOW LONG"))
        // Everything above the lengths is what a `secret_use` card says for the same request, in the same order.
        func aboveTheLengths(_ said: [String]) -> [String] { Array(said.prefix { $0 != "HOW LONG" }) }
        #expect(aboveTheLengths(said) == aboveTheLengths(wanted))
        #expect(said.contains { $0.contains("*.github.com") })
        // Nothing of what the computer wrote for other readers.
        #expect(!said.contains { $0.contains("access row") || $0.contains("Use this secret") || $0.contains("Allow this access?") })
    }

    @Test func theLengthsStandInTheirOrderAndOnceIsChosen() async throws {
        let h = try await setup()
        let page = try page(h)
        page.refreshContent()
        #expect(buttons(page) == ["Once", "For an hour", "For a day", "Until you revoke it", Self.allow, "Decline"])
        #expect(try button("Once", in: page).accessibilityTraits.contains(.selected))
        #expect(workersSwitch(page) == nil)
        #expect(texts(page).contains("Covers only this Fonso, not its workers."))
    }

    /// The labels and the order of the options are the computer's. Only the ids and what is signed count.
    @Test func neitherLabelNorOrderOfAnOptionMatters() async throws {
        var wire = try Lengths.served()
        let options = try #require(wire["options"] as? [Object])
        wire["options"] = options.reversed().map { option -> Object in
            var option = option
            if option["effect"] as? String == "grant" { option["label"] = "Once" }
            return option
        }
        let h = try await setup(wire)
        let page = try page(h)
        page.refreshContent()
        #expect(buttons(page) == ["Once", "For an hour", "For a day", "Until you revoke it", Self.allow, "Decline"])
    }

    @Test func withoutOnceTheShortestIsChosen() throws {
        let card = try #require(ElicitationRecord(wire: Lengths.served(), vault: Lengths.vault).permissionCard)
        let model = SecretGrantCardModel()
        #expect(model.current(card.choices)?.id == "once")
        #expect(model.current(card.choices.filter { $0.id != "once" })?.id == Lengths.hour)
        #expect(model.current(card.choices.filter { ![Lengths.hour, "once"].contains($0.id) })?.id == "session")
        #expect(model.current([]) == nil)
        // One that was chosen and has run out isn't the current one any more.
        model.choose(.hour)
        #expect(model.current(card.choices)?.id == Lengths.hour)
        #expect(model.current(card.choices.filter { $0.id != Lengths.hour })?.id == "once")
    }

    @Test func onlyTheLastingChoiceHasASwitchForTheWorkers() async throws {
        let h = try await setup()
        let page = try page(h)
        try await inWindow(page) {
            for length in ["Once", "For an hour", "For a day"] {
                try button(length, in: page).sendActions(for: .touchUpInside)
                page.refreshContent()
                #expect(workersSwitch(page) == nil, "\(length)")
            }
            try button("Until you revoke it", in: page).sendActions(for: .touchUpInside)
            page.refreshContent()
            let toggle = try #require(workersSwitch(page))
            #expect(!toggle.isOn && toggle.accessibilityLabel == "Also for its workers")
            #expect(texts(page).contains("Covers only this Fonso, not its workers."))
            toggle.isOn = true
            toggle.sendActions(for: .valueChanged)
            page.refreshContent()
            #expect(texts(page).contains("Covers the Fonso and all its workers."))
            #expect(!texts(page).contains("Covers only this Fonso, not its workers."))
        }
    }

    /// With one lasting record there's nothing to switch, and the line says whom it covers.
    @Test(arguments: [false, true])
    func oneLastingRecordHasNoSwitch(workers: Bool) throws {
        let choices = try #require(ElicitationRecord(wire: Lengths.served(), vault: Lengths.vault).permissionCard).choices
        let model = SecretGrantCardModel()
        model.choose(.permanent)
        let left = choices.filter { $0.id != (workers ? Lengths.lasting : Lengths.withWorkers) }
        #expect(model.workersSwitch(left) == nil)
        let current = try #require(model.current(left))
        #expect(current.id == (workers ? Lengths.withWorkers : Lengths.lasting))
        #expect(current.coverageLine == (workers ? "Covers the Fonso and all its workers." : "Covers only this Fonso, not its workers."))
    }

    @Test func theLastingChoiceHasASecondStep() async throws {
        let h = try await setup()
        let page = try page(h)
        try await inWindow(page) {
            try button("Until you revoke it", in: page).sendActions(for: .touchUpInside)
            page.refreshContent()
            try button(Self.allow, in: page).sendActions(for: .touchUpInside)
            page.refreshContent()
            #expect(texts(page).contains("Lasts until you revoke it"))
            #expect(texts(page).contains("ALF can use github-token until you revoke it."))
            #expect(buttons(page).suffix(3) == [VerificationWords.after("Allow until revoked"), "Choose a shorter time", "Decline"])
            // The switch changes what would be allowed, so it goes back to the first step.
            let toggle = try #require(workersSwitch(page))
            toggle.isOn = true
            toggle.sendActions(for: .valueChanged)
            page.refreshContent()
            #expect(!texts(page).contains("Lasts until you revoke it"))
            try button(Self.allow, in: page).sendActions(for: .touchUpInside)
            page.refreshContent()
            #expect(texts(page).contains("ALF and its workers can use github-token until you revoke it."))
            try button("Choose a shorter time", in: page).sendActions(for: .touchUpInside)
            page.refreshContent()
            #expect(buttons(page).contains(Self.allow))
        }
        #expect(await h.checks.reasons.isEmpty)
        #expect(await h.computer.writes.isEmpty)
    }

    @Test func theBellAndTheTopBarReadAsForASecretUseCard() throws {
        let creature = UIImage()
        let directory = Lengths.directory(creature: creature)
        func summary(_ wire: Object) throws -> [String] {
            let said = try ElicitationScreen.attentionSummary(ElicitationRecord(wire: wire, vault: Lengths.vault), directory: directory,
                members: SecretVaultMembers(memberIDs: ["fed-computer:10000000000000000000000000000000"]), computerNames: ["Studio"])
            return [said.asker, said.title, "\(String(describing: said.question))", "\(said.expiresAtMs ?? 0)"]
        }
        let (new, today) = try (summary(Lengths.served()), summary(Lengths.secretUse()))
        #expect(new == today, "\(new) \(today)")
        #expect(new.first == "ALF asks")
        let card = try #require(ElicitationRecord(wire: Lengths.served(), vault: Lengths.vault).permissionCard)
        #expect(card.secretAsker { directory.entry(agentID: $0) }.creature === creature)
    }

    // MARK: The answer

    /// The recorded phone had this same key, so everything but the signature is equal, letter by letter.
    @Test func allSixAnswersAreTheRecordedOnes() throws {
        let answers = try Lengths.answers()
        #expect(Set(answers.keys) == ["once", "session", Lengths.hour, Lengths.lasting, Lengths.withWorkers, "decline"])
        let card = try #require(ElicitationRecord(wire: Lengths.served(), vault: Lengths.vault).permissionCard)
        for (choice, answer) in answers {
            var wanted = try Lengths.object(answer["params"])
            wanted["clientFeatures"] = GrantAnswer.features
            var sent: Object
            if choice == "decline" {
                sent = GrantAnswer.decline.params
            } else {
                let toSign = try #require(card.prepare(choice, key: SignedPhone.fingerprint, nowMs: Self.start, clock: .computer))
                let recorded = try #require(Self.signature(in: wanted))
                let bytes = try #require(Base64URL.decode(recorded))
                #expect(SecretSignature.isValid(bytes, for: toSign.bytes, publicKey: SignedPhone.publicKey), "\(choice)")
                let own = try SignedPhone.signatures(over: toSign.bytes).small
                let approval = try #require(GrantAnswer.Approval(choice, toSign, madeAtMs: Self.start, signer: SignedPhone.fingerprint,
                                                                 signature: own, publicKey: SignedPhone.publicKey))
                sent = GrantAnswer.approve(approval).params
                #expect(Self.signature(in: sent) == Base64URL.encode(own))
                sent = try Self.replacing(Base64URL.encode(own), with: "signature", in: sent)
                wanted = try Self.replacing(recorded, with: "signature", in: wanted)
            }
            sent["elicitationId"] = wanted["elicitationId"]
            #expect(try Self.text(sent) == Self.text(wanted), "\(choice)")
        }
    }

    private static func signature(in params: Object) -> String? {
        params["signature_b64url"] as? String
            ?? (params["grantSignatures"] as? [Object])?.first?["signature_b64url"] as? String
    }

    private static func text(_ params: Object) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]), as: UTF8.self)
    }

    private static func replacing(_ one: String, with other: String, in params: Object) throws -> Object {
        try BatchFixtures.object(Data(text(params).replacingOccurrences(of: one, with: other).utf8))
    }

    /// From the tap to the sent answer, with one check of the owner and the card read before and after it.
    @Test(arguments: ["once", Lengths.hour, "session", Lengths.lasting, Lengths.withWorkers])
    func aTapSignsExactlyTheChosenThing(choice: String) async throws {
        let wire = try Lengths.served()
        let h = try await setup(wire)
        let recorded = try #require(Lengths.answers()[choice])
        await h.computer.scriptGets([try data(wire), try data(wire)])
        await h.computer.scriptAnswer(try data(Lengths.object(recorded, "reply", "result")))
        let page = try page(h)
        try await inWindow(page) {
            let labels = ["once": "Once", Lengths.hour: "For an hour", "session": "For a day"]
            try button(labels[choice] ?? "Until you revoke it", in: page).sendActions(for: .touchUpInside)
            page.refreshContent()
            if choice == Lengths.withWorkers {
                let toggle = try #require(workersSwitch(page))
                toggle.isOn = true
                toggle.sendActions(for: .valueChanged)
                page.refreshContent()
            }
            try button(Self.allow, in: page).sendActions(for: .touchUpInside)
            if labels[choice] == nil {
                page.refreshContent()
                try button(VerificationWords.after("Allow until revoked"), in: page).sendActions(for: .touchUpInside)
            }
            #expect(await eventually { h.store.localState(id: h.shown.id) == .answeredHere })
            page.update(try #require(h.store.records[h.shown.id]))
            // What a permission card says, and nothing about whether the key was used.
            #expect(texts(page).contains("Approved. Check Permissions to see where access is active."))
            #expect(buttons(page).isEmpty)
        }
        #expect(await h.checks.reasons == [SecretVaultSession.approveReason])
        #expect(h.checks.log.asked == 1)
        #expect(await h.computer.getFeatures == Array(repeating: CingulateClientFeatures.declared, count: 2))
        let writes = await h.computer.writes
        try #require(writes.count == 1)
        #expect(writes[0]["choiceId"] as? String == choice)
        #expect(writes[0]["clientFeatures"] as? [String] == ConsentFixture.answerFeatures(GrantAnswer.features))
        #expect(writes[0]["clientFeatures"].map { "\($0)".contains("grant-card-alternatives") } == true)
        let proofs = writes[0]["grantSignatures"] as? [Object]
        if choice.hasPrefix("grant:") {
            #expect(proofs?.map { $0["grant_id"] as? String } == [String(choice.dropFirst("grant:".count))])
            #expect(writes[0]["envelope_b64url"] == nil)
        } else {
            #expect(proofs == nil)
            let envelope = try #require((writes[0]["envelope_b64url"] as? String).flatMap(Base64URL.decode))
            #expect(try BatchFixtures.object(envelope)["duration"] as? String == choice)
            let signature = try #require((writes[0]["signature_b64url"] as? String).flatMap(Base64URL.decode))
            #expect(SecretSignature.isValid(signature, for: envelope, publicKey: h.publicKey))
        }
    }

    @Test func decliningNeedsNoCheck() async throws {
        let h = try await setup()
        let recorded = try #require(Lengths.answers()["decline"])
        await h.computer.scriptAnswer(try data(Lengths.object(recorded, "reply", "result")))
        let page = try page(h)
        try await inWindow(page) {
            try button("Decline", in: page).sendActions(for: .touchUpInside)
            #expect(await eventually { h.store.localState(id: h.shown.id) == .answeredHere })
        }
        #expect(await h.checks.reasons.isEmpty)
        #expect(await h.computer.writes.map { $0["choiceId"] as? String } == ["decline"])
    }

    /// The choice is settled with the tap. What is tapped while the owner's check is open changes neither it nor the bytes.
    @Test func nothingTappedDuringTheCheckChangesWhatIsSent() async throws {
        let wire = try Lengths.served()
        let h = try await setup(wire)
        await h.computer.scriptGets([try data(wire), try data(wire)])
        await h.computer.scriptAnswer(try data(Lengths.object(Lengths.answers()[Lengths.lasting], "reply", "result")))
        let prompt = BatchAnswerGate()
        await h.checks.hold(prompt, at: 1)
        let page = try page(h)
        try await inWindow(page) {
            page.model.choose(.permanent)
            page.refreshContent()
            let toggle = try #require(workersSwitch(page))
            try button(Self.allow, in: page).sendActions(for: .touchUpInside)
            page.refreshContent()
            try button(VerificationWords.after("Allow until revoked"), in: page).sendActions(for: .touchUpInside)
            let held = await eventually { await prompt.waiting }
            // The controls are gone while the check is open. One that was drawn before still can't change anything.
            page.refreshContent()
            #expect(workersSwitch(page) == nil && buttons(page).isEmpty)
            toggle.isOn = true
            toggle.sendActions(for: .valueChanged)
            page.model.choose(.once)
            await prompt.open()
            try #require(held)
            #expect(await eventually { h.store.localState(id: h.shown.id) == .answeredHere })
        }
        #expect(await h.computer.writes.map { $0["choiceId"] as? String } == [Lengths.lasting])
    }

    /// The check on the person takes some seconds. "Once" and "For a day" hold the time at which they were made, and are
    /// compared with the card again after it.
    @Test(arguments: ["once", Lengths.hour, "session", Lengths.lasting])
    func theCheckMayTakeAWhile(choice: String) async throws {
        let wire = try Lengths.served()
        let h = try await setup(wire)
        await h.computer.scriptGets([try data(wire), try data(wire)])
        await h.computer.scriptAnswer(try data(Lengths.object(Lengths.answers()[choice], "reply", "result")))
        let prompt = BatchAnswerGate()
        await h.checks.hold(prompt, at: 1)
        let answer = Task { await h.store.approveGrant(h.shown, choice: choice) }
        let held = await eventually { await prompt.waiting }
        h.clock.date += 7.031
        await prompt.open()
        await answer.value
        try #require(held)
        #expect(h.store.failure == nil)
        #expect(await h.computer.writes.map { $0["choiceId"] as? String } == [choice])
    }

    // MARK: What can go wrong

    @Test func cancellingTheCheckSendsNothingAndLeavesTheCardOpen() async throws {
        let wire = try Lengths.served()
        let h = try await setup(wire)
        await h.computer.scriptGets([try data(wire)])
        await h.checks.answer(.refuse, at: 1)
        await h.store.approveGrant(h.shown, choice: "once")
        #expect(await h.computer.writes.isEmpty)
        #expect(h.store.failure?.text == ConfigPlanCard.cancelled)
        let page = try page(h)
        page.refreshContent()
        #expect(texts(page).contains(ConfigPlanCard.cancelled) && buttons(page).contains(Self.allow))
    }

    /// The same card now asks for other records or another statement than those that the person has seen.
    @Test(arguments: ["before the check", "after the check"], ["once", Lengths.hour])
    func aChangedCardSendsNothing(moment: String, choice: String) async throws {
        let wire = try Lengths.served()
        var changed = wire
        var grant = try Lengths.object(wire["grant"])
        if choice == "once" {
            // Only the local statement differs, by the request that it's for.
            var statement = try BatchFixtures.object(#require((grant["local_statement_b64url"] as? String).flatMap(Base64URL.decode)))
            statement["request_id"] = "01HF7YAT000000000000000002"
            grant["local_statement_b64url"] = Base64URL.encode(try #require(SecretCanonicalJSON.encode(statement)))
        } else {
            grant = try Lengths.object(Lengths.recording(), "served", "refile_get", "reply", "result", "grant")
        }
        changed["grant"] = grant
        let fresh = try ElicitationRecord(wire: changed, vault: Lengths.vault)
        let h = try await setup(wire)
        try #require(!h.shown.keepsGrantReviewOpen(with: fresh))
        await h.computer.scriptGets(moment == "before the check" ? [try data(changed)] : [try data(wire), try data(changed)])
        await h.store.approveGrant(h.shown, choice: choice)
        #expect(await h.checks.reasons.count == (moment == "before the check" ? 0 : 1))
        #expect(await h.computer.writes.isEmpty)
        #expect(h.store.failure?.text == ConfigPlanCard.changed)
    }

    /// "Once" and "For a day" end with the vault's request, the permissions when they can't be delivered any more.
    @Test func aChoiceThatRanOutIsNotOfferedAndNotSigned() async throws {
        var wire = try Lengths.served()
        var grant = try Lengths.object(wire["grant"])
        var statement = try BatchFixtures.object(#require((grant["local_statement_b64url"] as? String).flatMap(Base64URL.decode)))
        statement["request_expires_at_ms"] = Self.start + 60_000
        grant["local_statement_b64url"] = Base64URL.encode(try #require(SecretCanonicalJSON.encode(statement)))
        wire["grant"] = grant
        let h = try await setup(wire)
        let card = try #require(h.shown.permissionCard)
        #expect(card.cutoffMs("once") == Self.start + 60_000)
        let page = try page(h)
        page.refreshContent()
        #expect(buttons(page).first == "Once")
        h.clock.date = Date(timeIntervalSince1970: Double(Self.start + 60_000) / 1_000)
        page.refreshContent()
        #expect(buttons(page) == ["For an hour", "Until you revoke it", Self.allow, "Decline"])
        #expect(try button("For an hour", in: page).accessibilityTraits.contains(.selected))
        await h.store.approveGrant(h.shown, choice: "once")
        #expect(await h.checks.reasons.isEmpty)
        #expect(await h.computer.getFeatures.isEmpty)
        #expect(await h.computer.writes.isEmpty)
    }

    /// A vault can let a request wait for a day. The statement says only when it ends.
    @Test(arguments: ["once", "session"])
    func aRequestThatWaitsForADayCanBeAllowedAtAnyTime(choice: String) async throws {
        let hourMs: Int64 = 3_600_000
        var wire = try Lengths.served()
        var grant = try Lengths.object(wire["grant"])
        var statement = try BatchFixtures.object(#require((grant["local_statement_b64url"] as? String).flatMap(Base64URL.decode)))
        statement["request_expires_at_ms"] = Self.start + 24 * hourMs
        grant["local_statement_b64url"] = Base64URL.encode(try #require(SecretCanonicalJSON.encode(statement)))
        wire["grant"] = grant
        wire["expiresAtMs"] = Self.start + 24 * hourMs
        let h = try await setup(wire)
        let card = try #require(h.shown.permissionCard)
        for hours in [0, 5, 23] as [Int64] {
            #expect(card.timeState(choice, nowMs: Self.start + hours * hourMs) == .open, "after \(hours) h")
        }
        #expect(card.timeState(choice, nowMs: Self.start + 24 * hourMs) == .requestOver)

        let now = Self.start + 5 * hourMs
        h.clock.date = Date(timeIntervalSince1970: Double(now) / 1_000)
        await h.computer.scriptGets([try data(wire), try data(wire)])
        await h.computer.scriptAnswer(try data(Lengths.object(Lengths.answers()[choice], "reply", "result")))
        await h.store.approveGrant(h.shown, choice: choice)
        let write = try #require(await h.computer.writes.first)
        let envelope = try BatchFixtures.object(#require((write["envelope_b64url"] as? String).flatMap(Base64URL.decode)))
        #expect(envelope["duration"] as? String == choice)
        #expect(envelope.values.contains { ($0 as? NSNumber)?.int64Value == now }, "\(envelope)")
    }

    @Test func whenNothingCanBeSignedAnyMoreOnlyTheNoIsLeft() async throws {
        var wire = try Lengths.served()
        wire["expiresAtMs"] = nil
        let h = try await setup(wire)
        h.clock.date = Date(timeIntervalSince1970: Double(Self.start + 600_001) / 1_000)
        let page = try page(h)
        page.refreshContent()
        #expect(buttons(page) == ["Decline"])
        #expect(texts(page).contains("The delivery deadline has passed."))
    }

    @Test func withoutAKeyForTheComputerItCanOnlyBeDeclined() async throws {
        let h = try await setup(registered: false)
        let page = try page(h)
        page.refreshContent()
        #expect(buttons(page) == ["Decline"])
        // The same line as on any other permission card.
        let state = GrantCardState.of(h.shown, store: h.store, nowMs: Self.start, isSending: false, computerName: "Studio")
        guard case let .declineOnly(line) = state else { return #expect(Bool(false), "\(state)") }
        #expect(texts(page).contains(line))
        await h.store.approveGrant(h.shown, choice: "once")
        #expect(await h.checks.reasons.isEmpty)
        #expect(await h.computer.writes.isEmpty)
    }

    /// A computer that somebody took over could name the vault of another one, and would get a signature that opens a
    /// secret there. The lasting choices stand on the same card, so they can't be allowed either.
    @Test func aCardThatNamesAnotherComputersVaultCanOnlyBeDeclined() async throws {
        let h = try await setup(vault: nil)
        let page = try page(h)
        page.refreshContent()
        #expect(buttons(page) == ["Decline"])
        #expect(texts(page).contains("This request names the vault of another computer, so you can only decline it."))
        for choice in ["once", "session", Lengths.hour, Lengths.lasting, Lengths.withWorkers] {
            await h.store.approveGrant(h.shown, choice: choice)
        }
        #expect(await h.checks.reasons.isEmpty)
        #expect(await h.computer.writes.isEmpty)
    }

    /// The card as the client reads it from the computer: with the vault that this phone knows from the pairing it can be
    /// allowed, and with another one only declined.
    @Test(arguments: ["once", "session"], [true, false])
    func theCardThatIsReadKnowsItsComputersVault(choice: String, own: Bool) async throws {
        let wire = try Lengths.served(), answer = own ? choice : "decline"
        let h = try await setup(wire, vault: own ? Lengths.vault : nil)
        await h.computer.scriptGets(Array(repeating: try data(wire), count: 3))
        await h.computer.scriptAnswer(try data(Lengths.object(#require(Lengths.answers()[answer]), "reply", "result")))
        let read = try #require(await h.store.loadRecord(id: h.shown.id))
        #expect(read.permissionCard?.choices.isEmpty == !own)
        await h.store.approveGrant(read, choice: choice)
        #expect(await h.computer.writes.map { $0["choiceId"] as? String } == (own ? [choice] : []))
        #expect(await h.checks.reasons.count == (own ? 1 : 0))
        guard !own else { return }
        await h.store.declineGrant(read)
        #expect(await h.computer.writes.map { $0["choiceId"] as? String } == ["decline"])
    }

    /// An Approvals from before this kind of card knows none, and files the vault's request as one permission. An answer
    /// that it refuses leaves the card open, and nothing says that it was allowed.
    @Test func anOlderApprovalsWithoutTheFeature() async throws {
        let wire = try Lengths.served()
        let h = try await setup(wire)
        await h.computer.scriptGets([try data(wire), try data(wire), try data(wire)])
        await h.computer.loseAnswer(effect: "batch-answer")
        await h.computer.scriptSettlement(.refused("elicitation_grant_card_required"))
        await h.store.approveGrant(h.shown, choice: "session")
        #expect(await h.computer.writes.count == 1)
        #expect(h.store.localState(id: h.shown.id) == .none)
        #expect(h.store.failure?.cardKey == h.shown.id)
        let single = try #require(try SignedSample.served().first { $0.name.hasPrefix("grant-card-secrets-v1/") }).object()
        #expect(try ElicitationRecord(wire: single, vault: SignedSample.home(single)).permissionCard?.offersLengths == false)
    }

    @Test func theCardThatIsFiledAgainAfterARefusalStandsForItself() async throws {
        let recording = try Lengths.recording()
        let answered = try Lengths.object(recording, "vault_refiles_after_rejection", "answer", "reply", "result", "elicitation")
        let fresh = try Lengths.object(recording, "vault_refiles_after_rejection", "fresh_get", "reply", "result")
        let h = try await setup(answered)
        try #require(!h.shown.isPending)
        let again = try GrantBatchAnswerTests.show(fresh, in: h.store)
        #expect(again.id != h.shown.id && h.store.canAnswer(again) && !again.sameGrantStatement(as: h.shown))
        let page = try page(h, again)
        page.refreshContent()
        #expect(buttons(page) == ["Once", "For an hour", "For a day", "Until you revoke it", Self.allow, "Decline"])
        #expect(!texts(page).contains { $0.hasPrefix("Approved") })
    }

    @Test func aWithdrawnCardOffersNothing() async throws {
        let wire = try Lengths.served()
        let h = try await setup(wire)
        let gone = try Lengths.object(Lengths.recording(), "served", "withdrawn_get", "reply", "result")
        await h.computer.scriptGets([try data(gone)])
        await h.store.approveGrant(h.shown, choice: "once")
        #expect(await h.checks.reasons.isEmpty)
        #expect(await h.computer.writes.isEmpty)
        let record = try #require(h.store.records[h.shown.id])
        #expect(!record.isPending)
        let page = try page(h, record)
        page.refreshContent()
        #expect(buttons(page).isEmpty)
        #expect(texts(page).contains(try #require(ElicitationCardPresentation.outcomeLine(record, local: .none))))
    }

    // MARK: Side by side

    /// The port is part of what is signed. So each place stands on the page as the owner's library spells it, also a single one.
    @Test func thePortOfAPlaceIsShown() throws {
        let file = SignedSample.fixtures.appendingPathComponent("secret-rule-port-v1/permission-card.json")
        let recorded = try BatchFixtures.object(Data(contentsOf: file))
        let served = try Lengths.object(recorded["paired-phone"], "get", "reply", "result")
        let record = try ElicitationRecord(wire: served, vault: SignedSample.home(served))
        let card = try #require(record.permissionCard)
        let places = ["192.0.2.10", "[2001:db8::1]:8443/v1", "api.example.com/v1", "nas.home.example:8443"]
        func destinations(_ row: SignedCard.Row) -> [String] {
            row.secretUseDetails.compactMap { if case let .destination(place, _) = $0 { place } else { nil } }
        }
        #expect(try destinations(#require(card.rows.first)) == places)
        let review = GrantReviewView(clock: { record.createdAtMs ?? 0 }, ownerCheck: .faceID)
        review.show(card, reviewExpiresAtMs: record.expiresAtMs, state: .pending, onApprove: {}, onDecline: {})
        #expect(Set(texts(review)).isSuperset(of: places))

        let one = try JSONDecoder().decode(SignedCard.Row.self, from: Data(#"""
        {"holder": {"computer": {}}, "abilities": [], "methods": [], "signsIn": false, "subject": {"kind": "secret",
         "name": {"id": "key", "namedBy": "", "needsID": true}, "destination": {"key": {"location": "authorization_bearer",
          "rules": [{"host": "api.example.com", "port": 8443, "pathPrefix": "/v1", "text": "api.example.com:8443/v1"}]}}}}
        """#.utf8))
        #expect(destinations(one) == ["api.example.com:8443/v1"])
    }

    /// Draws the page and a `secret_use` card for the same request, light and dark at 402 points. The pictures are written
    /// only with `TEST_RUNNER_MOCK_RENDER_DIR`.
    @Test func bothPagesBesideEachOther() async throws {
        let creature = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 96)).image { _ in
            UIColor(red: 0.95, green: 0.7, blue: 0.35, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 96, height: 96)).fill()
            ("🦊" as NSString).draw(at: CGPoint(x: 18, y: 14), withAttributes: [.font: UIFont.systemFont(ofSize: 56)])
        }
        let directory = Lengths.directory(creature: creature)
        for state in ["once", "lasting", "second-step"] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let h = try await setup()
                let page = SecretGrantCardView(store: h.store, record: h.shown, computerName: "Studio", directory: directory,
                                               clock: { h.clock.date }, ownerCheck: .faceID)
                if state != "once" { page.model.choose(.permanent) }
                if state == "second-step" {
                    let card = try #require(h.shown.permissionCard)
                    let choice = try #require(page.model.current(card.choices))
                    #expect(!page.model.allows(choice))
                }

                let other = try ElicitationRecord(wire: Lengths.secretUse(allLengths: state != "once"))
                let vault = SecretFakeVault(memberID: "fed-computer:10000000000000000000000000000000")
                let session = SecretSessionFixture()
                let store = ElicitationStore(clients: [vault], now: { [clock = h.clock] in clock.date },
                                             makeSecretSession: { session.session(over: $0 as? SecretFakeVault) })
                store.apply(page: ElicitationListPage(records: [other], unreadable: []))
                let model = store.secretUseModel(for: other)
                model.chosenDuration = state == "once" ? .once : .permanent
                if state == "second-step" {
                    await model.allow(other, store: store, computer: "Studio", now: h.clock.date)
                    try #require(model.isConfirmingPermanent)
                }
                let today = SecretUseCardView(store: store, record: other, computerName: "Studio", directory: directory,
                                              clock: { h.clock.date })
                let name = "\(state)-\(style == .dark ? "dark" : "light")"
                try await draw(page, "grant-\(name)", style)
                try await draw(today, "secret-use-\(name)", style)
            }
        }
    }

    private func draw(_ page: UIView, _ name: String, _ style: UIUserInterfaceStyle) async throws {
        let window = UIWindow(windowScene: try scene())
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIViewController()
        window.rootViewController?.view.backgroundColor = AgentPagePalette.UIColors.paper
        window.isHidden = false
        page.frame = CGRect(x: 0, y: 62, width: 402, height: 812)
        window.rootViewController?.view.addSubview(page)
        window.layoutIfNeeded()
        defer {
            page.removeFromSuperview()
            window.isHidden = true
        }
        try await Task.sleep(for: .milliseconds(200))
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(image.count > 10_000, "\(name) drew almost nothing")
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try image.write(to: folder.appendingPathComponent("\(name).png"), options: .atomic)
    }
}
