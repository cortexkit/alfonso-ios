import Foundation
import Security
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct AccountExpectationTests {
    private typealias Samples = EnrollFlowSamples
    private static let other = "01K00000000000000000000E05"
    private static let unverifiable = "account_unverifiable"
    nonisolated private static let malformedIDs = ["short", "01kxjjhk4v6db42w1yan2xd9qn", "81KXJJHK4V6DB42W1YAN2XD9QN",
        " 01KXJJHK4V6DB42W1YAN2XD9QN "] + ["I", "L", "O", "U"].map { "01KXJJHK4V6DB42W1YAN2XD9Q\($0)" }

    /// The account service's answers that trying again never changes: the
    /// phone's key is still in another account, or the account is full. The
    /// person hears what helps.
    @Test(arguments: [
        ("enrolled_elsewhere", "This phone still belongs to another account. Remove it there first."),
        ("enroll_limit", "Your account has no room for another device. Remove one you don’t use, then sign in again."),
    ])
    func aFinalRefusalSaysWhatToDo(_ code: String, _ sentence: String) {
        let refusal = EnrollmentError.refused(code: code, message: "", httpStatus: 409)
        #expect(EnrollmentFailureNotice(refusal, while: .enroll).firstUseSentence == sentence)
    }

    /// The answers after which the same request can go out again later, or
    /// once the person has answered another device's request.
    @Test func aRequestThatComesTooEarlySaysWhenOrWhatHelps() throws {
        let now = try Date("2026-12-25T21:45:37Z", strategy: .iso8601)
        let clock = DeviceApprovalClock(now: now, locale: Locale(identifier: "en_GB"), timeZone: try #require(TimeZone(identifier: "UTC")))
        func says(_ code: String, _ seconds: TimeInterval?) -> String {
            EnrollmentError.notYetSentence(code, until: seconds.map { now.addingTimeInterval($0) }, clock: clock)
        }
        #expect(says("enrollment_cooldown", 65_933)
                == "The last request from this phone was cancelled. You can ask again on Saturday at 16:05.")
        #expect(says("enrollment_cooldown", nil) == "The last request from this phone was cancelled. You can ask again in a day.")
        #expect(says("pending_limit", 60)
                == "Too many devices are already waiting for your approval. Answer one of them on another device, then try again.")
        #expect(says("rate_limited", 600) == "Too many tries just now. Try again at 21:56.")
        #expect(says("rate_limited", nil) == "Too many tries just now. Try again in a few minutes.")
        let refusal = EnrollmentError.notYet(code: "pending_limit", until: nil)
        #expect(EnrollmentFailureNotice(refusal, while: .enroll).firstUseSentence == says("pending_limit", nil))
    }

    /// As the service answers a phone whose last request was withdrawn.
    @Test func aPauseAfterAWithdrawnRequestIsReadFromTheAnswer() async throws {
        let fixture = try Fixture()
        let refused = try Samples.case("off: enroll").replying(
            with: Data(#"{"error":"enrollment_cooldown","retry_after_s":65933}"#.utf8), status: 429)
        let login = fixture.login()
        await fixture.email(login, following: [fixture.challenge, refused])
        guard case let .failure(notice) = login.message else {
            Issue.record("Expected a failure notice")
            return
        }
        #expect(notice.firstUseSentence.hasPrefix("The last request from this phone was cancelled. You can ask again "))
        #expect(!notice.firstUseSentence.contains("in a day"))
    }

    @Test(arguments: malformedIDs) func malformedLoginClaimNeverReachesPreflightOrRotation(_ account: String) async throws {
        let fixture = try Fixture()
        fixture.setPin(Self.other)
        AccountClient.forgetAccountPin(preferences: fixture.preferences)
        let before = fixture.settingsWrites
        let login = fixture.login()
        login.rotatesPushSealingKeyOnEnrollment = true
        login.preflightBeforeEnroll = true
        await fixture.email(login, jwt: Samples.accountJWT(account))
        expectEmailFailure(login, Self.unverifiable)
        #expect(fixture.sentPaths == ["/v1/login/email/start", "/v1/login/verify"])
        #expect(try fixture.keys.storedPublicKeyHexes().isEmpty)
        #expect(fixture.settingsWrites == before)
        #expect(fixture.pin.isEmpty)
    }

    @Test(arguments: ["null", "7", "[]", "{}", "false", "different"], [false, true])
    func suppliedAccountClaimMustBeACanonicalStringMatchingSub(_ value: String, inJWT: Bool) async throws {
        let fixture = try Fixture()
        let claim = value == "different" ? "\"\(Self.other)\"" : value
        let jwt = Self.jwt(sub: fixture.account, claim: inJWT ? claim : nil)
        let replyClaim = inJWT ? "" : ",\"account_id\":\(claim)"
        let verify = Samples.Case.emailVerify(jwt: jwt).replying(with: Data(
            "{\"status\":\"complete\",\"account_jwt\":\"\(jwt)\",\"signin_context\":\"context\"\(replyClaim)}".utf8))
        let login = fixture.login()
        await fixture.email(login, jwt: jwt, verify: verify)
        expectEmailFailure(login, Self.unverifiable)
        #expect(fixture.sentPaths == ["/v1/login/email/start", "/v1/login/verify"])
        #expect(fixture.settingsWrites == 0)
    }

    enum EarlyRefusal: String, CaseIterable {
        case different, corruptData, wrongType, locked, malformedPin
    }

    @Test(arguments: EarlyRefusal.allCases, [false, true])
    func aRefusedAccountDoesNotStartEnrollment(_ refusal: EarlyRefusal, preflight: Bool) async throws {
        let fixture = try Fixture()
        switch refusal {
        case .different: fixture.setPin(Self.other)
        case .corruptData: fixture.defaults.set(Data(#"{"accountULID":3}"#.utf8), forKey: FedSettings.defaultsKey)
        case .wrongType: fixture.defaults.set("not a data value", forKey: FedSettings.defaultsKey)
        case .locked:
            fixture.setPin(fixture.account)
            fixture.unlocked = false
        case .malformedPin: fixture.setPin(" \(fixture.account)")
        }
        let before = fixture.settingsWrites
        let login = fixture.login()
        login.rotatesPushSealingKeyOnEnrollment = true
        login.preflightBeforeEnroll = preflight
        await fixture.email(login)
        let diagnostic = switch refusal {
        case .different: "account_mismatch"
        case .malformedPin: "account_pin_malformed"
        default: "account_settings_unreadable"
        }
        expectEmailFailure(login, diagnostic)
        #expect(fixture.sentPaths == (refusal == .different ? ["/v1/login/email/start", "/v1/login/verify"] : []))
        #expect(try fixture.keys.storedPublicKeyHexes().isEmpty)
        #expect(fixture.settingsWrites == before)
    }

    @Test(arguments: [false, true], [false, true])
    func finalDirectTokenMustConfirmTheEmailAccount(_ pinned: Bool, opaque: Bool) async throws {
        let fixture = try Fixture()
        if pinned { fixture.setPin(fixture.account) }
        let before = fixture.settingsWrites
        let login = fixture.login()
        login.rotatesPushSealingKeyOnEnrollment = true
        let seedKeys = try fixture.prepareRotation()
        let beforeKeys = try fixture.keys.publicKeyHex()
        let final = try fixture.directReply(account: opaque ? nil : Self.other)
        await fixture.email(login, following: [fixture.challenge, final])
        expectEmailFailure(login, pinned && !opaque ? "account_mismatch" : Self.unverifiable)
        #expect(fixture.sentPaths.suffix(2) == [fixture.challenge.path, final.path])
        try fixture.expectNoCommit(keys: seedKeys, publishedKey: beforeKeys, settingsWrites: before)
        #expect(fixture.storage.load() == nil)
    }

    @Test(arguments: malformedIDs) func malformedFinalTokenCannotBecomeTheAccountPin(_ account: String) async throws {
        let fixture = try Fixture()
        let login = fixture.login()
        await fixture.email(login, following: [fixture.challenge, try fixture.directReply(account: account)])
        expectEmailFailure(login, Self.unverifiable)
        #expect(fixture.captured.stored.isEmpty)
        #expect(fixture.settingsWrites == 0)
    }

    @Test func missingAccountClaimIsAllowedAndAnEmptyPinBecomesPinned() async throws {
        let fixture = try Fixture()
        fixture.setPin("")
        let login = fixture.login()
        await fixture.email(login, jwt: Self.jwt(sub: fixture.account, claim: nil),
                            following: [fixture.challenge, try fixture.directReply(account: fixture.account)])
        #expect(login.step == .done)
        #expect(fixture.pin == fixture.account)
        #expect(fixture.captured.stored.count == 1)
        #expect(fixture.credentialChanges == 1)
        #expect(fixture.completions == 1)
    }

    @Test(arguments: [false, true], [false, true])
    func finalCollectedTokenMustConfirmTheEmailAccount(_ pinned: Bool, opaque: Bool) async throws {
        let fixture = try Fixture()
        if pinned { fixture.setPin(fixture.account) }
        let before = fixture.settingsWrites
        let seedKeys = try fixture.prepareRotation()
        let beforeKey = try fixture.keys.publicKeyHex()
        let login = fixture.login()
        login.rotatesPushSealingKeyOnEnrollment = true
        await fixture.email(login, following: [fixture.challenge, fixture.pending])
        let wait = try #require(login.joining)
        let saved = try #require(fixture.storage.load())
        #expect(saved.record.expectedAccountID == fixture.account)
        fixture.clock.advance(seconds: 60)
        let replies = try fixture.collectReplies(finalAccount: opaque ? nil : Self.other)
        EnrollFlowStub.script(fixture.host, replies)
        await wait.poll()
        try expectCollectFailure(wait, fixture: fixture, token: saved.token,
                                 pinned && !opaque ? "account_mismatch" : Self.unverifiable)
        #expect(login.step == .waitingForApproval)
        #expect(fixture.sentPaths.suffix(3) == replies.map(\.path))
        try fixture.expectNoCommit(keys: seedKeys, publishedKey: beforeKey, settingsWrites: before)
    }

    enum RestoredExpectation: String, CaseIterable { case expected, legacyPinned, legacyUnpinned }
    enum FinalAccount: String, CaseIterable { case matching, different, malformed, opaque }

    @Test(arguments: RestoredExpectation.allCases, FinalAccount.allCases)
    func coldRestoredWaitUsesItsExpectedAccountOrTheLegacyRequirement(_ expectation: RestoredExpectation,
                                                                       final: FinalAccount) async throws {
        let fixture = try Fixture()
        if expectation == .legacyPinned { fixture.setPin(fixture.account) }
        let seedKeys = try fixture.prepareRotation()
        let beforeKey = try fixture.keys.publicKeyHex()
        let finalAccount: String? = switch final {
        case .matching: fixture.account
        case .different: Self.other
        case .malformed: fixture.account.lowercased().replacingOccurrences(of: "k", with: "l")
        case .opaque: nil
        }
        let before = fixture.settingsWrites
        let (record, token) = try fixture.makeRecord(expected: expectation == .expected ? fixture.account : nil,
                                                      pushKey: seedKeys.last)
        try fixture.storage.save(record, token: token)
        let login = fixture.login()
        let wait = try #require(login.joining)
        fixture.clock.advance(seconds: 60)
        let replies = try fixture.collectReplies(finalAccount: finalAccount)
        EnrollFlowStub.script(fixture.host, replies)
        await wait.poll()
        #expect(fixture.sentPaths == replies.map(\.path))
        if final == .matching || (expectation == .legacyUnpinned && final == .different) {
            #expect(login.step == .done)
            #expect(wait.phase == .completed)
            #expect(fixture.pin == finalAccount)
            #expect(fixture.captured.stored.count == 1)
            #expect(fixture.credentialChanges == 1)
            #expect(fixture.completions == 1)
            #expect(fixture.storage.load() == nil)
            #expect(try fixture.keys.publicKeyHex() == seedKeys.last)
            #expect(try fixture.keys.storedPublicKeyHexes() == seedKeys)
        } else {
            try expectCollectFailure(wait, fixture: fixture, token: token,
                                     expectation == .legacyPinned && final == .different ? "account_mismatch" : Self.unverifiable)
            #expect(login.step == .waitingForApproval)
            try fixture.expectNoCommit(keys: seedKeys, publishedKey: beforeKey, settingsWrites: before)
        }
    }

    @Test func aFreshPendingViewForADifferentAccountIsNotSaved() async throws {
        let fixture = try Fixture()
        var body = fixture.pending.object
        var view = try #require(body["enrollment"] as? [String: Any])
        view["account"] = Self.other
        body["enrollment"] = view
        let reply = fixture.pending.replying(with: try JSONSerialization.data(withJSONObject: body))
        let login = fixture.login()
        await fixture.email(login, following: [fixture.challenge, reply])
        expectEmailFailure(login, Self.unverifiable)
        #expect(fixture.sentPaths.suffix(2) == [fixture.challenge.path, fixture.pending.path])
        #expect(fixture.storage.load() == nil)
        #expect(fixture.storage.tokens.load() == nil)
        #expect(fixture.settingsWrites == 0)
    }

    @Test func losingProtectedDataBeforeThePendingReplyPreventsEitherHalfBeingWritten() async throws {
        let fixture = try Fixture()
        let login = fixture.login()
        EnrollFlowStub.holdNextReply(fixture.host, path: fixture.pending.path)
        let attempt = Task { await fixture.email(login, following: [fixture.challenge, fixture.pending]) }
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        fixture.unlocked = false
        EnrollFlowStub.releaseReply(fixture.host)
        await attempt.value
        expectEmailFailure(login, "account_settings_unreadable")
        #expect(login.joining == nil)
        #expect(fixture.sentPaths.suffix(2) == [fixture.challenge.path, fixture.pending.path])
        #expect(fixture.file.writes == 0)
        #expect(fixture.keychain.log.allSatisfy { $0.operation == .read })
        #expect(fixture.settingsWrites == 0)
        #expect(fixture.captured.stored.isEmpty)
    }

    @Test(arguments: [false, true]) func onlyABoundRestoredViewIsClearedForItsAccount(_ hasExpectation: Bool) throws {
        let fixture = try Fixture()
        let (record, token) = try fixture.makeRecord(expected: hasExpectation ? Self.other : nil)
        try fixture.storage.save(record, token: token)
        let login = fixture.login()
        #expect(login.step == (hasExpectation ? .email : .waitingForApproval))
        #expect((fixture.storage.load() == nil) == hasExpectation)
        #expect((fixture.storage.tokens.load() == nil) == hasExpectation)
        #expect(fixture.sentPaths.isEmpty)
    }

    @Test func aRestoredWaitCollectsOnlyAfterItsFirstReadableAccountObservation() async throws {
        let fixture = try Fixture()
        let (record, token) = try fixture.makeRecord(expected: fixture.account)
        try fixture.storage.save(record, token: token)
        fixture.unlocked = false
        let login = fixture.login()
        let wait = try #require(login.joining)
        fixture.clock.advance(seconds: 60)
        let replies = try fixture.collectReplies(finalAccount: fixture.account)
        EnrollFlowStub.script(fixture.host, replies)
        await wait.poll()
        #expect(fixture.sentPaths.isEmpty)
        #expect(fixture.captured.stored.isEmpty)
        #expect(fixture.completions == 0)
        #expect(fixture.storage.load()?.token == token)

        fixture.setPin(fixture.account)
        fixture.unlocked = true
        login.approvalStorageDidBecomeAvailable()
        fixture.clock.advance(seconds: 60)
        await wait.poll()
        #expect(fixture.sentPaths == replies.map(\.path))
        #expect(fixture.captured.stored.count == 1)
        #expect(login.step == .done)
    }

    @Test(arguments: [false, true]) func aRestoredWaitDoesNotRetakeItsBaselineDuringCollect(_ reopen: Bool) async throws {
        let fixture = try Fixture()
        let (record, token) = try fixture.makeRecord(expected: fixture.account)
        try fixture.storage.save(record, token: token)
        let login = fixture.login()
        let wait = try #require(login.joining)
        let replies = try fixture.collectReplies(finalAccount: fixture.account)
        let collect = try #require(replies.last)
        EnrollFlowStub.script(fixture.host, replies)
        EnrollFlowStub.holdNextReply(fixture.host, path: collect.path)
        fixture.clock.advance(seconds: 60)
        let poll = Task { await wait.poll() }
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        fixture.setPin(fixture.account)
        let before = fixture.settingsWrites
        if reopen {
            #expect(!login.cancelSignIn())
            fixture.setTokenReadBlocked(true)
            #expect(!wait.ownsSavedRequest())
            #expect(login.approvalWaitIsGated)
            fixture.setTokenReadBlocked(false)
            login.approvalStorageDidBecomeAvailable()
            #expect(login.joining === wait)
            #expect(!login.approvalWaitIsGated)
        }
        EnrollFlowStub.releaseReply(fixture.host)
        await poll.value
        try expectCollectFailure(wait, fixture: fixture, token: token, "account_changed")
        #expect(login.step == .waitingForApproval)
        #expect(fixture.settingsWrites == before)
        #expect(fixture.credentialChanges == 0)
        #expect(fixture.completions == 0)
    }

    enum Interruption: String, CaseIterable { case setPin, clearPin, changePin, deletionGeneration, dismiss }

    @Test(arguments: Interruption.allCases, [false, true])
    func interruptedKeyReadDoesNotReachTheChallenge(_ interruption: Interruption, preflight: Bool) async throws {
        let fixture = try Fixture()
        let keys = try fixture.device.keyStore()
        let read = KeyRead()
        fixture.client.deviceKeyStore = SuspendedKeys(keys: keys, read: read)
        fixture.seedPin(for: interruption)
        let login = fixture.login()
        login.preflightBeforeEnroll = preflight
        login.rotatesPushSealingKeyOnEnrollment = true
        let attempt = Task { await fixture.email(login) }
        defer { read.release() }
        try await PairingReferenceTestsHelpers.wait { read.isSuspended }
        let slots = try fixture.keys.storedPublicKeyHexes()
        #expect(slots.count == (preflight ? 0 : 2))
        fixture.interrupt(login, with: interruption)
        let before = fixture.settingsWrites
        read.release()
        await attempt.value
        if interruption == .dismiss { #expect(login.step == .email) }
        else { expectEmailFailure(login, "account_changed") }
        #expect(login.preflightPackage == nil)
        #expect(fixture.sentPaths == ["/v1/login/email/start", "/v1/login/verify"])
        #expect(fixture.settingsWrites == before)
        #expect(fixture.captured.stored.isEmpty)
        #expect(try fixture.keys.storedPublicKeyHexes() == slots)
    }

    @Test(arguments: Interruption.allCases, [false, true])
    func interruptionDuringEnrollmentKeepsTheKeysButPreventsPersistence(_ interruption: Interruption,
                                                                         challengeOutstanding: Bool) async throws {
        let fixture = try Fixture()
        fixture.seedPin(for: interruption)
        let login = fixture.login()
        login.rotatesPushSealingKeyOnEnrollment = true
        let final = try fixture.directReply(account: fixture.account)
        let path = challengeOutstanding ? fixture.challenge.path : final.path
        EnrollFlowStub.holdNextReply(fixture.host, path: path)
        let attempt = Task { await fixture.email(login, following: [fixture.challenge, final]) }
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        let slots = try fixture.keys.storedPublicKeyHexes()
        #expect(slots.count == 2)
        let publishedKey = try fixture.keys.publicKeyHex()
        fixture.interrupt(login, with: interruption)
        let before = fixture.settingsWrites
        EnrollFlowStub.releaseReply(fixture.host)
        await attempt.value
        if interruption == .dismiss { #expect(login.step == .email) }
        else { expectEmailFailure(login, "account_changed") }
        #expect(fixture.sentPaths.last == path)
        #expect(fixture.storage.load() == nil)
        try fixture.expectNoCommit(keys: slots, publishedKey: publishedKey, settingsWrites: before)
    }

    @Test func aPinChangedDuringEmailVerificationCannotAuthorizeTheOldAttempt() async throws {
        let fixture = try Fixture()
        fixture.setPin(Self.other)
        let login = fixture.login()
        login.rotatesPushSealingKeyOnEnrollment = true
        EnrollFlowStub.holdNextReply(fixture.host, path: "/v1/login/verify")
        let attempt = Task { await fixture.email(login) }
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        fixture.setPin(fixture.account)
        let before = fixture.settingsWrites
        EnrollFlowStub.releaseReply(fixture.host)
        await attempt.value
        expectEmailFailure(login, "account_changed")
        #expect(fixture.sentPaths == ["/v1/login/email/start", "/v1/login/verify"])
        #expect(try fixture.keys.storedPublicKeyHexes().isEmpty)
        #expect(fixture.settingsWrites == before)
    }

    enum DirectPredecessor: String, CaseIterable { case refused, resumable, unusable }

    @Test(arguments: DirectPredecessor.allCases)
    func directTokenWriteArbitratesTheKeptPairAgain(_ predecessor: DirectPredecessor) async throws {
        let fixture = try Fixture()
        let (record, token) = try fixture.makeRecord(expected: nil)
        try fixture.storage.save(record, token: token)
        fixture.setTokenReadBlocked(true)
        let login = fixture.login()
        #expect(login.approvalWaitIsGated)
        login.approvalStorageDidBecomeAvailable()
        #expect(login.step == .email)
        #expect(!login.approvalWaitIsGated)
        fixture.setTokenReadBlocked(false)
        try fixture.storage.clear()

        let final = try fixture.directReply(account: fixture.account)
        EnrollFlowStub.holdNextReply(fixture.host, path: final.path)
        let attempt = Task { await fixture.email(login, following: [fixture.challenge, final]) }
        defer { EnrollFlowStub.releaseReply(fixture.host) }
        try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(fixture.host) }
        try fixture.storage.save(record, token: token)
        if predecessor == .refused { fixture.setTokenReadBlocked(true) }
        if predecessor == .unusable { fixture.file.set(Data("not a record".utf8)) }
        EnrollFlowStub.releaseReply(fixture.host)
        await attempt.value
        fixture.setTokenReadBlocked(false)
        #expect(fixture.sentPaths.suffix(2) == [fixture.challenge.path, final.path])
        switch predecessor {
        case .unusable:
            #expect(login.step == .done)
            #expect(fixture.captured.stored.count == 1)
            #expect(fixture.pin == fixture.account)
            #expect(fixture.storage.load() == nil)
            #expect(fixture.storage.tokens.load() == nil)
        case .refused, .resumable:
            #expect(fixture.captured.stored.isEmpty)
            #expect(fixture.settingsWrites == 0)
            #expect(fixture.credentialChanges == 0)
            #expect(fixture.completions == 0)
            #expect(fixture.storage.load()?.record == record)
            #expect(fixture.storage.load()?.token == token)
            if predecessor == .resumable {
                #expect(login.step == .waitingForApproval)
                #expect(login.joining?.record == record)
            } else {
                #expect(login.step == .email)
                #expect(login.email == "fixture@example.invalid")
                #expect(login.code.isEmpty)
                guard case .failure = login.message else { Issue.record("Expected failed-save notice"); return }
            }
        }
    }

    private func expectCollectFailure(_ wait: JoiningApprovalModel, fixture: Fixture, token: String,
                                      _ diagnostic: String) throws {
        guard case let .couldNotFinish(notice) = wait.notice else {
            Issue.record("Expected the collection failure notice")
            return
        }
        expectSafeFailureSentence(notice, for: diagnostic, fallback: ["Couldn't finish adding this phone."])
        #expect(wait.polls)
        #expect(wait.phase == .approved)
        #expect(JoiningApprovalPresentation.make(phase: wait.phase, notice: wait.notice, view: wait.view,
            code: wait.comparisonCode, nextPollAt: wait.nextPollAt, clock: DeviceApprovalClock(now: fixture.clock.now))
            .actions.contains { $0.button == .withdraw })
        #expect(wait.nextPollAt > fixture.clock.now)
        #expect(wait.nextPollAt <= fixture.clock.now.addingTimeInterval(TimeInterval(EnrollmentRetryDelay.maximum)))
        #expect(fixture.captured.stored.isEmpty)
        #expect(fixture.storage.load()?.token == token)
        #expect(fixture.storage.load()?.record.enrollmentID == wait.record.enrollmentID)
    }

    private static func jwt(sub: String, claim: String?) -> String {
        let field = claim.map { ",\"account_id\":\($0)" } ?? ""
        let payload = Data("{\"sub\":\"\(sub)\"\(field)}".utf8).base64EncodedString()
        return "header.\(payload).signature"
    }

    @Test func accountMismatchNamesTheVisibleRepairControl() {
        let notice = EnrollmentFailureNotice(EnrollmentError.accountMismatch(recorded: "old", signingIn: "new"), while: .enroll)
        #expect(notice.sentence(accountRecovery: .gear) ==
                "This phone is linked to a different account. To switch, tap the gear, then Repair options, then Allow a different account.")
        #expect(notice.sentence(accountRecovery: .reopenDiagnostics) ==
                "This phone is linked to a different account. To switch, return to Repair options and tap Allow a different account.")
    }

    private func expectEmailFailure(_ login: LoginModel, _ diagnostic: String) {
        #expect(login.step == .methods)
        #expect(!login.isBusy)
        #expect(!login.isEnrolling)
        guard case let .failure(notice) = login.message else {
            Issue.record("Expected an email failure notice")
            return
        }
        expectSafeFailureSentence(notice, for: diagnostic, fallback: ["Couldn't email you a code.",
            "Couldn't verify the code.", "Couldn't check whether this phone can be added.", "Couldn't finish adding this phone."])
    }

    private func expectSafeFailureSentence(_ notice: EnrollmentFailureNotice, for diagnostic: String, fallback: [String]) {
        let sentence = notice.sentence(accountRecovery: .gear)
        #expect(!sentence.contains(diagnostic))
        if diagnostic == Self.unverifiable {
            #expect(sentence == "This phone couldn’t confirm the account. Sign in again.")
        } else if diagnostic == "account_mismatch" {
            #expect(sentence ==
                    "This phone is linked to a different account. To switch, tap the gear, then Repair options, then Allow a different account.")
        } else {
            #expect(fallback.contains(sentence))
        }
    }

    @MainActor
    private final class Fixture {
        let host = EnrollFlowStub.newHost()
        let challenge: Samples.Case
        let pending: Samples.Case
        let device: Samples.Device
        let account: String
        let defaults: CountingDefaults
        let preferences: SharedPreferences
        let clock: EnrollFlowClock
        let keychain = FakeKeychain()
        let file = PendingFile()
        let storage: PendingEnrollmentStorage
        let keys = PushSealingKey(service: "io.cortexkit.alfonso.tests.account-expectation.\(UUID())",
                                  account: "hpke-recipient-x25519", accessGroup: nil)
        let captured = TokenCapture()
        var client: AccountClient
        var unlocked = true
        var credentialChanges = 0
        var completions = 0
        private let domain = "account-expectation-\(UUID())"

        init() throws {
            challenge = try Samples.case("joining: enroll challenge")
            pending = try Samples.case("joining: enroll")
            device = try Samples.device("joining")
            account = try Samples.account(of: challenge)
            defaults = try #require(CountingDefaults(suiteName: domain))
            preferences = SharedPreferences(shared: nil, legacy: defaults)
            clock = EnrollFlowClock(try Samples.clock())
            let tokens = EnrollmentTokenStore(account: "expectation-test-token", keychain: .init(calls: keychain))
            let access = PendingEnrollmentFile.Access(read: { [file] _ in try file.read() },
                write: { [file] _, data in file.set(data) }, remove: { [file] _ in file.set(nil) })
            storage = PendingEnrollmentStorage(file: .init(url: URL(fileURLWithPath: "/test-pending"), access: access), tokens: tokens)
            keychain.plant(Data([1]), group: AppPrivateKeychain.group, service: AppPrivateKeychain.markerService,
                           account: AppPrivateKeychain.markerAccount)
            client = try EnrollFlowHarness.client(host: host, device: device)
            client.preferences = preferences
            client.deletionGate = AccountDeletionGate(defaults: defaults)
        }

        isolated deinit {
            EnrollFlowStub.releaseReply(host)
            defaults.removePersistentDomain(forName: domain)
            try? keys.forgetDeletedAccount()
        }

        var settingsWrites: Int { defaults.writes }
        var pin: String { FedSettings.load(preferences: preferences).accountULID }
        var sentPaths: [String] { EnrollFlowStub.sent(host).map(\.path) }

        func setPin(_ account: String) {
            var settings = FedSettings.load(preferences: preferences)
            settings.accountULID = account
            settings.save(preferences: preferences)
        }

        func seedPin(for interruption: Interruption) {
            if interruption == .clearPin || interruption == .changePin { setPin(account) }
        }

        func interrupt(_ login: LoginModel, with interruption: Interruption) {
            switch interruption {
            case .setPin: setPin(account)
            case .clearPin: setPin("")
            case .changePin: setPin(AccountExpectationTests.other)
            case .deletionGeneration: client.deletionGate.finishSigningOut()
            case .dismiss: #expect(login.cancelSignIn())
            }
        }

        func login() -> LoginModel {
            let login = LoginModel(client: client, pendingStorage: storage, pushSealingKey: keys,
                                   protectedDataAvailable: { [weak self] in self?.unlocked == true })
            login.accountEmails = AccountEmailStore(defaults: defaults)
            login.now = { [clock] in clock.now }
            login.deviceName = device.name
            login.editEmail("fixture@example.invalid")
            login.persistDeviceToken = { [captured] in captured.store($0) }
            login.onCredentialChanged = { [weak self] in self?.credentialChanges += 1 }
            login.onEnrollmentComplete = { [weak self] _ in self?.completions += 1 }
            return login
        }

        func email(_ login: LoginModel, jwt: String? = nil, verify: Samples.Case? = nil,
                   following: [Samples.Case] = []) async {
            if login.email.isEmpty { login.editEmail("fixture@example.invalid") }
            EnrollFlowStub.script(host, [.emailStart, verify ?? .emailVerify(jwt: jwt ?? Samples.accountJWT(account))] + following)
            await login.sendCode()
            guard case .code = login.step else { return }
            login.code = "12345678"
            await login.verifyCode()
        }

        func directReply(account: String?) throws -> Samples.Case {
            try reply(try Samples.case("off: enroll"), account: account)
        }

        func collectReplies(finalAccount: String?) throws -> [Samples.Case] {
            [try Samples.case("joining: status after collect"),
             try Samples.case("joining: after approval: collect challenge"),
             try reply(try Samples.case("joining: collect retried after installation"), account: finalAccount)]
        }

        private func reply(_ sample: Samples.Case, account: String?) throws -> Samples.Case {
            var body = sample.object
            body["device_token"] = account.map { AccountPinTestsHelpers.token(account: $0) } ?? "opaque-token"
            return sample.replying(with: try JSONSerialization.data(withJSONObject: body))
        }

        func makeRecord(expected: String?, pushKey: String? = nil) throws -> (PendingEnrollment, String) {
            let reply = try PendingEnrollmentReply.decode(pending.body)
            var record = try PendingEnrollment(reply: reply,
                keys: .init(x25519PublicHex: device.x25519PublicHex, ed25519PublicHex: device.ed25519PublicHex,
                            pushSealPublicHex: EnrollFlowHarness.pushSealKeyHex), now: clock.now)
            record.expectedAccountID = expected
            record.pushSealPublicKeyHex = pushKey
            return (record, reply.enrollmentToken)
        }

        func prepareRotation() throws -> [String] {
            let old = try keys.publicKeyHex()
            _ = try keys.beginRotation()
            try keys.recordEnrolled(publicKeyHex: old)
            return try keys.storedPublicKeyHexes()
        }

        func setTokenReadBlocked(_ blocked: Bool) {
            keychain.clearFailures()
            if blocked {
                let account = storage.tokens.account
                keychain.fail { $0.operation == .read && $0.account == account ? errSecInteractionNotAllowed : nil }
            }
        }

        func expectNoCommit(keys seed: [String], publishedKey: String, settingsWrites before: Int) throws {
            #expect(captured.stored.isEmpty)
            #expect(credentialChanges == 0)
            #expect(completions == 0)
            #expect(!sentPaths.contains("/v1/push/route"))
            #expect(try keys.storedPublicKeyHexes() == seed)
            #expect(try keys.publicKeyHex() == publishedKey)
            #expect(settingsWrites == before)
        }
    }

    private final class PendingFile: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Data?
        private var writeCount = 0
        var writes: Int { lock.withLock { writeCount } }
        func read() throws -> Data {
            try lock.withLock {
                guard let value else { throw CocoaError(.fileReadNoSuchFile) }
                return value
            }
        }
        func set(_ value: Data?) {
            lock.withLock {
                self.value = value
                writeCount += 1
            }
        }
    }

    private final class CountingDefaults: UserDefaults, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var writes: Int { lock.withLock { count } }
        override func set(_ value: Any?, forKey key: String) {
            if [FedSettings.defaultsKey, FedSettings.unreadableBackupKey].contains(key) {
                lock.withLock { count += 1 }
            }
            super.set(value, forKey: key)
        }
    }

    private struct SuspendedKeys: FedPrivateKeyStore {
        let keys: FedMemoryPrivateKeyStore
        let read: KeyRead

        func staticPublicKey() async throws -> Data { try await keys.staticPublicKey() }
        func staticPrivateKey() async throws -> Data { try await keys.staticPrivateKey() }
        func companionSigningPrivateKey() async throws -> Data? {
            await read.wait()
            return try await keys.companionSigningPrivateKey()
        }
    }

    @MainActor
    private final class KeyRead {
        private let gate = AsyncStream<Void>.makeStream()
        private(set) var isSuspended = false
        func wait() async {
            isSuspended = true
            for await _ in gate.stream { break }
        }
        func release() { gate.continuation.finish() }
    }
}
