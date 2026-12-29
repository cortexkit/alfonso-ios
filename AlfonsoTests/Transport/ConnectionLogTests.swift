import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import SubcFed
@testable import AlfonsoTestSupport

@Suite(.serialized)
struct ConnectionLogTests {
    private let instant = Date(timeIntervalSince1970: 1_796_832_000)

    @Test func bothLiveClientsUseTheSameRelayOnlyOverride() throws {
        var expected = FedDialPolicy()
        expected.relayConnect = .seconds(10)
        #expect(PhoneDialPolicy.live == expected)

        let root = TestFolders.repository
        let management = try String(contentsOf: root.appendingPathComponent("Alfonso/Fed/FedManagementClient.swift"), encoding: .utf8)
        let share = try String(contentsOf: root.appendingPathComponent("Alfonso/Base/Share/SharePhotoUpload.swift"), encoding: .utf8)
        #expect(management.contains(/let fed = SubcFedClient\(\s*profile: profile,\s*dialPolicy: PhoneDialPolicy\.live,/))
        // The library measures only connections that start after it has the handler.
        let measured = try #require(management.range(of: "await fed.setConnectTimeHandler"))
        #expect(management[measured.upperBound...].contains("try await fed.connect()"))
        #expect(share.contains(/let client = FedShareClient\(keyStore: keyStore,\s*ledger: ledger,\s*helloPolicy: policy,\s*dialPolicy: PhoneDialPolicy\.live\)/))
    }

    @Test func matchingReadySnapshotsLogSetupExactlyOnce() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        let entry = try makeComputer(name: "Studio", key: LogFixture().key, log: log)
        let fed = try DisconnectDuringDialTestsHelpers.makeSession()
        #expect(await entry.client.installClientForTesting(fed))
        let first = setupSnapshot(id: "first")
        await entry.client.recordSessionSetup(first, sessionID: "stale", from: fed)
        await entry.client.recordSessionSetup(.init(state: .ready(sessionID: "first"), recovery: nil,
                                                    establishmentTimings: nil), sessionID: "first", from: fed)
        #expect(await entry.client.lastSessionSetup == nil)
        await entry.client.recordSessionSetup(first, sessionID: "first", from: fed)
        await entry.client.recordSessionSetup(first, sessionID: "first", from: fed)
        let latest = try #require(await entry.client.lastSessionSetup)
        #expect(latest.readyMs == 120)
        #expect(latest.peerCatalogBytes == 400_120)

        let second = setupSnapshot(id: "second", appAttestAtMs: nil, ready: 275)
        let retired = try DisconnectDuringDialTestsHelpers.makeSession()
        await entry.client.recordSessionSetup(second, sessionID: "second", from: retired)
        #expect(await entry.client.lastSessionSetup == latest)
        await entry.client.recordSessionSetup(second, sessionID: "second", from: fed)
        #expect(await entry.client.lastSessionSetup?.readyMs == 275)
        #expect(await entry.client.lastSessionSetup?.appAttestMs == nil)

        let text = try await rawText(log)
        let setups = try parse(text).filter { $0["event"] as? String == "sessionSetup" }.map(fields)
        try #require(setups.count == 2)
        #expect(NSDictionary(dictionary: setups[0]) == [
            "computer": "Studio", "helloMs": 12, "appAttestMs": 46, "localCatalogSentMs": 68,
            "peerCatalogAppliedMs": 100, "readyMs": 120, "localCatalogBytes": 2_500, "peerCatalogBytes": 400_120,
        ] as NSDictionary)
        #expect(setups[1]["readyMs"] as? Int == 275)
        #expect(setups[1]["appAttestMs"] == nil)
    }

    /// Says what the quantum-safe exchange costs on a real phone, and leaves the phone without the computer's name.
    @Test func howLongAConnectionTookIsInTheSharedReport() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        log.record(.connectTime(computer: "Studio", FedConnectTime(
            hasQuantumSafeLink: true, candidateClass: .publicDirect, failedCandidates: 1,
            dialToReady: .microseconds(412_600), dialToFirstAnswer: .seconds(1.5))))

        let times: [String: Any] = ["kind": "public", "quantumSafeLink": true, "failedPaths": 1,
                                    "readyMs": 412, "firstAnswerMs": 1_500]
        let kept = try parse(await rawText(log)).filter { $0["event"] as? String == "connectTime" }.map(fields)
        try #require(kept.count == 1)
        #expect(NSDictionary(dictionary: kept[0]) == times.merging(["computer": "Studio"]) { $1 } as NSDictionary)
        guard case let .report(bytes, _) = await ConnectionReport.build(from: log) else {
            Issue.record("The log couldn't be shared")
            return
        }
        let shared = try parse(String(decoding: bytes, as: UTF8.self)).filter { $0["event"] as? String == "connectTime" }.map(fields)
        try #require(shared.count == 1)
        #expect(NSDictionary(dictionary: shared[0]) == times.merging(["computer": "Computer 1"]) { $1 } as NSDictionary)
    }

    @Test func appAttestBeforeTransportReadyLogsNegativeTime() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        let entry = try makeComputer(name: "Studio", key: LogFixture().key, log: log)
        let fed = try DisconnectDuringDialTestsHelpers.makeSession()
        try #require(await entry.client.installClientForTesting(fed))

        let snapshot = setupSnapshot(id: "early-attest", appAttestAtMs: 41_954)
        await entry.client.recordSessionSetup(snapshot, sessionID: "early-attest", from: fed)

        #expect(await entry.client.lastSessionSetup?.appAttestMs.map(Int64.init(clamping:)) == -46)
        let setups = try parse(await rawText(log)).filter { $0["event"] as? String == "sessionSetup" }.map(fields)
        try #require(setups.count == 1)
        #expect(setups[0]["appAttestMs"] as? Int64 == -46)
    }

    /// A session that came up without App Attest proof for a reason that can
    /// pass is dialled again once when the app returns to the foreground,
    /// while it is still the session in use. One whose key is missing isn't:
    /// dialling again can't give it proof.
    @Test func anUnprovenSessionIsDialledAgainOnceInFront() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        let entry = try makeComputer(name: "Studio", key: LogFixture().key, log: log)
        // A session built without a connection also logs its own loss once
        // installed; only teardowns for proof count here.
        func teardowns() async throws -> [[String: Any]] {
            try parse(await rawText(log)).filter { $0["event"] as? String == "teardown" }.map(fields)
                .filter { $0["initiator"] as? String == "proof" }
        }

        let fed = try DisconnectDuringDialTestsHelpers.makeSession()
        try #require(await entry.client.installClientForTesting(fed))
        await entry.client.recordSessionSetup(
            setupSnapshot(id: "missing-key", appAttestAtMs: nil, appAttest: .failed(.init(kind: .keyMissing))),
            sessionID: "missing-key", from: fed)
        await entry.client.foregroundDidReturn()
        #expect(try await teardowns().isEmpty, "a session without a key was dialled again")

        let unproven = try DisconnectDuringDialTestsHelpers.makeSession()
        try #require(await entry.client.installClientForTesting(unproven))
        await entry.client.recordSessionSetup(
            setupSnapshot(id: "woken", appAttestAtMs: nil, appAttest: .failed(.init(kind: .serviceUnavailable, code: 4))),
            sessionID: "woken", from: unproven)
        await entry.client.foregroundDidReturn()
        let first = try await teardowns()
        try #require(first.count == 1, "the unproven session wasn't dialled again")
        #expect(first[0]["cause"] as? String == "unproven")

        await entry.client.foregroundDidReturn()
        #expect(try await teardowns().count == 1, "one unproven session was dialled again twice")
    }

    private func setupSnapshot(id: String, appAttestAtMs: UInt64? = 42_046, ready: UInt64 = 120,
                               appAttest: FedAppAttestOutcome = .sent) -> FedConnectionSnapshot {
        .init(state: .ready(sessionID: id), recovery: nil, establishmentTimings: .init(
            transportReadyAtMs: 42_000, peerHelloReceivedAtMs: 42_012, appAttest: appAttest,
            appAttestReturnedAtMs: appAttestAtMs, localCatalogSentAtMs: 42_068,
            peerCatalogAppliedAtMs: 42_100, readyPublishedAtMs: 42_000 + ready,
            localCatalogBytes: 2_500, peerCatalogBytes: 400_120))
    }

    private func makeComputer(name: String, key: String, log: ConnectionLog) throws -> (computer: PairedComputer, client: FedManagementClient) {
        let computer = PairedComputer(peerPublicKeyHex: key, name: name)
        return (computer: computer, client: try FedManagementClient(
            computer: computer, account: FedSettings(), handshakePacer: HandshakePacer(), connectionLog: log))
    }

    private struct LogFixture {
        let address = "93.184.215.14:7841"
        let key = "49371b858c38931538edfd11acaa3ab3e1892366b37464dabc49c6541f964e63"
        let token = "eyJhbGciOiJFZERTQSJ9.eyJhY2NvdW50IjoiYWxmIn0.4y8MeUR3LWY2"
        let body = "Meet me by the east entrance at nine."
        let filename = "private-receipt.jpeg"

        var sensitive: [String] { [address, "93.184.215.14", key, token, body, filename] }
        var error: FedFailure {
            .moduleError(code: "fed_target_unavailable", message: sensitive.joined(separator: " "), detail: nil)
        }

        func recordAll(on log: ConnectionLog) {
            let cause = ConnectionLog.Cause(error)
            log.record(.phase(.active, protectedDataAvailable: true))
            log.record(.path(old: nil, new: .init(interfaces: [.init(kind: .cellular, index: 4)], status: .satisfied), hop: false))
            log.record(.teardown(computer: "Studio", initiator: .path, cause: cause))
            log.record(.dial(.end, id: 42, generation: 1, computer: "Studio", caller: .send,
                             waiters: 2, milliseconds: 20, result: cause))
            log.record(.candidate(id: 42, kind: .public, source: .mirrorSelf, endpoint: address,
                                  decision: .failed, reason: cause))
            log.record(.mirror(id: 42, socket: .reused, state: .ready, counts: .init(public: 1), result: cause))
            log.record(.backoff(.set, stage: .relay, reason: cause))
            log.record(.relay(id: 42, edge: .end, milliseconds: 10, result: cause))
            log.record(.transport(id: 42, kind: .public, edge: .end, milliseconds: 12, result: cause))
            log.record(.session(computer: "Studio", .closed, cause: cause))
            log.record(.call(operation: "session.enqueue_user_message", dialID: 42, waitMilliseconds: 20,
                             outcome: .refused("fed_target_unavailable")))
            log.record(.share(.uploadSend, edge: .end, computer: "Studio", offered: [.lan, .public],
                              milliseconds: 99, result: cause))
        }
    }

    @Test func everyEventKeepsOnlyStructuredRedactedFields() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = ConnectionLog(process: .app, container: { root })
        let share = ConnectionLog(process: .share, container: { root })
        let fixture = LogFixture()
        fixture.recordAll(on: app)
        // The same address on the second process must hash to the same label.
        share.record(.candidate(id: 44, kind: .public, source: .mirrorSelf, endpoint: fixture.address, decision: .tried))
        _ = try await rawText(share)
        let text = try await rawText(app)
        for value in fixture.sensitive { #expect(!text.contains(value)) }
        let lines = try parse(text)
        #expect(Set(lines.compactMap { $0["event"] as? String }) == [
            "launch", "phase", "path", "teardown", "dial", "candidate", "mirror", "backoff",
            "relay", "transport", "session", "call", "share",
        ])
        #expect(lines.count == 15)
        let labels = lines.filter { $0["event"] as? String == "candidate" }.compactMap { fields($0)["endpoint"] as? String }
        #expect(labels.count == 2)
        #expect(Set(labels).count == 1)
        #expect(labels.first?.range(of: #"^public-[0-9a-f]{6}$"#, options: .regularExpression) != nil)
        let call = try #require(lines.first { $0["event"] as? String == "call" })
        #expect(fields(call)["outcome"] as? String == "refused fed_target_unavailable")
        #expect(lines.allSatisfy { ($0["launchID"] as? String)?.count == 8 && $0["elapsedSeconds"] is Double })
    }

    @Test func trimsExpiredRowsAtLaunch() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = logFile(root, .app)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let ms = Int64(instant.timeIntervalSince1970 * 1_000)
        try """
            {"wallTimeMS":\(ms - 1_800_001),"process":"app","event":"expired","fields":{}}
            {"wallTimeMS":\(ms - 1_800_000),"process":"app","event":"on-boundary","fields":{}}

            """.write(to: file, atomically: true, encoding: .utf8)
        let now = instant
        let log = ConnectionLog(process: .app, container: { root }, now: { now })
        _ = try await rawText(log)
        let stored = try parse(String(contentsOf: file, encoding: .utf8))
        #expect(stored.compactMap { $0["event"] as? String } == ["on-boundary", "launch"])
    }

    @Test func trimsByCountAndByteSizeOnFlush() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        for index in 0..<4_010 {
            log.record(.call(operation: "board.state", dialID: nil, waitMilliseconds: index, outcome: .replied))
        }
        let countText = try await rawText(log)
        let countRows = try parse(countText)
        #expect(countRows.count == 4_000)
        #expect(countText.utf8.count < 1_048_576)
        #expect(countRows.first.map { fields($0)["waitMilliseconds"] as? Int } == 10)
        #expect(countRows.last.map { fields($0)["waitMilliseconds"] as? Int } == 4_009)

        let large = String(repeating: "A", count: 7_000)
        for index in 0..<250 {
            log.record(.teardown(computer: "\(index):\(large)", initiator: .settings, cause: .settingsChanged))
        }
        let sizeText = try await rawText(log)
        let sizeRows = try parse(sizeText)
        #expect(sizeText.utf8.count <= 1_048_576)
        #expect(sizeText.utf8.count > 1_000_000)
        #expect(sizeRows.allSatisfy { $0["event"] as? String == "teardown" })
        let last = try #require(sizeRows.last)
        #expect((fields(last)["computer"] as? String)?.hasPrefix("249:") == true)
    }

    /// A log at its row limit and a log 30 minutes long each take 20 more
    /// batches. An atomic whole-file write puts a new file in the old one's
    /// place, so a new file number counts one rewrite; appending keeps it.
    @Test(arguments: ["rows", "age"])
    func aFullLogIsNotRewrittenForEveryBatch(_ limit: String) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = logFile(root, .app)
        let start = Int64(instant.timeIntervalSince1970 * 1_000)
        let window: Int64 = 30 * 60 * 1_000
        // "age" spreads its rows over the whole 30 minutes, so each later
        // batch leaves the oldest of them out of the window.
        let count = limit == "rows" ? 4_000 : 180
        let step = limit == "rows" ? 1 : window / Int64(count)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeRows((0..<count).map { index in
            record("call", time: start - Int64(count - index) * step, fields: [
                "operation": "board.state", "waitMilliseconds": index, "outcome": "replied",
            ])
        }, to: file)
        let clock = LockedValue(instant)
        let log = ConnectionLog(process: .app, container: { root }, now: { clock.withLock { $0 } })
        log.flush()
        _ = await log.storedBytes()

        func fileNumber() throws -> UInt64 {
            try #require(FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? UInt64)
        }
        var number = try fileNumber()
        var rewrites = 0
        for batch in 0..<20 {
            clock.withLock { $0 += 10 }
            log.record(.call(operation: "board.state", dialID: nil, waitMilliseconds: 10_000 + batch, outcome: .replied))
            log.flush()
            _ = await log.storedBytes()
            let next = try fileNumber()
            if next != number { rewrites += 1 }
            number = next
        }
        #expect(rewrites <= 1, "20 batches rewrote the whole file \(rewrites) times")

        // The file may hold more than a report does. The report keeps to the limits.
        let now = start + 200_000
        let rows = try parse(await rawText(log))
        #expect(rows.count <= 4_000)
        #expect(rows.allSatisfy { ($0["wallTimeMS"] as? Int64).map { $0 >= now - window } == true })
        #expect(rows.last.map { fields($0)["waitMilliseconds"] as? Int } == 10_019)
        if limit == "rows" { #expect(rows.count == 4_000) }
    }

    @Test func mergesBothProcessesInWallTimeOrder() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = LockedValue(instant)
        let app = ConnectionLog(process: .app, container: { root }, now: { clock.withLock { $0 } })
        clock.withLock { $0 += 1 }
        let share = ConnectionLog(process: .share, container: { root }, now: { clock.withLock { $0 } })
        clock.withLock { $0 += 1 }
        app.record(.phase(.active, protectedDataAvailable: true))
        clock.withLock { $0 += 1 }
        share.record(.share(.send, edge: .start, computer: "Studio", offered: [.lan]))
        _ = try await rawText(share)
        let text = try await rawText(app)
        let rows = try parse(text)
        #expect(rows.compactMap { $0["process"] as? String } == ["app", "share", "app", "share"])
        #expect(rows.compactMap { $0["event"] as? String } == ["launch", "launch", "phase", "share"])
        let ms = Int64(instant.timeIntervalSince1970 * 1_000)
        #expect(rows.compactMap { $0["wallTimeMS"] as? Int64 } == [ms, ms + 1_000, ms + 2_000, ms + 3_000])
    }

    @Test func reportMergesTheWindowAndReconstructsOnlySafeFields() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = instant
        let ms = Int64(now.timeIntervalSince1970 * 1_000)
        let app = ConnectionLog(process: .app, container: { root }, now: { now })
        await app.clear()

        let composed = "Private workstati\u{00f3}n"
        let decomposed = "Private workstati\u{006f}\u{0301}n"
        #expect(composed == decomposed)
        let privateValues = ["host.private.example:7999", "account@example.test", "apns-private-23456",
                             "8c82-private-fingerprint", "credential-private-9876", "secret launch id",
                             "private message body", "private-upload.txt", "private_error_code", "unknownPayload"]
        let transportPublicKey = String(repeating: "bc", count: 32)
        let pushSealingKey = String(repeating: "de", count: 32)
        let phase: [String: Any] = ["phase": "active", "protectedDataAvailable": true]
        let share: [String: Any] = ["stage": "send", "computer": composed, "edge": "start", "offered": ["lan", "relay"]]
        try writeRows([
            record("phase", time: ms - 1_800_001, process: .share, fields: phase),
            record("share", time: ms - 1_800_000, process: .share, fields: share),
            record("path", time: ms - 3, process: .share, fields: [
                "newInterfaces": [["kind": "wifi", "index": 546_543, "remote": privateValues[0]]],
                "newStatus": "satisfied", "hop": false,
                "unknownPayload": ["nested": privateValues],
            ]),
            record("phase", time: ms + 1, process: .share, fields: phase),
        ], to: logFile(root, .share))
        try writeRows([
            record("approvalKey", time: ms - 10, fields: [
                "computer": decomposed, "step": "refused", "reason": privateValues[1], "apns": privateValues[2],
                "public_key_hex": transportPublicKey, "push_seal_pubkey_hex": pushSealingKey,
                "apns_device_token_hex": privateValues[2],
            ]),
            record("sessionProof", time: ms - 9, fields: [
                "computer": decomposed, "failure": "keychain", "code": 546_543, "fingerprint": privateValues[3],
            ]),
            record("unreadable", time: ms - 8, fields: [
                "operation": "callosum.own_declared_operations_read", "failure": "missing \(privateValues[4])",
            ]),
            record("candidate", time: ms - 7, fields: [
                "kind": "lan", "decision": "tried", "endpoint": privateValues[0], "dialID": 546_543,
            ]),
            record("call", time: ms - 6, fields: [
                "operation": "session.enqueue_user_message", "outcome": "refused \(privateValues[8])",
                "waitMilliseconds": 12, "byteCount": 546_543, "file": privateValues[7], "message": privateValues[6],
            ]),
            record("call", time: ms - 5, fields: ["operation": privateValues[4], "outcome": "replied", "waitMilliseconds": 0]),
            record("phase", time: ms - 4, fields: ["phase": "active", "protectedDataAvailable": 1]),
            record(privateValues[6], time: ms - 2, fields: phase),
        ], to: logFile(root, .app))
        app.record(.session(computer: composed, .ready, cause: .success))

        let result = await ConnectionReport.build(from: app)
        guard case let .report(bytes, omittedCount) = result else {
            Issue.record("Expected a sanitized report, got \(result)")
            return
        }
        let text = String(decoding: bytes, as: UTF8.self)
        for value in privateValues + ["Private workstati", "546543", "launchID", "elapsedSeconds", "dialID"] {
            #expect(!text.contains(value))
        }
        for value in [transportPublicKey, pushSealingKey, "public_key_hex", "push_seal_pubkey_hex", "apns_device_token_hex"] {
            #expect(!text.contains(value), "The sanitized file must not export device keys or push addresses")
        }
        #expect(omittedCount == 3)
        let entries = try parse(text)
        #expect(entries.first?["omittedCount"] as? Int == 3)
        let rows = Array(entries.dropFirst())
        #expect(rows.compactMap { $0["wallTimeMS"] as? Int64 } == [ms - 1_800_000, ms - 10, ms - 9, ms - 8, ms - 7, ms - 6, ms - 3, ms])
        #expect(rows.compactMap { $0["process"] as? String } == ["share", "app", "app", "app", "app", "app", "share", "app"])
        #expect(rows.compactMap { $0["event"] as? String } == [
            "share", "approvalKey", "sessionProof", "unreadable", "candidate", "call", "path", "session",
        ])
        #expect(rows.compactMap { fields($0)["computer"] as? String } == ["Computer 1", "Computer 2", "Computer 2", "Computer 1"])
        let call = try #require(rows.first { $0["event"] as? String == "call" })
        #expect(NSDictionary(dictionary: fields(call)) == [
            "operation": "session.enqueue_user_message", "outcome": "refused", "waitMilliseconds": 12,
        ] as NSDictionary)
        let path = try #require(rows.first { $0["event"] as? String == "path" })
        #expect(fields(path)["newInterfaces"] as? [[String: String]] == [["kind": "wifi"]])
        #expect(try Data(contentsOf: logFile(root, .share)).range(of: Data(privateValues[0].utf8)) != nil)
    }

    @Test func missingInputIsEmptyAndAllRejectedRowsOfferNoShare() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = instant
        let ms = Int64(now.timeIntervalSince1970 * 1_000)
        let app = ConnectionLog(process: .app, container: { root }, now: { now })
        await app.clear()
        let shareFile = logFile(root, .share)
        #expect(!FileManager.default.fileExists(atPath: shareFile.path))
        #expect(await ConnectionReport.build(from: app) == .empty)
        try writeRows([
            record("unknownEvent", time: ms, process: .share, fields: [:]),
            record("call", time: ms, process: .share, fields: [
                "operation": "board.state", "waitMilliseconds": true, "outcome": "replied",
            ]),
        ], to: shareFile)
        let report = await ConnectionReport.build(from: app)
        #expect(report == .nothingRecognizable(omittedCount: 2))
        #expect(try await report.prepareShare(in: root) == nil)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("AlfonsoConnectionReports").path))
    }

    @Test func unreadableShareInputDoesNotYieldAPartialReport() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        // A directory at the log path cannot be read as a file, even by privileged test runners.
        try FileManager.default.createDirectory(at: logFile(root, .share), withIntermediateDirectories: true)
        let app = ConnectionLog(process: .app, container: { root })
        app.record(.phase(.active, protectedDataAvailable: true))
        #expect(await ConnectionReport.build(from: app) == .failed)
        #expect(try String(contentsOf: logFile(root, .app), encoding: .utf8).contains("protectedDataAvailable"))
    }

    @Test func malformedAppEnvelopeIsNotOverwrittenAndClearRestoresRecording() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = logFile(root, .app)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("{\"wallTimeMS\":true,\"process\":\"app\",\"event\":\"phase\",\"fields\":{}}\n".utf8)
        try original.write(to: file)
        let app = ConnectionLog(process: .app, container: { root })
        app.record(.phase(.background, protectedDataAvailable: false))
        #expect(await ConnectionReport.build(from: app) == .failed)
        #expect(try Data(contentsOf: file) == original)

        await app.clear()
        app.record(.phase(.active, protectedDataAvailable: true))
        let raw = try parse(await rawText(app))
        #expect(raw.count == 1)
        #expect(raw.first.flatMap { fields($0)["phase"] as? String } == "active")
        #expect(await ConnectionReport.build(from: app).canShare)
    }

    @Test func shareUsesSnapshotBytesAndFinishesOnlyItsOwnFile() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = ConnectionLog(process: .app, container: { root })
        let result = await ConnectionReport.build(from: app)
        guard case let .report(bytes, _) = result else {
            Issue.record("Expected a launch report")
            return
        }
        let folder = root.appendingPathComponent("AlfonsoConnectionReports", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        app.record(.session(computer: "After snapshot", .ready, cause: .success))
        let later = await ConnectionReport.build(from: app)
        #expect(later != result)
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        let completed = try #require(try await result.prepareShare(in: root))
        let unrelated = folder.appendingPathComponent("alfonso-connection-log-unowned.txt")
        try Data("unowned".utf8).write(to: unrelated)
        let cancelled = try #require(try await later.prepareShare(in: root))
        #expect(completed.url != cancelled.url)
        #expect(completed.url.lastPathComponent.hasPrefix("alfonso-connection-log-"))
        #expect(completed.url.pathExtension == "txt")
        #expect(try Data(contentsOf: completed.url) == bytes)
        await completed.finish()
        #expect(!FileManager.default.fileExists(atPath: completed.url.path))
        #expect(FileManager.default.fileExists(atPath: cancelled.url.path))
        #expect(try String(contentsOf: unrelated, encoding: .utf8) == "unowned")
        try FileManager.default.removeItem(at: unrelated)
        await cancelled.finish()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    private func record(_ event: String, time: Int64, process: ConnectionLog.Process = .app,
                        fields: [String: Any]) -> [String: Any] {
        ["event": event, "wallTimeMS": time, "process": process.rawValue,
         "fields": fields, "launchID": "secret launch id", "elapsedSeconds": 0]
    }

    private func writeRows(_ rows: [[String: Any]], to file: URL) throws {
        var data = Data()
        for row in rows {
            try data.append(JSONSerialization.data(withJSONObject: row))
            data.append(10)
        }
        try data.write(to: file)
    }

    @Test func scriptedDialKeepsOneIDThroughCandidatesAndEnd() async throws {
        let text = try await scriptedDial(publicFailure: WANDialHarness.refused)
        let events = try parse(text)
        let dial = events.filter { $0["event"] as? String == "dial" }.map(fields)
        #expect(dial.compactMap { $0["step"] as? String } == ["start", "end"])
        let id = try #require(dial.first?["dialID"] as? UInt64)
        #expect(dial.last?["dialID"] as? UInt64 == id)
        #expect(dial.last?["result"] as? String == "success")
        let candidates = events.filter { $0["event"] as? String == "candidate" }.map(fields)
        #expect(candidates.allSatisfy { $0["dialID"] as? UInt64 == id })
        #expect(candidates.contains { $0["kind"] as? String == "public" && $0["decision"] as? String == "failed" })
        #expect(candidates.contains { $0["kind"] as? String == "relay" && $0["decision"] as? String == "won" })
        #expect(!text.contains(LogFixture().address))
        if let folder = try TestRenders.folder("2026-11-28-connection-log") {
            try text.write(to: folder.appendingPathComponent("scripted-dial.txt"), atomically: true, encoding: .utf8)
        }
    }

    @Test func transportRejectionIsSkippedNotTried() async throws {
        let rejected = FedFailure.noEligibleCandidates([CandidateFailure(
            candidateID: "wan-direct-0", stage: .carrierConnect, reason: .rejected(.outsideObservedPrivateSubnet))])
        let events = try parse(await scriptedDial(publicFailure: rejected))
        let decisions = events.filter { $0["event"] as? String == "candidate" }.map(fields)
            .filter { $0["kind"] as? String == "public" }.compactMap { $0["decision"] as? String }
        #expect(decisions == ["tried", "won", "skipped"])
    }

    private func scriptedDial(publicFailure: FedFailure) async throws -> String {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        let address = LogFixture().address
        let candidate = try WANDialHarness.relayCandidate()
        let session = try DisconnectDuringDialTestsHelpers.makeSession()
        let computer = PairedComputer(peerPublicKeyHex: LogFixture().key, name: "Studio")
        let client = try FedManagementClient(
            computer: computer, account: FedSettings(), handshakePacer: HandshakePacer(),
            dialSeams: .init(learnedAddresses: { [] }, observedNetwork: { .init(subnets: []) },
                             firstToAnswer: { $0.first }, connect: { profile, _ in
                                 if profile.candidates.contains(where: { $0.candidateClass == .publicDirect }) {
                                     throw publicFailure
                                 }
                                 return session
                             }, browseLocalNetwork: { _ in [] }, pathIdentity: { "cellular-fixture" },
                             mirrorCandidates: { [.publicRow(address), .relayMarker()] }, mintRelayGrant: { candidate }),
            connectionLog: log)
        _ = try await client.ensureClientForTesting()
        return try await rawText(log)
    }

    @Test @MainActor func recordingOnMainDoesNotPerformDiskIO() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let observations = LockedValue<[Bool]>([])
        let release = DispatchSemaphore(value: 0)
        let log = ConnectionLog(process: .app, container: { root }, observeIO: {
            let onMain = Thread.isMainThread
            let first = observations.withLock { sampled in
                sampled.append(onMain)
                return sampled.count == 1
            }
            // Hold the queue's first storage operation so the main-thread
            // record must return without waiting for it.
            if first && !onMain { _ = release.wait(timeout: .now() + .seconds(2)) }
        })
        dispatchPrecondition(condition: .onQueue(.main))
        let start = DispatchTime.now()
        log.record(.phase(.background, protectedDataAvailable: false))
        log.flush()
        #expect(ConnectionLog.milliseconds(since: start) < 1_000)
        release.signal()
        let text = try await rawText(log)
        #expect(text.contains("protectedDataAvailable"))
        let samples = observations.withLock { $0 }
        #expect(!samples.isEmpty)
        #expect(samples.allSatisfy { !$0 })
    }

    @Test @MainActor func connectionLogPageRendersInLightAndDark() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        log.record(.phase(.background, protectedDataAvailable: false))
        let access = DiagnosticsConnectionLogAccess(build: { await ConnectionReport.build(from: log) }, prepareShare: { _ in
            Issue.record("Rendering the log must not prepare a share")
            return nil
        })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = try TestRenders.folder("2026-11-28-connection-log")
        let styles: [(String, UIUserInterfaceStyle)] = [("light", .light), ("dark", .dark)]
        for (name, style) in styles {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 500)
            window.overrideUserInterfaceStyle = style
            let diagnostics = DiagnosticsConnectionLogPage(access: access, onPreview: { _ in }, onBack: {})
            window.rootViewController = diagnostics
            let oldKey = scene.keyWindow
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil; oldKey?.makeKey() }
            window.layoutIfNeeded()
            await Task.yield()
            let share = try await reveal("Share connection log", in: window, page: diagnostics)
            #expect(!share.accessibilityTraits.contains(.notEnabled))
            let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
            #expect(labels.contains("Connection log"))
            #expect(labels.contains { $0.hasPrefix("Last 30 minutes") && $0.contains("Nothing is sent") })
            #expect(labels.contains("No messages, file contents, account details, keys or network addresses."))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let data = try #require(image.pngData())
            #expect(data.count > 5_000, "the section must draw visible content")
            if let folder { try data.write(to: folder.appendingPathComponent("diagnostics-\(name).png")) }
        }
    }

    @Test @MainActor func diagnosticsTimingShowsSetupAtDefaultAndLargestTextSizes() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        let studio = try makeComputer(name: "Studio", key: LogFixture().key, log: log)
        let fed = try DisconnectDuringDialTestsHelpers.makeSession()
        #expect(await studio.client.installClientForTesting(fed))
        await studio.client.recordSessionSetup(setupSnapshot(id: "old", ready: 275), sessionID: "old", from: fed)
        await studio.client.recordSessionSetup(setupSnapshot(id: "new"), sessionID: "new", from: fed)

        let account = UUID()
        let source = DiagnosticsComputerSource.live(.init(computer: studio.computer, client: studio.client))
        let store = DiagnosticsComputerStore(computers: ComputersModel(), sources: { .init(account: account, computers: [source]) })
        await store.refresh()
        guard case let .recorded(timings)? = store.rows.first?.timings?.setup else {
            Issue.record("The paired computer's connection setup must be available to Diagnostics")
            return
        }
        #expect(timings.localCatalogBytes == 2_500)
        #expect(timings.peerCatalogBytes == 400_120)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = try TestRenders.folder("diagnostics-timings")
        let expected = [
            "Connection setup", "Computer replied, 12 ms", "App verification, 46 ms", "Sent available actions, 68 ms",
            "Received available actions, 100 ms", "Connection ready, 120 ms",
        ]
        for (appearance, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            for (size, category) in [("default", UIContentSizeCategory.large), ("largest", .accessibilityExtraExtraExtraLarge)] {
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
                window.overrideUserInterfaceStyle = style
                window.traitOverrides.preferredContentSizeCategory = category
                let diagnostics = DiagnosticsTimingPage(key: studio.computer.id, computers: store,
                    readApproval: { .status(.notChecked) }, onBack: {})
                window.rootViewController = diagnostics
                let oldKey = scene.keyWindow
                window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil; oldKey?.makeKey() }

                #expect(diagnostics.key == studio.computer.id)
                _ = try await reveal("Connection setup", in: window, page: diagnostics)
                let scroll = diagnostics.scroll
                var remaining = expected[...]
                var frames: [CGRect] = []
                var number = 1
                while let first = remaining.first {
                    let element = try await reveal(first, in: window, page: diagnostics)
                    let viewport = scroll.convert(scroll.bounds, to: window)
                    let frame = window.screen.coordinateSpace.convert(element.accessibilityFrame, to: window)
                    scroll.contentOffset.y += frame.minY - viewport.minY - 12

                    let capture = try UIKitComparison.capture(window)
                    let visible = remaining.map { label in
                        capture.accessibility.first { $0.label == label && $0.frame.map(viewport.contains) == true }?.frame
                    }.prefix { $0 != nil }.compactMap { $0 }
                    try #require(!visible.isEmpty, "\(first) must fit inside the scroll viewport at \(size) text size")
                    frames += visible.map { $0.offsetBy(dx: 0, dy: scroll.contentOffset.y) }
                    if let folder {
                        let suffix = number == 1 ? "" : "-\(number)"
                        try capture.png.write(to: folder.appendingPathComponent("diagnostics-\(appearance)-\(size)\(suffix).png"))
                    }
                    number += 1
                    remaining = remaining.dropFirst(visible.count)
                }
                #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.maxY <= $1.minY })
            }
        }
    }

    @MainActor private func reveal(_ label: String, in window: UIWindow, page: MenuScrollPage) async throws -> NSObject {
        let scroll = page.scroll
        for _ in 0..<40 {
            window.layoutIfNeeded()
            let viewport = scroll.convert(scroll.bounds, to: window)
            if let element = WindowAccessibilityTree.elements(in: window).first(where: { element in
                element.accessibilityLabel == label
                    && viewport.intersects(window.screen.coordinateSpace.convert(element.accessibilityFrame, to: window))
            }) { return element }
            let bottom = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            scroll.setContentOffset(CGPoint(x: 0, y: min(bottom, scroll.contentOffset.y + scroll.bounds.height * 0.6)), animated: false)
            try await Task.sleep(for: .milliseconds(40))
        }
        throw ManagementCallError(message: "Diagnostics did not show \(label)")
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func logFile(_ root: URL, _ process: ConnectionLog.Process) -> URL {
        root.appendingPathComponent("Logs/connection-\(process.rawValue).jsonl")
    }

    private func rawText(_ log: ConnectionLog) async throws -> String {
        String(decoding: try await log.rawRowsForTesting(), as: UTF8.self)
    }

    private func parse(_ text: String) throws -> [[String: Any]] {
        try text.split(separator: "\n").map { line in
            let json = try JSONSerialization.jsonObject(with: Data(line.utf8))
            return try #require(json as? [String: Any])
        }
    }

    private func fields(_ record: [String: Any]) -> [String: Any] { record["fields"] as? [String: Any] ?? [:] }
}
