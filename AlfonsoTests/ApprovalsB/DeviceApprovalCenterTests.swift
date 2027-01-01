import CryptoKit
import Foundation
import os
import Testing
@testable import Alfonso
import SubcFed
@testable import AlfonsoTestSupport

/// The phone's device-approval actions, action-key setup and push taps,
/// against a stand-in service and the vectors' software keys.
@MainActor
struct DeviceApprovalCenterTests {
    private let service = FakeDeviceApprovalService()
    private let log = SignerLog()

    private static let enrollmentID = "01ARZ3NDEKTSV4RRFFQ69G5FAW"
    private static let approvePath = "/v1/device/approvals/01ARZ3NDEKTSV4RRFFQ69G5FAW/approve"
    private static let challengePath = "/v1/device/approvals/01ARZ3NDEKTSV4RRFFQ69G5FAW/challenge"

    private func center(
        keys: MemoryActionKeyStore = DeviceApprovalHarness.registeredKeys(),
        model: DeviceApprovalModel = DeviceApprovalModel(),
        deviceID: String = DeviceApprovalVectors.approverDeviceID,
        control: DeviceApprovalControlState = DeviceApprovalControlState(capabilities: nil, noticesHandled: false),
        interactions: AgentInteractions = AgentInteractions(deleteAll: {}),
        confirmsRemoval: Bool = false,
        leaveAccount: @escaping @Sendable () async -> Void = {}
    ) throws -> DeviceApprovalCenter {
        DeviceApprovalHarness.center(
            service: service, signer: try SoftwareDeviceApprovalSigner.vectors(log: log),
            keys: keys, model: model, deviceID: deviceID, control: control, interactions: interactions,
            confirmsRemoval: confirmsRemoval, leaveAccount: leaveAccount)
    }

    private func activeView() throws -> [String: Any] {
        var view = try DeviceApprovalVectors.enrollmentView()
        view["state"] = "active"
        view["state_version"] = "3"
        return view
    }

    // MARK: Approve

    /// Approve fetches a challenge for the card, signs it once (one Face ID
    /// prompt) with fixed prompt text, and posts exactly the challenge id and
    /// a low-S P1363 signature over the vector's transcript.
    @Test func approveSignsOnceAndPostsTheProof() async throws {
        let model = DeviceApprovalModel()
        let card = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)
        try await service.reply("POST", Self.challengePath, json: DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
        try await service.reply("POST", Self.approvePath, json: ["enrollment": activeView()])

        let outcome = try await center(model: model).approve(card)

        #expect(outcome == .done)
        #expect(log.actionSignatures == 1)
        #expect(log.reasons == [DeviceApprovalPromptReason.approve])
        #expect(model.enrollments.isEmpty)
        let posted = try #require(await service.requests(to: Self.approvePath).first)
        #expect(posted.bearer == "device-token")
        let body = try #require(posted.body)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: String])
        #expect(Array(object.keys).sorted() == ["challenge_id", "signature"])
        #expect(body.hasPrefix(#"{"challenge_id":"01ARZ3NDEKTSV4RRFFQ69G5FAX","signature":""#))
        let row = try DeviceApprovalVectors.phoneRow("approve-rendezvous-addition")
        try DeviceApprovalVerifier.verifyP256(
            signatureHex: try #require(object["signature"]),
            transcript: Data(try #require(row["transcript"] as? String).utf8),
            publicKeyHex: try #require(row["public_key_hex"] as? String))
    }

    /// A challenge whose predecessor differs from the card's is refused
    /// before anything is signed, and the card is re-read.
    @Test func aChangedPredecessorIsNeverSigned() async throws {
        let model = DeviceApprovalModel()
        let card = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)
        try await service.reply("POST", Self.challengePath, json: DeviceApprovalVectors.challenge("approve-rendezvous-replacement"))

        let outcome = try await center(model: model).approve(card)

        #expect(outcome == .cardChanged)
        #expect(log.actionSignatures == 0)
        #expect(await service.requests(to: Self.approvePath).isEmpty)
        #expect(await service.requests(to: "/v1/device/approvals").count == 1)
    }

    /// SubcFed's predecessor-bound check refuses with `predecessor_mismatch`
    /// before user presence is asked for.
    @Test func thePresentedViewBindsThePredecessor() throws {
        let challenge = try ActionChallenge(json: DeviceApprovalVectors.json(
            DeviceApprovalVectors.challenge("approve-rendezvous-replacement")))
        let shown = try DeviceApprovalEnrollmentView(json: DeviceApprovalVectors.json(DeviceApprovalVectors.enrollmentView()))
        #expect(throws: DeviceApprovalError(code: .predecessorMismatch, field: "predecessor")) {
            try challenge.requirePresentedView(shown)
        }
    }

    // MARK: Action key

    /// With no key on the phone, an action asks for the set-up without asking
    /// the service; `device_approval_required` for a challenge does the same.
    @Test func noActionKeyAsksForSetup() async throws {
        let model = DeviceApprovalModel()
        let card = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)
        #expect(try await center(keys: MemoryActionKeyStore(), model: model).approve(card) == .setupRequired)
        #expect(await service.requests.isEmpty)

        await service.reply("POST", Self.challengePath, .json(#"{"error":"device_approval_required"}"#, status: 403))
        #expect(try await center(model: model).approve(card) == .setupRequired)
        #expect(model.actionKey == .setupNeeded)
        #expect(log.actionSignatures == 0)
    }

    /// The same refusal of a sent decision isn't `setupRequired`, which would
    /// let the caller send the decision again.
    @Test(arguments: [false, true])
    func aSentDecisionNeverAsksForSetup(firstAnswerLost: Bool) async throws {
        let model = DeviceApprovalModel()
        let card = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)
        try await service.reply("POST", Self.challengePath, json: DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
        if firstAnswerLost { await service.reply("POST", Self.approvePath, .failure(.outcomeUnknown)) }
        await service.reply("POST", Self.approvePath, .json(#"{"error":"device_approval_required"}"#, status: 403))

        #expect(try await center(model: model).approve(card) == .refused(.actionKeyRequired))
        #expect(await service.requests(to: Self.approvePath).count == (firstAnswerLost ? 2 : 1))
        #expect(log.actionSignatures == 1)
    }

    /// Setup creates one key, registers it with both proofs, and keeps the
    /// account's key id.
    @Test func setupRegistersBothProofs() async throws {
        let keys = MemoryActionKeyStore()
        let model = DeviceApprovalModel()
        let challenge = try DeviceApprovalVectors.challenge("register-enclave")
        try await service.reply("POST", "/v1/device-action-keys/challenge", json: DeviceApprovalVectors.challenge("register-enclave"))
        var registration = challenge
        for member in ["challenge_id", "nonce", "expires_at_ms"] { registration.removeValue(forKey: member) }
        try await service.reply("POST", "/v1/device-action-keys/register", json: registration)

        let outcome = try await center(keys: keys, model: model, deviceID: DeviceApprovalVectors.registeringDeviceID).setUpApprovals()

        #expect(outcome == .ready)
        #expect(model.actionKey == .ready(phoneKeyID: "01ARZ3NDEKTSV4RRFFQ69G5FAW"))
        #expect(try keys.load()?.phoneKeyID == "01ARZ3NDEKTSV4RRFFQ69G5FAW")
        #expect(log.createdKeys == 1)
        #expect(log.actionSignatures == 1)
        #expect(log.companionSignatures == 1)
        let body = try #require(await service.requests(to: "/v1/device-action-keys/register").first?.body)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: String])
        #expect(body.hasPrefix(#"{"challenge_id":"01ARZ3NDEKTSV4RRFFQ69G5FAX","ed25519_sig_hex":""#))
        #expect(Array(object.keys).sorted() == ["challenge_id", "ed25519_sig_hex", "p256_sig_hex"])
        let device = try DeviceApprovalVectors.phoneRow("register-device")
        let enclave = try DeviceApprovalVectors.phoneRow("register-enclave")
        try DeviceApprovalVerifier.verifyEd25519(
            signatureHex: try #require(object["ed25519_sig_hex"]),
            transcript: Data(try #require(device["transcript"] as? String).utf8),
            publicKeyHex: try #require(device["public_key_hex"] as? String))
        try DeviceApprovalVerifier.verifyP256(
            signatureHex: try #require(object["p256_sig_hex"]),
            transcript: Data(try #require(enclave["transcript"] as? String).utf8),
            publicKeyHex: try #require(enclave["public_key_hex"] as? String))
    }

    @Test func aCrashAfterCreationCannotLeaveARegisteredUnsavedKey() async throws {
        let keys = MemoryActionKeyStore()
        keys.failSave = true
        #expect(try await center(keys: keys).setUpApprovals() == .keyUnavailable)
        #expect(log.createdKeys == 1)
        #expect(try keys.load() == nil)
        #expect(await service.requests.isEmpty)

        // A new launch may create a key only because nothing was saved or registered.
        keys.failSave = false
        #expect(try await center(keys: keys).setUpApprovals() == .failed(.unreachable))
        #expect(log.createdKeys == 2)
        #expect(try keys.load()?.phoneKeyID == nil)
        #expect(try keys.load() != nil)
        #expect(await service.requests(to: "/v1/device-action-keys/register").isEmpty)
    }

    @Test func aCrashAfterSavingRestoresTheSameKeyBeforeRegistration() async throws {
        let keys = MemoryActionKeyStore()
        // Stopping at the challenge leaves the newly saved key unregistered.
        #expect(try await center(keys: keys).setUpApprovals() == .failed(.unreachable))
        let saved = try #require(try keys.load())
        #expect(saved.phoneKeyID == nil)
        try await queueRegistration()

        let relaunched = try center(keys: keys, deviceID: DeviceApprovalVectors.registeringDeviceID)
        #expect(await relaunched.setUpApprovals() == .ready)
        #expect(log.createdKeys == 1)
        #expect(log.restoredKeyData == [saved.keyData])
        #expect(try keys.load()?.keyData == saved.keyData)
        let challenges = await service.requests(to: "/v1/device-action-keys/challenge")
        #expect(challenges.count == 2)
        #expect(challenges[0].body == challenges[1].body)
    }

    @Test func aRelaunchAfterALostRegistrationUsesTheSavedKeyAndAFreshChallenge() async throws {
        let keys = MemoryActionKeyStore()
        try await service.reply("POST", "/v1/device-action-keys/challenge",
                                json: DeviceApprovalVectors.challenge("register-enclave"))
        for _ in 0..<2 {
            await service.reply("POST", "/v1/device-action-keys/register", .failure(.outcomeUnknown))
        }
        #expect(try await center(keys: keys, deviceID: DeviceApprovalVectors.registeringDeviceID)
            .setUpApprovals() == .outcomeUnknown)
        let saved = try #require(try keys.load())
        #expect(saved.phoneKeyID == nil)

        let freshID = "01ARZ3NDEKTSV4RRFFQ69G5FAY"
        try await queueRegistration(challengeID: freshID)
        #expect(try await center(keys: keys, deviceID: DeviceApprovalVectors.registeringDeviceID)
            .setUpApprovals() == .ready)
        #expect(log.createdKeys == 1)
        #expect(log.restoredKeyData == [saved.keyData])
        #expect(log.actionSignatures == 2)
        #expect(try keys.load()?.keyData == saved.keyData)
        let challenges = await service.requests(to: "/v1/device-action-keys/challenge")
        #expect(challenges.count == 2)
        #expect(challenges[0].body == challenges[1].body)
        let posts = await service.requests(to: "/v1/device-action-keys/register")
        #expect(posts.count == 3)
        #expect(posts[0].body == posts[1].body)
        let freshBody = try #require(posts.last?.body)
        let object = try JSONSerialization.jsonObject(with: Data(freshBody.utf8)) as? [String: String]
        #expect(object?["challenge_id"] == freshID)
    }

    @Test func anUnreadableSavedKeyNeverCreatesAReplacement() async throws {
        let keys = DeviceApprovalHarness.registeredKeys()
        keys.failLoad = true
        #expect(try await center(keys: keys).setUpApprovals() == .keyUnavailable)
        #expect(log.createdKeys == 0)
        #expect(await service.requests.isEmpty)
    }

    @Test func aRefusedRestorationKeepsTheSavedKeyAndOffersNoSilentReplacement() async throws {
        let signerKey = try SoftwareDeviceApprovalSigner.vectors().createActionKey()
        let stored = DeviceApprovalStoredActionKey(keyData: signerKey.dataRepresentation, publicKeyHex: signerKey.p256PublicKeyHex)
        let keys = MemoryActionKeyStore(stored)
        var signer = try SoftwareDeviceApprovalSigner.vectors(log: log)
        signer.restorationError = DeviceApprovalError(code: .keyRestorationFailed, field: "action_key")
        let approvals = DeviceApprovalHarness.center(service: service, signer: signer, keys: keys)
        #expect(await approvals.setUpApprovals() == .keyUnavailable)
        #expect(await approvals.setUpApprovals() == .keyUnavailable)
        #expect(try keys.load() == stored)
        #expect(keys.saves == 0)
        #expect(log.createdKeys == 0)
        #expect(log.actionSignatures == 0)
        #expect(await service.requests.isEmpty)
    }

    @Test func productionRestorationOnASimulatorNeverFallsBackToANewKey() async throws {
        #if targetEnvironment(simulator)
        let key = try SoftwareDeviceApprovalSigner.vectors().createActionKey()
        let stored = DeviceApprovalStoredActionKey(keyData: key.dataRepresentation, publicKeyHex: key.p256PublicKeyHex)
        let keys = MemoryActionKeyStore(stored)
        let approvals = DeviceApprovalCenter(
            model: DeviceApprovalModel(), calls: DeviceApprovalCalls(transport: service, bearer: { "device-token" }),
            signer: SecureEnclaveDeviceApprovalSigner(), keys: keys,
            identity: { DeviceApprovalIdentity(account: DeviceApprovalVectors.account, deviceID: DeviceApprovalVectors.registeringDeviceID) },
            forgetTapKey: { Issue.record("Setting up approvals deleted the tap key") },
            connectControl: { DeviceApprovalControlState(capabilities: nil, noticesHandled: false) })
        #expect(await approvals.setUpApprovals() == .keyUnavailable)
        #expect(try keys.load() == stored)
        #expect(keys.saves == 0)
        #expect(await service.requests.isEmpty)
        #endif
    }

    private func queueRegistration(challengeID: String? = nil) async throws {
        var challenge = try DeviceApprovalVectors.challenge("register-enclave")
        if let challengeID {
            challenge["challenge_id"] = challengeID
        }
        let challengeJSON = String(decoding: try DeviceApprovalVectors.json(challenge), as: UTF8.self)
        await service.reply("POST", "/v1/device-action-keys/challenge", .json(challengeJSON))
        for member in ["challenge_id", "nonce", "expires_at_ms"] { challenge.removeValue(forKey: member) }
        let registrationJSON = String(decoding: try DeviceApprovalVectors.json(challenge), as: UTF8.self)
        await service.reply("POST", "/v1/device-action-keys/register", .json(registrationJSON))
    }

    /// `phone_action_key_conflict` means the account holds a key this phone
    /// lacks. Setup reports successor enrollment and never tries again with a
    /// new key, even after the app restarts.
    @Test func aKeyConflictNeverRetriesWithANewKey() async throws {
        let keys = MemoryActionKeyStore()
        await service.reply("POST", "/v1/device-action-keys/challenge", .json(#"{"error":"phone_action_key_conflict"}"#, status: 409))
        let first = try center(keys: keys, deviceID: DeviceApprovalVectors.registeringDeviceID)
        #expect(await first.setUpApprovals() == .successorRequired)
        #expect(await first.setUpApprovals() == .successorRequired)
        let relaunched = try center(keys: keys, deviceID: DeviceApprovalVectors.registeringDeviceID)
        #expect(await relaunched.setUpApprovals() == .successorRequired)
        await relaunched.refresh()
        #expect(relaunched.model.actionKey == .successorRequired)
        #expect(log.createdKeys == 1)
        #expect(await service.requests(to: "/v1/device-action-keys/challenge").count == 1)
        #expect(log.actionSignatures == 0)
    }

    // MARK: Lost answers

    /// An approval whose answer was lost goes out once more, byte for byte, and
    /// the service answers it with what it stored. Nobody signs again.
    @Test func aLostApprovalGetsItsStoredAnswer() async throws {
        let model = DeviceApprovalModel()
        let card = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)
        try await service.reply("POST", Self.challengePath, json: DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
        await service.reply("POST", Self.approvePath, .failure(.outcomeUnknown))
        try await service.reply("POST", Self.approvePath, json: ["enrollment": activeView()])

        #expect(try await center(model: model).approve(card) == .done)
        let posts = await service.requests(to: Self.approvePath)
        #expect(posts.count == 2)
        #expect(posts.first == posts.last)
        #expect(log.actionSignatures == 1)
        #expect(await service.requests(to: "/v1/device/approvals").isEmpty)
    }

    /// When the repeat isn't answered either, the pending list is re-read, and
    /// a still-pending card means that the approval didn't land.
    @Test func anApprovalLostTwiceIsReRead() async throws {
        let model = DeviceApprovalModel()
        let view = try DeviceApprovalVectors.enrollmentView()
        let card = try DeviceApprovalHarness.enrollmentCard(view, model: model)
        try await service.reply("POST", Self.challengePath, json: DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
        for _ in 0..<2 { await service.reply("POST", Self.approvePath, .failure(.outcomeUnknown)) }
        try await service.reply("GET", "/v1/device/approvals", json: ["enrollments": [view], "cursor": NSNull()])

        #expect(try await center(model: model).approve(card) == .notRecorded)
        #expect(await service.requests(to: Self.approvePath).count == 2)
        #expect(model.enrollments.count == 1)
    }

    @Test func aLostApprovalThatLandedIsSettled() async throws {
        let model = DeviceApprovalModel()
        let card = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)
        try await service.reply("POST", Self.challengePath, json: DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
        // A success reply that can't be read leaves the outcome open too.
        for _ in 0..<2 { await service.reply("POST", Self.approvePath, .json("<html>bad gateway</html>", status: 502)) }
        try await service.reply("GET", "/v1/device/approvals", json: ["enrollments": [], "cursor": NSNull()])

        #expect(try await center(model: model).approve(card) == .settled)
        #expect(model.enrollments.isEmpty)
    }

    /// The repeat didn't even leave the phone. The first post may still have
    /// landed, so this isn't "couldn't reach your account".
    @Test func aLostApprovalThatCantBeReReadStaysUnknown() async throws {
        let model = DeviceApprovalModel()
        let card = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)
        try await service.reply("POST", Self.challengePath, json: DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
        await service.reply("POST", Self.approvePath, .failure(.outcomeUnknown))
        await service.reply("POST", Self.approvePath, .failure(.notSent))

        #expect(try await center(model: model).approve(card) == .outcomeUnknown)
    }

    /// The first post never arrived and its challenge expired meanwhile:
    /// nothing was decided, so the person can simply answer again.
    @Test func aRepeatThatExpiredDecidedNothing() async throws {
        let model = DeviceApprovalModel()
        let card = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)
        try await service.reply("POST", Self.challengePath, json: DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
        await service.reply("POST", Self.approvePath, .failure(.outcomeUnknown))
        await service.reply("POST", Self.approvePath, .json(#"{"error":"challenge_expired"}"#, status: 409))

        #expect(try await center(model: model).approve(card) == .refused(.challengeExpired))
    }

    /// Waiting doesn't help an account without room for one more device, so it
    /// isn't told as "busy". The request stays, to be approved again.
    @Test func anApprovalForAFullAccountSaysSo() async throws {
        let model = DeviceApprovalModel()
        let card = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)
        try await service.reply("POST", Self.challengePath, json: DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
        await service.reply("POST", Self.approvePath, .json(#"{"error":"activation_pending","retry_after_s":5}"#, status: 503))

        let outcome = try await center(model: model).approve(card)
        #expect(outcome == .refused(.accountFull))
        #expect(DeviceApprovalCardPresentation.noticeLine(outcome)?.contains("no room for another device") == true)
        #expect(model.enrollments.count == 1)
    }

    /// `enrollment_conflict` means that the card changed. One that is gone was
    /// answered or withdrawn; one still listed has to be confirmed again.
    @Test(arguments: [true, false])
    func aConflictTellsAChangedCardFromAnAnsweredOne(listed: Bool) async throws {
        let model = DeviceApprovalModel()
        let card = try DeviceApprovalHarness.enrollmentCard(try DeviceApprovalVectors.enrollmentView(), model: model)
        try await service.reply("POST", Self.challengePath, json: DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
        await service.reply("POST", Self.approvePath, .json(#"{"error":"enrollment_conflict"}"#, status: 409))
        let changed = try DeviceApprovalVectors.enrollmentView(version: "3")
        try await service.reply("GET", "/v1/device/approvals", json: ["enrollments": listed ? [changed] : [], "cursor": NSNull()])

        #expect(try await center(model: model).approve(card) == (listed ? .cardChanged : .settled))
        #expect(await service.requests(to: Self.approvePath).count == 1)
    }

    /// `removal_conflict` means that the removal is stored; the same request
    /// again finishes it. The page never says that nothing was removed.
    @Test(arguments: ["finished", "listed", "unread"])
    func aStoredRemovalIsFinishedOrSaidToBeStored(ending: String) async throws {
        let path = "/v1/device/removals/01ARZ3NDEKTSV4RRFFQ69G5FAW"
        let model = DeviceApprovalModel()
        model.replaceRemovals([try DeviceApprovalRemovalView(json: DeviceApprovalVectors.json(DeviceApprovalVectors.removalView()))])
        let card = try #require(model.removals.first)
        var retiring = try DeviceApprovalVectors.removalView()
        retiring["state"] = "retiring"
        retiring["state_version"] = "3"
        retiring["external_cleanup_pending"] = true
        try await service.reply("POST", path + "/challenge", json: DeviceApprovalVectors.challenge("authorize-rendezvous-revoke"))
        await service.reply("POST", path + "/authorize", .json(#"{"error":"removal_conflict"}"#, status: 409))
        if ending == "finished" {
            try await service.reply("POST", path + "/authorize", json: ["removal": retiring])
        } else {
            await service.reply("POST", path + "/authorize", .json(#"{"error":"removal_conflict"}"#, status: 409))
        }
        if ending == "listed" {
            try await service.reply("GET", "/v1/device/removals", json: ["removals": [retiring], "cursor": NSNull()])
        }

        let outcome = try await center(model: model).authorizeRemoval(card)
        #expect(outcome == ["finished": .done, "listed": .settled, "unread": .removalStored][ending])
        let posts = await service.requests(to: path + "/authorize")
        #expect(posts.count == 2)
        #expect(posts.first == posts.last)
        #expect(log.actionSignatures == 1)
    }

    /// A merge veto whose answer was lost twice re-reads the held merges.
    @Test func aLostVetoReReadsTheMerge() async throws {
        let model = DeviceApprovalModel()
        model.applyMerge(try DeviceApprovalMergeView(json: DeviceApprovalVectors.json(DeviceApprovalVectors.mergeView())))
        let card = try #require(model.merges.first)
        try await service.reply("POST", "/v1/device/merges/01ARZ3NDEKTSV4RRFFQ69G5FAW/challenge",
                                json: DeviceApprovalVectors.challenge("merge-cancel"))
        for _ in 0..<2 {
            await service.reply("POST", "/v1/device/merges/01ARZ3NDEKTSV4RRFFQ69G5FAW/cancel", .failure(.outcomeUnknown))
        }
        var cancelled = try DeviceApprovalVectors.mergeView()
        cancelled["state"] = "cancelled"
        cancelled["state_version"] = "2"
        try await service.reply("GET", "/v1/device/merges/01ARZ3NDEKTSV4RRFFQ69G5FAW", json: ["merge": cancelled])

        #expect(try await center(model: model).vetoMerge(card) == .settled)
        #expect(await service.requests(to: "/v1/device/merges/01ARZ3NDEKTSV4RRFFQ69G5FAW/cancel").count == 2)
        #expect(model.merges.isEmpty)
        #expect(log.reasons == [DeviceApprovalPromptReason.vetoMerge])
    }

    /// A registration whose answer was lost has no read route; the identical
    /// signed bytes are sent once more, which the service answers with the
    /// registration it already committed. No second signature, no new key.
    @Test func aLostRegistrationReplaysTheSameBytes() async throws {
        let keys = MemoryActionKeyStore()
        let challenge = try DeviceApprovalVectors.challenge("register-enclave")
        try await service.reply("POST", "/v1/device-action-keys/challenge", json: DeviceApprovalVectors.challenge("register-enclave"))
        await service.reply("POST", "/v1/device-action-keys/register", .failure(.outcomeUnknown))
        var registration = challenge
        for member in ["challenge_id", "nonce", "expires_at_ms"] { registration.removeValue(forKey: member) }
        try await service.reply("POST", "/v1/device-action-keys/register", json: registration)

        let outcome = try await center(keys: keys, deviceID: DeviceApprovalVectors.registeringDeviceID).setUpApprovals()

        #expect(outcome == .ready)
        let posts = await service.requests(to: "/v1/device-action-keys/register")
        #expect(posts.count == 2)
        #expect(posts[0].body == posts[1].body)
        #expect(log.actionSignatures == 1)
        #expect(log.createdKeys == 1)
    }

    // MARK: Removals

    @Test func authorizingARemovalSignsTheRemovalChallenge() async throws {
        let model = DeviceApprovalModel()
        model.replaceRemovals([try DeviceApprovalRemovalView(json: DeviceApprovalVectors.json(DeviceApprovalVectors.removalView()))])
        let card = try #require(model.removals.first)
        try await service.reply("POST", "/v1/device/removals/01ARZ3NDEKTSV4RRFFQ69G5FAW/challenge",
                                json: DeviceApprovalVectors.challenge("authorize-rendezvous-revoke"))
        var decided = try DeviceApprovalVectors.removalView()
        decided["state"] = "retiring"
        decided["state_version"] = "3"
        try await service.reply("POST", "/v1/device/removals/01ARZ3NDEKTSV4RRFFQ69G5FAW/authorize", json: ["removal": decided])

        #expect(try await center(model: model).authorizeRemoval(card) == .done)
        #expect(model.removals.isEmpty)
        #expect(log.reasons == [DeviceApprovalPromptReason.authorizeRemoval])
        #expect(await service.requests(to: "/v1/device/removals/01ARZ3NDEKTSV4RRFFQ69G5FAW/challenge").first?.body
            == #"{"action":"authorize","removal_version":"2","target_approval_fingerprint":"8b5391699779104ad11d3b6f1eac7bd57ff27610650560a3177a3da8b9dc8dd9"}"#)
    }

    @Test func authorizingATokenReplacementSignsWithTheReplacementPrompt() async throws {
        var rotating = try DeviceApprovalVectors.removalView()
        rotating["kind"] = "rotate-token"
        let model = DeviceApprovalModel()
        model.replaceRemovals([try DeviceApprovalRemovalView(json: DeviceApprovalVectors.json(rotating))])
        let card = try #require(model.removals.first)
        try await service.reply("POST", "/v1/device/removals/01ARZ3NDEKTSV4RRFFQ69G5FAW/challenge",
                                json: DeviceApprovalVectors.challenge("authorize-rendezvous-rotate-token"))
        var decided = try DeviceApprovalVectors.removalView()
        decided["kind"] = "rotate-token"
        decided["state"] = "retiring"
        decided["state_version"] = "3"
        try await service.reply("POST", "/v1/device/removals/01ARZ3NDEKTSV4RRFFQ69G5FAW/authorize", json: ["removal": decided])

        #expect(try await center(model: model).authorizeRemoval(card) == .done)
        #expect(log.reasons == [DeviceApprovalPromptReason.replaceToken])
    }

    /// Removing this phone signs the self-revoke with its own key, sends no
    /// bearer, and drops the action key's reference once the account has it.
    @Test func removingThisPhoneSignsTheSelfRevoke() async throws {
        let keys = DeviceApprovalHarness.registeredKeys()
        let device = DeviceApprovalVectors.registeringDeviceID
        let transcript = try await offerSelfRemoval()
        var removal = try DeviceApprovalVectors.removalView()
        removal["removal_id"] = "01ARZ3NDEKTSV4RRFFQ69G5FB1"
        removal["state"] = "retiring"
        removal["state_version"] = "1"
        removal["external_cleanup_pending"] = true
        try await service.reply("POST", "/v1/device/removals/self", json: ["removal": removal])

        var deletions = 0
        let interactions = AgentInteractions(deleteAll: { deletions += 1 })
        let outcome = try await center(keys: keys, deviceID: device, interactions: interactions).removeThisPhone()

        #expect(outcome == .done)
        #expect(try keys.load() == nil)
        #expect(deletions == 1)
        #expect(log.reasons == [DeviceApprovalPromptReason.removeThisPhone])
        let posted = try #require(await service.requests(to: "/v1/device/removals/self").first)
        #expect(posted.bearer == nil)
        let postedBody = try #require(posted.body)
        let postedObject = try JSONSerialization.jsonObject(with: Data(postedBody.utf8)) as? [String: String]
        let signature = try #require(postedObject?["signature"])
        try DeviceApprovalVerifier.verifyP256(
            signatureHex: signature, transcript: Data(transcript.utf8),
            publicKeyHex: try SoftwareDeviceApprovalSigner.vectors().publicKeyHex)
    }

    /// Queues the challenge for removing this phone and returns the text that
    /// the phone has to sign for it.
    private func offerSelfRemoval() async throws -> String {
        let challenge = DeviceApprovalVectors.selfRemovalChallenge()
        try await service.reply("POST", "/v1/device/removals/self/challenge", json: challenge.json)
        return challenge.transcript
    }

    /// The answer to this phone's own removal was lost, its challenge expired,
    /// and the token stopped working. Only the token's renewal says whether the
    /// account still has this phone.
    @Test(arguments: [true, false])
    func aLostSelfRemovalIsSettledByTheRenewal(removed: Bool) async throws {
        let keys = DeviceApprovalHarness.registeredKeys()
        _ = try await offerSelfRemoval()
        await service.reply("POST", "/v1/device/removals/self", .failure(.outcomeUnknown))
        await service.reply("POST", "/v1/device/removals/self", .json(#"{"error":"challenge_expired"}"#, status: 409))
        await service.reply("GET", "/v1/device/removals", .json(#"{"error":"revoked"}"#, status: 401))

        let cleared = OSAllocatedUnfairLock(initialState: 0)
        let outcome = try await center(keys: keys, deviceID: DeviceApprovalVectors.registeringDeviceID,
                                       confirmsRemoval: removed,
                                       leaveAccount: { cleared.withLock { $0 += 1 } }).removeThisPhone()

        #expect(outcome == (removed ? .settled : .outcomeUnknown))
        #expect(try (keys.load() == nil) == removed)
        #expect(cleared.withLock { $0 } == (removed ? 1 : 0))
        #expect(await service.requests(to: "/v1/device/removals/self").count == 2)
    }

    // MARK: Refresh and opt-in

    @Test func anOlderApprovalListCannotEraseANewerSignedNotice() async throws {
        let model = DeviceApprovalModel()
        let approvals = try center(model: model)
        let line = try DeviceApprovalVectors.notices()[0]
        let key = try #require(line["account_signing_key"] as? [String: String])
        let pin = try RdvAccountSigningKeyPin(keyId: #require(key["key_id"]),
            ed25519PubkeyHex: #require(key["ed25519_pubkey_hex"]))
        let notice = try DeviceApprovalNotice.verify(DeviceApprovalVectors.json(try #require(line["frame"])), pin: pin)
        let gate = SecretTestGate()
        let path = "/v1/device/approvals"
        try await service.reply("GET", path, json: ["enrollments": [], "cursor": NSNull()])
        await service.holdNextReply("GET", path, on: gate)
        let refresh = Task { await approvals.refresh() }
        await gate.waitUntilEntered()
        model.apply(notice)
        #expect(model.enrollments.first?.noticeID == notice.noticeID)
        await gate.release()
        _ = await refresh.value
        #expect(model.enrollments.first?.noticeID == notice.noticeID)
    }

    /// The phone opts in to approval notices once, keeping its other
    /// capabilities, and only when the socket can record and present them.
    @Test func optInHappensOnceAndOnlyWithHandling() async throws {
        for _ in 0..<2 {
            await service.reply("PUT", "/v1/device/capabilities", .json(#"{"ok":true}"#))
        }
        let handled = try center(control: DeviceApprovalControlState(capabilities: ["fed-serve"], noticesHandled: true))
        await handled.refresh()
        await handled.refresh()
        let puts = await service.requests(to: "/v1/device/capabilities")
        #expect(puts.count == 1)
        #expect(puts.first?.body == #"{"capabilities":["account-deletion-v1","device-approval-v1","fed-serve"]}"#)

        let unhandled = try center(control: DeviceApprovalControlState(capabilities: ["fed-serve"], noticesHandled: false))
        await unhandled.refresh()
        #expect(await service.requests(to: "/v1/device/capabilities").count == 1)
    }

    /// An account that doesn't know the notice about an added computer would refuse the whole update. Once it says that it knows it, the
    /// phone asks for it, also in the same launch.
    @Test func theNoticeAboutAnAddedComputerIsAskedForOnceTheAccountKnowsIt() async throws {
        for _ in 0..<2 { await service.reply("PUT", "/v1/device/capabilities", .json(#"{"ok":true}"#)) }
        var knows = false
        let approvals = DeviceApprovalHarness.center(
            service: service, signer: try SoftwareDeviceApprovalSigner.vectors(log: log),
            control: DeviceApprovalControlState(capabilities: ["fed-serve"], noticesHandled: true), knowsAddedComputers: { knows })
        await approvals.refresh()
        knows = true
        await approvals.refresh()
        await approvals.refresh()
        #expect(await service.requests(to: "/v1/device/capabilities").map(\.body) == [
            #"{"capabilities":["account-deletion-v1","device-approval-v1","fed-serve"]}"#,
            #"{"capabilities":["account-deletion-v1","computer-added-v1","device-approval-v1","fed-serve"]}"#,
        ])
    }

    @Test func aCapabilityReplyFaultIsRetriedAndNeverRecordedAsSuccess() async throws {
        let replies: [(String, Int)] = [
            (#"{"ok":true}"#, 204), (#"{"ok":false}"#, 200),
            (#"{"ok":true,"extra":1}"#, 200), ("not JSON", 200),
        ]
        for (body, status) in replies {
            await service.reply("PUT", "/v1/device/capabilities", .json(body, status: status))
        }
        await service.reply("PUT", "/v1/device/capabilities", .json(#"{"ok":true}"#))
        let approvals = try center(control: DeviceApprovalControlState(capabilities: [], noticesHandled: true))
        for _ in 0..<(replies.count + 2) { await approvals.refresh() }
        #expect(await service.requests(to: "/v1/device/capabilities").count == replies.count + 1)
    }

    // MARK: Push

    private static let pushUserInfo: [AnyHashable: Any] = [
        "aps": ["alert": "A security action is waiting for review"],
        "kind": "device-approval-v1",
        "notice_id": "01ARZ3NDEKTSV4RRFFQ69G5FAX",
    ]

    /// A tapped security push is claimed as a notice id only; a push of any
    /// other shape is not one.
    @Test func aSecurityPushIsClaimedByItsNoticeIDOnly() throws {
        let claim = NotificationTapClaim(userInfo: Self.pushUserInfo)
        guard case let .securityNotice(push) = claim else { Issue.record("not claimed: \(claim)"); return }
        #expect(push.kind == "device-approval-v1")
        #expect(push.noticeID == "01ARZ3NDEKTSV4RRFFQ69G5FAX")
        var named = Self.pushUserInfo
        named["device_name"] = "Office computer"
        #expect(NotificationTapClaim(userInfo: named) == .nothing)
        var mutable = Self.pushUserInfo
        mutable["aps"] = ["alert": "A security action is waiting for review", "mutable-content": 1]
        #expect(NotificationTapClaim(userInfo: mutable) == .nothing)
        var otherAlert = Self.pushUserInfo
        otherAlert["aps"] = ["alert": "Approve Office computer now"]
        #expect(NotificationTapClaim(userInfo: otherAlert) == .nothing)
    }

    /// A tap offers nothing until the signed notice is fetched and verified.
    /// With nothing fetched, no card exists; once the verified notice
    /// arrives, its card is the one offered.
    @Test func aPushTapVerifiesBeforeOfferingAnAction() async throws {
        let model = DeviceApprovalModel()
        let push = try #require(DeviceApprovalPushHint.push(in: Self.pushUserInfo))
        let approvals = try center(model: model)

        await approvals.open(push)
        #expect(model.pushOpening?.phase == .unavailable)
        #expect(model.enrollments.isEmpty)

        let line = try DeviceApprovalVectors.notices()[0]
        let key = try #require(line["account_signing_key"] as? [String: String])
        let pin = try RdvAccountSigningKeyPin(keyId: key["key_id"]!, ed25519PubkeyHex: key["ed25519_pubkey_hex"]!)
        let notice = try DeviceApprovalNotice.verify(DeviceApprovalVectors.json(try #require(line["frame"])), pin: pin)
        #expect(notice.noticeID == push.noticeID)
        model.apply(notice)
        #expect(model.pushOpening?.phase == .verified(cardID: .init(family: .approval, operationID: Self.enrollmentID)))
        #expect(model.enrollments.first?.actions == [.approve, .cancel])
    }

    @Test func aPushTapWithReadableListsButNoNoticeOffersNoCard() async throws {
        let model = DeviceApprovalModel()
        try await service.reply("GET", "/v1/device/approvals", json: ["enrollments": [], "cursor": NSNull()])
        try await service.reply("GET", "/v1/device/removals", json: ["removals": [], "cursor": NSNull()])
        try await service.reply("GET", "/v1/device/merges", json: ["merges": [], "cursor": NSNull()])
        try await center(model: model).open(try #require(DeviceApprovalPushHint.push(in: Self.pushUserInfo)))
        #expect(model.pushOpening?.phase == .verified(cardID: nil))
        #expect(model.enrollments.isEmpty)
    }
}
