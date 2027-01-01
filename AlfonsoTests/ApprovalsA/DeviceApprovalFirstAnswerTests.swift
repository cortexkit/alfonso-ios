import Foundation
import Testing
@testable import Alfonso
import SubcFed
@testable import AlfonsoTestSupport

/// A phone without an approval key: the person's first answer sets the key up
/// and then sends the decision, and nothing is ever decided twice.
@MainActor
struct DeviceApprovalFirstAnswerTests {
    private typealias S = DeviceApprovalScreenSamples

    private static let registerChallengePath = "/v1/device-action-keys/challenge"
    private static let registerPath = "/v1/device-action-keys/register"
    private static let approvalPath = "/v1/device/approvals/01ARZ3NDEKTSV4RRFFQ69G5FAW"
    private static let removalPath = "/v1/device/removals/01ARZ3NDEKTSV4RRFFQ69G5FAW"
    private static let code = "8770-3785-4794"

    private let service = FakeDeviceApprovalService()
    private let log = SignerLog()
    private let keys = MemoryActionKeyStore()

    private func screen(keys: MemoryActionKeyStore? = nil, deviceID: String = DeviceApprovalVectors.approverDeviceID) throws
        -> DeviceApprovalScreenModel
    {
        DeviceApprovalScreenModel(center: DeviceApprovalHarness.center(
            service: service, signer: try SoftwareDeviceApprovalSigner.vectors(log: log),
            keys: keys ?? self.keys, deviceID: deviceID))
    }

    /// Queues one registration of the key for the phone `deviceID`.
    private func offerRegistration(deviceID: String = DeviceApprovalVectors.approverDeviceID) async throws {
        var challenge = try DeviceApprovalVectors.challenge("register-enclave")
        challenge["device_id"] = deviceID
        let challengeJSON = String(decoding: try DeviceApprovalVectors.json(challenge), as: UTF8.self)
        for member in ["challenge_id", "nonce", "expires_at_ms"] { challenge.removeValue(forKey: member) }
        let registrationJSON = String(decoding: try DeviceApprovalVectors.json(challenge), as: UTF8.self)
        await service.reply("POST", Self.registerChallengePath, .json(challengeJSON))
        await service.reply("POST", Self.registerPath, .json(registrationJSON))
    }

    private func offerApprovalChallenge() async throws {
        try await service.reply("POST", Self.approvalPath + "/challenge",
                                json: DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
    }

    private func offerApproval() async throws {
        try await offerApprovalChallenge()
        var active = try DeviceApprovalVectors.enrollmentView()
        active["state"] = "active"
        active["state_version"] = "3"
        try await service.reply("POST", Self.approvalPath + "/approve", json: ["enrollment": active])
    }

    private func join() throws -> DeviceApprovalSubject { try S.enrollment { $0["state_version"] = "2" } }

    @Test func theFirstAnswerSetsUpTheKeyAndThenDecidesOnce() async throws {
        let screen = try screen()
        try await offerRegistration()
        try await offerApproval()

        await screen.perform(.approve, on: try join(), codeEntry: Self.code)

        #expect(log.prompts == [DeviceApprovalPromptReason.register, DeviceApprovalPromptReason.approve])
        #expect(log.createdKeys == 1)
        #expect(await service.requests.map(\.path) == [Self.registerChallengePath, Self.registerPath,
                                                       Self.approvalPath + "/challenge", Self.approvalPath + "/approve"])
        #expect(screen.finished.map(\.resolution) == [.decidedHere(.approve)])
        #expect(screen.model.actionKey == .ready(phoneKeyID: DeviceApprovalVectors.approverKeyID))
    }

    @Test func cancellingTheSetUpSendsNoDecisionAndSaysNothing() async throws {
        let screen = try screen()
        let subject = try join()
        try await offerRegistration()
        log.cancelledPrompts = [DeviceApprovalPromptReason.register]

        await screen.perform(.approve, on: subject, codeEntry: Self.code)

        #expect(log.prompts == [DeviceApprovalPromptReason.register])
        #expect(await service.requests.map(\.path) == [Self.registerChallengePath])
        #expect(screen.outcomes.isEmpty && screen.finished.isEmpty && !screen.isWorking(subject))
        #expect(screen.presentation(for: subject, now: S.now).buttons == [.cancel, .approve])
    }

    @Test func cancellingTheDecisionKeepsTheKeyAndTheNextAnswerAsksOnce() async throws {
        let screen = try screen()
        let subject = try join()
        try await offerRegistration()
        try await offerApprovalChallenge()
        log.cancelledPrompts = [DeviceApprovalPromptReason.approve]

        await screen.perform(.approve, on: subject, codeEntry: Self.code)

        #expect(log.prompts == [DeviceApprovalPromptReason.register, DeviceApprovalPromptReason.approve])
        #expect(await service.requests(to: Self.approvalPath + "/approve").isEmpty)
        #expect(screen.outcomes.isEmpty && screen.finished.isEmpty)
        #expect(try keys.load()?.phoneKeyID == DeviceApprovalVectors.approverKeyID)
        #expect(screen.presentation(for: subject, now: S.now).note == nil)

        log.cancelledPrompts = []
        try await offerApproval()
        await screen.perform(.approve, on: subject, codeEntry: Self.code)

        #expect(log.prompts.dropFirst(2) == [DeviceApprovalPromptReason.approve])
        #expect(log.createdKeys == 1)
        #expect(await service.requests(to: Self.registerPath).count == 1)
        #expect(screen.finished.map(\.resolution) == [.decidedHere(.approve)])
    }

    /// The service doesn't know the key this phone has stored. The phone
    /// tries the action once more and never registers a second key.
    @Test func aSecondRefusalForAMissingKeyEndsIt() async throws {
        let stored = DeviceApprovalHarness.registeredKeys()
        let screen = try screen(keys: stored)
        let subject = try join()
        for _ in 0..<3 {
            await service.reply("POST", Self.approvalPath + "/challenge", .json(#"{"error":"device_approval_required"}"#, status: 403))
        }

        await screen.perform(.approve, on: subject, codeEntry: Self.code)

        #expect(await service.requests.map(\.path) == [Self.approvalPath + "/challenge", Self.approvalPath + "/challenge"])
        #expect(log.prompts.isEmpty && log.createdKeys == 0 && stored.saves == 0)
        #expect(screen.outcomes[subject.id] == .setupRequired)
        #expect(screen.presentation(for: subject, now: S.now).notice == "Your account refused this. Nothing changed.")
        #expect(!screen.isWorking(subject))
    }

    /// The decision was sent and refused. Whatever the reason, it isn't sent again.
    @Test func aSentDecisionIsNeverRepeatedAfterASetUp() async throws {
        let screen = try screen()
        let subject = try join()
        try await offerRegistration()
        for _ in 0..<2 {
            try await offerApprovalChallenge()
            await service.reply("POST", Self.approvalPath + "/approve", .json(#"{"error":"device_approval_required"}"#, status: 403))
        }

        await screen.perform(.approve, on: subject, codeEntry: Self.code)

        #expect(await service.requests(to: Self.approvalPath + "/approve").count == 1)
        #expect(await service.requests(to: Self.registerPath).count == 1)
        #expect(screen.outcomes[subject.id] == .refused(.actionKeyRequired))
    }

    @Test func twoCardsAnsweredAtOnceRegisterOneKey() async throws {
        let screen = try screen()
        let join = try join()
        let removal = DeviceApprovalSubject.removal(DeviceApprovalRemovalCard(
            view: try DeviceApprovalRemovalView(json: DeviceApprovalVectors.json(DeviceApprovalVectors.removalView())),
            noticeID: nil, isThisPhone: false))
        try await offerRegistration()
        try await offerApproval()
        try await service.reply("POST", Self.removalPath + "/challenge", json: DeviceApprovalVectors.challenge("authorize-rendezvous-revoke"))
        var retiring = try DeviceApprovalVectors.removalView()
        retiring["state"] = "retiring"
        retiring["state_version"] = "3"
        try await service.reply("POST", Self.removalPath + "/authorize", json: ["removal": retiring])
        let gate = SecretTestGate()
        await service.holdNextReply("POST", Self.registerPath, on: gate)

        let first = Task { await screen.perform(.approve, on: join, codeEntry: Self.code) }
        await gate.waitUntilEntered()
        let second = Task { await screen.perform(.authorizeRemoval, on: removal, codeEntry: Self.code) }
        // Nothing suspends between marking the card and waiting for the set-up.
        while !screen.isWorking(removal) { await Task.yield() }
        await gate.release()
        await first.value
        await second.value

        #expect(log.createdKeys == 1)
        #expect(log.prompts.filter { $0 == DeviceApprovalPromptReason.register }.count == 1)
        for path in [Self.registerChallengePath, Self.registerPath, Self.approvalPath + "/approve", Self.removalPath + "/authorize"] {
            #expect(await service.requests(to: path).count == 1, "\(path)")
        }
        #expect(screen.finished.count == 2 && screen.outcomes.isEmpty)
    }

    @Test func aFailedSetUpSaysWhyAndTheNextAnswerTriesAgain() async throws {
        let screen = try screen()
        let subject = try join()
        keys.failSave = true

        await screen.perform(.approve, on: subject, codeEntry: Self.code)

        #expect(await service.requests.isEmpty)
        #expect(screen.outcomes[subject.id] == .setupFailed(.keyUnavailable))
        #expect(screen.presentation(for: subject, now: S.now).notice == "This phone couldn't make a key for approvals.")

        keys.failSave = false
        try await offerRegistration()
        try await offerApproval()
        await screen.perform(.approve, on: subject, codeEntry: Self.code)
        #expect(screen.finished.map(\.resolution) == [.decidedHere(.approve)])
    }

    /// The account holds another key for this phone: the card says so by
    /// itself, and no second key is made.
    @Test func aKeyConflictDuringSetUpEndsWithoutADecision() async throws {
        let screen = try screen()
        let subject = try join()
        await service.reply("POST", Self.registerChallengePath, .json(#"{"error":"phone_action_key_conflict"}"#, status: 409))

        await screen.perform(.approve, on: subject, codeEntry: Self.code)

        #expect(await service.requests.map(\.path) == [Self.registerChallengePath])
        #expect(log.prompts.isEmpty && log.createdKeys == 1)
        let shown = screen.presentation(for: subject, now: S.now)
        #expect(shown.notice == nil && shown.buttons.isEmpty)
        #expect(shown.note == "This phone can't answer this until it's added to your account again.")
    }

    /// A phone that never approved anything leaves with the key it joined with: one check, and no new key only to leave.
    @Test func removingThisPhoneNeedsNoApprovalKey() async throws {
        let screen = try screen(deviceID: DeviceApprovalVectors.registeringDeviceID)
        let challenge = DeviceApprovalVectors.selfRemovalChallenge(byDeviceKey: true)
        try await service.reply("POST", "/v1/device/removals/self/challenge", json: challenge.json)
        var removal = try DeviceApprovalVectors.removalView()
        removal["removal_id"] = "01ARZ3NDEKTSV4RRFFQ69G5FB1"
        removal["state"] = "retiring"
        removal["state_version"] = "1"
        removal["external_cleanup_pending"] = true
        try await service.reply("POST", "/v1/device/removals/self", json: ["removal": removal])

        await screen.removeThisPhone()

        #expect(screen.removePhoneOutcome == .done && !screen.isRemovingPhone)
        #expect(log.prompts == [DeviceApprovalPromptReason.removeThisPhone] && log.createdKeys == 0)
        let asked = try #require(await service.requests(to: "/v1/device/removals/self/challenge").first?.body)
        #expect((try JSONSerialization.jsonObject(with: Data(asked.utf8)) as? [String: String])?["actor_key_id"] == "-")
        let posted = try #require(await service.requests(to: "/v1/device/removals/self").first)
        let body = try #require(posted.body)
        let signature = try #require((try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: String])?["signature"])
        try DeviceApprovalVerifier.verifyEd25519(
            signatureHex: signature, transcript: Data(challenge.transcript.utf8),
            publicKeyHex: DeviceApprovalVectors.companionKey().publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined())
        #expect(posted.bearer == nil)
    }

    /// The account gives one answer for a phone that's gone and for one whose approval key it knows but the phone has lost.
    @Test(arguments: [true, false]) func aPhoneThatIsNotFoundIsOnlyGoneWhenItsTokenEnded(gone: Bool) async throws {
        let device = DeviceApprovalVectors.registeringDeviceID
        let center = DeviceApprovalHarness.center(
            service: service, signer: try SoftwareDeviceApprovalSigner.vectors(log: log), keys: keys, deviceID: device, confirmsRemoval: gone)
        let screen = DeviceApprovalScreenModel(center: center)
        await service.reply("POST", "/v1/device/removals/self/challenge", .json(#"{"error":"removal_not_found"}"#, status: 404))
        await service.reply("GET", "/v1/device/removals", gone ? .json(#"{"error":"revoked"}"#, status: 401) : .json(#"{"removals":[],"cursor":null}"#))

        await screen.removeThisPhone()

        #expect(screen.removePhoneOutcome == (gone ? .settled : .onlyFromAnotherDevice))
        #expect(log.prompts.isEmpty)
        if !gone {
            #expect(DeviceApprovalRemovePhonePresentation.outcomeLine(.onlyFromAnotherDevice)
                == "This phone can't remove itself any more. Remove it on another device.")
        }
    }

    /// Without an answer nobody knows whether the phone is still in the account, so nothing of it is deleted.
    @Test func aPhoneThatIsNotFoundStaysWhenTheAccountCantBeAsked() async throws {
        let screen = try screen(deviceID: DeviceApprovalVectors.registeringDeviceID)
        await service.reply("POST", "/v1/device/removals/self/challenge", .json(#"{"error":"removal_not_found"}"#, status: 404))
        await service.reply("GET", "/v1/device/removals", .failure(.notSent))

        await screen.removeThisPhone()

        #expect(screen.removePhoneOutcome == .failed(.unreachable))
    }

    /// The answer to an earlier registration was lost, so the account may know the key, and only that one could sign then.
    @Test func removingThisPhoneSaysWhyTheKeyCouldntBeSetUp() async throws {
        let made = MemoryActionKeyStore(DeviceApprovalStoredActionKey(
            keyData: try DeviceApprovalVectors.actionKey().rawRepresentation, publicKeyHex: try SoftwareDeviceApprovalSigner.vectors().publicKeyHex))
        let screen = try screen(keys: made)
        await service.reply("POST", Self.registerChallengePath, .json(#"{"error":"phone_action_key_conflict"}"#, status: 409))

        await screen.removeThisPhone()

        let outcome = try #require(screen.removePhoneOutcome)
        #expect(outcome == .setupFailed(.successorRequired))
        #expect(DeviceApprovalRemovePhonePresentation.outcomeLine(outcome)
            == "This phone can't answer requests until it's added to your account again.")
        #expect(DeviceApprovalRemovePhonePresentation.outcomeLine(.setupFailed(.keyUnavailable))
            == "This phone couldn't make a key for approvals.")
        #expect(await service.requests.map(\.path) == [Self.registerChallengePath])
    }
}
