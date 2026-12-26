import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Held share-v1 sample files for the exact bytes a share session carries.
enum ShareV1Vectors {
    typealias Row = [String: Any]

    static var directory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fed-share-v1", isDirectory: true)
    }

    /// The SHA-256 of each file these tests read, as the release's own
    /// SHA256SUMS lists them, so a changed sample can't pass unnoticed.
    static let digests = [
        "frames.json": "91b614d6104dee01cb086f226684e3e950f29dd98c3d6485d7fbde73c1a9349e",
        "dispositions.json": "c277ea17757c1b7400616318deeb915f905c29511a38060f3529071fcb7dd9a5",
        "hellos.json": "ae65abaa152074f7fad17a6b81e423d49c0d13110279062a624c8962fa1ec7d1",
    ]

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name))
    }

    static func rows(_ name: String, _ key: String) throws -> [Row] {
        let object = try JSONSerialization.jsonObject(with: data(name)) as? Row
        return object?[key] as? [Row] ?? []
    }

    static func hex(_ value: Any?) -> Data {
        let text = value as? String ?? ""
        var bytes = Data(capacity: text.count / 2)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            bytes.append(UInt8(text[index..<next], radix: 16) ?? 0)
            index = next
        }
        return bytes
    }

    static func decode(_ frame: Data) throws -> FedFrame {
        try FedFrameCodec.decode(
            frame, negotiationComplete: true, negotiatedFeatures: [FedShareCodec.feature])
    }
}

/// The pieces of a share-session send: the calls a share becomes, and the
/// rule from each call's outcome to what happens to the share.
@Suite(.serialized)
struct ShareCallTests {
    static let caller = ShareCaller(
        harness: "ck-app", sessionId: "ckios-test", callerDirectory: "/var/mobile/Alfonso")

    static func agentShare(_ id: String = FedShareCodec.mintShareID(), computer: String = "k1") -> ShareInboxItem {
        ShareInboxItem(
            id: id, createdAt: Date(),
            target: .agent(agentId: "a1", session: "ses_chat", harness: "opencode", computer: computer),
            text: "Look\n\n[Page](https://example.com)", state: .notSent,
            route: ShareTargets.Route(module: "occipital", harness: "opencode"))
    }

    static func roomShare(_ id: String = FedShareCodec.mintShareID(), computer: String = "k1") -> ShareInboxItem {
        ShareInboxItem(
            id: id, createdAt: Date(), target: .room(roomId: "room_1", computer: computer),
            text: "For the room", state: .notSent)
    }

    @Test func theVectorFilesAreTheReleasedOnes() throws {
        for (name, digest) in ShareV1Vectors.digests {
            let actual = SHA256.hash(data: try ShareV1Vectors.data(name)).map { String(format: "%02x", $0) }.joined()
            #expect(actual == digest, "\(name) changed")
        }
    }

    /// The vector's call frame is rebuilt by the same path a share takes: the
    /// management body encoder, then SubcFed's request. The body matches byte
    /// for byte; the header matches as a JSON object, since headers carry no
    /// canonical key order.
    @Test func theVectorsShareCallIsRebuiltByTheSharePath() throws {
        let row = try #require(try ShareV1Vectors.rows("frames.json", "cases").first { $0["id"] as? String == "share_call" })
        let header = try #require(row["header"] as? [String: String])
        let decoded = try #require(row["decoded"] as? [String: Any])
        let body = try FedManagementCallBody.encode(method: "messages.send", workerParams: ["text": "hello"])
        #expect(String(decoding: body, as: UTF8.self) == decoded["body_utf8"] as? String)
        let request = try FedShareRequest(
            shareID: try #require(header["share_id"]), module: try #require(header["module"]), body: body)
        let vectorFrame = try ShareV1Vectors.decode(ShareV1Vectors.hex(row["frame_hex"]))
        #expect(request.frame == vectorFrame)
        #expect(request.body == vectorFrame.body)
    }

    /// A share's call has the vector's shape: a share_call header of exactly
    /// type, share_id and module, and a compact `{method, params}` body.
    @Test func aSharesRequestHasTheVectorsShape() throws {
        let row = try #require(try ShareV1Vectors.rows("frames.json", "cases").first { $0["id"] as? String == "share_call" })
        let vectorHeader = try #require(row["header"] as? [String: String])
        let vectorBody = try JSONSerialization.jsonObject(
            with: Data(try #require((row["decoded"] as? [String: Any])?["body_utf8"] as? String).utf8)) as? [String: Any]

        for (item, module) in [(Self.agentShare(), "occipital"), (Self.roomShare(), "prefrontal")] {
            let request = try ShareCall.request(for: item, caller: Self.caller)
            #expect(Set(request.frame.header.keys) == Set(vectorHeader.keys))
            #expect(request.module == module)
            #expect(request.shareID == item.id)
            #expect(FedShareCodec.isCanonicalShareID(request.shareID))
            let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
            #expect(Set(body.keys) == Set(try #require(vectorBody).keys))
            #expect(body["params"] is [String: Any])
            // Compact, keys sorted, as the vector's body is written.
            let text = String(decoding: request.body, as: UTF8.self)
            #expect(text.hasPrefix(#"{"method":""#))
            #expect(!text.contains(": ") && !text.contains(", "))
        }
    }

    /// A share to an agent is the very call the outbox makes for the same
    /// message: same session, harness, text and `clientMessageId`, with the
    /// app's identity fields added the same way.
    @Test func anAgentShareIsTheOutboxsEnqueueCall() throws {
        let item = Self.agentShare()
        let outboxParams: [String: any Sendable] = [
            "session": "ses_chat", "text": item.text, "clientMessageId": item.id, "harness": "opencode", "mode": "steer",
        ]
        let expected = try FedManagementCallBody.encode(
            method: FedOperation.sessionEnqueueUserMessage.rawValue,
            params: FedManagementClient.wireParams(
                outboxParams, harness: "ck-app", sessionID: "ckios-test",
                callerDirectory: "/var/mobile/Alfonso", method: FedOperation.sessionEnqueueUserMessage.rawValue))
        #expect(try ShareCall.body(for: item, caller: Self.caller) == expected)
        let params = try #require(
            (try JSONSerialization.jsonObject(with: expected) as? [String: Any])?["params"] as? [String: Any])
        #expect(params["session"] as? String == "ses_chat", "the agent's conversation was replaced")
        #expect(params["clientMessageId"] as? String == item.id)
        #expect(params["harness"] as? String == "opencode")
    }

    /// A share to a room is the app's own `rooms.post` with the share's id as
    /// its `sendId`.
    @Test func aRoomShareIsTheAppsRoomPost() throws {
        let item = Self.roomShare()
        let expected = try FedManagementCallBody.encode(
            method: FedOperation.roomsPost.rawValue,
            params: FedManagementClient.wireParams(
                ["roomId": "room_1", "text": "For the room", "sendId": item.id], harness: "ck-app",
                sessionID: "ckios-test", callerDirectory: "/var/mobile/Alfonso",
                method: FedOperation.roomsPost.rawValue))
        #expect(try ShareCall.body(for: item, caller: Self.caller) == expected)
    }

    /// The app publishes the identity its own calls carry.
    @Test func theAppPublishesItsOwnCallerIdentity() {
        let caller = FedManagementClient.shareCaller()
        #expect(caller.harness == "ck-app")
        #expect(caller.sessionId == FedManagementClient.appSessionID())
        #expect(caller.callerDirectory == FedManagementClient.appCallerDirectory())
    }

    // MARK: Outcomes

    /// Every row of Callosum's disposition table, decoded and settled with
    /// SubcFed's own types, lands where the share rules put it: answered is
    /// sent; proven never to have run moves to the app; anything else may
    /// have arrived and is never sent again.
    @Test func everyDispositionRowMapsAsTheTableSays() throws {
        let rows = try ShareV1Vectors.rows("dispositions.json", "rows")
        #expect(rows.count >= 20, "the disposition table lost rows")
        let ledger = FedShareLedger(directoryURL: Self.folder("dispositions"))
        for row in rows {
            let note = row["note"] as? String ?? ""
            let shareID = FedShareCodec.mintShareID()
            let first = try ledger.claim(shareID)
            let marked = row["answer"] as? String == "closed_after_mark" || row["marked"] as? Bool == true
            if marked {
                try ledger.markIfAbsent(shareID, mark: FedShareMark(
                    destinationKey: Data(repeating: 1, count: 32), ownKey: Data(repeating: 2, count: 32),
                    requestBytes: Data(note.utf8), epoch: "epoch"))
            }
            // A superseded claim is one a later attempt has replaced.
            let claim = row["claim"] as? String == "superseded" ? first : try ledger.claim(shareID)
            if row["claim"] as? String == "superseded" { _ = try ledger.claim(shareID) }
            let answer: FedShareOutcome
            switch row["answer"] as? String {
            case "share_result":
                answer = try FedShareCodec.outcome(ShareV1Vectors.decode(ShareV1Vectors.hex(row["frame_hex"])))
            case "closed_after_mark":
                answer = FedShareOutcome(.unknown)
            default:
                // Closed before share_ready: SubcFed answers outbox only for an
                // id no attempt has marked.
                answer = FedShareOutcome(marked ? .unknown : .outbox)
            }
            let settled = try ledger.record(answer, shareID: shareID, claim: claim)
            let expected: ShareOutcomeRule.Next
            switch row["outcome"] as? String {
            case "sent":
                expected = settled.kind == "error" ? .moduleRefused(code: settled.code) : .sent
            case "sent_answer_unavailable": expected = .mayHaveArrived
            case "refused_never_ran", "fall_back_to_outbox": expected = .moveToInbox(claim: claim)
            default: expected = .mayHaveArrived
            }
            #expect(ShareOutcomeRule.next(for: settled, claim: claim) == expected, "\(note)")
        }
    }

    @Test func eachDispositionHasOneNextStep() {
        #expect(ShareOutcomeRule.next(for: FedShareOutcome(.sent, kind: "response"), claim: 1) == .sent)
        #expect(ShareOutcomeRule.next(for: FedShareOutcome(.sent, kind: "error", code: "invalid_request"), claim: 1)
                == .moduleRefused(code: "invalid_request"))
        #expect(ShareOutcomeRule.next(for: FedShareOutcome(.outbox), claim: 2) == .moveToInbox(claim: 2))
        #expect(ShareOutcomeRule.next(for: FedShareOutcome(.refused, kind: "error", code: "fed_busy", neverRan: true),
                                      claim: 3) == .moveToInbox(claim: 3))
        #expect(ShareOutcomeRule.next(for: FedShareOutcome(.refused, kind: "error", code: "fed_busy"), claim: 3)
                == .mayHaveArrived, "a refusal that doesn't prove it never ran moved")
        #expect(ShareOutcomeRule.next(for: FedShareOutcome(.unknown), claim: 4) == .mayHaveArrived)
        #expect(ShareOutcomeRule.next(for: FedShareOutcome(.discarded), claim: 5) == .mayHaveArrived)
    }

    @Test func aSentReplyWithTheNormalByeLogsSuccess() {
        let cause = ShareSender.sendLogCause(notSupportedByComputer: false,
                                            outcomes: [FedShareOutcome(.sent, kind: "response")],
                                            byeCode: "fed_share_done")
        #expect(cause == .success)
    }

    static func folder(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    }
}
