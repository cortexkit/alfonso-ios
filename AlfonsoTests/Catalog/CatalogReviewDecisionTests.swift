import Foundation
import Observation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct CatalogReviewDecisionTests {
    private typealias Outcome = CatalogReviewOutcome
    private typealias Decision = CatalogReviewDecisionModel
    private typealias Store = CatalogReviewStore
    private typealias Step = ScriptedReviewComputer.Step

    private static let skill = ("plain-skill.json", "phone-prepare-skill")
    private static let update = ("states.json", "prepare-update")
    private static let flow = ("refusals.json", "prepare-flow")
    private static let a = "computer-a"
    private static let b = "computer-b"
    private static let account = "account-a"
    private static let prepare = "catalog.review_prepare"
    private static let get = "catalog.review_get"
    private static let compare = "catalog.review_compare"
    private static let source = "catalog.review_source"
    private static let apply = "catalog.review_apply_checked"
    private static let status = "catalog.review_status"

    private struct Recording: Decodable {
        let name: String
        let request: String
        let reply: String

        private enum CodingKeys: String, CodingKey { case name = "case", request = "request_bytes", reply = "reply_bytes" }

        nonisolated func body() throws -> Data {
            let object = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any]
            let method = try #require(object?["method"] as? String)
            return try CatalogReviewFixtureBody.decode(Data(reply.utf8), method: method)
        }

        func reviewBody() throws -> Data {
            let prepared = try CatalogReviewFixtureBody.restoringDigest(in: body())
            guard ["prepare-update", "replace-update", "phone-update-with-picks"].contains(name) else { return prepared }
            return try CatalogReviewFixtureBody.withUnchangedFlowAccess(prepared)
        }

        func refusal() throws -> ManagementCallError {
            do { _ = try body() }
            catch let refusal as ManagementCallError { return refusal }
            throw HarnessError.unscripted
        }
    }

    private static func recording(_ ref: (String, String)) throws -> Recording {
        let file = CatalogReviewFixtureInventory.reviewDirectory.appendingPathComponent(ref.0)
        let entries = try JSONDecoder().decode([Recording].self, from: Data(contentsOf: file))
        return try #require(entries.first { $0.name == ref.1 })
    }

    private static func appliedBody() throws -> Data { try recording(("plain-skill.json", "phone-apply")).body() }

    private static func derived(_ body: Data, edit: (inout [String: Any]) throws -> Void) throws -> Data {
        var object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        try edit(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    private static func attributed(_ code: String, detail: FedJSONValue? = nil) -> any Error {
        ManagementModuleSource(moduleID: "entorhinal", prefrontalModuleID: "prefrontal").attributing(
            FedFailure.moduleError(code: code, message: "Wording is not a decision", detail: detail))
    }

    private static func lost(_ effect: String? = nil) -> ManagementTrackedCallError {
        .init(effect: effect, underlying: HarnessError.lost)
    }

    private final class Clock: Sendable {
        private let milliseconds = LockedValue(100)
        var now: Int { milliseconds.withLock { $0 } }
        func set(_ value: Int) { milliseconds.withLock { $0 = value } }
    }

    @MainActor private final class Fixture {
        let store: Store
        let clock: Clock
        let client: ScriptedReviewComputer
        let alternate: ScriptedReviewComputer
        let review: CatalogReview
        let link: Store.Link
        let initialOffer: CatalogReviewOffer
        let decision: Decision
        let browse: CatalogBrowseResult
        let snapshot: CatalogInstalledSnapshot
        var package: CatalogPackageID { link.package }
        var computer: CatalogInstalledStore.Computer { .init(publicKey: a, client: client) }
        var other: CatalogInstalledStore.Computer { .init(publicKey: b, client: alternate) }
        var steps: [String] { get async { await client.events.map(\.name) } }

        init(_ ref: (String, String), body: Data? = nil, prepareReply: Data? = nil, steps: [Step], keys: [String] = ["fresh-1", "fresh-2"],
             deletionGate: AccountDeletionGate? = nil) throws {
            let reviewBody = try body ?? recording(ref).reviewBody()
            let review = try CatalogReview.decode(reviewBody)
            self.review = review
            let package = CatalogPackageID(kind: review.subject.kind.rawValue, name: review.subject.package.name)
            let link = Store.Link(package: package, title: review.subject.title ?? package.name)
            self.link = link
            let alternate = ScriptedReviewComputer([])
            self.alternate = alternate
            let clock = Clock()
            self.clock = clock
            var keys = keys
            let store = Store(nowMilliseconds: { clock.now }, makeRequestKey: { keys.isEmpty ? UUID().uuidString : keys.removeFirst() },
                              deletionGate: deletionGate)
            self.store = store
            let client = ScriptedReviewComputer([.read(.success(prepareReply ?? reviewBody))] + steps)
            self.client = client
            let computer = CatalogInstalledStore.Computer(publicKey: a, client: client)
            store.setLiveBindings(accountID: account, computers: [computer, .init(publicKey: b, client: alternate)])
            let listing = try JSONSerialization.data(withJSONObject: ["schema": "ck-catalog-browse/v1", "packages": [
                ["kind": package.kind, "name": package.name, "latest_version": review.subject.package.version],
            ]])
            let browse = try CatalogBrowseResult(packages: CatalogBrowseDecoder.decode(listing).packages, state: .complete, isStale: false)
            self.browse = browse
            let installed: Data
            switch review.change {
            case .approveHere: installed = try recording(("approve-here.json", "second-root-after-shared-approval")).body()
            case .update:
                installed = try CatalogReviewOfferTestsHelpers.addingUpdateOffer(to: recording(("phone.json", "phone-installed")).body(),
                                                                         for: package, version: review.subject.package.version)
            default: installed = Data(#"{"packages":[]}"#.utf8)
            }
            let snapshot = try CatalogInstalledSnapshot(answer: CatalogInstalledAnswer.decode(installed), freshness: .current)
            self.snapshot = snapshot
            let support = CatalogReviewOffer.Support(canReview: true, canReadSource: true, canCompare: true)
            let reader = CatalogReviewOffer.Reader(binding: computer.installedBinding(accountID: account), snapshot: snapshot, support: support)
            if case .approveHere = review.change {
                let id = CatalogInstalledVersion.ID(package: package, version: review.subject.package.version)
                initialOffer = try #require(CatalogReviewOffer.approval(of: id, reader: reader))
            } else {
                initialOffer = try #require(CatalogReviewOffer.select(package: package, browse: browse, readers: [reader]))
            }
            decision = Self.model(store: store, link: link, browse: browse, snapshot: snapshot)
        }

        private static func model(store: Store, link: Store.Link, browse: CatalogBrowseResult,
                                  snapshot: CatalogInstalledSnapshot) -> Decision {
            Decision(accountID: account, link: link, store: store, browse: { browse }, reader: { binding, support in
                .init(binding: binding.installed, snapshot: snapshot, support: support)
            })
        }

        func reopen() -> Decision {
            let model = Self.model(store: store, link: link, browse: browse, snapshot: snapshot)
            model.openPending()
            return model
        }

        func newVisit(in store: Store) -> Decision {
            Self.model(store: store, link: link, browse: browse, snapshot: snapshot)
        }

        func open() async throws {
            let read = try #require(decision.open(initialOffer))
            await read.value
        }

        func submit() async throws {
            let write = try #require(decision.approve(displayed: decision.displayID))
            await write.value
        }

        func check(_ review: Decision? = nil) async throws {
            let read = try #require((review ?? decision).checkStatus())
            await read.value
        }

        func ready() throws -> Decision.Ready {
            guard case .ready(let ready) = decision.state else { throw HarnessError.notReady }
            return ready
        }
    }

    private static func applyStep(_ body: Data, before: [ReviewTestGate] = [], after: ReviewTestGate? = nil) -> Step {
        .apply(.success(.init(body: body, effect: "effect")), before: before, after: after)
    }

    private static func expectOwnOutcome(_ fixture: Fixture, _ outcome: Outcome) {
        #expect(fixture.decision.state == .outcome(.init(computerKey: a, outcome: outcome, origin: .ownKey)))
        #expect(fixture.store.pending(for: fixture.package, accountID: account) == nil)
    }

    @Test func directRefusalAndProvedNonSendDoNotLookUpAnEffect() async throws {
        let unknownCode = "a_future_refusal"
        let refusals: [(any Error, String?, [String])] = [
            (ManagementCallError(message: "not a status", code: unknownCode), unknownCode, ["allowed", "sent"]),
            (UndispatchedCallError(Self.attributed("review_changed")), nil, []),
            (FedFailure.mutationNotSent(code: "not_sent"), nil, ["allowed"]),
            (Self.attributed("store_busy", detail: .object(["retry_after_ms": .integer(2)])), "store_busy", ["allowed", "sent"]),
        ]
        for (error, code, tail) in refusals {
            let failure = ManagementTrackedCallError(effect: "effect", underlying: error)
            let step: Step = tail.isEmpty ? .undispatched(failure) : .apply(.failure(failure), writesFrame: tail.contains("sent"))
            let fixture = try Fixture(Self.skill, steps: [step])
            try await fixture.open()
            try await fixture.submit()
            if let code { Self.expectOwnOutcome(fixture, .refused(code: code)) }
            else { #expect(fixture.decision.state == .failed(.notSent, .checkAgain)) }
            #expect(fixture.decision.checkStatus() == nil)
            #expect(fixture.store.pending(for: fixture.package, accountID: Self.account) == nil)
            #expect(await fixture.steps == [Self.prepare, Self.apply] + tail)
        }
    }

    @Test func lostEffectIsLookedUpOnceAndEmptyCodesStayAmbiguous() async throws {
        let empty = ManagementCallError(message: "applied", code: "")
        let matrix: [(any Error, [Step], [String], Bool)] = [
            (Self.lost("effect"), [.settled(.failure(FedFailure.mutationNotSent(code: "not_sent")))], ["settled"], false),
            (Self.lost("effect"), [.settled(.failure(empty))], ["settled"], true),
            (ManagementTrackedCallError(effect: "effect", underlying: empty), [], [], true),
            (Self.lost(), [], [], true),
        ]
        for (error, retained, tail, pending) in matrix {
            let fixture = try Fixture(Self.skill, steps: [.apply(.failure(error))] + retained)
            try await fixture.open()
            try await fixture.submit()
            #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent"] + tail)
            if pending {
                #expect(fixture.decision.state == .pending(.ambiguous(computerKey: Self.a, origin: .ownKey,
                                                                      canCheck: true, checking: false, readFailed: false)))
            } else {
                #expect(fixture.decision.state == .failed(.notSent, .checkAgain))
            }
        }
    }

    @Test func aRetainedEnvelopeWithoutARefusalCodeGivesWayToTheRequestStatus() async throws {
        let success = try Self.recording(("states.json", "status-after-lost-reply")).body()
        for envelope in ["{}", #"{"error":"unreadable"}"#, #"{"error":{"message":"applied"}}"#, #"{"message":"refused"}"#] {
            let unreadable = try #require(throws: ManagementCallError.self) {
                try FedManagementClient.decodeReply(body: Data(envelope.utf8), method: Self.apply)
            }
            let fixture = try Fixture(("states.json", "prepare-lost-reply"), steps: [
                .apply(.failure(Self.lost("effect"))), .settled(.failure(unreadable)), .read(.success(success)),
            ], keys: ["lost-reply"])
            try await fixture.open()
            try await fixture.submit()
            #expect(fixture.store.pending(for: fixture.package, accountID: Self.account) != nil)
            try await fixture.check()
            #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent", "settled", Self.status])
            #expect(await fixture.client.events.last == .read(Self.status, fields: ["request_key": "lost-reply"], keys: ["request_key"]))
            Self.expectOwnOutcome(fixture, .applied(generation: 7))
        }
    }

    @Test func unknownReadbackIsRetriedBeforeAnyKeyStatusAndConflictIsTerminalAcrossClose() async throws {
        let conflict = try Self.recording(("refusals.json", "request-key-conflict")).refusal()
        let earlier = try Self.recording(("states.json", "status-after-lost-reply")).body()
        let fixture = try Fixture(Self.skill, steps: [
            .apply(.failure(Self.lost("effect"))), .settled(.failure(FedSettledOutcomeError.timedOut)),
            .settled(.failure(FedSettledOutcomeError.storeClosed)), .settled(.failure(conflict)), .read(.success(earlier)),
        ])
        try await fixture.open()
        try await fixture.submit()
        fixture.decision.close()
        fixture.store.setLiveBindings(accountID: Self.account, computers: [fixture.other, fixture.computer])
        let reopened = fixture.reopen()
        try await fixture.check(reopened)
        #expect(reopened.state == .pending(.ambiguous(computerKey: Self.a, origin: .ownKey,
                                                      canCheck: true, checking: false, readFailed: false)))
        try await fixture.check(reopened)
        #expect(reopened.state == .outcome(.init(computerKey: Self.a, outcome: .refused(code: conflict.code ?? ""), origin: .ownKey)))
        #expect(reopened.checkStatus() == nil)
        #expect(fixture.store.barrier(for: fixture.package) == nil)
        #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent", "settled", "settled", "settled"])
        #expect(await fixture.alternate.events.isEmpty)
        #expect(await fixture.client.events.suffix(3).allSatisfy { $0 == .settled("effect", method: Self.apply) })
        #expect(fixture.store.links(accountID: Self.account) == [fixture.link])
        #expect(fixture.store.consumeNotice(for: fixture.package, accountID: Self.account)?.notice.outcome == .refused(code: "request_key_conflict"))
        #expect(fixture.store.consumeNotice(for: fixture.package, accountID: Self.account) == nil)
    }

    @Test func expiredLostApplyUsesFinalEffectThenOnlyItsKeyAndUnknownDoesNotSettle() async throws {
        let gate = ReviewTestGate()
        let unknown = try Self.recording(("plain-skill.json", "phone-status-unknown")).body()
        let success = try Self.recording(("states.json", "status-after-lost-reply")).body()
        let fixture = try Fixture(("states.json", "prepare-lost-reply"), steps: [
            .apply(.failure(Self.lost("effect")), before: [gate]), .settled(.failure(FedSettledOutcomeError.timedOut)),
            .settled(.failure(FedFailure.indeterminateMutation)), .read(.success(unknown)), .read(.success(success)),
        ], keys: ["lost-reply"])
        try await fixture.open()
        let write = try #require(fixture.decision.approve(displayed: fixture.decision.displayID))
        await gate.waitUntilParked()
        fixture.decision.close()
        fixture.clock.set(600099)
        await gate.release()
        await write.value
        fixture.clock.set(600100)
        let reopened = fixture.reopen()
        try await fixture.check(reopened)
        #expect(fixture.store.pending(for: fixture.package, accountID: Self.account) != nil)
        try await fixture.check(reopened)
        #expect(reopened.state == .outcome(.init(computerKey: Self.a, outcome: .applied(generation: 7), origin: .ownKey)))
        #expect(fixture.store.barrier(for: fixture.package)?.awaitingPreparingRead == true)
        #expect(reopened.checkStatus() == nil)
        #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent", "settled", "settled", Self.status, Self.status])
        #expect(await fixture.client.events.suffix(2).allSatisfy {
            $0 == .read(Self.status, fields: ["request_key": "lost-reply"], keys: ["request_key"])
        })
    }

    @Test func delayedDispatchAfterCloseRechecksBindingsAndExactExpiry() async throws {
        enum Change: CaseIterable { case none, expiry, unpair, swap, signOut, accountRoundTrip }
        for change in Change.allCases {
            let gate = ReviewTestGate()
            let fixture = try Fixture(Self.skill, steps: [Self.applyStep(Self.appliedBody(), before: [gate])])
            try await fixture.open()
            let write = try #require(fixture.decision.approve(displayed: fixture.decision.displayID))
            await gate.waitUntilParked()
            fixture.decision.close()
            switch change {
            case .none:
                fixture.clock.set(600099)
                fixture.store.setLiveBindings(accountID: Self.account, computers: [fixture.other, fixture.computer])
            case .expiry: fixture.clock.set(600100)
            case .unpair: fixture.store.setLiveBindings(accountID: Self.account, computers: [fixture.other])
            case .swap: fixture.store.setLiveBindings(accountID: Self.account, computers: [.init(publicKey: Self.a, client: fixture.alternate)])
            case .signOut: fixture.store.setLiveBindings(accountID: nil, computers: [])
            case .accountRoundTrip:
                fixture.store.setLiveBindings(accountID: "account-b", computers: [fixture.computer])
                fixture.store.setLiveBindings(accountID: Self.account, computers: [fixture.computer])
            }
            await gate.release()
            await write.value
            #expect(await fixture.steps == [Self.prepare, Self.apply] + (change == .none ? ["allowed", "sent"] : ["veto"]))
            #expect(await fixture.alternate.events.isEmpty)
            #expect(fixture.store.pending(for: fixture.package, accountID: Self.account) == nil)
            #expect(fixture.store.notice(for: fixture.package, accountID: Self.account)?.outcome == (change == .none ? .applied(generation: 7) : nil))
        }
    }

    @Test func aLateSignInStatusCannotFollowAReviewToAnotherComputer() async throws {
        let gate = ReviewTestGate()
        let body = Data(#"{"providers":{"mcp":{"mode":"browser"}},"resources":{"https://Mcp.example.com/Team-A/mcp":{"connected":true}}}"#.utf8)
        let fixture = try Fixture(("sections.json", "phone-plugin-from-server"), steps: [.read(.success(body), gate: gate)])
        try await fixture.open()
        let display = fixture.decision.displayID
        let task = Task { await fixture.decision.signIns(displayed: display) }
        guard await WatchTestSupport.eventually({ await fixture.steps.last == FedOperation.connectDescribe.rawValue }) else {
            task.cancel()
            await gate.release()
            Issue.record("The original computer never received a sign-in check.")
            return
        }
        #expect(fixture.decision.canApprove)
        fixture.store.setLiveBindings(accountID: Self.account, computers: [fixture.other])
        await gate.release()
        #expect(await task.value == nil)
        #expect(await fixture.decision.signIns(displayed: display) == nil)
        #expect(await fixture.steps == [Self.prepare, FedOperation.connectDescribe.rawValue])
        #expect(await fixture.alternate.events.isEmpty)
    }

    @Test func incomingBindingsRevokeOnlyTheChangedClientBeforePublication() async throws {
        enum Change: CaseIterable { case same, reorder, otherSwap, swap, unpair }
        for change in Change.allCases {
            let fixture = try Fixture(Self.skill, steps: [Self.applyStep(Self.appliedBody())])
            try await fixture.open()
            let write = try #require(fixture.decision.approve(displayed: fixture.decision.displayID))
            let a = fixture.computer, b = fixture.other
            let replacement = ScriptedReviewComputer([])
            let incoming: [CatalogInstalledStore.Computer] = switch change {
            case .same: [.init(publicKey: a.publicKey, client: a.client), b]
            case .reorder: [b, a]
            case .otherSwap: [a, .init(publicKey: b.publicKey, client: replacement)]
            case .swap: [.init(publicKey: a.publicKey, client: replacement), b]
            case .unpair: [b]
            }
            let veto = change == .swap || change == .unpair
            fixture.store.revokeObsoleteBindings(accountID: Self.account, computers: incoming)
            let immediatelyLive = fixture.store.binding(accountID: Self.account, computerKey: a.publicKey)
            #expect(immediatelyLive?.installed.clientID == (veto ? nil : a.clientID))
            // The write checks its binding before the main actor publishes the new list.
            await write.value
            #expect(await fixture.steps == [Self.prepare, Self.apply] + (veto ? ["veto"] : ["allowed", "sent"]))
            #expect(await replacement.events.isEmpty)
            fixture.store.setLiveBindings(accountID: Self.account, computers: incoming)
            #expect(fixture.store.pending(for: fixture.package, accountID: Self.account) == nil)
        }
    }

    @Test func dismissalBeforeClaimDoesNotApplyAndReopenDuringApplyNeverPolls() async throws {
        let before = try Fixture(Self.skill, steps: [])
        try await before.open()
        before.decision.close()
        #expect(before.decision.approve(displayed: before.decision.displayID) == nil)
        #expect(await before.steps == [Self.prepare])

        let gate = ReviewTestGate()
        let conflict = try Self.recording(("refusals.json", "request-key-conflict")).refusal()
        let fixture = try Fixture(Self.skill, steps: [.apply(.failure(ManagementTrackedCallError(effect: "effect", underlying: conflict)), after: gate)])
        try await fixture.open()
        let write = try #require(fixture.decision.approve(displayed: fixture.decision.displayID))
        #expect(fixture.decision.approve(displayed: fixture.decision.displayID) == nil)
        #expect(fixture.decision.checkStatus() == nil)
        await gate.waitUntilParked()
        fixture.decision.close()
        let reopened = fixture.reopen()
        #expect(reopened.state == .pending(.applying(computerKey: Self.a)))
        #expect(reopened.checkStatus() == nil)
        #expect(reopened.approve(displayed: reopened.displayID) == nil)
        await gate.release()
        await write.value
        #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent"])
        #expect(reopened.state == .outcome(.init(computerKey: Self.a, outcome: .refused(code: "request_key_conflict"), origin: .ownKey)))
        #expect(reopened.showNotice())
        #expect(fixture.reopen().state == .closed)
    }

    @Test func onlyTheCompleteLowercaseSelectionDigestCanConfirmApply() throws {
        func read(_ digest: String) throws -> CatalogReviewOutcome? {
            let body = try JSONSerialization.data(withJSONObject: ["state": "applied", "generation": 7, "pin_digest": digest])
            return CatalogReviewOutcome.receipt(body)
        }
        let valid = String(repeating: "a7", count: 32)
        #expect(try read(valid) == .applied(generation: 7))
        for malformed in [String(valid.dropFirst()), valid + "a", valid.uppercased(), "z" + valid.dropFirst()] {
            #expect(try read(malformed) == nil)
        }
    }

    @Test func receiptAndStatusShapesNeverConfuseAnAmbiguousAnswerWithSuccess() async throws {
        let valid = try Self.appliedBody()
        let success = try Self.recording(("states.json", "status-after-lost-reply")).body()
        let negatives = try [success, Self.derived(valid) { $0["pin_digest"] = NSNull() },
                             Self.derived(valid) { $0["pin_digest"] = "" }, Self.derived(valid) { $0["pin_digest"] = "short" },
                             Self.derived(valid) { $0["generation"] = true },
                             Self.derived(valid) { $0["generation"] = 1.5 }]
        let badStatuses = try [Self.derived(success) { $0["generation"] = false },
                               Self.derived(success) { $0["generation"] = -1 },
                               Self.derived(success) { $0["generation"] = 1.5 },
                               Self.derived(success) { $0 = ["state": "refused"] },
                               Self.derived(success) { $0 = ["state": "refused", "code": ""] }]
        for body in negatives {
            let fixture = try Fixture(Self.skill, steps: [Self.applyStep(body)] + badStatuses.map { .read(.success($0)) }
                                      + [.read(.success(success))])
            try await fixture.open()
            try await fixture.submit()
            for _ in badStatuses {
                try await fixture.check()
                #expect(fixture.store.pending(for: fixture.package, accountID: Self.account) != nil)
                #expect(fixture.store.barrier(for: fixture.package) == nil)
            }
            try await fixture.check()
            Self.expectOwnOutcome(fixture, .applied(generation: 7))
            #expect(fixture.decision.checkStatus() == nil)
            #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent"]
                    + Array(repeating: Self.status, count: badStatuses.count + 1))
        }
    }

    @Test func changedDetailsFromLiveAndRetainedRefusalsInstallOnlyOnANewTap() async throws {
        let refusal = try Self.recording(("refusals.json", "apply-changed")).refusal()
        let asFed = Self.attributed("review_changed", detail: refusal.detail)
        for (error, retained, lookup): (any Error, [Step], [String]) in [
            (ManagementTrackedCallError(effect: "effect", underlying: refusal), [], []),
            (ManagementTrackedCallError(effect: "effect", underlying: asFed), [], []),
            (Self.lost("effect"), [.settled(.failure(asFed))], ["settled"]),
        ] {
            let fixture = try Fixture(Self.flow, steps: [.apply(.failure(error))] + retained + [Self.applyStep(Self.appliedBody())])
            try await fixture.open()
            let old = try fixture.ready()
            try await fixture.submit()
            let successor = try fixture.ready()
            #expect(successor.previous == old.review)
            #expect(successor.review.identity.id != old.review.identity.id)
            #expect(fixture.decision.selections.isEmpty)
            #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent"] + lookup)
            try await fixture.submit()
            let tracked = await fixture.client.events.filter { $0.name == Self.apply }
            #expect(tracked == [.tracked(Self.apply, reviewID: old.review.identity.id, key: "fresh-1", picks: nil),
                                .tracked(Self.apply, reviewID: successor.review.identity.id, key: "fresh-2", picks: nil)])
            Self.expectOwnOutcome(fixture, .applied(generation: 7))
        }
    }

    @Test func changedWithoutUsableDetailAndStatusRefusedOnlyAllowManualPlainPrepare() async throws {
        let original = try Self.recording(Self.flow).reviewBody()
        let fresh = try Self.derived(original) { $0["review_id"] = "derived-new-review" }
        let status = try Self.recording(("refusals.json", "status-changed")).body()
        let codeOnly = Self.attributed("review_changed")
        let unusable = Self.attributed("review_changed", detail: .object([:]))
        let cases: [(any Error, [Step], [String])] = [
            (ManagementTrackedCallError(effect: "effect", underlying: codeOnly), [], []),
            (Self.lost("effect"), [.settled(.failure(unusable))], ["settled"]),
            (Self.lost(), [.read(.success(status))], [Self.status]),
        ]
        for (error, restoration, tail) in cases {
            let fixture = try Fixture(Self.flow, steps: [.apply(.failure(error))] + restoration + [.read(.success(fresh))])
            try await fixture.open()
            try await fixture.submit()
            if tail == [Self.status] { try await fixture.check() }
            #expect(fixture.store.pending(for: fixture.package, accountID: Self.account) == nil)
            #expect(fixture.decision.approve(displayed: fixture.decision.displayID) == nil)
            #expect(fixture.decision.checkStatus() == nil)
            #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent"] + tail)
            let manual = try #require(fixture.decision.checkAgain())
            await manual.value
            #expect(try fixture.ready().review.identity.id == "derived-new-review")
            #expect(await fixture.client.events.last == .read(Self.prepare, fields: ["review": "v2"], keys: ["accepts", "change", "review"]))
        }
    }

    @Test func replacedCompareGetsItsNamedSuccessorOnceAndManualReplacementUsesThatID() async throws {
        let initial = try Self.recording(Self.update).reviewBody()
        let replacement = try Self.recording(("states.json", "replace-update")).reviewBody()
        let fresh = try Self.derived(replacement) { $0["review_id"] = "derived-review-5" }
        let refusal = try Self.recording(("states.json", "compare-replaced")).refusal()
        for body in [replacement, initial] {
            let fixture = try Fixture(Self.update, steps: [.read(.failure(refusal)), .read(.success(body)), .read(.success(fresh))])
            try await fixture.open()
            let child = try #require(fixture.decision.childBinding(displayed: fixture.decision.displayID, pageID: UUID(), forSource: false))
            let reader = try child.compare(fixture.package.name)
            let result = await child.read(reader, pageIsOpen: { true })
            guard case .failure(.refused) = result else { Issue.record("Expected the bound compare refusal"); continue }
            await Self.waitForReviewRead(fixture.decision)
            #expect(await fixture.steps == [Self.prepare, Self.compare, Self.get])
            #expect(await fixture.client.events.last == .read(Self.get, fields: ["review_id": "<review-4>"], keys: ["accepts", "review_id"]))
            if body == replacement {
                #expect(try fixture.ready().review.identity.id == "<review-4>")
            } else {
                #expect(fixture.decision.state == .failed(.invalid(.wrongBinding), .checkAgain))
                #expect(fixture.decision.approve(displayed: fixture.decision.displayID) == nil)
                let retry = try #require(fixture.decision.checkAgain())
                await retry.value
                #expect(await fixture.steps == [Self.prepare, Self.compare, Self.get, Self.prepare])
                #expect(await fixture.client.events.last == .read(Self.prepare, fields: ["review": "v2", "replaces": "<review-4>"],
                                                                  keys: ["accepts", "change", "replaces", "review"]))
                #expect(try fixture.ready().review.identity.id == "derived-review-5")
            }
        }
    }

    @Test func selfReplacementAndExpiryDoNotGetOrReuseAnInvalidatedReviewID() async throws {
        let original = try Self.recording(("states.json", "replace-update")).reviewBody()
        let latest = try Self.derived(original) { $0["review_id"] = "derived-new-review" }
        let selfReplacement = Self.attributed("review_replaced", detail: .object(["review_id": .string("<review-4>")]))
        let expired = try Self.recording(("states.json", "compare-expired")).refusal()
        for failure: any Error in [selfReplacement, expired] {
            let fixture = try Fixture(Self.update, body: original, steps: [.read(.failure(failure)), .read(.success(latest))])
            try await fixture.open()
            let child = try #require(fixture.decision.childBinding(displayed: fixture.decision.displayID, pageID: UUID(), forSource: false))
            let compare = try child.compare(fixture.package.name)
            _ = await child.read(compare) { true }
            #expect(fixture.decision.approve(displayed: fixture.decision.displayID) == nil)
            #expect(await fixture.steps == [Self.prepare, Self.compare])
            let retry = try #require(fixture.decision.checkAgain())
            await retry.value
            #expect(try fixture.ready().review.identity.id == "derived-new-review")
            #expect(await fixture.client.events.last == .read(Self.prepare, fields: ["review": "v2"], keys: ["accepts", "change", "review"]))
        }
    }

    @Test func backThenLateInvalidationVetoesEachPreSendCheckButNotTheReturnedResult() async throws {
        enum Point: CaseIterable { case beforeTap, firstCheck, retryCheck, resultAlreadyReturned }
        let refusal = try Self.recording(("states.json", "source-replaced")).refusal()
        for point in Point.allCases {
            let childReply = ReviewTestGate(), preSend = ReviewTestGate(), retry = ReviewTestGate()
            let checks: [ReviewTestGate] = switch point {
            case .beforeTap, .resultAlreadyReturned: []
            case .firstCheck: [preSend]
            case .retryCheck: [preSend, retry]
            }
            let replacement = try Self.recording(("states.json", "replace-update")).reviewBody()
            let next: Step = point == .beforeTap ? .read(.success(replacement)) : Self.applyStep(try Self.appliedBody(), before: checks)
            let fixture = try Fixture(Self.update, steps: [.read(.failure(refusal), gate: childReply), next])
            try await fixture.open()
            let original = try fixture.ready().review
            let child = try #require(fixture.decision.childBinding(displayed: fixture.decision.displayID, pageID: UUID(), forSource: true))
            let reader = try child.source(#require(original.sources.first?.descriptor.ref))
            var open = true
            let read = Task { await child.read(reader.firstRequest, using: reader, pageIsOpen: { open }) }
            await childReply.waitUntilParked()
            open = false
            let write: Task<Void, Never>?
            if point == .beforeTap { write = nil }
            else {
                let claimed = try #require(fixture.decision.approve(displayed: fixture.decision.displayID))
                write = claimed
            }
            switch point {
            case .firstCheck: await preSend.waitUntilParked()
            case .retryCheck:
                await preSend.waitUntilParked()
                await preSend.release()
                await retry.waitUntilParked()
            case .resultAlreadyReturned: await write?.value
            case .beforeTap: break
            }
            await childReply.release()
            _ = await read.value
            if point == .retryCheck { await retry.release() }
            if point == .firstCheck { await preSend.release() }
            await write?.value
            switch point {
            case .beforeTap:
                await Self.waitForReviewRead(fixture.decision)
                #expect(await fixture.steps == [Self.prepare, Self.source, Self.get])
                #expect(try fixture.ready().review.identity.id != original.identity.id)
            case .firstCheck, .retryCheck:
                #expect(fixture.store.pending(for: fixture.package, accountID: Self.account) == nil)
                #expect(fixture.decision.state == .failed(.read(.refused(try #require(CatalogReviewRefusal(refusal)))), .checkAgain))
                let trace = [Self.prepare, Self.source, Self.apply] + (point == .retryCheck ? ["allowed"] : []) + ["veto"]
                #expect(await fixture.steps == trace)
            case .resultAlreadyReturned:
                Self.expectOwnOutcome(fixture, .applied(generation: 7))
                #expect(await fixture.steps == [Self.prepare, Self.source, Self.apply, "allowed", "sent"])
            }
        }
    }

    private static func waitForReviewRead(_ decision: Decision) async {
        for await state in Observations({ @MainActor in decision.state }) where state != .checking { return }
    }

    @Test func applyingReplacementUsesOnlyReviewIDAndDetachedNoticeNeverAttributesTheTap() async throws {
        let refusal = try Self.recording(("states.json", "replace-while-applying")).refusal()
        let sourceMismatch = try Self.recording(("refusals.json", "source-mismatch")).refusal()
        let success = try Self.recording(("plain-skill.json", "phone-status-by-review")).body()
        let unknown = try Self.recording(("plain-skill.json", "phone-status-unknown")).body()
        let statusReply = ReviewTestGate()
        // This variant uses a flow instead of the recorded skill. The prepare
        // refusal has no detail, so recovery uses the ID from the bound request.
        let fixture = try Fixture(Self.update, steps: [.read(.failure(sourceMismatch)), .read(.failure(refusal)),
                                                       .read(.success(unknown)), .read(.success(success), gate: statusReply)])
        try await fixture.open()
        let child = try #require(fixture.decision.childBinding(displayed: fixture.decision.displayID, pageID: UUID(), forSource: true))
        let source = try child.source(#require(fixture.review.sources.first?.descriptor.ref))
        _ = await child.read(source.firstRequest, using: source, pageIsOpen: { true })
        let retry = try #require(fixture.decision.checkAgain())
        await retry.value
        #expect(fixture.decision.state == .pending(.ambiguous(computerKey: Self.a, origin: .reviewOnly,
                                                             canCheck: true, checking: false, readFailed: false)))
        fixture.decision.close()
        fixture.store.setLiveBindings(accountID: Self.account, computers: [fixture.other, fixture.computer])
        #expect(fixture.store.suppressesOffer(for: fixture.package))
        #expect(fixture.store.links(accountID: Self.account) == [fixture.link])
        let secondVisit = fixture.reopen()
        try await fixture.check(secondVisit)
        #expect(fixture.store.suppressesOffer(for: fixture.package))
        let check = try #require(secondVisit.checkStatus())
        await statusReply.waitUntilParked()
        #expect(secondVisit.checkStatus() == nil)
        secondVisit.close()
        await statusReply.release()
        await check.value
        let notice = Store.Notice(computerKey: Self.a, outcome: .applied(generation: 7), origin: .reviewOnly)
        #expect(fixture.reopen().state == .outcome(notice))
        #expect(fixture.reopen().state == .closed)
        #expect(fixture.store.barrier(for: fixture.package)?.awaitingPreparingRead == true)
        #expect(await fixture.alternate.events.isEmpty)
        #expect(await fixture.steps == [Self.prepare, Self.source, Self.prepare, Self.status, Self.status])
        #expect(await fixture.client.events.suffix(2).allSatisfy {
            $0 == .read(Self.status, fields: ["review_id": fixture.review.identity.id], keys: ["review_id"])
        })
    }

    @Test func pinnedEvidenceFromAnotherComputerCannotVetoButSelectedCompletedChangeCan() async throws {
        let gate = ReviewTestGate()
        let fixture = try Fixture(Self.update, steps: [Self.applyStep(Self.appliedBody(), before: [gate])])
        try await fixture.open()
        let answer = try CatalogInstalledAnswer.decode(Data(#"{"packages":[]}"#.utf8))
        fixture.store.observe(.init(binding: fixture.other.installedBinding(accountID: Self.account), startedAt: .now, answer: answer))
        #expect(fixture.decision.canApprove)
        let write = try #require(fixture.decision.approve(displayed: fixture.decision.displayID))
        await gate.waitUntilParked()
        fixture.store.observe(.init(binding: fixture.computer.installedBinding(accountID: Self.account), startedAt: .now, answer: answer))
        // Restoring the previous answer does not restore an invalidated review.
        fixture.store.observe(.init(binding: fixture.computer.installedBinding(accountID: Self.account), startedAt: .now,
                                    answer: try #require(fixture.snapshot.answer)))
        await gate.release()
        await write.value
        #expect(await fixture.steps == [Self.prepare, Self.apply, "veto"])
        #expect(fixture.decision.state == .failed(.baselineChanged, .checkAgain))
        #expect(fixture.store.pending(for: fixture.package, accountID: Self.account) == nil)
    }

    @Test(arguments: [false, true])
    func changedOrRemovedUpdateOfferStaysInvalidAfterRestorationWhileWaitingToDispatch(_ removed: Bool) async throws {
        let gate = ReviewTestGate()
        let fixture = try Fixture(Self.update, steps: [Self.applyStep(Self.appliedBody(), before: [gate])])
        let installed = try Self.recording(("phone.json", "phone-installed")).body()
        let changed = if removed {
            try Self.derived(installed) { $0["updates"] = ["complete": true, "checkedAtMs": 700] }
        } else {
            try CatalogReviewOfferTestsHelpers.addingUpdateOffer(to: installed, for: fixture.package, version: "2.1.0")
        }
        let changedAnswer = try CatalogInstalledAnswer.decode(changed)
        let originalAnswer = try #require(fixture.snapshot.answer)
        let binding = fixture.computer.installedBinding(accountID: Self.account)

        try await fixture.open()
        let write = try #require(fixture.decision.approve(displayed: fixture.decision.displayID))
        await gate.waitUntilParked()
        fixture.store.observe(.init(binding: binding, startedAt: .now, answer: changedAnswer))
        fixture.store.observe(.init(binding: binding, startedAt: .now, answer: originalAnswer))
        await gate.release()
        await write.value
        #expect(await fixture.steps == [Self.prepare, Self.apply, "veto"])
        #expect(fixture.decision.state == .failed(.baselineChanged, .checkAgain))
        #expect(fixture.store.pending(for: fixture.package, accountID: Self.account) == nil)
    }

    @Test func entryProbeThatDisqualifiesTheTappedComputerNeverTriesAnotherOne() async throws {
        for ref in [Self.skill, Self.update, ("approve-here.json", "phone-prepare-on-target")] {
            try await Self.checkUnsupportedComputer(ref)
        }
    }

    private static func checkUnsupportedComputer(_ ref: (String, String)) async throws {
        let fixture = try Fixture(ref, steps: [])
        await fixture.client.disable(Self.apply)
        try await fixture.open()
        #expect(fixture.decision.state == .failed(.unavailable, .closeOnly))
        #expect(await fixture.client.probes == [Self.prepare, Self.get, Self.apply])
        #expect(await fixture.steps.isEmpty)
        #expect(await fixture.alternate.probes.isEmpty)
        #expect(await fixture.alternate.events.isEmpty)
    }

    @Test func aLostApprovalChecksTheSameDeviceCheckedOperationWithoutSendingAgain() async throws {
        let file = "approve-here.json"
        let receipt = try Self.recording((file, "target-apply-reply-lost")).body()
        let fixture = try Fixture((file, "phone-prepare-on-target"), steps: [
            .apply(.failure(Self.lost("effect"))), .settled(.failure(FedSettledOutcomeError.timedOut)),
            .settled(.success(receipt)),
        ])
        try await fixture.open()
        try await fixture.submit()
        try await fixture.check()
        #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent", "settled", "settled"])
        #expect(await fixture.client.events.suffix(2).allSatisfy { $0 == .settled("effect", method: Self.apply) })
        #expect(await fixture.alternate.events.isEmpty)
        Self.expectOwnOutcome(fixture, .applied(generation: 7))
    }

    @Test func selectionOrderIsCapturedAndCannotBeChangedAfterClaim() async throws {
        let gate = ReviewTestGate()
        let fixture = try Fixture(("sections.json", "phone-install-with-picks"), steps: [Self.applyStep(Self.appliedBody(), before: [gate])])
        try await fixture.open()
        let sections = fixture.review.picks
        try #require(sections.count == 2)
        let recorded = try Self.recording(("sections.json", "phone-apply-with-selections"))
        let request = try #require(try JSONSerialization.jsonObject(with: Data(recorded.request.utf8)) as? [String: Any])
        let params = try #require(request["params"] as? [String: Any])
        let selections = try #require(params["selections"] as? [String: [String]])
        #expect(fixture.decision.approve(displayed: fixture.decision.displayID) == nil)
        let id = fixture.review.identity.id
        fixture.decision.setSelections([sections[0].key: ["unoffered"]], displayed: fixture.decision.displayID)
        #expect(fixture.decision.approve(displayed: fixture.decision.displayID) == nil)
        fixture.decision.setSelections(selections, displayed: fixture.decision.displayID)
        let write = try #require(fixture.decision.approve(displayed: fixture.decision.displayID))
        await gate.waitUntilParked()
        fixture.decision.setSelections([:], displayed: fixture.decision.displayID)
        #expect(fixture.decision.approve(displayed: fixture.decision.displayID) == nil)
        await gate.release()
        await write.value
        #expect(await fixture.client.events.filter { $0.name == Self.apply } == [
            .tracked(Self.apply, reviewID: id, key: "fresh-1", picks: selections),
        ])
    }

    @Test(arguments: [false, true])
    func onlyTheClaimingVisitShowsItsReviewWhileApplying(sameComputer: Bool) async throws {
        let ref = ("sections.json", "phone-install-with-picks")
        let body = try Self.recording(ref).reviewBody()
        let apply = Self.applyStep(try Self.appliedBody())
        let fixture = try Fixture(ref, body: body, steps: sameComputer ? [.read(.success(body)), apply] : [])
        let claimant = sameComputer ? fixture : try Fixture(("sections.json", "phone-update-with-picks"), steps: [apply])
        let computer = sameComputer ? fixture.computer : CatalogInstalledStore.Computer(publicKey: Self.b, client: claimant.client)
        if !sameComputer { fixture.store.setLiveBindings(accountID: Self.account, computers: [fixture.computer, computer]) }
        try await fixture.open()
        let first = fixture.decision
        let second = claimant.newVisit(in: fixture.store)
        let support = CatalogReviewOffer.Support(canReview: true, canReadSource: true, canCompare: true)
        let reader = CatalogReviewOffer.Reader(binding: computer.installedBinding(accountID: Self.account),
                                               snapshot: claimant.snapshot, support: support)
        let offer = try #require(CatalogReviewOffer.select(package: fixture.package, browse: claimant.browse, readers: [reader]))
        let open = try #require(second.open(offer))
        await open.value
        guard case .ready(let claimed) = second.state else { throw HarnessError.notReady }
        let firstReady = try fixture.ready()
        #expect((firstReady.review.identity == claimed.review.identity) == sameComputer)

        let secondPicks = ["calendar": ["cal-personal", "also-bound"], "digest": ["room-updates"]]
        let firstPicks = sameComputer ? secondPicks : ["calendar": ["cal-shared"], "digest": ["room-planning"]]
        first.setSelections(firstPicks, displayed: first.displayID)
        second.setSelections(secondPicks, displayed: second.displayID)
        try #require(first.canApprove && second.canApprove)
        let write = try #require(second.approve(displayed: second.displayID))
        let pending = Decision.State.pending(.applying(computerKey: computer.publicKey))
        #expect(first.state == pending)
        #expect(second.state == pending)
        #expect(first.displayedChange == claimed.offer.target.change)
        #expect(first.applyingReview == nil)
        #expect(fixture.reopen().applyingReview == nil)
        #expect(second.applyingReview == claimed)
        #expect(second.selections == secondPicks)
        #expect(first.selections == firstPicks)
        #expect(first.approve(displayed: first.displayID) == nil)

        await write.value
        let events = await claimant.client.events
        #expect(events.filter { $0.name == Self.apply } == [
            .tracked(Self.apply, reviewID: claimed.review.identity.id, key: "fresh-1", picks: secondPicks),
        ])
        if !sameComputer { #expect(await fixture.steps == [Self.prepare]) }
    }

    @Test func aReplacedReviewRejectsThePriorButtonEvenWhenBothReviewsAreComplete() async throws {
        let refusal = try Self.recording(("states.json", "compare-replaced")).refusal()
        let successor = try Self.recording(("states.json", "replace-update")).reviewBody()
        let fixture = try Fixture(Self.update, steps: [.read(.failure(refusal)), .read(.success(successor)), Self.applyStep(Self.appliedBody())])
        try await fixture.open()
        let decision = fixture.decision
        let first = decision.displayID
        let child = try #require(decision.childBinding(displayed: decision.displayID, pageID: UUID(), forSource: false))
        _ = await child.read(try child.compare(fixture.package.name)) { true }
        await Self.waitForReviewRead(decision)
        try #require(try fixture.ready().review.identity.id != fixture.review.identity.id && decision.canApprove)
        let oldTap = decision.approve(displayed: first)
        await oldTap?.value
        #expect(await fixture.steps == [Self.prepare, Self.compare, Self.get])
        try #require(oldTap == nil)
        try await fixture.submit()
        #expect(await fixture.client.events.contains(.tracked(Self.apply, reviewID: "<review-4>", key: "fresh-1", picks: nil)))
    }

    @Test func oldEditsAndButtonsCannotChangeAReopenedReviewOrNewChoices() async throws {
        let ref = ("sections.json", "phone-install-with-picks")
        let repeated = try Self.recording(ref).reviewBody()
        let fixture = try Fixture(ref, steps: [.read(.success(repeated)), Self.applyStep(Self.appliedBody())])
        let request = try Self.recording(("sections.json", "phone-apply-with-selections"))
        let frame = try #require(try JSONSerialization.jsonObject(with: Data(request.request.utf8)) as? [String: Any])
        let params = try #require(frame["params"] as? [String: Any])
        let picks = try #require(params["selections"] as? [String: [String]])
        let decision = fixture.decision
        try await fixture.open()
        let old = decision.displayID
        decision.close()
        try await fixture.open()
        let beforeEdit = decision.displayID
        decision.setSelections(picks, displayed: beforeEdit)
        decision.setSelections([:], displayed: old)
        #expect(decision.selections == picks)
        decision.setSelections(picks, displayed: decision.displayID)
        try #require(decision.canApprove)
        let stale = decision.approve(displayed: beforeEdit)
        await stale?.value
        #expect(await fixture.steps == [Self.prepare, Self.prepare])
        try #require(stale == nil)
        try await fixture.submit()
        #expect(await fixture.steps == [Self.prepare, Self.prepare, Self.apply, "allowed", "sent"])
    }

    @Test func deletionBeforeTheFinalCheckVetoesEvenBeforeTheSceneHandlesIt() async throws {
        let suite = "catalog-review-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let deletion = AccountDeletionGate(defaults: defaults)
        let generation = try deletion.activeGeneration()
        let before = ReviewTestGate()
        let fixture = try Fixture(Self.skill, steps: [Self.applyStep(Self.appliedBody(), before: [before])], deletionGate: deletion)
        try await fixture.open()
        let write = try #require(fixture.decision.approve(displayed: fixture.decision.displayID))
        await before.waitUntilParked()
        deletion.reportDeleted(accountID: Self.account, generation: generation)
        #expect(fixture.decision.state == .closed)
        deletion.finishSigningOut()
        await before.release()
        await write.value
        #expect(await fixture.steps == [Self.prepare, Self.apply, "veto"])
        #expect(fixture.decision.state == .closed)
    }

    @Test func aLostReplyAfterReconnectUsesOnlyTheReplacementClientForLookup() async throws {
        let after = ReviewTestGate()
        let fixture = try Fixture(Self.skill, steps: [.apply(.failure(Self.lost("saved-effect")), after: after)])
        try await fixture.open()
        let write = try #require(fixture.decision.approve(displayed: fixture.decision.displayID))
        await after.waitUntilParked()
        let replacement = ScriptedReviewComputer([.settled(.success(try Self.appliedBody()))])
        fixture.store.setLiveBindings(accountID: Self.account, computers: [.init(publicKey: Self.a, client: replacement)])
        await after.release()
        await write.value
        #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent"])
        #expect(await replacement.events == [.settled("saved-effect", method: Self.apply)])
        Self.expectOwnOutcome(fixture, .applied(generation: 7))
    }

    @Test func aConsumedRefusalCannotFollowAnUnpairedComputerBackIntoTheList() async throws {
        let after = ReviewTestGate()
        let fixture = try Fixture(Self.skill, steps: [.apply(.failure(Self.attributed("request_key_conflict")), after: after)])
        try await fixture.open()
        let write = try #require(fixture.decision.approve(displayed: fixture.decision.displayID))
        await after.waitUntilParked()
        fixture.decision.close()
        await after.release()
        await write.value
        let reopened = fixture.reopen()
        try #require(reopened.state == .outcome(.init(computerKey: Self.a, outcome: .refused(code: "request_key_conflict"), origin: .ownKey)))
        fixture.store.setLiveBindings(accountID: Self.account, computers: [])
        fixture.store.setLiveBindings(accountID: Self.account, computers: [fixture.computer])
        #expect(reopened.state == .closed)
        let retry = reopened.checkAgain()
        await retry?.value
        #expect(retry == nil)
        #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent"])
    }

    @Test func aReopenedPendingSheetCanStartOverAfterAConfirmedVeto() async throws {
        let before = ReviewTestGate()
        let fresh = try Self.recording(Self.skill).reviewBody()
        let fixture = try Fixture(Self.skill, steps: [Self.applyStep(Self.appliedBody(), before: [before]), .read(.success(fresh))])
        try await fixture.open()
        let write = try #require(fixture.decision.approve(displayed: fixture.decision.displayID))
        await before.waitUntilParked()
        fixture.decision.close()
        let reopened = fixture.reopen()
        #expect(reopened.state == .pending(.applying(computerKey: Self.a)))
        fixture.clock.set(600100)
        await before.release()
        await write.value
        #expect(reopened.state == .closed)
        let retry = try #require(reopened.open(fixture.initialOffer))
        await retry.value
        #expect(await fixture.steps == [Self.prepare, Self.apply, "veto", Self.prepare])
    }

    @Test(arguments: [false, true])
    func leavingThePackageOrChangingAccountsRetiresItsUnclaimedButton(changeAccount: Bool) async throws {
        try await withCatalogNetwork { @MainActor in
            let body = try Self.recording(Self.skill).reviewBody()
            let package = CatalogPackageID(kind: "skill", name: "@example/hello-skill")
            let other = CatalogPackageID(kind: "skill", name: "@example/other")
            let rows = [package, other].map { catalogRow(kind: $0.kind, name: $0.name) }
            CatalogURLStub.install([.init(url: CatalogURLStub.browseURL(cursor: nil), body: catalogPage(rows: rows))])
            let client = ScriptedReviewComputer([
                .read(.success(Data(#"{"packages":[]}"#.utf8))), .read(.success(body)), .read(.success(body)),
            ])
            let computers = [CatalogInstalledStore.Computer(publicKey: Self.a, client: client)]
            let store = Store(nowMilliseconds: { 100 })
            store.setLiveBindings(accountID: Self.account, computers: computers)
            let visit = CatalogSessionModel(accountID: Self.account,
                profileStore: UserProfileStore(computers: { [] }, permitsWrites: false),
                readers: .init(publicClient: CatalogURLStub.client()), machineIDs: { [:] })
            visit.useReviewStore(store)
            visit.start(computers: computers)
            defer { visit.stop() }
            try #require(await WatchTestSupport.eventually { visit.reviewOffer(for: package) != nil })
            try #require(visit.select(.package(package)))
            let link = Store.Link(package: package, title: "Hello")
            let first = try #require(visit.reviewModel(for: link))
            let offer = try #require(visit.reviewOffer(for: package))
            let open = try #require(first.open(offer))
            await open.value
            try #require(first.canApprove)
            let button = first.displayID
            if changeAccount {
                store.setLiveBindings(accountID: "another-account", computers: [])
                store.setLiveBindings(accountID: Self.account, computers: computers)
            } else {
                try #require(visit.select(.package(other)))
            }
            #expect(first.state == .closed)
            let stale = first.approve(displayed: button)
            await stale?.value
            #expect(await client.events.map(\.name) == [FedOperation.catalogInstalled.rawValue, Self.prepare])
            try #require(stale == nil)
            try #require(visit.select(.package(package)))
            let second = try #require(visit.reviewModel(for: link))
            try #require(second !== first)
            let again = try #require(second.open(offer))
            await again.value
            #expect(second.canApprove)
            #expect(await client.events.map(\.name) == [FedOperation.catalogInstalled.rawValue, Self.prepare, Self.prepare])
        }
    }

    @Test func aReopenedRefusalNeverTurnsAnUpdateIntoAnInstallation() async throws {
        let fixture = try Fixture(Self.update, steps: [.apply(.failure(Self.attributed("request_key_conflict")))])
        try await fixture.open()
        let write = try #require(fixture.decision.approve(displayed: fixture.decision.displayID))
        fixture.decision.close()
        await write.value
        let empty = try CatalogInstalledSnapshot(answer: CatalogInstalledAnswer.decode(Data(#"{"packages":[]}"#.utf8)), freshness: .current)
        let reopened = Decision(accountID: Self.account, link: fixture.link, store: fixture.store, browse: { fixture.browse },
                                reader: { binding, support in .init(binding: binding.installed, snapshot: empty, support: support) })
        reopened.openPending()
        let retry = try #require(reopened.checkAgain())
        await retry.value
        #expect(reopened.state == .closed)
        #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent"])
        #expect(await fixture.alternate.events.isEmpty)
    }

    @Test func aLostReplacementCheckKeepsItsExactQueryAcrossAReconnect() async throws {
        let response = try Self.recording(("states.json", "replace-update")).reviewBody()
        let mismatch = Self.attributed("source_mismatch")
        for reconnectDuringRead in [false, true] {
            let gate = ReviewTestGate()
            let fixture = try Fixture(Self.update, steps: [
                .read(.failure(mismatch)), .read(.failure(HarnessError.lost), gate: gate),
            ])
            try await fixture.open()
            let child = try #require(fixture.decision.childBinding(displayed: fixture.decision.displayID, pageID: UUID(), forSource: true))
            let source = try child.source(#require(fixture.review.sources.first?.descriptor.ref))
            _ = await child.read(source.firstRequest, using: source) { true }
            let recheck = try #require(fixture.decision.checkAgain())
            await gate.waitUntilParked()
            let restored = ScriptedReviewComputer([.read(.success(response))])
            if !reconnectDuringRead {
                await gate.release()
                await recheck.value
            }
            fixture.store.setLiveBindings(accountID: Self.account, computers: [fixture.other, .init(publicKey: Self.a, client: restored)])
            if reconnectDuringRead {
                await gate.release()
                await recheck.value
            }
            #expect(await restored.events.isEmpty)
            #expect(!fixture.decision.canApprove)
            let retry = fixture.decision.checkAgain()
            await retry?.value
            #expect(await fixture.steps == [Self.prepare, Self.source, Self.prepare])
            let request = try #require(await fixture.client.prepareRequests.last)
            #expect(request.replaces == fixture.review.identity.id)
            #expect(await restored.prepareRequests == [request])
            #expect(await restored.events.map(\.name) == [Self.prepare])
            #expect(await fixture.alternate.events.isEmpty)
            #expect(fixture.decision.canApprove)
        }
    }

    @Test func anExpiredSuccessorBodyAlsoRequiresANewCheckWithoutReplaces() async throws {
        let replaced = try Self.recording(("states.json", "compare-replaced")).refusal()
        let fresh = try Self.recording(("states.json", "replace-update")).reviewBody()
        let expired = try Self.derived(fresh) { $0["expires_at_ms"] = 100 }
        let fixture = try Fixture(Self.update, steps: [.read(.failure(replaced)), .read(.success(expired)), .read(.success(fresh))])
        try await fixture.open()
        let child = try #require(fixture.decision.childBinding(displayed: fixture.decision.displayID, pageID: UUID(), forSource: false))
        _ = await child.read(try child.compare(fixture.package.name)) { true }
        await Self.waitForReviewRead(fixture.decision)
        #expect(fixture.decision.state == .failed(.invalid(.expired), .checkAgain))
        let retry = try #require(fixture.decision.checkAgain())
        await retry.value
        #expect(await fixture.steps == [Self.prepare, Self.compare, Self.get, Self.prepare])
        #expect(await fixture.client.events.last == .read(Self.prepare, fields: ["review": "v2"], keys: ["accepts", "change", "review"]))
    }

    @Test func anExpiredSuccessorReadKeepsItsReasonAndNeverReplacesTheExpiredID() async throws {
        let replaced = try Self.recording(("states.json", "compare-replaced")).refusal()
        let expired = try Self.recording(("states.json", "compare-expired")).refusal()
        let fresh = try Self.recording(("states.json", "replace-update")).reviewBody()
        let fixture = try Fixture(Self.update, steps: [.read(.failure(replaced)), .read(.failure(expired)), .read(.success(fresh))])
        try await fixture.open()
        let child = try #require(fixture.decision.childBinding(displayed: fixture.decision.displayID, pageID: UUID(), forSource: false))
        _ = await child.read(try child.compare(fixture.package.name)) { true }
        await Self.waitForReviewRead(fixture.decision)
        #expect(await fixture.steps == [Self.prepare, Self.compare, Self.get])
        let refusal = try #require(CatalogReviewRefusal(expired))
        #expect(fixture.decision.state == .failed(.refused(refusal), .checkAgain))
        let retry = try #require(fixture.decision.checkAgain())
        await retry.value
        #expect(await fixture.client.events.last == .read(Self.prepare, fields: ["review": "v2"], keys: ["accepts", "change", "review"]))
    }

    @Test func aChangedReleaseIsNotAReplacementReviewOrPermissionToReapply() async throws {
        let file = "approve-here.json"
        let stale = try Self.recording((file, "selection-changed-during-prompt")).refusal()
        let noLongerNeeded = try Self.recording((file, "already-approved")).refusal()
        let fixture = try Fixture((file, "prepare-before-selection-change"), steps: [
            .apply(.failure(stale)), .read(.failure(noLongerNeeded))
        ])
        try await fixture.open()
        let displayed = fixture.decision.displayID
        try await fixture.submit()
        let changed = try #require(CatalogReviewRefusal(stale))
        #expect(fixture.decision.state == .failed(.refused(changed), .checkAgain))
        #expect(fixture.decision.approve(displayed: displayed) == nil)
        #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent"])
        let check = try #require(fixture.decision.checkAgain())
        await check.value
        let terminal = try #require(CatalogReviewRefusal(noLongerNeeded))
        #expect(fixture.decision.state == .failed(.refused(terminal), .closeOnly))
        #expect(!fixture.decision.canApprove)
        #expect(fixture.decision.checkAgain() == nil)
        #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent", Self.prepare])
        #expect(await fixture.alternate.events.isEmpty)
    }

    @Test func anInstallCannotTurnIntoApprovalOfAnExistingDependency() async throws {
        let local = try Self.recording(("approve-here.json", "prepare-dependency-only")).reviewBody()
        let fixture = try Fixture(("sections.json", "phone-install-with-picks"), prepareReply: local, steps: [])
        try await fixture.open()
        #expect(fixture.decision.state == .failed(.invalid(.wrongBinding), .checkAgain))
        #expect(!fixture.decision.canApprove)
        #expect(fixture.decision.approve(displayed: fixture.decision.displayID) == nil)
        let prepare = try #require(await fixture.client.prepareRequests.first)
        #expect(prepare.change == ["add": ["name": "@example/flow-board-tidy", "version": "1.0.0"]])
        #expect(await fixture.steps == [Self.prepare])
        #expect(await fixture.alternate.events.isEmpty)
        #expect(fixture.store.pending(for: fixture.package, accountID: Self.account) == nil)
    }

    @Test func recordedDisallowedApplyScenariosAreClassified() async throws {
        typealias Inventory = CatalogReviewFixtureInventory
        let owners = Inventory.entries.filter { $0.owner == .disallowedApplies }.map(\.id)
        #expect(owners.count == 6)
        for id in owners {
            let recording = try Self.recording((id.file, id.name))
            switch id.name {
            case "apply-proposal-review", "apply-incomplete":
                let ref = id.name == "apply-proposal-review" ? ("hire.json", "app-reads-proposal-review")
                    : ("states.json", "prepare-without-flow-consumer")
                let refusal = try #require(CatalogReviewRefusal(recording.refusal()))
                #expect(refusal.kind == (id.name == "apply-proposal-review" ? .proposalBound : .incomplete))
                let fixture = try Fixture(ref, steps: [])
                try await fixture.open()
                #expect(fixture.decision.approve(displayed: fixture.decision.displayID) == nil)
                #expect(await fixture.steps == [Self.prepare])
            case "phone-apply-again", "retry-after-lost-reply":
                let lost = id.name == "retry-after-lost-reply"
                #expect(try Outcome.receipt(recording.body()) == .applied(generation: 7))
                let first = try Self.recording(lost ? ("states.json", "apply-reply-lost") : ("plain-skill.json", "phone-apply")).body()
                let initial = lost ? ("states.json", "prepare-lost-reply") : Self.skill
                let fixture = try Fixture(initial, steps: [lost ? .apply(.failure(Self.lost())) : Self.applyStep(first)])
                try await fixture.open()
                try await fixture.submit()
                #expect(fixture.decision.approve(displayed: fixture.decision.displayID) == nil)
                #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent"])
            case "apply-changed-again", "request-key-conflict":
                let refusal = try recording.refusal()
                let changed = id.name == "apply-changed-again"
                #expect(CatalogReviewRefusal(refusal)?.kind == (changed ? .changed : .keyConflict))
                let initial = try Self.recording(Self.flow).reviewBody()
                let fixture = try Fixture(Self.flow, steps: [.apply(.failure(ManagementTrackedCallError(effect: "effect", underlying: refusal)))])
                try await fixture.open()
                try await fixture.submit()
                if changed {
                    let old = try CatalogReview.decode(initial)
                    #expect(try fixture.ready().review.identity.id != old.identity.id)
                } else {
                    Self.expectOwnOutcome(fixture, .refused(code: "request_key_conflict"))
                    #expect(fixture.decision.approve(displayed: fixture.decision.displayID) == nil)
                }
                #expect(await fixture.steps == [Self.prepare, Self.apply, "allowed", "sent"])
            default:
                Issue.record("Unhandled disallowed apply case: \(id)")
            }
        }
    }
}

private enum HarnessError: Error { case unscripted, notReady, lost }

private actor ReviewTestGate {
    private var parked = false
    private var released = false
    private var reached: [CheckedContinuation<Void, Never>] = []
    private var paused: CheckedContinuation<Void, Never>?

    func waitUntilParked() async {
        if !parked { await withCheckedContinuation { reached.append($0) } }
    }

    func park() async {
        parked = true
        for waiter in reached { waiter.resume() }
        reached.removeAll()
        if !released { await withCheckedContinuation { paused = $0 } }
    }

    func release() {
        released = true
        paused?.resume()
        paused = nil
    }
}

private actor ScriptedReviewComputer: ManagementClient {
    enum Step: Sendable {
        case read(Result<Data, any Error>, gate: ReviewTestGate? = nil)
        case apply(Result<ManagementTrackedReply, any Error>, before: [ReviewTestGate] = [], after: ReviewTestGate? = nil,
                   writesFrame: Bool = true)
        case undispatched(any Error)
        case settled(Result<Data, any Error>)
    }

    enum Event: Equatable, Sendable {
        case read(String, fields: [String: String], keys: [String])
        case tracked(String, reviewID: String, key: String, picks: [String: [String]]?)
        case checked(Bool)
        case sent
        case settled(String, method: String)

        var name: String {
            switch self {
            case .read(let method, _, _), .tracked(let method, _, _, _): method
            case .checked(let allowed): allowed ? "allowed" : "veto"
            case .sent: "sent"
            case .settled: "settled"
            }
        }
    }

    private var steps: [Step]
    struct PrepareRequest: Sendable, Equatable {
        let change: [String: [String: String]]
        let replaces: String?
        let review: String
    }
    private(set) var prepareRequests: [PrepareRequest] = []
    private(set) var events: [Event] = []
    private(set) var probes: [String] = []
    private var unavailable: Set<String> = []

    init(_ steps: [Step]) { self.steps = steps }
    func disable(_ method: String) { unavailable.insert(method) }

    func isOperationAvailable(_ method: String) async -> Bool {
        probes.append(method)
        return !unavailable.contains(method)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.catalogReviewPrepare.rawValue {
            let change = try #require(params["change"] as? [String: [String: String]])
            let review = try #require(params["review"] as? String)
            prepareRequests.append(.init(change: change, replaces: params["replaces"] as? String, review: review))
        }
        events.append(.read(method, fields: params.compactMapValues { $0 as? String }, keys: params.keys.sorted()))
        guard !steps.isEmpty, case .read(let result, let gate) = steps.removeFirst() else { throw HarnessError.unscripted }
        await gate?.park()
        return try result.get()
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        events.append(.tracked(method, reviewID: params["review_id"] as? String ?? "", key: params["request_key"] as? String ?? "",
                               picks: params["selections"] as? [String: [String]]))
        guard !steps.isEmpty else { throw HarnessError.unscripted }
        let step = steps.removeFirst()
        if case .undispatched(let error) = step { throw error }
        guard case .apply(let result, let before, let after, let writesFrame) = step else { throw HarnessError.unscripted }
        let checks = before.isEmpty ? [nil] : before.map(Optional.some)
        for gate in checks {
            await gate?.park()
            let allowed = dispatchAllowed?() ?? false
            events.append(.checked(allowed))
            guard allowed else { throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto())) }
        }
        if writesFrame { events.append(.sent) }
        await after?.park()
        return try result.get()
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        events.append(.settled(effect, method: method))
        guard !steps.isEmpty, case .settled(let result) = steps.removeFirst() else { throw HarnessError.unscripted }
        return try result.get()
    }
}
