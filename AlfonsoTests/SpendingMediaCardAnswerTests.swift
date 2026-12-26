import Foundation
import Testing
import UIKit
@testable import Alfonso

/// What a tap on a media spending card may send: the recorded choices through
/// the existing confirmation or owner check, and nothing but the exact decline
/// from a marked card this build can't read exactly.
@MainActor @Suite(.serialized)
struct SpendingMediaCardAnswerTests {
    typealias Sample = SpendingMediaCardTests.Sample

    private actor OwnerCheck: OperatorAuthenticating {
        let client: SpendingMediaConsentClient
        private(set) var attempts = 0
        init(client: SpendingMediaConsentClient) { self.client = client }

        func authenticate(action: OperatorAction) async throws {
            #expect(action == .approveConsent)
            #expect(await client.answers.isEmpty)
            attempts += 1
            if attempts == 1 { throw CancellationError() }
        }
    }

    /// The recorded request's params, which the phone's request must carry
    /// unchanged; the phone adds only the card features it declares.
    private func recordedParams(_ sample: Sample) throws -> [String: String] {
        let request = try #require(JSONSerialization.jsonObject(with: SpendingMediaCardTests.bytes(sample, "answer-request")) as? [String: Any])
        #expect(request["method"] as? String == FedOperation.consentAnswer.rawValue)
        return try #require(request["params"] as? [String: String])
    }

    private func sent(_ call: SpendingMediaConsentClient.Call) -> [String: String] {
        call.params.compactMapValues { $0 as? String }
    }

    @Test(arguments: Sample.allCases)
    func approvalFollowsTheServedCheckAndSendsTheRecordedRequest(_ sample: Sample) async throws {
        let client = SpendingMediaConsentClient()
        let check = OwnerCheck(client: client)
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt }, consentAuthenticator: check)
        let card = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes(sample, "list-reply"), client: client, store: store)
        #expect(card.requirePresence == sample.recordedCheck)
        let allow = try #require(card.option(id: "allow_once"))

        // The first tap either arms the button or opens a check that the
        // person cancels. Neither is permission to send an answer.
        await store.tap(allow, on: card)
        #expect(await check.attempts == (sample.recordedCheck ? 1 : 0))
        #expect(store.isArmed(choiceID: "allow_once", cardKey: card.id) == !sample.recordedCheck)
        #expect(await client.answers.isEmpty)

        await client.enqueue(.consentAnswer, try SpendingMediaCardTests.bytes(sample, "answer-reply"))
        await store.tap(allow, on: card)
        let answers = await client.answers
        try #require(answers.count == 1)
        let expected = try recordedParams(sample)
        #expect(await check.attempts == (sample.recordedCheck ? 2 : 0))
        #expect(sent(answers[0]) == expected)
        #expect(expected[ElicitationWireKeys.paramUserPresence] == (sample.recordedCheck ? "verified" : nil))
        #expect(answers[0].params[ElicitationWireKeys.paramClientFeatures] as? [String] == CingulateClientFeatures.declared)
        #expect(Set(answers[0].params.keys) == Set(expected.keys).union([ElicitationWireKeys.paramClientFeatures]))
        #expect(store.failure == nil)
        #expect(store.localState(id: card.id) == .answeredHere)
        let settled = try #require(store.record(id: card.id))
        #expect(settled.spendingMedia == card.spendingMedia)
        #expect(ElicitationCardPresentation.outcomeLine(settled, local: .answeredHere) == "You chose: Approve once")
    }

    @Test(arguments: Sample.allCases)
    func denyGoesOutOnTheFirstTap(_ sample: Sample) async throws {
        let client = SpendingMediaConsentClient()
        let check = OwnerCheck(client: client)
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt }, consentAuthenticator: check)
        let card = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes(sample, "list-reply"), client: client, store: store)
        #expect(ElicitationCardPresentation.defaultLine(card) == "If you don't answer: Deny")
        await store.tap(try #require(card.option(id: "deny")), on: card)
        #expect(await check.attempts == 0)
        let answers = await client.answers
        try #require(answers.count == 1)
        #expect(sent(answers[0]) == ["elicitationId": card.elicitationID, "choiceId": "deny"])
        #expect(answers[0].params[ElicitationWireKeys.paramUserPresence] == nil)
    }

    /// An older card can require a check even for an ordinary request. The
    /// served flag wins over what the tracker would file today.
    @Test func aCardThatRequiresPresenceTakesTheOwnerCheck() async throws {
        var served = try SpendingMediaCardTests.served(.defaultAsk)
        served["requirePresence"] = true
        let client = SpendingMediaConsentClient()
        let check = OwnerCheck(client: client)
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt }, consentAuthenticator: check)
        let card = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.listReply(served), client: client, store: store)
        #expect(card.requirePresence)
        #expect(card.spendingMedia != nil)
        let allow = try #require(card.option(id: "allow_once"))

        await store.tap(allow, on: card)
        #expect(await check.attempts == 1)
        #expect(!store.isArmed(choiceID: "allow_once", cardKey: card.id))
        #expect(await client.answers.isEmpty)

        await client.enqueue(.consentAnswer, try SpendingMediaCardTests.bytes(.defaultAsk, "answer-reply"))
        await store.tap(allow, on: card)
        #expect(await check.attempts == 2)
        let answers = await client.answers
        try #require(answers.count == 1)
        #expect(sent(answers[0]) == ["elicitationId": card.elicitationID, "choiceId": "allow_once", "userPresence": "verified"])
    }

    @Test func anExpiredCardCannotBeAnswered() async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        var served = try SpendingMediaCardTests.served(.defaultAsk)
        served["state"] = "expired"
        let card = try ElicitationRecord(wire: served)
        #expect(card.spendingMedia != nil)
        #expect(!store.canAnswer(card))
        await store.tap(try #require(card.option(id: "allow_once")), on: card)
        await store.tap(try #require(card.option(id: "allow_once")), on: card)
        await store.tap(try #require(card.option(id: "deny")), on: card)
        #expect(await client.answers.isEmpty)
        #expect(ElicitationCardPresentation.outcomeLine(card, local: .none) == "Expired without an answer")
    }

    /// The two limit cards keep their own path on the phone: the owner's
    /// check, then the recorded request with its presence mark.
    @Test(arguments: ["alfonso-limit", "overall-limit"])
    func limitCardsStillTakeTheOwnerCheckOnThePhone(_ name: String) async throws {
        let client = SpendingMediaConsentClient()
        let check = OwnerCheck(client: client)
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt }, consentAuthenticator: check)
        let card = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes("\(name)-phone-list-reply"), client: client, store: store)
        #expect(card.spendingMedia == nil && !card.spendingMediaMarked && card.requirePresence)
        let allow = try #require(card.option(id: "allow_once"))
        await store.tap(allow, on: card)
        #expect(await client.answers.isEmpty)
        await client.enqueue(.consentAnswer, try SpendingMediaCardTests.bytes("\(name)-phone-answer-reply"))
        await store.tap(allow, on: card)
        #expect(await check.attempts == 2)
        let answers = await client.answers
        try #require(answers.count == 1)
        let request = try #require(JSONSerialization.jsonObject(with: SpendingMediaCardTests.bytes("\(name)-phone-answer-request")) as? [String: Any])
        #expect(sent(answers[0]) == (try #require(request["params"] as? [String: String])))
        #expect(answers[0].params[ElicitationWireKeys.paramClientFeatures] as? [String] == CingulateClientFeatures.declared)
        #expect(store.localState(id: card.id) == .answeredHere)
        #expect(ElicitationCardPresentation.outcomeLine(try #require(store.record(id: card.id)), local: .answeredHere)
                == "You chose: Allow once")
    }

    // MARK: The same card id served with other terms

    /// The default-ask card as recorded, with one change.
    private func served(_ change: (inout [String: Any], inout [String: Any]) -> Void) throws -> [String: Any] {
        var card = try SpendingMediaCardTests.served(.defaultAsk)
        var scope = try #require(card["scope"] as? [String: Any])
        var media = try #require(scope["media"] as? [String: Any])
        change(&card, &media)
        scope["media"] = media
        card["scope"] = scope
        return card
    }

    /// A ceiling one nanodollar higher, under the same id, choices and round.
    private func repriced() throws -> [String: Any] {
        try served { _, media in media["max_cost_nanos"] = 1_680_000_001 }
    }

    /// Waits at most five seconds for `condition`.
    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw WaitExpired()
    }

    private struct WaitExpired: Error {}

    /// A press on the card as first shown can't arm the card re-served with a
    /// price one nanodollar higher: the next press only arms it, and nothing
    /// leaves the phone until it is pressed once more.
    @Test func aPressOnTheOldPriceDoesNotArmTheNewOne() async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        let first = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes(.defaultAsk, "list-reply"), client: client, store: store)
        await store.tap(try #require(first.option(id: "allow_once")), on: first)
        #expect(store.isArmed(choiceID: "allow_once", cardKey: first.id))

        let second = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.listReply(repriced()), client: client, store: store)
        #expect(second.id == first.id && second.round == first.round && second.options == first.options)
        #expect(second.spendingMedia?.maximumNanos == 1_680_000_001)
        #expect(second != first)
        #expect(!store.isArmed(choiceID: "allow_once", cardKey: second.id))

        let allow = try #require(second.option(id: "allow_once"))
        await store.tap(allow, on: second)
        #expect(store.isArmed(choiceID: "allow_once", cardKey: second.id))
        #expect(await client.answers.isEmpty)

        await client.enqueue(.consentAnswer, try SpendingMediaCardTests.bytes(.defaultAsk, "answer-reply"))
        await store.tap(allow, on: second)
        #expect(await client.answers.count == 1)
    }

    /// The second press has been made and the answer is waiting to leave when
    /// the card is re-served with another price: the write is vetoed.
    @Test func aNewPriceVetoesAnApprovalWaitingToLeave() async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        let card = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes(.defaultAsk, "list-reply"), client: client, store: store)
        let allow = try #require(card.option(id: "allow_once"))
        await store.tap(allow, on: card)
        await client.holdAnswers()
        let pressed = Task { await store.tap(allow, on: card) }
        try await waitUntil { await client.isHoldingAnswer }

        await client.enqueue(.consentListPending, try SpendingMediaCardTests.listReply(repriced()))
        _ = await store.refresh()
        #expect(store.record(id: card.id)?.spendingMedia?.maximumNanos == 1_680_000_001)
        await client.release()
        await pressed.value
        #expect(await client.vetoes == 1)
        #expect(await client.answers.isEmpty)
    }

    /// The same card re-served now requiring the owner's check: the press
    /// armed on the first copy doesn't carry over, the next press asks for the
    /// check, and a cancelled check sends nothing.
    @Test func aCheckRequiredBetweenPressesIsNeverSkipped() async throws {
        let client = SpendingMediaConsentClient()
        let check = OwnerCheck(client: client)
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt }, consentAuthenticator: check)
        let first = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes(.defaultAsk, "list-reply"), client: client, store: store)
        #expect(!first.requirePresence)
        await store.tap(try #require(first.option(id: "allow_once")), on: first)
        #expect(store.isArmed(choiceID: "allow_once", cardKey: first.id))

        let second = try await SpendingMediaCardTests.pending(
            SpendingMediaCardTests.listReply(served { card, _ in card["requirePresence"] = true }), client: client, store: store)
        #expect(second.id == first.id && second.requirePresence)
        await store.tap(try #require(second.option(id: "allow_once")), on: second)
        #expect(await check.attempts == 1)
        #expect(await client.answers.isEmpty)
        #expect(!store.isArmed(choiceID: "allow_once", cardKey: second.id))
    }

    @Test(arguments: [false, true])
    func anApprovalPastItsDeadlineIsNeitherArmedNorChecked(_ presence: Bool) async throws {
        let client = SpendingMediaConsentClient()
        let check = OwnerCheck(client: client)
        // One millisecond past the recorded expiry, with the card still pending.
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 86_410.001) }, consentAuthenticator: check)
        let card = try await SpendingMediaCardTests.pending(
            SpendingMediaCardTests.listReply(served { card, _ in if presence { card["requirePresence"] = true } }), client: client, store: store)
        let allow = try #require(card.option(id: "allow_once"))
        await store.tap(allow, on: card)
        await store.tap(allow, on: card)
        #expect(!store.isArmed(choiceID: "allow_once", cardKey: card.id))
        #expect(await check.attempts == 0)
        #expect(await client.answers.isEmpty)
    }

    // MARK: The card's own buttons

    /// Shows `card` on its approval page and returns the page's card view.
    private func show(_ card: ElicitationRecord, store: ElicitationStore, at now: Date) throws
        -> (view: ElicitationCardView, close: () -> Void) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        let view = ElicitationCardView(store: store, record: card, clock: { now })
        window.rootViewController = ApprovalCardTestHost(view, asker: AskAsker.resolve(card, in: AgentCreatureDirectory()))
        window.makeKeyAndVisible()
        view.refreshContent()
        window.layoutIfNeeded()
        return (view, { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() })
    }

    /// The drawn button whose spoken label is `label`, after the card redraws.
    private func button(_ label: String, in view: ElicitationCardView) -> AskPageButton? {
        view.refreshContent()
        view.window?.layoutIfNeeded()
        func find(_ root: UIView) -> AskPageButton? {
            if let button = root as? AskPageButton, button.accessibilityLabel == label { return button }
            return root.subviews.lazy.compactMap(find).first
        }
        return find(view)
    }

    @Test func pressingApproveTwiceSendsTheRecordedApproval() async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        let card = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes(.defaultAsk, "list-reply"), client: client, store: store)
        let shown = try show(card, store: store, at: SpendingMediaCardTests.filedAt)
        defer { shown.close() }

        try #require(button("Approve once", in: shown.view)).sendActions(for: .touchUpInside)
        try await waitUntil { store.isArmed(choiceID: "allow_once", cardKey: card.id) }
        #expect(await client.answers.isEmpty)

        await client.enqueue(.consentAnswer, try SpendingMediaCardTests.bytes(.defaultAsk, "answer-reply"))
        try #require(button("Approve once, Tap again to allow", in: shown.view)).sendActions(for: .touchUpInside)
        try await waitUntil { await client.answers.count == 1 }
        let answers = await client.answers
        #expect(sent(answers[0]) == (try recordedParams(.defaultAsk)))
        try await waitUntil { store.localState(id: card.id) == .answeredHere }
    }

    @Test func pressingDenySendsTheDeclineAtOnce() async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        let card = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes(.defaultAsk, "list-reply"), client: client, store: store)
        let shown = try show(card, store: store, at: SpendingMediaCardTests.filedAt)
        defer { shown.close() }
        try #require(button("Deny", in: shown.view)).sendActions(for: .touchUpInside)
        try await waitUntil { await client.answers.count == 1 }
        #expect(sent(await client.answers[0]) == ["elicitationId": card.elicitationID, "choiceId": "deny"])
    }

    /// At its deadline the card draws both choices as unavailable, and
    /// neither the button nor the store will arm Approve once.
    @Test func atItsDeadlineApproveIsNotOffered() async throws {
        let deadline = Date(timeIntervalSince1970: 86_410)
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { deadline })
        let card = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes(.defaultAsk, "list-reply"), client: client, store: store)
        #expect(card.expiresAtMs == 86_410_000)
        let shown = try show(card, store: store, at: deadline)
        defer { shown.close() }
        let approve = try #require(button("Approve once", in: shown.view))
        #expect(!approve.isEnabled)
        #expect(approve.accessibilityTraits.contains(.notEnabled))
        #expect(!approve.accessibilityActivate())
        let deny = try #require(button("Deny", in: shown.view))
        #expect(!deny.isEnabled)
        #expect(deny.accessibilityTraits.contains(.notEnabled))
        #expect(!deny.accessibilityActivate())
        await store.tap(try #require(card.option(id: "allow_once")), on: card)
        #expect(!store.isArmed(choiceID: "allow_once", cardKey: card.id))
        #expect(button("Approve once, Tap again to allow", in: shown.view) == nil)
        #expect(await client.answers.isEmpty)
    }

    /// A clock a test moves by hand, read by the store and the card alike.
    private final class Clock: Sendable {
        private let date: Mutex<Date>
        var now: Date {
            get { date.withLock { $0 } }
            set { date.withLock { $0 = newValue } }
        }
        init(_ now: Date) { date = Mutex(now) }
    }

    /// Shows `card` with a clock the test moves.
    private func show(_ card: ElicitationRecord, store: ElicitationStore, clock: Clock, height: CGFloat = 852) throws
        -> (view: ElicitationCardView, close: () -> Void) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: height)
        let view = ElicitationCardView(store: store, record: card, clock: { clock.now })
        window.rootViewController = ApprovalCardTestHost(view, asker: AskAsker.resolve(card, in: AgentCreatureDirectory()))
        window.makeKeyAndVisible()
        view.refreshContent()
        window.layoutIfNeeded()
        return (view, { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() })
    }

    /// The button whose spoken label is `label`, as the card last drew it.
    private func drawn(_ label: String, in view: UIView) -> AskPageButton? {
        view.window?.layoutIfNeeded()
        if let button = view as? AskPageButton, button.accessibilityLabel == label { return button }
        return view.subviews.lazy.compactMap { self.drawn(label, in: $0) }.first
    }

    /// Let pending main-actor tap tasks and their redraws run before inspecting the card.
    private func settle() async {
        await WatchTestSupport.settle()
    }

    /// Armed before the deadline, the card passes it on the page's own
    /// one-second tick: both choices turn unavailable, the armed hint goes,
    /// and no button drawn before or after sends anything.
    @Test func anArmedApprovalEndsAtTheDeadline() async throws {
        let clock = Clock(SpendingMediaCardTests.filedAt)
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { clock.now })
        let card = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes(.defaultAsk, "list-reply"), client: client, store: store)
        let shown = try show(card, store: store, clock: clock)
        defer { shown.close() }
        try #require(drawn("Approve once", in: shown.view)).sendActions(for: .touchUpInside)
        try await waitUntil { store.isArmed(choiceID: "allow_once", cardKey: card.id) }
        try await waitUntil { self.drawn("Approve once, Tap again to allow", in: shown.view) != nil }
        let armed = try #require(drawn("Approve once, Tap again to allow", in: shown.view))
        let deny = try #require(drawn("Deny", in: shown.view))
        #expect(armed.isEnabled && deny.isEnabled)

        clock.now = Date(timeIntervalSince1970: 86_410)
        shown.view.secondDidChange()
        #expect(drawn("Approve once, Tap again to allow", in: shown.view) == nil)
        #expect(!UIKitComparison.visibleTexts(in: try #require(shown.view.window)).contains { $0.contains("Tap again") })
        let approveNow = try #require(drawn("Approve once", in: shown.view))
        let denyNow = try #require(drawn("Deny", in: shown.view))
        for button in [approveNow, denyNow] {
            #expect(!button.isEnabled)
            #expect(button.accessibilityTraits.contains(.notEnabled))
        }
        for button in [armed, deny, approveNow, denyNow] { button.sendActions(for: .touchUpInside) }
        await settle()
        #expect(await client.answers.isEmpty)
        #expect(await client.vetoes == 0)
    }

    /// A marked card that can only be declined offers its decline until the
    /// deadline and no longer after it, even from the button drawn before.
    @Test func aDeclineOnlyCardEndsAtTheDeadline() async throws {
        let clock = Clock(SpendingMediaCardTests.filedAt)
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { clock.now })
        let card = try await SpendingMediaCardTests.pending(
            SpendingMediaCardTests.listReply(SpendingMediaCardTests.damaged(.defaultAsk, id: "el-media-decline", deny: true)),
            client: client, store: store)
        #expect(card.spendingMediaSafeDecline != nil)
        let shown = try show(card, store: store, clock: clock)
        defer { shown.close() }
        let before = try #require(drawn("Don't allow", in: shown.view))
        #expect(before.isEnabled)

        clock.now = Date(timeIntervalSince1970: 86_410)
        shown.view.secondDidChange()
        let after = try #require(drawn("Don't allow", in: shown.view))
        #expect(!after.isEnabled && after.accessibilityTraits.contains(.notEnabled))
        for button in [before, after] { button.sendActions(for: .touchUpInside) }
        await settle()
        #expect(await client.answers.isEmpty)
        #expect(await client.vetoes == 0)
    }

    /// Two quick taps on Approve once before the card redraws: the first
    /// arms it, and the second, made on the button still drawn unarmed, is
    /// not taken as the confirmation. The armed button then confirms.
    @Test func aQuickSecondTapOnTheUnarmedButtonDoesNotConfirm() async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        let card = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes(.defaultAsk, "list-reply"), client: client, store: store)
        let shown = try show(card, store: store, at: SpendingMediaCardTests.filedAt)
        defer { shown.close() }
        let approve = try #require(drawn("Approve once", in: shown.view))
        approve.sendActions(for: .touchUpInside)
        approve.sendActions(for: .touchUpInside)
        // Wait for the first tap to arm the card, or for the second to send.
        try await waitUntil {
            if store.isArmed(choiceID: "allow_once", cardKey: card.id) { return true }
            return !(await client.answers.isEmpty)
        }
        await settle()
        #expect(await client.answers.isEmpty, "the second tap on the unarmed button confirmed the approval")
        #expect(store.isArmed(choiceID: "allow_once", cardKey: card.id))

        await client.enqueue(.consentAnswer, try SpendingMediaCardTests.bytes(.defaultAsk, "answer-reply"))
        try await waitUntil { self.drawn("Approve once, Tap again to allow", in: shown.view) != nil }
        try #require(drawn("Approve once, Tap again to allow", in: shown.view)).sendActions(for: .touchUpInside)
        try await waitUntil { await client.answers.count == 1 }
    }

    /// Buttons drawn for the card as first served, still on hand after the
    /// same card is re-served one nanodollar dearer, send and arm nothing.
    @Test func buttonsDrawnForEarlierTermsDoNothing() async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        let first = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes(.defaultAsk, "list-reply"), client: client, store: store)
        let shown = try show(first, store: store, at: SpendingMediaCardTests.filedAt)
        defer { shown.close() }
        let approve = try #require(drawn("Approve once", in: shown.view))
        let deny = try #require(drawn("Deny", in: shown.view))
        let second = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.listReply(repriced()), client: client, store: store)
        #expect(second.id == first.id && second != first)
        shown.view.update(second)
        for button in [approve, deny] { button.sendActions(for: .touchUpInside) }
        await settle()
        #expect(!store.isArmed(choiceID: "allow_once", cardKey: second.id))
        #expect(await client.answers.isEmpty)
        // The button drawn for the new terms arms the new card.
        try #require(drawn("Approve once", in: shown.view)).sendActions(for: .touchUpInside)
        try await waitUntil { store.isArmed(choiceID: "allow_once", cardKey: second.id) }
    }

    /// Whether the "Model" fact label sits wholly inside the visible part of
    /// the card.
    private func modelFactIsVisible(in view: ElicitationCardView) throws -> Bool {
        view.window?.layoutIfNeeded()
        func find(_ root: UIView) -> UILabel? {
            if let label = root as? UILabel, label.text == "Model" { return label }
            return root.subviews.lazy.compactMap(find).first
        }
        let label = try #require(find(view))
        let frame = label.convert(label.bounds, to: view)
        let top = view.contentOffset.y + view.adjustedContentInset.top
        let bottom = view.contentOffset.y + view.bounds.height - view.adjustedContentInset.bottom
        return frame.minY >= top && frame.maxY <= bottom
    }

    /// Scrolled down to the choices, the person sees the facts again when the
    /// same card comes back with another price or now needs the owner's
    /// check. The same card read again, or a countdown tick, doesn't move it.
    @Test(arguments: ["price", "owner check"])
    func newTermsBringTheFactsBackIntoView(_ change: String) async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        let first = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.bytes(.defaultAsk, "list-reply"), client: client, store: store)
        let shown = try show(first, store: store, clock: Clock(SpendingMediaCardTests.filedAt), height: 420)
        defer { shown.close() }
        let view = shown.view
        // Let the first draw's follow-up reads (names, the arm) redraw first.
        await settle()
        view.window?.layoutIfNeeded()
        let bottom = view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height
        try #require(bottom > 0, "the card fits its window, so nothing can be off-screen")
        view.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        view.window?.layoutIfNeeded()
        let before = view.contentOffset.y
        try #require(!(try modelFactIsVisible(in: view)), "the facts are still in view at the bottom")

        view.update(first)
        view.secondDidChange()
        view.window?.layoutIfNeeded()
        #expect(view.contentOffset.y == before, "moved from \(before) to \(view.contentOffset.y)")

        let terms = change == "price" ? try repriced() : try served { card, _ in card["requirePresence"] = true }
        let second = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.listReply(terms), client: client, store: store)
        #expect(second.id == first.id && second != first)
        view.update(second)
        #expect(try modelFactIsVisible(in: view), "the new terms stayed off-screen")
    }

    /// A marked card with no exact decline draws no answer group and says it
    /// can't be answered here, keeping its served words and facts.
    @Test func aCardWithNothingToOfferSaysSo() async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        let card = try await SpendingMediaCardTests.pending(
            SpendingMediaCardTests.listReply(SpendingMediaCardTests.damaged(.defaultAsk, id: "el-media-none", deny: false)),
            client: client, store: store)
        #expect(card.spendingMediaUnanswerable)
        let shown = try show(card, store: store, at: SpendingMediaCardTests.filedAt)
        defer { shown.close() }
        let window = try #require(shown.view.window)
        let text = UIKitComparison.visibleTexts(in: window)
        #expect(text.contains(SpendingMediaCardWords.unanswerable))
        #expect(text.contains(card.prompt))
        #expect(!text.contains(ConfigPlanCard.unreadable))
        #expect(!text.contains { $0.uppercased() == "YOUR ANSWER" })
        func buttons(_ root: UIView) -> [AskPageButton] {
            (root as? AskPageButton).map { [$0] } ?? root.subviews.flatMap(buttons)
        }
        #expect(!buttons(shown.view).contains { ["Allow once", "Don't allow", "Approve once", "Deny"].contains($0.accessibilityLabel ?? "") })
        #expect(await client.answers.isEmpty)
    }

    /// An owner check that pauses until the test lets it finish.
    private actor PausedCheck: OperatorAuthenticating {
        private var waiting: CheckedContinuation<Void, Never>?
        private(set) var entered = 0
        var isWaiting: Bool { waiting != nil }

        func authenticate(action: OperatorAction) async throws {
            entered += 1
            await withCheckedContinuation { waiting = $0 }
        }

        func finish() {
            waiting?.resume()
            waiting = nil
        }
    }

    /// The person passes the owner check, but the card was re-served with
    /// another price while the check was open: nothing is sent.
    @Test func newTermsDuringTheOwnerCheckSendNothing() async throws {
        let client = SpendingMediaConsentClient()
        let check = PausedCheck()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt }, consentAuthenticator: check)
        let card = try await SpendingMediaCardTests.pending(
            SpendingMediaCardTests.listReply(served { card, _ in card["requirePresence"] = true }), client: client, store: store)
        let allow = try #require(card.option(id: "allow_once"))
        let pressed = Task { await store.tap(allow, on: card) }
        try await waitUntil { await check.isWaiting }

        await client.enqueue(.consentListPending, try SpendingMediaCardTests.listReply(served { card, media in
            card["requirePresence"] = true
            media["max_cost_nanos"] = 1_680_000_001
        }))
        #expect(await store.refresh())
        #expect(store.record(id: card.id)?.spendingMedia?.maximumNanos == 1_680_000_001)
        await check.finish()
        await pressed.value
        #expect(await check.entered == 1)
        #expect(await client.answers.isEmpty)
        #expect(await client.vetoes == 0)
    }

    // MARK: Marked cards this build can't read exactly

    struct Damage: CustomTestStringConvertible, Sendable {
        let name: String
        /// Whether the card still offers its exact decline.
        let declines: Bool
        let change: @Sendable (inout [String: Any]) -> Void
        /// The recorded card the change is made to.
        var base: Sample = .defaultAsk
        var testDescription: String { name }

        func on(_ sample: Sample) -> Self {
            var copy = self
            copy.base = sample
            return copy
        }

        /// Changes one entry of the media scope's `allowances` or `limits`.
        static func entry(_ name: String, _ list: String, _ index: Int,
                          _ change: @escaping @Sendable (inout [String: Any]) -> Void) -> Self {
            .media(name) { media in
                var entries = media[list] as? [[String: Any]] ?? []
                if entries.indices.contains(index) { change(&entries[index]) }
                media[list] = entries
            }
        }

        /// Changes the deciding rule.
        static func rule(_ name: String, _ change: @escaping @Sendable (inout [String: Any]) -> Void) -> Self {
            .media(name) { media in
                var rule = media["rule"] as? [String: Any] ?? [:]
                change(&rule)
                media["rule"] = rule
            }
        }

        /// A crossed ordinary limit, as Astrocyte files one.
        static func limit(_ scope: String, id: String?) -> [String: Any] {
            var limit: [String: Any] = ["scope": scope, "period": "day", "limit_nanos": 2_000_000_000,
                                        "remaining_nanos": 320_000_000, "spent_nanos": 1_680_000_000]
            limit["id"] = id
            return limit
        }

        static func media(_ name: String, declines: Bool = true, _ change: @escaping @Sendable (inout [String: Any]) -> Void) -> Self {
            Self(name: name, declines: declines) { card in
                var scope = card["scope"] as? [String: Any] ?? [:]
                var media = scope["media"] as? [String: Any] ?? [:]
                change(&media)
                scope["media"] = media
                card["scope"] = scope
            }
        }

        static func scope(_ name: String, _ change: @escaping @Sendable (inout [String: Any]) -> Void) -> Self {
            Self(name: name, declines: true) { card in
                var scope = card["scope"] as? [String: Any] ?? [:]
                change(&scope)
                card["scope"] = scope
            }
        }

        static let all: [Damage] = [
            .media("unknown media field") { $0["note"] = "extra" },
            .media("estimate also spelled in camel case") { $0["estCostNanos"] = 1 },
            .media("fractional amount") { $0["est_cost_nanos"] = 1.5 },
            .media("negative amount") { $0["est_cost_nanos"] = -1 },
            .media("boolean amount") { $0["max_cost_nanos"] = true },
            .media("amount as text") { $0["est_cost_nanos"] = "1120000000" },
            .media("maximum below the estimate") { $0["max_cost_nanos"] = 1 },
            .media("ask rule without its rule") { $0["reason"] = "rule_ask" },
            .media("unknown reason") { $0["reason"] = "budget" },
            .media("another currency") { $0["currency"] = "EUR" },
            .media("another use") { $0["use"] = "workspace" },
            .media("unknown kind") { $0["kind"] = "hologram" },
            .media("blank output") { $0["output"] = " " },
            .media("limit with an unknown scope") {
                $0["limits"] = [["scope": "fleet", "period": "day", "limit_nanos": 1, "remaining_nanos": 1]]
            },
            // Each limit and rule belongs to this request's own parties.
            .media("limit for another Alfonso") { $0["limits"] = [limit("alfonso", id: "other-agent")] },
            .media("limit for another project") { $0["limits"] = [limit("project", id: "other-project")] },
            .media("Alfonso limit without its id") { $0["limits"] = [limit("alfonso", id: nil)] },
            .media("sign-in limit without its id") { $0["limits"] = [limit("sign_in", id: nil)] },
            .media("overall limit naming someone") { $0["limits"] = [limit("overall", id: "example-agent")] },
            .media("limit field also spelled in camel case") {
                var entry = limit("overall", id: nil)
                entry["limitNanos"] = 1
                $0["limits"] = [entry]
            },
            Damage(name: "project limit on a request with no project", declines: true) { card in
                var scope = card["scope"] as? [String: Any] ?? [:]
                scope["project_id"] = nil
                var media = scope["media"] as? [String: Any] ?? [:]
                media["limits"] = [limit("project", id: "example-project")]
                scope["media"] = media
                card["scope"] = scope
            },
            .entry("allowance for another project", "allowances", 1) { $0["id"] = "other-project" }.on(.allowance),
            .entry("allowance for another kind", "allowances", 1) { $0["covers"] = "image" }.on(.allowance),
            .entry("allowance for another workspace", "allowances", 1) {
                $0["scope"] = "workspace"; $0["id"] = "other-workspace"
            }.on(.allowance),
            Damage(name: "workspace allowance with no filed workspace", declines: true, change: { card in
                var scope = card["scope"] as? [String: Any] ?? [:]
                scope["workspace_id"] = nil
                var media = scope["media"] as? [String: Any] ?? [:]
                var allowances = media["allowances"] as? [[String: Any]] ?? []
                allowances[1]["scope"] = "workspace"; allowances[1]["id"] = "example-workspace"
                media["allowances"] = allowances
                scope["media"] = media
                card["scope"] = scope
            }, base: .allowance),
            .rule("deciding rule for another kind") { $0["covers"] = "image" }.on(.ruleAsk),
            .rule("deciding rule for another project") { $0["id"] = "other-project" }.on(.ruleAsk),
            // The reason agrees with what it names.
            .media("allowance reason with no allowance") { $0["allowances"] = [] }.on(.allowance),
            .rule("deciding rule with another period") { $0["period"] = "month" }.on(.allowance),
            .rule("deciding rule with another amount") { $0["limit_nanos"] = 2_000_000_001 }.on(.allowance),
            .rule("deciding rule for another Alfonso") { $0["id"] = "other-agent" }.on(.allowance),
            .rule("deciding rule without what it spent") { $0["spent_nanos"] = nil }.on(.allowance),
            .media("deciding rule named as another allowance") { $0["rule_id"] = "project-media" }.on(.allowance),
            .media("limit reason with an allowance") { media in
                media["allowances"] = [["scope": "overall", "covers": "video", "period": "day", "limit_nanos": 1,
                                        "remaining_nanos": 0, "rule_id": "everyone-video"]]
            }.on(.limitOnly),
            .media("limit reason with no limit") { $0["limits"] = [] }.on(.limitOnly),
            .entry("limit balance that contradicts what was spent", "limits", 0) { $0["remaining_nanos"] = 320_000_001 }
                .on(.allowance),
            .entry("allowance balance that contradicts its rule", "allowances", 0) { $0["remaining_nanos"] = 1 }.on(.allowance),
            .rule("deciding rule whose balance contradicts what it spent") { $0["remaining_nanos"] = 1 }.on(.allowance),
            Damage(name: "rule and allowance naming two workspaces", declines: true, change: { card in
                var scope = card["scope"] as? [String: Any] ?? [:]
                scope["workspace_id"] = "workspace-a"
                var media = scope["media"] as? [String: Any] ?? [:]
                var rule = media["rule"] as? [String: Any] ?? [:]
                var allowances = media["allowances"] as? [[String: Any]] ?? []
                rule["scope"] = "workspace"; rule["id"] = "workspace-a"
                allowances[0]["scope"] = "workspace"; allowances[0]["id"] = "workspace-a"
                allowances[1]["scope"] = "workspace"; allowances[1]["id"] = "workspace-b"
                media["rule"] = rule
                media["allowances"] = allowances
                scope["media"] = media
                card["scope"] = scope
            }, base: .allowance),
            .media("default ask with an allowance") { media in
                media["allowances"] = [["scope": "overall", "covers": "video", "period": "day", "limit_nanos": 1,
                                        "remaining_nanos": 0, "rule_id": "everyone-video"]]
            },
            .media("limit with an unreadable amount") {
                $0["limits"] = [["scope": "overall", "period": "day", "limit_nanos": "1", "remaining_nanos": 1]]
            },
            .media("allowance without its balance") {
                $0["allowances"] = [["scope": "overall", "covers": "video", "period": "day", "limit_nanos": 1, "rule_id": "r"]]
            },
            .media("limits that aren't a list") { $0["limits"] = ["scope": "overall"] },
            .scope("unknown scope field") { $0["limit"] = "alfonso" },
            .scope("marker spelled in camel case") { $0["spend_kind"] = nil; $0["spendKind"] = "media" },
            .scope("two spellings of the marker") { $0["spendKind"] = "limit" },
            .scope("no agent") { $0["agent_id"] = nil },
            Damage(name: "extra grant", declines: true) { card in
                card["options"] = (card["options"] as? [Any] ?? []) + [["id": "allow_always", "effect": "grant", "label": "Always"]]
            },
            Damage(name: "grant with an unknown effect", declines: true) { card in
                card["options"] = [["id": "allow_once", "effect": "maybe", "label": "Allow once"],
                                   ["id": "deny", "effect": "decline", "label": "Don't allow"]]
            },
            Damage(name: "grant under another id", declines: true) { card in
                card["options"] = [["id": "allow", "effect": "grant", "label": "Allow once"],
                                   ["id": "deny", "effect": "decline", "label": "Don't allow"]]
            },
            Damage(name: "grant in the danger group", declines: true) { card in
                card["options"] = [["id": "allow_once", "effect": "grant", "label": "Allow once", "group": "danger"],
                                   ["id": "deny", "effect": "decline", "label": "Don't allow"]]
            },
            Damage(name: "duplicate choice id", declines: false) { card in
                card["options"] = [["id": "allow_once", "effect": "grant", "label": "Allow once"],
                                   ["id": "deny", "effect": "decline", "label": "Don't allow"],
                                   ["id": "deny", "effect": "grant", "label": "Allow"]]
            },
            Damage(name: "decline under another id", declines: false) { card in
                card["options"] = [["id": "allow_once", "effect": "grant", "label": "Allow once"],
                                   ["id": "no", "effect": "decline", "label": "Don't allow"]]
            },
            Damage(name: "typed input", declines: true) { card in
                card["inputs"] = [["kind": "text", "label": "Code"]]
            },
            Damage(name: "warnings the card wouldn't show", declines: true) { card in
                card["preview"] = ["label": "Prompt", "text": "A sunset"]
            },
            Damage(name: "served warnings, which consent decoding drops", declines: true) { card in
                card["warnings"] = ["This provider keeps uploads for 30 days."]
            },
            Damage(name: "deadline as text", declines: true) { card in
                card["expiresAtMs"] = "86410000"
            },
            Damage(name: "another target", declines: true) { card in
                card["target"] = ["kind": "app", "label": "Spending Tracker"]
            },
        ]
    }

    @Test(arguments: Damage.all)
    func aMarkedCardThatCantBeReadOffersOnlyItsDecline(_ damage: Damage) async throws {
        // The same card unchanged is readable, so only the change makes it unreadable.
        #expect(try ElicitationRecord(wire: SpendingMediaCardTests.served(damage.base)).spendingMedia != nil)
        var served = try SpendingMediaCardTests.served(damage.base)
        damage.change(&served)
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        let card = try await SpendingMediaCardTests.pending(SpendingMediaCardTests.listReply(served), client: client, store: store)
        #expect(card.spendingMedia == nil)
        #expect(card.spendingMediaMarked)
        #expect(card.inputsUnreadable)
        // The served words and facts stay; the media card's own words don't.
        #expect(card.prompt.hasPrefix("Make one 10-second video"))
        #expect(!card.facts.isEmpty)
        #expect(card.options.map(card.shownLabel) == card.options.map(\.label))

        let offered = card.options.filter { store.offersUnreadableDecline($0, on: card) }
        #expect(offered.map(\.id) == (damage.declines ? ["deny"] : []))
        for option in card.options where !offered.contains(option) {
            await store.tap(option, on: card)
            await store.tap(option, on: card)
        }
        #expect(await client.answers.isEmpty, "\(damage.name): a direct tap sent an answer")
        if let deny = offered.first {
            await store.tap(deny, on: card)
            let answers = await client.answers
            try #require(answers.count == 1)
            #expect(sent(answers[0]) == ["elicitationId": card.elicitationID, "choiceId": "deny"])
        }
    }
}
