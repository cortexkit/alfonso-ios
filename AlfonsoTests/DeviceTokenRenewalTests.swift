import CryptoKit
import Foundation
import Security
import SubcFed
import Testing
@testable import Alfonso

private enum RenewalCorpus {
    struct Corpus: Decodable {
        let transcript: String
        let ed25519_private_seed_hex: String
        let vectors: [Vector]
    }
    struct Vector: Decodable, Sendable {
        let name: String
        let step: String
        let request: Request
        let reply: Reply
    }
    struct Request: Decodable, Sendable {
        let method: String
        let path: String
        let authorization: String
        let body: String
    }
    struct Reply: Decodable, Sendable {
        let http_status: Int
        let body: String
        let retry_after: String?
    }
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/renewal-vectors-v1")
    static func corpus() throws -> Corpus {
        try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: directory.appendingPathComponent("renewal.json")))
    }
    static func vector(_ step: String, _ name: String = "accepted") throws -> Vector {
        try #require(corpus().vectors.first { $0.step == step && $0.name == name })
    }
    static func token() throws -> String { try String(vector("challenge").request.authorization.dropFirst(7)) }
    static func renewedToken() throws -> String {
        try JSONDecoder().decode(RenewalReply.self, from: Data(vector("renew").reply.body.utf8)).device_token
    }
    static func key() throws -> Curve25519.Signing.PrivateKey {
        let hex = try corpus().ed25519_private_seed_hex
        let bytes = stride(from: 0, to: hex.count, by: 2).map { offset in
            UInt8(hex.dropFirst(offset).prefix(2), radix: 16)!
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: Data(bytes))
    }
}

private actor RenewalHTTP {
    enum Entry: Sendable { case reply(RenewalCorpus.Reply); case lost }
    var entries: [Entry]
    private(set) var requests: [URLRequest] = []
    private var holdFirst: Bool
    private var held: CheckedContinuation<Void, Never>?
    private var waiting: CheckedContinuation<Void, Never>?
    init(_ entries: [Entry], holdFirst: Bool = false) { self.entries = entries; self.holdFirst = holdFirst }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let entry = entries.isEmpty ? Entry.lost : entries.removeFirst()
        if holdFirst && requests.count == 1 {
            await withCheckedContinuation { held = $0; waiting?.resume(); waiting = nil }
        }
        switch entry {
        case .lost: throw URLError(.networkConnectionLost)
        case let .reply(reply):
            let headers = reply.retry_after.map { ["Retry-After": $0] } ?? [:]
            return (Data(reply.body.utf8), HTTPURLResponse(url: request.url!, statusCode: reply.http_status,
                                                         httpVersion: nil, headerFields: headers)!)
        }
    }
    func waitForHeldRequest() async {
        if held != nil { return }
        await withCheckedContinuation { waiting = $0 }
    }
    func release() { held?.resume(); held = nil }
}

private actor RenewalSignCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private actor RenewalThresholdGate {
    private var held: CheckedContinuation<Bool, Never>?
    private var waiting: CheckedContinuation<Void, Never>?
    func check() async -> Bool {
        await withCheckedContinuation { held = $0; waiting?.resume(); waiting = nil }
    }
    func waitUntilHeld() async {
        if held != nil { return }
        await withCheckedContinuation { waiting = $0 }
    }
    func release() { held?.resume(returning: false); held = nil }
}

private final class PausingRenewalBacking: TokenKeychainBacking, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data
    private var reads = 0
    let comparisonStarted = DispatchSemaphore(value: 0)
    let releaseComparison = DispatchSemaphore(value: 0)
    init(token: String) { data = Data(token.utf8) }
    func update(_ data: Data) -> OSStatus { lock.withLock { self.data = data }; return errSecSuccess }
    func add(_ data: Data) -> OSStatus { update(data) }
    func read() -> Data? {
        let (snapshot, pause) = lock.withLock { reads += 1; return (data, reads == 2) }
        if pause {
            comparisonStarted.signal()
            _ = releaseComparison.wait(timeout: .now() + 5)
        }
        return snapshot
    }
}

private func waitForSemaphore(_ semaphore: DispatchSemaphore, seconds: Double) async -> Bool {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            continuation.resume(returning: semaphore.wait(timeout: .now() + seconds) == .success)
        }
    }
}

@Suite struct RenewalAtomicCustodyTests {
    @Test func enrollmentWinsConditionalReplacementRace() async throws {
        let token = try RenewalCorpus.token()
        let enrolled = try replacingClaim("token_id", with: "new-enrollment", token: token)
        let backing = PausingRenewalBacking(token: token)
        let store = DeviceTokenStore(backing: backing)
        let http = RenewalHTTP(try RenewalHarness.success())
        let key = try RenewalCorpus.key()
        let renewal = DeviceTokenRenewal(client: DeviceTokenRenewalClient(transport: { try await http.send($0) }),
                                        load: { store.load() }, replace: { try store.replace(expected: $0, with: $1) },
                                        sign: { try key.signature(for: $0) },
                                        now: { Date(timeIntervalSince1970: 1_800_000_000) },
                                        stateStore: RenewalStateStore(defaults: UserDefaults(suiteName: UUID().uuidString)!))
        let flight = Task.detached { await renewal.trigger(force: true) }
        defer { backing.releaseComparison.signal() }
        try #require(await waitForSemaphore(backing.comparisonStarted, seconds: 5))
        let enrollmentStarted = DispatchSemaphore(value: 0)
        let enrollmentFinished = DispatchSemaphore(value: 0)
        let enrollment = Task.detached {
            enrollmentStarted.signal()
            try DeviceTokenStore(backing: backing).store(enrolled)
            enrollmentFinished.signal()
        }
        try #require(await waitForSemaphore(enrollmentStarted, seconds: 5))
        // An unlocked compare lets enrollment complete while its stale read is
        // paused. With atomic custody, enrollment waits and writes last instead.
        _ = await waitForSemaphore(enrollmentFinished, seconds: 0.3)
        backing.releaseComparison.signal()
        await flight.value
        try await enrollment.value
        #expect(store.load() == enrolled)
        #expect(try store.replace(expected: token, with: RenewalCorpus.renewedToken()) == false)
        #expect(store.load() == enrolled)
    }
}

@Suite struct WebSocketProbeFinishTests {
    @Test func diagnosticsCannotRequestRenewalOrExposeFreeText() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Enrollment/WebSocketProbe.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(source.contains("final class WebSocketProbe"))
        #expect(!source.contains("RendezvousService"))
        #expect(!source.contains("observeClose"))
        #expect(!source.contains("legacyDescription"))
        #expect(!source.contains("shortError("))
    }

    @Test func concurrentProbeFinishResumesOnce() async {
        for _ in 0..<100 {
            let probe = WebSocketProbe()
            var finishers: Task<Void, Never>?
            let outcome = await probe.waitForOutcome {
                finishers = Task.detached {
                    await withTaskGroup(of: Void.self) { group in
                        for _ in 0..<32 {
                            group.addTask {
                                probe.finish(.succeeded)
                            }
                        }
                    }
                }
            }
            await finishers?.value
            #expect(outcome == .succeeded)
            probe.finish(.failed)
        }
    }

    @Test(arguments: [false, true])
    func bothExpiryCallbacksAreReadOnlyInDiagnostics(closeFirst: Bool) async {
        let reason = Data("device_token_expired".utf8)
        let probe = WebSocketProbe()
        let result = await probe.waitForOutcome {
            if closeFirst { probe.closed(code: 4003, reason: reason) }
            probe.received(.failure(URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "private error"])),
                           code: 4003, reason: reason)
        }
        #expect(result == .refused)
        probe.closed(code: 4003, reason: reason)
        probe.received(.failure(URLError(.badServerResponse)), code: 4003, reason: reason)
    }

    @Test(arguments: [(1001, WebSocketProbe.Outcome.failed), (1008, .refused), (1011, .failed), (4003, .failed)])
    func closeWithoutAnExplicitDenialIsNotARefusal(_ code: Int, _ expected: WebSocketProbe.Outcome) async {
        let probe = WebSocketProbe()
        let result = await probe.waitForOutcome { probe.closed(code: code, reason: Data("private reason".utf8)) }
        #expect(result == expected)
    }

    @Test func explicitExpiryCloseIsARefusalEvenBeforeReceiveCallback() async {
        let probe = WebSocketProbe()
        let result = await probe.waitForOutcome {
            probe.closed(code: 4003, reason: Data("device_token_expired".utf8))
        }
        #expect(result == .refused)
    }

    @Test func noFirstFrameTimesOutAndAnActualFrameSucceedsWithoutExposingIt() async {
        let timeout = await WebSocketProbe().waitForOutcome(timeout: .zero) {}
        #expect(timeout == .timedOut)
        let probe = WebSocketProbe()
        let frame = await probe.waitForOutcome { probe.received(.success(.string("private frame")), code: 0, reason: nil) }
        #expect(frame == .succeeded)
    }

    @Test func cancellationCompletesBeforeLateCallbacksWithoutRenewal() async {
        let (events, start) = AsyncStream<Void>.makeStream()
        let probe = WebSocketProbe()
        let task = Task { await probe.waitForOutcome { start.yield(()); start.finish() } }
        for await _ in events { break }
        task.cancel()
        let completion = await task.value
        #expect(completion == .cancelled)
        probe.closed(code: 4003, reason: Data("device_token_expired".utf8))
        probe.received(.failure(URLError(.badServerResponse)), code: 4003, reason: Data("device_token_expired".utf8))
    }
}

private final class RenewalCustody: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String
    private var date: Date
    private let fails: Bool
    init(token: String, now: Date, fails: Bool = false) { value = token; date = now; self.fails = fails }
    func load() -> String? { lock.withLock { value } }
    func store(_ token: String) throws {
        if fails { throw DeviceTokenStoreError.writeFailed(-50) }
        lock.withLock { value = token }
    }
    func replace(_ expected: String, _ token: String) throws -> Bool {
        try lock.withLock {
            guard value == expected else { return false }
            if fails { throw DeviceTokenStoreError.writeFailed(-50) }
            value = token
            return true
        }
    }
    func now() -> Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
}

/// Every time the app was told to leave the account.
private actor RenewalRemovals {
    private(set) var reasons: [AccountDeletionGate.Reason] = []
    func note(_ reason: AccountDeletionGate.Reason, _ generation: UUID?) { reasons.append(reason) }
}

private struct RenewalHarness: Sendable {
    let http: RenewalHTTP
    let custody: RenewalCustody
    let stateStore: RenewalStateStore
    let renewal: DeviceTokenRenewal
    let removals = RenewalRemovals()
    init(entries: [RenewalHTTP.Entry], now: Date = Date(timeIntervalSince1970: 1_800_000_000),
         token: String? = nil, storeFails: Bool = false, holdFirst: Bool = false,
         sign: (@Sendable (Data) async throws -> Data)? = nil,
         withinRenewalWindow: @escaping @Sendable (Date, Date) async -> Bool = {
             $0.timeIntervalSince($1) <= 30 * 86_400
         }) throws {
        http = RenewalHTTP(entries, holdFirst: holdFirst)
        custody = RenewalCustody(token: try token ?? RenewalCorpus.token(), now: now, fails: storeFails)
        stateStore = RenewalStateStore(defaults: UserDefaults(suiteName: "RenewalTests.\(UUID().uuidString)")!)
        let http = self.http, custody = self.custody, key = try RenewalCorpus.key()
        renewal = DeviceTokenRenewal(client: DeviceTokenRenewalClient(transport: { try await http.send($0) }),
                                    load: { custody.load() }, replace: { try custody.replace($0, $1) },
                                    sign: sign ?? { try key.signature(for: $0) }, now: { custody.now() },
                                    stateStore: stateStore, withinRenewalWindow: withinRenewalWindow,
                                    leaveAccount: { [removals] in await removals.note($0, $1) })
    }
    func state() throws -> RenewalState {
        try #require(stateStore.load())
    }
    func relaunch() throws -> DeviceTokenRenewal {
        let key = try RenewalCorpus.key(), http = self.http, custody = self.custody
        return DeviceTokenRenewal(client: DeviceTokenRenewalClient(transport: { try await http.send($0) }),
                                  load: { custody.load() }, replace: { try custody.replace($0, $1) },
                                  sign: { try key.signature(for: $0) }, now: { custody.now() }, stateStore: stateStore,
                                  leaveAccount: { [removals] in await removals.note($0, $1) })
    }
    static func success() throws -> [RenewalHTTP.Entry] {
        try [.reply(RenewalCorpus.vector("challenge").reply), .reply(RenewalCorpus.vector("renew").reply)]
    }
}

@Suite struct RenewalProducerTests {
    @Test func renewalFixtureHashes() throws {
        for (file, digest) in [
            ("renewal.json", "db64c094b196eff84e75b1b411cf6b86b8e3c8c356baf0d1e877fe6773356edf"),
            ("README.md", "79914c123c618bfceca2345b4c4406bf847951834b202e9a663aeb06126e0d84"),
        ] {
            let data = try Data(contentsOf: RenewalCorpus.directory.appendingPathComponent(file))
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == digest)
        }
    }

    @Test func renewalTranscriptAndSignature() throws {
        let vector = try RenewalCorpus.vector("challenge")
        let challenge = try JSONDecoder().decode(RenewalChallenge.self, from: Data(vector.reply.body.utf8))
        let claims = try RenewalTokenClaims.decode(RenewalCorpus.token())
        let transcript = try DeviceTokenRenewalClient().transcript(claims: claims, challenge: challenge)
        #expect(transcript == Data(try RenewalCorpus.corpus().transcript.utf8))
        let key = try RenewalCorpus.key()
        #expect(key.publicKey.isValidSignature(try key.signature(for: transcript), for: transcript))
        let custom = DeviceTokenRenewalClient(baseURL: URL(string: "https://test.example")!)
        #expect(String(data: try custom.transcript(claims: claims, challenge: challenge), encoding: .utf8)?
            .contains("|test.example|") == true)
    }

    @Test func everyVectorRequestAndDecoder() async throws {
        for vector in try RenewalCorpus.corpus().vectors {
            let http = RenewalHTTP([.reply(vector.reply)])
            let client = DeviceTokenRenewalClient(transport: { try await http.send($0) })
            let token = String(vector.request.authorization.dropFirst(7))
            do {
                if vector.step == "challenge" {
                    _ = try await client.challenge(token: token)
                } else {
                    let body = try JSONSerialization.jsonObject(with: Data(vector.request.body.utf8)) as! [String: String]
                    _ = try await client.renew(token: token, challengeID: body["challenge_id"]!,
                                               signatureHex: body["ed25519_sig_hex"]!)
                }
                #expect(vector.name == "accepted")
            } catch let refusal as DeviceTokenRenewalRefusal {
                #expect(refusal.error == vector.name)
                #expect(refusal.retry_after_s.map(String.init) == vector.reply.retry_after)
            }
            let request = try #require(await http.requests.first)
            #expect(request.httpMethod == vector.request.method)
            #expect(request.url?.path == vector.request.path)
            #expect(request.value(forHTTPHeaderField: "Authorization") == vector.request.authorization)
            #expect(request.httpBody == Data(vector.request.body.utf8))
        }
    }
}

@Suite struct RenewalBehaviorTests {
    @Test func renewedTokenStoredAndOutcome() async throws {
        let harness = try RenewalHarness(entries: RenewalHarness.success())
        await harness.renewal.trigger()
        #expect(harness.custody.load() == (try RenewalCorpus.renewedToken()))
        #expect(try harness.state().outcome == .renewed(harness.custody.now()))
        let requests = await harness.http.requests
        let body = try JSONSerialization.jsonObject(with: #require(requests.last?.httpBody)) as! [String: String]
        let sig = try #require(body["ed25519_sig_hex"])
        let bytes = stride(from: 0, to: sig.count, by: 2).map { UInt8(sig.dropFirst($0).prefix(2), radix: 16)! }
        #expect(try RenewalCorpus.key().publicKey.isValidSignature(Data(bytes), for: Data(RenewalCorpus.corpus().transcript.utf8)))
    }

    @Test func expiredTokenRenews() async throws {
        let harness = try RenewalHarness(entries: RenewalHarness.success())
        await harness.renewal.trigger()
        #expect(await harness.http.requests.count == 2)
    }

    @Test func everyRefusalMapsAndPersists() async throws {
        for vector in try RenewalCorpus.corpus().vectors where vector.name != "accepted" {
            var entries: [RenewalHTTP.Entry] = []
            if vector.step == "renew" { entries.append(.reply(try RenewalCorpus.vector("challenge").reply)) }
            entries.append(.reply(vector.reply))
            if ["challenge_expired", "challenge_spent"].contains(vector.name) {
                entries += [.reply(try RenewalCorpus.vector("challenge").reply), .reply(vector.reply)]
            }
            let harness = try RenewalHarness(entries: entries)
            await harness.renewal.trigger()
            let state = try harness.state()
            if let reason = RenewalStopReason(rawValue: vector.name) {
                #expect(state.stop == reason)
                #expect(state.outcome == .stopped(reason))
                #expect(await harness.renewal.confirmsRemoval() == (reason == .deviceRemoved))
                #expect(harness.stateStore.isRemoved { harness.custody.load() } == (reason == .deviceRemoved))
                #expect(await harness.removals.reasons.count == (reason == .deviceRemoved ? 1 : 0))
                try await harness.relaunch().trigger(force: true)
                #expect(await harness.removals.reasons.count == (reason == .deviceRemoved ? 2 : 0),
                        "the app can have ended before it left the account")
                #expect(await harness.http.requests.count == entries.count)
                try harness.custody.store(replacingClaim("token_id", with: "new-enrollment", token: RenewalCorpus.token()))
                #expect(!harness.stateStore.isRemoved { harness.custody.load() }, "a new sign-in")
                await harness.renewal.trigger()
                #expect(try harness.state().stop == nil)
                #expect(await harness.http.requests.count == entries.count + 1)
            } else if let seconds = vector.reply.retry_after.flatMap(Int.init) {
                #expect(state.notBefore == harness.custody.now().addingTimeInterval(TimeInterval(seconds)))
                #expect(state.outcome == .paused(try #require(state.notBefore)))
                try await harness.relaunch().trigger(force: true)
                #expect(await harness.http.requests.count == entries.count)
            } else {
                #expect(state.outcome == .failed)
                #expect(await harness.http.requests.count == 4)
            }
        }
    }

    /// This phone asked for its removal while a renewal was under way.
    @Test func aRenewalUnderWayDoesNotUndoARemoval() async throws {
        let harness = try RenewalHarness(entries: RenewalHarness.success(), holdFirst: true)
        async let renewal: Void = harness.renewal.trigger()
        await harness.http.waitForHeldRequest()
        await harness.renewal.phoneWasRemoved()
        #expect(await harness.removals.reasons == [.removedHere])
        await harness.http.release()
        await renewal
        #expect(try harness.state().stop == .deviceRemoved)
        #expect(harness.stateStore.isRemoved { harness.custody.load() })
        await harness.renewal.trigger(force: true)
        #expect(await harness.removals.reasons.count == 1)
    }

    /// The answer to this phone's own removal was lost, and the renewal says
    /// that the phone is gone.
    @Test(arguments: [true, false])
    func theRenewalKnowsWhoAskedForTheRemoval(askedHere: Bool) async throws {
        let vector = try #require(try RenewalCorpus.corpus().vectors.first { $0.name == "device_removed" })
        var entries: [RenewalHTTP.Entry] = vector.step == "renew" ? [.reply(try RenewalCorpus.vector("challenge").reply)] : []
        entries.append(.reply(vector.reply))
        let harness = try RenewalHarness(entries: entries)
        #expect(await harness.renewal.confirmsRemoval(askedHere: askedHere))
        #expect(await harness.removals.reasons == [askedHere ? .removedHere : .removedElsewhere])
    }

    /// Only the account's own yes, given after the question, says that the
    /// phone is still in it.
    @Test func onlyAYesOfTheAccountSaysThatThePhoneIsStillInIt() async throws {
        let granted = try RenewalHarness(entries: RenewalHarness.success())
        #expect(await granted.renewal.isStillInAccount())

        let lost = try RenewalHarness(entries: [.lost] + RenewalHarness.success())
        #expect(await !lost.renewal.isStillInAccount())
        #expect(await !lost.renewal.isStillInAccount(), "a question that wasn't asked has no answer")
        #expect(await lost.http.requests.count == 1)
        lost.custody.advance(120)
        #expect(await lost.renewal.isStillInAccount())

        let removed = try #require(try RenewalCorpus.corpus().vectors.first { $0.name == "device_removed" })
        var entries: [RenewalHTTP.Entry] = removed.step == "renew" ? [.reply(try RenewalCorpus.vector("challenge").reply)] : []
        entries.append(.reply(removed.reply))
        let gone = try RenewalHarness(entries: entries)
        #expect(await !gone.renewal.isStillInAccount())
        #expect(await gone.removals.reasons == [.removedElsewhere])
    }

    /// The renewal that was under way is granted, the one asked for isn't.
    @Test func anAnswerFromBeforeTheQuestionDoesNotCount() async throws {
        let harness = try RenewalHarness(entries: RenewalHarness.success(), holdFirst: true)
        async let earlier: Void = harness.renewal.trigger(force: true)
        await harness.http.waitForHeldRequest()
        async let answer = harness.renewal.isStillInAccount()
        await WatchTestSupport.settle()
        await harness.http.release()
        await earlier
        #expect(await !answer)
        #expect(await harness.http.requests.count == 3, "the account wasn't asked anew")
    }

    @Test func freshChallengeRetrySucceeds() async throws {
        for code in ["challenge_expired", "challenge_spent"] {
            let second = RenewalChallenge(challenge_id: "fresh-challenge", nonce: "fresh-nonce", expires_at_ms: "1800000060000")
            let secondBody = try JSONSerialization.data(withJSONObject: [
                "challenge_id": second.challenge_id, "nonce": second.nonce, "expires_at_ms": second.expires_at_ms,
            ])
            let entries = try [RenewalHTTP.Entry.reply(RenewalCorpus.vector("challenge").reply),
                               .reply(RenewalCorpus.vector("renew", code).reply),
                               .reply(.init(http_status: 200, body: String(decoding: secondBody, as: UTF8.self), retry_after: nil)),
                               .reply(RenewalCorpus.vector("renew").reply)]
            let harness = try RenewalHarness(entries: entries)
            await harness.renewal.trigger()
            #expect(await harness.http.requests.count == 4)
            #expect(harness.custody.load() == (try RenewalCorpus.renewedToken()))
            let requests = await harness.http.requests
            let body = try JSONSerialization.jsonObject(with: #require(requests.last?.httpBody)) as! [String: String]
            #expect(body["challenge_id"] == second.challenge_id)
            let hex = try #require(body["ed25519_sig_hex"])
            let signature = Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(hex.dropFirst($0).prefix(2), radix: 16)! })
            let transcript = try DeviceTokenRenewalClient().transcript(claims: RenewalTokenClaims.decode(RenewalCorpus.token()), challenge: second)
            #expect(try RenewalCorpus.key().publicKey.isValidSignature(signature, for: transcript))
        }
    }

    @Test func lostReplyRecoveredOnNextTrigger() async throws {
        let entries = try [RenewalHTTP.Entry.reply(RenewalCorpus.vector("challenge").reply), .lost] + RenewalHarness.success()
        let harness = try RenewalHarness(entries: entries)
        await harness.renewal.trigger()
        #expect(harness.custody.load() == (try RenewalCorpus.token()))
        #expect(try harness.state().outcome == .failed)
        #expect(await harness.http.requests.count == 2)
        // A lost reply is retryable, but successive lifecycle triggers must wait
        // out the shared failure floor before sending another challenge.
        harness.custody.advance(120)
        await harness.renewal.trigger()
        #expect(harness.custody.load() == (try RenewalCorpus.renewedToken()))
        let authorization = "Bearer \(try RenewalCorpus.token())"
        #expect(await harness.http.requests.allSatisfy {
            $0.value(forHTTPHeaderField: "Authorization") == authorization
        })
    }

    @Test func storeFailureKeepsHeldToken() async throws {
        let harness = try RenewalHarness(entries: RenewalHarness.success(), storeFails: true)
        await harness.renewal.trigger()
        #expect(harness.custody.load() == (try RenewalCorpus.token()))
        #expect(try harness.state().outcome == .storeFailed)
    }

    @Test func unrecognizedFailuresWaitForNextTrigger() async throws {
        for entry in [RenewalHTTP.Entry.lost,
                      .reply(.init(http_status: 503, body: "not JSON", retry_after: nil)),
                      .reply(.init(http_status: 409, body: "{\"error\":\"new_error\"}", retry_after: nil))] {
            let harness = try RenewalHarness(entries: [entry])
            await harness.renewal.trigger()
            #expect(await harness.http.requests.count == 1)
            #expect(try harness.state().outcome == .failed)
            #expect(harness.custody.load() == (try RenewalCorpus.token()))
        }
    }

    @Test func enrollmentDuringFlightNotOverwritten() async throws {
        let harness = try RenewalHarness(entries: RenewalHarness.success(), holdFirst: true)
        let first = Task { await harness.renewal.trigger() }
        await harness.http.waitForHeldRequest()
        let replacement = try replacingClaim("token_id", with: "replacement", token: RenewalCorpus.token())
        try harness.custody.store(replacement)
        await harness.http.release()
        await first.value
        #expect(harness.custody.load() == replacement)
    }
}

private func replacingClaim(_ field: String, with value: String, token: String) throws -> String {
    let segment = token.split(separator: ".").first!
    var body = try JSONSerialization.jsonObject(with: WanMaterial.dataFromBase64URL(String(segment))!) as! [String: String]
    body[field] = value
    let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    return data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") + "." + token.split(separator: ".").last!
}

@Suite struct RenewalThresholdTests {
    @Test func thirtyDayThreshold() async throws {
        let expiry = try RenewalTokenClaims.decode(RenewalCorpus.token()).expiry
        let early = try RenewalHarness(entries: RenewalHarness.success(), now: expiry.addingTimeInterval(-30 * 86_400 - 1))
        await early.renewal.trigger()
        #expect(await early.http.requests.isEmpty)
        let due = try RenewalHarness(entries: RenewalHarness.success(), now: expiry.addingTimeInterval(-30 * 86_400))
        await due.renewal.trigger()
        #expect(await due.http.requests.count == 2)
    }

    @Test func authRefusalBypassesThreshold() async throws {
        let expiry = try RenewalTokenClaims.decode(RenewalCorpus.token()).expiry
        let harness = try RenewalHarness(entries: RenewalHarness.success(), now: expiry.addingTimeInterval(-40 * 86_400))
        await harness.renewal.trigger(force: true)
        #expect(await harness.http.requests.count == 2)
    }
}

@Suite struct RenewalGuardTests {
    private func rejectedReply(token: String, expiry: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["device_token": token, "token_expires_at_ms": expiry])
        let harness = try RenewalHarness(entries: [
            .reply(RenewalCorpus.vector("challenge").reply),
            .reply(.init(http_status: 200, body: String(decoding: body, as: UTF8.self), retry_after: nil)),
        ])
        await harness.renewal.trigger()
        #expect(harness.custody.load() == (try RenewalCorpus.token()))
        #expect(try harness.state().outcome == .invalidReply)
    }

    @Test func renewalTokenIDMustMatch() async throws {
        try await rejectedReply(token: replacingClaim("token_id", with: "wrong-id", token: RenewalCorpus.renewedToken()),
                                expiry: "1807776000000")
    }
    @Test func renewalTokenVersionMustMatch() async throws {
        let heldVersion = try RenewalTokenClaims.decode(RenewalCorpus.token()).tokenVersion
        try await rejectedReply(token: replacingClaim("token_version", with: heldVersion + "1", token: RenewalCorpus.renewedToken()),
                                expiry: "1807776000000")
    }
    @Test func renewalMACLengthMustMatch() async throws {
        let token = try RenewalCorpus.renewedToken().split(separator: ".").first! + ".AA"
        try await rejectedReply(token: String(token), expiry: "1807776000000")
    }
    @Test func challengeDelimitersNeverSigned() async throws {
        let counter = RenewalSignCounter()
        for field in ["challenge_id", "nonce"] {
            var challenge = ["challenge_id": "challenge", "nonce": "nonce", "expires_at_ms": "1800000060000"]
            challenge[field] = "bad|value"
            let body = try JSONSerialization.data(withJSONObject: challenge)
            let harness = try RenewalHarness(entries: [.reply(.init(http_status: 200, body: String(decoding: body, as: UTF8.self), retry_after: nil))],
                                             sign: { _ in await counter.increment(); return Data() })
            await harness.renewal.trigger()
            #expect(await counter.count == 0)
            #expect(try harness.state().outcome == .invalidReply)
            #expect(await harness.http.requests.count == 1)
        }
    }
    @Test func renewalReplyExpiryMustMatch() async throws {
        try await rejectedReply(token: RenewalCorpus.renewedToken(), expiry: "1807776000001")
    }
    @Test func renewalExpiryCannotRegress() async throws {
        try await rejectedReply(token: replacingClaim("expires_at_ms", with: "1799999999998", token: RenewalCorpus.renewedToken()),
                                expiry: "1799999999998")
    }
    @Test func renewalIdentityMustMatch() async throws {
        for field in ["account_id", "x25519_pubkey_hex"] {
            try await rejectedReply(token: replacingClaim(field, with: "wrong", token: RenewalCorpus.renewedToken()),
                                    expiry: "1807776000000")
        }
    }
    @Test func malformedRenewalRejected() async throws {
        try await rejectedReply(token: "not.a.token", expiry: "1807776000000")
    }
    @Test func currentExpiryReissueAccepted() async throws {
        let token = try RenewalCorpus.token()
        let body = try JSONSerialization.data(withJSONObject: ["device_token": token, "token_expires_at_ms": "1799999999999"])
        let harness = try RenewalHarness(entries: [.reply(RenewalCorpus.vector("challenge").reply),
                                                  .reply(.init(http_status: 200, body: String(decoding: body, as: UTF8.self), retry_after: nil))])
        await harness.renewal.trigger()
        #expect(try harness.state().outcome == .renewed(harness.custody.now()))
    }
}

@Suite struct RenewalPauseTests {
    @Test func unknownFailureFloorsForcedTriggers() async throws {
        for entry in [RenewalHTTP.Entry.lost,
                      .reply(.init(http_status: 409, body: "{\"error\":\"unknown\"}", retry_after: nil)),
                      .reply(.init(http_status: 200, body: "{\"challenge_id\":\"bad|id\",\"nonce\":\"nonce\",\"expires_at_ms\":\"1800000060000\"}", retry_after: nil))] {
            let harness = try RenewalHarness(entries: [entry] + RenewalHarness.success())
            await harness.renewal.trigger(force: true)
            await harness.renewal.trigger(force: true)
            #expect(await harness.http.requests.count == 1)
            #expect(try harness.state().notBefore == harness.custody.now().addingTimeInterval(120))
            harness.custody.advance(119)
            try await harness.relaunch().trigger(force: true)
            #expect(await harness.http.requests.count == 1)
            harness.custody.advance(1)
            try await harness.relaunch().trigger(force: true)
            #expect(await harness.http.requests.count == 3)
        }
    }
    @Test func retryAfterCappedAtOneDay() async throws {
        let harness = try RenewalHarness(entries: [.reply(.init(http_status: 429, body: "{\"error\":\"rate_limited\",\"retry_after_s\":1000000000}", retry_after: nil))] + RenewalHarness.success())
        await harness.renewal.trigger()
        #expect(try harness.state().notBefore == harness.custody.now().addingTimeInterval(86_400))
        harness.custody.advance(86_399)
        try await harness.relaunch().trigger(force: true)
        #expect(await harness.http.requests.count == 1)
        harness.custody.advance(1)
        try await harness.relaunch().trigger(force: true)
        #expect(await harness.http.requests.count == 3)
    }
    @Test func retryAfterSurvivesRelaunch() async throws {
        let harness = try RenewalHarness(entries: [.reply(RenewalCorpus.vector("challenge", "rate_limited").reply)] + RenewalHarness.success())
        await harness.renewal.trigger()
        harness.custody.advance(119)
        try await harness.relaunch().trigger(force: true)
        #expect(await harness.http.requests.count == 1)
        harness.custody.advance(1)
        try await harness.relaunch().trigger()
        #expect(await harness.http.requests.count == 3)
        #expect(try harness.state().outcome == .renewed(harness.custody.now()))
    }
}

@Suite struct RenewalSingleFlightTests {
    @Test func forcedJoinSurvivesThresholdNoop() async throws {
        let gate = RenewalThresholdGate()
        let expiry = try RenewalTokenClaims.decode(RenewalCorpus.token()).expiry
        let harness = try RenewalHarness(entries: RenewalHarness.success(), now: expiry.addingTimeInterval(-40 * 86_400),
                                         withinRenewalWindow: { _, _ in await gate.check() })
        let first = Task { await harness.renewal.trigger() }
        await gate.waitUntilHeld()
        let forced = Task { await harness.renewal.trigger(force: true) }
        // Keep the threshold suspended while the forced trigger enters the
        // actor, just as the overlapping HTTP-flight test holds its transport.
        try await Task.sleep(for: .milliseconds(100))
        await gate.release()
        await first.value
        await forced.value
        #expect(await harness.http.requests.count == 2)
        #expect(try harness.state().outcome == .renewed(harness.custody.now()))
    }
    @Test func overlappingRenewalsShareFlight() async throws {
        let harness = try RenewalHarness(entries: RenewalHarness.success(), holdFirst: true)
        let first = Task { await harness.renewal.trigger() }
        await harness.http.waitForHeldRequest()
        let others = (0..<16).map { _ in Task { await harness.renewal.trigger(force: true) } }
        // Keep the transport suspended while the queued tasks enter the actor,
        // so the test observes overlapping flights rather than serial requests.
        try await Task.sleep(for: .milliseconds(100))
        await harness.http.release()
        await first.value
        for task in others { await task.value }
        #expect(await harness.http.requests.filter { $0.url?.path.hasSuffix("/challenge") == true }.count == 1)
        #expect(await harness.http.requests.count == 2)
    }
}

@Suite struct RenewalPresentationTests {
    private let locale = Locale(identifier: "en_US_POSIX")
    private let timeZone = TimeZone(secondsFromGMT: 0)!

    private func text(_ outcome: RenewalOutcome, tokenID: String? = nil) throws -> String? {
        let claims = try RenewalTokenClaims.decode(RenewalCorpus.token())
        let data = try JSONEncoder().encode(RenewalState(tokenID: tokenID ?? claims.tokenID, outcome: outcome))
        return try deviceTokenRenewalPresentation(token: RenewalCorpus.token(), stateData: data,
                                                  now: Date(timeIntervalSince1970: 1_800_000_000),
                                                  locale: locale, timeZone: timeZone)
    }
    private func automaticText(stateData: Data, now: Date) throws -> String? {
        try deviceTokenRenewalPresentation(token: RenewalCorpus.token(), stateData: stateData, now: now,
                                           locale: locale, timeZone: timeZone)
    }
    @Test func renewalOutcomeLines() throws {
        #expect(try text(.renewed(Date(timeIntervalSince1970: 1_800_000_000))) == "Renewed today.")
        #expect(try text(.paused(Date(timeIntervalSince1970: 1_800_000_120))) == "Renewal paused: try again after 8:02\u{202f}AM.")
        #expect(try text(.stopped(.deviceRemoved)) == "This phone was removed from your account. Re-enroll to reconnect.")
        #expect(try text(.stopped(.signatureInvalid)) == "Couldn't renew: the account rejected this phone's key. Re-enroll.")
        for reason in RenewalStopReason.allCases {
            let line = try #require(try text(.stopped(reason)))
            if reason.rawValue.contains("_") { #expect(!line.contains(reason.rawValue)) }
            #expect(line.contains("enroll"))
        }
        #expect(try text(.failed)?.contains("try again") == true)
        #expect(try text(.storeFailed)?.contains("save") == true)
        #expect(try text(.invalidReply)?.contains("unexpected reply") == true)
        #expect(try text(.failed, tokenID: "other-token") == "Renews automatically the next time the app opens.")
    }

    @Test func renewalDateUsesSharedWindow() throws {
        let line = try #require(try automaticText(
            stateData: Data(), now: Date(timeIntervalSince1970: 1_700_000_000)))
        #expect(line == "Renews automatically around Dec 16, 2026.")
    }

    @Test func differentTokenStateShowsAutomaticRenewal() throws {
        let state = try JSONEncoder().encode(RenewalState(tokenID: "other-token", outcome: .failed))
        let line = try #require(try automaticText(
            stateData: state, now: Date(timeIntervalSince1970: 1_700_000_000)))
        #expect(line.hasPrefix("Renews automatically around "))
    }

    @Test func pastRenewalWindowDefersUntilNextOpen() throws {
        let line = try #require(try automaticText(
            stateData: Data(), now: Date(timeIntervalSince1970: 1_797_500_000)))
        #expect(line == "Renews automatically the next time the app opens.")
    }
}

@Suite struct RenewalRefusalHookTests {
    private actor Counter {
        var count = 0
        func increment() { count += 1 }
    }
    @Test func rendezvousConnectRefusalClassification() {
        #expect(FedManagementClient.shouldRenewAfterRendezvousConnectFailure(FedWebSocketError.close(.authFailed)))
        #expect(FedManagementClient.shouldRenewAfterRendezvousConnectFailure(FedFailure.relayAuthenticationFailed(code: "relay_close_4003")))
        #expect(FedManagementClient.shouldRenewAfterRendezvousConnectFailure(FedWebSocketError.close(.revoked)))
        for code in [FedWebSocketCloseCode.superseded, .consumed, .violation, .pressure, .idle, .accountDeleted] {
            #expect(!FedManagementClient.shouldRenewAfterRendezvousConnectFailure(FedWebSocketError.close(code)))
        }
        for error: Error in [URLError(.networkConnectionLost),
                             FedWebSocketError.upgradeFailed(urlErrorCode: nil, description: "relay_close_4003"),
                             ManagementCallError(message: "relay_close_4003"),
                             FedFailure.relayAuthenticationFailed(code: "other")] {
            #expect(!FedManagementClient.shouldRenewAfterRendezvousConnectFailure(error))
        }
    }
    @Test func onlyAComputerThatDoesNotKnowThePhoneIsAReasonToAskTheAccount() {
        let unknown = FedFailure.protocolViolation(byeCode: "fed_tombstoned")
        #expect(FedManagementClient.saysPhoneIsUnknown(.disconnected(reason: unknown)))
        #expect(FedManagementClient.saysPhoneIsUnknown(.reconnectWaiting(deadlineNanoseconds: 1, lastFailure: unknown)))
        for reason in [FedFailure.disconnected, .protocolViolation(byeCode: "fed_local_membership_fenced"),
                       .protocolViolation(byeCode: "fed_shutdown"), .noiseAuthenticationFailed] {
            #expect(!FedManagementClient.saysPhoneIsUnknown(.disconnected(reason: reason)))
        }
        #expect(!FedManagementClient.saysPhoneIsUnknown(.ready(sessionID: "one")))
    }

    @Test func rendezvousConnectFailureStartsDetachedRenewal() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/Fed/FedManagementClient.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private static func openRendezvous("))
        let end = try #require(source.range(of: "/// Whether a held control socket", range: start.upperBound..<source.endIndex))
        let method = String(source[start.upperBound..<end.lowerBound])
        let connect = try #require(method.range(of: "try await client.connect()"))
        let catchStart = try #require(method.range(of: "} catch {", range: connect.upperBound..<method.endIndex))
        let wrap = try #require(method.range(of: "let phase = await client.state", range: catchStart.upperBound..<method.endIndex))
        let catchBody = String(method[catchStart.upperBound..<wrap.lowerBound])
            .replacingOccurrences(of: #"(?s)/\*.*?\*/|//[^\n]*"#, with: "", options: .regularExpression)
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        #expect(catchBody.contains("if Self.shouldRenewAfterRendezvousConnectFailure(error) { Task.detached { await DeviceTokenRenewal.shared.trigger(force: true) } }"))
    }
    @Test func httpExpiryRefusalIsExact() async {
        let counter = Counter()
        for (status, body) in [(401, "{\"error\":\"device_token_expired\"}"),
                               (403, "{\"error\":\"device_token_expired\"}"),
                               (401, "{\"error\":\"revoked\"}"),
                               (401, "device_token_expired"),
                               (401, "{\"message\":\"device_token_expired\"}")] {
            let response = HTTPURLResponse(url: RendezvousService.baseURL, statusCode: status, httpVersion: nil, headerFields: nil)!
            await RendezvousService.observeRefusal(data: Data(body.utf8), response: response) { await counter.increment() }
        }
        #expect(await counter.count == 1)
        #expect(RendezvousService.controlURL.host == RendezvousService.baseURL.host)
    }
    @Test func webSocketExpiryReasonMustSurvive() async {
        let counter = Counter()
        for (code, reason) in [(4003, "device_token_expired"), (4003, "auth_failed"),
                               (4001, "device_token_expired"), (4003, "")] {
            await RendezvousService.observeWebSocketClose(code: code, reason: Data(reason.utf8)) { await counter.increment() }
        }
        await RendezvousService.observeWebSocketClose(code: 4003, reason: nil) { await counter.increment() }
        #expect(await counter.count == 1)
    }
}
