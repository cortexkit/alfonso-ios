import Foundation
import Security
import Testing
import UIKit
@testable import Alfonso
import SubcFed
@testable import AlfonsoTestSupport

extension StoredFedSettingsTests {
    /// The joining phone's side of device approval, driven by the account
    /// service's recorded replies through the real client, SubcFed's decoders and
    /// the waiting model.
    ///
    /// The samples are cortexkit-cloud's `enroll-flow.json` at the annotated tag
    /// `enroll-flow-vectors-v1` (tag object a9a987125da149bcc0adb080036b921a4f527861,
    /// commit 43f0fb2a539ed399d86e658b0334a21976cc4fae), sha256
    /// 8556df675150789cf3139df97206e5e23171e00aaf59a2aaea25636b321c24f1, copied
    /// byte for byte into `Fixtures/enroll-flow-v1`.
    ///
    /// Each test checks what reached the stub: a step that is refused or fails
    /// sends nothing more in that poll, except a status read refused with
    /// `401 auth_failed`, which refreshes the enrollment token at once.
    ///
    @MainActor
    struct EnrollFlowTests {
        typealias Samples = EnrollFlowSamples
        typealias Harness = EnrollFlowHarness

        // MARK: The pinned samples

        @Test func theSamplesMatchThePinnedDigests() throws {
            let json = try Data(contentsOf: Samples.file)
            #expect(Harness.sha256(json) == "8556df675150789cf3139df97206e5e23171e00aaf59a2aaea25636b321c24f1")
            let readme = try Data(contentsOf: Samples.folder.appendingPathComponent("README.md"))
            #expect(Harness.sha256(readme) == "64701f3214e41cd6afd5a8f42dd74c1b9134e0d170a416e4b97ea7433a3fb688")
            let sums = try String(contentsOf: Samples.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
            #expect(sums == """
                8556df675150789cf3139df97206e5e23171e00aaf59a2aaea25636b321c24f1  enroll-flow.json
                64701f3214e41cd6afd5a8f42dd74c1b9134e0d170a416e4b97ea7433a3fb688  README.md

                """)
        }

        // MARK: Enrolling

        @Test func signingInAfterDeletionEnrollsWithANewSealingKeyEvenAfterRelaunch() async throws {
            try await Harness.withoutPins {
                let defaults = try #require(UserDefaults(suiteName: "deletion-enrollment-\(UUID())"))
                let gate = AccountDeletionGate(defaults: defaults)
                let challenge = try Samples.case("off: enroll challenge")
                let enrolled = try Samples.case("off: enroll")
                let device = try Samples.device("off")
                let host = EnrollFlowStub.newHost()
                EnrollFlowStub.script(host, [challenge, enrolled])
                var client = try Harness.client(host: host, device: device)
                client.deletionGate = gate
                let sealing = PushSealingKey(service: "io.cortexkit.alfonso.tests.deletion-rotation.\(UUID())",
                                             account: "hpke-recipient-x25519", accessGroup: nil)
                defer {
                    SecItemDelete([
                        kSecClass as String: kSecClassGenericPassword,
                        kSecAttrService as String: sealing.serviceForTesting,
                        kSecUseDataProtectionKeychain as String: true,
                    ] as CFDictionary)
                }
                _ = try sealing.publicKeyHex()
                let interruption = try sealing.beginRotation()
                try sealing.recordEnrolled(publicKeyHex: interruption.newPublicKeyHex)
                let oldKeys = try sealing.storedPublicKeyHexes()
                #expect(oldKeys.count == 2)
                let storage = Harness.storage()
                defer { try? storage.clear() }
                let login = LoginModel(client: client, pendingStorage: storage, pushSealingKey: sealing)
                let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixture",
                    enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                    pairingStateStore: InMemoryPairingStateStore(paired: false), loginModel: login, deletionGate: gate)
                environment.deletionSignOutForTesting = .init(pairs: { [] }, forgetPeerName: { _ in }, unpair: { _ in [] },
                    forgetPins: {}, forgetKeys: { try sealing.forgetDeletedAccount() })
                gate.reportDeleted(accountID: "deleted-account", generation: try gate.activeGeneration())
                #expect(!login.rotatesPushSealingKeyOnEnrollment)
                #expect(try sealing.publicKeyHex() == interruption.newPublicKeyHex)

                try await environment.signInAfterAccountDeletion()
                #expect(!login.rotatesPushSealingKeyOnEnrollment)
                #expect(try sealing.storedPublicKeyHexes().isEmpty)
                let relaunchedGate = AccountDeletionGate(defaults: defaults)
                client.deletionGate = relaunchedGate
                let relaunched = LoginModel(client: client, pendingStorage: storage, pushSealingKey: sealing)
                let captured = TokenCapture()
                relaunched.persistDeviceToken = { captured.store($0) }
                let clock = try Samples.clock()
                relaunched.now = { clock }
                relaunched.deviceName = device.name
                #expect(!relaunched.rotatesPushSealingKeyOnEnrollment)
                await relaunched.enrollForTesting(accountJWT: Samples.accountJWT(try Samples.account(of: challenge)))

                #expect(relaunched.step == .done)
                let token = try #require(enrolled.object["device_token"] as? String)
                #expect(captured.stored == [token])
                let request = try #require(EnrollFlowStub.sent(host).first)
                let submittedKey = try #require(request.bodyObject["push_seal_pubkey_hex"] as? String)
                #expect(!oldKeys.map(AccountClient.sealKeyFingerprint).contains(AccountClient.sealKeyFingerprint(submittedKey)))
                #expect(try sealing.publicKeyHex() == submittedKey)
            }
        }

        @Test func aLateCredentialChangeDoesNotFinishTheReplacementSignIn() async throws {
            try await Harness.withoutPins {
                let challenge = try Samples.case("off: enroll challenge")
                let host = EnrollFlowStub.newHost()
                EnrollFlowStub.script(host, [challenge, try Samples.case("off: enroll")])
                let device = try Samples.device("off")
                let login = LoginModel(client: try Harness.client(host: host, device: device), pendingStorage: Harness.storage())
                login.persistDeviceToken = { _ in }
                login.deviceName = device.name
                let clock = try Samples.clock()
                login.now = { clock }
                var suspended = false
                let release = AsyncStream<Void>.makeStream()
                login.onCredentialChanged = {
                    suspended = true
                    for await _ in release.stream { break }
                }
                let jwt = try Samples.accountJWT(Samples.account(of: challenge))
                let attempt = Task { await login.enrollForTesting(accountJWT: jwt) }
                defer { release.continuation.finish() }
                for _ in 0..<150 where !suspended { try await Task.sleep(for: .milliseconds(10)) }
                try #require(suspended)
                try login.restartAfterAccountDeletion()
                release.continuation.finish()
                await attempt.value
                #expect(login.step == .email)
            }
        }

        /// An account that isn't enforcing approval still answers with today's
        /// four-member reply, and it completes exactly as before.
        @Test(arguments: ["off", "observe"])
        func todaysReplyStillCompletes(mode: String) async throws {
            try await Harness.withoutPins {
                let host = EnrollFlowStub.newHost()
                let storage = Harness.storage()
                let captured = TokenCapture()
                let result = try await Harness.enroll(
                    challenge: "\(mode): enroll challenge", enroll: "\(mode): enroll", device: mode,
                    storage: storage, host: host, clock: try Samples.clock(),
                    persistToken: { captured.store($0) })
                guard case let .completed(.enrolled(outcome)) = result else {
                    Issue.record("expected a completed enrollment, got \(result)")
                    return
                }
                let token = try #require(try Samples.case("\(mode): enroll").object["device_token"] as? String)
                #expect(outcome.deviceToken == token)
                #expect(captured.stored == [token])
                #expect(storage.load() == nil, "nothing is saved for a completed enrollment")
                #expect(EnrollFlowStub.sent(host).map(\.path) == ["/v1/device/enroll/challenge", "/v1/device/enroll"])
                #expect(EnrollFlowStub.unscripted(host).isEmpty)
            }
        }

        /// The account service refuses a name that isn't in Unicode's composed
        /// form. The proof signs the name that was sent, so both have it.
        @Test func aNameIsSentAndSignedInItsComposedForm() async throws {
            try await Harness.withoutPins {
                func enroll(_ name: String) async throws -> (name: [UInt8], proof: String) {
                    let host = EnrollFlowStub.newHost()
                    _ = try await Harness.enroll(
                        challenge: "off: enroll challenge", enroll: "off: enroll", device: "off", named: name,
                        storage: Harness.storage(), host: host, clock: try Samples.clock())
                    let sent = EnrollFlowStub.sent(host)
                    // Swift calls both forms of a name equal, so compare the bytes.
                    return (Array(try #require(sent.first?.bodyObject["device_name"] as? String).utf8),
                            try #require(sent.last?.bodyObject["x25519_proof_hex"] as? String))
                }
                let composed = try await enroll("Jos\u{E9}'s phone")
                let decomposed = try await enroll("Jose\u{301}'s phone")
                #expect(decomposed.name == Array("Jos\u{E9}'s phone".utf8))
                #expect(decomposed.name == composed.name && decomposed.proof == composed.proof)
            }
        }

        /// The account's first device is enrolled at once even when the account
        /// requires approval: `{status: "active", enrollment_id, ...}`.
        @Test func theFirstDeviceOfAnEnforcingAccountCompletes() async throws {
            try await Harness.withoutPins {
                let host = EnrollFlowStub.newHost()
                let captured = TokenCapture()
                let result = try await Harness.enroll(
                    challenge: "enforced bootstrap: enroll challenge", enroll: "enforced bootstrap: enroll",
                    device: "approver", storage: Harness.storage(), host: host, clock: try Samples.clock(),
                    persistToken: { captured.store($0) })
                guard case .completed = result else {
                    Issue.record("expected a completed enrollment, got \(result)")
                    return
                }
                let token = try #require(try Samples.case("enforced bootstrap: enroll").object["device_token"] as? String)
                #expect(captured.stored == [token])
            }
        }

        /// A pending reply is saved before `enroll` returns: the request in its
        /// file and the enrollment token in the Keychain, never in the file. A
        /// relaunch resumes the wait from them.
        @Test func aPendingRequestIsSavedAndResumesAfterARelaunch() async throws {
            let host = EnrollFlowStub.newHost()
            let storage = Harness.storage()
            defer { try? storage.clear() }
            let clock = try Samples.clock()
            let captured = TokenCapture()
            let result = try await Harness.enroll(
                challenge: "joining: enroll challenge", enroll: "joining: enroll", device: "joining",
                storage: storage, host: host, clock: clock, persistToken: { captured.store($0) })
            guard case let .pending(record) = result else {
                Issue.record("expected a pending request, got \(result)")
                return
            }
            let reply = try Samples.case("joining: enroll").object
            let token = try #require(reply["enrollment_token"] as? String)
            #expect(captured.stored.isEmpty, "a pending reply carries no device token")
            #expect(record.enrollmentID == "01Q9GD6E00XV7XRJJHVBD8BR6N")
            #expect(record.retryAfterSeconds == 60)
            #expect(record.nextPollAt == clock.addingTimeInterval(60))
            #expect(record.tokenExpiresAtMS == "1900604800000")

            #expect(storage.tokens.load() == token, "the enrollment token is in the Keychain")
            let file = try Data(contentsOf: storage.file.url)
            let fileText = String(decoding: file, as: UTF8.self)
            #expect(!fileText.contains(token), "the enrollment token was written to the request's file")
            #expect(!fileText.contains(String(token.split(separator: ".")[1])), "part of the token is in the file")
            #expect(fileText.contains("01Q9GD6E00XV7XRJJHVBD8BR6N"))

            // Relaunch: a new login model reads the saved request back.
            let login = LoginModel(client: try Harness.client(host: host, device: try Samples.device("joining")),
                                   pendingStorage: storage)
            login.now = { clock.addingTimeInterval(60) }
            #expect(login.step == .waitingForApproval)
            let joining = try #require(login.joining)
            #expect(joining.record == record)
            #expect(joining.phase == .waiting)
            // The code shown is computed from this phone's keys, and matches the
            // code the approving phone computes from the request.
            let joiningDevice = try Samples.device("joining")
            let own = try DeviceApprovalFingerprint(
                roster: .rendezvous, ed25519Hex: joiningDevice.ed25519PublicHex, x25519Hex: joiningDevice.x25519PublicHex)
            #expect(joining.comparisonCode == own.comparisonCode)
            #expect(joining.comparisonCode == joining.view.target.fingerprint.comparisonCode)

            // Its first poll reads the request with the saved token and waits.
            let status = try Samples.case("joining: status while pending")
            EnrollFlowStub.script(host, [status])
            await joining.poll()
            let polled = Array(EnrollFlowStub.sent(host).dropFirst(2))
            #expect(polled.map(\.path) == [status.path])
            #expect(polled.first?.authorization == status.authorization)
            #expect(joining.phase == .waiting)
            #expect(joining.nextPollAt == clock.addingTimeInterval(120))
            #expect(EnrollFlowStub.unscripted(host).isEmpty)
        }

        @Test func pendingEnrollmentBoundsServiceRetryDelays() throws {
            var body = try Samples.case("joining: enroll").object
            let cases: [(Int64, UInt64)] = [(0, 0), (86_400, 86_400), (86_401, 30), (Int64.max, 30), (-1, 30)]
            for (reply, expected) in cases {
                body["retry_after_s"] = reply
                let decoded = try? PendingEnrollmentReply.decode(try DeviceApprovalVectors.json(body))
                #expect(decoded?.retryAfterSeconds == expected)
            }
        }

        /// The pending reply is decoded closed: an unknown member or a delay
        /// that isn't a whole number of seconds is refused.
        @Test func thePendingReplyIsDecodedClosed() throws {
            let body = try Samples.case("joining: enroll").object
            #expect(throws: Never.self) { _ = try PendingEnrollmentReply.decode(try DeviceApprovalVectors.json(body)) }
            var extra = body
            extra["note"] = "x"
            #expect(throws: (any Error).self) { _ = try PendingEnrollmentReply.decode(try DeviceApprovalVectors.json(extra)) }
            var textDelay = body
            textDelay["retry_after_s"] = "60"
            #expect(throws: (any Error).self) { _ = try PendingEnrollmentReply.decode(try DeviceApprovalVectors.json(textDelay)) }
            var missing = body
            missing.removeValue(forKey: "enrollment_token")
            #expect(throws: (any Error).self) { _ = try PendingEnrollmentReply.decode(try DeviceApprovalVectors.json(missing)) }
        }

        /// A request whose view names another device's keys isn't saved.
        @Test func aPendingRequestForAnotherDeviceIsRefused() async throws {
            let host = EnrollFlowStub.newHost()
            let storage = Harness.storage()
            defer { try? storage.clear() }
            // The withdrawing phone's keys, answered with the joining phone's request.
            let challenge = try Samples.case("withdrawing: enroll challenge")
            EnrollFlowStub.script(host, [challenge, try Samples.case("joining: enroll")])
            let client = try Harness.client(host: host, device: try Samples.device("withdrawing"))
            await #expect(throws: (any Error).self) {
                _ = try await client.enroll(
                    accountJWT: Samples.accountJWT(try Samples.account(of: challenge)), deviceName: "x",
                    pushSealPublicKeyHex: Harness.pushSealKeyHex,
                    persistPending: { try storage.save($0, token: $1) })
            }
            #expect(storage.load() == nil)
        }

        /// `503 approval_unavailable` on enroll: the account is changing its
        /// settings. The login model shows that and tries the whole enrollment
        /// again only once the account's delay has passed.
        @Test func preparingRetriesAfterTheAccountsDelay() async throws {
            let host = EnrollFlowStub.newHost()
            let storage = Harness.storage()
            defer { try? storage.clear() }
            let clock = EnrollFlowClock(try Samples.clock())
            let challenge = try Samples.case("preparing: enroll challenge")
            let refusal = try Samples.case("preparing: enroll")
            EnrollFlowStub.script(host, [challenge, refusal])
            let login = LoginModel(client: try Harness.client(host: host, device: try Samples.device("preparing")),
                                   pendingStorage: storage)
            let captured = TokenCapture()
            login.persistDeviceToken = { captured.store($0) }
            login.now = { clock.now }
            login.deviceName = "Vector iPhone (preparing)"

            await login.enrollForTesting(
                accountJWT: Samples.accountJWT(try Samples.account(of: challenge)), signinContext: "signin-context")
            #expect(login.step == .accountPreparing)
            #expect(login.preparingRetryAt == clock.now.addingTimeInterval(60))
            let first = EnrollFlowStub.sent(host)
            #expect(first.map(\.path) == ["/v1/device/enroll/challenge", "/v1/device/enroll"],
                    "the refused enroll was followed by another request")
            #expect(first.first?.bodyObject["signin_context"] as? String == "signin-context",
                    "the sign-in context didn't reach the challenge")

            // Not before the delay.
            await login.retryPreparedEnrollment()
            #expect(EnrollFlowStub.sent(host).count == 2)

            clock.advance(seconds: 60)
            EnrollFlowStub.script(host, [challenge, refusal])
            await login.retryPreparedEnrollment()
            #expect(EnrollFlowStub.sent(host).count == 4)
            #expect(login.step == .accountPreparing)
            #expect(login.preparingRetryAt == clock.now.addingTimeInterval(60))
            #expect(captured.stored.isEmpty)
            #expect(EnrollFlowStub.unscripted(host).isEmpty)
        }

        // MARK: Waiting

        @Test func stoppingAWaitingRetryRejectsItsLateCredential() async throws {
            try await Harness.withoutPins {
                let host = EnrollFlowStub.newHost()
                let storage = Harness.storage()
                defer { EnrollFlowStub.releaseReply(host); try? storage.clear() }
                let challenge = try Samples.case("off: enroll challenge")
                let success = try Samples.case("off: enroll")
                let clock = EnrollFlowClock(try Samples.clock())
                let login = LoginModel(client: try Harness.client(host: host, device: Samples.device("off")),
                                       pendingStorage: storage)
                let tokens = TokenCapture()
                login.persistDeviceToken = { tokens.store($0) }
                login.now = { clock.now }
                var sessionChanges = 0
                login.onCredentialChanged = { sessionChanges += 1 }
                EnrollFlowStub.script(host, [challenge, try Samples.case("preparing: enroll"), challenge, success])
                await login.enrollForTesting(accountJWT: Samples.accountJWT(try Samples.account(of: challenge)))
                try #require(login.step == .accountPreparing)

                clock.advance(seconds: 60)
                EnrollFlowStub.holdNextReply(host, path: success.path)
                let retry = Task { await login.retryPreparedEnrollment() }
                try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(host) }
                login.leaveApprovalWait()
                EnrollFlowStub.releaseReply(host)
                await retry.value

                #expect(login.step == .email)
                #expect(tokens.stored.isEmpty)
                #expect(sessionChanges == 0)
                let settings = FedSettings.load(preferences: try #require(SharedPreferences.injected))
                #expect(settings.accountULID.isEmpty)
                #expect(settings.accountKeyId.isEmpty)
                #expect(storage.load() == nil)
                #expect(EnrollFlowStub.unscripted(host).isEmpty)
            }
        }

        @Test func enrollmentSavesTheAddressThatReceivedTheVerifiedCode() async throws {
            try await Harness.withoutPins {
                let host = EnrollFlowStub.newHost()
                let storage = Harness.storage()
                let domain = "enrolled-address-\(UUID())"
                let defaults = try #require(UserDefaults(suiteName: domain))
                defer {
                    EnrollFlowStub.releaseReply(host)
                    try? storage.clear()
                    defaults.removePersistentDomain(forName: domain)
                }
                let login = LoginModel(client: try Harness.client(host: host, device: Samples.device("off")),
                                       pendingStorage: storage)
                #expect(login.availability.methods == [.email])
                login.persistDeviceToken = { _ in }
                login.accountEmails = AccountEmailStore(defaults: defaults)
                let verified = "verified@example.com"
                let challenge = try Samples.case("off: enroll challenge")
                let success = try Samples.case("off: enroll")
                let jwt = Samples.accountJWT(try Samples.account(of: challenge))
                EnrollFlowStub.script(host, [.emailStart, .emailVerify(jwt: jwt), challenge, success])
                EnrollFlowStub.holdNextReply(host, path: Samples.Case.emailStart.path)
                login.email = " \(verified) "
                let send = Task { await login.sendCode() }
                try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(host) }
                let section = PairingLoginSection(login: login, recovery: .gear, deviceName: { "Test phone" })
                let menu = PairingPaperMenu(width: 350, category: .large)
                let entry = try #require(section.rows(menu).first?.make() as? PairingTextEntry)
                #expect(!entry.input.field.isEnabled)
                login.email = "unverified@example.com"
                EnrollFlowStub.releaseReply(host)
                await send.value
                try #require(login.step == .code(email: verified))
                login.code = "12345678"
                await login.verifyCode()

                try #require(login.step == .done)
                #expect(EnrollFlowStub.sent(host).first?.bodyObject["email"] as? String == verified)
                #expect(login.accountEmails.email == verified)
            }
        }

        @Test func restartingSignInAfterStopDoesNotReuseItsCode() async throws {
            let host = EnrollFlowStub.newHost()
            let storage = Harness.storage()
            defer { try? storage.clear() }
            let login = LoginModel(client: try Harness.client(host: host, device: Samples.device("preparing")),
                                   pendingStorage: storage)
            let challenge = try Samples.case("preparing: enroll challenge")
            let jwt = Samples.accountJWT(try Samples.account(of: challenge))
            EnrollFlowStub.script(host, [.emailStart, .emailVerify(jwt: jwt), challenge,
                                         try Samples.case("preparing: enroll"), .emailStart])
            login.email = "reader@example.com"
            await login.sendCode()
            login.code = "12345678"
            await login.verifyCode()
            try #require(login.step == .accountPreparing)
            login.leaveApprovalWait()
            await login.sendCode()

            try #require(login.step == .code(email: login.email))
            #expect(login.code.isEmpty)
        }

        /// Saves the request a recorded pending reply describes, through the
        /// production decoders, as `enroll` would.
        private func savedRequest(
            enroll: String, device: String, storage: PendingEnrollmentStorage, at clock: Date
        ) throws -> PendingEnrollment {
            let reply = try PendingEnrollmentReply.decode(try Samples.case(enroll).body)
            let sample = try Samples.device(device)
            let record = try PendingEnrollment(
                reply: reply,
                keys: AccountClient.EnrollingKeys(
                    x25519PublicHex: sample.x25519PublicHex, ed25519PublicHex: sample.ed25519PublicHex,
                    pushSealPublicHex: Harness.pushSealKeyHex),
                now: clock)
            try storage.save(record, token: reply.enrollmentToken)
            return record
        }

        /// Before approval a poll reads the pending request and waits for the
        /// account's delay; nothing else is sent.
        @Test func aPollBeforeApprovalWaits() async throws {
            let host = EnrollFlowStub.newHost()
            let storage = Harness.storage()
            defer { try? storage.clear() }
            let clock = EnrollFlowClock(try Samples.clock())
            let record = try savedRequest(enroll: "joining: enroll", device: "joining", storage: storage, at: clock.now)
            let model = try Harness.model(record: record, storage: storage, host: host, device: "joining",
                                          clock: clock, captured: TokenCapture())
            clock.advance(seconds: 60)
            EnrollFlowStub.script(host, [try Samples.case("joining: status while pending")])
            await model.poll()
            #expect(EnrollFlowStub.sent(host).count == 1)
            #expect(model.phase == .waiting)
            #expect(model.notice == nil)
            #expect(model.nextPollAt == clock.now.addingTimeInterval(60))
            #expect(storage.file.load()?.nextPollAtMS == PendingEnrollment.milliseconds(clock.now.addingTimeInterval(60)),
                    "the next poll's time is saved for a relaunch")
        }

        /// A collect before approval is refused with `device_pending`; the phone
        /// keeps waiting, with the request and its token kept.
        @Test func aCollectBeforeApprovalKeepsWaiting() async throws {
            let host = EnrollFlowStub.newHost()
            let storage = Harness.storage()
            defer { try? storage.clear() }
            let clock = EnrollFlowClock(try Samples.clock())
            let record = try savedRequest(enroll: "joining: enroll", device: "joining", storage: storage, at: clock.now)
            let captured = TokenCapture()
            let model = try Harness.model(record: record, storage: storage, host: host, device: "joining",
                                          clock: clock, captured: captured)
            EnrollFlowStub.script(host, [
                try Samples.case("joining: before approval: collect challenge"),
                try Samples.case("joining: collect before approval"),
            ])
            await model.collectForTesting()
            #expect(EnrollFlowStub.sent(host).map(\.path) == [
                "/v1/device/enrollments/01Q9GD6E00XV7XRJJHVBD8BR6N/proof/challenge",
                "/v1/device/enrollments/01Q9GD6E00XV7XRJJHVBD8BR6N/collect",
            ])
            #expect(EnrollFlowStub.sent(host).last?.bodyObject["challenge_id"] as? String == "01Q9GD6E00XV7XRJJHVBD8BR6P")
            #expect(model.phase == .waiting)
            #expect(captured.stored.isEmpty)
            #expect(storage.load() != nil, "the request was dropped")
            #expect(EnrollFlowStub.unscripted(host).isEmpty)
        }

        /// After approval the first collect may meet `503 activation_pending`.
        /// That poll ends there; the next one sends the same signed proof again,
        /// and the device token then goes through today's completion: stored,
        /// account pinned, snapshot checked, signing key pinned. The request and
        /// its token are removed only after that.
        @Test func activationPendingThenSuccessCompletes() async throws {
            try await Harness.withoutPins {
                let host = EnrollFlowStub.newHost()
                let storage = Harness.storage()
                defer { try? storage.clear() }
                let clock = EnrollFlowClock(try Samples.clock())
                let record = try savedRequest(enroll: "joining: enroll", device: "joining", storage: storage, at: clock.now)
                let captured = TokenCapture()
                let model = try Harness.model(record: record, storage: storage, host: host, device: "joining",
                                              clock: clock, captured: captured)
                let active = try Samples.case("joining: status after collect")
                clock.advance(seconds: 60)
                EnrollFlowStub.script(host, [
                    active,
                    try Samples.case("joining: after approval: collect challenge"),
                    try Samples.case("joining: collect before installation"),
                ])
                await model.poll()
                let first = EnrollFlowStub.sent(host)
                #expect(first.map(\.method) == ["GET", "POST", "POST"])
                #expect(model.phase == .approved)
                #expect(captured.stored.isEmpty)
                #expect(model.nextPollAt == clock.now.addingTimeInterval(60))

                clock.advance(seconds: 60)
                let success = try Samples.case("joining: collect retried after installation")
                EnrollFlowStub.script(host, [active, success])
                await model.poll()
                let second = Array(EnrollFlowStub.sent(host).dropFirst(3))
                #expect(second.map(\.path) == [active.path, success.path], "the held proof was not sent again as it was")
                #expect(second.last?.body == first.last?.body, "the retried collect was not the same signed proof")

                let token = try #require(success.object["device_token"] as? String)
                #expect(captured.stored == [token])
                #expect(model.phase == .completed)
                #expect(storage.file.load() == nil)
                #expect(storage.tokens.load() == nil)
                let settings = FedSettings.load(preferences: try #require(SharedPreferences.injected))
                #expect(settings.accountULID == "01K00000000000000000000E04", "the account was not pinned")
                #expect(settings.accountKeyId == "40fefcca3d6008d2", "the signing key was not pinned")
                #expect(EnrollFlowStub.unscripted(host).isEmpty)
            }
        }

        /// A poll refused with `401 auth_failed` (the token is past its seven
        /// days) refreshes the token at once, which the account still accepts,
        /// and ends; the next poll reads with the new token.
        @Test func aRefusedTokenIsRefreshed() async throws {
            try await Harness.withoutPins {
                let host = EnrollFlowStub.newHost()
                let storage = Harness.storage()
                defer { try? storage.clear() }
                let clock = EnrollFlowClock(try Samples.clock())
                var record = try savedRequest(enroll: "48h: enroll", device: "timer", storage: storage, at: clock.now)
                // As the last poll before the expiry left it: the request active at
                // version 2, and no expiry known, so only the refusal can start a
                // refresh.
                record.viewJSON = String(decoding: try #require(PendingEnrollmentJSON.enrollmentObject(
                    in: try Samples.case("48h: status after the wait").body)), as: UTF8.self)
                record.tokenExpiresAtMS = nil
                try storage.update(record)
                let captured = TokenCapture()
                let model = try Harness.model(record: record, storage: storage, host: host, device: "timer",
                                              clock: clock, captured: captured)
                clock.now = Date(timeIntervalSince1970: 1_900_604_800.001)
                let refusal = try Samples.case("48h: status with an expired enrollment token")
                let refreshChallenge = try Samples.case("48h: expired token: refresh challenge")
                let refresh = try Samples.case("48h: refresh with an expired enrollment token")
                EnrollFlowStub.script(host, [refusal, refreshChallenge, refresh])
                await model.poll()
                #expect(EnrollFlowStub.sent(host).map(\.path) == [refusal.path, refreshChallenge.path, refresh.path])
                let newToken = try #require(refresh.object["enrollment_token"] as? String)
                #expect(storage.tokens.load() == newToken)
                #expect(storage.file.load()?.tokenExpiresAtMS == "1901209600001")

                clock.advance(seconds: 60)
                let status = try Samples.case("48h: status with the refreshed enrollment token")
                EnrollFlowStub.script(host, [
                    status, try Samples.case("48h: collect challenge"), try Samples.case("48h: collect"),
                ])
                await model.poll()
                let second = Array(EnrollFlowStub.sent(host).dropFirst(3))
                #expect(second.first?.authorization == status.authorization, "the next poll didn't use the new token")
                #expect(second.allSatisfy { $0.authorization == "Bearer \(newToken)" })
                #expect(model.phase == .completed)
                #expect(EnrollFlowStub.unscripted(host).isEmpty)
            }
        }

        /// A token within a day of its expiry is refreshed before the poll reads.
        @Test func aTokenNearItsExpiryIsRefreshedFirst() async throws {
            let host = EnrollFlowStub.newHost()
            let storage = Harness.storage()
            defer { try? storage.clear() }
            let clock = EnrollFlowClock(try Samples.clock())
            let record = try savedRequest(enroll: "joining: enroll", device: "joining", storage: storage, at: clock.now)
            let model = try Harness.model(record: record, storage: storage, host: host, device: "joining",
                                          clock: clock, captured: TokenCapture())
            // An hour before the token's expiry.
            clock.now = Date(timeIntervalSince1970: 1_900_604_800 - 3_600)
            let refresh = try Samples.case("joining: refresh")
            EnrollFlowStub.script(host, [
                try Samples.case("joining: refresh challenge"), refresh, try Samples.case("joining: status while pending"),
            ])
            await model.poll()
            let sent = EnrollFlowStub.sent(host)
            #expect(sent.map(\.method) == ["POST", "POST", "GET"])
            let newToken = try #require(refresh.object["enrollment_token"] as? String)
            #expect(sent.last?.authorization == "Bearer \(newToken)")
            #expect(model.phase == .waiting)
            #expect(EnrollFlowStub.unscripted(host).isEmpty)
        }

        /// Withdrawing signs a withdraw challenge and posts it to `/cancel`; the
        /// request and its token are removed, and nothing is polled after.
        @Test func withdrawRemovesTheRequestAndToken() async throws {
            let host = EnrollFlowStub.newHost()
            let storage = Harness.storage()
            defer { try? storage.clear() }
            let clock = try Samples.clock()
            let result = try await Harness.enroll(
                challenge: "withdrawing: enroll challenge", enroll: "withdrawing: enroll", device: "withdrawing",
                storage: storage, host: host, clock: clock)
            guard case let .pending(record) = result else {
                Issue.record("expected a pending request, got \(result)")
                return
            }
            let model = try Harness.model(record: record, storage: storage, host: host, device: "withdrawing",
                                          clock: EnrollFlowClock(clock), captured: TokenCapture())
            let challenge = try Samples.case("withdrawing: withdraw challenge")
            let cancel = try Samples.case("withdrawing: cancel")
            EnrollFlowStub.script(host, [challenge, cancel])
            await model.withdraw()
            let sent = Array(EnrollFlowStub.sent(host).dropFirst(2))
            #expect(sent.map(\.path) == [challenge.path, cancel.path])
            #expect(sent.first?.bodyObject["purpose"] as? String == "withdraw")
            #expect(model.phase == .ended(.withdrawn))
            #expect(storage.file.load() == nil)
            #expect(storage.tokens.load() == nil)

            await model.poll()
            #expect(EnrollFlowStub.sent(host).count == 4, "a withdrawn request was polled")
            #expect(EnrollFlowStub.unscripted(host).isEmpty)
        }

        /// The 48-hour path: an account with no device to approve. The screen
        /// says when the phone joins by itself; once the request shows active, a
        /// poll collects and completes.
        @Test func theFortyEightHourPathJoinsByItself() async throws {
            try await Harness.withoutPins {
                let host = EnrollFlowStub.newHost()
                let storage = Harness.storage()
                defer { try? storage.clear() }
                let clock = EnrollFlowClock(try Samples.clock())
                let captured = TokenCapture()
                let result = try await Harness.enroll(
                    challenge: "48h: enroll challenge", enroll: "48h: enroll", device: "timer",
                    storage: storage, host: host, clock: clock.now)
                guard case let .pending(record) = result else {
                    Issue.record("expected a pending request, got \(result)")
                    return
                }
                let model = try Harness.model(record: record, storage: storage, host: host, device: "timer",
                                              clock: clock, captured: captured)
                let utc = DeviceApprovalClock(now: clock.now, locale: Locale(identifier: "en_US_POSIX"),
                                              timeZone: TimeZone(identifier: "UTC")!)
                let deadline = Date(timeIntervalSince1970: 1_900_172_800)
                let waiting = JoiningApprovalPresentation.make(
                    phase: model.phase, notice: model.notice, view: model.view, code: model.comparisonCode,
                    nextPollAt: model.nextPollAt, clock: utc)
                #expect(waiting.deadline == "If nobody approves or cancels it, this phone joins by itself \(utc.moment(deadline)).")
                #expect(waiting.deviceName == "Vector waiting iPhone")
                #expect(waiting.code == model.comparisonCode)

                clock.now = deadline.addingTimeInterval(60)
                let status = try Samples.case("48h: status after the wait")
                let challenge = try Samples.case("48h: collect challenge")
                let collect = try Samples.case("48h: collect")
                EnrollFlowStub.script(host, [status, challenge, collect])
                await model.poll()
                #expect(Array(EnrollFlowStub.sent(host).dropFirst(2)).map(\.path) == [status.path, challenge.path, collect.path])
                #expect(captured.stored == [try #require(collect.object["device_token"] as? String)])
                #expect(model.phase == .completed)
                #expect(storage.load() == nil)
                #expect(EnrollFlowStub.unscripted(host).isEmpty)
            }
        }

        /// A collect reply signed by an account key other than the one this phone
        /// recorded is refused: no token is stored and the recorded key is kept.
        /// Polling stops until the person forgets the recorded key, and the next
        /// collect then completes.
        @Test func aDifferentAccountKeyIsRefusedUntilForgotten() async throws {
            try await Harness.withoutPins {
                let preferences = try #require(SharedPreferences.injected)
                var settings = FedSettings.load(preferences: preferences)
                settings.accountULID = try Samples.account(of: Samples.case("joining: enroll challenge"))
                settings.accountKeyId = "0000000000000000"
                settings.accountSigningPubkeyHex = try Samples.device("approver").ed25519PublicHex
                settings.save(preferences: preferences)
                let host = EnrollFlowStub.newHost()
                let storage = Harness.storage()
                defer { try? storage.clear() }
                let clock = EnrollFlowClock(try Samples.clock())
                let record = try savedRequest(enroll: "joining: enroll", device: "joining", storage: storage, at: clock.now)
                let captured = TokenCapture()
                let model = try Harness.model(record: record, storage: storage, host: host, device: "joining",
                                              clock: clock, captured: captured)
                let active = try Samples.case("joining: status after collect")
                let challenge = try Samples.case("joining: after approval: collect challenge")
                let collect = try Samples.case("joining: collect retried after installation")
                clock.advance(seconds: 60)
                EnrollFlowStub.script(host, [active, challenge, collect])
                await model.poll()
                #expect(EnrollFlowStub.sent(host).count == 3)
                #expect(model.phase == .keyMismatch)
                #expect(captured.stored.isEmpty, "a token was stored from a reply the recorded key doesn't vouch for")
                #expect(FedSettings.load(preferences: preferences).accountKeyId == "0000000000000000", "the recorded key was replaced")
                #expect(storage.load() != nil)

                clock.advance(seconds: 60)
                await model.poll()
                #expect(EnrollFlowStub.sent(host).count == 3, "polling went on after the mismatch")

                model.forgetRecordedAccountKey()
                #expect(model.phase == .approved)
                EnrollFlowStub.script(host, [active, challenge, collect])
                await model.poll()
                #expect(EnrollFlowStub.sent(host).count == 6)
                #expect(captured.stored == [try #require(collect.object["device_token"] as? String)])
                #expect(model.phase == .completed)
                #expect(FedSettings.load(preferences: preferences).accountKeyId == "40fefcca3d6008d2")
                #expect(EnrollFlowStub.unscripted(host).isEmpty)
            }
        }

        /// A request cancelled elsewhere ends the wait and removes the request:
        /// a collect challenge after cancellation is refused with
        /// `409 enrollment_cancelled`.
        @Test func aCancelledRequestEndsTheWait() async throws {
            let host = EnrollFlowStub.newHost()
            let storage = Harness.storage()
            defer { try? storage.clear() }
            let clock = EnrollFlowClock(try Samples.clock())
            let record = try savedRequest(enroll: "withdrawing: enroll", device: "withdrawing", storage: storage, at: clock.now)
            let model = try Harness.model(record: record, storage: storage, host: host, device: "withdrawing",
                                          clock: clock, captured: TokenCapture())
            EnrollFlowStub.script(host, [try Samples.case("withdrawing: status after cancel")])
            clock.advance(seconds: 60)
            await model.poll()
            #expect(EnrollFlowStub.sent(host).count == 1)
            #expect(model.phase == .ended(.cancelled))
            #expect(storage.load() == nil)
        }
    }
}
