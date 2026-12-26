import CryptoKit
import Foundation
import SignedKit
import Synchronization
import Testing
@testable import Alfonso

/// Ticks in the review of an installation that count on all computers: what is asked, what is signed, and what goes out.
@MainActor @Suite(.serialized)
struct CatalogReviewGrantTests: AsyncPredicateTestWaits {
    private typealias S = ReviewSamples

    private static let all = [S.first: [S.ada, S.grace], S.second: [S.sam]]
    private static let onlyAda = [S.first: [S.ada], S.second: [String]()]

    // MARK: The recorded calls

    @Test func theAppSaysThatItReadsPromisesAndSignsThem() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        let asked = try #require(await phone.calls(.catalogReviewPrepare).first)
        #expect(asked["accepts"] as? [String] == ["picks.packages", "picks.grant", "flow.growth_text"])
        #expect(CatalogReviewRequest.get("one").params["accepts"] as? [String] == ["picks.packages", "picks.grant", "flow.growth_text"])
        let review = try #require(phone.ready?.review)
        #expect(review.promises?.read.sections.map(\.options) == [[S.ada, S.grace], [S.sam]])
        #expect(phone.model.permissionsToSign == 0 && phone.model.canApprove)
        #expect(await phone.calls(.catalogReviewPickedGrants).isEmpty)
    }

    /// Each recorded installation goes through the app's own client, store and library, and the calls are the recorded ones but for the
    /// key and the signature. The person takes half a minute for the check.
    @Test(arguments: ["one-container", "several-containers-from-a-computer"])
    func theRecordedInstallationsGoOut(_ name: String) async throws {
        let recorded = try S.recorded("apply", name)
        let selections = try #require(recorded.params["selections"] as? [String: [String]])
        let phone = try ReviewPhone(requestKeys: [try #require(recorded.params["request_key"] as? String)])
        let id = try #require(recorded.params["review_id"] as? String)
        try await phone.open(S.review { $0["review_id"] = id })
        await phone.client.script(.catalogReviewPickedGrants, try S.framed(S.picked(selections, reviewID: id)))
        phone.model.setSelections(selections, displayed: phone.model.displayID)
        try await phone.answered()
        let asked = try #require(await phone.calls(.catalogReviewPickedGrants).first)
        #expect(sameJSON(asked, ["review_id": id, "review_digest": recorded.params["review_digest"]!, "selections": selections]))

        await phone.client.script(.catalogReviewApplyChecked, .body(recorded.reply))
        phone.takes(30)
        try await phone.press()
        let sent = await phone.applied()
        #expect(sent.count == 1 && phone.signatures == 1)
        #expect(sameJSON(try S.unsigned(sent[0]), try S.unsigned(recorded.params)))
        #expect(phone.model.state == .outcome(.init(computerKey: ReviewPhone.studio, outcome: .applied(generation: 8), origin: .ownKey)))
    }

    @Test func theRecordedQuestionIsTheAppsOwn() async throws {
        for (name, isList) in [("ticked-fonsos", true), ("no-signature-list", false)] {
            let recorded = try S.recorded("picked-grants", name)
            let phone = try ReviewPhone()
            try await phone.open()
            await phone.client.script(.catalogReviewPickedGrants, .body(recorded.reply))
            phone.model.setSelections(Self.all, displayed: phone.model.displayID)
            try await phone.answered()
            #expect(sameJSON(try #require(await phone.calls(.catalogReviewPickedGrants).first), recorded.params))
            let picked = try #require(phone.model.signing.review.picked)
            #expect(picked.grants.all.map(\.behind) == [S.first, S.first, S.second])
            #expect(picked.grants.all.compactMap(\.grant).flatMap(\.lines).map(\.text)
                    == ["Ada may read mail with Mail.", "Grace may read mail with Mail.", "Sam may read mail with Mail."])
            #expect(phone.model.canApprove == isList)
            #expect(phone.model.signingBlocker == (isList ? nil : .computerTooOld))
        }
    }

    /// Without ticks, and with ticks that promise nothing, everything is as it was before there were permissions to sign.
    @Test func ticksWithoutAPromiseNeedNoSignature() async throws {
        let guest = "agent_00000000000000ff"
        for ticked in [[:], [S.first: [guest]]] {
            let phone = try ReviewPhone(requestKeys: ["plain"])
            try await phone.open(S.review { review in
                try S.changePicks(of: &review) { sections in
                    sections[0]["options"] = try #require(sections[0]["options"] as? [S.Object]) + [["id": guest, "label": "Guest"]]
                    sections[0]["max"] = 3
                }
            })
            phone.model.setSelections(ticked, displayed: phone.model.displayID)
            #expect(phone.model.permissionsToSign == 0 && phone.model.canApprove && phone.model.signing.review.ticks == .nothing)
            await phone.client.script(.catalogReviewApplyChecked, .body(try S.recorded("apply", "one-container").reply))
            await (try #require(phone.model.approve(displayed: phone.model.displayID))).value
            let review = try S.review()
            #expect(sameJSON(try #require(await phone.applied().first), [
                "review_id": review["review_id"]!, "review_digest": review["review_digest"]!, "request_key": "plain",
                "selections": [S.first: ticked[S.first] ?? [], S.second: []],
            ]))
            #expect(phone.signatures == 0)
            #expect(await phone.calls(.catalogReviewPickedGrants).isEmpty)
        }
    }

    /// One tick after another is one question, and an answer for earlier ticks isn't one for these.
    @Test func severalTicksInARowAreOneQuestion() async throws {
        let isOver = Mutex(false)
        let phone = try ReviewPhone(ticksPause: { duration in
            #expect(duration == .milliseconds(300))
            while !isOver.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) }
        })
        try await phone.open()
        await phone.client.script(.catalogReviewPickedGrants, try S.framed(S.picked(Self.all)))
        for ticks in [[S.first: [S.ada]], [S.first: [S.ada, S.grace]], Self.all] {
            phone.model.setSelections(ticks, displayed: phone.model.displayID)
            #expect(phone.model.signing.review.ticks == .reading && !phone.model.canApprove)
        }
        isOver.withLock { $0 = true }
        try await phone.answered()
        #expect(await phone.calls(.catalogReviewPickedGrants).count == 1)
        #expect(phone.model.toSign?.picked.selections == Self.all)
    }

    @Test func anAnswerThatDoesNotFitCanNotBeSigned() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        // It's the answer for one tick more than there are.
        await phone.client.script(.catalogReviewPickedGrants, try S.framed(S.picked(Self.all)))
        phone.model.setSelections([S.first: [S.ada]], displayed: phone.model.displayID)
        try await phone.answered()
        #expect(phone.model.signing.review.ticks == .unreadable && !phone.model.canApprove && phone.model.toSign == nil)

        // The computer didn't answer. Asking again helps.
        phone.model.readTicks()
        try await phone.answered()
        #expect(phone.model.signing.review.ticks == .failed && !phone.model.canApprove)
        await phone.client.script(.catalogReviewPickedGrants, try S.framed(S.picked(Self.onlyAda)))
        phone.model.readTicks()
        try await phone.answered()
        #expect(phone.model.canApprove)
    }

    @Test func aPromiseThatCanNotBeReadMakesTheReviewUnreadable() throws {
        #expect(throws: CatalogReview.ShapeError.invalid("picks.sections.grant")) {
            try CatalogReview.decode(S.bytes(S.review { review in
                try S.changePicks(of: &review) { $0[0]["grant"] = NSNull() }
            }))
        }
        #expect(throws: CatalogReview.ShapeError.invalid("picks.sections.grant")) {
            try CatalogReview.decode(S.bytes(S.review { review in
                try S.changePicks(of: &review) { sections in
                    sections[1]["grant"] = try #require(sections[1]["grant"] as? S.Object).merging(["note": "new"]) { $1 }
                }
            }))
        }
    }

    // MARK: What must never happen

    /// The button was drawn for other ticks, the page isn't in front, or the page changes while the system asks: nothing is signed
    /// for it, or the signature counts for nothing.
    @Test func neverASignatureForWhatWasNotOnThePage() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        try await phone.tick([S.first: [S.ada]])
        let drawn = try #require(phone.model.toSign)
        #expect(phone.model.approve(signing: drawn, reason: "Install", isInFront: { false }) == nil)
        try await phone.tick(Self.all)
        #expect(phone.model.approve(signing: drawn, reason: "Install", isInFront: { true }) == nil)
        #expect(phone.signatures == 0)

        // It was in front at the press, and has gone before the system could ask.
        var isInFront = true
        let both = try #require(phone.model.toSign)
        let press = try #require(phone.model.approve(signing: both, reason: "Install") {
            defer { isInFront = false }
            return isInFront
        })
        await press.value
        #expect(phone.signatures == 0 && phone.model.canApprove)

        let model = phone.model
        phone.whileAsked { model.setSelections([S.first: [S.grace]], displayed: model.displayID) }
        try await phone.press()
        #expect(phone.signatures == 1)
        #expect(await phone.applied().isEmpty && phone.pending == nil)
        #expect(phone.model.signing.problem == "This changed in the meantime.")
        #expect(phone.model.selections == [S.first: [S.grace]] && !phone.model.canApprove)
    }

    @Test func neverAnInstallationWithoutTheSignatureThatItsTicksNeed() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        await phone.client.script(.catalogReviewPickedGrants, .lost)
        phone.model.setSelections([S.first: [S.ada]], displayed: phone.model.displayID)
        // The plain way isn't there for these ticks, neither before the answer nor without one nor with one.
        #expect(phone.model.approve(displayed: phone.model.displayID) == nil && !phone.model.canApprove)
        try await phone.answered()
        #expect(phone.model.approve(displayed: phone.model.displayID) == nil && !phone.model.canApprove)
        try await phone.tick([S.first: [S.ada, S.grace]])
        #expect(phone.model.approve(displayed: phone.model.displayID) == nil && phone.model.canApprove)
        #expect(await phone.applied().isEmpty && phone.pending == nil)

        let review = try #require(phone.ready?.review), target = try #require(phone.ready?.offer.target)
        #expect(throws: CatalogReview.ShapeError.invalidSelections) {
            try review.decision(for: target, selections: Self.onlyAda, nowMilliseconds: 100)
        }
        // A review whose promises nobody has read can't be installed at all.
        let unread = try CatalogReview.decodeWithoutPromises(S.bytes(S.review()))
        #expect(!unread.isReadWhole)
        #expect(throws: CatalogReview.ShapeError.invalid("picks.sections.grant")) {
            try unread.decision(for: target, selections: Self.onlyAda, nowMilliseconds: 100)
        }
    }

    private func signed(_ selections: [String: [String]], on review: CatalogReview) throws -> SignedReviewGrants {
        let reply = try S.bytes(S.picked(selections))
        let picked = try PickedReviewGrants(reply: reply, on: review, selections: selections)
        let toSign = try picked.read.prepare(nowMs: 100, clock: .phone, key: SignedPhone.fingerprint)
        let signature = try SignedPhone.key.signature(for: toSign.bytes).derRepresentation
        return try #require(SignedReviewGrants(picked, toSign, signature: signature, publicKey: SignedPhone.publicKey))
    }

    @Test func neverTheSignatureOfOtherTicksOrOfAnotherReview() throws {
        let review = try CatalogReview.decode(S.bytes(S.review()))
        let target = CatalogReview.DirectTarget(change: .add(name: S.plugin, version: "1.0.0"), kind: .plugin, installedVersion: nil)
        let forAda = try signed(Self.onlyAda, on: review), forGrace = [S.first: [S.grace], S.second: []]
        let good = try review.decision(for: target, selections: Self.onlyAda, signed: forAda, nowMilliseconds: 100)
        #expect(good.signed == forAda.containers && good.signed.count == 1)
        let another = try CatalogReview.decode(S.bytes(S.review { $0["review_id"] = "<review-9>" }))
        for (review, ticks) in [(review, forGrace), (review, Self.all), (review, [S.first: [], S.second: []]), (another, Self.onlyAda)] {
            #expect(throws: CatalogReview.ShapeError.invalidSelections) {
                try review.decision(for: target, selections: ticks, signed: forAda, nowMilliseconds: 100)
            }
        }
        // Somebody else's signature is none.
        let picked = try PickedReviewGrants(reply: S.bytes(S.picked(Self.onlyAda)), on: review, selections: Self.onlyAda)
        let toSign = try picked.read.prepare(nowMs: 100, clock: .phone, key: SignedPhone.fingerprint)
        let wrong = try SignedPhone.key.signature(for: Data("something else".utf8)).derRepresentation
        #expect(SignedReviewGrants(picked, toSign, signature: wrong, publicKey: SignedPhone.publicKey) == nil)
    }

    /// Nobody knows whether the installation has arrived. The phone asks what became of it and never signs or sends it again.
    @Test func neverASecondSignatureAfterALostAnswer() async throws {
        let phone = try ReviewPhone(requestKeys: ["lost"])
        try await phone.open()
        try await phone.tick([S.first: [S.ada]])
        let shown = try #require(phone.model.toSign)
        await phone.client.script(.catalogReviewApplyChecked, .lost)
        phone.takes(5)
        try await phone.press()
        guard case .pending(.ambiguous) = phone.model.state else { Issue.record("\(phone.model.state)"); return }
        #expect(phone.model.approve(signing: shown, reason: "Install", isInFront: { true }) == nil)
        #expect(phone.model.approve(displayed: phone.model.displayID) == nil)
        await phone.client.script(.catalogReviewStatus, try S.framed(["state": "applied", "generation": 8]))
        await (try #require(phone.model.checkStatus())).value
        #expect(try #require(await phone.calls(.catalogReviewStatus).first)["request_key"] as? String == "lost")
        #expect(phone.signatures == 1)
        #expect(await phone.applied().count == 1 && phone.pending == nil)
    }

    @Test func neverAPendingInstallationAfterACancelledCheck() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        try await phone.tick(Self.all)
        let shown = try #require(phone.model.toSign), state = phone.model.state
        phone.phone.approvalMaker.signingRefusal = .authenticationRefused
        try await phone.press()
        #expect(phone.pending == nil && phone.store.links(accountID: ReviewPhone.account).isEmpty)
        #expect(await phone.applied().isEmpty)
        // The page is as it was, and the same button works again.
        #expect(phone.model.state == state && phone.model.toSign == shown && phone.model.canApprove)
        #expect(phone.model.signing.problem == "Verifying it’s you didn’t complete.")
        phone.phone.approvalMaker.signingRefusal = nil
        await phone.client.script(.catalogReviewApplyChecked, .body(try S.recorded("apply", "one-container").reply))
        try await phone.press()
        #expect(await phone.applied().count == 1 && phone.signatures == 1)
    }

    /// The person can take so long that the permissions are over, although the review itself isn't.
    @Test func aSignatureThatComesTooLateGoesNowhere() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        try await phone.tick(Self.all)
        phone.takes(85)
        try await phone.press()
        #expect(phone.signatures == 1)
        #expect(await phone.applied().isEmpty && phone.pending == nil)
        #expect(phone.ready != nil && !phone.model.canApprove)
        #expect(phone.model.signingBlocker == .time(.deliveryOver))
        #expect(phone.model.signing.problem == "This changed in the meantime.")
    }

    /// A new session can mean another key. The computer has to know the one that has signed.
    @Test func aSignatureOfAnEarlierSessionGoesNowhere() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        try await phone.tick([S.first: [S.ada]])
        phone.phone.approvalMaker.onSignature = { [client = phone.client] in client.publishSession(2) }
        try await phone.press()
        #expect(phone.signatures == 1)
        #expect(await phone.applied().isEmpty && phone.pending == nil)
    }

    // MARK: Refusals

    /// The computer sees other permissions behind the ticks than those that were signed. The review is read again, the ticks stay, and
    /// what they allow is asked for anew. Only a new press signs again.
    @Test func containersThatDoNotFitAreReadLikeAChangedReview() async throws {
        let phone = try ReviewPhone(requestKeys: ["mismatch", "next"])
        try await phone.open()
        try await phone.tick(Self.all)
        await phone.client.script(.catalogReviewApplyChecked, .body(try S.recorded("apply", "grant-containers-mismatch").reply))
        await phone.client.script(.catalogReviewGet, try S.framed(S.review()))
        await phone.client.script(.catalogReviewPickedGrants, try S.framed(S.picked(Self.all)))
        try await phone.press()
        try await readTestProgress("The review wasn't read again: \(phone.model.state)") { phone.ready != nil && phone.model.canApprove }
        #expect(try #require(await phone.calls(.catalogReviewGet).first)["review_id"] as? String == "<review-1>")
        #expect(phone.model.selections == Self.all && phone.ready?.previous == nil)
        #expect(phone.model.signing.problem == "This changed in the meantime.")
        #expect(await phone.calls(.catalogReviewPickedGrants).count == 2)
        #expect(await phone.applied().count == 1 && phone.signatures == 1)

        await phone.client.script(.catalogReviewApplyChecked, .body(try S.recorded("apply", "one-container").reply))
        try await phone.press()
        #expect(await phone.applied().map { $0["request_key"] as? String } == ["mismatch", "next"] && phone.signatures == 2)
    }

    /// The new review stands in the refusal, but not in the computer's own bytes. One that promises something is read from the
    /// computer, once.
    @Test func aChangedReviewIsReadFromTheComputerAndKeepsTheTicksThatItStillOffers() async throws {
        let recorded = try S.recorded("apply", "review-changed")
        var refusal = try BatchFixtures.object(recorded.reply)
        let changed = try S.real(#require(refusal["detail"] as? S.Object)) { review in
            // Grace isn't offered any more.
            try S.changePicks(of: &review) { sections in
                sections[0]["options"] = try #require(sections[0]["options"] as? [S.Object]).filter { $0["id"] as? String == S.ada }
                sections[0]["max"] = 1
                var grant = try #require(sections[0]["grant"] as? S.Object)
                grant["records"] = Array(try #require(grant["records"] as? [S.Object]).prefix(1))
                sections[0]["grant"] = grant
            }
        }
        refusal["detail"] = changed
        for isAnswered in [true, false] {
            let phone = try ReviewPhone()
            try await phone.open()
            try await phone.tick(Self.all)
            await phone.client.script(.catalogReviewApplyChecked, .body(try S.bytes(refusal)))
            if isAnswered { await phone.client.script(.catalogReviewGet, try S.framed(changed)) }
            try await phone.press()
            try await readTestProgress("The changed review wasn't read: \(phone.model.state)") { phone.model.state != .checking }
            let asked = await phone.calls(.catalogReviewGet)
            #expect(asked.map { $0["review_id"] as? String } == ["<review-4>"])
            guard isAnswered else {
                // The old review is never shown as the current one.
                guard case let .failed(.refused(why), .checkAgain) = phone.model.state else { Issue.record("\(phone.model.state)"); continue }
                #expect(why.explanation(on: "Studio") == "The review changed. Check the packages again.")
                continue
            }
            #expect(phone.ready?.review.identity.id == "<review-4>" && phone.ready?.review.isReadWhole == true)
            #expect(phone.model.selections == [S.first: [S.ada], S.second: [S.sam]])
            #expect(phone.model.signing.problem == "This changed in the meantime.")
            try await phone.answered()
            let questions = await phone.calls(.catalogReviewPickedGrants)
            #expect(questions.count == 2 && questions.last?["review_id"] as? String == "<review-4>")
            #expect(phone.signatures == 1)
            #expect(await phone.applied().count == 1 && !phone.model.canApprove)
        }
    }

    /// The question about the ticks can be the first to hear that the review isn't the current one.
    @Test func aReviewThatIsOverIsNotAskedAboutAgain() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        await phone.client.script(.catalogReviewPickedGrants, .refusal("review_expired"))
        phone.model.setSelections([S.first: [S.ada]], displayed: phone.model.displayID)
        try await readTestProgress("The refusal wasn't taken: \(phone.model.state)") { phone.ready == nil }
        guard case let .failed(.read(.refused(why)), .checkAgain) = phone.model.state else { Issue.record("\(phone.model.state)"); return }
        #expect(why.kind == .expired)
    }

    // MARK: What stops a signature

    @Test func moreThanEveryComputerTakesAtOnceIsSaidBeforeThePress() async throws {
        let most = ChoiceGrants.mostPicked
        #expect(most == 32) // The library takes 64, but older modules refuse such a signature.
        let phone = try ReviewPhone()
        try await phone.open(S.review(fonsos: most + 1))
        let picks = try #require(phone.ready?.review.picks)
        var ticks = Dictionary(uniqueKeysWithValues: picks.map { ($0.key, $0.options.map(\.id)) })
        phone.model.setSelections(ticks, displayed: phone.model.displayID)
        #expect(phone.model.permissionsToSign == most + 1 && phone.model.signingBlocker == .tooMany && !phone.model.canApprove)
        // Nobody asks the computer about that many.
        #expect(phone.model.signing.review.ticks == .nothing)
        #expect(ChoiceBlocker.tooMany.line(computer: "Studio")
                == "Too many at once. Untick some, then allow the rest on the plugin's page.")
        ticks[S.first]?.removeLast()
        phone.model.setSelections(ticks, displayed: phone.model.displayID)
        #expect(phone.model.permissionsToSign == most && phone.model.signingBlocker == nil && phone.model.signing.review.ticks == .reading)
    }

    @Test func theSizeOfTheCallIsKnownBeforeThePress() async throws {
        let phone = try ReviewPhone()
        try await phone.open()
        try await phone.tick(Self.all)
        let size = try #require(phone.model.toSign).picked.callSize
        await phone.client.script(.catalogReviewApplyChecked, .body(try S.recorded("apply", "one-container").reply))
        try await phone.press()
        let sent = try JSONSerialization.data(withJSONObject: #require(await phone.applied().first)).count
        #expect(sent <= size && size < sent + 10_000)
        #expect(CatalogReviewRequest.Apply.mostBytes == 1_048_576)
    }

    @Test func aPhoneThatCanNotSignSaysWhy() async throws {
        let noPasscode = try ReviewPhone(passcode: false)
        try await noPasscode.open()
        try await noPasscode.tick([S.first: [S.ada]])
        #expect(noPasscode.model.signingBlocker == .noPasscode && !noPasscode.model.canApprove)

        let unknown = try ReviewPhone()
        try await unknown.open(registers: false)
        try await unknown.tick([S.first: [S.ada]])
        #expect(unknown.model.signingBlocker == .keyNotKnown && !unknown.model.canApprove)
        try await unknown.phone.register()
        #expect(unknown.model.signingBlocker == nil && unknown.model.canApprove)

        // Without these ticks it can install all the same.
        unknown.model.setSelections([:], displayed: unknown.model.displayID)
        #expect(unknown.model.canApprove && unknown.model.permissionsToSign == 0)
    }
}
