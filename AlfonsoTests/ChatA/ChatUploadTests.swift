import CryptoKit
import Foundation
import Network
import SubcFed
import Synchronization
import Testing
import UniformTypeIdentifiers
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

// Pinned from the thalamus repository's phone-uploads-v1 tag at 1dae41f23,
// crates/thalamus-app-reader/test-vectors/phone-uploads-v1. The manifest hash
// below also pins the recording when that foreign revision is not locally available.
private enum UploadSamples {
    static let root = TestFolders.fixtures
        .appendingPathComponent("phone-uploads-v1")
    static func data(_ name: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(name)) }
    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
    }
    static func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}

@Suite(.serialized)
struct ChatUploadTests {
    @Test func uploadAndVoiceRepliesUpdateReachabilityAfterLoss() async throws {
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.manager.disconnect() } }
        _ = try await fixture.manager.ensureClientForTesting()
        await fixture.manager.reportSessionLossForTesting()
        #expect(fixture.manager.reachabilitySnapshot.state == .closed)

        let status = FedOperation.uploadStatus.rawValue
        _ = try await fixture.manager.uploadCall(method: status, params: [:], payload: nil, module: "occipital")
        #expect(fixture.manager.reachabilitySnapshot.state == .answered)
        let firstAnswer = try #require(fixture.manager.reachabilitySnapshot.lastAnswer)

        _ = try await fixture.manager.uploadCall(method: FedOperation.uploadBegin.rawValue, params: [:], payload: nil, module: "occipital")
        #expect(try #require(fixture.manager.reachabilitySnapshot.lastAnswer) > firstAnswer)

        let refusal = Data(#"{"code":"scripted","message":"scripted refusal"}"#.utf8)
        await fixture.peer.answerNext(refusal)
        await #expect(throws: (any Error).self) {
            _ = try await fixture.manager.uploadCall(method: status, params: [:], payload: nil, module: "occipital")
        }
        #expect(fixture.manager.reachabilitySnapshot.state == .closed)

        _ = try await fixture.manager.voiceAppend(params: [:], payload: Data([0]))
        #expect(fixture.manager.reachabilitySnapshot.state == .answered)
        await fixture.peer.answerNext(refusal)
        await #expect(throws: (any Error).self) {
            _ = try await fixture.manager.voiceAppend(params: [:], payload: Data([0]))
        }
        #expect(fixture.manager.reachabilitySnapshot.state == .closed)
    }

    @Test func pinnedPhoneUploadsAreByteForByte() throws {
        let sums = try UploadSamples.data("SHA256SUMS")
        #expect(AttachmentUploadPlan.digestHex(of: sums) == "6d7b0caa3724e5e15cc9d20be1b376c528b6b8b2c49168feffcaaca582e1bd1b")
        let lines = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 84)
        for line in lines {
            let fields = line.split(separator: " ")
            #expect(AttachmentUploadPlan.digestHex(of: try UploadSamples.data(String(fields[1]))) == String(fields[0]))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: UploadSamples.root.path).count == 86)
    }

    @Test func taggedUploadRecordingsMatchTheirManifests() throws {
        let pins = [
            "phone-uploads-folder-check-v1": "3e40d6f7764c0a9836064a84348641fc846ec904eed344692f400afbb432ab80",
            "phone-uploads-prompt-v4": "6ebbd45818834496fc80794c1562841ea6986e593a2ee92171eb7a540e92bab5",
            "phone-uploads-held-v2": "f61e941d6b2d7799e9702507dff7c8dd0abcf745a14f3ca268e63b58487a67d9",
            "phone-uploads-files-need-text-v2": "859fd5d44f049cc90c8f6ceeafbda1e862d24592b0b62a775ac60ce9ed46c34c",
            "phone-uploads-not-permitted-v2": "d801cd5f5b956d063eaf07c43850fed255c6409e18fa3261b16d4202217d66d3",
            "phone-uploads-video-v2": "1b720192988c2057a27fc61af1a5469528cbed9686568ac423bc132886443d48",
            "phone-reader-quick-session-v3": "5ca47d20eaad09b6ed66335316e015f20da898229620c559e403b316f285c8a4",
        ]
        for (directory, pin) in pins {
            let root = UploadSamples.root.deletingLastPathComponent().appendingPathComponent(directory)
            let manifest = try Data(contentsOf: root.appendingPathComponent("SHA256SUMS"))
            #expect(AttachmentUploadPlan.digestHex(of: manifest) == pin)
            var files = Set(["README.md", "SHA256SUMS"])
            for line in String(decoding: manifest, as: UTF8.self).split(separator: "\n") {
                let fields = line.split(separator: " ", maxSplits: 1)
                try #require(fields.count == 2)
                let filename = fields[1].trimmingCharacters(in: .whitespaces)
                files.insert(filename)
                let bytes = try Data(contentsOf: root.appendingPathComponent(filename))
                #expect(AttachmentUploadPlan.digestHex(of: bytes) == String(fields[0]), "\(directory)/\(filename)")
            }
            #expect(try Set(FileManager.default.contentsOfDirectory(atPath: root.path)) == files)
        }
    }

    @Test func recordedRequestsTraverseTheRealFedCallPathWithoutAmbientIdentity() async throws {
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.session.disconnect() } }
        let sending = SendingCalls(client: { _ in fixture.manager })
        let cases: [(String, FedOperation)] = [
            ("01-small-begin", .uploadBegin), ("02-small-chunk", .uploadChunk),
            ("03-small-finish", .uploadFinish), ("04-small-finish-again", .uploadFinish),
            ("05-small-abort-after-finish", .uploadAbort), ("07-chunked-begin", .uploadBegin),
            ("08-chunked-chunk-0", .uploadChunk), ("09-chunked-status-partway", .uploadStatus),
            ("10-chunked-chunk-0-repeat", .uploadChunk), ("11-chunked-chunk-1", .uploadChunk),
            ("12-chunked-chunk-2", .uploadChunk), ("13-chunked-chunk-3", .uploadChunk),
            ("14-chunked-finish", .uploadFinish), ("15-cleaned-name-begin", .uploadBegin),
            ("16-cleaned-name-chunk", .uploadChunk), ("17-cleaned-name-finish", .uploadFinish),
            ("18-aborted-begin", .uploadBegin), ("19-aborted-chunk-offset-gap", .uploadChunk),
            ("20-aborted-finish-incomplete", .uploadFinish), ("21-aborted-abort", .uploadAbort),
            ("22-aborted-status-after-abort", .uploadStatus), ("23-begin-too-large", .uploadBegin),
        ]
        for (name, op) in cases {
            let expected = try UploadSamples.object(name + ".request.json")
            var params: [String: any Sendable] = [:]
            for (key, value) in expected {
                if let string = value as? String { params[key] = string }
                else if let int = value as? Int { params[key] = int }
                else { Issue.record("Unexpected upload parameter type") }
            }
            if op == .uploadBegin { params["harness"] = "broca" }
            let reply: Data
            if name.hasPrefix("22-") {
                reply = try JSONSerialization.data(withJSONObject: ["code": "upload_unknown", "message": "no such upload"])
            } else { reply = try UploadSamples.data(name + ".json") }
            await fixture.peer.answerNext(reply)
            var payload: Data?
            if op == .uploadChunk {
                let description = String(decoding: try UploadSamples.data(name + ".payload-sha256.txt"), as: UTF8.self)
                let size = try #require(Int(description.split(separator: " ")[1]))
                // The recordings retain payload hashes and lengths, not the bytes.
                // Wire replay checks framing/length; the driver test verifies actual digests.
                payload = Data(repeating: 0x61, count: size)
            }
            let end = await sending.run(.init(computer: "upload-test", service: "occipital", operation: op.rawValue,
                params: try JSONSerialization.data(withJSONObject: params), piece: payload))
            if let refusal = (try JSONSerialization.jsonObject(with: reply) as? [String: Any])?["code"] as? String {
                guard case let .refused(code, _, _) = end else { Issue.record("Expected refusal for \(name)"); continue }
                #expect(code == refusal)
            } else {
                guard case let .answered(body) = end else { Issue.record("Expected answer for \(name)"); continue }
                let result = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                let expectedResult = try #require((JSONSerialization.jsonObject(with: reply) as? [String: Any])?["result"] as? [String: Any])
                #expect(NSDictionary(dictionary: result) == NSDictionary(dictionary: expectedResult))
            }
            let sent = try #require(await fixture.peer.calls.last)
            #expect(sent.method == op.rawValue)
            #expect(sent.module == "occipital")
            var actual = try #require(JSONSerialization.jsonObject(with: sent.params) as? [String: Any])
            if op == .uploadBegin {
                #expect(actual.removeValue(forKey: "harness") as? String == "broca")
            }
            // This older recording omitted harness. Compare its original fields
            // byte-for-byte in value, plus the target harness required by routing.
            #expect(NSDictionary(dictionary: actual) == NSDictionary(dictionary: expected))
            #expect(sent.payload.count == payload?.count ?? 0)
        }
        await fixture.peer.answerNext(Data(#"{"result":{"upload_id":"head","chunk_bytes":1048576,"expires_at":1999999999999}}"#.utf8))
        _ = try await UploadWireCalls(client: fixture.manager).request(.uploadBegin, params: ["session": "ses_head", "harness": "opencode", "name": "photo.jpg", "mime": "image/jpeg", "size": 1, "sha256": String(repeating: "a", count: 64)])
        let head = try #require(await fixture.peer.calls.last)
        let fields = try #require(JSONSerialization.jsonObject(with: head.params) as? [String: Any])
        #expect(Set(fields.keys) == ["session", "harness", "name", "mime", "size", "sha256"])
        #expect(fields["session"] as? String == "ses_head")
        #expect(fields["harness"] as? String == "opencode")
    }

    @Test(.timeLimit(.minutes(1))) func aRecordedButOmittedReplyStillFencesLaterUploadWrites() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        let fixture = try await UploadWireFixture.connected(limit: 4, defaultDeadlineMs: 100, log: log)
        defer { Task { await fixture.manager.disconnect() } }
        let uploader = UploadWireCalls(client: fixture.manager)
        let bytes = Data(0..<8)
        let begun = try await uploader.begin(session: "s", harness: "broca", name: "clip.bin",
            mime: "application/octet-stream", size: bytes.count, sha256: AttachmentUploadPlan.digestHex(of: bytes))
        let id = try #require(begun["upload_id"] as? String)
        let lost = await fixture.peer.dropNextReply(for: "upload.chunk", recoveryStatus: .bodyOmitted)
        let first = Task {
            try await fixture.manager.uploadCall(method: "upload.chunk", params: ["upload_id": id, "offset": 0], payload: bytes.prefix(4), module: "occipital")
        }
        defer { first.cancel() }
        var replies = lost.makeAsyncIterator()
        try #require(await replies.next() != nil)
        fixture.clock.advance(byMilliseconds: 5_101)
        await #expect(throws: UploadWriteInterruption.ownEffectUnknown) { _ = try await first.value }

        let status = try await uploader.request(.uploadStatus, params: ["upload_id": id])
        #expect(status["committed"] as? Int == 4)
        await #expect(throws: UploadWriteInterruption.fencedLocally) {
            _ = try await uploader.request(.uploadChunk, params: ["upload_id": id, "offset": 4], payload: bytes.suffix(4))
        }
        let calls = await fixture.peer.calls
        #expect(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.status"])
        #expect(calls.map(\.connection) == [1, 1, 2])
        let rows = try await uploadWriteLog(log)
        #expect(rows.map(\.outcome) == ["settled", "own-effect-unknown", "fenced-locally"])
        #expect(rows.map(\.byteCount) == [0, 4, 4])
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func aPollDuringTheReplacementDialDoesNotCancelUploadRecovery() async throws {
        let dialGate = HeldSleep()
        let hold: Duration = .seconds(17)
        let fixture = try await UploadWireFixture.connected(limit: 4, defaultDeadlineMs: 100, beforeDial: { connection in
            if connection == 2 { await dialGate.sleep(hold) }
        })
        defer { Task { await fixture.manager.disconnect() } }
        let uploader = UploadWireCalls(client: fixture.manager)
        let bytes = Data(0..<4)
        let begin = try await uploader.begin(session: "s", harness: "broca", name: "clip.bin",
            mime: "application/octet-stream", size: bytes.count, sha256: AttachmentUploadPlan.digestHex(of: bytes))
        let id = try #require(begin["upload_id"] as? String)
        let dropped = await fixture.peer.dropNextReply(for: "upload.chunk")
        let write = Task {
            try await fixture.manager.uploadCall(method: "upload.chunk", params: ["upload_id": id, "offset": 0], payload: bytes, module: "occipital")
        }
        defer { write.cancel() }
        var replies = dropped.makeAsyncIterator()
        try #require(await replies.next() != nil)
        fixture.clock.advance(byMilliseconds: 5_101)
        try #require(await UploadFixtureWaits().eventually { await dialGate.waiting(for: hold) == 1 })
        let connection = await fixture.session.connection
        guard case .dialing = connection.state else {
            Issue.record("The SDK must still be dialing its replacement when the read arrives")
            return
        }

        try #require(connection.recovery != nil)
        // The replacement has not published its catalog yet. A status poll waits
        // for it, and must not stop it.
        let poll = Task { try await uploader.request(.uploadStatus, params: ["upload_id": id])["committed"] as? Int }
        defer { poll.cancel() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await fixture.session.connection.recovery != nil)
        await dialGate.end(hold)
        let reply = try await write.value
        let chunk = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
        #expect(chunk["committed"] as? Int == bytes.count)
        #expect(await fixture.session.connection.recovery == nil)
        let statusConnections = await fixture.peer.effectStatusConnections
        #expect(Set(statusConnections) == [2])
        let status = try await uploader.request(.uploadStatus, params: ["upload_id": id])
        #expect(status["committed"] as? Int == bytes.count)
        #expect(try await poll.value == bytes.count)
        let calls = await fixture.peer.calls
        #expect(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.status", "upload.status"])
        #expect(calls.map(\.connection) == [1, 1, 2, 2])
    }

    @Test @MainActor func aRelayOnlyReconnectMintsAndUsesAnotherPipe() async throws {
        let routes = UploadDialRoutes()
        let fixture = try await UploadWireFixture.connectedThroughManager(routes: routes)
        defer { Task { await fixture.manager.disconnect() } }

        try await fixture.reconnect()

        #expect(routes.minted.withLock { $0 } == [UploadDialRoutes.firstPipe, UploadDialRoutes.nextPipe])
        #expect(await fixture.peer.attemptedRelayPipes == [UploadDialRoutes.firstPipe, UploadDialRoutes.nextPipe])
    }

    @Test @MainActor func aReachableDirectReconnectUsesTheNewAddressWithoutMintingRelay() async throws {
        let routes = UploadDialRoutes(learned: ["192.168.1.10:7700"])
        let fixture = try await UploadWireFixture.connectedThroughManager(routes: routes)
        defer { Task { await fixture.manager.disconnect() } }
        routes.learned.withLock { $0 = ["192.168.1.11:7700"] }

        try await fixture.reconnect()

        #expect(routes.minted.withLock { $0 }.isEmpty)
        #expect(routes.relayProviderCalls.withLock { $0 } == 0)
        #expect(await fixture.peer.attemptedLANHosts == ["192.168.1.10", "192.168.1.11"])
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func aDroppedDirectHandshakeFallsBackWithinTheReconnectCycle() async throws {
        let routes = UploadDialRoutes(learned: ["192.168.1.10:7700"])
        let fixture = try await UploadWireFixture.connectedThroughManager(routes: routes)
        defer { Task { await fixture.manager.disconnect() } }
        var states = await fixture.session.states().makeAsyncIterator()
        routes.learned.withLock { $0 = ["192.168.1.11:7700"] }
        await fixture.peer.dropDirectHandshake(to: "192.168.1.11")
        await fixture.peer.closeCurrentWire()

        try await fixture.advanceReconnect(&states)
        let result = await fixture.nextDialResult(&states)
        guard case .ready? = result else {
            Issue.record("Expected the first reconnect cycle to reach ready; got \(String(describing: result))")
            return
        }
        let attempts = await fixture.peer.attemptedIDs
        try #require(attempts.count == 3)
        #expect(attempts[1] == attempts[2], "the direct handshake and relay must share a cycle")
        #expect(routes.relayProviderCalls.withLock { $0 } == 1)
        #expect(routes.minted.withLock { $0 } == [UploadDialRoutes.firstPipe])
        #expect(await fixture.peer.attemptedLANHosts == ["192.168.1.10", "192.168.1.11"])
        #expect(await fixture.peer.attemptedRelayPipes == [UploadDialRoutes.firstPipe])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    @MainActor func aFailedReconnectRelayDoesNotMintAgainInsideTheWindow(hasDirect: Bool) async throws {
        let routes = UploadDialRoutes(learned: ["192.168.1.10:7700"])
        let fixture = try await UploadWireFixture.connectedThroughManager(routes: routes)
        defer { Task { await fixture.manager.disconnect() } }
        var states = await fixture.session.states().makeAsyncIterator()
        routes.learned.withLock { $0 = hasDirect ? ["192.168.1.11:7700"] : [] }
        await fixture.peer.dropDirectHandshake(to: "192.168.1.11")
        await fixture.peer.dropDirectHandshake(to: "192.168.1.12")
        await fixture.peer.dropRelayDials()
        await fixture.peer.closeCurrentWire()

        try await fixture.advanceReconnect(&states)
        // Wait for the next reconnect delay before replacing the direct address.
        let secondCycle = try await fixture.nextReconnectDeadline(&states)
        routes.learned.withLock { $0 = hasDirect ? ["192.168.1.12:7700"] : [] }
        fixture.clock.advance(byNanoseconds: secondCycle - fixture.clock.nowNanoseconds())
        _ = try await fixture.nextReconnectDeadline(&states)

        #expect(fixture.clock.nowNanoseconds() < 30_000_000_000)
        #expect(routes.minted.withLock { $0 } == [UploadDialRoutes.firstPipe])
        #expect(await fixture.peer.attemptedRelayPipes == [UploadDialRoutes.firstPipe])
        #expect(routes.relayProviderCalls.withLock { $0 } == (hasDirect ? 2 : 0))
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func thePathBelongsToTheReadySessionNotTheClient() async throws {
        let routes = UploadDialRoutes(learned: ["192.168.1.10:7700"])
        let fixture = try await UploadWireFixture.connectedThroughManager(routes: routes)
        defer { Task { await fixture.manager.disconnect() } }
        let manager = fixture.manager
        let first = try #require(await manager.installedPairingSession())
        try #require(await manager.connectionSnapshot().connectedVia == .lanDirect)

        // The SDK keeps the client while it replaces the connection underneath it.
        var cleared = routes.backoffCleared.stream.makeAsyncIterator()
        routes.learned.withLock { $0 = [] }
        try await fixture.reconnect()
        let second = try #require(await manager.installedPairingSession())
        try #require(second.fed === first.fed && second.id != first.id)
        try #require(await fixture.peer.attemptedRelayPipes == [UploadDialRoutes.firstPipe])
        #expect(await manager.connectionSnapshot().connectedVia != .lanDirect)
        try #require(await cleared.next() != nil)
        #expect(await manager.connectionSnapshot().connectedVia == .relay)
        #expect(await manager.connectedAddress == nil)

        routes.learned.withLock { $0 = ["192.168.1.11:7700"] }
        try await fixture.reconnect()
        try #require(await fixture.peer.attemptedLANHosts == ["192.168.1.10", "192.168.1.11"])
        #expect(await manager.connectionSnapshot().connectedVia != .relay)
        #expect(await UploadFixtureWaits().eventually {
            let snapshot = await manager.connectionSnapshot()
            return snapshot.connectedVia == .lanDirect && !snapshot.lanPathUnavailable
        })
        #expect(await manager.connectedAddress == "192.168.1.11:7700")
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func aReadyRelayReconnectLetsTheNextCycleMintAFreshPipe() async throws {
        let routes = UploadDialRoutes(learned: ["192.168.1.10:7700"])
        let fixture = try await UploadWireFixture.connectedThroughManager(routes: routes)
        defer { Task { await fixture.manager.disconnect() } }
        var cleared = routes.backoffCleared.stream.makeAsyncIterator()
        routes.learned.withLock { $0 = [] }

        try await fixture.reconnect()
        try #require(await cleared.next() != nil)
        try await fixture.reconnect()

        #expect(fixture.clock.nowNanoseconds() < 30_000_000_000)
        #expect(routes.minted.withLock { $0 } == [UploadDialRoutes.firstPipe, UploadDialRoutes.nextPipe])
        #expect(await fixture.peer.attemptedRelayPipes == [UploadDialRoutes.firstPipe, UploadDialRoutes.nextPipe])
    }

    /// The SDK keeps the client while it reconnects. A second loss must retire
    /// the second session too, not just the one installed by the original dial.
    @Test(.timeLimit(.minutes(1))) @MainActor func eachAutomaticReconnectRestartsApprovalAndCatalogReads() async throws {
        let routes = UploadDialRoutes(learned: ["192.168.1.10:7700"])
        let fixture = try await UploadWireFixture.connectedThroughManager(routes: routes)
        let manager = fixture.manager
        defer { Task { await manager.disconnect() } }
        var catalogs = manager.catalogsChanged.makeAsyncIterator()
        var current = try #require(await manager.installedPairingSession())
        var serial = try #require(manager.presenceSessionSerial())
        try #require(await catalogs.next() != nil)
        for host in ["192.168.1.11:7700", "192.168.1.12:7700"] {
            routes.learned.withLock { $0 = [host] }
            var states = await fixture.session.states().makeAsyncIterator()
            await fixture.peer.closeCurrentWire()
            let deadline = try await fixture.nextReconnectDeadline(&states)
            try #require(await UploadFixtureWaits().eventually { manager.presenceSessionSerial() == nil })
            #expect(await manager.catalogWatcherForTesting == nil)
            fixture.clock.advance(byNanoseconds: deadline - fixture.clock.nowNanoseconds())
            guard case .ready? = await fixture.nextDialResult(&states) else {
                Issue.record("The same client did not reach ready again")
                return
            }
            let next = try #require(await manager.installedPairingSession())
            try #require(next.fed === current.fed && next.id != current.id)
            try #require(await UploadFixtureWaits().eventually { manager.reachabilitySnapshot.state == .ready })
            let replacement = try #require(manager.presenceSessionSerial())
            #expect(replacement == serial + 1)
            #expect(await manager.catalogWatcherForTesting != nil)
            try #require(await catalogs.next() != nil)
            current = next
            serial = replacement
        }
        await manager.endSessionEventsForTesting()
        var starts = 0
        for await _ in manager.sessionsInstalled { starts += 1 }
        #expect(starts == 3)
        #expect(await fixture.peer.calls.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func aShortRelaySessionRetiresItsApprovalWithoutPublishingAStaleSession() async throws {
        let pause = HeldSleep()
        let readyCount = LockedValue(0)
        let hold = Duration.seconds(15)
        let routes = UploadDialRoutes(learned: ["192.168.1.10:7700"])
        let clock = OperatorTestClock()
        let gate = OperatorAuthorizationGate(notifications: NotificationCenter(), now: { clock.now })
        let fixture = try await UploadWireFixture.connectedThroughManager(routes: routes, authorizationGate: gate) {
            let number = readyCount.withLock { $0 += 1; return $0 }
            if number == 2 { await pause.sleep(hold) }
        }
        let manager = fixture.manager
        defer { Task { await pause.end(hold); await manager.disconnect() } }
        try #require(await UploadFixtureWaits().eventually { readyCount.withLock { $0 } == 1 })
        routes.learned.withLock { $0 = [] }
        try await fixture.reconnect()
        try #require(await UploadFixtureWaits().eventually { await pause.waiting(for: hold) == 1 })
        let scope = OperatorAuthorizationScope()
        defer { scope.invalidate() }
        let request = try OperatorRequest(computerKey: Data(repeating: 7, count: 32), module: "test-module",
                                          method: "test.confirm", params: FedJSONObject.snapshot([:]), stateRevision: "1")
        let token = try await gate.authorize(request: request, action: .manageComputer, scope: scope,
                                             authenticator: AcceptOperatorAuthentication())
        try token.consume(for: request)
        try #require(token.allowsWrite())
        var states = await fixture.session.states().makeAsyncIterator()
        await fixture.peer.closeCurrentWire()
        _ = try await fixture.nextReconnectDeadline(&states)
        await pause.end(hold)
        #expect(await UploadFixtureWaits().eventually { !token.allowsWrite() && routes.clears.withLock { $0 } == 1 })
        #expect(token.refusal == .invalidated)
        #expect(routes.clears.withLock { $0 } == 1)
        #expect(manager.presenceSessionSerial() == nil)
        #expect(await manager.installedSessionsForTesting == 1)
        #expect(await manager.catalogWatcherForTesting == nil)
        #expect(await fixture.peer.calls.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func theFirstDialStillLetsTheAppOwnTheRelayFallback() async throws {
        let routes = UploadDialRoutes(learned: ["192.168.1.10:7700"])
        let fixture = try await UploadWireFixture.connectedThroughManager(routes: routes, dropInitialHandshake: true)
        defer { Task { await fixture.manager.disconnect() } }

        let attempts = await fixture.peer.attemptedIDs
        try #require(attempts.count == 2)
        #expect(attempts[0] != attempts[1], "the app's fallback starts a separate dial")
        #expect(routes.minted.withLock { $0 } == [UploadDialRoutes.firstPipe])
        #expect(await fixture.peer.attemptedRelayPipes == [UploadDialRoutes.firstPipe])
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func aLostChunkReplyRecoversOverTheProvidersFreshRelayPipe() async throws {
        let routes = UploadDialRoutes()
        let fixture = try await UploadWireFixture.connectedThroughManager(routes: routes)
        defer { Task { await fixture.manager.disconnect() } }
        let uploader = UploadWireCalls(client: fixture.manager)
        let bytes = Data(0..<4)
        let begin = try await uploader.begin(session: "s", harness: "broca", name: "clip.bin",
            mime: "application/octet-stream", size: bytes.count, sha256: AttachmentUploadPlan.digestHex(of: bytes))
        let id = try #require(begin["upload_id"] as? String)
        let dropped = await fixture.peer.dropNextReply(for: "upload.chunk")
        let write = Task {
            try await fixture.manager.uploadCall(method: "upload.chunk", params: ["upload_id": id, "offset": 0], payload: bytes, module: "occipital")
        }
        defer { write.cancel() }
        var replies = dropped.makeAsyncIterator()
        try #require(await replies.next() != nil)
        fixture.clock.advance(byMilliseconds: 5_101)

        let reply = try await write.value
        let chunk = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
        #expect(chunk["committed"] as? Int == bytes.count)
        #expect(await fixture.peer.attemptedRelayPipes == [UploadDialRoutes.firstPipe, UploadDialRoutes.nextPipe])
        let statusConnections = await fixture.peer.effectStatusConnections
        #expect(Set(statusConnections) == [2])
        #expect(await fixture.peer.calls.map(\.method) == ["upload.begin", "upload.chunk"])
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func anOverlappingObservationCannotReplaceTheNewerDialPlan() async throws {
        let routes = UploadDialRoutes(learned: ["192.168.1.10:7700"])
        let gate = HeldSleep()
        let hold: Duration = .seconds(17)
        let fixture = try await UploadWireFixture.connectedThroughManager(routes: routes, firstToAnswer: { addresses in
            if addresses.first?.host == "192.168.1.11" { await gate.sleep(hold) }
            return addresses.first
        })
        defer { Task { await fixture.manager.disconnect() } }
        let (profile, callbacks) = try #require(routes.callbacks.withLock { $0 })
        routes.learned.withLock { $0 = ["192.168.1.11:7700"] }
        let older = Task { await callbacks.observedNetwork() }
        defer { older.cancel() }
        try #require(await UploadFixtureWaits().eventually { await gate.waiting(for: hold) == 1 })

        routes.learned.withLock { $0 = ["192.168.1.12:7700"] }
        _ = await callbacks.observedNetwork()
        await gate.end(hold)
        _ = await older.value

        let candidates = try await callbacks.dialCandidates(profile)
        guard case .lanDirect(let direct)? = candidates.first else {
            Issue.record("The newer cycle did not receive its LAN candidate")
            return
        }
        #expect(direct.host == "192.168.1.12")
        #expect(routes.minted.withLock { $0 }.isEmpty)
    }
    @Test(.timeLimit(.minutes(1))) func cancellingTheCallerLeavesTheDispatchedChunkToSettle() async throws {
        let fixture = try await UploadWireFixture.connected(limit: 4)
        defer { Task { await fixture.manager.disconnect() } }
        let uploader = UploadWireCalls(client: fixture.manager)
        let bytes = Data(0..<8)
        let reply = try await uploader.begin(session: "s", harness: "broca", name: "clip.bin",
            mime: "application/octet-stream", size: bytes.count, sha256: AttachmentUploadPlan.digestHex(of: bytes))
        let id = try #require(reply["upload_id"] as? String)
        let held = await fixture.peer.dropNextReply(for: "upload.chunk", holdingReply: true)
        let first = Task { try await fixture.manager.uploadCall(method: "upload.chunk", params: ["upload_id": id, "offset": 0], payload: bytes.prefix(4), module: "occipital") }
        var chunks = held.makeAsyncIterator()
        try #require(await chunks.next() != nil)
        first.cancel()
        await Task.yield()
        try await fixture.peer.releaseHeldReply()
        // Whoever asked has stopped waiting, but the piece is with the computer by now, so the call says how that ended.
        _ = try await first.value

        _ = try await uploader.request(.uploadChunk, params: ["upload_id": id, "offset": 4], payload: bytes.suffix(4))
        #expect(await fixture.peer.calls.map(\.connection) == [1, 1, 1])
        #expect(await fixture.peer.bytes == bytes)
    }

    @Test(.timeLimit(.minutes(1))) func aRecoveredBeginReplySuppliesTheIDWithoutReadingUploadStatus() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await UploadWireFixture.connected(defaultDeadlineMs: 100)
        defer { Task { await fixture.manager.disconnect() } }
        let uploader = UploadWireCalls(client: fixture.manager)
        let file = MessageAttachment(mime: "application/octet-stream", filename: "clip.bin", data: Data(0..<8))
        let dropped = await fixture.peer.dropNextReply(for: "upload.begin")
        let transfer = Task { try await uploader.upload(file, session: "s", harness: "broca") }
        defer { transfer.cancel() }
        var begins = dropped.makeAsyncIterator()
        try #require(await begins.next() != nil)
        fixture.clock.advance(byMilliseconds: 5_101)
        _ = try await transfer.value
        let calls = await fixture.peer.calls
        #expect(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish"])
        #expect(calls.map(\.connection) == [1, 2, 2])
        #expect(await fixture.peer.verifiedDigest)
    }

    @Test(.timeLimit(.minutes(1))) func twoSeparateWritesCanEachRecoverTheirLostReply() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await UploadWireFixture.connected(defaultDeadlineMs: 100)
        defer { Task { await fixture.manager.disconnect() } }
        let uploader = UploadWireCalls(client: fixture.manager)
        let file = MessageAttachment(mime: "application/octet-stream", filename: "clip.bin", data: Data(0..<8))
        let droppedBegin = await fixture.peer.dropNextReply(for: "upload.begin")
        let transfer = Task { try await uploader.upload(file, session: "s", harness: "broca") }
        defer { transfer.cancel() }
        var begins = droppedBegin.makeAsyncIterator()
        try #require(await begins.next() != nil)
        let droppedChunk = await fixture.peer.dropNextReply(for: "upload.chunk")
        fixture.clock.advance(byMilliseconds: 5_101)
        var chunks = droppedChunk.makeAsyncIterator()
        try #require(await chunks.next() != nil)
        fixture.clock.advance(byMilliseconds: 5_101)
        _ = try await transfer.value
        let calls = await fixture.peer.calls
        #expect(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish"])
        #expect(calls.map(\.connection) == [1, 2, 3])
        let statusConnections = await fixture.peer.effectStatusConnections
        #expect(Set(statusConnections) == [2, 3])
        #expect(await fixture.peer.verifiedDigest)
    }

    @Test func occipitalOffersUnknownFilesWhileTypedAttachmentConsumersKeepTheirMimeGate() throws {
        let file = MessageAttachment(mime: "application/x-widget", filename: "widget.bin", data: Data([9]))
        let core = AttachmentCapability(acceptsAttachments: true, acceptedMimeTypes: ["image/png"])
        #expect(AttachmentPolicy.refusal(for: file, capability: core) == .wrongType(file.mime))
        #expect(AttachmentPolicy.refusal(for: file, capability: .projectUploads) == nil)
        #expect(AttachmentPreparer.prepareFile(data: file.data, mime: file.mime, filename: file.filename, capability: core).attachment == nil)
        #expect(AttachmentPreparer.prepareFile(data: file.data, mime: file.mime, filename: file.filename, capability: .projectUploads).attachment?.data == file.data)
        #expect(ComposerAttachmentSources(acceptedMimeTypes: [], allowsProjectFiles: true) == .photosAndFiles)
        let source = try AlfonChatSource.read()
        #expect(source.contains("var composerAttachmentCapability: AttachmentCapability {\n        .projectUploads\n    }"))
        #expect(source.contains("forOpeningContentTypes: [.item],"))
    }
}

private struct UploadFixtureWaits: AsyncPredicateTestWaits {}

private func uploadWriteLog(_ log: ConnectionLog) async throws -> [(operation: String, outcome: String, byteCount: Int)] {
    let text = String(decoding: try await log.rawRowsForTesting(), as: UTF8.self)
    return try text.split(separator: "\n").compactMap { row in
        let object = try #require(JSONSerialization.jsonObject(with: Data(row.utf8)) as? [String: Any])
        guard object["event"] as? String == "call", let fields = object["fields"] as? [String: Any],
              let byteCount = fields["byteCount"] as? Int else { return nil }
        // When the connection library redials on its own, the app may not have a dial ID.
        #expect(Set(fields.keys).subtracting(["dialID"]) == ["operation", "waitMilliseconds", "outcome", "byteCount"])
        return (try #require(fields["operation"] as? String), try #require(fields["outcome"] as? String), byteCount)
    }
}

private final class UploadDialRoutes: Sendable {
    static let firstPipe = WANDialHarness.pipeID
    static let nextPipe = String(repeating: "q", count: 26)
    let learned: Synchronization.Mutex<[String]>
    let minted = Synchronization.Mutex<[String]>([])
    let relayProviderCalls = Synchronization.Mutex(0)
    let backoffCleared = AsyncStream<Void>.makeStream()
    let clears = LockedValue(0)
    let callbacks = Synchronization.Mutex<(FedPeerProfile, FedManagementClient.DialCallbacks)?>(nil)

    init(learned: [String] = []) { self.learned = Synchronization.Mutex(learned) }

    func mintRelay() throws -> FedRelayCandidate {
        let pipe = minted.withLock { pipes in
            let pipe = pipes.isEmpty ? Self.firstPipe : Self.nextPipe
            pipes.append(pipe)
            return pipe
        }
        return try WANDialHarness.relayCandidate(pipeID: pipe)
    }

    func observeRelayProvider(_ provider: SubcFedClient.RelayCandidateProvider?) -> SubcFedClient.RelayCandidateProvider? {
        guard let provider else { return nil }
        return { profile in
            self.relayProviderCalls.withLock { $0 += 1 }
            return try await provider(profile)
        }
    }
}

private struct UploadWireFixture {
    let session: SubcFedClient
    let peer: UploadWirePeer
    let manager: FedManagementClient

    let clock: FedFakeClock

    static func connected(limit: Int = 8_388_608, features: Set<String> = ["mgmt-v1", "effects-v1", "framed-calls-v1"],
                          defaultDeadlineMs: UInt64 = FedAdmissionPolicySnapshot.defaultDeadlineMs,
                          log: ConnectionLog = .app, attachmentLimit: Int? = nil,
                          beforeDial: @escaping @Sendable (Int) async -> Void = { _ in }) async throws -> Self {
        let peer = UploadWirePeer(limit: limit, features: features, attachmentLimit: attachmentLimit)
        let profile = try FedPeerProfile(
            peerIdentity: "upload-test", responderStaticPublicKey: Data(repeating: 7, count: 32),
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(candidateID: "lan", host: "192.168.1.10", port: 7700))],
            defaultDeadlineMs: defaultDeadlineMs)
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let clock = FedFakeClock()
        let session = SubcFedClient(
            profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: FedMemoryStateStore(), observedNetwork: { network }, clock: clock,
            dialFactory: UploadDialFactory(peer: peer, beforeDial: beforeDial))
        try await session.connect()
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "upload-test"),
            account: FedSettings(), dialOverride: {
                if case .ready = await session.state { return session }
                try await session.connect()
                return session
            }, connectionLog: log)
        return Self(session: session, peer: peer, manager: manager, clock: clock)
    }

    static func connectedThroughManager(
        routes: UploadDialRoutes,
        firstToAnswer: @escaping FedManagementClient.DialSeams.AddressRace = { $0.first },
        dropInitialHandshake: Bool = false,
        authorizationGate: OperatorAuthorizationGate = .shared,
        beforeReadySample: (@Sendable () async -> Void)? = nil
    ) async throws -> Self {
        let peer = UploadWirePeer(limit: 4, features: ["mgmt-v1", "effects-v1", "framed-calls-v1"])
        if dropInitialHandshake { await peer.dropDirectHandshake(to: "192.168.1.10") }
        let key = try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32))
        let clock = FedFakeClock()
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "upload-test"),
            account: FedSettings(), handshakePacer: HandshakePacer(),
            dialSeams: .init(
                learnedAddresses: { routes.learned.withLock { $0 } }, observedNetwork: { network },
                firstToAnswer: firstToAnswer,
                connect: { profile, callbacks in
                    routes.callbacks.withLock { $0 = (profile, callbacks) }
                    let trusted = try FedPeerProfile(
                        peerIdentity: profile.peerIdentity, responderStaticPublicKey: profile.responderStaticPublicKey,
                        enrollmentClass: .human, isVerified: true, candidates: [], defaultDeadlineMs: 100)
                    let session = SubcFedClient(
                        profile: trusted, keyStore: key, stateStore: FedMemoryStateStore(),
                        observedNetwork: callbacks.observedNetwork, clock: clock,
                        dialFactory: UploadDialFactory(peer: peer, beforeDial: { _ in }),
                        dialCandidates: callbacks.dialCandidates,
                        relayCandidate: routes.observeRelayProvider(callbacks.relayCandidate))
                    do { try await session.connect() }
                    catch {
                        await session.disconnect()
                        throw error
                    }
                    return session
                },
                browseLocalNetwork: { _ in [] }, pathIdentity: { "upload-loopback" },
                mirrorCandidates: { [] }, mintRelayGrant: { try routes.mintRelay() },
                relayBackoffNowNanos: { clock.nowNanoseconds() },
                sdkRelayBackoffCleared: {
                    routes.clears.withLock { $0 += 1 }
                    routes.backoffCleared.continuation.yield(())
                }, beforeInstalledReadySample: beforeReadySample), authorizationGate: authorizationGate)
        let session = try await manager.ensureClientForTesting()
        return Self(session: session, peer: peer, manager: manager, clock: clock)
    }

    @MainActor func reconnect() async throws {
        var states = await session.states().makeAsyncIterator()
        await peer.closeCurrentWire()
        try await advanceReconnect(&states)
        guard case .ready? = await nextDialResult(&states) else {
            Issue.record("Expected the reconnect cycle to reach ready")
            return
        }
        #expect(await manager.installedClientForTesting === session)
    }

    @MainActor func advanceReconnect(_ states: inout AsyncStream<FedConnectionState>.Iterator) async throws {
        let deadline = try await nextReconnectDeadline(&states)
        clock.advance(byNanoseconds: deadline - clock.nowNanoseconds())
    }

    @MainActor func nextReconnectDeadline(_ states: inout AsyncStream<FedConnectionState>.Iterator) async throws -> UInt64 {
        while let state = await states.next(isolation: #isolation) {
            if case let .reconnectWaiting(deadline, _) = state { return deadline }
        }
        return try #require(Optional<UInt64>.none, "Expected a reconnect delay")
    }

    @MainActor func nextDialResult(_ states: inout AsyncStream<FedConnectionState>.Iterator) async -> FedConnectionState? {
        while let state = await states.next(isolation: #isolation) {
            switch state {
            case .ready, .disconnected: return state
            default: continue
            }
        }
        return nil
    }
}

private struct UploadDialFactory: FedCandidateDialFactory {
    let peer: UploadWirePeer
    let beforeDial: @Sendable (Int) async -> Void
    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let connection = await peer.nextConnection()
        await beforeDial(connection)
        try Task.checkCancellation()
        let transport = UploadWireTransport(peer: peer, connection: connection)
        if await peer.recordDial(candidate, wire: transport.wire, attemptID: context.attemptID) {
            context.progress?(.authenticating(kind: .noise))
            await transport.close()
            throw FedCarrierError.carrierClosed
        }
        let greeted = try await GreetedTransport(to: transport)
        let engine = FedSessionEngine(deps: .init(
            transport: greeted, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: greeted)
    }
}

private struct UploadWireTransport: FedSessionByteTransport {
    let wire = FedLoopbackByteTransport()
    let peer: UploadWirePeer
    let connection: Int
    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }
    func send(_ data: Data) async throws { try await peer.send(data, over: wire, connection: connection) }
}

private enum UploadRecoveryStatus: Sendable {
    case recorded, bodyOmitted, expired, notFound
}

private actor UploadWirePeer {
    struct Call: Sendable {
        let method: String
        let module: String?
        let params: Data
        let payload: Data
        let connection: Int
    }
    let limit: Int
    let features: Set<String>
    private let ledgerEpoch = "00000000-0000-4000-8000-0000000000bb"
    private var connections = 0
    private var currentWire: FedLoopbackByteTransport?
    private(set) var attemptedRelayPipes: [String] = []
    private(set) var attemptedLANHosts: [String] = []
    private(set) var attemptedIDs: [String] = []
    private var droppedDirectHosts: Set<String> = []
    private var dropsRelay = false
    private var helloAnswered: Set<Int> = []
    private var effects: [FedEffectID: Data] = [:]
    private var recoveryStatuses: [FedEffectID: UploadRecoveryStatus] = [:]
    private var droppedReply: (method: String, hold: Bool, status: UploadRecoveryStatus, continuation: AsyncStream<Void>.Continuation)?
    private var heldReply: (wire: FedLoopbackByteTransport, bytes: Data)?
    private(set) var effectStatusConnections: [Int] = []
    var calls: [Call] = []
    var next: Data?
    private var nextByMethod: [String: Data] = [:]
    var enqueueRefusal: String?
    var bytes = Data()
    var digest = ""
    var name = ""
    var verifiedDigest = false
    var legacyOffsets: Set<Int> = []
    /// What `attachment.append` declares, or nil for a computer that takes its bytes only as base64.
    private let attachmentLimit: Int?
    private(set) var attachmentPieces: [Int: Data] = [:]
    init(limit: Int, features: Set<String>, attachmentLimit: Int? = nil) {
        self.limit = limit; self.features = features; self.attachmentLimit = attachmentLimit
    }
    func nextConnection() -> Int { connections += 1; return connections }
    func recordDial(_ candidate: FedPeerCandidate, wire: FedLoopbackByteTransport, attemptID: String) -> Bool {
        currentWire = wire
        attemptedIDs.append(attemptID)
        switch candidate {
        case .relay(let relay):
            attemptedRelayPipes.append(relay.pipeID)
            return dropsRelay
        case .lanDirect(let direct):
            attemptedLANHosts.append(direct.host)
            return droppedDirectHosts.contains(direct.host)
        case .publicDirect: return false
        }
    }
    func dropDirectHandshake(to host: String) { droppedDirectHosts.insert(host) }
    func dropRelayDials() { dropsRelay = true }
    func closeCurrentWire() async { await currentWire?.close() }
    func dropNextReply(for method: String, holdingReply: Bool = false, recoveryStatus: UploadRecoveryStatus = .recorded) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        droppedReply = (method, holdingReply, recoveryStatus, continuation)
        return stream
    }
    func releaseHeldReply() async throws {
        let held = try #require(heldReply)
        heldReply = nil
        await held.wire.enqueueInbound(held.bytes)
    }
    func answerNext(_ data: Data) { next = data }
    func answerNext(_ data: Data, for operation: FedOperation) { nextByMethod[operation.rawValue] = data }
    func clearCalls() { calls.removeAll() }
    func refuseEnqueue(code: String) { enqueueRefusal = code }

    func send(_ data: Data, over wire: FedLoopbackByteTransport, connection: Int) async throws {
        try await wire.send(data)
        let request = try FedFrameCodec.decode(data, negotiationComplete: helloAnswered.contains(connection), negotiatedFeatures: features)
        let reply: FedFrame
        switch request.knownType {
        case .hello:
            helloAnswered.insert(connection)
            reply = FedHelloCodec.buildLocalHello(
                policy: try FedHelloPolicy(features: features.sorted()),
                incarnation: "00000000-0000-4000-8000-0000000000aa",
                ledgerEpoch: ledgerEpoch,
                connectionAttemptID: String(repeating: "f", count: 32))
        case .catalog:
            let operations: [[String: Any]] = ModuleRoutedClient.uploadOperations.sorted().map {
                var op: [String: Any] = ["name": $0, "kind": $0 == "upload.status" ? "query" : "mutate"]
                if $0 == "upload.chunk" { op["payload"] = ["max_bytes": limit] }
                return op
            } + [["name": "session.enqueue_user_message", "kind": "mutate"]]
            let legacy: [[String: Any]] = ["attachment.begin", "attachment.append", "attachment.status", "attachment.commit", "session.enqueue_user_message", "session.transcript_page"].map {
                if $0 == "attachment.append", let attachmentLimit {
                    return ["name": $0, "kind": "mutate", "payload": ["max_bytes": attachmentLimit]]
                }
                return ["name": $0, "kind": "query"]
            }
            reply = FedFrame(type: "catalog", fields: ["generation": .integer(1)], body: try JSONSerialization.data(withJSONObject: ["modules": [
                ["module_id": "occipital", "management": ["operations": operations]],
                ["module_id": "prefrontal", "management": ["operations": legacy]],
                ["module_id": VoiceWire.mediaModule, "management": ["operations": [
                    ["name": FedOperation.mediaUploadAppend.rawValue, "kind": "mutate", "payload": ["max_bytes": limit]],
                ]]],
            ]]))
        case .effectStatus:
            effectStatusConnections.append(connection)
            let field = try #require(request.header["effect"])
            let effect = try #require(FedEffectID.fromJSON(field))
            var fields: [String: FedJSONValue] = [
                "effect": field,
                "ledger_epoch": .string(ledgerEpoch), "ledger_complete": .boolean(true),
            ]
            var body = Data()
            switch recoveryStatuses[effect] ?? .recorded {
            case .recorded:
                fields["status"] = .string("recorded")
                fields["k"] = .string("response")
                body = try #require(effects[effect])
            case .bodyOmitted:
                fields["status"] = .string("recorded")
                fields["k"] = .string("response")
                fields["body_omitted"] = .boolean(true)
            case .expired:
                fields["status"] = .string("expired")
            case .notFound:
                fields["status"] = .string("not_found")
            }
            reply = FedFrame(type: "effect_status_result", fields: fields, body: body)
        case .call:
            let body: Data
            let payload: Data
            if let framed = try? FedFramedBodyCodec.decode(request.body) {
                body = try framed.head.jsonData(); payload = framed.payload
            } else { body = request.body; payload = Data() }
            let head = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let method = try #require(head["method"] as? String)
            let params = try #require(head["params"] as? [String: Any])
            let module: String?
            if case let .string(value) = request.header["module"] { module = value } else { module = nil }
            calls.append(Call(method: method, module: module, params: try JSONSerialization.data(withJSONObject: params),
                              payload: payload, connection: connection))
            let response: Data
            if let scripted = next { response = scripted; next = nil }
            else if let scripted = nextByMethod.removeValue(forKey: method) { response = scripted }
            else if method == "session.enqueue_user_message", let code = enqueueRefusal {
                response = try JSONSerialization.data(withJSONObject: ["code": code, "message": "file parts are not supported"])
            } else {
                var result: [String: Any]
                switch method {
                case "upload.begin":
                    name = params["name"] as? String ?? ""
                    digest = params["sha256"] as? String ?? ""
                    bytes = Data()
                    result = ["upload_id": UUID().uuidString, "chunk_bytes": 1_048_576, "expires_at": Date().addingTimeInterval(86400).timeIntervalSince1970 * 1000]
                case "upload.chunk":
                    if droppedReply?.method != method || droppedReply?.status != .notFound { bytes.append(payload) }
                    result = ["committed": bytes.count]
                case "upload.status": result = ["committed": bytes.count]
                case "upload.finish":
                    verifiedDigest = AttachmentUploadPlan.digestHex(of: bytes) == digest
                    result = ["path": "/project/.cortexkit/uploads/" + name, "size": bytes.count]
                case "upload.abort": result = ["aborted": true]
                case "attachment.begin":
                    legacyOffsets = []
                    attachmentPieces = [:]
                    result = ["attachmentId": "legacy", "chunkBytes": params["max_chunk_bytes"] as? Int ?? 1024, "maxBytes": 20 * 1_048_576, "expiresAt": Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000]
                case "attachment.append":
                    let offset = params["offset"] as? Int ?? 0
                    attachmentPieces[offset] = (params["bytes_b64"] as? String).flatMap { Data(base64Encoded: $0) } ?? payload
                    legacyOffsets.insert(offset); result = ["landedOffset": params["offset"] ?? 0]
                case "attachment.status": result = ["landedOffsets": Array(legacyOffsets)]
                case "attachment.commit": result = ["committed": true]
                case "session.transcript_page": result = ["acceptsAttachments": true, "acceptedMimeTypes": ["image/jpeg"]]
                default: result = ["ok": true, "duplicate": false]
                }
                response = try JSONSerialization.data(withJSONObject: ["result": result])
            }
            let field = try #require(request.header["effect"])
            if let effect = FedEffectID.fromJSON(field) { effects[effect] = response }
            reply = FedFrame(type: "call_frame", fields: [
                "effect": field, "k": .string("response"),
                "binary": .boolean(false), "last": .boolean(true),
            ], body: response)
            if let droppedReply, droppedReply.method == method {
                self.droppedReply = nil
                recoveryStatuses[try #require(FedEffectID.fromJSON(field))] = droppedReply.status
                if droppedReply.hold {
                    heldReply = (wire, try FedFrameCodec.encode(reply, negotiationComplete: true, negotiatedFeatures: features))
                }
                droppedReply.continuation.yield(())
                droppedReply.continuation.finish()
                return
            }
        default: return
        }
        await wire.enqueueInbound(try FedFrameCodec.encode(reply, negotiationComplete: request.knownType != .hello, negotiatedFeatures: features))
    }
}

/// Drives specific wire operations without implementing upload retry or file policy.
private struct UploadWireCalls {
    let client: FedManagementClient

    func request(_ operation: FedOperation, params: [String: any Sendable], payload: Data? = nil) async throws -> [String: Any] {
        let reply = try await client.uploadCall(method: operation.rawValue, params: params, payload: payload, module: "occipital")
        return try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
    }

    func begin(session: String, harness: String, name: String, mime: String, size: Int, sha256: String) async throws -> [String: Any] {
        try await request(.uploadBegin, params: ["session": session, "harness": harness, "name": name, "mime": mime, "size": size, "sha256": sha256])
    }

    func upload(_ file: MessageAttachment, session: String, harness: String) async throws {
        let begun = try await begin(session: session, harness: harness, name: file.filename, mime: file.mime,
                                   size: file.byteCount, sha256: file.sha256)
        let id = try #require(begun["upload_id"] as? String)
        let piece = try await request(.uploadChunk, params: ["upload_id": id, "offset": 0], payload: file.data)
        #expect(piece["committed"] as? Int == file.byteCount)
        _ = try await request(.uploadFinish, params: ["upload_id": id])
    }
}

/// A change whose page is gone, and the changes the person makes after it.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct FollowedChangeTests {
    enum Form: CaseIterable, Sendable { case plain, tracked }

    private static let enqueue = "session.enqueue_user_message"

    private static func send(_ id: String, _ form: Form, on fixture: UploadWireFixture) async throws -> Data {
        let params: [String: any Sendable] = ["clientMessageId": id, "text": "Words"]
        return switch form {
        case .plain: try await fixture.manager.call(method: enqueue, params: params, module: "occipital")
        case .tracked: try await fixture.manager.callTracked(method: enqueue, params: params, module: "occipital").body
        }
    }

    /// A change that gets no answer, and whose caller doesn't wait for one.
    private static func leaveOneOpen(on fixture: UploadWireFixture, recoveryStatus: UploadRecoveryStatus = .recorded) async throws {
        let lost = await fixture.peer.dropNextReply(for: "upload.begin", recoveryStatus: recoveryStatus)
        let open = Task {
            try await fixture.session.callManagement(target: FedManagementTarget(moduleID: "occipital"),
                method: "upload.begin", params: FedJSONObject.snapshot(["name": "clip.bin"]))
        }
        defer { open.cancel() }
        var replies = lost.makeAsyncIterator()
        try #require(await replies.next() != nil)
        open.cancel()
        await #expect(throws: CancellationError.self) { _ = try await open.value }
    }

    @Test(arguments: Form.allCases)
    func aChangeCancelledOnItsWayHoldsUpNoLaterOne(_ form: Form) async throws {
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.manager.disconnect() } }
        let held = await fixture.peer.dropNextReply(for: Self.enqueue, holdingReply: true)
        let first = Task { try await Self.send("first", form, on: fixture) }
        var arrived = held.makeAsyncIterator()
        try #require(await arrived.next() != nil)
        first.cancel()
        let second = Task { try await Self.send("second", form, on: fixture) }
        try await fixture.peer.releaseHeldReply()

        _ = try await second.value
        switch form {
        case .plain: await #expect(throws: CancellationError.self) { _ = try await first.value }
        case .tracked: _ = try await first.value
        }
        #expect(await fixture.peer.calls.map(\.connection) == [1, 1])
        #expect(await fixture.peer.effectStatusConnections.isEmpty)
    }

    @Test func aChangeCancelledBeforeItLeavesIsNeverSentAndHoldsUpNoLaterOne() async throws {
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.manager.disconnect() } }
        let (reached, atTheDoor) = AsyncStream<Void>.makeStream()
        let (opened, open) = AsyncStream<Void>.makeStream()
        await fixture.manager.setBeforeTrackedSendForTesting { _ in
            atTheDoor.yield(())
            for await _ in opened { break }
        }
        let first = Task { try await Self.send("first", .tracked, on: fixture) }
        var door = reached.makeAsyncIterator()
        try #require(await door.next() != nil)
        first.cancel()
        open.finish()
        let error = try #require(await #expect(throws: ManagementTrackedCallError.self) { _ = try await first.value })
        #expect(error.underlying is UndispatchedCallError && error.underlying.isCancellation)

        _ = try await Self.send("second", .tracked, on: fixture)
        let calls = await fixture.peer.calls
        #expect(calls.map(\.connection) == [1])
    }

    /// The answer can come before the old connection ends, while it ends, or
    /// after it has ended. `pauses` lets the end get that far before the tap.
    @Test(arguments: Form.allCases, [0, 1, 2, 3, 5, 8, 13, 21, 34])
    func aChangeBehindOneThatGotNoAnswerGoesOnceOnTheNextConnection(_ form: Form, pauses: Int) async throws {
        let fixture = try await UploadWireFixture.connected(defaultDeadlineMs: 100)
        defer { Task { await fixture.manager.disconnect() } }
        try await Self.leaveOneOpen(on: fixture)

        if pauses == 0 {
            let answer = Task { try await Self.send("answer", form, on: fixture) }
            fixture.clock.advance(byMilliseconds: 5_101)
            _ = try await answer.value
        } else {
            fixture.clock.advance(byMilliseconds: 5_101)
            for _ in 0..<pauses { await Task.yield() }
            _ = try await Self.send("answer", form, on: fixture)
        }

        let sent = await fixture.peer.calls.filter { $0.method == Self.enqueue }
        let asked = await fixture.peer.effectStatusConnections
        // The tap and the deadline can run at the same time, also after a few pauses when the machine is slow. A tap that comes
        // last then gets a connection of its own.
        #expect(sent.count == 1 && Set(sent.map(\.connection) + asked).isSubset(of: [2, 3]), "\(sent.map(\.connection)) \(asked)")
    }

    /// The computer can't say what became of a change, so every later one is
    /// refused, on any connection. A tap always gets a new connection. What the
    /// app sends by itself gets one at most once a minute, or it would end
    /// every connection.
    @Test func onlyATapConnectsAgainRightAfterABlockThatStays() async throws {
        let fixture = try await UploadWireFixture.connected(defaultDeadlineMs: 100)
        defer { Task { await fixture.manager.disconnect() } }
        try await Self.leaveOneOpen(on: fixture, recoveryStatus: .bodyOmitted)
        fixture.clock.advance(byMilliseconds: 5_101)
        try #require(await UploadFixtureWaits().eventually { await fixture.peer.effectStatusConnections == [2] })

        await #expect(throws: (any Error).self) { _ = try await Self.send("by itself", .plain, on: fixture) }
        #expect(await fixture.peer.effectStatusConnections == [2, 3])
        await #expect(throws: (any Error).self) { _ = try await Self.send("by itself again", .plain, on: fixture) }
        #expect(await fixture.peer.effectStatusConnections == [2, 3])
        await #expect(throws: (any Error).self) { _ = try await Self.send("tapped", .tracked, on: fixture) }
        #expect(await fixture.peer.effectStatusConnections == [2, 3, 4])
        #expect(await fixture.peer.calls.filter { $0.method == Self.enqueue }.isEmpty)
    }
}

@MainActor
extension ChatUploadTests {
    @Test func sharedImageProvidersProduceBoundedFilesNotInlineBytes() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        let source = root.appendingPathComponent("source.jpg")
        try image.write(to: source)
        let item = NSExtensionItem()
        item.attachments = [try #require(NSItemProvider(contentsOf: source))]
        let content = await SharedContent.load(from: [item], root: root)
        #expect(content.photoError == nil)
        let photo = try #require(content.photos.first)
        let bytes = try photo.read(in: root)
        #expect(!bytes.isEmpty)
        #expect(bytes.count <= SharePhoto.maximumBytes)
        #expect(photo.file != "source.jpg")
    }

    @Test func unconfirmedPhotoShareIsFileBackedAndHandedToTheApp() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = SharePhoto(file: "draft.jpg")
        try ShareFolder.writeDurably(Data([1, 2, 3]), to: draft.url(in: root))
        let targets = ShareTargets(agents: [.init(agentId: "agent", name: "Agent", computer: "c", computerName: "Computer", session: "ses", harness: "opencode")], rooms: [.init(roomId: "room", title: "Room", computer: "c", computerName: "Computer")], namesComputers: false, caller: nil)
        try targets.save(to: root)
        let model = ShareSheetModel(content: SharedContent(photos: [draft]), root: root)
        let room = try #require(targets.rooms.first)
        #expect(!model.canPick(room.id))
        model.toggle(room.id)
        #expect(model.picked.isEmpty)
        model.toggle("agent")
        #expect(model.canSend)
        let item = try #require(model.items().first)
        let photo = try #require(item.photos?.first)
        #expect(try photo.read(in: root) == Data([1, 2, 3]))
        #expect(photo.file.hasPrefix(item.id + "-"))
        let encoded = try JSONEncoder().encode(item)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("AQID"))
        let sender = ShareSender(root: root, ledger: FedShareLedger(directoryURL: root), directory: FedShareDirectory(directoryURL: root), session: { _, _ in
            Issue.record("The extension tried to send a photo")
            return []
        })
        let pending = try sender.record([item], caller: ShareCaller(harness: "ck-app", sessionId: "phone", callerDirectory: "/phone"))
        #expect(pending.first?.request == nil)
        _ = await sender.send(pending)
        #expect(ShareInboxItem.loadAll(from: root).first?.photos == item.photos)
        SharePhoto.remove(share: item.id, root: root)
        #expect(!FileManager.default.fileExists(atPath: try photo.url(in: root).path))
        #expect(!FileManager.default.fileExists(atPath: try draft.url(in: root).path))
    }

    @Test func orphanSharedPhotosExpire() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let orphan = SharePhoto(file: "orphan.jpg")
        try ShareFolder.write(Data([1]), to: orphan.url(in: root))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-31 * 24 * 60 * 60)], ofItemAtPath: orphan.url(in: root).path)
        SharePhoto.prune(root: root)
        #expect(!FileManager.default.fileExists(atPath: try orphan.url(in: root).path))
    }
}

@MainActor
extension ChatUploadTests {
    @Test func planningPhotoSharesDeletesTheStagingOriginal() throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = SharePhoto(file: UUID().uuidString + ".jpg")
        try ShareFolder.writeDurably(Data([7]), to: photo.url(in: root))
        try ShareTargets(agents: [.init(agentId: "agent", name: "Agent", computer: "c", computerName: "Desk", session: "ses", harness: "opencode")], rooms: [], namesComputers: false, caller: nil).save(to: root)
        let model = ShareSheetModel(content: SharedContent(photos: [photo]), root: root)
        model.toggle("agent")
        let share = try #require(model.items().first)
        #expect(!FileManager.default.fileExists(atPath: try photo.url(in: root).path))
        #expect(try share.photos?.first?.read(in: root) == Data([7]))
    }

    @Test func singlePhotoPreviewDoesNotUseThePluralLiteral() throws {
        let source = try String(contentsOf: TestFolders.repository.appendingPathComponent("AlfonsoShare/ShareFormView.swift"), encoding: .utf8)
        #expect(!source.contains("return \"\\(model.content.photos.count) photos\""))
        #expect(source.contains("title = content.photoSummary"))
    }
}

@MainActor
extension ChatUploadTests {
    @Test func photoSummaryUsesSingularAndPlural() {
        let photo = SharePhoto(file: "photo.jpg")
        #expect(SharedContent(photos: [photo]).photoSummary == "1 photo")
        #expect(SharedContent(photos: [photo, photo]).photoSummary == "2 photos")
    }

    @Test func shareSendShowsProgressBeforePlanningDurablePhotoCopies() throws {
        let source = try String(contentsOf: TestFolders.repository.appendingPathComponent("AlfonsoShare/ShareViewController.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func send(_ model:"))
        let end = try #require(source.range(of: "private func sendRecorded(", range: start.upperBound..<source.endIndex))
        let send = String(source[start.lowerBound..<end.lowerBound])
        let progress = try #require(send.range(of: "model.sendingStarted()"))
        let plan = try #require(send.range(of: "plannedShares"))
        #expect(progress.lowerBound < plan.lowerBound, "photo planning runs before the sending state is set")
    }

    @Test func photoPlanningUsesTheFileQueueAndWaitsForTheDurableCopy() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = SharePhoto(file: "draft.jpg")
        try ShareFolder.writeDurably(Data([1, 2, 3]), to: source.url(in: root))
        try ShareTargets(agents: [.init(agentId: "a", name: "Agent", computer: "c", computerName: "Desk",
                                      session: "ses", harness: "opencode")],
                         rooms: [], namesComputers: false).save(to: root)
        let model = ShareSheetModel(content: SharedContent(photos: [source]), root: root)
        model.toggle("a")
        let started = SecretTestGate()
        let finish = DispatchSemaphore(value: 0)
        model.sendingStarted()
        let planning = Task {
            await model.plannedSharesOffMain { photo, id, index, root in
                #expect(!Thread.isMainThread)
                Task { await started.release() }
                guard finish.wait(timeout: .now() + 5) == .success else { throw CocoaError(.fileWriteUnknown) }
                return try photo.copy(for: id, index: index, in: root)
            }
        }
        await started.wait()
        #expect(model.isSending)
        #expect(SharePending.loadAll(from: root).isEmpty)
        finish.signal()
        let plans = await planning.value
        let copy = try #require(plans.first?.item.photos?.first)
        #expect(try copy.read(in: root) == Data([1, 2, 3]))
        #expect(!FileManager.default.fileExists(atPath: try source.url(in: root).path))
    }

    @Test func cancelledOrFailedShareCleansStagingWithoutDeletingOwnedCopies() throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let cancelled = SharePhoto(file: UUID().uuidString + ".jpg")
        try ShareFolder.writeDurably(Data([1]), to: cancelled.url(in: root))
        let cancelModel = ShareSheetModel(content: SharedContent(photos: [cancelled]), root: root)
        cancelModel.discardStagingAttachments()
        #expect(!FileManager.default.fileExists(atPath: try cancelled.url(in: root).path))
        let failed = SharePhoto(file: UUID().uuidString + ".jpg")
        try ShareFolder.writeDurably(Data([2]), to: failed.url(in: root))
        try ShareTargets(agents: [.init(agentId: "a", name: "Agent", computer: "c", computerName: "Desk", session: "ses", harness: "opencode")], rooms: [], namesComputers: false, caller: nil).save(to: root)
        let model = ShareSheetModel(content: SharedContent(photos: [failed]), root: root)
        model.toggle("a")
        let shares = model.plannedShares()
        let photo = try #require(shares.first?.item.photos?.first)
        try Data([0]).write(to: SharePending.folder(in: root))
        let sender = ShareSender(root: root, ledger: FedShareLedger(directoryURL: root), directory: FedShareDirectory(directoryURL: root), session: { _, _ in [] })
        #expect(throws: (any Error).self) { _ = try sender.record(shares.map(\.item), caller: nil) }
        model.discardStagingAttachments()
        #expect(!FileManager.default.fileExists(atPath: try failed.url(in: root).path))
        #expect(try photo.read(in: root) == Data([2]))
        let retry = try #require(model.plannedShares().first?.item.photos?.first)
        #expect(try retry.read(in: root) == Data([2]))
        let source = try String(contentsOf: TestFolders.repository.appendingPathComponent("AlfonsoShare/ShareViewController.swift"), encoding: .utf8)
        #expect(source.contains("self?.cancel(model)"))
        #expect(source.contains("else { model.discardStagingAttachments() }"), "cancel must clean staging except while the file queue owns it")
        #expect(source.contains("else {\n            model.discardStagingAttachments()"))
    }
}

private enum UploadReferenceSamples {
    static let root = TestFolders.fixtures
        .appendingPathComponent("phone-reader-upload-reference-v1")
    static func data(_ name: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(name)) }
    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
    }
}

@MainActor
extension ChatUploadTests {
    @Test func pinnedUploadReferenceRecordingsAreByteForByte() throws {
        let manifest = try UploadReferenceSamples.data("SHA256SUMS")
        #expect(AttachmentUploadPlan.digestHex(of: manifest) == "a68d55db40cc2bec670910cd7ed4cabbf899339783396dadd465302ec095ccfc")
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 32)
        for line in lines {
            let fields = line.split(separator: " ")
            #expect(AttachmentUploadPlan.digestHex(of: try UploadReferenceSamples.data(String(fields[1]))) == String(fields[0]))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: UploadReferenceSamples.root.path).count == 34)
    }

}
