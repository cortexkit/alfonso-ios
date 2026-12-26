import Foundation
import Testing
@testable import UploaderEnrollment

@Suite struct ProposeTests {
    @Test func storesTheSecretFirstAsksForOneExactReadThenBindsTheRequestID() async {
        let f = Fixture()
        f.proposalReply = { [f] in
            #expect(f.raw == preparedJSON)
            return requestID
        }
        #expect(await f.run("propose") == proposed)
        #expect(f.events == ["lock", "load", "secret", "create:prepared", "connect", "propose", "replace:pending", "close", "unlock"])
        #expect(f.proposals == [expectedProposal])
        #expect(f.raw == pendingJSON)

        // A repeated propose reports the stored request without a new proposal.
        #expect(await f.run("propose") == proposed)
        #expect(f.proposals.count == 1)
        #expect(f.events.suffix(3) == ["lock", "load", "unlock"])
    }

    @Test func neverConnectsIfStoringTheSecretFails() async {
        let f = Fixture()
        f.writeError = { $0 == "prepared" ? SyntheticError() : nil }
        #expect(await f.run("propose") == failure)
        #expect(f.events == ["lock", "load", "secret", "create:prepared", "unlock"])
        #expect(f.raw == nil)
    }

    @Test(arguments: [0, 31, 33])
    func refusesASecretOfTheWrongLength(count: Int) async {
        let f = Fixture()
        f.randomBytesResult = { [UInt8](repeating: 0xa4, count: count) }
        #expect(await f.run("propose") == failure)
        #expect(f.events == ["lock", "load", "secret", "unlock"])
        #expect(f.raw == nil)
    }

    @Test func refusesWhenRandomBytesAreUnavailable() async {
        let f = Fixture()
        f.randomBytesResult = { throw SyntheticError() }
        #expect(await f.run("propose") == failure)
        #expect(f.events == ["lock", "load", "secret", "unlock"])
    }

    @Test(arguments: ["connection lost", "proposal reply lost", "request ID write failed"])
    func resumesWithTheSameSecretAfter(_ interruption: String) async {
        let f = Fixture()
        switch interruption {
        case "connection lost": f.connectError = SyntheticError()
        case "proposal reply lost": f.proposalReply = { throw SyntheticError() }
        default: f.writeError = { $0 == "pending" ? SyntheticError() : nil }
        }
        #expect(await f.run("propose") == failure)
        #expect(f.raw == preparedJSON)
        // Collecting needs a bound request ID and does not connect.
        #expect(await f.run("collect") == failure)

        f.connectError = nil
        f.proposalReply = { requestID }
        f.writeError = { _ in nil }
        #expect(await f.run("propose") == proposed)
        #expect(f.raw == pendingJSON)
        #expect(f.proposals.count == (interruption == "connection lost" ? 1 : 2))
        #expect(f.proposals.allSatisfy { $0 == expectedProposal })
        #expect(f.events.filter { $0 == "secret" }.count == 1)
        #expect(f.events.filter { $0.hasPrefix("create") }.count == 1)
        #expect(f.polls.isEmpty)
    }

    @Test func aRefusedProposalKeepsTheExactGrantAndTheSecret() async {
        let f = Fixture()
        f.proposalReply = { throw SyntheticError() }
        #expect(await f.run("propose") == failure)
        #expect(f.proposals == [expectedProposal])
        #expect(f.raw == preparedJSON)
        #expect(f.events.suffix(2) == ["close", "unlock"])
    }

    @Test(arguments: [
        "",
        "synthetic\nprivate-detail",
        String(requestID.dropLast()),
        requestID + "1c",
        requestID.uppercased(),
        String(repeating: "g", count: 64),
        String(repeating: "é", count: 32),
        secret,
        secretHash,
    ])
    func refusesAnUnsafeRequestID(_ reply: String) async {
        let f = Fixture(preparedJSON)
        f.proposalReply = { reply }
        #expect(await f.run("propose") == failure)
        #expect(f.raw == preparedJSON)
        #expect(f.events.suffix(2) == ["close", "unlock"])
    }

    @Test func reusesAStoredSecretWithoutDrawingANewOne() async {
        let f = Fixture(preparedJSON)
        f.randomBytesResult = { Issue.record("drew a new secret"); return secretBytes }
        #expect(await f.run("propose") == proposed)
        #expect(f.events == ["lock", "load", "connect", "propose", "replace:pending", "close", "unlock"])
        #expect(f.proposals == [expectedProposal])
    }
}

@Suite struct CollectTests {
    @Test func dropsTheSecretBeforePollingAndRestoresItOnlyOnAnExplicitPendingReply() async {
        let f = Fixture(pendingJSON)
        f.pollReply = { [f] in
            #expect(f.raw == collectingJSON)
            return .pending
        }
        #expect(await f.run("collect") == pendingResult)
        #expect(f.events == ["lock", "load", "connect", "replace:collecting", "poll", "replace:pending", "close", "unlock"])
        #expect(f.polls == [expectedPoll])
        #expect(f.raw == pendingJSON)

        // Still pending: another collect polls again with the same secret.
        #expect(await f.run("collect") == pendingResult)
        #expect(f.polls == [expectedPoll, expectedPoll])
    }

    @Test func storesAValidApprovalWithoutTheSecretAndAnswersRepeatsLocally() async {
        let f = Fixture(pendingJSON)
        f.pollReply = { approval }
        #expect(await f.run("collect") == approvedResult)
        #expect(f.raw == approvedJSON)
        #expect(f.raw?.contains(secret) == false)
        #expect(await f.run("collect") == approvedResult)
        #expect(await f.run("propose") == approvedResult)
        #expect(f.polls.count == 1)
        #expect(f.proposals.isEmpty)
        #expect(f.events.suffix(6) == ["lock", "load", "unlock", "lock", "load", "unlock"])
    }

    @Test func storesTheLargestGenerationTheVaultCanSend() async {
        let f = Fixture(pendingJSON)
        f.pollReply = { .approved(name: consumerName, token: token, tokenGeneration: 9_007_199_254_740_991) }
        #expect(await f.run("collect") == approvedResult)
        #expect(f.raw == stateJSON(phase: "approved", requestId: requestID, token: token, tokenGeneration: "9007199254740991"))
        #expect(await f.run("collect") == approvedResult)
    }

    @Test func storesADenialWithoutTheSecretAndMakesBothModesTerminal() async {
        let f = Fixture(pendingJSON)
        f.pollReply = { .denied }
        #expect(await f.run("collect") == deniedResult)
        #expect(f.raw == deniedJSON)
        #expect(await f.run("collect") == deniedResult)
        #expect(await f.run("propose") == deniedResult)
        #expect(f.polls.count == 1)
        #expect(f.proposals.isEmpty)
    }

    @Test(arguments: [
        "wrong consumer", "empty consumer", "invalid token", "uppercase token", "short token",
        "token equal to secret", "token equal to secret hash", "token equal to request ID",
        "zero generation", "negative generation", "generation above 2^53 - 1",
    ])
    func refusesAnApprovalWith(_ defect: String) async {
        let reply: EnrollmentPollReply = switch defect {
        case "wrong consumer": .approved(name: "alfonso-ios-crash-reports", token: token, tokenGeneration: 1)
        case "empty consumer": .approved(name: "", token: token, tokenGeneration: 1)
        case "invalid token": .approved(name: consumerName, token: "not-an-enrollment-token", tokenGeneration: 1)
        case "uppercase token": .approved(name: consumerName, token: token.uppercased(), tokenGeneration: 1)
        case "short token": .approved(name: consumerName, token: String(token.dropLast(2)), tokenGeneration: 1)
        case "token equal to secret": .approved(name: consumerName, token: secret, tokenGeneration: 1)
        case "token equal to secret hash": .approved(name: consumerName, token: secretHash, tokenGeneration: 1)
        case "token equal to request ID": .approved(name: consumerName, token: requestID, tokenGeneration: 1)
        case "zero generation": .approved(name: consumerName, token: token, tokenGeneration: 0)
        case "negative generation": .approved(name: consumerName, token: token, tokenGeneration: -1)
        default: .approved(name: consumerName, token: token, tokenGeneration: 9_007_199_254_740_992)
        }
        let f = Fixture(pendingJSON)
        f.pollReply = { reply }
        #expect(await f.run("collect") == recovery)
        #expect(f.raw == collectingJSON)
        #expect(await f.run("collect") == recovery)
        #expect(await f.run("propose") == recovery)
        #expect(f.polls.count == 1)
        #expect(f.proposals.isEmpty)
    }

    @Test(arguments: ["pending", "denied", "approved"])
    func staysInRecoveryIfStoringTheReplyFails(_ phase: String) async {
        let f = Fixture(pendingJSON)
        f.pollReply = {
            switch phase {
            case "pending": .pending
            case "denied": .denied
            default: approval
            }
        }
        f.writeError = { $0 == phase ? SyntheticError() : nil }
        #expect(await f.run("collect") == recovery)
        #expect(f.raw == collectingJSON)
        #expect(await f.run("propose") == recovery)
        #expect(await f.run("collect") == recovery)
        #expect(f.polls.count == 1)
        #expect(f.proposals.isEmpty)
    }

    @Test func aMissingEntitlementAfterThePollIsStillRecovery() async {
        let f = Fixture(pendingJSON)
        f.pollReply = { approval }
        f.writeError = { $0 == "approved" ? EnrollmentStoreError.missingEntitlement : nil }
        #expect(await f.run("collect") == recovery)
        #expect(f.raw == collectingJSON)
    }

    @Test(arguments: ["connection", "collecting write"])
    func neverPollsAfterAFailed(_ step: String) async {
        let f = Fixture(pendingJSON)
        if step == "connection" {
            f.connectError = SyntheticError()
        } else {
            f.writeError = { $0 == "collecting" ? SyntheticError() : nil }
        }
        #expect(await f.run("collect") == failure)
        #expect(f.polls.isEmpty)
        #expect(f.raw == pendingJSON)
    }

    @Test func aLostPollReplyIsNeverRetried() async {
        let f = Fixture(pendingJSON)
        f.pollReply = { throw SyntheticError() }
        #expect(await f.run("collect") == recovery)
        #expect(f.raw == collectingJSON)
        #expect(await f.run("collect") == recovery)
        #expect(f.polls == [expectedPoll])
        #expect(f.events.contains("close"))
    }

    @Test func aCancelledPollIsAnUnknownOutcome() async {
        let f = Fixture(pendingJSON)
        f.pollReply = { throw CancellationError() }
        #expect(await f.run("collect") == recovery)
        #expect(f.raw == collectingJSON)
    }

    @Test func aFreshRunCannotRetryAnInterruptedCollect() async {
        let f = Fixture(collectingJSON)
        #expect(await f.run("collect") == recovery)
        #expect(await f.run("propose") == recovery)
        #expect(f.events == ["lock", "load", "unlock", "lock", "load", "unlock"])
    }

    @Test func holdsTheLockAcrossThePollAndRefusesOverlappingRunsBeforeReading() async {
        let f = Fixture(pendingJSON)
        let (polling, pollingStarted) = AsyncStream<Void>.makeStream()
        let (replies, reply) = AsyncStream<EnrollmentPollReply>.makeStream()
        f.pollReply = {
            pollingStarted.yield()
            for await next in replies { return next }
            throw SyntheticError()
        }
        let first = Task { await f.run("collect") }
        for await _ in polling { break }

        #expect(await f.run("collect") == failure)
        #expect(await f.run("propose") == failure)
        #expect(f.events == ["lock", "load", "connect", "replace:collecting", "poll"])

        reply.yield(approval)
        #expect(await first.value == approvedResult)
        #expect(f.events.suffix(3) == ["replace:approved", "close", "unlock"])
        #expect(await f.run("collect") == approvedResult)
        #expect(f.polls.count == 1)
    }
}

@Suite struct FailClosedTests {
    @Test func refusesEveryOtherArgumentListBeforeTouchingAnything() async {
        let f = Fixture(pendingJSON)
        let refused: [[String]] = [
            [], ["read"], ["export"], ["list"], ["token"], ["Propose"], ["propose "], ["collect\n"],
            ["propose", secret], ["collect", requestID], ["propose", "collect"],
        ]
        for arguments in refused {
            #expect(await f.enrollment.run(arguments: arguments) == EnrollmentResult(.invalidMode))
        }
        #expect(f.events.isEmpty)
    }

    @Test func collectWithoutABoundRequestNeverConnects() async {
        let missing = Fixture()
        let unbound = Fixture(preparedJSON)
        #expect(await missing.run("collect") == failure)
        #expect(await unbound.run("collect") == failure)
        #expect(missing.events == ["lock", "load", "unlock"])
        #expect(unbound.events == ["lock", "load", "unlock"])
        #expect(unbound.raw == preparedJSON)
    }

    static let invalidStates: [String: String] = [
        "wrong consumer": stateJSON(phase: "pending", requestId: requestID, requestSecret: secret, consumer: "another-consumer"),
        "wrong credential": stateJSON(phase: "pending", requestId: requestID, requestSecret: secret, credential: "tokenkey:appstoreconnect:other"),
        "newer schema": stateJSON(phase: "pending", requestId: requestID, requestSecret: secret, version: "2"),
        "fractional version": stateJSON(phase: "pending", requestId: requestID, requestSecret: secret, version: "1.0"),
        "unknown phase": stateJSON(phase: "proposing", requestId: requestID, requestSecret: secret),
        "missing identity": #"{"phase":"pending","requestId":"\#(requestID)","requestSecret":"\#(secret)","version":1}"#,
        "unknown key": #"{"consumer":"\#(consumerName)","credential":"\#(credentialName)","extra":1,"phase":"denied","requestId":"\#(requestID)","version":1}"#,
        "reordered keys": #"{"version":1,"consumer":"\#(consumerName)","credential":"\#(credentialName)","phase":"denied","requestId":"\#(requestID)"}"#,
        "extra whitespace": stateJSON(phase: "denied", requestId: requestID) + "\n",
        "escaped characters": stateJSON(phase: "denied", requestId: requestID).replacingOccurrences(of: "phase", with: #"\u0070hase"#),
        "broken JSON": #"{ broken: "\#(secret)""#,
        "null JSON": "null",
        "array JSON": "[]",
        "empty data": "",
        "bad request ID": stateJSON(phase: "pending", requestId: "not-an-id", requestSecret: secret),
        "uppercase request ID": stateJSON(phase: "denied", requestId: requestID.uppercased()),
        "bad secret": stateJSON(phase: "pending", requestId: requestID, requestSecret: " " + secret),
        "request ID equal to secret": stateJSON(phase: "pending", requestId: secret, requestSecret: secret),
        "request ID equal to secret hash": stateJSON(phase: "pending", requestId: secretHash, requestSecret: secret),
        "pending without secret": stateJSON(phase: "pending", requestId: requestID),
        "prepared with request ID": stateJSON(phase: "prepared", requestId: requestID, requestSecret: secret),
        "secret left in collecting": stateJSON(phase: "collecting", requestId: requestID, requestSecret: secret),
        "secret left in denied": stateJSON(phase: "denied", requestId: requestID, requestSecret: secret),
        "secret left in approved": stateJSON(phase: "approved", requestId: requestID, requestSecret: secret, token: token, tokenGeneration: "1"),
        "bad token": stateJSON(phase: "approved", requestId: requestID, token: "", tokenGeneration: "1"),
        "token equal to request ID": stateJSON(phase: "approved", requestId: requestID, token: requestID, tokenGeneration: "1"),
        "generation as text": stateJSON(phase: "approved", requestId: requestID, token: token, tokenGeneration: #""1""#),
        "fractional generation": stateJSON(phase: "approved", requestId: requestID, token: token, tokenGeneration: "1.5"),
        "generation written as 1.0": stateJSON(phase: "approved", requestId: requestID, token: token, tokenGeneration: "1.0"),
        "zero generation": stateJSON(phase: "approved", requestId: requestID, token: token, tokenGeneration: "0"),
        "generation above 2^53 - 1": stateJSON(phase: "approved", requestId: requestID, token: token, tokenGeneration: "9007199254740992"),
        "missing generation": stateJSON(phase: "approved", requestId: requestID, token: token),
    ]

    @Test(arguments: invalidStates.keys.sorted())
    func refusesStoredStateWith(_ defect: String) async throws {
        let stored = try #require(Self.invalidStates[defect])
        let f = Fixture(stored)
        #expect(await f.run("propose") == failure)
        #expect(await f.run("collect") == failure)
        #expect(f.raw == stored)
        #expect(f.events == ["lock", "load", "unlock", "lock", "load", "unlock"])
    }

    @Test func aReadErrorIsNotTreatedAsMissingState() async {
        let f = Fixture(pendingJSON)
        f.loadError = SyntheticError()
        #expect(await f.run("propose") == failure)
        #expect(await f.run("collect") == failure)
        #expect(f.raw == pendingJSON)
        #expect(f.events == ["lock", "load", "unlock", "lock", "load", "unlock"])
    }

    @Test func reportsAMissingKeychainEntitlementWhenReading() async {
        let f = Fixture(pendingJSON)
        f.loadError = EnrollmentStoreError.missingEntitlement
        let expected = EnrollmentResult(.keychainEntitlementMissing)
        #expect(await f.run("propose") == expected)
        #expect(await f.run("collect") == expected)
        #expect(f.events == ["lock", "load", "unlock", "lock", "load", "unlock"])
    }

    @Test func reportsAMissingKeychainEntitlementBeforeAnyProposal() async {
        let f = Fixture()
        f.writeError = { _ in EnrollmentStoreError.missingEntitlement }
        #expect(await f.run("propose") == EnrollmentResult(.keychainEntitlementMissing))
        #expect(f.events == ["lock", "load", "secret", "create:prepared", "unlock"])
    }

    @Test func aLockedKeychainStopsBeforeAnyProposal() async {
        let f = Fixture()
        f.writeError = { _ in EnrollmentStoreError.locked }
        #expect(await f.run("propose") == EnrollmentResult(.keychainLocked))
        #expect(f.events == ["lock", "load", "secret", "create:prepared", "unlock"])
    }

    @Test func aHeldLockStopsTheRunBeforeReading() async throws {
        let f = Fixture(pendingJSON)
        let handle = try f.acquire()
        #expect(await f.run("collect") == failure)
        #expect(await f.run("propose") == failure)
        handle.release()
        #expect(f.events == ["lock", "unlock"])
    }

    @Test func refusesToCreateOverAnExistingItem() async {
        // The fake store, like the Keychain, refuses a second create.
        let f = Fixture()
        f.proposalReply = { requestID }
        #expect(await f.run("propose") == proposed)
        #expect(throws: (any Error).self) { try f.create(Data(preparedJSON.utf8)) }
        #expect(f.raw == pendingJSON)
    }
}

@Suite struct OutputTests {
    @Test func printsOnlyTheStatusAndThePublicRequestID() {
        #expect(proposed.jsonLine == #"{"status":"proposed","requestId":"\#(requestID)"}"#)
        #expect(recovery.jsonLine == #"{"status":"recovery_required","requestId":"\#(requestID)"}"#)
        #expect(failure.jsonLine == #"{"status":"failed"}"#)
        #expect(EnrollmentResult(.keychainEntitlementMissing).jsonLine == #"{"status":"keychain_entitlement_missing"}"#)
        #expect(EnrollmentResult(.keychainLocked).jsonLine == #"{"status":"keychain_locked"}"#)
        #expect(EnrollmentResult(.invalidMode).jsonLine == #"{"status":"invalid_mode"}"#)
    }

    @Test func succeedsOnlyWhileEnrollmentIsOnTrack() {
        let succeeding = EnrollmentStatus.allCases.filter { EnrollmentResult($0).succeeded }
        #expect(succeeding == [.proposed, .pending, .approved])
    }

    @Test func descriptionsNeverShowTheSecretOrToken() {
        #expect(!String(describing: expectedPoll).contains(secret))
        #expect(!String(reflecting: expectedPoll).contains(secret))
        #expect(!String(describing: approval).contains(token))
        #expect(!String(reflecting: approval).contains(token))
    }

    @Test func hashesTheDecodedSecretBytes() {
        #expect(EnrollmentFormat.sha256Hex(secretBytes) == secretHash)
        #expect(EnrollmentFormat.bytes(fromHex: secret) == secretBytes)
        #expect(EnrollmentFormat.hex(secretBytes) == secret)
    }

    @Test func systemRandomnessReturnsThirtyTwoFreshBytes() throws {
        let source = SystemEnrollmentSecretSource()
        let first = try source.randomBytes()
        let second = try source.randomBytes()
        #expect(first.count == 32)
        #expect(second.count == 32)
        #expect(first != second)
    }
}
