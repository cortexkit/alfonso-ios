import Foundation
import SubcFed
import Synchronization
import Testing
@testable import Alfonso

@MainActor struct CatalogKeySaveTests {
    private typealias Object = [String: Any]
    private typealias Decision = CatalogReviewDecisionModel
    private static let account = "account"
    private static let studio = String(repeating: "07", count: 32)
    private static let office = String(repeating: "08", count: 32)
    private static let ref = "catalog:key-save-fixture"
    private static let id = "key-save-review"
    private static let names = [studio: "Studio", office: "Office"]
    private static let expiredReview = ManagementCallError(message: "Expired fixture", code: "review_expired")
    private static let outstandingGetTrace: [Event] = [.target, .load, .seal, .deviceCheck, .get(id)]
    private static let depositTrace = outstandingGetTrace + [.describe(["openai"]), .target, .preSend, .deposit(ref)]
    private static let lookup = Event.lookup(effect: "key-effect", method: FedOperation.keyDeposit.rawValue)

    @Test(arguments: [false, true])
    func oneSaveServesTheCheckedFlowsInReviewOrder(twoFlows: Bool) async throws {
        let fixture = try Fixture(twoFlows: twoFlows)
        let model = try await fixture.open()
        let binding = try await fixture.binding(model)
        #expect(binding.group.packages.map(\.name) == (twoFlows
            ? ["@example/flow-note", "@example/flow-watch"] : ["@example/flow-watch"]))
        #expect(binding.group.packages.allSatisfy { $0.version == "1.0.0" })
        #expect(binding.computerName == "Studio")
        let save = try fixture.child(model, binding: binding)
        #expect(!model.canApprove)
        #expect(model.approve(displayed: binding.displayID) == nil)
        fixture.record.clear()

        let task = try #require(save.save(.apiKey("Invented key")))
        #expect(save.save(.apiKey("Repeated tap")) == nil)
        await task.value

        #expect(save.state == .outcome(.saved(id: "vault/receipt")))
        #expect(fixture.record.events == [.target, .load, .seal, .deviceCheck, .get(Self.id),
                                         .describe(["openai"]), .target, .preSend, .deposit(Self.ref)])
        #expect(model.canApprove)
    }

    enum EarlyFailure: CaseIterable { case noVaultKey, noPhoneKey, invalidInput, failedCheck }

    @Test(arguments: EarlyFailure.allCases)
    func failureBeforeConfirmationNeverStartsAReviewReadOrDeposit(cause: EarlyFailure) async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let binding = try await fixture.binding(model)
        if cause == .noVaultKey { await fixture.client.setKeys(Data()) }
        let save = try fixture.child(model, binding: binding, keyAvailable: cause != .noPhoneKey, authenticates: cause != .failedCheck)
        fixture.record.clear()

        let task = try #require(save.save(.apiKey(cause == .invalidInput ? " \t" : "Invented key")))
        await task.value

        let expected: (CatalogKeySave.State, [Event]) = switch cause {
        case .noVaultKey: (.failed(.setupRequired), [.target])
        case .noPhoneKey: (.failed(.setupRequired), [.target, .load])
        case .invalidInput: (.failed(.invalidInput), [.target, .load, .seal])
        case .failedCheck: (.failed(.authentication), [.target, .load, .seal, .deviceCheck])
        }
        #expect(save.state == expected.0)
        #expect(fixture.record.events == expected.1)
        #expect(model.canApprove)
    }

    @Test(arguments: [false, true])
    func changingOnlyTheVaultKeyOrMemberDuringDeviceCheckNeverReseals(changeMember: Bool) async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let binding = try await fixture.binding(model)
        let check = Gate()
        let save = try fixture.child(model, binding: binding, check: check)
        fixture.record.clear()
        let task = try #require(save.save(.apiKey("Invented key")))
        await check.waitUntilParked()

        #expect(save.state == .checkingDevice)
        await fixture.client.setKeys(try Self.keys(computer: changeMember ? Self.office : Self.studio,
                                                  byte: changeMember ? "03" : "04"))
        await check.release()
        await task.value

        #expect(save.state == .failed(.setupRequired))
        #expect(fixture.record.events == [.target, .load, .seal, .deviceCheck, .get(Self.id), .describe(["openai"]), .target])
        #expect(model.canApprove)
    }

    @Test func changedFormWithholdsDepositButLeavesTheReviewDecisionUsable() async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let binding = try await fixture.binding(model)
        let check = Gate()
        let save = try fixture.child(model, binding: binding, check: check)
        fixture.record.clear()
        let task = try #require(save.save(.apiKey("Invented key")))
        await check.waitUntilParked()
        await fixture.client.setDescription(Data(#"{"providers":{"openai":{"display_name":"Invented provider","mode":"key","connected":false,"fields":null}}}"#.utf8))
        await check.release()
        await task.value

        #expect(save.state == .failed(.changedForm))
        #expect(fixture.record.events == [.target, .load, .seal, .deviceCheck, .get(Self.id), .describe(["openai"])])
        #expect(model.canApprove)
    }

    enum UnansweredRead: CaseIterable { case target, description, confirmation }

    @Test(arguments: UnansweredRead.allCases, [false, true])
    func aLostConnectionIsNotReportedAsMissingSetupOrAChangedForm(read: UnansweredRead, refused: Bool) async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let binding = try await fixture.binding(model)
        let save = try fixture.child(model, binding: binding)
        let code = read == .description ? "invalid_params" : "phone_not_registered"
        let failure = refused ? ManagementCallError(message: "Invented refusal", code: code) as any Error
            : FedFailure.disconnected as any Error
        switch read {
        case .target: await fixture.client.failKeys(failure)
        case .description: await fixture.client.failDescribe(failure)
        case .confirmation: await fixture.client.failKeys(failure, afterReads: 1)
        }
        fixture.record.clear()

        let task = try #require(save.save(.apiKey("Invented key")))
        await task.value

        let described = Self.outstandingGetTrace + [.describe(["openai"])]
        let events: [Event] = switch read {
        case .target: [.target]
        case .description: described
        case .confirmation: described + [.target]
        }
        #expect(fixture.record.events == events)
        if refused {
            // A coded reply is a definite answer from the computer.
            #expect(save.state == .failed(read == .description ? .changedForm : .setupRequired))
        } else {
            #expect(save.state == .failed(.connectionUnavailable))
        }
        #expect(model.canApprove)
    }

    @Test func aChangedFormStopsOfferingTheEarlierDescriptionUntilAFreshReadOffersIt() async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let displayed = model.displayID
        let earlier = try #require(await model.signIns(displayed: displayed))
        let binding = try #require(model.keyBindings(displayed: displayed, signIns: earlier).first)
        let check = Gate()
        let save = try fixture.child(model, binding: binding, check: check)
        let task = try #require(save.save(.apiKey("Invented key")))
        await check.waitUntilParked()
        await fixture.client.setDescription(Data(#"{"providers":{"openai":{"display_name":"Invented provider","mode":"key","connected":false,"fields":null}}}"#.utf8))
        await check.release()
        await task.value

        #expect(save.state == .failed(.changedForm))
        #expect(model.keyBindings(displayed: displayed, signIns: earlier).isEmpty)
        model.closeKeySave()
        #expect(model.displayID == displayed)
        #expect(model.keyBindings(displayed: displayed, signIns: earlier).isEmpty)
        let changed = try #require(await model.signIns(displayed: displayed))
        #expect(model.keyBindings(displayed: displayed, signIns: changed).isEmpty)

        await fixture.client.setDescription(Data(#"{"providers":{"openai":{"display_name":"Invented provider","mode":"key","connected":false}}}"#.utf8))
        let fresh = try #require(await model.signIns(displayed: displayed))
        #expect(model.keyBindings(displayed: displayed, signIns: fresh).count == 1)
        #expect(fixture.record.events.filter { $0 == .preSend }.isEmpty)
    }

    enum Handover: CaseIterable { case secondVisit, leaving, afterLeaving }

    @Test(arguments: Handover.allCases)
    func replacingOrLeavingTheAttachedVisitClosesKeySavesAndForcesARecheck(handover: Handover) async throws {
        try await withCatalogNetwork { @MainActor in
            let fixture = try Fixture()
            let renamed = try Self.renamedReview(fixture.body)
            await fixture.client.setPrepare(renamed)
            let first = fixture.visit()
            defer { first.stop() }
            if handover == .afterLeaving { first.stop() }
            let model = try await fixture.open()
            let save = try fixture.child(model, binding: try await fixture.binding(model))
            var second: CatalogSessionModel?
            defer { second?.stop() }

            switch handover {
            case .secondVisit, .afterLeaving: second = fixture.visit()
            case .leaving: first.stop()
            }
            if handover == .afterLeaving {
                // Visits that follow one another never hand over a live store.
                #expect(save.state == .editing && save.lease.isLive)
                #expect(Self.isReady(model.state))
                return
            }
            #expect(save.state == .closed)
            #expect(!save.lease.isLive)
            #expect(save.save(.apiKey("Late input")) == nil)
            #expect(model.state == .failed(.baselineChanged, .checkAgain))
            #expect(!model.canApprove)
            await fixture.client.setPrepare(fixture.body)
            // A check needs the new visit's installed reads to be done.
            if let second { _ = try await fixture.offer(in: second) }
            fixture.record.clear()
            let recheck = try #require(model.checkAgain())
            await recheck.value
            #expect(Self.isReady(model.state))
            #expect(fixture.record.events == [.prepare])
        }
    }

    private static func isReady(_ state: Decision.State) -> Bool {
        if case .ready = state { return true }
        return false
    }

    /// The same review under another ID. A recheck never accepts the ID it retired.
    private static func renamedReview(_ body: Data) throws -> Data {
        var review = try object(body)
        review["review_id"] = id + "-before-recheck"
        return try JSONSerialization.data(withJSONObject: review)
    }

    @Test(arguments: [false, true])
    func disprovedReviewRetiresBothReviewsOnThatPairingAndNoOtherPairing(refused: Bool) async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let retained = try await fixture.open()
        let other = try await fixture.open(computer: Self.office)
        let retainedButton = retained.displayID
        let binding = try await fixture.binding(model)
        let save = try fixture.child(model, binding: binding)
        #expect(retained.approve(displayed: retainedButton) == nil)
        if refused {
            await fixture.client.setGet(.failure(ManagementCallError(message: "Expired fixture", code: "review_expired")))
        } else {
            var changed = try Self.object(fixture.body)
            changed["review_digest"] = String(repeating: "a", count: 64)
            await fixture.client.setGet(.success(try JSONSerialization.data(withJSONObject: changed)))
        }
        fixture.record.clear()

        let task = try #require(save.save(.apiKey("Invented key")))
        await task.value
        #expect(save.state == .failed(.reviewChanged))
        #expect(save.retainedOutcome == nil)
        #expect(fixture.record.events == [.target, .load, .seal, .deviceCheck, .get(Self.id)])
        guard case .failed(.read, .checkAgain) = model.state else { Issue.record("Expected the old review to retire"); return }
        #expect(!model.canApprove)
        #expect(model.approve(displayed: binding.displayID) == nil)
        #expect(retained.approve(displayed: retainedButton) == nil)
        let fresh = try await fixture.open()
        #expect(!fresh.canApprove)
        #expect(fresh.approve(displayed: fresh.displayID) == nil)
        #expect(fixture.record.events.filter { $0 == .install }.isEmpty)

        #expect(other.canApprove)
        let install = try #require(other.approve(displayed: other.displayID))
        await install.value
        #expect(fixture.otherRecord.events.filter { $0 == .install }.count == 1)
    }

    @Test func lateKeyReviewRefusalAfterPresenterReleaseRefusesNextInstall() async throws {
        let fixture = try Fixture()
        var original: Decision? = try await fixture.open()
        weak var presenter = original
        let retained = try await fixture.open()
        let retainedButton = retained.displayID
        let pending = try await fixture.saveWaitingForReview(try #require(original), reply: .failure(Self.expiredReview))

        original?.closeKeySave()
        original?.close()
        original = nil
        #expect(presenter == nil)
        #expect(pending.save.state == .closed)
        #expect(retained.canApprove)

        await pending.get.release()
        await pending.task.value

        #expect(pending.save.state == .closed)
        guard case .failed(.read(.refused(let refusal)), .checkAgain) = retained.state else {
            Issue.record("The late refusal did not retire the matching review")
            return
        }
        #expect(refusal.kind == .expired)
        let obsoleteInstall = retained.approve(displayed: retainedButton)
        await obsoleteInstall?.value
        #expect(obsoleteInstall == nil)
        #expect(fixture.record.events == Self.outstandingGetTrace)
    }

    @Test func lateKeyReviewMismatchVetoesInstallAtTheFinalTransportCheck() async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let pending = try await fixture.saveWaitingForReview(model, reply: .success(Self.changedDigest(in: fixture.body)))
        model.closeKeySave()
        let preSend = Gate()
        await fixture.client.setInstallPreSend(preSend)
        let continuation = try #require(model.approve(displayed: model.displayID))
        await preSend.waitUntilParked()

        await pending.get.release()
        await pending.task.value
        #expect(pending.save.state == .closed)
        guard case .pending(.applying) = model.state else {
            await preSend.release()
            await continuation.value
            Issue.record("An outstanding Install should settle its own state")
            return
        }
        await preSend.release()
        await continuation.value

        #expect(model.state == .failed(.read(.invalidContent(.wrongBinding)), .checkAgain))
        #expect(fixture.record.events == Self.outstandingGetTrace + [.installPreSend])
    }

    @Test func lateKeyReviewRefusalDoesNotHideAnAlreadyReturnedInstall() async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let pending = try await fixture.saveWaitingForReview(model, reply: .failure(Self.expiredReview))
        model.closeKeySave()
        await fixture.client.returnInstallReceipt()
        let install = try #require(model.approve(displayed: model.displayID))
        await install.value
        let installed = Decision.State.outcome(.init(computerKey: Self.studio, outcome: .applied(generation: 7), origin: .ownKey))
        #expect(model.state == installed)

        await pending.get.release()
        await pending.task.value

        #expect(pending.save.state == .closed)
        #expect(model.state == installed)
        #expect(fixture.record.events == Self.outstandingGetTrace + [.install])
    }

    @Test(arguments: [false, true])
    func harmlessLateKeyReviewReplyLeavesInstallUsable(unavailable: Bool) async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let reply: Result<Data, any Error> = unavailable ? .failure(Fault.unscripted) : .success(fixture.body)
        let pending = try await fixture.saveWaitingForReview(model, reply: reply)
        model.closeKeySave()
        await pending.get.release()
        await pending.task.value

        #expect(pending.save.state == .closed)
        #expect(model.canApprove)
        let install = try #require(model.approve(displayed: model.displayID))
        await install.value
        #expect(fixture.record.events == Self.outstandingGetTrace + [.install])
    }

    enum OtherReviewBinding: CaseIterable { case otherComputer, differentDigest, newPairing }

    @Test(arguments: OtherReviewBinding.allCases)
    func lateProofCannotVetoInstallOnAnotherReviewBinding(other: OtherReviewBinding) async throws {
        let fixture = try Fixture()
        let original = try await fixture.open()
        let pending = try await fixture.saveWaitingForReview(original, reply: .failure(Self.expiredReview))
        original.closeKeySave()
        switch other {
        case .otherComputer: break
        case .differentDigest: try await fixture.client.setPrepare(Self.changedDigest(in: fixture.body))
        case .newPairing:
            fixture.store.setLiveBindings(accountID: Self.account, computers: [fixture.otherComputer])
            fixture.store.setLiveBindings(accountID: Self.account, computers: fixture.computers)
        }
        let next = try await fixture.open(computer: other == .otherComputer ? Self.office : Self.studio)
        #expect(next.canApprove)
        await pending.get.release()
        await pending.task.value

        #expect(pending.save.state == .closed)
        #expect(next.canApprove)
        let install = try #require(next.approve(displayed: next.displayID))
        await install.value
        if other == .otherComputer {
            #expect(fixture.record.events == Self.outstandingGetTrace)
            #expect(fixture.otherRecord.events == [.prepare, .install])
        } else {
            #expect(fixture.record.events == Self.outstandingGetTrace + [.prepare, .install])
        }
    }

    @Test func staleControlCannotOpenEvenOnTheSameReviewAfterASelectionChange() async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let binding = try await fixture.binding(model)
        model.setSelections(["changed": []], displayed: binding.displayID)
        #expect(model.openKeySave(binding) == nil)
        #expect(model.displayID != binding.displayID)
        #expect(!binding.isCurrent)
        #expect(fixture.record.events == [.prepare, .describe(["openai"])])
    }

    enum Interruption: CaseIterable { case cancel, background, close, selection, expiry, unpair, account, client }

    @Test(arguments: Interruption.allCases)
    func revocationDuringDeviceCheckStopsBeforeAnyFollowupRead(change: Interruption) async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let binding = try await fixture.binding(model)
        let check = Gate()
        let save = try fixture.child(model, binding: binding, check: check)
        fixture.record.clear()
        let task = try #require(save.save(.apiKey("Invented key")))
        await check.waitUntilParked()

        switch change {
        case .cancel: model.closeKeySave()
        case .background: model.backgroundKeySave()
        case .close: model.close()
        case .selection: model.setSelections(["changed": []], displayed: binding.displayID)
        case .expiry: fixture.clock.set(binding.review.expiresAtMilliseconds)
        case .unpair: fixture.store.revokeObsoleteBindings(accountID: Self.account, computers: [fixture.otherComputer])
        case .account: fixture.store.revokeObsoleteBindings(accountID: "another-account", computers: fixture.computers)
        case .client: fixture.store.revokeObsoleteBindings(accountID: Self.account, computers: [
            .init(publicKey: Self.studio, client: fixture.otherClient), fixture.otherComputer,
        ])
        }
        #expect(!save.lease.isLive)
        await check.release()
        await task.value

        #expect(save.state == .closed)
        #expect(fixture.record.events == [.target, .load, .seal, .deviceCheck])
    }

    @Test(arguments: [false, true])
    func packageDecisionCanBeMadeFromARetainedOrNewControlAfterCancelling(fresh: Bool) async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let binding = try await fixture.binding(model)
        let save = try fixture.child(model, binding: binding)
        let retained = { model.approve(displayed: binding.displayID) }
        fixture.record.clear()
        #expect(retained() == nil)
        model.closeKeySave()
        #expect(save.state == .closed)
        #expect(save.save(.apiKey("A stale tap")) == nil)

        let decision = fresh ? try await fixture.open() : model
        #expect(decision.canApprove)
        let task = try #require(fresh ? decision.approve(displayed: decision.displayID) : retained())
        await task.value
        #expect(fixture.record.events == (fresh ? [.prepare, .install] : [.install]))
    }

    @Test func uncertainDepositDoesNotClaimOrRetireThePackageDecision() async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let binding = try await fixture.binding(model)
        let save = try fixture.child(model, binding: binding)
        await fixture.client.loseDepositReply()
        fixture.record.clear()
        let task = try #require(save.save(.apiKey("Invented key")))
        await task.value

        #expect(save.state == .outcome(.checkable(effect: "key-effect")))
        #expect(fixture.record.events == [.target, .load, .seal, .deviceCheck, .get(Self.id),
                                         .describe(["openai"]), .target, .preSend, .deposit(Self.ref)])
        #expect(model.canApprove)
    }

    @Test func preSendBackOffersOnlyTheCurrentUnsentReferenceAcrossVisits() async throws {
        let fixture = try Fixture()
        let origin = try await fixture.open()
        let observer = try await fixture.open()
        let editor = try await fixture.open()
        let form = try fixture.child(origin, binding: try await fixture.binding(origin))
        let initialButton = try await fixture.binding(observer)
        let initialEditor = try fixture.child(editor, binding: try await fixture.binding(editor))
        let connecting = Gate()
        await fixture.client.setPreSend(connecting)
        fixture.record.clear()

        let first = try #require(form.save(.apiKey("Invented first input")))
        await connecting.waitUntilParked()
        #expect(form.retainedOutcome?.status == .sending)
        origin.closeKeySave()
        #expect(observer.openKeySave(initialButton) == nil)
        await connecting.release()
        await first.value

        let noWrite = Array(Self.depositTrace.dropLast())
        #expect(fixture.record.events == noWrite)
        #expect(form.save(.apiKey("Outdated input")) == nil)
        #expect(observer.openKeySave(initialButton) == nil)
        #expect(initialEditor.save(.apiKey("Invented input from an old form")) == nil)
        #expect(initialEditor.state == .failed(.requestAlreadyStarted))
        editor.closeKeySave()

        let oldResult = try #require(observer.keyOutcomeBindings(displayed: observer.displayID).first)
        let oldRetry = try await fixture.binding(observer)
        let oldEditor = try fixture.child(editor, binding: try await fixture.binding(editor))
        let approval = Gate()
        let retry = try fixture.child(origin, binding: try await fixture.binding(origin), check: approval)
        let connectingAgain = Gate()
        await fixture.client.setPreSend(connectingAgain)
        fixture.record.clear()

        #expect(retry.state == .editing && !retry.hasInputForTesting)
        #expect(fixture.store.keySaveStatus(for: oldResult) == .outcome(.notSent, checking: false))
        #expect(fixture.record.events.isEmpty)
        let second = try #require(retry.save(.apiKey("Invented fresh input")))
        await approval.waitUntilParked()
        #expect(fixture.store.keySaveStatus(for: oldResult) == .outcome(.notSent, checking: false))
        #expect(observer.openKeySave(oldRetry) == nil)
        #expect(fixture.record.events == [.target, .load, .seal, .deviceCheck])
        await approval.release()
        await connectingAgain.waitUntilParked()
        #expect(fixture.store.keySaveStatus(for: oldResult) == nil)
        origin.closeKeySave()
        await connectingAgain.release()
        await second.value

        let newerResult = try #require(observer.keyOutcomeBindings(displayed: observer.displayID).first)
        #expect(newerResult.entry != oldResult.entry)
        #expect(fixture.store.keySaveStatus(for: newerResult) == .outcome(.notSent, checking: false))
        #expect(observer.openKeyOutcome(oldResult) == nil)
        #expect(observer.openKeySave(oldRetry) == nil)
        #expect(oldEditor.save(.apiKey("Invented stale replacement input")) == nil)
        #expect(oldEditor.state == .failed(.requestAlreadyStarted))
        _ = try await fixture.binding(observer)
        #expect(fixture.record.events == noWrite + [.describe(["openai"])])
    }

    @Test(arguments: [false, true])
    func onlyAProvenUnsentStatusReadBackOffersAnotherForm(refused: Bool) async throws {
        let fixture = try Fixture()
        let origin = try await fixture.open()
        let observer = try await fixture.open()
        let form = try fixture.child(origin, binding: try await fixture.binding(origin))
        let report = try #require(await observer.signIns(displayed: observer.displayID))
        let lookup = Gate()
        await fixture.client.loseDepositReply()
        if refused {
            await fixture.client.setLookup(.failure(ManagementCallError(message: "Invented refusal", code: "exists")), gate: lookup)
        } else {
            await fixture.client.setLookup(.failure(FedFailure.mutationNotSent(code: "not_sent")), gate: lookup)
        }
        fixture.record.clear()

        let send = try #require(form.save(.apiKey("Invented input")))
        await send.value
        let result = try #require(form.retainedOutcome)
        #expect(result.status == .outcome(.checkable(effect: "key-effect"), checking: false))
        #expect(observer.keyBindings(displayed: observer.displayID, signIns: report).isEmpty)
        let check = try #require(result.checkStatus())
        await lookup.waitUntilParked()
        #expect(result.status == .outcome(.checkable(effect: "key-effect"), checking: true))
        #expect(observer.keyBindings(displayed: observer.displayID, signIns: report).isEmpty)
        await lookup.release()
        await check.value

        let expected: CatalogKeyClient.Outcome = refused ? .refused(.exists) : .notSent
        #expect(result.status == .outcome(expected, checking: false))
        #expect(result.checkStatus() == nil)
        let retained = try #require(observer.keyOutcomeBindings(displayed: observer.displayID).first)
        let actions = observer.keyBindings(displayed: observer.displayID, signIns: report)
        #expect(actions.count == (refused ? 0 : 1))
        #expect(result.binding.entry == retained.entry)
        #expect(fixture.record.events == Self.depositTrace + [Self.lookup])
    }

    @Test(arguments: [false, true])
    func reopenedProviderShowsTheOutstandingRequestAndOnlyChecksOnTap(background: Bool) async throws {
        let fixture = try Fixture()
        let original = try await fixture.open()
        let binding = try await fixture.binding(original)
        let save = try fixture.child(original, binding: binding)
        let dispatch = Gate()
        await fixture.client.loseDepositReply(gate: dispatch)
        fixture.record.clear()

        let send = try #require(save.save(.apiKey("Invented first input")))
        await dispatch.waitUntilParked()
        #expect(fixture.record.events == Self.depositTrace)
        if background { original.backgroundKeySave() } else { original.close() }
        #expect(save.state == .closed)
        #expect(save.save(.apiKey("Late input")) == nil)
        #expect(save.retainedOutcome?.checkStatus() == nil)

        let reopened = try await fixture.open()
        await fixture.client.setDescription(Data(#"{"providers":{"openai":{"display_name":"Invented provider","mode":"key","connected":true}}}"#.utf8))
        let signIns = try #require(await reopened.signIns(displayed: reopened.displayID))
        #expect(signIns.providers["openai"]?.status == .connected)
        #expect(reopened.keyBindings(displayed: reopened.displayID, signIns: signIns).isEmpty)
        let action = try #require(reopened.keyOutcomeBindings(displayed: reopened.displayID).first)
        let outcome = try #require(reopened.openKeyOutcome(action))
        #expect(outcome.status == .sending)
        #expect(outcome.checkStatus() == nil)
        let reopenedTrace = Self.depositTrace + [.prepare, .describe(["openai"])]
        #expect(fixture.record.events == reopenedTrace)

        await dispatch.release()
        await send.value
        #expect(save.state == .closed)
        #expect(save.retainedOutcome?.status == nil)
        #expect(outcome.status == .outcome(.checkable(effect: "key-effect"), checking: false))
        #expect(fixture.record.events == reopenedTrace)

        let lookup = Gate()
        await fixture.client.setLookup(.failure(FedFailure.disconnected), gate: lookup)
        let check = try #require(outcome.checkStatus())
        await lookup.waitUntilParked()
        #expect(outcome.status == .outcome(.checkable(effect: "key-effect"), checking: true))
        #expect(outcome.checkStatus() == nil)
        #expect(fixture.record.events == reopenedTrace + [Self.lookup])
        reopened.closeKeySave()
        #expect(outcome.checkStatus() == nil)
        #expect(reopened.openKeyOutcome(action) == nil)
        await lookup.release()
        await check.value
        #expect(outcome.status == nil)

        await fixture.client.setDescription(Data(#"{"providers":{}}"#.utf8))
        let unavailable = try #require(await reopened.signIns(displayed: reopened.displayID))
        #expect(unavailable.providers["openai"] == nil)
        let secondAction = try #require(reopened.keyOutcomeBindings(displayed: reopened.displayID).first)
        let again = try #require(reopened.openKeyOutcome(secondAction))
        #expect(again.canCheck)
        await fixture.client.setLookup(.success(Computer.receipt))
        let secondCheck = try #require(again.checkStatus())
        await secondCheck.value
        #expect(again.status == .outcome(.saved(id: "vault/receipt"), checking: false))
        #expect(again.checkStatus() == nil)
        #expect(reopened.canApprove)
        let install = try #require(reopened.approve(displayed: reopened.displayID))
        await install.value
        #expect(fixture.record.events == reopenedTrace + [Self.lookup, .describe(["openai"]), Self.lookup, .install])
    }

    @Test(arguments: [false, true])
    func lossOfAccountOrPairingDiscardsTheEntryBeforeALateReply(unpair: Bool) async throws {
        let fixture = try Fixture()
        let original = try await fixture.open()
        let binding = try await fixture.binding(original)
        let save = try fixture.child(original, binding: binding)
        let dispatch = Gate()
        await fixture.client.loseDepositReply(gate: dispatch)
        fixture.record.clear()
        let send = try #require(save.save(.apiKey("Invented input")))
        await dispatch.waitUntilParked()

        if unpair {
            fixture.store.setLiveBindings(accountID: Self.account, computers: [fixture.otherComputer])
        } else {
            fixture.store.setLiveBindings(accountID: nil, computers: [])
        }
        fixture.store.setLiveBindings(accountID: Self.account, computers: fixture.computers)
        let reopened = try await fixture.open()
        #expect(reopened.keyOutcomeBindings(displayed: reopened.displayID).isEmpty)
        await dispatch.release()
        await send.value

        #expect(save.state == .closed)
        #expect(original.keyOutcomeBindings(displayed: original.displayID).isEmpty)
        #expect(reopened.keyOutcomeBindings(displayed: reopened.displayID).isEmpty)
        let fresh = try await fixture.binding(reopened)
        #expect(fresh.slot == binding.slot)
        #expect(fresh.review == binding.review)
        #expect(fixture.record.events == Self.depositTrace + [.prepare, .describe(["openai"])])
        #expect(fixture.otherRecord.events.isEmpty)
    }

    @Test(arguments: [false, true])
    func twoScenesReserveOnePromptAndOnlyAFailedPreparationReleasesTheSlot(firstAuthenticates: Bool) async throws {
        try await withCatalogNetwork { @MainActor in
            let fixture = try Fixture()
            // The first review has its own ID, so the recheck after the second
            // visit starts can return the review every later step names.
            let renamed = try Self.renamedReview(fixture.body)
            await fixture.client.setPrepare(renamed)
            let firstVisit = fixture.visit()
            defer { firstVisit.stop() }
            let first = try await fixture.open(in: firstVisit)
            let secondVisit = fixture.visit()
            defer { secondVisit.stop() }
            // Starting a second visit while the first is still attached hands
            // installed reads to the new visit, so the first visit's review
            // must be checked again before it can offer a key save.
            #expect(first.state == .failed(.baselineChanged, .checkAgain))
            await fixture.client.setPrepare(fixture.body)
            // A check needs the new visit's installed reads to be done.
            _ = try await fixture.offer(in: secondVisit)
            let recheck = try #require(first.checkAgain())
            await recheck.value
            #expect(Self.isReady(first.state))
            let second = try await fixture.open(in: secondVisit)
            let firstBinding = try await fixture.binding(first)
            let secondBinding = try await fixture.binding(second)
            let authentication = Gate()
            let winner = try fixture.child(first, binding: firstBinding, check: authentication, authenticates: firstAuthenticates)
            let loser = try fixture.child(second, binding: secondBinding)
            fixture.record.clear()

            let attempt = try #require(winner.save(.apiKey("Invented first input")))
            #expect(loser.save(.apiKey("Different invented input")) == nil)
            #expect(loser.state == .failed(.requestAlreadyStarted))
            #expect(loser.retainedOutcome == nil)
            await authentication.waitUntilParked()
            let preparation: [Event] = [.target, .load, .seal, .deviceCheck]
            #expect(fixture.record.events == preparation)
            await authentication.release()
            await attempt.value

            second.closeKeySave()
            if firstAuthenticates {
                #expect(fixture.record.events == Self.depositTrace)
                #expect(second.keyOutcomeBindings(displayed: second.displayID).count == 1)
                let report = try #require(await second.signIns(displayed: second.displayID))
                #expect(report.providers["openai"]?.keyForm == .apiKey)
                #expect(second.keyBindings(displayed: second.displayID, signIns: report).isEmpty)
                #expect(fixture.record.events == Self.depositTrace + [.describe(["openai"])])
                return
            }
            #expect(winner.state == .failed(.authentication))
            #expect(second.keyOutcomeBindings(displayed: second.displayID).isEmpty)
            let freshBinding = try await fixture.binding(second)
            let retry = try fixture.child(second, binding: freshBinding)
            let task = try #require(retry.save(.apiKey("A new deliberate input")))
            await task.value
            #expect(retry.state == .outcome(.saved(id: "vault/receipt")))
            #expect(fixture.record.events == preparation + [.describe(["openai"])] + Self.depositTrace)
        }
    }

    @Test func identicalReviewIDsOnDifferentComputersNeverShareAnEntryOrLookup() async throws {
        let fixture = try Fixture()
        let studio = try await fixture.open(computer: Self.studio)
        let office = try await fixture.open(computer: Self.office)
        let studioBinding = try await fixture.binding(studio)
        let officeBinding = try await fixture.binding(office)
        #expect(studioBinding.review.id == officeBinding.review.id)
        #expect(studioBinding.group == officeBinding.group)
        let studioForm = try fixture.child(studio, binding: studioBinding)
        let officeForm = try fixture.child(office, binding: officeBinding)
        let studioDispatch = Gate()
        await fixture.client.loseDepositReply(gate: studioDispatch)
        fixture.record.clear()
        fixture.otherRecord.clear()

        let studioSend = try #require(studioForm.save(.apiKey("Invented studio input")))
        await studioDispatch.waitUntilParked()
        let officeSend = try #require(officeForm.save(.apiKey("Invented office input")))
        await officeSend.value
        #expect(officeForm.state == .outcome(.saved(id: "vault/receipt")))
        #expect(studioForm.state == .sending)
        await studioDispatch.release()
        await studioSend.value

        studio.closeKeySave()
        office.closeKeySave()
        let studioAction = try #require(studio.keyOutcomeBindings(displayed: studio.displayID).first)
        let officeAction = try #require(office.keyOutcomeBindings(displayed: office.displayID).first)
        #expect(studioAction.computerName == "Studio")
        #expect(officeAction.computerName == "Office")
        #expect(studioAction.entry != officeAction.entry)
        #expect(office.openKeyOutcome(studioAction) == nil)
        let studioOutcome = try #require(studio.openKeyOutcome(studioAction))
        let officeOutcome = try #require(office.openKeyOutcome(officeAction))
        #expect(officeOutcome.checkStatus() == nil)
        let check = try #require(studioOutcome.checkStatus())
        await check.value
        #expect(fixture.record.events == Self.depositTrace + [Self.lookup])
        #expect(fixture.otherRecord.events == Self.depositTrace)
    }

    enum ReplacedClient: CaseIterable { case beforeWrite, duringWrite, duringLookup }

    @Test(arguments: ReplacedClient.allCases)
    func clientReplacementNeverWritesFromARevokedLeaseOrRedirectsACheck(stage: ReplacedClient) async throws {
        let fixture = try Fixture()
        let original = try await fixture.open()
        let binding = try await fixture.binding(original)
        let save = try fixture.child(original, binding: binding)
        let gate = Gate()
        switch stage {
        case .beforeWrite: await fixture.client.setPreSend(gate)
        case .duringWrite: await fixture.client.loseDepositReply(gate: gate)
        case .duringLookup:
            await fixture.client.loseDepositReply()
            await fixture.client.setLookup(.success(Computer.receipt), gate: gate)
        }
        fixture.record.clear()
        let send = try #require(save.save(.apiKey("Invented input")))
        let inFlight: Task<Void, Never>
        if stage == .duringLookup {
            await send.value
            let outcome = try #require(save.retainedOutcome)
            inFlight = try #require(outcome.checkStatus())
        } else {
            inFlight = send
        }
        await gate.waitUntilParked()

        let replacementTrace = Recorder()
        let replacement = try Computer(id: Self.studio, body: fixture.body, keys: Self.keys(computer: Self.studio), record: replacementTrace)
        fixture.store.setLiveBindings(accountID: Self.account, computers: [
            .init(publicKey: Self.studio, client: replacement), fixture.otherComputer,
        ])
        let reopened = try await fixture.open()
        let action = try #require(reopened.keyOutcomeBindings(displayed: reopened.displayID).first)
        let outcome = try #require(reopened.openKeyOutcome(action))
        #expect(outcome.checkStatus() == nil)
        await gate.release()
        await inFlight.value

        let expected: CatalogKeyClient.Outcome = switch stage {
        case .beforeWrite: .notSent
        case .duringWrite: .unconfirmed
        case .duringLookup: .saved(id: "vault/receipt")
        }
        #expect(outcome.status == .outcome(expected, checking: false))
        #expect(outcome.checkStatus() == nil)
        #expect(save.state == .closed)
        let oldTrace = switch stage {
        case .beforeWrite: Array(Self.depositTrace.dropLast())
        case .duringWrite: Self.depositTrace
        case .duringLookup: Self.depositTrace + [Self.lookup]
        }
        #expect(fixture.record.events == oldTrace)
        #expect(replacementTrace.events == [.prepare])
        #expect(fixture.otherRecord.events.isEmpty)
    }

    enum UnconfirmedReply: CaseIterable { case missingEffect, malformedReply, indeterminateLookup }

    @Test(arguments: UnconfirmedReply.allCases)
    func unconfirmedFinalOutcomeDirectsThePersonToTheComputerAndBlocksAnotherSave(cause: UnconfirmedReply) async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let binding = try await fixture.binding(model)
        let form = try fixture.child(model, binding: binding)
        switch cause {
        case .missingEffect: await fixture.client.loseDepositReply(effect: nil)
        case .malformedReply: await fixture.client.setDepositReply(.success(Data(#"{"id":"not-a-complete-receipt"}"#.utf8)))
        case .indeterminateLookup:
            await fixture.client.loseDepositReply()
            await fixture.client.setLookup(.failure(FedSettledOutcomeError.unknownEffect))
        }
        fixture.record.clear()
        let send = try #require(form.save(.apiKey("Invented input")))
        await send.value
        if cause == .indeterminateLookup {
            let outcome = try #require(form.retainedOutcome)
            let check = try #require(outcome.checkStatus())
            await check.value
        }
        #expect(form.state == .outcome(.unconfirmed))
        model.closeKeySave()
        let signIns = try #require(await model.signIns(displayed: model.displayID))
        #expect(model.keyBindings(displayed: model.displayID, signIns: signIns).isEmpty)
        let action = try #require(model.keyOutcomeBindings(displayed: model.displayID).first)
        let outcome = try #require(model.openKeyOutcome(action))
        #expect(outcome.status == .outcome(.unconfirmed, checking: false))
        #expect(outcome.unconfirmedMessage == "Studio may already have the key. Check on that computer before adding another key.")
        #expect(outcome.checkStatus() == nil)
        #expect(model.canApprove)
        let checks = cause == .indeterminateLookup ? [Self.lookup] : []
        #expect(fixture.record.events == Self.depositTrace + checks + [.describe(["openai"])])
    }

    @Test(arguments: [false, true])
    func expiredReviewDoesNotReleaseInFlightSlotAndPruningKeepsReachableResults(reachable: Bool) async throws {
        let fixture = try Fixture()
        let original = try await fixture.open()
        let binding = try await fixture.binding(original)
        let form = try fixture.child(original, binding: binding)
        let dispatch = Gate()
        await fixture.client.loseDepositReply(gate: dispatch)
        fixture.record.clear()
        let send = try #require(form.save(.apiKey("Invented input")))
        await dispatch.waitUntilParked()
        original.close()

        var renewed = try Self.object(fixture.body)
        renewed["review_id"] = "renewed-key-review"
        renewed["expires_at_ms"] = binding.review.expiresAtMilliseconds + 1000
        await fixture.client.setPrepare(try JSONSerialization.data(withJSONObject: renewed))
        fixture.clock.set(binding.review.expiresAtMilliseconds)
        let newer = try await fixture.open()
        let action = try #require(newer.keyOutcomeBindings(displayed: newer.displayID).first)
        #expect(action.entry.review == binding.review)
        #expect(action.review.id != binding.review.id)
        if !reachable { newer.close() }

        await dispatch.release()
        await send.value
        #expect(form.state == .closed)
        if reachable {
            let outcome = try #require(newer.openKeyOutcome(action))
            #expect(outcome.status == .outcome(.checkable(effect: "key-effect"), checking: false))
            #expect(fixture.record.events == Self.depositTrace + [.prepare])
        } else {
            let fresh = try await fixture.open()
            #expect(fresh.keyOutcomeBindings(displayed: fresh.displayID).isEmpty)
            let freshBinding = try await fixture.binding(fresh)
            #expect(freshBinding.slot == binding.slot)
            #expect(fixture.record.events == Self.depositTrace + [.prepare, .prepare, .describe(["openai"])])
        }
    }

    @Test func aReusedConnectionKeepsTheOriginalRequestersAndIdentifiesThePairedComputer() async throws {
        let fixture = try Fixture(twoFlows: true)
        let original = try await fixture.open()
        let first = try await fixture.binding(original)
        let form = try fixture.child(original, binding: first)
        await fixture.client.loseDepositReply()
        let send = try #require(form.save(.apiKey("Invented input")))
        await send.value
        original.close()

        var renewed = try Self.object(fixture.body)
        renewed["review_id"] = "renewed-key-review"
        let needs = try #require(renewed["needs"] as? [Object])
        // The recording includes a GitHub connection as well as two flows
        // asking for the same OpenAI key. Renew only the latter connection.
        try #require(needs.count == 3)
        let shared = needs.filter { $0["provider"] as? String == "openai" }
        try #require(shared.compactMap { $0["package"] as? String } == ["@example/flow-note", "@example/flow-watch"])
        try #require(first.group.packages.map(\.name) == ["@example/flow-note", "@example/flow-watch"])
        renewed["needs"] = [try #require(shared.first)]
        await fixture.client.setPrepare(try JSONSerialization.data(withJSONObject: renewed))
        fixture.record.clear()
        let names = [Self.studio: "Studio", Self.office: "Studio"]
        let newer = try await fixture.open(names: names)
        guard case .ready(let ready) = newer.state else { Issue.record("Expected the renewed review"); return }
        try #require(ready.review.connections.count == 1)
        let action = try #require(newer.keyOutcomeBindings(displayed: newer.displayID).first)
        #expect(action.group.packages == first.group.packages)
        #expect(action.computerName == "Studio · Key 07070707")
        let outcome = try #require(newer.openKeyOutcome(action))
        #expect(outcome.status == .outcome(.checkable(effect: "key-effect"), checking: false))
        #expect(fixture.record.events == [.prepare])
        #expect(fixture.otherRecord.events.isEmpty)
    }

    @Test func backgroundBeforeSaveClosesTheInputAndLateSaveControl() async throws {
        let fixture = try Fixture()
        let model = try await fixture.open()
        let binding = try await fixture.binding(model)
        let save = try fixture.child(model, binding: binding)
        fixture.record.clear()
        model.backgroundKeySave()
        #expect(save.state == .closed)
        #expect(save.save(.apiKey("Late input")) == nil)
        #expect(model.openKeySave(binding) == nil)
        #expect(fixture.record.events.isEmpty)
    }

    @Test(arguments: ["Studio", " \tStudio\n", " \n"])
    func visiblyReadyReviewOffersNoSaveWithoutAnIdentifiablePairedName(otherOrBlank: String) async throws {
        try await withCatalogNetwork { @MainActor in
            let fixture = try Fixture()
            let names = otherOrBlank.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? [Self.studio: otherOrBlank, Self.office: "Office"] : [Self.studio: "Studio", Self.office: otherOrBlank]
            let visit = fixture.visit(names: names)
            defer { visit.stop() }
            let model = try await fixture.open(in: visit)
            let report = try #require(await model.signIns(displayed: model.displayID))
            guard case .ready = model.state else { Issue.record("Expected the visible package decision"); return }
            #expect(model.canApprove)
            #expect(report.providers["openai"]?.keyForm == .apiKey)
            #expect(model.keyBindings(displayed: model.displayID, signIns: report).isEmpty)
        }
    }

    enum FinalChange: CaseIterable { case blank, shared, renamed, unrelated, background, inactive, expiry, account, client }

    @Test(arguments: FinalChange.allCases)
    func lastTransportCheckUsesTheLiveNameAndPermission(change: FinalChange) async throws {
        try await withCatalogNetwork { @MainActor in
            let fixture = try Fixture()
            let visit = fixture.visit()
            defer { visit.stop() }
            let model = try await fixture.open(in: visit)
            let binding = try await fixture.binding(model)
            let save = try fixture.child(model, binding: binding)
            let preSend = Gate()
            await fixture.client.setPreSend(preSend)
            fixture.record.clear()
            let task = try #require(save.save(.apiKey("Invented key")))
            await preSend.waitUntilParked()

            var names = Self.names
            switch change {
            case .blank: names[Self.studio] = " \n"
            case .shared: names[Self.office] = " Studio\t"
            case .renamed: names[Self.studio] = "Renamed"
            case .unrelated: names[Self.office] = "Unrelated"
            case .background: model.backgroundKeySave()
            case .inactive: visit.setForeground(false)
            case .expiry: fixture.clock.set(binding.review.expiresAtMilliseconds)
            case .account: fixture.store.revokeObsoleteBindings(accountID: "another-account", computers: fixture.computers)
            case .client: fixture.store.revokeObsoleteBindings(accountID: Self.account, computers: [
                .init(publicKey: Self.studio, client: fixture.otherClient), fixture.otherComputer,
            ])
            }
            visit.update(computers: fixture.computers, computerNames: names, fleet: [])
            let permitted = change == .unrelated || change == .inactive
            #expect(save.lease.isLive == permitted)
            await preSend.release()
            await task.value

            let beforeDispatch: [Event] = [.target, .load, .seal, .deviceCheck, .get(Self.id),
                                           .describe(["openai"]), .target, .preSend]
            #expect(fixture.record.events == beforeDispatch + (permitted ? [.deposit(Self.ref)] : []))
            #expect(save.state == (permitted ? .outcome(.saved(id: "vault/receipt")) : .closed))
        }
    }

    @Test(arguments: [false, true])
    func sessionNameChangesRevokeTheOpenFormBeforeSave(shared: Bool) async throws {
        try await withCatalogNetwork { @MainActor in
            let fixture = try Fixture()
            let visit = fixture.visit()
            defer { visit.stop() }
            let model = try await fixture.open(in: visit)
            let binding = try await fixture.binding(model)
            let save = try fixture.child(model, binding: binding)
            fixture.record.clear()
            let names = shared ? [Self.studio: "Studio", Self.office: " Studio "] : [Self.studio: "\n", Self.office: "Office"]
            visit.update(computers: fixture.computers, computerNames: names, fleet: [])
            #expect(save.state == .closed)
            #expect(save.save(.apiKey("Stale input")) == nil)
            #expect(model.openKeySave(binding) == nil)
            #expect(model.canApprove)
            #expect(fixture.record.events.isEmpty)
        }
    }

    @Test func deviceCheckCanTemporarilyMakeTheSceneInactive() async throws {
        try await withCatalogNetwork { @MainActor in
            let fixture = try Fixture()
            let visit = fixture.visit()
            defer { visit.stop() }
            let model = try await fixture.open(in: visit)
            let binding = try await fixture.binding(model)
            let check = Gate()
            let save = try fixture.child(model, binding: binding, check: check)
            fixture.record.clear()
            let task = try #require(save.save(.apiKey("Invented key")))
            await check.waitUntilParked()
            visit.setForeground(false)
            #expect(save.state == .checkingDevice && save.lease.isLive)
            await check.release()
            await task.value
            #expect(save.state == .outcome(.saved(id: "vault/receipt")))
            #expect(fixture.record.events == [.target, .load, .seal, .deviceCheck, .get(Self.id),
                                             .describe(["openai"]), .target, .preSend, .deposit(Self.ref)])
        }
    }
}

extension CatalogKeySaveTests {
    private struct Recording: Decodable {
        let name: String
        let reply: String

        enum CodingKeys: String, CodingKey { case name = "case", reply = "reply_bytes" }
    }

    private static func object(_ data: Data) throws -> Object {
        try #require(JSONSerialization.jsonObject(with: data) as? Object)
    }

    private static func changedDigest(in body: Data) throws -> Data {
        var changed = try object(body)
        changed["review_digest"] = String(repeating: "a", count: 64)
        return try JSONSerialization.data(withJSONObject: changed)
    }

    private static func reviewBody(twoFlows: Bool) throws -> Data {
        let url = CatalogReviewFixtureInventory.reviewDirectory.appendingPathComponent("phone-key-provider.json")
        let recordings = try JSONDecoder().decode([Recording].self, from: Data(contentsOf: url))
        let name = twoFlows ? "phone-prepare-persona-keyed-flows" : "phone-prepare-flow-watch"
        let recording = try #require(recordings.first { $0.name == name })
        var review = try #require(object(Data(recording.reply.utf8))["result"] as? Object)
        let needs = try #require(review["needs"] as? [Object])
        // The published capture masks the reference. Give it a wire-valid value
        // for the local seal without modifying the checked-in capture.
        review["needs"] = needs.map { $0.merging(["connect_ref": ref]) { _, fixture in fixture } }
        review["review_id"] = id
        return try JSONSerialization.data(withJSONObject: review)
    }

    private static func keys(computer: String, byte: String = "03") throws -> Data {
        let member = try #require(SecretVaultMembers.memberID(computerID: computer))
        let key = ["state": "current", "key_id": "0123456789abcdef", "pub": String(repeating: byte, count: 32)]
        return try JSONSerialization.data(withJSONObject: ["member_id": member, "keys": [key]])
    }

    @MainActor private final class Fixture {
        let body: Data
        let link: CatalogReviewStore.Link
        let store: CatalogReviewStore
        let client: Computer
        let otherClient: Computer
        let record = Recorder()
        let otherRecord = Recorder()
        let clock = Clock()
        let browse: CatalogBrowseResult
        let snapshot: CatalogInstalledSnapshot

        var computer: CatalogInstalledStore.Computer { .init(publicKey: studio, client: client) }
        var otherComputer: CatalogInstalledStore.Computer { .init(publicKey: office, client: otherClient) }
        var computers: [CatalogInstalledStore.Computer] { [computer, otherComputer] }

        init(twoFlows: Bool = false) throws {
            body = try reviewBody(twoFlows: twoFlows)
            let review = try CatalogReview.decode(body)
            link = .init(package: .init(kind: review.subject.kind.rawValue, name: review.subject.package.name), title: "Sample")
            browse = try .init(packages: CatalogBrowseDecoder.decode(catalogPage(rows: [
                catalogRow(kind: link.package.kind, name: link.package.name),
            ])).packages, state: .complete, isStale: false)
            snapshot = try .init(answer: CatalogInstalledAnswer.decode(Computer.installed), freshness: .current)
            client = try Computer(id: studio, body: body, keys: keys(computer: studio), record: record)
            otherClient = try Computer(id: office, body: body, keys: keys(computer: office), record: otherRecord)
            store = CatalogReviewStore(nowMilliseconds: { [clock] in clock.now })
            store.setLiveBindings(accountID: account, computers: computers)
        }

        func open(computer: String = studio, names: [String: String] = CatalogKeySaveTests.names) async throws -> Decision {
            let model = Decision(accountID: account, link: link, store: store, browse: { [browse] in browse },
                                 computerNames: { names }, reader: { [snapshot] binding, support in
                .init(binding: binding.installed, snapshot: snapshot, support: support)
            })
            let binding = try #require(store.binding(accountID: account, computerKey: computer))
            let reader = CatalogReviewOffer.Reader(binding: binding.installed, snapshot: snapshot,
                support: .init(canReview: true, canReadSource: true, canCompare: true))
            let offer = try #require(CatalogReviewOffer.select(package: link.package, browse: browse, readers: [reader]))
            let open = try #require(model.open(offer))
            await open.value
            return model
        }

        func visit(names: [String: String] = CatalogKeySaveTests.names) -> CatalogSessionModel {
            let body = catalogPage(rows: [catalogRow(kind: link.package.kind, name: link.package.name)])
            CatalogURLStub.install([.init(url: CatalogURLStub.browseURL(cursor: nil), body: body)])
            let visit = CatalogSessionModel(accountID: account,
                profileStore: UserProfileStore(computers: { [] }, permitsWrites: false),
                readers: .init(publicClient: CatalogURLStub.client()), machineIDs: { [:] })
            visit.useReviewStore(store)
            visit.start(computers: computers, computerNames: names)
            return visit
        }

        /// The visit's offer for Studio, once its catalog and installed reads
        /// are done. Until Studio has answered, the offer can be for Office.
        func offer(in visit: CatalogSessionModel) async throws -> CatalogReviewOffer {
            // Catalog starts both stubbed readers in tasks. Yield to those tasks
            // until the offer is visible; no elapsed time proves a negative.
            var candidate: CatalogReviewOffer?
            for _ in 0..<20_000 {
                candidate = visit.reviewOffer(for: link.package)
                if candidate?.binding.computerKey == studio { break }
                await Task.yield()
            }
            let offer = try #require(candidate)
            try #require(offer.binding.computerKey == studio)
            return offer
        }

        func open(in visit: CatalogSessionModel) async throws -> Decision {
            let offer = try await offer(in: visit)
            let model = try #require(visit.reviewModel(for: link))
            let open = try #require(model.open(offer))
            await open.value
            return model
        }

        func binding(_ model: Decision) async throws -> CatalogKeyBinding {
            let displayed = model.displayID
            let status = try #require(await model.signIns(displayed: displayed))
            let actions = model.keyBindings(displayed: displayed, signIns: status)
            return try #require(actions.first { $0.group.provider == "openai" })
        }

        func child(_ model: Decision, binding: CatalogKeyBinding, check: Gate? = nil, keyAvailable: Bool = true,
                   authenticates: Bool = true) throws -> CatalogKeySave {
            let record = binding.computerKey == studio ? self.record : otherRecord
            let key = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x13, count: 32))
            let dependencies = CatalogKeySave.Dependencies(
                authenticator: Check(record: record, gate: check, authenticates: authenticates),
                loadKey: { [record] in record.add(.load); return keyAvailable ? key : nil },
                seal: { [record] target, provider, label, ref, material, sender in
                    record.add(.seal)
                    return try CatalogKeyDeposit.prepare(target: target, provider: provider, label: label, connectRef: ref,
                                                         material: material, sender: sender)
                })
            let save = model.openKeySave(binding, dependencies: dependencies)
            return try #require(save)
        }

        func saveWaitingForReview(_ model: Decision, reply: Result<Data, any Error>) async throws
            -> (save: CatalogKeySave, get: Gate, task: Task<Void, Never>) {
            let binding = try await binding(model)
            let save = try child(model, binding: binding)
            let get = Gate()
            await client.setGet(reply, gate: get)
            record.clear()
            let task = try #require(save.save(.apiKey("Invented key")))
            await get.waitUntilParked()
            #expect(record.events == outstandingGetTrace)
            return (save, get, task)
        }
    }

    private final class Clock: Sendable {
        private let storage = Mutex(100)
        var now: Int { storage.withLock { $0 } }
        func set(_ value: Int) { storage.withLock { $0 = value } }
    }

    private enum Event: Equatable, Sendable {
        case prepare, describe([String]), target, load, seal, deviceCheck, get(String), preSend, deposit(String), installPreSend, install
        case lookup(effect: String, method: String)
    }

    private final class Recorder: Sendable {
        private let storage = Mutex<[Event]>([])
        var events: [Event] { storage.withLock { $0 } }
        func add(_ event: Event) { storage.withLock { $0.append(event) } }
        func clear() { storage.withLock { $0.removeAll() } }
    }

    private actor Gate {
        private var reached = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var parked: CheckedContinuation<Void, Never>?

        func waitUntilParked() async {
            if !reached { await withCheckedContinuation { waiting.append($0) } }
        }

        func park() async {
            await withCheckedContinuation {
                parked = $0
                reached = true
                for continuation in waiting { continuation.resume() }
                waiting.removeAll()
            }
        }

        func release() {
            parked?.resume()
            parked = nil
        }
    }

    private struct Check: OperatorAuthenticating {
        let record: Recorder
        let gate: Gate?
        let authenticates: Bool

        func authenticate(action: OperatorAction) async throws {
            guard case .saveCatalogKey = action else { throw Fault.unscripted }
            record.add(.deviceCheck)
            await gate?.park()
            if !authenticates { throw Fault.declined }
        }
    }

    private enum Fault: Error { case unscripted, declined }

    private actor Computer: ManagementClient {
        static let installed = Data(#"{"packages":[]}"#.utf8)
        static let receipt = Data(#"{"id":"vault/receipt","incarnation":"0123456789abcdef0123456789abcdef"}"#.utf8)
        private static let installReceipt = Data(#"{"state":"applied","generation":7,"pin_digest":"793049e9a6e75b9f6fe92c5aaaec594dbc400a87b2cabd26cfd19ca2170325c0"}"#.utf8)

        nonisolated let computerID: String?
        private var reviewPrepare: Data
        private let record: Recorder
        private var reviewGet: Result<Data, any Error>
        private var getGate: Gate?
        private var vaultKeys: Data
        private var description = Data(#"{"providers":{"openai":{"display_name":"Invented provider","mode":"key","connected":false}}}"#.utf8)
        private var preSend: Gate?
        private var installPreSend: Gate?
        private var returnsInstallReceipt = false
        private var depositReply: Result<Data, any Error> = .success(Computer.receipt)
        private var depositGate: Gate?
        private var lookupReply: Result<Data, any Error> = .failure(FedFailure.disconnected)
        private var lookupGate: Gate?
        private var keyReads = 0
        private var keysFailure: (error: any Error, afterReads: Int)?
        private var describeFailure: (any Error)?

        init(id: String, body: Data, keys: Data, record: Recorder) {
            computerID = id
            reviewPrepare = body
            self.record = record
            reviewGet = .success(body)
            vaultKeys = keys
        }

        func setPrepare(_ body: Data) { reviewPrepare = body }
        func setGet(_ result: Result<Data, any Error>, gate: Gate? = nil) {
            reviewGet = result
            getGate = gate
        }
        func setKeys(_ keys: Data) { vaultKeys = keys }
        func setDescription(_ description: Data) { self.description = description }
        func setPreSend(_ gate: Gate) { preSend = gate }
        func setInstallPreSend(_ gate: Gate) { installPreSend = gate }
        func returnInstallReceipt() { returnsInstallReceipt = true }
        func loseDepositReply(effect: String? = "key-effect", gate: Gate? = nil) {
            setDepositReply(.failure(ManagementTrackedCallError(effect: effect, underlying: FedFailure.disconnected)), gate: gate)
        }
        func setDepositReply(_ reply: Result<Data, any Error>, gate: Gate? = nil) {
            depositReply = reply
            depositGate = gate
        }
        func setLookup(_ reply: Result<Data, any Error>, gate: Gate? = nil) {
            lookupReply = reply
            lookupGate = gate
        }
        /// Fails every vault key read after the first `afterReads` reads.
        func failKeys(_ error: any Error, afterReads: Int = 0) { keysFailure = (error, afterReads) }
        func failDescribe(_ error: any Error) { describeFailure = error }

        func isOperationAvailable(_ method: String) async -> Bool {
            switch method {
            case FedOperation.catalogInstalled.rawValue, FedOperation.catalogReviewPrepare.rawValue,
                 FedOperation.catalogReviewGet.rawValue, FedOperation.catalogReviewApplyChecked.rawValue,
                 FedOperation.catalogReviewStatus.rawValue, FedOperation.connectDescribe.rawValue,
                 FedOperation.keyDeposit.rawValue: true
            default: false
            }
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            switch method {
            case FedOperation.catalogInstalled.rawValue:
                return Self.installed
            case FedOperation.catalogReviewPrepare.rawValue:
                record.add(.prepare)
                return reviewPrepare
            case FedOperation.catalogReviewGet.rawValue:
                record.add(.get(params["review_id"] as? String ?? ""))
                let reply = reviewGet
                await getGate?.park()
                return try reply.get()
            case FedOperation.connectDescribe.rawValue:
                record.add(.describe(params["providers"] as? [String] ?? []))
                if let describeFailure { throw describeFailure }
                return description
            case FedOperation.secretDepositKeys.rawValue:
                record.add(.target)
                keyReads += 1
                if let keysFailure, keyReads > keysFailure.afterReads { throw keysFailure.error }
                return vaultKeys
            default:
                Issue.record("Unexpected call: \(method)")
                throw Fault.unscripted
            }
        }

        func callTracked(method: String, params: [String: any Sendable],
                         dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
            switch method {
            case FedOperation.keyDeposit.rawValue:
                record.add(.preSend)
                await preSend?.park()
                guard dispatchAllowed?() == true else { throw UndispatchedCallError(ManagementDispatchVeto()) }
                record.add(.deposit(params["connect_ref"] as? String ?? ""))
                let reply = depositReply
                await depositGate?.park()
                return ManagementTrackedReply(body: try reply.get(), effect: "key-effect")
            case FedOperation.catalogReviewApplyChecked.rawValue:
                if let installPreSend {
                    record.add(.installPreSend)
                    await installPreSend.park()
                }
                guard dispatchAllowed?() == true else { throw UndispatchedCallError(ManagementDispatchVeto()) }
                record.add(.install)
                if returnsInstallReceipt { return ManagementTrackedReply(body: Self.installReceipt, effect: nil) }
                throw ManagementCallError(message: "Scripted refusal", code: "review_expired")
            default:
                Issue.record("Unexpected tracked call: \(method)")
                throw Fault.unscripted
            }
        }

        func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
            record.add(.lookup(effect: effect, method: method))
            let reply = lookupReply
            await lookupGate?.park()
            return try reply.get()
        }
    }
}
