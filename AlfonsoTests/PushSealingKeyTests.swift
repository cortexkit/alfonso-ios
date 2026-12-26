import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The keypair notifications are sealed to.
///
/// These run against the real keychain under a per-test service, so the
/// create/reuse/repair logic is exercised rather than mocked. They deliberately
/// do NOT name the production access group: the test bundle is a separate binary
/// without the app's entitlement, and the group's actual effect — whether the
/// notification extension can read what the app wrote — is only observable on a
/// device, since the simulator does not enforce access group entitlements.
struct PushSealingKeyTests {
    private func store(_ label: String, accessGroup: String? = nil) -> PushSealingKey {
        PushSealingKey(
            service: "io.cortexkit.alfonso.tests.\(label).\(UUID().uuidString)",
            account: "hpke-recipient-x25519",
            accessGroup: accessGroup)
    }

    private func purge(_ store: PushSealingKey) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: store.serviceForTesting,
            kSecUseDataProtectionKeychain as String: true,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// A first read creates the key, and the same key comes back afterwards.
    ///
    /// Reuse is the property that matters: a store that generated a fresh key
    /// per call would look identical at every call site and would silently
    /// invalidate every notification already sealed to the previous one.
    @Test func theKeyIsCreatedOnceAndReused() throws {
        let subject = store("reuse")
        defer { purge(subject) }

        let first = try subject.privateKey()
        let second = try subject.privateKey()

        #expect(first.rawRepresentation == second.rawRepresentation)
    }

    /// The public half is the hex the enrollment ceremony sends, and it belongs
    /// to the stored private half rather than being independently generated.
    @Test func thePublicHexBelongsToTheStoredKey() throws {
        let subject = store("public")
        defer { purge(subject) }

        let hex = try subject.publicKeyHex()
        let expected = try subject.privateKey().publicKey.rawRepresentation
            .map { String(format: "%02x", $0) }.joined()

        #expect(hex == expected)
        #expect(hex.count == 64, "an X25519 public key is 32 bytes")
    }

    /// The sealing key must not be the transport identity.
    ///
    /// Sealing to the transport key would be cross-protocol reuse, and the two
    /// are adjacent hex strings on one registry row — so this asserts the
    /// service strings cannot collide, which is what would let the keychain
    /// treat them as one item.
    @Test func theSealingKeyDoesNotShareTheTransportKeysService() {
        #expect(PushSealingKey.service != "io.cortexkit.subc.fed")
        #expect(PushSealingKey.service == "io.cortexkit.alfonso.push-seal")
    }

    /// Stored bytes that are not a valid key are reported, not ignored.
    ///
    /// The distinction matters because the two repairs differ: an unusable
    /// stored item needs replacing, while a missing one needs creating, and a
    /// store that quietly returned nil for the first would generate a second key
    /// while the first stayed on disk.
    @Test(arguments: [7, 32])
    func storedBytesThatAreNotAKeyAreReported(_ byteCount: Int) throws {
        let subject = store("corrupt")
        defer { purge(subject) }

        let planted: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: subject.serviceForTesting,
            kSecAttrAccount as String: "hpke-recipient-x25519",
            kSecValueData as String: Data(repeating: 0xAB, count: byteCount),
            kSecUseDataProtectionKeychain as String: true,
        ]
        #expect(SecItemAdd(planted as CFDictionary, nil) == errSecSuccess)

        #expect(throws: PushSealingKey.Failure.corruptStoredKey) {
            _ = try subject.privateKey()
        }
    }

    // NOT COVERED HERE, deliberately: the branch that replaces an item stored
    // under a different access group.
    //
    // Reaching it requires an item that the group-scoped read misses while
    // `SecItemAdd` still reports it as a duplicate — which needs two different
    // access groups, and a test binary can only write under groups it is
    // entitled to. It holds neither the app's entitlement nor its identity, so
    // the state cannot be constructed here at all.
    //
    // It is also the branch whose effect is invisible from inside the app: a
    // readback succeeds whether or not the extension can reach the item. So its
    // verification is a device one — a blob sealed to this key, opened by the
    // extension process — and claiming it under a unit test would be the same
    // false assurance the branch itself exists to prevent.
}

/// The four-step notification-key rotation, exercised against real temporary
/// keychain items and network doubles. No account service is contacted.
@MainActor
struct PushSealingKeyRotationTests {
    private enum Step: String, CaseIterable, Error {
        case generate
        case enroll
        case registerRoute
        case deleteOld
    }

    private func store(_ label: String) -> PushSealingKey {
        PushSealingKey(
            service: "io.cortexkit.alfonso.tests.rotation.\(label).\(UUID().uuidString)",
            account: "hpke-recipient-x25519",
            accessGroup: nil)
    }

    private func purge(_ store: PushSealingKey) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: store.serviceForTesting,
            kSecUseDataProtectionKeychain as String: true,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Generation is failed just after its atomic add; the network doubles fail
    /// at their confirmation boundary, and deletion fails before the keychain
    /// removes anything. At every boundary the old payload still opens and both
    /// private halves remain, so retry never starts by destroying the account
    /// plane's possible current key.
    ///
    /// How the failure is reported depends on which side of enrollment it falls.
    /// Before the account accepts the enrollment the ceremony throws, because
    /// nothing changed. After it, the enrollment stands, so the ceremony returns
    /// it with the failure as an unfinished rotation instead of throwing — a
    /// thrown error there sent the reader back to code entry on an enrolled
    /// device, with the one-time code already spent.
    @Test func everyFailedStepKeepsBothKeysAndReportsFailure() async throws {
        for failedStep in Step.allCases {
            let subject = store(failedStep.rawValue)
            defer { purge(subject) }
            let oldKey = try subject.privateKey()
            let harness = AuthenticatedPushHarness()
            let oldPlaintext = try harness.plaintext(["askId": "ask_before_rotation"])
            let oldPayload = try harness.seal(oldPlaintext, to: oldKey.publicKey)
            var events: [Step] = []
            var accepted = false

            let ceremony = PushSealingKeyRotationCeremony(
                generate: {
                    let rotation = try subject.beginRotation()
                    events.append(.generate)
                    if failedStep == .generate { throw failedStep }
                    return rotation
                },
                enroll: { _ in
                    events.append(.enroll)
                    if failedStep == .enroll { throw failedStep }
                    return "enrolled"
                },
                recordEnrolled: { rotation in
                    try subject.recordEnrolled(publicKeyHex: rotation.newPublicKeyHex)
                },
                enrollmentAccepted: { accepted = true },
                registerPushRoute: { _ in
                    events.append(.registerRoute)
                    if failedStep == .registerRoute { throw failedStep }
                },
                deleteOldKey: { rotation in
                    events.append(.deleteOld)
                    if failedStep == .deleteOld { throw failedStep }
                    try subject.completeRotation(rotation)
                })

            let enrolledBeforeFailure = failedStep == .registerRoute || failedStep == .deleteOld
            do {
                let outcome = try await ceremony.run()
                #expect(enrolledBeforeFailure, "\(failedStep.rawValue) failure was reported as success")
                #expect((outcome.unfinishedRotation as? Step) == failedStep,
                        "\(failedStep.rawValue) failure was not reported as an unfinished rotation")
            } catch {
                #expect(!enrolledBeforeFailure, """
                    \(failedStep.rawValue) failed after the account accepted the enrollment, \
                    yet the ceremony reported the enrollment as failed
                    """)
                #expect((error as? Step) == failedStep)
            }
            #expect(accepted == enrolledBeforeFailure, """
                \(failedStep.rawValue): the completed-enrollment hook ran \(accepted) \
                although the account \(enrolledBeforeFailure ? "had" : "had not") accepted it
                """)
            #expect(events.last == failedStep)
            let survivingKeys = try subject.privateKeys()
            #expect(survivingKeys.count == 2,
                    "\(failedStep.rawValue) failure discarded one rotation key")
            let opened = try harness.open(oldPayload, keys: survivingKeys)
            #expect(opened == oldPlaintext,
                    "\(failedStep.rawValue) failure made an old-key payload unreadable")
        }
    }

    /// A fresh accessor resumes the candidate an interrupted process left in the
    /// second slot rather than replacing a key the account plane may have accepted.
    @Test func anInterruptedRotationResumesTheSameCandidate() throws {
        let subject = store("resume")
        defer { purge(subject) }
        _ = try subject.privateKey()
        let firstAttempt = try subject.beginRotation()
        let relaunched = PushSealingKey(
            service: subject.serviceForTesting,
            account: "hpke-recipient-x25519",
            accessGroup: nil)

        let resumed = try relaunched.beginRotation()

        #expect(resumed.oldPrivateKey.rawRepresentation == firstAttempt.oldPrivateKey.rawRepresentation)
        #expect(resumed.newPrivateKey.rawRepresentation == firstAttempt.newPrivateKey.rawRepresentation)
        #expect(try relaunched.privateKeys().count == 2)
    }

    /// Enrollment publishes the candidate before route registration adjudicates
    /// its fingerprint, and only a confirmed route permits the old-key delete.
    @Test func routeRegistrationIsBetweenEnrollmentAndOldKeyDeletion() async throws {
        let subject = store("order")
        defer { purge(subject) }
        let oldKey = try subject.privateKey()
        var events: [Step] = []
        var candidateKeyHex: String?
        var enrollmentKeyHex: String?
        var routeKeyHex: String?

        let ceremony = PushSealingKeyRotationCeremony(
            generate: {
                let rotation = try subject.beginRotation()
                candidateKeyHex = rotation.newPublicKeyHex
                events.append(.generate)
                return rotation
            },
            enroll: { keyHex in
                enrollmentKeyHex = keyHex
                events.append(.enroll)
                return "enrolled"
            },
            recordEnrolled: { rotation in
                try subject.recordEnrolled(publicKeyHex: rotation.newPublicKeyHex)
            },
            enrollmentAccepted: {},
            registerPushRoute: { keyHex in
                routeKeyHex = keyHex
                events.append(.registerRoute)
            },
            deleteOldKey: { rotation in
                events.append(.deleteOld)
                try subject.completeRotation(rotation)
            })

        let result = try await ceremony.run()

        #expect(result.enrollment == "enrolled")
        #expect(result.unfinishedRotation == nil)
        #expect(events == [.generate, .enroll, .registerRoute, .deleteOld])
        #expect(enrollmentKeyHex == candidateKeyHex)
        #expect(routeKeyHex == candidateKeyHex)
        #expect(try subject.storedPublicKeyHexes() == [candidateKeyHex],
                "the ceremony reported success while the old key was still in its slot")
        // The old key only opens alerts now: a computer that was off may still
        // seal to it.
        let opening = try subject.privateKeys().map { HexEncoding.encode($0.publicKey.rawRepresentation) }
        #expect(opening == [candidateKeyHex, HexEncoding.encode(oldKey.publicKey.rawRepresentation)])
    }

    /// A rotation that stops after enrollment keeps publishing the key the
    /// account now holds. The account record carries the NEW key at that point;
    /// publishing the older one made every launch's route registration fail with
    /// a key mismatch, and an ordinary re-enrollment moved the record back.
    @Test func aRotationStoppedAfterEnrollmentPublishesTheEnrolledKey() async throws {
        let subject = store("stopped")
        defer { purge(subject) }
        let oldHex = try subject.publicKeyHex()
        var candidateHex: String?

        let ceremony = PushSealingKeyRotationCeremony(
            generate: {
                let rotation = try subject.beginRotation()
                candidateHex = rotation.newPublicKeyHex
                return rotation
            },
            enroll: { _ in "enrolled" },
            recordEnrolled: { rotation in
                try subject.recordEnrolled(publicKeyHex: rotation.newPublicKeyHex)
            },
            enrollmentAccepted: {},
            registerPushRoute: { _ in throw Step.registerRoute },
            deleteOldKey: { try subject.completeRotation($0) })

        let outcome = try await ceremony.run()
        #expect(outcome.unfinishedRotation != nil)

        let candidate = try #require(candidateHex)
        #expect(try subject.publicKeyHex() == candidate, """
            after enrollment accepted the new key, the device still publishes the old one
            """)
        // A fresh accessor reads the same answer: the choice survives a relaunch.
        let relaunched = PushSealingKey(
            service: subject.serviceForTesting, account: "hpke-recipient-x25519", accessGroup: nil)
        #expect(try relaunched.publicKeyHex() == candidate)
        #expect(try relaunched.publicKeyHex() != oldHex)
        // Decryption still tries both, since a payload may be sealed to either.
        #expect(try relaunched.privateKeys().count == 2)
    }

    /// With no enrollment recorded, the published key is the oldest, which is the
    /// only key a device that never rotated holds. A candidate the account never
    /// accepted (its enrollment failed) is not published.
    @Test func anUnacceptedCandidateIsNotPublished() throws {
        let subject = store("unaccepted")
        defer { purge(subject) }
        let oldHex = try subject.publicKeyHex()

        _ = try subject.beginRotation()

        #expect(try subject.publicKeyHex() == oldHex)
    }

    /// The next accepted route registration with the enrolled newer key finishes
    /// the rotation by moving the superseded key out of its slot. A registration
    /// of any other key leaves both keys in place.
    @Test func anAcceptedRouteForTheEnrolledKeyFinishesTheRotation() throws {
        let subject = store("finish")
        defer { purge(subject) }
        let oldHex = try subject.publicKeyHex()
        let rotation = try subject.beginRotation()

        // Not yet recorded as enrolled: registering the candidate moves nothing.
        try subject.routeRegistered(publicKeyHex: rotation.newPublicKeyHex)
        #expect(try subject.storedPublicKeyHexes().count == 2)

        // Recorded, but the account's key is still the OLD one (the candidate's
        // enrollment never happened): a route for the candidate is not evidence
        // the account moved on either, and moving the old key here would stop the
        // phone publishing the key the account record holds.
        try subject.recordEnrolled(publicKeyHex: oldHex)
        try subject.routeRegistered(publicKeyHex: rotation.newPublicKeyHex)
        #expect(try subject.storedPublicKeyHexes().count == 2,
                "the key the account record holds left its slot")

        try subject.recordEnrolled(publicKeyHex: rotation.newPublicKeyHex)
        // A route for the OLD key is not evidence the account moved on.
        try subject.routeRegistered(publicKeyHex: oldHex)
        #expect(try subject.storedPublicKeyHexes().count == 2)

        try subject.routeRegistered(publicKeyHex: rotation.newPublicKeyHex)
        #expect(try subject.storedPublicKeyHexes() == [rotation.newPublicKeyHex],
                "the superseded key kept its slot after the rotation finished")
        #expect(try subject.publicKeyHex() == rotation.newPublicKeyHex)
    }

    // MARK: Recovering when the enrolled-key record is missing

    /// A stand-in for the account plane's route endpoint that holds one key and
    /// refuses any other with the typed key-mismatch code, as the real one does.
    private actor RouteEndpoint {
        let accountHolds: String
        private(set) var registered: [String] = []

        init(accountHolds: String) {
            self.accountHolds = accountHolds
        }

        func register(_ keyHex: String) throws {
            registered.append(keyHex)
            guard keyHex == accountHolds else {
                throw EnrollmentError.refused(
                    code: "key_mismatch", message: "seal key does not match the device record")
            }
        }
    }

    private struct RecordWriteFailed: Error {}

    /// The rotation enrolled the new key but could not record it, and its route
    /// step failed too. The failed record write is reported rather than
    /// swallowed, and the next launch's publish recovers without re-enrolling:
    /// the old key is refused, the new one is accepted, recorded, and the old
    /// key is retired.
    @Test func aRotationWhoseRecordWriteFailedRecoversOnTheNextPublish() async throws {
        let subject = store("record-failed")
        defer { purge(subject) }
        let oldHex = try subject.publicKeyHex()
        var candidateHex = ""

        let ceremony = PushSealingKeyRotationCeremony(
            generate: {
                let rotation = try subject.beginRotation()
                candidateHex = rotation.newPublicKeyHex
                return rotation
            },
            enroll: { _ in "enrolled" },
            recordEnrolled: { _ in throw RecordWriteFailed() },
            enrollmentAccepted: {},
            registerPushRoute: { _ in throw Step.registerRoute },
            deleteOldKey: { try subject.completeRotation($0) })
        let outcome = try await ceremony.run()
        #expect(outcome.unfinishedRotation is RecordWriteFailed, """
            the failed record write was swallowed, so nothing tells the reader that \
            launches will publish a key the account no longer holds
            """)
        // Without the record the device publishes the old key...
        #expect(try subject.publicKeyHex() == oldHex)

        // ...which the account, now holding the new key, refuses.
        let endpoint = RouteEndpoint(accountHolds: candidateHex)
        try await PushRoutePublisher.publish(keys: subject) { try await endpoint.register($0) }

        #expect(await endpoint.registered == [oldHex, candidateHex])
        #expect(try subject.publicKeyHex() == candidateHex, "the recovered key is not the one published")
        #expect(try subject.storedPublicKeyHexes() == [candidateHex], "the superseded key kept its slot after recovery")
    }

    /// The app stopped between the enrollment reply and the record write, so no
    /// record exists at all. The same recovery applies.
    @Test func aMissingRecordAfterEnrollmentRecoversOnTheNextPublish() async throws {
        let subject = store("record-missing")
        defer { purge(subject) }
        let oldHex = try subject.publicKeyHex()
        // The account accepted the candidate; nothing on the device recorded it.
        let rotation = try subject.beginRotation()

        let endpoint = RouteEndpoint(accountHolds: rotation.newPublicKeyHex)
        try await PushRoutePublisher.publish(keys: subject) { try await endpoint.register($0) }

        #expect(await endpoint.registered == [oldHex, rotation.newPublicKeyHex])
        #expect(try subject.storedPublicKeyHexes() == [rotation.newPublicKeyHex])
        #expect(try subject.publicKeyHex() == rotation.newPublicKeyHex)
    }

    /// With a single stored key there is nothing to recover to: the refusal is
    /// reported after one registration, and the key is kept.
    @Test func aKeyMismatchWithOneStoredKeyDoesNotRetryOrDelete() async throws {
        let subject = store("single")
        defer { purge(subject) }
        let onlyHex = try subject.publicKeyHex()

        let endpoint = RouteEndpoint(accountHolds: "a-key-this-device-does-not-have")
        await #expect(throws: EnrollmentError.refused(
            code: "key_mismatch", message: "seal key does not match the device record")) {
            try await PushRoutePublisher.publish(keys: subject) { try await endpoint.register($0) }
        }

        #expect(await endpoint.registered == [onlyHex], "the refusal was retried with no other key to try")
        #expect(try subject.storedPublicKeyHexes() == [onlyHex])
    }

    /// When the other key is refused too, the account holds neither: nothing is
    /// recorded or deleted, and the retry happens once.
    @Test func aKeyMismatchForBothKeysChangesNothing() async throws {
        let subject = store("neither")
        defer { purge(subject) }
        let oldHex = try subject.publicKeyHex()
        let rotation = try subject.beginRotation()

        let endpoint = RouteEndpoint(accountHolds: "a-key-this-device-does-not-have")
        await #expect(throws: EnrollmentError.self) {
            try await PushRoutePublisher.publish(keys: subject) { try await endpoint.register($0) }
        }

        #expect(await endpoint.registered == [oldHex, rotation.newPublicKeyHex])
        #expect(try subject.privateKeys().count == 2)
        #expect(try subject.publicKeyHex() == oldHex)
    }
}

/// Writing the enrolled-key record when another writer created it first.
struct EnrolledRecordUpsertTests {
    /// The add reports a duplicate because the item appeared after the update
    /// found nothing. The write retries the update instead of failing.
    @Test func aDuplicateFromTheAddRetriesTheUpdate() throws {
        var updates: [OSStatus] = [errSecItemNotFound, errSecSuccess]
        var updateCalls = 0
        var addCalls = 0

        try PushSealingKey.upsert(
            update: {
                updateCalls += 1
                return updates.removeFirst()
            },
            add: {
                addCalls += 1
                return errSecDuplicateItem
            })

        #expect(updateCalls == 2)
        #expect(addCalls == 1)
    }

    /// Any other failure is still reported.
    @Test func anotherAddFailureIsReported() {
        #expect(throws: PushSealingKey.Failure.keychain(errSecInteractionNotAllowed)) {
            try PushSealingKey.upsert(
                update: { errSecItemNotFound },
                add: { errSecInteractionNotAllowed })
        }
    }
}

/// Two slots claiming the same generation must not cost decryption.
struct GenerationTieTests {
    private let service = "io.cortexkit.alfonso.tests.tie.\(UUID().uuidString)"
    private let account = "hpke-recipient-x25519"

    private func plant(_ key: Curve25519.KeyAgreement.PrivateKey, generation: UInt64, account: String) {
        var data = Data("PSK1".utf8)
        var bigEndian = generation.bigEndian
        withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
        data.append(key.rawRepresentation)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecUseDataProtectionKeychain as String: true,
        ]
        #expect(SecItemAdd(item as CFDictionary, nil) == errSecSuccess)
    }

    /// The notification extension opens payloads with `privateKeys()`. A tie
    /// makes the choice of key to PUBLISH ambiguous, and publishing still refuses
    /// it, but decryption tries both keys rather than failing every payload.
    @Test func aTieStillOpensWithBothKeys() throws {
        let subject = PushSealingKey(service: service, account: account, accessGroup: nil)
        defer {
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecUseDataProtectionKeychain as String: true,
            ] as CFDictionary)
        }
        let first = Curve25519.KeyAgreement.PrivateKey()
        let second = Curve25519.KeyAgreement.PrivateKey()
        plant(first, generation: 3, account: account)
        plant(second, generation: 3, account: "\(account).rotation")

        let keys = try subject.privateKeys()
        #expect(Set(keys.map(\.rawRepresentation)) == [first.rawRepresentation, second.rawRepresentation])
        #expect(throws: PushSealingKey.Failure.ambiguousRotationState) {
            _ = try subject.publicKeyHex()
        }
    }
}

/// The sealing key must be readable while the phone is LOCKED.
///
/// The extension opens a payload in the background, on a phone that is usually
/// locked when a notification arrives, and it is the only thing that can attach the
/// ask id. Without the id the app cannot clear that notification when the question
/// is withdrawn, because a notification whose payload could not be read is
/// deliberately left alone — an unreadable one is not evidence of a resolved ask.
///
/// So a stricter class would not merely degrade decryption: it would leave withdrawn
/// questions on the lock screen until the phone was unlocked AND the app opened,
/// which is the case this whole path exists to handle.
///
/// AfterFirstUnlock is the least available class that still permits it. Stricter
/// (WhenUnlocked) fails for every notification arriving on a locked phone; looser
/// (Always) is unnecessary, since a device that has never been unlocked since boot
/// has nothing to show anyone. ThisDeviceOnly keeps the key out of backups, so a
/// restored backup cannot open notifications sealed to the original device.
@MainActor
struct SealingKeyAccessibilityTests {

    @Test func thekeyIsStoredReadableWhileLocked() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Push/PushSealingKey.swift"),
            encoding: .utf8)

        // Proves the scan reached the file that stores the key, rather than passing
        // over nothing.
        #expect(source.contains("kSecValueData as String"),
                "the scan did not find the key's write path, so it proves nothing")
        #expect(source.contains("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly"), """
            the sealing key is not stored as readable-after-first-unlock: a push \
            arriving on a locked phone cannot be opened, so no ask id is attached \
            and a withdrawn question stays on the lock screen
            """)
        // WhenUnlocked and WhenPasscodeSet both require the phone to be unlocked
        // before the key can be read, and a notification usually arrives while it is
        // locked — so under either class the extension could not attach the ask id,
        // and a withdrawn question could not be cleared.
        #expect(!source.contains("kSecAttrAccessibleWhenUnlocked"),
                "WhenUnlocked cannot be read by the extension on a locked phone")
        #expect(!source.contains("kSecAttrAccessibleWhenPasscodeSet"),
                "WhenPasscodeSet cannot be read by the extension on a locked phone")
    }

    /// Both rotation slots pass through the same group-scoped write builder.
    /// A private candidate would survive local readback but remain invisible to
    /// the separate notification-extension process during the overlap.
    @Test func bothSlotsUseTheSharedAccessGroup() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Push/PushSealingKey.swift"),
            encoding: .utf8)

        #expect(source.contains("case second"), "the rotation slot is missing")
        #expect(source.contains("private func baseQuery(for slot: Slot)"),
                "the slots do not share one keychain query builder")
        #expect(source.contains("if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }"),
                "the shared slot query does not apply the configured access group")
        #expect(source.contains("static let accessGroup = \"5R5846NBPW.io.cortexkit.alfonso.shared\""))
    }
}
