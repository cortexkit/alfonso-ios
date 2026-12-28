import CryptoKit
import Foundation
import Security
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct PendingEnrollmentLifecycleTests {
    private typealias Samples = EnrollFlowSamples

    @Test func bothAbsentMeansNoRequestAndNoDeletes() {
        let script = Script()
        let storage = script.storage
        guard case .noRequest = storage.restore() else {
            Issue.record("expected no request")
            return
        }
        #expect(script.mutations.isEmpty)
    }

    enum BadFile: CaseIterable {
        case absent, malformed, version, invalidView, enrollmentID, ed25519, x25519, account

        fileprivate func bytes(for original: PendingEnrollment) throws -> Data? {
            var record = original
            switch self {
            case .absent: return nil
            case .malformed: return Data("not JSON".utf8)
            case .version: record.version = 2
            case .invalidView: record.viewJSON = "{}"
            case .enrollmentID: record.enrollmentID = "01K00000000000000000000000"
            case .ed25519: record.ed25519PublicKeyHex = String(repeating: "5a", count: 32)
            case .x25519: record.x25519PublicKeyHex = String(repeating: "6b", count: 32)
            case .account: record.expectedAccountID = "01K00000000000000000000000"
            }
            return try JSONEncoder().encode(record)
        }
    }

    @Test(arguments: BadFile.allCases)
    func aBadOrAbsentFileWithATokenIsClearedOnce(_ badFile: BadFile) throws {
        let fixture = try Fixture()
        let script = Script(file: try badFile.bytes(for: fixture.record), token: fixture.tokenBytes)
        let storage = script.storage
        let saved = storage.observe()
        switch (badFile, saved.file) {
        case (.absent, .absent): break
        case (_, .unusable): #expect(badFile != .absent)
        default: Issue.record("expected an absent or unusable file")
        }
        expectOneClear(script)
    }

    enum BadToken: CaseIterable {
        case absent, empty, notUTF8

        fileprivate var bytes: Data? {
            switch self {
            case .absent: nil
            case .empty: Data()
            case .notUTF8: Data([0xff])
            }
        }
    }

    @Test(arguments: BadToken.allCases)
    func aBadOrAbsentTokenWithAFileIsClearedOnce(_ badToken: BadToken) throws {
        let fixture = try Fixture()
        let script = Script(file: fixture.fileBytes, token: badToken.bytes)
        let saved = script.storage.observe()
        switch (badToken, saved.token) {
        case (.absent, .absent): break
        case (_, .unusable): #expect(badToken != .absent)
        default: Issue.record("expected an absent or unusable token")
        }
        expectOneClear(script)
    }

    enum RefusedRead: CaseIterable {
        case file, lockedToken, unadoptedLegacyToken

        fileprivate func block(_ script: Script) {
            script.edit {
                switch self {
                case .file: $0.fileReadError = .fileReadNoPermission
                case .lockedToken: $0.tokenReadError = errSecInteractionNotAllowed
                case .unadoptedLegacyToken:
                    $0.token = nil
                    $0.legacyToken = Data([0xff])
                    $0.migrated = false
                }
            }
        }
    }

    @Test(arguments: RefusedRead.allCases, [false, true])
    func temporarilyUnreadablePairIsGatedAndKept(_ refusal: RefusedRead, tokenFirst: Bool) throws {
        let fixture = try Fixture()
        let script = Script(file: fixture.fileBytes, token: fixture.tokenBytes)
        refusal.block(script)
        var storage = script.storage
        storage.readsTokenFirst = tokenFirst
        guard case .gated = storage.restore() else {
            Issue.record("a temporary read with a readable partner should gate")
            return
        }
        #expect(script.events.first == (tokenFirst ? .readToken : .readFile))
        #expect(script.mutations.isEmpty)
    }

    enum Mixed: CaseIterable {
        case noFile, unusableFile, noToken, unusableToken
    }

    @Test(arguments: Mixed.allCases, [false, true])
    func mixedReadsLeaveStorageAloneAndAllowSignIn(_ mixed: Mixed, tokenFirst: Bool) async throws {
        let fixture = try Fixture()
        let script = Script(file: fixture.fileBytes, token: fixture.tokenBytes)
        script.edit {
            switch mixed {
            case .noFile, .unusableFile:
                $0.file = mixed == .noFile ? nil : Data("invalid file".utf8)
                $0.tokenReadError = errSecInteractionNotAllowed
            case .noToken, .unusableToken:
                $0.token = mixed == .noToken ? nil : Data()
                $0.fileReadError = .fileReadUnknown
            }
        }

        var storage = script.storage
        storage.readsTokenFirst = tokenFirst
        let host = EnrollFlowStub.newHost()
        EnrollFlowStub.script(host, [.emailStart])
        let login = try fixture.login(storage, host: host)
        #expect(script.events.first == (tokenFirst ? .readToken : .readFile))
        let initialRead = storage.observe()
        guard case .notResumable = initialRead.state else {
            Issue.record("a definitive missing or bad half should rule out resuming, not gate")
            return
        }
        #expect(login.step == .email)
        await login.runApprovalWait()
        login.email = "joining@example.invalid"
        await login.sendCode()
        #expect(login.step == .code(email: login.email))
        #expect(EnrollFlowStub.sent(host).map(\.path) == ["/v1/login/email/start"])
        #expect(EnrollFlowStub.sent(host).allSatisfy { $0.authorization == nil })
        #expect(script.mutations.isEmpty)

        script.edit { $0.fileReadError = nil; $0.tokenReadError = nil }
        expectOneClear(script)
    }

    private func expectOneClear(_ script: Script) {
        guard case .notResumable = script.storage.restore() else {
            Issue.record("expected a definitive incomplete or unusable pair")
            return
        }
        #expect(script.mutations == [.removeFile, .removeToken])
        guard case .noRequest = script.storage.restore() else {
            Issue.record("expected both halves absent after cleanup")
            return
        }
        #expect(script.mutations == [.removeFile, .removeToken], "cleanup must not repeat")
    }

    @Test(arguments: RefusedRead.allCases)
    func lockedLaunchRefusesEveryStartAndResumesOnlyOnAvailability(_ refusal: RefusedRead) async throws {
        let fixture = try Fixture()
        let script = Script(file: fixture.fileBytes, token: fixture.tokenBytes)
        let protectedData = ProtectedData(available: false)
        refusal.block(script)
        let login = try fixture.login(script.storage, protectedData: protectedData)
        let initialReads = script.events
        #expect(login.step == .waitingForApproval)
        #expect(login.approvalWaitIsGated)
        #expect(login.approvalWaitIsLocked)
        #expect(login.joining == nil)
        #expect(!login.canEditEmail)
        login.email = "joining@example.invalid"
        await login.sendCode()
        await login.verifyCode()
        await login.enrollNow()
        await login.enrollForTesting(accountJWT: fixture.jwt)
        await login.retryPreparedEnrollment()
        await login.retryPushRoute()
        login.leaveApprovalWait()
        await login.runApprovalWait()
        #expect(script.events == initialReads, "nothing except an availability event may retry storage")
        #expect(EnrollFlowStub.sent(fixture.host).isEmpty)
        #expect(login.step == .waitingForApproval)

        protectedData.available = true
        script.edit {
            $0.fileReadError = nil; $0.tokenReadError = nil
            $0.token = fixture.tokenBytes; $0.migrated = true
        }
        login.approvalStorageDidBecomeAvailable()
        #expect(login.joining?.record == fixture.record)
        #expect(!login.approvalWaitIsGated)
        #expect(script.mutations.isEmpty)
        #expect(EnrollFlowStub.sent(fixture.host).isEmpty, "unlock is not a poll")
    }

    enum GateExit: CaseIterable { case absent, unusable, mixed }

    @Test(arguments: GateExit.allCases)
    func anUnavailableWaitLeavesTheGateForQuietSignIn(_ exit: GateExit) async throws {
        let fixture = try Fixture()
        let script = Script(file: fixture.fileBytes, token: fixture.tokenBytes)
        let protectedData = ProtectedData(available: false)
        RefusedRead.lockedToken.block(script)
        let login = try fixture.login(script.storage, protectedData: protectedData)
        #expect(login.approvalWaitIsGated)
        script.edit {
            switch exit {
            case .absent: $0.file = nil; $0.token = nil; $0.tokenReadError = nil
            case .unusable: $0.file = Data(); $0.tokenReadError = nil
            case .mixed: $0.file = nil
            }
        }
        protectedData.available = true
        login.approvalStorageDidBecomeAvailable()
        #expect(login.step == .email)
        #expect(login.message == nil)
        #expect(!login.approvalWaitIsGated)
        await login.runApprovalWait()
        #expect(EnrollFlowStub.sent(fixture.host).isEmpty)
        #expect(script.mutations == (exit == .unusable ? [.removeFile, .removeToken] : []))
        if exit == .mixed {
            script.edit { $0.tokenReadError = nil }
            expectOneClear(script)
        }
        login.email = "joining@example.invalid"
        EnrollFlowStub.script(fixture.host, [.emailStart])
        await login.sendCode()
        #expect(login.step == .code(email: login.email))
    }

    enum ArbitrationPoint: CaseIterable { case beforeKeys, savePending, writeDeviceToken }
    enum KeptPair: CaseIterable { case readable, unusable, stillRefused }

    @Test(arguments: ArbitrationPoint.allCases, KeptPair.allCases)
    func newSignInArbitratesKeptStorageAtEveryWriteBoundary(_ point: ArbitrationPoint, _ outcome: KeptPair) async throws {
        let fixture = try Fixture()
        let script = Script(file: fixture.fileBytes, token: fixture.tokenBytes)
        RefusedRead.unadoptedLegacyToken.block(script)
        let login = try fixture.login(script.storage)
        #expect(login.approvalWaitIsGated, "available protected data must not dismiss the initial gate")
        #expect(login.message == nil)
        login.approvalStorageDidBecomeAvailable()
        #expect(login.step == .email)
        #expect(!login.approvalWaitIsGated)
        guard case .failure = login.message else { Issue.record("expected the gate failure notice"); return }
        #expect(script.mutations.isEmpty)
        #expect(script.snapshot.file == fixture.fileBytes)
        #expect(script.snapshot.legacyToken == Data([0xff]))

        func installOutcome() {
            script.edit { $0.migrated = true; $0.token = fixture.tokenBytes; $0.file = fixture.fileBytes }
            switch outcome {
            case .readable: break
            case .unusable: script.edit { $0.file = Data() }
            case .stillRefused: RefusedRead.unadoptedLegacyToken.block(script)
            }
        }
        if point == .beforeKeys {
            installOutcome()
        } else {
            script.edit { $0.file = nil; $0.token = nil; $0.migrated = true }
        }

        var keyReads = 0
        let captured = TokenCapture()
        login.persistDeviceToken = { captured.store($0) }
        login.enrollmentPushSealPublicKey = { keyReads += 1; return EnrollFlowHarness.pushSealKeyHex }
        var outstanding: LoginModel.EnrollmentRequest?
        login.enrollForRequest = { request in
            outstanding = request
            if point != .beforeKeys { installOutcome() }
            if point == .writeDeviceToken {
                try request.persistToken("new-device-token")
                // Stop after the write so the test doesn't run the live credential and route callbacks.
                throw CancellationError()
            }
            try request.persistPending(fixture.record, fixture.reply.enrollmentToken)
            return .pending(fixture.record)
        }
        login.email = "joining@example.invalid"
        EnrollFlowStub.script(fixture.host, [.emailStart, .emailVerify(jwt: fixture.jwt)])
        await login.sendCode()
        login.code = "12345678"
        await login.verifyCode()
        #expect(EnrollFlowStub.sent(fixture.host).map(\.path) == ["/v1/login/email/start", "/v1/login/verify"])
        #expect(keyReads == (point == .beforeKeys && outcome != .unusable ? 0 : 1))
        switch outcome {
        case .readable:
            #expect(login.step == .waitingForApproval)
            #expect(login.joining?.record == fixture.record)
            #expect(!login.isBusy && !login.isEnrolling)
            #expect(script.mutations.isEmpty)
            #expect(captured.stored.isEmpty)
            if let outstanding {
                // Remove the predecessor so the late events fail the current-attempt
                // check, not a check for an existing saved pair.
                script.edit { $0.file = nil; $0.token = nil }
                #expect(throws: CancellationError.self) { try outstanding.persistToken("late-token") }
                #expect(throws: CancellationError.self) { try outstanding.persistPending(fixture.record, "late-token") }
                #expect(script.mutations.isEmpty)
                #expect(captured.stored.isEmpty)
            }
        case .unusable:
            switch point {
            case .beforeKeys:
                #expect(script.mutations == [.removeFile, .removeToken, .writeToken, .addToken, .writeFile])
            case .savePending:
                #expect(script.mutations == [.removeFile, .writeToken, .writeFile])
            case .writeDeviceToken:
                #expect(script.mutations == [.removeFile, .removeToken])
                #expect(captured.stored == ["new-device-token"])
            }
            #expect(outstanding != nil)
        case .stillRefused:
            #expect(login.step == .email)
            #expect(login.email == "joining@example.invalid")
            #expect(login.code.isEmpty)
            guard case .failure = login.message else { Issue.record("expected the failed-save notice"); return }
            #expect(script.mutations.isEmpty)
            #expect(captured.stored.isEmpty)
            #expect(script.snapshot.file == fixture.fileBytes)
            #expect(script.snapshot.legacyToken == Data([0xff]))
        }
    }

    @Test func firstReadAfterSaveWaitsFromReceiptEvenAcrossActivation() async throws {
        let fixture = try Fixture()
        let script = Script()
        let protectedData = ProtectedData(available: true)
        protectedData.storageIsAvailable = { script.snapshot.tokenReadError == nil }
        let login = try fixture.login(script.storage, protectedData: protectedData)
        let clock = EnrollFlowClock(fixture.clock)
        login.now = { clock.now }
        var keyReads = 0
        login.enrollmentPushSealPublicKey = { keyReads += 1; return EnrollFlowHarness.pushSealKeyHex }
        script.edit { $0.blockReadAfterFileWrite = true }
        EnrollFlowStub.script(fixture.host, [fixture.challenge, fixture.pending])
        EnrollFlowStub.holdNextReply(fixture.host, path: fixture.pending.path)
        let enrollment = Task { await login.enrollForTesting(accountJWT: fixture.jwt) }
        defer { enrollment.cancel(); EnrollFlowStub.releaseReply(fixture.host) }
        try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        clock.advance(seconds: 45)
        EnrollFlowStub.releaseReply(fixture.host)
        await enrollment.value

        let joined = try #require(login.joining)
        let expectedDue = clock.now.addingTimeInterval(60)
        #expect(joined.nextPollAt == expectedDue)
        #expect(login.approvalWaitIsGated)
        #expect(keyReads == 1, "initial enrollment reads its key rather than rotating it")
        #expect(joined.record.pushSealPublicKeyHex == EnrollFlowHarness.pushSealKeyHex)
        #expect(script.mutations == [.writeToken, .addToken, .writeFile])
        await login.sendCode()
        await login.runApprovalWait()
        #expect(EnrollFlowStub.sent(fixture.host).map(\.path) == [fixture.challenge.path, fixture.pending.path])

        clock.advance(seconds: 10)
        script.edit { $0.tokenReadError = nil }
        login.approvalStorageDidBecomeAvailable()
        #expect(login.joining === joined)
        #expect(joined.nextPollAt == expectedDue)
        var delays: [TimeInterval] = []
        login.sleep = { seconds in delays.append(seconds); throw CancellationError() }
        await login.runApprovalWait()
        #expect(delays == [50])
        #expect(EnrollFlowStub.sent(fixture.host).count == 2)

        clock.now = expectedDue
        let status = try Samples.case("joining: status while pending")
        EnrollFlowStub.script(fixture.host, [status])
        await login.runApprovalWait()
        #expect(EnrollFlowStub.sent(fixture.host).map(\.path) == [fixture.challenge.path, fixture.pending.path, status.path])
        #expect(delays == [50, 60])
    }

    @Test(arguments: [false, true])
    func blockedPollOrWithdrawalSendsNothingAndCollectsAfterUnlock(_ withdraw: Bool) async throws {
        let fixture = try Fixture()
        let script = Script(file: fixture.fileBytes, token: fixture.tokenBytes)
        let protectedData = ProtectedData(available: true)
        var completions: [Data] = []
        let login = try fixture.login(script.storage, protectedData: protectedData,
                                      complete: { completions.append($0) })
        let joined = try #require(login.joining)
        login.now = { fixture.record.nextPollAt }
        protectedData.available = false
        RefusedRead.lockedToken.block(script)
        let active = try Samples.case("joining: status after collect")
        let challenge = try Samples.case("joining: after approval: collect challenge")
        let collected = try Samples.case("joining: collect retried after installation")
        EnrollFlowStub.script(fixture.host, [active, challenge, collected])
        if withdraw { await joined.withdraw() } else { await login.runApprovalWait() }
        #expect(joined.notice == (withdraw ? .withdrawFailed : nil))
        #expect(login.approvalWaitIsGated)
        #expect(!joined.polls)
        #expect(joined.record == fixture.record)
        #expect(script.mutations.isEmpty)
        #expect(EnrollFlowStub.sent(fixture.host).isEmpty)
        #expect(completions.isEmpty)

        protectedData.available = true
        script.edit { $0.tokenReadError = nil }
        login.approvalStorageDidBecomeAvailable()
        #expect(login.joining === joined)
        #expect(joined.polls)
        #expect(EnrollFlowStub.sent(fixture.host).isEmpty)
        await login.runApprovalWait()
        #expect(EnrollFlowStub.sent(fixture.host).map(\.path) == [active.path, challenge.path, collected.path])
        #expect(EnrollFlowStub.sent(fixture.host).allSatisfy { $0.authorization == "Bearer \(fixture.reply.enrollmentToken)" })
        #expect(completions.map(AccountKeyProof.TestKeys.withoutCertificate) == [AccountKeyProof.TestKeys.withoutCertificate(collected.body)])
        #expect(joined.phase == .completed)
        #expect(script.mutations == [.writeFile, .removeFile, .removeToken])
    }

    @Test func pendingReplyForDifferentKeysFailsBeforeItIsSaved() async throws {
        let fixture = try Fixture()
        let script = Script()
        let login = try fixture.login(script.storage)
        let differentTarget = try Samples.case("48h: enroll")
        EnrollFlowStub.script(fixture.host, [fixture.challenge, fixture.pending.replying(with: differentTarget.body)])
        await login.enrollForTesting(accountJWT: fixture.jwt)
        #expect(EnrollFlowStub.sent(fixture.host).map(\.path) == [fixture.challenge.path, fixture.pending.path])
        #expect(login.step == .code(email: login.email))
        guard case .failure = login.message else { Issue.record("expected a pre-commit failure"); return }
        #expect(login.joining == nil)
        #expect(script.mutations.isEmpty)
    }

    enum WrongStatus: CaseIterable { case enrollmentID, target, account }

    @Test(arguments: WrongStatus.allCases)
    func mismatchedStatusNeverReplacesTheLastValidView(_ wrong: WrongStatus) async throws {
        let fixture = try Fixture()
        let script = Script(file: fixture.fileBytes, token: fixture.tokenBytes)
        let login = try fixture.login(script.storage)
        let clock = EnrollFlowClock(fixture.record.nextPollAt)
        login.now = { clock.now }
        let joining = try #require(login.joining)
        let active = try Samples.case("joining: status after collect")
        var object = active.object
        var view = try #require(object["enrollment"] as? [String: Any])
        switch wrong {
        case .enrollmentID: view["enrollment_id"] = "01K00000000000000000000E99"
        case .account: view["account"] = "01K00000000000000000000E99"
        case .target:
            let other = try Samples.case("48h: status after the wait")
            let otherView = try #require(other.object["enrollment"] as? [String: Any])
            for key in ["ed25519_pubkey_hex", "x25519_pubkey_hex", "device_id", "fingerprint"] {
                view[key] = try #require(otherView[key] as? String)
            }
        }
        let badView = try DeviceApprovalEnrollmentView(json: JSONSerialization.data(withJSONObject: view))
        #expect(badView.state == "active", "the mismatched reply would lead to collection if adopted")
        object["enrollment"] = view
        object["retry_after_s"] = 1
        let wrongStatus = active.replying(with: try JSONSerialization.data(withJSONObject: object))
        EnrollFlowStub.script(fixture.host, [wrongStatus])

        var delays: [TimeInterval] = []
        login.sleep = { seconds in delays.append(seconds); throw CancellationError() }
        await login.runApprovalWait()
        #expect(EnrollFlowStub.sent(fixture.host).map(\.path) == [active.path])
        #expect(joining.notice == .checkFailed)
        #expect(joining.phase == .waiting)
        #expect(joining.record.viewJSON == fixture.record.viewJSON)
        #expect(joining.view.stateVersion == fixture.reply.view.stateVersion)
        #expect(script.storage.load()?.record.viewJSON == fixture.record.viewJSON)
        #expect(script.snapshot.token == fixture.tokenBytes)
        #expect(script.mutations == [.writeFile], "only the deadline may change")
        #expect(delays == [60], "never take the delay from an unrelated view")

        let valid = try Samples.case("joining: status while pending")
        EnrollFlowStub.script(fixture.host, [valid])
        clock.advance(seconds: 60)
        await login.runApprovalWait()
        #expect(EnrollFlowStub.sent(fixture.host).map(\.path) == [active.path, valid.path])
        #expect(joining.notice == nil)
        #expect(joining.phase == .waiting)
        #expect(delays == [60, 60])
    }

    enum CollectOutcome: CaseIterable {
        case missing, inactive, cancelled, keyMismatch, retry, completionFailure
    }

    @Test(arguments: CollectOutcome.allCases)
    func collectOutcomesClearPauseOrScheduleWithoutSpinning(_ outcome: CollectOutcome) async throws {
        let fixture = try Fixture()
        let script = Script(file: fixture.fileBytes, token: fixture.tokenBytes)
        let active = try Samples.case("joining: status after collect")
        let challenge = try Samples.case("joining: after approval: collect challenge")
        let collected = try Samples.case("joining: collect retried after installation")
        let signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: fixture.device.ed25519Seed)
        let trust: AccountKeyTrust = outcome == .keyMismatch
            ? .recorded(RdvAccountSigningKeyPin(keyId: "0000000000000000", ed25519PublicKey: signingKey.publicKey))
            : .proof(.testing(.current))
        var completions: [Data] = []
        let login = try fixture.login(script.storage, trust: { trust }, complete: { body in
            completions.append(body)
            throw DeviceTokenStoreError.readbackFailed
        })
        let joining = try #require(login.joining)
        let clock = EnrollFlowClock(fixture.record.nextPollAt)
        login.now = { clock.now }
        var delays: [TimeInterval] = []
        login.sleep = { seconds in delays.append(seconds); throw CancellationError() }
        let reply: Samples.Case = switch outcome {
        case .missing: collected.replying(with: Data(#"{"error":"enrollment_not_found"}"#.utf8), status: 404)
        case .inactive: collected.replying(with: Data(#"{"error":"account_not_active"}"#.utf8), status: 403)
        case .cancelled: collected.replying(with: Data(#"{"error":"enrollment_cancelled"}"#.utf8), status: 409)
        case .retry: try Samples.case("joining: collect before installation")
        case .keyMismatch, .completionFailure: collected
        }
        EnrollFlowStub.script(fixture.host, [active, challenge, reply])
        await login.runApprovalWait()
        #expect(EnrollFlowStub.sent(fixture.host).map(\.path) == [active.path, challenge.path, collected.path])
        #expect(completions.map(AccountKeyProof.TestKeys.withoutCertificate) == (outcome == .completionFailure ? [AccountKeyProof.TestKeys.withoutCertificate(collected.body)] : []))
        switch outcome {
        case .missing, .inactive, .cancelled:
            #expect(joining.phase == .ended(outcome == .cancelled ? .cancelled : .unavailable))
            #expect(script.mutations == [.writeFile, .removeFile, .removeToken])
            #expect(script.storage.load() == nil)
            #expect(delays.isEmpty)
        case .keyMismatch:
            #expect(joining.phase == .keyMismatch)
            #expect(!joining.polls)
            #expect(script.storage.load()?.token == fixture.reply.enrollmentToken)
            clock.advance(seconds: 600)
            login.approvalStorageDidBecomeAvailable()
            await login.runApprovalWait()
            #expect(EnrollFlowStub.sent(fixture.host).count == 3)
            #expect(delays.isEmpty)
        case .retry, .completionFailure:
            #expect(joining.phase == .approved && joining.polls)
            #expect(script.storage.load()?.token == fixture.reply.enrollmentToken)
            #expect(delays == [60])
            #expect(joining.nextPollAt == clock.now.addingTimeInterval(60))
            if outcome == .completionFailure {
                guard case .couldNotFinish = joining.notice else { Issue.record("expected a completion failure"); return }
            }
        }
    }

    enum SuspendedCall: CaseIterable { case status, challenge, collect }

    @Test(arguments: SuspendedCall.allCases, [false, true])
    func aLateReplyCannotActOnADeletedOrReplacedPair(_ suspended: SuspendedCall, _ replaced: Bool) async throws {
        let fixture = try Fixture()
        let script = Script(file: fixture.fileBytes, token: fixture.tokenBytes)
        let login = try fixture.login(script.storage, complete: { _ in Issue.record("a stale task completed") })
        login.now = { fixture.record.nextPollAt }
        login.sleep = { _ in throw CancellationError() }
        let joining = try #require(login.joining)
        let status = try Samples.case("joining: status after collect")
        let challenge = try Samples.case("joining: after approval: collect challenge")
        let collected = try Samples.case("joining: collect retried after installation")
        let replies: [Samples.Case] = switch suspended {
        case .status: [status]
        case .challenge: [status, challenge]
        case .collect: [status, challenge, collected]
        }
        let held = try #require(replies.last)
        EnrollFlowStub.script(fixture.host, replies)
        EnrollFlowStub.holdNextReply(fixture.host, path: held.path)
        let polling = Task { await login.runApprovalWait() }
        defer { polling.cancel(); EnrollFlowStub.releaseReply(fixture.host) }
        try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        let before = joining.record
        let phase = joining.phase
        let mutations = script.mutations

        let otherBytes: Data? = if replaced {
            try replacementFile(from: fixture)
        } else { nil }
        script.edit { $0.file = otherBytes; $0.token = replaced ? Fixture.oldToken : nil }
        EnrollFlowStub.releaseReply(fixture.host)
        await polling.value
        #expect(joining.record == before)
        #expect(joining.phase == phase)
        #expect(script.mutations == mutations)
        #expect(script.snapshot.file == otherBytes)
        #expect(script.snapshot.token == (replaced ? Fixture.oldToken : nil))
        #expect(EnrollFlowStub.sent(fixture.host).map(\.path) == replies.map(\.path))
        #expect(EnrollFlowStub.unscripted(fixture.host).isEmpty)
    }

    private func replacementFile(from fixture: Fixture) throws -> Data {
        let differentID = "01K00000000000000000000E99"
        var record = fixture.record
        record.enrollmentID = differentID
        record.viewJSON = record.viewJSON.replacingOccurrences(of: fixture.record.enrollmentID, with: differentID)
        return try JSONEncoder().encode(record)
    }

    @Test func aFailedFirstDeleteLeavesTheOldFileAndTokenUntouched() async throws {
        let fixture = try Fixture()
        let oldFile = try #require(try BadFile.enrollmentID.bytes(for: fixture.record))
        let script = Script()

        let login = try fixture.login(script.storage)
        // The predecessor appears after launch, so only the fresh save's
        // preflight can see it. Its view disagrees with its stored ID.
        script.edit {
            $0.file = oldFile
            $0.token = Fixture.oldToken
            $0.failFileDelete = true
        }
        try await enroll(fixture, login: login)

        #expect(script.mutations == [.removeFile], "do not write or attempt another delete")
        #expect(script.snapshot.file == oldFile)
        #expect(script.snapshot.token == Fixture.oldToken)
        try await expectNoRestoredPoll(fixture, script: script)
    }

    enum FailedWrite: CaseIterable {
        case token, readback, file

        fileprivate var operations: [Script.Event] {
            switch self {
            case .token, .readback: [.removeFile, .writeToken]
            case .file: [.removeFile, .writeToken, .writeFile]
            }
        }
    }

    @Test(arguments: FailedWrite.allCases)
    func aFailureAfterPredecessorRemovalLeavesNoPollablePair(_ failure: FailedWrite) async throws {
        let fixture = try Fixture()
        let oldFile = try #require(try BadFile.enrollmentID.bytes(for: fixture.record))
        let script = Script()
        let login = try fixture.login(script.storage)
        script.edit {
            $0.file = oldFile
            $0.token = Fixture.oldToken
            $0.failedWrite = failure
        }
        try await enroll(fixture, login: login)

        #expect(script.mutations == failure.operations)
        #expect(script.snapshot.file == nil)
        #expect(script.snapshot.token == (failure == .token ? Fixture.oldToken : fixture.tokenBytes))
        try await expectNoRestoredPoll(fixture, script: script)
        #expect(script.snapshot.token == nil, "restore removes the lone token")
    }

    @Test(arguments: [false, true])
    func aFreshSaveCannotReplaceAnIndeterminatePair(_ mixed: Bool) throws {
        let fixture = try Fixture()
        let bytes = mixed ? try BadFile.malformed.bytes(for: fixture.record) : fixture.fileBytes
        let script = Script(file: bytes, token: Fixture.oldToken)
        RefusedRead.lockedToken.block(script)
        #expect(throws: PendingEnrollmentStorage.SaveRefusal.temporarilyUnreadable) {
            try script.storage.save(fixture.record, token: fixture.reply.enrollmentToken)
        }
        #expect(script.mutations.isEmpty)
        #expect(script.snapshot.file == bytes)
        #expect(script.snapshot.token == Fixture.oldToken)
    }

    @Test func aFreshSaveCannotReplaceAResumableWaitButAnUpdateCanSaveItsPollTime() throws {
        let fixture = try Fixture()
        let script = Script(file: fixture.fileBytes, token: fixture.tokenBytes)
        var update = fixture.record
        update.nextPollAtMS += 2_000
        #expect(throws: PendingEnrollmentStorage.SaveRefusal.resumableRequest) {
            try script.storage.save(update, token: "new-token")
        }
        #expect(script.mutations.isEmpty)
        try script.storage.update(update)
        #expect(script.mutations == [.writeFile])
        let saved = try #require(script.storage.load())
        #expect(saved.record == update)
        #expect(saved.token == fixture.reply.enrollmentToken)
    }

    @Test func aV1FileOmitsAnUnknownAccountAndNeverContainsTheToken() throws {
        let fixture = try Fixture()
        let script = Script(file: try BadFile.malformed.bytes(for: fixture.record), token: Fixture.oldToken)
        try script.storage.save(fixture.record, token: fixture.reply.enrollmentToken)
        #expect(script.mutations == [.removeFile, .writeToken, .writeFile])
        let bytes = try #require(script.snapshot.file)
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(json["version"] as? Int == 1)
        #expect(json["expectedAccountID"] == nil)
        let text = String(decoding: bytes, as: UTF8.self)
        for segment in fixture.reply.enrollmentToken.split(separator: ".") {
            #expect(!text.contains(segment))
        }
        let saved = try #require(script.storage.load())
        #expect(saved.record.expectedAccountID == nil)
        #expect(saved.token == fixture.reply.enrollmentToken)

        let accountID = fixture.reply.view.account.rawValue
        var withAccount = saved.record
        withAccount.expectedAccountID = accountID
        try script.storage.update(withAccount)
        #expect(script.storage.load()?.record.expectedAccountID == accountID)
    }

    private func enroll(_ fixture: Fixture, login: LoginModel) async throws {
        EnrollFlowStub.script(fixture.host, [fixture.challenge, fixture.pending])
        await login.enrollForTesting(accountJWT: Samples.accountJWT(try Samples.account(of: fixture.challenge)))
        #expect(EnrollFlowStub.sent(fixture.host).map(\.path) == [fixture.challenge.path, fixture.pending.path])
        #expect(EnrollFlowStub.unscripted(fixture.host).isEmpty)
        #expect(login.joining == nil)
        #expect(login.step == .code(email: login.email))
        guard case .failure = login.message else {
            Issue.record("a failed pending save must report the enrollment failure")
            return
        }
    }

    private func expectNoRestoredPoll(_ fixture: Fixture, script: Script) async throws {
        let host = EnrollFlowStub.newHost()
        let login = try fixture.login(script.storage, host: host)
        login.now = { fixture.record.nextPollAt }
        login.sleep = { _ in throw CancellationError() }
        #expect(login.step == .email)
        #expect(login.joining == nil)
        await login.runApprovalWait()
        #expect(EnrollFlowStub.sent(host).isEmpty)
    }

    @Test func aResumedWaitCollectsWithTheSavedToken() async throws {
        let fixture = try Fixture()
        let script = Script(file: fixture.fileBytes, token: fixture.tokenBytes)
        guard case let .resumable(record, _) = script.storage.restore() else {
            Issue.record("a readable pair should resume")
            return
        }
        let host = fixture.host
        let active = try Samples.case("joining: status after collect")
        let challenge = try Samples.case("joining: after approval: collect challenge")
        let collected = try Samples.case("joining: collect retried after installation")
        EnrollFlowStub.script(host, [active, challenge, collected])
        let calls = JoiningEnrollmentCalls(transport: try fixture.client(host: host),
                                           keyStore: try fixture.device.keyStore())
        var completions: [Data] = []
        let model = try JoiningApprovalModel(record: record, storage: script.storage, calls: calls,
                                             now: { record.nextPollAt }, trust: { .proof(.testing(.current)) },
                                             complete: { completions.append($0) })
        await model.poll()
        let sent = EnrollFlowStub.sent(host)
        #expect(sent.map(\.path) == [active.path, challenge.path, collected.path])
        #expect(sent.allSatisfy { $0.authorization == "Bearer \(fixture.reply.enrollmentToken)" })
        #expect(completions.map(AccountKeyProof.TestKeys.withoutCertificate) == [AccountKeyProof.TestKeys.withoutCertificate(collected.body)])
        #expect(model.phase == .completed)
        #expect(script.mutations == [.writeFile, .removeFile, .removeToken])
    }
}

private struct Fixture {
    typealias Samples = EnrollFlowSamples

    static let oldToken = Data("old-enrollment-token".utf8)
    let host = EnrollFlowStub.newHost()
    let challenge: Samples.Case
    let pending: Samples.Case
    let device: Samples.Device
    let clock: Date
    let reply: PendingEnrollmentReply
    let record: PendingEnrollment
    let fileBytes: Data
    var tokenBytes: Data { Data(reply.enrollmentToken.utf8) }
    var jwt: String { Samples.accountJWT(reply.view.account.rawValue) }

    init() throws {
        challenge = try Samples.case("joining: enroll challenge")
        pending = try Samples.case("joining: enroll")
        device = try Samples.device("joining")
        clock = try Samples.clock()
        reply = try PendingEnrollmentReply.decode(pending.body)
        record = try PendingEnrollment(reply: reply,
            keys: .init(x25519PublicHex: device.x25519PublicHex, ed25519PublicHex: device.ed25519PublicHex,
                        pushSealPublicHex: EnrollFlowHarness.pushSealKeyHex), now: clock)
        fileBytes = try JSONEncoder().encode(record)
    }

    func client(host: String) throws -> AccountClient {
        var client = try EnrollFlowHarness.client(host: host, device: device)
        client.deletionGate = AccountDeletionGate(defaults: UnlatchedDefaults())
        client.installedDeviceBearer = { nil }
        client.pinnedAccountID = { "" }
        return client
    }

    @MainActor
    func login(_ storage: PendingEnrollmentStorage, host: String? = nil,
               protectedData: ProtectedData = ProtectedData(available: true),
               trust: @escaping () -> AccountKeyTrust = { .proof(.testing(.current)) },
               complete: @escaping (Data) async throws -> Void = { _ in Issue.record("unexpected approval collection") }) throws -> LoginModel {
        let login = LoginModel(client: try client(host: host ?? self.host), pendingStorage: storage,
                                protectedDataAvailable: { protectedData.available && protectedData.storageIsAvailable() },
                               approvalTrust: trust, approvalCompletion: complete)
        login.now = { clock }
        login.deviceName = device.name
        login.enrollmentPushSealPublicKey = { EnrollFlowHarness.pushSealKeyHex }
        login.persistDeviceToken = { _ in Issue.record("a pending reply has no device token") }
        return login
    }
}

@MainActor
private final class ProtectedData {
    var available: Bool
    var storageIsAvailable: () -> Bool = { true }
    init(available: Bool) { self.available = available }
}

private final class UnlatchedDefaults: UserDefaults {
    override func bool(forKey defaultName: String) -> Bool { false }
    override func stringArray(forKey defaultName: String) -> [String]? { nil }
}

private final class Script: KeychainCalls, @unchecked Sendable {
    enum Event: Equatable {
        case readFile, readToken, writeFile, writeToken, addToken, removeFile, removeToken
    }

    struct State {
        var file: Data?
        var token: Data?
        var legacyToken: Data?
        var migrated = true
        var fileReadError: CocoaError.Code?
        var tokenReadError: OSStatus?
        var failFileDelete = false
        var failedWrite: PendingEnrollmentLifecycleTests.FailedWrite?
        var badReadbackPending = false
        var blockReadAfterFileWrite = false
        var events: [Event] = []
    }

    private let lock = NSLock()
    private var state: State

    init(file: Data? = nil, token: Data? = nil) {
        state = State(file: file, token: token)
    }

    var snapshot: State { lock.withLock { state } }
    var events: [Event] { snapshot.events }
    var mutations: [Event] { events.filter { $0 != .readFile && $0 != .readToken } }

    func edit(_ body: (inout State) -> Void) {
        lock.withLock { body(&state) }
    }

    var storage: PendingEnrollmentStorage {
        let access = PendingEnrollmentFile.Access(read: { _ in try self.readFile() },
            write: { _, bytes in try self.writeFile(bytes) }, remove: { _ in try self.removeFile() })
        return PendingEnrollmentStorage(
            file: .init(url: URL(fileURLWithPath: "/scripted-pending-enrollment.json"), access: access),
            tokens: .init(account: "scripted-enrollment-token", keychain: .init(calls: self)))
    }

    private func readFile() throws -> Data {
        try lock.withLock {
            state.events.append(.readFile)
            if let error = state.fileReadError { throw CocoaError(error) }
            guard let file = state.file else { throw CocoaError(.fileReadNoSuchFile) }
            return file
        }
    }

    private func writeFile(_ bytes: Data) throws {
        try lock.withLock {
            state.events.append(.writeFile)
            if state.failedWrite == .file { throw CocoaError(.fileWriteNoPermission) }
            state.file = bytes
            if state.blockReadAfterFileWrite {
                state.tokenReadError = errSecInteractionNotAllowed
                state.blockReadAfterFileWrite = false
            }
        }
    }

    private func removeFile() throws {
        try lock.withLock {
            state.events.append(.removeFile)
            if state.failFileDelete { throw CocoaError(.fileWriteNoPermission) }
            guard state.file != nil else { throw CocoaError(.fileNoSuchFile) }
            state.file = nil
        }
    }

    func copyData(_ query: [String: Any]) -> (status: OSStatus, data: Data?) {
        lock.withLock {
            if query[kSecAttrService as String] as? String == AppPrivateKeychain.markerService {
                return state.migrated ? (errSecSuccess, Data([1])) : (errSecItemNotFound, nil)
            }
            guard query[kSecAttrAccessGroup as String] as? String == AppPrivateKeychain.group else {
                return state.legacyToken.map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
            }
            state.events.append(.readToken)
            if let error = state.tokenReadError { return (error, nil) }
            if state.badReadbackPending {
                state.badReadbackPending = false
                return (errSecSuccess, Data("different readback".utf8))
            }
            return state.token.map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
        }
    }

    func copyAccounts(_ query: [String: Any]) -> (status: OSStatus, accounts: [String]) {
        (errSecItemNotFound, [])
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        writeToken(attributes, adding: true)
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        writeToken(changes, adding: false)
    }

    private func writeToken(_ attributes: [String: Any], adding: Bool) -> OSStatus {
        lock.withLock {
            state.events.append(adding ? .addToken : .writeToken)
            if state.failedWrite == .token { return errSecInteractionNotAllowed }
            if !adding, state.token == nil { return errSecItemNotFound }
            guard let bytes = attributes[kSecValueData as String] as? Data else { return errSecParam }
            state.token = bytes
            state.badReadbackPending = state.failedWrite == .readback
            return errSecSuccess
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
            state.events.append(.removeToken)
            if query[kSecAttrAccessGroup as String] as? String == AppPrivateKeychain.group {
                state.token = nil
            } else {
                state.legacyToken = nil
            }
            return errSecSuccess
        }
    }
}
