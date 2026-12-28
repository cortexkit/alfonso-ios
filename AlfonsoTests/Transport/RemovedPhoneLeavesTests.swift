import Foundation
import os
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// How a phone leaves an account that removed it: who may cause it, in which
/// order it goes, and what an app that ends in between does afterwards.
@MainActor @Suite(.serialized)
struct RemovedPhoneLeavesTests {
    private nonisolated static let account = "01ARZ3NDEKTSV4RRFFQ69G5FAV"
    private static let expected = AccountLossCounts(messages: 2, drafts: 1, answers: 1, notes: 1, onTheWay: 1)

    // MARK: The latch

    @Test func aRemovalIsRememberedAndItsAccountIsNotRefused() throws {
        let settings = MemorySettings()
        let gate = AccountDeletionGate(defaults: settings)
        #expect(gate.reason == nil && gate.removalToShow == nil)
        let retired = OSAllocatedUnfairLock(initialState: false)
        let registration = gate.onRetirement(of: try gate.activeGeneration()) { retired.withLock { $0 = true } }
        defer { withExtendedLifetime(registration) {} }

        gate.reportRemoved(.removedElsewhere)
        #expect(retired.withLock { $0 } && gate.isDeleted)
        #expect(!gate.allowsCredential(accountID: Self.account), "nobody signs in before the phone has left")
        let relaunched = AccountDeletionGate(defaults: settings)
        #expect(relaunched.reason == .removedElsewhere)
        #expect(relaunched.removalToShow == nil, "the sign-in page isn't there yet")

        relaunched.keepLosses(.init(messages: 2))
        relaunched.keepLosses(.init(messages: 0))
        relaunched.finishSigningOut()
        #expect(relaunched.allowsCredential(accountID: Self.account))
        #expect(settings.stringArray(forKey: "account-deletion.deleted-ids") == nil)
        #expect(AccountDeletionGate(defaults: settings).removalToShow
            == .init(reason: .removedElsewhere, losses: .init(messages: 2)))
        relaunched.forgetShownRemoval()
        #expect(AccountDeletionGate(defaults: settings).removalToShow == nil)
    }

    @Test func theFirstReasonStays() throws {
        let gate = AccountDeletionGate(defaults: MemorySettings())
        gate.reportRemoved(.removedHere)
        gate.reportRemoved(.removedElsewhere)
        #expect(gate.reason == .removedHere)

        let deleted = AccountDeletionGate(defaults: MemorySettings())
        deleted.reportDeleted(accountID: Self.account, generation: try deleted.activeGeneration())
        deleted.reportRemoved(.removedElsewhere)
        #expect(deleted.reason == .accountDeleted, "a deleted account keeps the phone's data")
        #expect(deleted.losses == nil)
    }

    @Test func aLatchOfAnEarlierBuildMeansADeletedAccount() {
        let settings = MemorySettings()
        settings.set(true, forKey: "account-deletion.terminal")
        #expect(AccountDeletionGate(defaults: settings).reason == .accountDeleted)
    }

    @Test func anOldRemovalDoesNotMakeALaterDeletionOne() throws {
        let gate = AccountDeletionGate(defaults: MemorySettings())
        gate.reportRemoved(.removedHere)
        gate.finishSigningOut()
        gate.reportDeleted(accountID: Self.account, generation: try gate.activeGeneration())
        #expect(gate.reason == .accountDeleted)
    }

    // MARK: Who may cause it

    private func renewal(in stores: AppStores, answers: @escaping @Sendable () throws -> (Int, String)) throws -> DeviceTokenRenewal {
        let gate = stores.accountDeletionGate, tokens = DeviceTokenStore(in: stores)
        try tokens.store(Self.token(id: "first"))
        return DeviceTokenRenewal(
            client: DeviceTokenRenewalClient(deletionGate: gate, transport: { request in
                let (status, body) = try answers()
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }),
            load: { tokens.load() }, replace: { try tokens.replace(expected: $0, with: $1) }, sign: { _ in Data([1]) },
            now: { Date(timeIntervalSince1970: 1_800_000_000) }, stateStore: RenewalStateStore(defaults: stores.settings),
            leaveAccount: { gate.reportRemoved($0, generation: $1) })
    }

    @Test func onlyDeviceRemovedLatches() async throws {
        try await withStores { stores in
            let renewal = try renewal(in: stores) { (401, #"{"error":"device_removed"}"#) }
            #expect(await renewal.confirmsRemoval())
            #expect(stores.accountDeletionGate.reason == .removedElsewhere)
        }
        let others = ["revoked", "auth_failed", "account_not_active", "signature_invalid", "fed_tombstoned", "rate_limited", "4001"]
        for code in others {
            try await withStores { stores in
                let renewal = try renewal(in: stores) { (401, #"{"error":"\#(code)"}"#) }
                #expect(await !renewal.confirmsRemoval(askedHere: true))
                #expect(!stores.accountDeletionGate.isDeleted, "\(code)")
            }
        }
    }

    @Test(arguments: [URLError.Code.timedOut, .networkConnectionLost, .notConnectedToInternet])
    func aLostAnswerLatchesNothing(_ failure: URLError.Code) async throws {
        try await withStores { stores in
            let renewal = try renewal(in: stores) { throw URLError(failure) }
            #expect(await !renewal.confirmsRemoval(askedHere: true))
            #expect(!stores.accountDeletionGate.isDeleted)
        }
    }

    @Test func aBrokenAnswerLatchesNothing() async throws {
        for body in ["", "device_removed", "[]", #"{"code":"device_removed"}"#] {
            try await withStores { stores in
                let renewal = try renewal(in: stores) { (401, body) }
                await renewal.trigger(force: true)
                #expect(!stores.accountDeletionGate.isDeleted, "\(body)")
            }
        }
    }

    /// This phone removed itself, and its renewal hears of it afterwards.
    @Test func aRemovalFromThisPhoneIsNotTurnedIntoOneFromAnother() async throws {
        try await withStores { stores in
            let renewal = try renewal(in: stores) { (401, #"{"error":"device_removed"}"#) }
            await renewal.phoneWasRemoved()
            await renewal.trigger(force: true)
            #expect(stores.accountDeletionGate.reason == .removedHere)
        }
    }

    // MARK: A new phone with another one's backup

    @Test func aPhoneWithAnotherPhonesSettingsStartsOver() async throws {
        let computers = [PairedComputer(peerPublicKeyHex: String(repeating: "ab", count: 32), name: "Studio")]
        try await withStores { stores in
            stores.startOverOnAnotherPhone()
            #expect(!stores.accountDeletionGate.isDeleted, "nothing was paired")
            PairedComputerList.save(computers, preferences: stores.sharedPreferences)
            stores.startOverOnAnotherPhone()
            #expect(stores.accountDeletionGate.reason == .newPhone)
        }
        // One key of its own shows that the settings are this phone's.
        try await withStores { stores in
            PairedComputerList.save(computers, preferences: stores.sharedPreferences)
            _ = try await stores.keychain.phoneKeys().staticPrivateKey()
            stores.startOverOnAnotherPhone()
            #expect(!stores.accountDeletionGate.isDeleted)
        }
        // Before the first unlock the keychain can't say.
        #expect(DeviceKeys.areMissing(in: MemoryKeychain()))
        #expect(!DeviceKeys.areMissing(in: LockedKeychain()))
    }

    // MARK: A phone an earlier build left behind

    @Test func aPhoneRemovedUnderAnEarlierBuildLeavesAtItsFirstLaunch() async throws {
        try await withStores { stores in
            try DeviceTokenStore(in: stores).store(Self.token(id: "first"))
            RenewalStateStore(defaults: stores.settings).save(
                RenewalState(tokenID: "first", outcome: .stopped(.deviceRemoved), stop: .deviceRemoved))
            stores.leaveAccountIfRemovedEarlier()
            #expect(stores.accountDeletionGate.reason == .removedHere)
        }
    }

    @Test(arguments: ["a newer sign-in", "an unreadable token", "another stop"])
    func nothingElseMakesALaunchLeave(_ why: String) async throws {
        try await withStores { stores in
            if why != "an unreadable token" {
                try DeviceTokenStore(in: stores).store(Self.token(id: why == "another stop" ? "first" : "second"))
            }
            let stop: RenewalStopReason = why == "another stop" ? .revoked : .deviceRemoved
            RenewalStateStore(defaults: stores.settings).save(RenewalState(tokenID: "first", outcome: .stopped(stop), stop: stop))
            stores.leaveAccountIfRemovedEarlier()
            #expect(!stores.accountDeletionGate.isDeleted)
        }
    }

    // MARK: The way out

    @Test func thePhoneGoesOnToTheSignInPageByItself() async throws {
        try await withStores { stores in
            try await fill(stores)
            let environment = environment(stores)
            let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
            root.loadViewIfNeeded()
            defer { root.dismantle() }
            stores.accountDeletionGate.reportRemoved(.removedHere)
            try await readTestProgress("the sign-in page didn't come") { root.pairingModel?.state == .signIn }

            #expect(!stores.accountDeletionGate.isDeleted)
            #expect(stores.accountDeletionGate.removalToShow == .init(reason: .removedHere, losses: Self.expected))
            #expect(stores.accountDeletionGate.allowsCredential(accountID: Self.account), "the same person may come back")
            #expect(DeviceTokenStore(in: stores).load() == nil)
            #expect(await stores.outboxPersistence.loadAll().isEmpty)
            #expect(await stores.unsentDrafts.all().isEmpty)

            let relaunched = RootViewController(environment: self.environment(stores), activity: UserActivityMonitor(),
                                                sceneState: .foregroundActive)
            relaunched.loadViewIfNeeded()
            defer { relaunched.dismantle() }
            try await readTestProgress("the card has to come back after a restart") { relaunched.pairingModel?.state == .signIn }
        }
    }

    private enum Step: CaseIterable { case latched, unpairing, keys, identity, last }
    private struct Ended: Error {}

    /// The app ends after one of the steps and starts again. Whatever was
    /// deleted by then, the page still says what there was.
    @Test(arguments: Step.allCases)
    private func anAppThatEndsInBetweenStillSaysWhatWasLost(_ step: Step) async throws {
        try await withStores { stores in
            try await fill(stores)
            stores.accountDeletionGate.reportRemoved(.removedElsewhere)
            if step != .latched {
                let ending = environment(stores, endingAt: step)
                await #expect(throws: (any Error).self) { try await ending.leaveRemovedAccount() }
                #expect(stores.accountDeletionGate.reason == .removedElsewhere, "the latch stays until everything is done")
                #expect(stores.accountDeletionGate.losses == Self.expected)
            }

            // The ended app writes nothing any more.
            stores.messageOutbox.stop()
            let relaunched = AppStores(relaunching: stores)
            AppStores.use(relaunched)
            await relaunched.messageOutbox.start(persistence: relaunched.outboxPersistence, makeSender: { _, _ in nil })
            try await environment(relaunched).leaveRemovedAccount()

            let gate = relaunched.accountDeletionGate
            #expect(!gate.isDeleted)
            #expect(gate.removalToShow == .init(reason: .removedElsewhere, losses: Self.expected))
            #expect(await relaunched.outboxPersistence.loadAll().isEmpty)
            #expect(relaunched.askDrafts.all.isEmpty)
            #expect(await relaunched.unsentDrafts.all().isEmpty)
            #expect(PairedComputerList.load().isEmpty)
        }
    }

    @Test func aStepThatFailsLeavesOnePageThatTriesAgain() async throws {
        try await withStores { stores in
            try await fill(stores)
            var fails = true
            let environment = environment(stores)
            environment.beforeOpeningLatchForTesting = { if fails { throw Ended() } }
            let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
            root.loadViewIfNeeded()
            defer { root.dismantle() }
            stores.accountDeletionGate.reportRemoved(.removedHere)
            try await readTestProgress("the page didn't come") { root.children.contains { $0 is AccountDeletedPage } }
            #expect(stores.accountDeletionGate.reason == .removedHere)

            let page = try #require(root.children.compactMap { $0 as? AccountDeletedPage }.first)
            let boxes = page.render(width: 350, category: .large)
            #expect(boxes.count == 2, "no promise that the phone keeps its data")
            let views = boxes.map { $0.make() }
            #expect(words(in: views[0]).contains("This phone was removed from your account."))
            let button = try #require(find(PaperButton.self, in: views[1]))
            fails = false
            button.sendActions(for: .touchUpInside)
            try await readTestProgress("the second try didn't end") { root.pairingModel?.state == .signIn }
            #expect(stores.accountDeletionGate.removalToShow?.losses == Self.expected)
        }
    }

    // MARK: The deleted account

    /// The page promises that the phone keeps its data.
    @Test func aDeletedAccountKeepsWhatWasNotSent() async throws {
        try await withStores { stores in
            try await fill(stores)
            let gate = stores.accountDeletionGate
            gate.reportDeleted(accountID: Self.account, generation: try gate.activeGeneration())
            let environment = environment(stores)
            try await environment.leaveRemovedAccount()
            #expect(gate.reason == .accountDeleted, "that way is only for a removal")
            #expect(await stores.outboxPersistence.loadAll().count == 2)

            try await environment.signInAfterAccountDeletion()

            #expect(!gate.isDeleted && gate.removalToShow == nil && gate.losses == nil)
            #expect(!gate.allowsCredential(accountID: Self.account))
            #expect(Set(await stores.outboxPersistence.loadAll().map(\.message.text)) == ["Waits", "May be there"])
            #expect(await stores.unsentDrafts.all().map(\.text) == ["A draft"])
            #expect(AppStores(relaunching: stores).unsentDrafts.text(
                for: .init(computer: "computer", place: .chat, id: "another chat")) == "A draft", "the next launch deleted it")
            #expect(stores.askDrafts.all.count == 1)
            #expect(stores.reviews.drafts?.all.count == 1)
            #expect(RoomPostOutbox(directory: stores.places.roomPostOutbox) { _ in nil }.all.map(\.request.text) == ["A post"])
            #expect(FileManager.default.fileExists(atPath: stores.places.sentMessages.path))
        }
    }

    // MARK: What is counted

    @Test func aNameIsShownOnlyWhenThePhoneKnowsIt() async throws {
        try await withStores { stores in
            try await fill(stores)
            stores.agentCreatures.update([.init(agentID: "moss", name: "Moss", harness: "h", session: "chat", creature: nil)])
            let losses = await environment(stores).accountLosses()
            #expect(RemovedPhonePresentation.lostLines(losses) == [
                "To a room: A post", "To Moss: Waits", "To a Fonso: A draft", "To a Fonso: 1 note not sent", "An answer you had begun",
            ])
            #expect(losses.onTheWay == [.message(to: "Moss")])
            #expect(losses.counts == Self.expected)
        }
    }

    @Test func aCallWithoutAnAnswerIsOnItsWayUntilItHasOne() async throws {
        try await withStores { stores in
            func onTheWay() async -> [ThingOnTheWay] { await AccountLosses.read(from: stores, roomPosts: []).onTheWay }
            let calls = stores.callsUnderWay
            #expect(calls.began("ask.get", params: [:]) == nil)
            let answer = calls.began("ask.persist_answer", params: ["requestID": .string("ask")])
            stores.askDrafts.save(PreservedDraft(question: "Q", answer: "Yes"), for: .init(computerID: "c", requestID: "ask"))
            #expect(await onTheWay() == [.answer])
            #expect(await AccountLosses.read(from: stores, roomPosts: []).lost.isEmpty, "sent words may have arrived")

            calls.ended(answer, lostReplyEffect: "effect")
            #expect(await onTheWay() == [.answer])
            calls.settled(effect: "effect")
            #expect(await onTheWay().isEmpty)
            #expect(await AccountLosses.read(from: stores, roomPosts: []).lost == [.answer])
        }
    }

    /// The stored vault answer outlives the app and counts once, even while its call is on the way.
    @Test(arguments: [FedOperation.secretApprove, .accessApprove])
    func anApprovalIsCountedOnce(_ operation: FedOperation) async throws {
        try await withStores { stores in
            try stores.vaultAnswers.write(.yes(line: .init(
                card: .init(computer: "computer", id: "card", round: 1), vault: "vault", content: "answer")))
            let vaultCall = try #require(stores.callsUnderWay.began(operation.rawValue, params: [:]))
            #expect(await AccountLosses.read(from: stores, roomPosts: []).onTheWay == [.approval])
            stores.callsUnderWay.ended(vaultCall, lostReplyEffect: "vault-effect")
            #expect(await AccountLosses.read(from: stores, roomPosts: []).onTheWay == [.approval])

            let ordinaryCall = try #require(stores.callsUnderWay.began(FedOperation.consentAnswer.rawValue, params: [:]))
            #expect(await AccountLosses.read(from: stores, roomPosts: []).onTheWay == [.approval, .approval])
            stores.callsUnderWay.ended(ordinaryCall)
            try stores.vaultAnswers.write(.yes(line: .init(
                card: .init(computer: "computer", id: "card", round: 2), vault: "vault", content: "answer")))
            #expect(await AccountLosses.read(from: AppStores(relaunching: stores), roomPosts: []).onTheWay == [.approval])
        }
    }

    @Test func aRecordingCountsUntilItIsText() async throws {
        try await withStores { stores in
            let recording = stores.voiceRecordings.newRecording(fileExtension: "wav")
            #expect(await AccountLosses.read(from: stores, roomPosts: []).lost == [.voiceMessages(1)])
            stores.voiceRecordings.gotText(recording)
            #expect(await AccountLosses.read(from: stores, roomPosts: []).lost.isEmpty)
        }
    }

    // MARK: Support

    /// One of each: a post and a message that wait, a message that may have
    /// arrived, a draft, a half-written answer and a note.
    private func fill(_ stores: AppStores) async throws {
        AppStoresSwapTests().pairComputer()
        try DeviceTokenStore(in: stores).store(Self.token(id: "first"))
        for (id, text, arrived) in [("one", "Waits", false), ("two", "May be there", true)] {
            #expect(await stores.outboxPersistence.save(.init(
                recordID: id, session: "chat", text: text, createdAt: Date(), attachments: [], phase: arrived ? .held : .pending,
                problem: arrived ? .shareMayHaveArrived(since: Date()) : nil, mayHaveArrived: arrived, computer: "computer",
                agentID: "moss"), attachments: []) != nil)
        }
        await stores.messageOutbox.start(persistence: stores.outboxPersistence, makeSender: { _, _ in nil })
        // Until its first try has ended, a message may be on its way.
        try await readTestProgress("the first message is still being tried") {
            await stores.outboxPersistence.loadAll().allSatisfy { $0.message.phase == .held }
        }
        let posts = RoomPostOutbox(directory: stores.places.roomPostOutbox) { _ in nil }
        // Until its first try has ended, a post may be on its way.
        await (try posts.enqueue(.init(destination: .init(computer: "computer", roomId: "room"), sendId: UUID().uuidString,
                                       text: "A post", urgent: false)))?.value
        stores.unsentDrafts.setText("A draft", for: .init(computer: "computer", place: .chat, id: "another chat"))
        await stores.unsentDrafts.settledForTesting()
        stores.askDrafts.save(PreservedDraft(question: "Q", answer: "Perhaps"), for: .init(computerID: "computer", requestID: "ask"))
        let drafts = try #require(stores.reviews.drafts)
        try drafts.save(ReviewNoteDraft(kind: .comment, text: "A note"), for: .init(computer: "computer", subject: .review("review")))
        try drafts.finishWriting()
        _ = await stores.sentMessages.append(SentMessage(id: "sent", text: "Sent"), forSession: "chat")
    }

    private func environment(_ stores: AppStores, endingAt step: Step? = nil) -> AppEnvironment {
        let gate = stores.accountDeletionGate
        let link = PhoneLink(stateStoreNamespace: FedSettings.legacyPeerLabel, deletionGate: gate)
        let made = AppEnvironment(
            managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: false), link: link, deletionGate: gate)
        func end(at here: Step) throws { if step == here { throw Ended() } }
        made.deletionSignOutForTesting = .init(
            pairs: { PairedComputerList.load() },
            forgetPeerName: { _ in }, unpair: { key in
                // A computer whose keys can't be deleted stays in the list.
                if step != .unpairing { PairedComputerList.save(PairedComputerList.load().filter { $0.id != key }) }
                return PairedComputerList.load()
            }, forgetPins: {
                PairedComputerList.forgetDeletedAccountTrust()
                FedSettings.forgetDeletedAccountTrust()
            }, forgetKeys: {
                try end(at: .keys)
                try DeviceTokenStore(in: stores).forgetDeletedAccount()
            }, resetIdentity: { _ in try end(at: .identity) })
        if step == .last { made.beforeOpeningLatchForTesting = { throw Ended() } }
        return made
    }

    private func withStores(_ body: @MainActor (AppStores) async throws -> Void) async throws {
        try await withTemporaryFolder { folder in
            try await withOwnStoresInUse {
                let stores = AppStores(temporaryFolder: folder)
                AppStores.use(stores)
                try await body(stores)
            }
        }
    }

    private func words(in view: UIView) -> [String] {
        ((view as? UILabel)?.text.map { [$0] } ?? []) + view.subviews.flatMap(words(in:))
    }

    private func find<View: UIView>(_ type: View.Type, in view: UIView) -> View? {
        (view as? View) ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }

    nonisolated static func token(id: String) throws -> String {
        let claims = try JSONSerialization.data(withJSONObject: [
            "account_id": account, "token_id": id, "token_version": "1",
            "x25519_pubkey_hex": String(repeating: "ab", count: 32), "expires_at_ms": "1900000000000",
        ])
        let body = claims.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return body + ".bWFj"
    }
}

/// What the keychain answers on a phone that nobody has unlocked since it started.
private struct LockedKeychain: KeychainCalls {
    func copyData(_ query: [String: Any]) -> (status: OSStatus, data: Data?) { (errSecInteractionNotAllowed, nil) }
    func copyAccounts(_ query: [String: Any]) -> (status: OSStatus, accounts: [String]) { (errSecInteractionNotAllowed, []) }
    func copyGroup(_ query: [String: Any]) -> (status: OSStatus, group: String?) { (errSecInteractionNotAllowed, nil) }
    func add(_ attributes: [String: Any]) -> OSStatus { errSecInteractionNotAllowed }
    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus { errSecInteractionNotAllowed }
    func delete(_ query: [String: Any]) -> OSStatus { errSecInteractionNotAllowed }
}
