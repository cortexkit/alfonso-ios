import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The phone's side of the vault, end to end against a scripted vault: keys and
/// registration, the exact request bodies, deposit resends, revoke and delete.
struct SecretPhoneFlowTests {
    // MARK: Request bodies

    /// Each request that the phone builds itself has exactly the keys and values of the contract's golden one.
    @Test func everyOperationsBodyIsTheContractsGoldenExample() throws {
        let register = SecretRequest.phoneKeysRegister(
            depositPublicKey: try SecretVectors.bytes(
                "5dfedd3b6bd47f6fa28ee15d969d5bb0ea53774d488bdaf9df1c6e0124b3ef22"),
            approvalPublicKey: try SecretVectors.bytes(
                "046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5"))
        #expect(register == (try SecretGolden.object(SecretGolden.registerRequest)))

        #expect(SecretRequest.depositKeys == [:], "deposit_keys is exactly {}")
        #expect(SecretRequest.list == [:], "list is exactly {}")

        let zeroEnc = Data(repeating: 0, count: 32)
        let apiKey = try SecretRequest.depositAPIKey(
            depositID: "01ARZ3NDEKTSV4RRFFQ69G5FAV", memberID: SecretFakeVault.memberID, name: "key",
            scope: .apiKey(host: "x.test", pathPrefix: "/repos/a", location: .header("X-Api-Key")),
            sealed: SealedDeposit(enc: zeroEnc, ciphertext: Data([0])))
        #expect(apiKey == (try SecretGolden.object(SecretGolden.depositAPIKeyRequest)))

        let login = SecretRequest.depositSiteLogin(
            depositID: "01ARZ3NDEKTSV4RRFFQ69G5FAW", memberID: SecretFakeVault.memberID, name: "login",
            origin: "https://x.test", sealed: SealedDeposit(enc: zeroEnc, ciphertext: Data([0])))
        #expect(login == (try SecretGolden.object(SecretGolden.depositLoginRequest)))

        let cases = try SecretVectors.cases()
        #expect(SecretRequest.deleteRequest(name: "key") == ["name": "key"])
        let signedDelete = SecretRequest.deleteCommit(envelope: cases[1].envelope, signature: cases[1].signature)
        #expect(signedDelete == (try SecretGolden.object(SecretGolden.deleteSignedRequest)))

        #expect(SecretRequest.revokeGrant(grantID: "01HF7YB0000000000000000001")
            == ["grant_id": "01HF7YB0000000000000000001"])
    }

    /// The live client adds none of its identity fields to any of the seven,
    /// and returns their replies with snake_case keys untouched.
    @Test func theLiveClientSendsTheBodiesAsBuiltAndReadsRepliesVerbatim() throws {
        for operation in SecretModule.phoneOperations {
            let wire = try FedManagementClient.wireParams(
                ["name": "key"], harness: "alfonso", sessionID: "ses", callerDirectory: "/",
                method: operation.rawValue)
            #expect(Set(wire.keys) == ["name"], "\(operation.rawValue) gained identity fields")
            #expect(FedManagementClient.verbatimReplyOperations.contains(operation.rawValue))
        }
        let body = Data(("{\"result\":" + SecretGolden.depositKeysResult + "}").utf8)
        let reply = try FedManagementClient.decodeReply(body: body, method: FedOperation.secretDepositKeys.rawValue)
        let keys = try SecretReply.depositKeys(from: reply)
        #expect(keys.memberID == SecretFakeVault.memberID)
        #expect(keys.current?.keyID == "0123456789abcdef")
    }

    // MARK: Registration

    @Test func firstNeedMakesBothKeysAndRegistersThem() async throws {
        let fixture = SecretSessionFixture()
        let session = fixture.session()
        #expect(await session.prepare() == .ready)
        #expect(fixture.maker.keysMade == 1)
        let register = try #require(await fixture.vault.calls(.secretPhoneKeysRegister).first)
        #expect(Set(register.params.keys) == ["deposit_pub", "approval_pub"])
        #expect(register.params["deposit_pub"]?.count == 64)
        #expect(register.params["approval_pub"]?.count == 130)
        #expect(register.params["approval_pub"]?.hasPrefix("04") == true)

        // A second session on the same phone finds the keys and makes none.
        _ = await fixture.session().prepare()
        #expect(fixture.maker.keysMade == 1, "an existing key was made again")
        let both = await fixture.vault.calls(.secretPhoneKeysRegister)
        #expect(both.count == 2)
        #expect(both[0].params == both[1].params, "the same keys are registered every time")
    }

    @Test func alreadyStoredIsSuccess() async {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretPhoneKeysRegister, .body(#"{"status":"already_stored"}"#))
        #expect(await fixture.session().prepare() == .ready)
    }

    /// A conflict is a state the page shows, and nothing makes new keys.
    @Test @MainActor func aKeyConflictIsShownAndNoNewKeysAreMade() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretPhoneKeysRegister, .refusal("phone_key_conflict", "permanent"))
        let session = fixture.session()
        #expect(await session.prepare() == .keyConflict)
        let first = try #require(await fixture.vault.calls(.secretPhoneKeysRegister).first)
        #expect(await session.prepare() == .keyConflict)
        #expect(fixture.maker.keysMade == 1)
        let again = await fixture.vault.calls(.secretPhoneKeysRegister)
        #expect(again.allSatisfy { $0.params == first.params }, "the keys changed after a conflict")

        // A page that reads through this session, over a home fixed to it: the
        // conflict is its own to show.
        let home = SecretHome.Home(
            computerKey: "0000", computerName: "Studio", memberID: fixture.vault.vaultMemberID ?? "")
        let model = SecretsViewModel(home: SecretsHomeModel(computers: [], session: session, home: home))
        await model.reload()
        #expect(model.phase == .cannot(SecretsViewModel.conflictLine(computer: "Studio")))
        #expect(await fixture.vault.calls(.secretList).isEmpty, "a conflicted phone read the list")
    }

    /// A phone without a Secure Enclave stores nothing and says why.
    @Test func aPhoneWithoutAnEnclaveSaysSoAndStoresNothing() async throws {
        let fixture = SecretSessionFixture()
        fixture.maker.refusal = .unavailableOnSimulator
        #expect(await fixture.session().prepare() == .cannotHoldKeys(.unavailableOnSimulator))
        #expect(await fixture.vault.calls.isEmpty)
        #expect(try fixture.keychain.read(service: SecretDepositKey.service, account: SecretDepositKey.account) == nil,
                "a deposit key was kept without an approval key")
    }

    @Test func aLostRegistrationReplyIsAFailedReadNotAConflict() async {
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretPhoneKeysRegister, .lost)
        let session = fixture.session()
        guard case .notRegistered(.transport) = await session.prepare() else {
            Issue.record("a lost reply was not a retryable failure")
            return
        }
        #expect(await session.prepare() == .ready, "the next try registers")
    }

    /// After a new pairing the vault has no keys; the phone registers again
    /// and repeats the read once.
    @Test func phoneNotRegisteredRegistersAgainAndRepeatsTheRead() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretList, .refusal("phone_not_registered", "permanent"))
        await fixture.vault.always(.secretList, .body(SecretGolden.listResult))
        let session = fixture.session()
        #expect(await session.prepare() == .ready)
        let entries = try await session.list()
        #expect(entries.map(\.name) == ["key", "login"])
        #expect(await fixture.vault.calls(.secretPhoneKeysRegister).count == 2)
        #expect(await fixture.vault.calls(.secretList).count == 2)
    }

    // MARK: Deposit

    @Test func aDepositSealsToTheComputersKeyAndSendsTheExactBody() async throws {
        let fixture = SecretSessionFixture()
        let session = fixture.session()
        _ = await session.prepare()
        let pending = try await session.seal(SecretDraft(
            name: "github",
            scope: .apiKey(host: "api.github.com", pathPrefix: nil, location: .authorizationBearer),
            material: .apiKey("ghp_example")))
        #expect(await session.send(pending) == .stored(alreadyStored: false))

        let sent = try #require(await fixture.vault.calls(.secretDeposit).first)
        #expect(Set(sent.params.keys) == [
            "deposit_id", "member_id", "name", "kind", "host", "location", "enc_b64url", "ciphertext_b64url",
        ])
        #expect(sent.params["location"] == "authorization_bearer", "Bearer is sent by name")
        #expect(sent.params["deposit_id"] == "01ARZ3NDEKTSV4RRFFQ69G5FAV")
        #expect(sent.params["member_id"] == SecretFakeVault.memberID)

        // The vault's key (the vector's recipient scalar) opens it, bound to
        // this phone's deposit key and the AAD rebuilt from the body.
        let deposit = try SecretVectors.deposit()
        let recipient = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: deposit.recipientScalar)
        let phone = try #require(try SecretDepositKey.load(from: fixture.keychain))
        let aad = SecretFraming.depositAAD(
            depositID: "01ARZ3NDEKTSV4RRFFQ69G5FAV", memberID: SecretFakeVault.memberID, name: "github",
            scope: .apiKey(host: "api.github.com", pathPrefix: nil, location: .authorizationBearer))
        let ciphertext = try #require(sent.params["ciphertext_b64url"].flatMap(Base64URL.decode))
        let enc = try #require(sent.params["enc_b64url"].flatMap(Base64URL.decode))
        let opened = try SecretSealedBox.open(
            ciphertext,
            aad: aad,
            encapsulatedKey: enc,
            recipient: recipient, sender: phone.publicKeyRawRepresentation,
            info: Data("cortexkit/claustrum/secret-deposit/v1".utf8))
        #expect(SecretFraming.decodeDepositPlaintext(kind: "agent_api_key", bytes: opened) == .apiKey("ghp_example"))
    }

    /// A lost answer is sent again: the same id and the very same sealed
    /// bytes, and `already_stored` means the first copy landed.
    @Test(arguments: SecretFakeVault.Reply.provingNothing) func aLostDepositReplyIsResentUnderTheSameID(_ end: SecretFakeVault.Reply) async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretDeposit, end, .body(#"{"status":"already_stored"}"#))
        let session = fixture.session()
        _ = await session.prepare()
        let pending = try await session.seal(SecretDraft(
            name: "login", scope: .siteLogin(origin: "https://x.test"),
            material: .siteLogin(username: "alice", password: "correct horse", otpauth: nil)))
        #expect(await session.send(pending) == .stored(alreadyStored: true))
        let sent = await fixture.vault.calls(.secretDeposit)
        #expect(sent.count == 2)
        #expect(sent[0] == sent[1], "the resend wasn't byte-identical")
        #expect(sent[0].params["deposit_id"] == "01ARZ3NDEKTSV4RRFFQ69G5FAV")
    }

    /// After every automatic attempt goes unanswered, the screen gets the
    /// sealed deposit back, and sending it later uses the same id again.
    @Test func anUnansweredDepositKeepsItsIDForTheNextTry() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretDeposit, .lost, .lost, .refusal("pairing_unavailable", "transient"))
        let session = fixture.session()
        _ = await session.prepare()
        let pending = try await session.seal(SecretDraft(
            name: "k", scope: .apiKey(host: "x.test", pathPrefix: nil, location: .query("key")),
            material: .apiKey("v")))
        guard case let .unanswered(_, kept) = await session.send(pending) else {
            Issue.record("three failures did not hand the deposit back")
            return
        }
        #expect(kept == pending)
        #expect(await session.send(kept) == .stored(alreadyStored: false))
        let ids = await fixture.vault.calls(.secretDeposit).map { $0.params["deposit_id"] }
        #expect(ids.count == 4)
        #expect(Set(ids).count == 1, "a resend minted a new id")
    }

    @Test func nameExistsIsRefusedOnceAndNotResent() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretDeposit, .refusal("name_exists", "permanent"))
        let session = fixture.session()
        _ = await session.prepare()
        let pending = try await session.seal(SecretDraft(
            name: "key", scope: .siteLogin(origin: "https://x.test"),
            material: .siteLogin(username: "a", password: "b", otpauth: nil)))
        #expect(await session.send(pending) == .refused(SecretRefusal(code: "name_exists", sentClass: "permanent")))
        #expect(await fixture.vault.calls(.secretDeposit).count == 1)
    }

    /// The entry screen empties the secret's fields once it is sealed.
    @Test @MainActor func theEntryScreenWipesTheSecretAfterSealing() async {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretDeposit, .lost)
        let model = SecretEntryModel(session: fixture.session(), computerName: "Studio")
        model.kind = .siteLogin
        model.name = "login"
        model.origin = "https://x.test"
        model.username = "alice"
        model.password = "correct horse"
        model.otpauth = "otpauth://totp/x:alice?secret=JBSWY3DPEHPK3PXP"
        #expect(await model.store() == false)
        #expect(model.password.isEmpty && model.otpauth.isEmpty, "the secret stayed in the form")
        #expect(model.phase == .failed(TroubleNote("Studio didn't answer. Try again."), canRetry: true))
        // Trying again sends the sealed copy; the person types nothing again.
        await fixture.vault.always(.secretDeposit, .body(#"{"status":"already_stored"}"#))
        #expect(await model.store() == true)
        let ids = Set(await fixture.vault.calls(.secretDeposit).map { $0.params["deposit_id"] })
        #expect(ids.count == 1)
    }

    /// While a sealed deposit waits to be sent again, the fields are frozen:
    /// Try again sends the sealed bytes whatever they say. Start over drops
    /// the sealed copy, so the next Store seals afresh under a new id.
    @Test @MainActor func aWaitingDepositFreezesTheFieldsUntilStartOver() async {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretDeposit, .lost)
        let model = SecretEntryModel(session: fixture.session(), computerName: "Studio")
        #expect(!model.areFieldsFrozen)
        model.name = "openai"
        model.host = "api.openai.com"
        model.apiKey = "sk-0123456789-one"
        #expect(await model.store() == false)
        #expect(model.areFieldsFrozen, "the fields stayed editable over a sealed deposit")
        #expect(model.pending != nil)

        model.startOver()
        #expect(!model.areFieldsFrozen)
        #expect(model.pending == nil)
        #expect(model.phase == .editing)
        #expect(model.apiKey.isEmpty, "the secret was cleared when it was sealed")

        await fixture.vault.always(.secretDeposit, .body(#"{"status":"stored","incarnation":"0123456789abcdef0123456789abcdef"}"#))
        model.apiKey = "sk-0123456789-two"
        #expect(await model.store() == true)
        let ids = await fixture.vault.calls(.secretDeposit).map { $0.params["deposit_id"] }
        #expect(ids.first == "01ARZ3NDEKTSV4RRFFQ69G5FAV")
        #expect(ids.last == "01ARZ3NDEKTSV4RRFFQ69G5FAW", "starting over reused the old deposit id")
    }

    // MARK: Revoke

    @Test func aRevokeIsUnsignedAndAnswersRevokedOrAlreadyGone() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretRevokeGrant, .body(#"{"outcome":"revoked"}"#), .body(#"{"outcome":"not_found"}"#))
        let session = fixture.session()
        _ = await session.prepare()
        #expect(try await session.revoke(grantID: "01HF7YB0000000000000000001") == .revoked)
        #expect(try await session.revoke(grantID: "01HF7YB0000000000000000001") == .alreadyGone)
        #expect(fixture.maker.signatures == 0, "a revoke asked for Face ID")
        #expect(await fixture.vault.calls(.secretRevokeGrant).map(\.params)
            == Array(repeating: ["grant_id": "01HF7YB0000000000000000001"], count: 2))
    }

    @Test(arguments: SecretFakeVault.Reply.provingNothing) @MainActor
    func aRevokeWithoutAnEndIsSettledByReloadingNotResending(_ end: SecretFakeVault.Reply) async {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretList, .body(SecretGolden.listResult))
        await fixture.vault.script(.secretRevokeGrant, end)
        let model = SecretsViewModel(home: .fixed(
            session: fixture.session(), memberID: fixture.vault.vaultMemberID ?? "", computerName: nil))
        await model.reload()
        let grant = model.entries[0].grants[0]
        await model.revoke(grant, on: model.session)
        #expect(await fixture.vault.calls(.secretRevokeGrant).count == 1)
        #expect(await fixture.vault.calls(.secretList).count == 2, "the page didn't read again")
        #expect(model.notice?.text == "It isn't known whether this was revoked. Pull down to check.")
    }

    // MARK: Delete

    /// The two steps: the name, then one Face ID signature over the computer's
    /// statement, sent once. The envelope is the vault's own vector.
    @Test func aDeleteSignsTheStatementOnceAndSendsIt() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretDelete, .body(SecretGolden.deleteStatementResult))
        let session = fixture.session()
        _ = await session.prepare()
        let proposal = try await session.proposeDelete(of: SecretGolden.deletableEntry)
        #expect(await fixture.vault.calls(.secretDelete).map(\.params) == [["name": "key"]])

        await fixture.vault.always(.secretDelete, .body(SecretGolden.deleteResult))
        #expect(await session.confirmDelete(proposal) == .deleted)
        #expect(fixture.maker.signatures == 1)
        let signed = try #require(await fixture.vault.calls(.secretDelete).last)
        #expect(Set(signed.params.keys) == ["envelope_b64url", "signature_b64url"])
        let deleteCase = try SecretVectors.cases()[1]
        #expect(signed.params["envelope_b64url"] == Base64URL.encode(deleteCase.envelope),
                "the delete envelope differs from the vault's vector")
        let signature = try #require(signed.params["signature_b64url"].flatMap(Base64URL.decode))
        let publicKey = try SecretSoftwareSigner(seed: SecretVectors.approvalSeed()).publicKeyX963()
        #expect(SecretSignature.isValid(signature, for: deleteCase.envelope, publicKey: publicKey))
    }

    /// A statement for another secret is never signed.
    @Test func aStatementForAnotherSecretIsNotSigned() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretDelete, .body(SecretGolden.deleteStatementResult))
        let session = fixture.session()
        _ = await session.prepare()
        let other = SecretListEntry(
            name: "key", kind: "agent_api_key", incarnation: "0123456789abcdef0123456789abcdef",
            state: "active", scope: .unreadable, grants: [])
        await #expect(throws: SecretCallFailure.local(.deleteStatementMismatch)) {
            _ = try await session.proposeDelete(of: other)
        }
        #expect(fixture.maker.signatures == 0)
    }

    /// A lost answer to the signed delete is never resent: the list decides.
    @Test(arguments: [true, false], SecretFakeVault.Reply.provingNothing)
    func aLostSignedDeleteIsSettledByTheList(stillListed: Bool, _ end: SecretFakeVault.Reply) async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretDelete, .body(SecretGolden.deleteStatementResult), end)
        let listed = stillListed
            ? #"{"secrets":[{"name":"key","kind":"agent_api_key","incarnation":"00000000000000000000000000000149","state":"active","host":"x.test","path_prefix":"/repos/a","location":"header:X-Api-Key","grants":[]}]}"#
            : #"{"secrets":[]}"#
        await fixture.vault.always(.secretList, .body(listed))
        let session = fixture.session()
        _ = await session.prepare()
        let proposal = try await session.proposeDelete(of: SecretGolden.deletableEntry)
        #expect(await session.confirmDelete(proposal) == (stillListed ? .stillThere : .deleted))
        let deletes = await fixture.vault.calls(.secretDelete)
        #expect(deletes.filter { $0.params["envelope_b64url"] != nil }.count == 1,
                "the signed delete was sent more than once")
        #expect(fixture.maker.signatures == 1)
    }

    @Test func aRefusedDeleteSaysSoAndAnUnreadableListIsUnknown() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.script(
            .secretDelete, .body(SecretGolden.deleteStatementResult), .refusal("approval_invalid", "permanent"),
            .body(SecretGolden.deleteStatementResult), .lost)
        await fixture.vault.always(.secretList, .lost)
        let session = fixture.session()
        _ = await session.prepare()
        let first = try await session.proposeDelete(of: SecretGolden.deletableEntry)
        #expect(await session.confirmDelete(first)
            == .refused(SecretRefusal(code: "approval_invalid", sentClass: "permanent")))
        let second = try await session.proposeDelete(of: SecretGolden.deletableEntry)
        #expect(await session.confirmDelete(second) == .unknown)
    }

    @Test func aCancelledFaceIDSendsNothing() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretDelete, .body(SecretGolden.deleteStatementResult))
        let session = fixture.session()
        _ = await session.prepare()
        let proposal = try await session.proposeDelete(of: SecretGolden.deletableEntry)
        fixture.maker.signingRefusal = .authenticationRefused
        #expect(await session.confirmDelete(proposal) == .cancelled)
        #expect(await fixture.vault.calls(.secretDelete).count == 1, "only the name step was sent")
    }
}
