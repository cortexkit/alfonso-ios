import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor
struct ReEnrollmentHandoverTests {
    typealias Event = EnrollmentHandoverStore.Event

    @Test(arguments: [false, true])
    func signInAgainAfterEnrollmentDoesNotReuseTheSuccessScreen(_ needsRetry: Bool) async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        fixture.script([fixture.challenge, try fixture.direct(), needsRetry ? .route(body: #"{"ok":false}"#) : .route()])
        await fixture.enroll(login)
        fixture.close(login)
        try #require(login.step == .done)
        let warning = login.pushRouteWarning
        try #require((warning != nil) == needsRetry)
        let sent = fixture.sent.count
        let events = fixture.events
        let section = PairingLoginSection(login: login, recovery: .reopenDiagnostics, deviceName: { "Test phone" })
        let release = try #require(DiagnosticsRepairSignInLifetime.live(section, deviceName: "Test phone").attach { true })
        defer { release() }
        #expect(login.step == .methods)
        #expect(login.pushRouteWarning == warning)
        #expect(login.reEnrollmentOwner?() == true && login.rotatesPushSealingKeyOnEnrollment)
        #expect(fixture.events == events)
        #expect(fixture.sent.count == sent)
        #expect(EnrollFlowStub.unscripted(fixture.host).isEmpty)
    }

    @Test(arguments: [false, true])
    func closingBeforeCommitKeepsTheOldKeyAndCandidate(_ existingCandidate: Bool) async throws {
        let fixture = try HandoverFixture()
        if existingCandidate {
            let rotation = try fixture.keys.beginRotation()
            try fixture.keys.recordEnrolled(publicKeyHex: rotation.newPublicKeyHex)
        }
        fixture.store.edit { $0.events = [] }
        let before = fixture.store.snapshot
        let login = fixture.login()
        fixture.open(login)
        let pause = HandoverPause()
        login.enrollForRequest = { request in
            await pause.hold()
            try request.persistToken(fixture.token)
            throw CancellationError()
        }
        let attempt = Task { await fixture.enroll(login) }
        defer { pause.resume() }
        try await PairingReferenceTests.wait { pause.reached }
        fixture.close(login)
        pause.resume()
        await attempt.value

        #expect(login.step == .email)
        #expect(fixture.store.snapshot.credential == before.credential)
        #expect(try fixture.keys.storedPublicKeyHexes().count == 2)
        #expect(fixture.events == (existingCandidate ? [] : [.addSlot]))
        if existingCandidate { #expect(fixture.store.snapshot.keys == before.keys) }
    }

    @Test func closingInTheTokenWriteTurnDoesNotCancelHandover() async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        fixture.script([fixture.challenge, try fixture.direct(), .route()])
        login.enrollForRequest = { request in
            try await fixture.send(request, afterToken: {
                #expect(!login.cancelSignIn(), "the credential write already committed the attempt")
                fixture.close(login)
            })
        }
        await fixture.enroll(login)

        try fixture.expectRotation(login, prefix: [.addSlot, .persistCredential])
    }

    enum Interruption: String, CaseIterable { case credentialChanged, completion, route }

    @Test(arguments: Interruption.allCases, [false, true])
    func closingAndCancellingDuringHandoverDoesNotStopIt(_ stage: Interruption, collected: Bool) async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        let pause = HandoverPause()
        if stage == .credentialChanged {
            login.onCredentialChanged = { fixture.store.note(.credentialChanged); await pause.hold() }
        }
        if stage == .completion {
            login.onEnrollmentComplete = { _ in fixture.store.note(.completed); await pause.hold() }
        }
        if stage == .route { EnrollFlowStub.holdNextReply(fixture.host, path: "/v1/push/route") }
        let attempt: Task<Void, Never>
        if collected {
            fixture.script([fixture.challenge, fixture.pending])
            await fixture.enroll(login)
            let wait = try #require(login.joining)
            fixture.script(try fixture.collect() + [.route()])
            attempt = Task { await wait.poll() }
        } else {
            fixture.script([fixture.challenge, try fixture.direct(), .route()])
            attempt = Task { await fixture.enroll(login) }
        }
        defer { pause.resume(); EnrollFlowStub.releaseReply(fixture.host) }
        try await PairingReferenceTests.wait { pause.reached || EnrollFlowStub.hasHeldReply(fixture.host) }
        #expect(login.step != .done)
        #expect(!fixture.events.contains(.deleteSlot))
        #expect(fixture.storage.load() == nil, "the pair is already cleared at the first post-commit await")
        fixture.close(login)
        attempt.cancel()
        pause.resume()
        EnrollFlowStub.releaseReply(fixture.host)
        await attempt.value

        let prefix: [Event] = collected ? [.addSlot, .persistCredential, .deleteFile, .deletePendingToken] : [.addSlot, .persistCredential]
        try fixture.expectRotation(login, prefix: prefix)
    }

    @Test(arguments: [false, true])
    func aSaveBeforeAdoptionResumesTheExactRequest(_ repair: Bool) async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        if repair { fixture.open(login) }
        fixture.script([fixture.challenge, fixture.pending])
        login.enrollForRequest = { request in
            try await fixture.send(request, afterPending: { fixture.close(login) })
        }
        await fixture.enroll(login)
        #expect(login.joining == nil)
        #expect(fixture.events.filter { [.persistCredential, .recordKey, .completed, .deleteSlot].contains($0) }.isEmpty)
        let saved = try #require(fixture.storage.load())
        fixture.open(login)
        let wait = try #require(login.joining)
        #expect(wait.record == saved.record)
        fixture.script(try fixture.collect() + (repair ? [.route()] : []))
        await wait.poll()

        #expect(login.step == .done)
        #expect(fixture.sent.filter { $0.path == fixture.pending.path }.count == 1)
        #expect(fixture.store.snapshot.credential == fixture.token)
        #expect(fixture.events.filter { $0 == .completed }.count == 1)
        #expect(fixture.events.filter { $0 == .deleteSlot }.count == (repair ? 1 : 0))
        #expect(fixture.routes.count == (repair ? 1 : 0))
    }

    @Test func reopeningTheSameWaitInvalidatesTheOldCollect() async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        fixture.script([fixture.challenge, fixture.pending])
        await fixture.enroll(login)
        let oldWait = try #require(login.joining)
        let replies = try fixture.collect()
        let collect = try #require(replies.last)
        fixture.script(replies)
        EnrollFlowStub.holdNextReply(fixture.host, path: collect.path)
        let old = Task { await oldWait.poll() }
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        try await PairingReferenceTests.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        fixture.close(login)
        fixture.open(login)
        let newWait = try #require(login.joining)
        #expect(newWait.record.enrollmentID == oldWait.record.enrollmentID)
        EnrollFlowStub.releaseReply(fixture.host)
        await old.value
        #expect(fixture.storage.load()?.record.enrollmentID == newWait.record.enrollmentID)
        #expect(!fixture.events.contains(.persistCredential))
        #expect(!fixture.events.contains(.completed))
        #expect(fixture.routes.isEmpty)

        // The signed proof still belongs to the saved request and has not expired.
        fixture.script([replies[0], collect, .route()])
        await newWait.poll()
        try fixture.expectRotation(login, prefix: [.addSlot, .persistCredential, .deleteFile, .deletePendingToken])
    }

    @Test(arguments: [false, true])
    func coldRestoreRecordsTheNamedKeyWithoutRotating(_ originallyRepair: Bool) async throws {
        let fixture = try HandoverFixture()
        let first = fixture.login()
        _ = try fixture.keys.beginRotation()
        if originallyRepair { fixture.open(first) }
        fixture.script([fixture.challenge, fixture.pending])
        await fixture.enroll(first)
        let savedKey = try #require(fixture.storage.load()?.record.pushSealPublicKeyHex)
        let slots = try fixture.keys.storedPublicKeyHexes()
        let restored = fixture.login()
        fixture.script(try fixture.collect())
        await restored.joining?.poll()

        #expect(restored.step == .done)
        #expect(try fixture.keys.publicKeyHex() == savedKey)
        #expect(try fixture.keys.storedPublicKeyHexes() == slots)
        #expect(fixture.routes.isEmpty)
        #expect(fixture.events.filter { $0 == .completed }.count == 1)
        fixture.script([.route()])
        try await PushRoutePublisher.publish(deviceTokenHex: fixture.apns, bearer: fixture.token,
                                              keys: fixture.keys, client: fixture.client)
        #expect(try fixture.keys.storedPublicKeyHexes() == (originallyRepair ? [savedKey] : slots))
    }

    @Test func aReplacementDuringHandoverIsNotCleared() async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        fixture.script([fixture.challenge, fixture.pending])
        await fixture.enroll(login)
        let saved = try #require(fixture.storage.load())
        let replacement = try fixture.replacement(for: saved.record)
        login.onCredentialChanged = {
            fixture.store.note(.credentialChanged)
            #expect(fixture.storage.load() == nil)
            do { try fixture.storage.save(replacement.0, token: replacement.1) }
            catch { Issue.record("replacement was not saved: \(error)") }
            fixture.store.edit { $0.locked = true }
        }
        fixture.script(try fixture.collect() + [.route()])
        await login.joining?.poll()
        fixture.store.edit { $0.locked = false }
        login.approvalStorageDidBecomeAvailable()

        try fixture.expectRotation(login, prefix: [.addSlot, .persistCredential, .deleteFile, .deletePendingToken])
        #expect(fixture.storage.load()?.record == replacement.0)
        #expect(fixture.storage.load()?.token == replacement.1)
    }

    enum Replacement: String, CaseIterable { case none, rejectRemoval, failWrite, saved, foreign }

    @Test(arguments: [Event.deleteFile, .deletePendingToken], Replacement.allCases)
    func outstandingClearNeverReplaysTheCompletedWait(_ failedDelete: Event, replacement action: Replacement) async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        fixture.script([fixture.challenge, fixture.pending])
        await fixture.enroll(login)
        let wait = try #require(login.joining)
        let predecessor = try #require(fixture.storage.load())
        let (replacement, token) = try fixture.replacement(for: predecessor.record)
        fixture.store.edit { $0.failure = failedDelete }
        fixture.script(try fixture.collect() + [.route()])
        await wait.poll()
        #expect(login.step == .done)
        #expect((fixture.store.snapshot.file != nil) == (failedDelete == .deleteFile))
        #expect(fixture.storage.tokens.load() == predecessor.token)
        let completed = fixture.sent.count
        await wait.poll()

        // Try the replacement before reopening or calling approvalStorageDidBecomeAvailable,
        // either of which could already have cleared the completed predecessor.
        if action != .none {
            #if DEBUG
            login.setFixtureStep(.email)
            #endif
            if action == .foreign {
                let bytes = try JSONEncoder().encode(replacement)
                fixture.store.edit { $0.file = bytes; $0.pendingToken = Data(token.utf8) }
            }
            let failure: Event? = switch action {
            case .rejectRemoval: failedDelete == .deleteFile ? .deleteFile : .writePendingToken
            case .failWrite: .writeFile
            default: nil
            }
            fixture.store.edit { $0.failure = failure; $0.events = [] }
            login.enrollForRequest = { request in
                try request.persistPending(replacement, token)
                return .pending(replacement)
            }
            await fixture.enroll(login)
            switch action {
            case .none: break
            case .rejectRemoval where failedDelete == .deleteFile:
                #expect(fixture.store.snapshot.events == [.addSlot, .deleteFile])
                #expect(fixture.storage.load()?.record.enrollmentID == predecessor.record.enrollmentID)
                #expect(fixture.storage.tokens.load() == predecessor.token)
            case .rejectRemoval:
                #expect(fixture.store.snapshot.events == [.addSlot, .writePendingToken])
                #expect(fixture.store.snapshot.file == nil)
                #expect(fixture.storage.tokens.load() == predecessor.token)
            case .failWrite:
                #expect(fixture.store.snapshot.file == nil)
                #expect(fixture.storage.tokens.load() == token)
                #expect(login.joining === wait)
            case .saved, .foreign:
                #expect(login.joining?.record.enrollmentID == replacement.enrollmentID)
                #expect(fixture.storage.load()?.token == token)
                if action == .foreign { #expect(fixture.store.snapshot.events.isEmpty) }
            }
        }
        fixture.store.edit { $0.failure = nil; $0.events = [] }
        if action == .saved {
            // The save itself must retire the obligation. Leave an orphan
            // replacement token for approvalStorageDidBecomeAvailable to find.
            fixture.store.edit { $0.file = nil }
        }
        login.approvalStorageDidBecomeAvailable()
        if action == .saved || action == .foreign {
            #expect(fixture.storage.tokens.load() == token)
            #expect(fixture.store.snapshot.events.isEmpty)
            if action == .foreign { #expect(fixture.storage.load()?.record == replacement) }
        } else {
            #expect(fixture.storage.load() == nil)
            #expect(fixture.storage.tokens.load() == nil)
        }
        #expect(fixture.store.snapshot.credential == fixture.token)
        #expect(!fixture.events.contains(.completed))
        #expect(!fixture.events.contains(.persistCredential))
        #expect(fixture.sent.count == completed)
    }

    enum FinishingFailure: String, CaseIterable { case record, register, retire }

    @Test(arguments: FinishingFailure.allCases)
    func retryFinishesTheRouteWithoutReenrolling(_ failure: FinishingFailure) async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        fixture.store.edit { $0.failure = failure == .record ? .recordKey : failure == .retire ? .deleteSlot : nil }
        let route = failure == .register ? EnrollFlowSamples.Case.route(body: #"{"ok":false}"#) : .route()
        fixture.script([fixture.challenge, try fixture.direct(), route])
        await fixture.enroll(login)

        #expect(login.step == .done)
        #expect(login.pushRouteWarning != nil)
        let keys = try fixture.keys.storedPublicKeyHexes()
        try #require(keys.count == 2)
        #expect(fixture.events == [.addSlot, .persistCredential, .credentialChanged, .recordKey, .completed, .route]
                + (failure == .retire ? [.keepOldKey, .deleteSlot] : []))
        #expect(fixture.replacements == 0, "the computers were told of a replacement that isn't finished")
        fixture.store.edit { $0.failure = nil }
        fixture.close(login)
        fixture.open(login)
        #expect(login.step == .done && login.pushRouteWarning != nil)
        if failure == .record { fixture.script([.route(status: 409, body: #"{"code":"key_mismatch"}"#)]) }
        fixture.script([.route()])
        await login.retryPushRoute()

        let fingerprints = fixture.routes.compactMap { $0.bodyObject["seal_key_fingerprint"] as? String }
        let accepted = AccountClient.sealKeyFingerprint(keys[1])
        let older = AccountClient.sealKeyFingerprint(keys[0])
        #expect(fingerprints == (failure == .record ? [accepted, older, accepted] : [accepted, accepted]))
        #expect(try fixture.keys.storedPublicKeyHexes() == [keys[1]])
        #expect(fixture.replacements == 1)
        #expect(login.pushRouteWarning == nil)
        #expect(fixture.events.filter { $0 == .completed }.count == 1)
        #expect(fixture.sent.filter { $0.path == fixture.pending.path }.count == 1)
        fixture.close(login)
        fixture.open(login)
        #expect(login.step == .email)
    }

    @Test func publicationInFlightFinishesBeforeKeyGeneration() async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        let delegate = fixture.pushDelegate()
        fixture.script([.route(), fixture.challenge, try fixture.direct(), .route()])
        EnrollFlowStub.holdNextReply(fixture.host, path: "/v1/push/route")
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        var reports: [String] = []
        let flight = fixture.publish("before", on: delegate) { reports.append($0) }
        try await PairingReferenceTests.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        let attempt = Task { await fixture.enroll(login) }
        try await PairingReferenceTests.wait { fixture.publicationExclusion.waitingCount == 1 }
        #expect(fixture.events.isEmpty)
        #expect(fixture.sent.count == 1)

        EnrollFlowStub.releaseReply(fixture.host)
        await flight.value
        await attempt.value
        #expect(reports == ["registered"])
        #expect(fixture.routes.map(\.authorization) == ["Bearer previous-device-credential", "Bearer \(fixture.token)"])
        #expect(fixture.events == [.addSlot, .persistCredential, .credentialChanged, .recordKey, .completed, .route, .keepOldKey, .deleteSlot])
        #expect(login.step == .done)
        #expect(EnrollFlowStub.unscripted(fixture.host).isEmpty)
    }

    @Test func aDeferredPublicationUsesOnlyTheLatestAPNsTokenAndRereadsCredentialAndKeys() async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        let delegate = fixture.pushDelegate()
        let pause = HandoverPause()
        defer { pause.resume() }
        var first: Task<Void, Never>?
        var reports: [String] = []
        login.onCredentialChanged = {
            fixture.store.note(.credentialChanged)
            first = fixture.publish("superseded", on: delegate) { reports.append("old: \($0)") }
            await pause.hold()
        }
        fixture.script([fixture.challenge, try fixture.direct(), .route(), .route()])
        let attempt = Task { await fixture.enroll(login) }
        try await PairingReferenceTests.wait { pause.reached && fixture.publicationExclusion.waitingCount == 1 }
        #expect(fixture.events == [.addSlot, .persistCredential, .credentialChanged])
        #expect(fixture.routes.isEmpty)
        let latest = fixture.publish("latest", on: delegate) {
            #expect(login.step == .done)
            reports.append($0)
        }

        // The credential callback finishes without awaiting its deferred flight.
        pause.resume()
        await attempt.value
        await first?.value
        await latest.value
        let accepted = try #require(try fixture.keys.storedPublicKeyHexes().only)
        #expect(fixture.routes.compactMap { $0.bodyObject["platform_token"] as? String } == [fixture.apns, "latest"])
        #expect(fixture.routes.map(\.authorization) == ["Bearer \(fixture.token)", "Bearer \(fixture.token)"])
        #expect(fixture.routes.compactMap { $0.bodyObject["seal_key_fingerprint"] as? String }
                == Array(repeating: AccountClient.sealKeyFingerprint(accepted), count: 2))
        #expect(reports == ["registered"])
        #expect(EnrollFlowStub.unscripted(fixture.host).isEmpty)
    }

    enum IdleEnrollment: String, CaseIterable { case saved, preparing, failed, dismissed, taskCancelled }

    @Test(arguments: IdleEnrollment.allCases)
    func publicationRunsWhileEnrollmentWaitsOrEndsUncommitted(_ state: IdleEnrollment) async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        let delegate = fixture.pushDelegate()
        let pause = HandoverPause()
        defer { pause.resume() }
        var attempt: Task<Void, Never>?
        switch state {
        case .saved:
            fixture.script([fixture.challenge, fixture.pending])
            await fixture.enroll(login)
            #expect(login.step == .waitingForApproval)
        case .preparing:
            login.enrollForRequest = { _ in throw EnrollmentError.approvalUnavailable(retryAfterSeconds: 30) }
            await fixture.enroll(login)
            #expect(login.step == .accountPreparing)
        case .failed:
            login.enrollForRequest = { _ in throw URLError(.notConnectedToInternet) }
            await fixture.enroll(login)
            guard case .code = login.step else { Issue.record("Expected the enrollment failure landing"); return }
        case .dismissed, .taskCancelled:
            login.enrollForRequest = { request in
                await pause.hold()
                try request.persistToken(fixture.token)
                throw CancellationError()
            }
            attempt = Task { await fixture.enroll(login) }
            try await PairingReferenceTests.wait { pause.reached }
            if state == .dismissed { fixture.close(login) } else { attempt?.cancel() }
        }
        fixture.script([.route()])
        var reports: [String] = []
        let flight = fixture.publish("idle", on: delegate) { reports.append($0) }
        try await PairingReferenceTests.wait { !reports.isEmpty }
        await flight.value
        pause.resume()
        await attempt?.value

        #expect(reports == ["registered"])
        let route = try #require(fixture.routes.only)
        #expect(route.bodyObject["seal_key_fingerprint"] as? String == AccountClient.sealKeyFingerprint(fixture.originalKey))
        #expect(fixture.events == [.addSlot])
        #expect(try fixture.keys.storedPublicKeyHexes().count == 2)
        #expect((fixture.storage.load() != nil) == (state == .saved))
    }

    @Test func firstEnrollmentRecordsItsExactKeyWithoutPublishingARoute() async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.script([fixture.challenge, try fixture.direct()])
        await fixture.enroll(login)

        #expect(login.step == .done)
        #expect(fixture.events == [.persistCredential, .credentialChanged, .recordKey, .completed])
        #expect(try fixture.keys.publicKeyHex() == fixture.originalKey)
        #expect(fixture.routes.isEmpty)
    }

    enum CollectOverlap: String, CaseIterable { case unchanged, generation, owner, missingKey, unreadableSlot, noPushKey }

    @Test(arguments: CollectOverlap.allCases)
    func collectionRechecksItsCommitUnderTheExclusion(_ change: CollectOverlap) async throws {
        let fixture = try HandoverFixture()
        let first = fixture.login()
        fixture.open(first)
        fixture.script([fixture.challenge, fixture.pending])
        await fixture.enroll(first)
        let saved = try #require(fixture.storage.load())
        let acceptedKey = try #require(saved.record.pushSealPublicKeyHex)
        let login: LoginModel
        if change == .noPushKey {
            var legacy = saved.record
            legacy.pushSealPublicKeyHex = nil
            try fixture.storage.update(legacy)
            login = fixture.login()
        } else {
            login = first
        }
        let wait = try #require(login.joining)
        let clock = EnrollFlowClock(fixture.clock)
        login.now = { clock.now }
        let delegate = fixture.pushDelegate()
        fixture.script([.route()] + (try fixture.collect()) + (change == .unchanged ? [.route()] : []))
        EnrollFlowStub.holdNextReply(fixture.host, path: "/v1/push/route")
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        let flight = fixture.publish("before-collect", on: delegate) { result in
            if change == .unreadableSlot {
                #expect(result == "registered")
                fixture.store.edit { $0.refuseNextSealingRead = true }
            }
        }
        try await PairingReferenceTests.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        let poll = Task { await wait.poll() }
        try await PairingReferenceTests.wait { fixture.publicationExclusion.waitingCount == 1 }
        #expect(fixture.events == [.addSlot])
        #expect(fixture.storage.load()?.token == saved.token)

        switch change {
        case .generation:
            fixture.client.deletionGate.finishSigningOut()
        case .owner:
            fixture.close(login)
            fixture.open(login)
        case .missingKey:
            fixture.store.edit { $0.keys["sealing.rotation"] = nil }
        case .unreadableSlot:
            // The old poll deadline passes while the publisher still owns the keys.
            clock.advance(seconds: 600)
        case .unchanged, .noPushKey:
            break
        }
        EnrollFlowStub.releaseReply(fixture.host)
        await flight.value
        await poll.value

        switch change {
        case .unchanged:
            #expect(login.step == .done)
            #expect(fixture.events == [.addSlot, .persistCredential, .deleteFile, .deletePendingToken,
                                       .credentialChanged, .recordKey, .completed, .route, .keepOldKey, .deleteSlot])
            #expect(try fixture.keys.storedPublicKeyHexes() == [acceptedKey])
        case .noPushKey:
            #expect(login.step == .done)
            #expect(fixture.events == [.addSlot, .persistCredential, .deleteFile, .deletePendingToken,
                                       .credentialChanged, .completed])
            #expect(fixture.routes.count == 1)
            #expect(try fixture.keys.storedPublicKeyHexes().count == 2)
        case .generation, .owner, .missingKey, .unreadableSlot:
            #expect(fixture.events == [.addSlot])
            #expect(fixture.storage.load()?.token == saved.token)
            #expect(fixture.storage.load()?.record.enrollmentID == saved.record.enrollmentID)
            #expect(login.step == .waitingForApproval)
        }
        if change == .missingKey {
            #expect(wait.phase == .missingPushKey)
            #expect(wait.notice == .missingPushKey)
            #expect(wait.canWithdraw && !wait.polls)
            let requests = fixture.sent.count
            clock.advance(seconds: 3_600)
            login.approvalStorageDidBecomeAvailable()
            login.leaveApprovalWait()
            await login.runApprovalWait()
            #expect(fixture.sent.count == requests)
            #expect(login.joining === wait && wait.notice == .missingPushKey)
        }
        if change == .unreadableSlot {
            #expect(wait.phase == .approved && wait.polls)
            guard case .couldNotFinish = wait.notice else { Issue.record("Expected a retryable failure"); return }
            let delay = wait.nextPollAt.timeIntervalSince(clock.now)
            let bounded = EnrollmentRetryDelay.bounded(wait.record.retryAfterSeconds)
            #expect(delay == TimeInterval(bounded == 0 ? EnrollmentRetryDelay.fallback : bounded))
            let requests = fixture.sent.count
            var waited: [TimeInterval] = []
            login.sleep = { waited.append($0); throw CancellationError() }
            await login.runApprovalWait()
            #expect(waited == [delay])
            #expect(fixture.sent.count == requests)

            clock.advance(seconds: delay)
            fixture.script(try fixture.collect() + [.route()])
            await login.runApprovalWait()
            #expect(login.step == .done)
            #expect(try fixture.keys.storedPublicKeyHexes() == [acceptedKey])
            #expect(fixture.events.filter { $0 == .addSlot }.count == 1)
        }
        #expect(EnrollFlowStub.unscripted(fixture.host).isEmpty)
    }

    @Test(arguments: Interruption.allCases, [false, true])
    func deletionStopsHandoverAndDropsDeferredPublication(_ stage: Interruption, collected: Bool) async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        let delegate = fixture.pushDelegate()
        let pause = HandoverPause()
        if stage == .credentialChanged {
            login.onCredentialChanged = { fixture.store.note(.credentialChanged); await pause.hold() }
        } else if stage == .completion {
            login.onEnrollmentComplete = { _ in fixture.store.note(.completed); await pause.hold() }
        } else {
            EnrollFlowStub.holdNextReply(fixture.host, path: "/v1/push/route")
        }
        let attempt: Task<Void, Never>
        if collected {
            fixture.script([fixture.challenge, fixture.pending])
            await fixture.enroll(login)
            let wait = try #require(login.joining)
            let store = fixture.store
            login.persistDeviceToken = { token in
                store.edit { $0.events.append(.persistCredential); $0.credential = token; $0.locked = true }
            }
            fixture.script(try fixture.collect() + (stage == .route ? [.route()] : []))
            attempt = Task { await wait.poll() }
        } else {
            fixture.script([fixture.challenge, try fixture.direct()] + (stage == .route ? [.route()] : []))
            attempt = Task { await fixture.enroll(login) }
        }
        defer { pause.resume(); EnrollFlowStub.releaseReply(fixture.host) }
        try await PairingReferenceTests.wait { pause.reached || EnrollFlowStub.hasHeldReply(fixture.host) }
        var reports: [String] = []
        let flight = fixture.publish("during-deletion", on: delegate) { reports.append($0) }
        try await PairingReferenceTests.wait { fixture.publicationExclusion.waitingCount == 1 }
        var expected: [Event] = [.addSlot, .persistCredential] + (collected ? [.deleteFile] : [])
        expected.append(.credentialChanged)
        if stage != .credentialChanged { expected += [.recordKey, .completed] }
        if stage == .route { expected.append(.route) }
        #expect(fixture.events == expected)
        if collected { #expect(fixture.store.snapshot.file != nil && fixture.store.snapshot.locked) }

        try fixture.latchDeletion()
        pause.resume()
        EnrollFlowStub.releaseReply(fixture.host)
        await attempt.value
        await flight.value
        fixture.store.edit { $0.locked = false }
        login.approvalStorageDidBecomeAvailable()

        #expect(fixture.events == expected)
        #expect(login.step != .done && login.pushRouteWarning == nil)
        #expect(fixture.routes.count == (stage == .route ? 1 : 0))
        #expect(reports.isEmpty)
        #expect(try fixture.keys.storedPublicKeyHexes().count == 2)
        #expect(EnrollFlowStub.unscripted(fixture.host).isEmpty)
    }

    @Test(arguments: [false, true])
    func lateAPNsPublicationDoesNotReportOrRetireAfterDeletion(_ keyMismatch: Bool) async throws {
        let fixture = try HandoverFixture()
        let rotation = try fixture.keys.beginRotation()
        if !keyMismatch { try fixture.keys.recordEnrolled(publicKeyHex: rotation.newPublicKeyHex) }
        fixture.store.edit { $0.events = [] }
        fixture.script([keyMismatch ? .route(status: 409, body: #"{"code":"key_mismatch"}"#) : .route()])
        EnrollFlowStub.holdNextReply(fixture.host, path: "/v1/push/route")
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        var reports: [String] = []
        let flight = fixture.publish("before-deletion", on: fixture.pushDelegate()) { reports.append($0) }
        try await PairingReferenceTests.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        try fixture.latchDeletion()
        fixture.client.deletionGate.finishSigningOut()
        EnrollFlowStub.releaseReply(fixture.host)
        await flight.value

        #expect(fixture.routes.count == 1)
        #expect(fixture.events.isEmpty)
        #expect(reports.isEmpty)
        #expect(try fixture.keys.storedPublicKeyHexes().count == 2)
    }

    @Test(arguments: [false, true])
    func retryIsSingleFlightAndDeletionDiscardsItsLateResult(_ keyMismatch: Bool) async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        fixture.open(login)
        fixture.script([fixture.challenge, try fixture.direct(), .route(body: #"{"ok":false}"#)])
        await fixture.enroll(login)
        let warning = try #require(login.pushRouteWarning)
        fixture.close(login)
        fixture.open(login)
        fixture.store.edit { $0.events = [] }
        fixture.script([keyMismatch ? .route(status: 409, body: #"{"code":"key_mismatch"}"#) : .route()])
        EnrollFlowStub.holdNextReply(fixture.host, path: "/v1/push/route")
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        let retry = Task { await login.retryPushRoute() }
        try await PairingReferenceTests.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        let sent = fixture.sent.count
        var attemptsReturned = false
        let duplicate = Task {
            await login.retryPushRoute()
            await fixture.enroll(login)
            attemptsReturned = true
        }
        try await PairingReferenceTests.wait { attemptsReturned }
        #expect(fixture.sent.count == sent)
        #expect(fixture.events == [.route])
        #expect(login.isBusy)
        try fixture.latchDeletion()
        EnrollFlowStub.releaseReply(fixture.host)
        await retry.value
        await duplicate.value

        #expect(fixture.sent.count == sent)
        #expect(fixture.events == [.route])
        #expect(login.isBusy && login.pushRouteWarning == warning)
        try login.restartAfterAccountDeletion()
        #expect(!login.isBusy && login.pushRouteWarning == nil)
    }

    @Test(arguments: [false, true])
    func staleRetryCannotWriteIntoANewerSignInGeneration(_ keyMismatch: Bool) async throws {
        let fixture = try HandoverFixture()
        let login = fixture.login()
        let rotation = try fixture.keys.beginRotation()
        if !keyMismatch { try fixture.keys.recordEnrolled(publicKeyHex: rotation.newPublicKeyHex) }
        fixture.store.edit { $0.events = [] }
        fixture.script([keyMismatch ? .route(status: 409, body: #"{"code":"key_mismatch"}"#) : .route(),
                        .route(body: #"{"ok":false}"#)])
        EnrollFlowStub.holdNextReply(fixture.host, path: "/v1/push/route")
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        let oldRetry = Task { await login.retryPushRoute() }
        try await PairingReferenceTests.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        #expect(login.cancelSignIn())
        let replacementRetry = Task { await login.retryPushRoute() }
        try await PairingReferenceTests.wait { fixture.publicationExclusion.waitingCount == 1 }
        EnrollFlowStub.releaseReply(fixture.host)
        EnrollFlowStub.holdNextReply(fixture.host, path: "/v1/push/route")
        await oldRetry.value
        try await PairingReferenceTests.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        #expect(login.isBusy && login.pushRouteWarning == nil)
        EnrollFlowStub.releaseReply(fixture.host)
        await replacementRetry.value

        #expect(!login.isBusy && login.pushRouteWarning != nil)
        #expect(fixture.events == [.route, .route])
        #expect(fixture.routes.count == 2)
        #expect(try fixture.keys.storedPublicKeyHexes().count == 2)
        #expect(EnrollFlowStub.unscripted(fixture.host).isEmpty)
    }
}

@MainActor
final class HandoverPause {
    private(set) var reached = false
    private var continuation: CheckedContinuation<Void, Never>?

    func hold() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            reached = true
        }
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
final class HandoverFixture {
    typealias Samples = EnrollFlowSamples
    let host = EnrollFlowStub.newHost()
    let store = EnrollmentHandoverStore()
    let publicationExclusion = PushRoutePublicationExclusion()
    let client: AccountClient
    let challenge: Samples.Case
    let pending: Samples.Case
    let device: Samples.Device
    let clock: Date
    let originalKey: String
    let account: String
    let token: String
    let apns = String(repeating: "78", count: 32)
    /// How often the login said that the notification key was replaced.
    private(set) var replacements = 0
    var storage: PendingEnrollmentStorage { store.storage }
    var keys: PushSealingKey { store.keys }
    var sent: [EnrollFlowStub.Sent] { EnrollFlowStub.sent(host) }
    var routes: [EnrollFlowStub.Sent] { sent.filter { $0.path == "/v1/push/route" } }
    var events: [EnrollmentHandoverStore.Event] { store.snapshot.events.filter { $0 != .writeFile && $0 != .writePendingToken } }
    var jwt: String { Samples.accountJWT(account) }

    init() throws {
        device = try Samples.device("joining")
        challenge = try Samples.case("joining: enroll challenge")
        pending = try Samples.case("joining: enroll")
        clock = try Samples.clock()
        account = try Samples.account(of: challenge)
        token = StoredFedSettingsTests.AccountPinTests.token(account: account)
        var client = try EnrollFlowHarness.client(host: host, device: device)
        let preferences = client.preferences
        let store = self.store
        client.pinnedAccountID = { FedSettings.load(preferences: preferences).accountULID }
        client.installedDeviceBearer = { store.snapshot.credential }
        self.client = client
        originalKey = try store.keys.publicKeyHex()
        try store.keys.recordEnrolled(publicKeyHex: originalKey)
        var settings = FedSettings.load(preferences: preferences)
        settings.accountULID = account
        settings.save(preferences: preferences)
        store.edit {
            $0.credential = "previous-device-credential"
            $0.events = []
        }
    }

    func login(client override: AccountClient? = nil, availability: LoginAvailability = .emailOnly) -> LoginModel {
        let login = LoginModel(client: override ?? client, pendingStorage: storage, pushSealingKey: keys,
                                publicationExclusion: publicationExclusion,
                               protectedDataAvailable: { !self.store.snapshot.locked }, approvalTrust: { .proof(.testing(.current)) },
                               readAPNsToken: { self.apns }, readDeviceToken: {
                                   self.store.note(.route)
                                   return self.store.snapshot.credential
                               }, availability: availability)
        let store = self.store
        login.persistDeviceToken = { token in store.edit { $0.events.append(.persistCredential); $0.credential = token } }
        login.onCredentialChanged = { store.note(.credentialChanged) }
        login.onEnrollmentComplete = { _ in store.note(.completed) }
        login.onSealingKeyReplaced = { [weak self] in self?.replacements += 1 }
        login.accountEmails = AccountEmailStore(defaults: client.preferences.legacy)
        login.now = { self.clock }
        login.deviceName = device.name
        return login
    }

    func pushDelegate() -> PushAppDelegate {
        PushAppDelegate(environment: AppEnvironment(
            managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(), deletionGate: client.deletionGate))
    }

    func publish(_ apns: String, on delegate: PushAppDelegate,
                 report: @escaping @MainActor (String) -> Void) -> Task<Void, Never> {
        delegate.startPushRoutePublication(tokenHex: apns, publicationExclusion: publicationExclusion,
                                            keys: keys, client: client, readDeviceToken: { self.store.snapshot.credential },
                                            report: report)
    }

    func latchDeletion() throws {
        let gate = client.deletionGate
        gate.reportDeleted(accountID: account, generation: try gate.activeGeneration())
    }

    func open(_ login: LoginModel) {
        login.rotatesPushSealingKeyOnEnrollment = true
        login.reEnrollmentOwner = { true }
    }

    func close(_ login: LoginModel) {
        _ = login.cancelSignIn()
        login.rotatesPushSealingKeyOnEnrollment = false
    }

    func script(_ cases: [Samples.Case]) { EnrollFlowStub.script(host, cases) }
    func enroll(_ login: LoginModel) async { await login.enrollForTesting(accountJWT: jwt) }

    func send(_ request: LoginModel.EnrollmentRequest, afterToken: (@MainActor @Sendable () -> Void)? = nil,
              afterPending: (@MainActor @Sendable () -> Void)? = nil) async throws -> AccountClient.EnrollResult {
        try await client.enroll(accountJWT: request.accountJWT, signinContext: request.signinContext,
                                deviceName: request.deviceName, pushSealPublicKeyHex: request.pushSealPublicKeyHex,
                                persistToken: {
                                    try request.persistToken($0)
                                    MainActor.assumeIsolated { afterToken?() }
                                }, persistPending: { record, token in
                                    try request.persistPending(record, token)
                                    MainActor.assumeIsolated { afterPending?() }
                                }, now: request.now, protectedDataAvailable: { !store.snapshot.locked },
                                checkAttempt: request.checkAttempt)
    }

    func direct() throws -> Samples.Case { try finalToken(try Samples.case("off: enroll")) }

    func collect() throws -> [Samples.Case] {
        [try Samples.case("joining: status after collect"),
         try Samples.case("joining: after approval: collect challenge"),
         try finalToken(try Samples.case("joining: collect retried after installation"))]
    }

    private func finalToken(_ sample: Samples.Case) throws -> Samples.Case {
        var object = sample.object
        object["device_token"] = token
        return sample.replying(with: try JSONSerialization.data(withJSONObject: object))
    }

    func replacement(for record: PendingEnrollment) throws -> (PendingEnrollment, String) {
        var replacement = record
        replacement.enrollmentID = "01K00000000000000000000E05"
        replacement.viewJSON = record.viewJSON.replacingOccurrences(of: record.enrollmentID, with: replacement.enrollmentID)
        try #require(record.enrollmentID != replacement.enrollmentID)
        return (replacement, "replacement-enrollment-token")
    }

    func expectRotation(_ login: LoginModel, prefix: [EnrollmentHandoverStore.Event]) throws {
        #expect(events == prefix + [.credentialChanged, .recordKey, .completed, .route, .keepOldKey, .deleteSlot])
        let acceptedKey = try #require(try keys.storedPublicKeyHexes().only)
        #expect(acceptedKey != originalKey)
        #expect(replacements == 1)
        let route = try #require(routes.only)
        #expect(route.authorization == "Bearer \(token)")
        #expect(route.bodyObject["platform_token"] as? String == apns)
        #expect(route.bodyObject["seal_key_fingerprint"] as? String == AccountClient.sealKeyFingerprint(acceptedKey))
        #expect(login.pushRouteWarning == nil)
        #expect(login.step == .done)
        #expect(EnrollFlowStub.unscripted(host).isEmpty)
    }
}

private extension Collection {
    var only: Element? { count == 1 ? first : nil }
}

extension EnrollFlowSamples.Case {
    static func route(status: Int = 200, body: String = #"{"ok":true}"#) -> Self {
        Self(name: "register route", method: "POST", path: "/v1/push/route", authorization: nil,
             requestBody: nil, status: status, headers: [:], body: Data(body.utf8))
    }
}
