import CryptoKit
import Foundation
import Network
import SubcFed
import Synchronization
import Testing
import UniformTypeIdentifiers
import UIKit
@testable import Alfonso

// Pinned from the thalamus repository's phone-uploads-v1 tag at 1dae41f23,
// crates/thalamus-app-reader/test-vectors/phone-uploads-v1. The manifest hash
// below also pins the recording when that foreign revision is not locally available.
private enum UploadSamples {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-uploads-v1")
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

private enum NotPermittedUploadSamples {
    static let root = UploadSamples.root.deletingLastPathComponent().appendingPathComponent("phone-uploads-not-permitted-v2")
    static let begin = "01-begin"
    static let denied = "02-finish-not-permitted"
    static let allowed = "03-finish-allowed"
    static let explanation = "Desk can't write to this project's folder. Check the folder permissions and privacy settings on that computer, then send again."

    static func reply(_ name: String, in directory: URL = root) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }

    static func request(_ name: String, in directory: URL = root) throws -> (method: String, params: [String: Any]) {
        let data = try Data(contentsOf: directory.appendingPathComponent(name + ".request.json"))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (try #require(object["method"] as? String), try #require(object["params"] as? [String: Any]))
    }
}

private enum CheckedFolderUploadSamples {
    static let root = UploadSamples.root.deletingLastPathComponent().appendingPathComponent("phone-uploads-folder-check-v1")
    static let changed = "This chat's project folder changed during the upload. Edit the message and send it again to use the new folder."

    static func reply(_ name: String) throws -> Data { try NotPermittedUploadSamples.reply(name, in: root) }
    static func attachment(_ sample: String, in directory: URL = root) throws -> (String, MessageAttachment) {
        let (_, params) = try NotPermittedUploadSamples.request(sample, in: directory)
        let bytes = Data(repeating: 0x61, count: try #require(params["size"] as? Int))
        return (try #require(params["session"] as? String),
            MessageAttachment(mime: try #require(params["mime"] as? String), filename: try #require(params["name"] as? String),
                data: bytes, requestsPrompt: params["prompt"] as? Bool == true))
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
        _ = try await fixture.manager.uploadCall(method: status, params: [:], payload: nil)
        #expect(fixture.manager.reachabilitySnapshot.state == .answered)
        let firstAnswer = try #require(fixture.manager.reachabilitySnapshot.lastAnswer)

        _ = try await fixture.manager.uploadCall(method: FedOperation.uploadBegin.rawValue, params: [:], payload: nil)
        #expect(try #require(fixture.manager.reachabilitySnapshot.lastAnswer) > firstAnswer)

        let refusal = Data(#"{"code":"scripted","message":"scripted refusal"}"#.utf8)
        await fixture.peer.answerNext(refusal)
        await #expect(throws: (any Error).self) {
            _ = try await fixture.manager.uploadCall(method: status, params: [:], payload: nil)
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
        #expect(AttachmentUploadPlan.digestHex(of: sums) == "c38afd0a9c7cc7ce1d1cffda3d129ba16a272cbcb51676c457d9509f0554ba7f")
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
        let uploader = ChatUpload(client: try #require(ModuleRoutedClient.sessionSender(over: fixture.manager)))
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
            if let refusal = (try JSONSerialization.jsonObject(with: reply) as? [String: Any])?["code"] as? String {
                await #expect(throws: ChatUploadRefusal(code: refusal)) {
                    _ = try await uploader.request(op, params: params, payload: payload)
                }
            } else {
                let result = try await uploader.request(op, params: params, payload: payload)
                #expect(NSDictionary(dictionary: result) == NSDictionary(dictionary: try #require(
                    (JSONSerialization.jsonObject(with: reply) as? [String: Any])?["result"] as? [String: Any])))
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
        _ = try await uploader.request(.uploadBegin, params: ["session": "ses_head", "harness": "opencode", "name": "photo.jpg", "mime": "image/jpeg", "size": 1, "sha256": String(repeating: "a", count: 64)])
        let head = try #require(await fixture.peer.calls.last)
        let fields = try #require(JSONSerialization.jsonObject(with: head.params) as? [String: Any])
        #expect(Set(fields.keys) == ["session", "harness", "name", "mime", "size", "sha256"])
        #expect(fields["session"] as? String == "ses_head")
        #expect(fields["harness"] as? String == "opencode")
    }

    @Test func eachRefusalBranchesOnCodeAndNeverMessage() async throws {
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.session.disconnect() } }
        let uploader = ChatUpload(client: fixture.manager)
        // Additional refusal codes from thalamus's handler fixtures at 1dae41f2,
        // crates/thalamus-harness-module/tests/fixtures/phone-upload-v1.
        // These cases are constructed here, not taken from phone recordings.
        for code in ["upload_too_large", "disk_floor", "upload_unknown", "upload_expired", "offset_gap",
                     "chunk_mismatch", "checksum_mismatch", "destination_unsafe", "session_on_other_machine",
                     "upload_not_yours", "session_unknown", "future_refusal"] {
            await fixture.peer.answerNext(try JSONSerialization.data(withJSONObject: [
                "code": code, "message": "upload_unknown checksum_mismatch misleading prose",
            ]))
            await #expect(throws: ChatUploadRefusal(code: code)) {
                _ = try await uploader.request(.uploadStatus, params: ["upload_id": "refused"])
            }
        }
    }

    @MainActor
    @Test(arguments: ["checked", "legacy", "expired", "different computer"])
    func aBlockedProjectFolderHoldsTheFileWithoutRetrying(_ scenario: String) async throws {
        typealias Samples = NotPermittedUploadSamples
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.manager.disconnect() } }
        let client = try #require(ModuleRoutedClient.sessionSender(over: fixture.manager))
        let uploads = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let sent = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let disk = OutboxPersistence(directory: root.appendingPathComponent("Outbox"))
        let now = Date(timeIntervalSince1970: 1_767_225_600)
        let clock = OutboxTestClock()
        clock.now = now
        let sender = UploadFixtureSender(upload: .init(client: client, store: uploads, sentStore: sent, now: { now }))
        let outbox = MessageOutbox(uploadStore: uploads, now: { clock.now })
        defer { outbox.stop() }
        await outbox.start(persistence: disk, computerName: { _ in "Desk" }, store: sent) { _, _ in sender }

        let begin = try Samples.request(Samples.begin)
        let file = MessageAttachment(mime: try #require(begin.params["mime"] as? String),
                                     filename: try #require(begin.params["name"] as? String),
                                     data: Data(repeating: 0x61, count: try #require(begin.params["size"] as? Int)))
        let session = try #require(begin.params["session"] as? String)
        var record = SentMessage(text: "Screen recording")
        record.attachments = [SentAttachment(file)]
        await sent.append(record, forSession: session)
        let legacy = Samples.root.deletingLastPathComponent().appendingPathComponent("phone-uploads-not-permitted-v1")
        let beginReply = try Samples.reply(Samples.begin, in: scenario == "legacy" ? legacy : Samples.root)
        await fixture.peer.answerNext(beginReply, for: .uploadBegin)
        await fixture.peer.answerNext(try Samples.reply(Samples.denied), for: .uploadFinish)
        outbox.enqueue(record: record, session: session, computer: client.computerID,
                       attachments: [file], sender: sender, store: sent, route: .occipital)
        let recordID = record.id
        try #require(await UploadFixtureWaits().eventually { outbox.visibleProblem(for: recordID) != nil })
        let standing = try #require(outbox.standing(for: recordID))
        let problem = try #require(standing.problem)
        #expect(problem.kind == .refused)
        #expect(problem.explanation == Samples.explanation)
        #expect(problem.detail == "destination_unsafe")
        #expect(standing.provablyUnsent)
        await outbox.flushPersistenceForTesting()
        let held = try #require(await disk.loadAll().first)
        #expect(held.message.phase == .held)
        #expect(held.attachments?.first?.data == file.data)

        outbox.retryAllNow()
        #expect(outbox.routeNeeds.first?.waiting == false)
        let stopped = await fixture.peer.calls
        try #require(stopped.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish"])
        #expect(stopped[1].payload == file.data)

        if scenario == "expired" { clock.now.addTimeInterval(24 * 60 * 60) }
        if scenario == "different computer" { outbox.conversation(session, runsOn: "another computer") }
        let actions = try Self.actions(outbox, recordID: recordID)
        guard scenario == "checked" else {
            #expect(actions == [.edit, .delete])
            outbox.sendAgain(recordID: recordID)
            #expect(outbox.holds(recordID: recordID))
            #expect(await fixture.peer.calls.count == stopped.count)
            return
        }
        #expect(actions == [.sendAgain, .edit, .delete])

        await fixture.peer.answerNext(try Samples.reply(Samples.denied), for: .uploadFinish)
        outbox.sendAgain(recordID: recordID)
        try #require(await UploadFixtureWaits().eventually { outbox.visibleProblem(for: recordID)?.kind == .refused })
        #expect(outbox.visibleProblem(for: recordID)?.explanation == Samples.explanation)
        #expect(try Self.actions(outbox, recordID: recordID) == [.sendAgain, .edit, .delete])

        await fixture.peer.answerNext(try Samples.reply(Samples.allowed), for: .uploadFinish)
        outbox.sendAgain(recordID: recordID)
        try #require(await UploadFixtureWaits().eventually {
            await sent.messages(forSession: session).first?.deliveredAt != nil
        })
        let calls = await fixture.peer.calls
        try #require(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish", "upload.finish", "upload.finish", "session.enqueue_user_message"])
        #expect(calls.dropFirst(2).allSatisfy { $0.payload.isEmpty })
        for (index, sample) in [(0, Samples.begin), (2, Samples.denied), (3, Samples.denied), (4, Samples.allowed)] {
            let request = try Samples.request(sample)
            var expected = request.params
            if index == 0 {
                // The recording omits chunk bytes, so the synthetic file has its own digest.
                expected["sha256"] = file.sha256
                expected["harness"] = "broca"
            }
            let params = try #require(JSONSerialization.jsonObject(with: calls[index].params) as? [String: Any])
            #expect(calls[index].method == request.method)
            #expect(NSDictionary(dictionary: params) == NSDictionary(dictionary: expected))
        }
        let enqueue = try #require(JSONSerialization.jsonObject(with: calls[5].params) as? [String: Any])
        #expect(enqueue["text"] as? String == "Screen recording\n\nUploaded file: /path/to/project/.cortexkit/uploads/2026-01-01/recording.mov")
        #expect(enqueue["clientMessageId"] as? String == recordID)
    }

    @MainActor private static func actions(_ outbox: MessageOutbox, recordID: String) throws -> [SendProblemCard.ActionKind] {
        let problem = try #require(outbox.visibleProblem(for: recordID))
        return SendProblemCard.ActionKind.offered(for: problem.kind,
            sendingAgainAllowed: outbox.allowsSendingAgain(recordID: recordID), canRetryPlacement: problem.placementRetry != nil)
    }

    @MainActor @Test func anUnknownProjectFolderWaitsButAChangedFolderStopsFinishing() async throws {
        typealias Samples = CheckedFolderUploadSamples
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.manager.disconnect() } }
        let client = try #require(ModuleRoutedClient.sessionSender(over: fixture.manager))
        let (session, file) = try Samples.attachment("01-begin")
        let uploads = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let sent = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let now = Date(timeIntervalSince1970: 1_767_225_600)
        let clock = OutboxTestClock()
        clock.now = now
        let sleeper = HeldSleep()
        let outbox = MessageOutbox(uploadStore: uploads, sleep: { await sleeper.sleep($0) }, now: { clock.now })
        defer { outbox.stop() }
        let sender = UploadFixtureSender(upload: .init(client: client, store: uploads, sentStore: sent, now: { now }), session: session)
        var record = SentMessage(text: "Notes")
        record.attachments = [SentAttachment(file)]
        await sent.append(record, forSession: session)
        await fixture.peer.answerNext(try Samples.reply("01-begin"), for: .uploadBegin)
        await fixture.peer.answerNext(try Samples.reply("02-finish-folder-unknown"), for: .uploadFinish)
        outbox.enqueue(record: record, session: session, computer: client.computerID,
            attachments: [file], sender: sender, store: sent, route: .occipital)
        let cadence = outbox.retryInterval
        try #require(await UploadFixtureWaits().eventually { await sleeper.waiting(for: cadence) == 1 })
        clock.now.addTimeInterval(SendProblem.alertDelay)
        let waiting = try #require(outbox.visibleProblem(for: record.id))
        #expect(waiting.kind == .waiting)
        #expect(waiting.explanation == "A service on the computer is starting or busy. The message sends when it's ready.")
        #expect(try Self.actions(outbox, recordID: record.id) == [.tryNow, .delete])

        await fixture.peer.answerNext(try Samples.reply("03-finish-folder-changed"), for: .uploadFinish)
        await sleeper.end(cadence)
        try #require(await UploadFixtureWaits().eventually { outbox.visibleProblem(for: record.id)?.kind == .refused })
        let refusal = try #require(outbox.visibleProblem(for: record.id))
        #expect(refusal.kind == .refused && refusal.detail == "destination_unsafe")
        #expect(refusal.explanation == Samples.changed)
        #expect(outbox.standing(for: record.id)?.provablyUnsent == true)
        #expect(try Self.actions(outbox, recordID: record.id) == [.edit, .delete])
        outbox.retryAllNow()
        outbox.sendAgain(recordID: record.id)
        #expect(outbox.holds(recordID: record.id))
        let calls = await fixture.peer.calls
        try #require(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish", "upload.status", "upload.finish"])
        for (index, sample) in [(0, "01-begin"), (2, "02-finish-folder-unknown"), (4, "03-finish-folder-changed")] {
            try Self.expectUploadCall(calls[index], sample, directory: Samples.root, attachment: file)
        }
    }

    @MainActor @Test(arguments: ["changed", "permission", "different harness", "expired prompt", "other cause", "allowed"])
    func aRefusedPromptPlacementNeverStartsAnotherUpload(_ scenario: String) async throws {
        typealias Samples = CheckedFolderUploadSamples
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.manager.disconnect() } }
        let client = try #require(ModuleRoutedClient.sessionSender(over: fixture.manager))
        let (session, file) = try Samples.attachment("04-begin-prompt")
        let uploads = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let sent = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let now = Date(timeIntervalSince1970: 1_767_225_600)
        let send = PromptUploadSend(client: client, store: uploads, photoStore: .init(directory: root.appendingPathComponent("Photos")),
            sentStore: sent, now: { now })
        let sender = UploadFixtureSender(upload: send, session: session)
        let outbox = MessageOutbox(uploadStore: uploads, now: { now })
        defer { outbox.stop() }
        let allowed = try Samples.reply("07-place")
        let placement = switch scenario {
        case "changed": try Samples.reply("06-place-folder-changed")
        case "other cause": Data(#"{"code":"destination_unsafe","detail":{"cause":"outside_project"},"message":"not_permitted"}"#.utf8)
        case "allowed": allowed
        default: try NotPermittedUploadSamples.reply(NotPermittedUploadSamples.denied)
        }
        let finish: Data
        if scenario == "expired prompt" {
            let body = try Samples.reply("05-finish-prompt")
            let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            var result = try #require(object["result"] as? [String: Any])
            result["expires_at"] = 1_767_225_600_000
            finish = try JSONSerialization.data(withJSONObject: ["result": result])
        } else {
            finish = try Samples.reply("05-finish-prompt")
        }
        await fixture.peer.answerNext(try Samples.reply("04-begin-prompt"), for: .uploadBegin)
        await fixture.peer.answerNext(finish, for: .uploadFinish)
        await fixture.peer.answerNext(Data(#"{"code":"media_unsupported","message":"unsupported media"}"#.utf8), for: .sessionEnqueueUserMessage)
        await fixture.peer.answerNext(placement, for: .uploadPlace)
        var record = SentMessage(text: "Screenshot")
        record.attachments = [SentAttachment(file)]
        await sent.append(record, forSession: session)
        outbox.enqueue(record: record, session: session, computer: client.computerID,
            attachments: [file], sender: sender, store: sent, route: .occipital)
        let initialCalls = ["upload.begin", "upload.chunk", "upload.finish", "session.enqueue_user_message", "upload.place"]
        if scenario != "allowed" {
            try #require(await UploadFixtureWaits().eventually { outbox.visibleProblem(for: record.id)?.kind == .refused })
            let problem = try #require(outbox.visibleProblem(for: record.id))
            #expect(problem.detail == "destination_unsafe")
            let line = switch scenario {
            case "changed": Samples.changed
            case "other cause": "The computer cannot safely save this file."
            default: NotPermittedUploadSamples.explanation.replacingOccurrences(of: "Desk", with: "The computer")
            }
            #expect(problem.explanation == line)
            #expect(outbox.standing(for: record.id)?.provablyUnsent == true)
            outbox.retryAllNow()
            #expect(await fixture.peer.calls.map(\.method) == initialCalls)
            if scenario == "permission" || scenario == "different harness" {
                #expect(try Self.actions(outbox, recordID: record.id) == [.sendAgain, .edit, .delete])
                if scenario == "different harness" {
                    let other = UploadFixtureSender(upload: send, session: session, harness: "opencode2")
                    outbox.register(sender: other, session: session, computer: client.computerID, route: .occipital)
                }
                await fixture.peer.answerNext(allowed, for: .uploadPlace)
            } else {
                #expect(try Self.actions(outbox, recordID: record.id) == [.edit, .delete])
            }
            outbox.sendAgain(recordID: record.id)
        }
        let succeeds = scenario == "allowed" || scenario == "permission"
        if succeeds {
            try #require(await UploadFixtureWaits().eventually { await sent.messages(forSession: session).first?.deliveredAt != nil })
        } else {
            try #require(await UploadFixtureWaits().eventually { outbox.visibleProblem(for: record.id)?.kind == .refused })
            #expect(try Self.actions(outbox, recordID: record.id) == [.edit, .delete])
        }
        let calls = await fixture.peer.calls
        let extra = scenario == "permission" ? ["upload.place", "session.enqueue_user_message"]
            : succeeds ? ["session.enqueue_user_message"] : []
        try #require(calls.map(\.method) == initialCalls + extra)
        for (index, sample) in [(0, "04-begin-prompt"), (2, "05-finish-prompt"), (4, scenario == "allowed" ? "07-place" : "06-place-folder-changed")] {
            try Self.expectUploadCall(calls[index], sample, directory: Samples.root, attachment: file)
        }
        if scenario == "permission" {
            try Self.expectUploadCall(calls[5], "07-place", directory: Samples.root, attachment: file)
            #expect(calls[5].payload.isEmpty)
        }
        if succeeds {
            let enqueue = try #require(JSONSerialization.jsonObject(with: calls[calls.count - 1].params) as? [String: Any])
            #expect(enqueue["text"] as? String == "Screenshot\n\nUploaded file: /path/to/project/.cortexkit/uploads/2026-01-01/shot.png")
        }
    }

    @Test(arguments: ["model-runner", "opencode2"])
    func quickSessionUploadAcceptsTheAddedMembers(_ runner: String) async throws {
        let directory = UploadSamples.root.deletingLastPathComponent().appendingPathComponent("phone-reader-quick-session-v3")
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.manager.disconnect() } }
        let client = try #require(ModuleRoutedClient.sessionSender(over: fixture.manager))
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let begin = "\(runner)-06-upload-begin", chunk = "\(runner)-07-upload-chunk", finish = "\(runner)-08-upload-finish"
        let (session, attachment) = try CheckedFolderUploadSamples.attachment(begin, in: directory)
        let harness = runner == "model-runner" ? "broca" : "opencode2"
        for (name, operation) in [(begin, FedOperation.uploadBegin), (chunk, .uploadChunk), (finish, .uploadFinish)] {
            await fixture.peer.answerNext(try NotPermittedUploadSamples.reply(name, in: directory), for: operation)
        }
        let uploader = ChatUpload(client: client, store: .init(root: root), now: { Date(timeIntervalSince1970: 1_797_282_400) })
        let entry = try await uploader.prepare(attachment, session: session, harness: harness, messageID: "quick", index: 0, prompt: true)
        #expect(entry.placementChecksFolder == true)
        #expect(entry.attachmentID == "00000000000000000000000000000001")
        #expect(entry.expiresAt == Date(timeIntervalSince1970: 1_797_368_800))
        let calls = await fixture.peer.calls
        try #require(calls.count == 3)
        for (index, sample) in [begin, chunk, finish].enumerated() {
            try Self.expectUploadCall(calls[index], sample, directory: directory, attachment: attachment, harness: harness)
        }
    }

    private static func expectUploadCall(
        _ call: UploadWirePeer.Call, _ sample: String, directory: URL, attachment: MessageAttachment, harness: String = "broca"
    ) throws {
        let request = try NotPermittedUploadSamples.request(sample, in: directory)
        var params = request.params
        if request.method == "upload.begin" {
            params["harness"] = harness
            // The recordings omit file bytes, so compare against the digest of the bytes this test supplies.
            params["sha256"] = attachment.sha256
        }
        let actual = try #require(JSONSerialization.jsonObject(with: call.params) as? [String: Any])
        #expect(call.method == request.method)
        #expect(NSDictionary(dictionary: actual) == NSDictionary(dictionary: params))
    }

    @Test func placingAnUploadUsesTheFolderPermissionLineOnlyForTheMatchingCause() async throws {
        let permissionReply = try NotPermittedUploadSamples.reply(NotPermittedUploadSamples.denied)
        let otherCause = Data(#"{"code":"destination_unsafe","detail":{"cause":"outside_project"},"message":"not_permitted"}"#.utf8)
        let upload = ChatUploadStore.Entry(id: "recording", expiresAt: .distantFuture)
        for (body, explanation) in [(permissionReply, NotPermittedUploadSamples.explanation),
                                    (otherCause, "Desk cannot safely save this file.")] {
            let uploader = ChatUpload(client: RawUploadReply(body: body))
            do {
                _ = try await uploader.place(upload, key: "recording")
                Issue.record("Expected placement to be refused")
            } catch {
                let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date(), computerName: "Desk")
                #expect(problem.kind == .refused)
                #expect(problem.explanation == explanation)
                #expect(problem.detail == "destination_unsafe")
            }
        }
    }

    @Test func liveSenderUsesOnlyOccipitalUploads() async throws {
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.session.disconnect() } }
        let attachment = MessageAttachment(mime: "application/x-unknown", filename: "binary.dat", data: Data([0, 1, 255]))
        let routed = try #require(LiveAlfonChatSender(client: fixture.manager, session: "ses_head")
            .routed(to: .occipital, harness: "opencode"))
        #expect(try await routed.send("uploaded", [attachment], clientMessageID: UUID().uuidString) == .delivered)
        let occipital = await fixture.peer.calls
        #expect(occipital.filter { $0.method.hasPrefix("attachment.") }.isEmpty)
        #expect(occipital.filter { $0.method.hasPrefix("upload.") }.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish"])
        let sent = try #require(occipital.last)
        let params = try #require(JSONSerialization.jsonObject(with: sent.params) as? [String: Any])
        #expect(params["parts"] == nil)
        #expect(params["text"] as? String == "uploaded\n\nUploaded file: /project/.cortexkit/uploads/binary.dat")
        #expect(params["harness"] as? String == "opencode")
        #expect(await fixture.peer.verifiedDigest)
    }

    /// The photos of an answer, over a real session: raw bytes behind the JSON
    /// where the computer's catalog and the session both allow it, and base64
    /// where either doesn't.
    @Test(arguments: ["raw", "no payload declared", "no framed calls"])
    func anAnswersPhotoTravelsInTheFormTheComputerTakes(_ scenario: String) async throws {
        let raw = scenario == "raw"
        let features: Set<String> = scenario == "no framed calls"
            ? ["mgmt-v1", "effects-v1"] : ["mgmt-v1", "effects-v1", "framed-calls-v1"]
        let fixture = try await UploadWireFixture.connected(
            features: features, attachmentLimit: scenario == "no payload declared" ? nil : 1_048_576)
        defer { Task { await fixture.manager.disconnect() } }
        let data = Data((0..<(raw ? 5_000_000 : 3_000)).map { UInt8($0 % 251) })
        _ = try await AskPhotos.upload(
            [MessageAttachment(mime: "image/jpeg", filename: "photo.jpg", data: data)], client: fixture.manager)

        let calls = await fixture.peer.calls
        #expect(calls.allSatisfy { $0.module == "prefrontal" })
        let begin = try #require(calls.first { $0.method == "attachment.begin" })
        let asked = try #require(JSONSerialization.jsonObject(with: begin.params) as? [String: Any])
        #expect(asked["max_chunk_bytes"] as? Int == (raw ? 1_048_576 : nil))
        let pieces = calls.filter { $0.method == "attachment.append" }
        #expect(pieces.count == (raw ? 5 : 3))
        for piece in pieces {
            let params = try #require(JSONSerialization.jsonObject(with: piece.params) as? [String: Any])
            #expect(params["attachment_id"] as? String == "legacy")
            #expect((params["bytes_b64"] == nil) == raw)
            #expect(piece.payload.isEmpty == !raw)
        }
        let arrived = await fixture.peer.attachmentPieces.sorted { $0.key < $1.key }.reduce(into: Data()) { $0.append($1.value) }
        #expect(arrived == data)
    }

    @Test func limitsAreLiveAndUnavailableFramingSendsNothing() async throws {
        for features: Set<String> in [["mgmt-v1", "effects-v1"], ["mgmt-v1", "effects-v1", "framed-calls-v1"]] {
            let fixture = try await UploadWireFixture.connected(limit: features.contains("framed-calls-v1") ? 31 : 4096, features: features)
            if features.contains("framed-calls-v1") {
                #expect(try await fixture.manager.uploadPayloadLimit() == 31)
            } else {
                await #expect(throws: (any Error).self) { _ = try await fixture.manager.uploadPayloadLimit() }
                await #expect(throws: (any Error).self) {
                    _ = try await fixture.manager.uploadCall(method: "upload.begin", params: ["session": "ses"], payload: nil)
                }
                #expect(await fixture.peer.calls.isEmpty)
            }
            await fixture.session.disconnect()
        }
        #expect(ModuleRoutedClient.sessionReadOperations.isDisjoint(with: ModuleRoutedClient.uploadOperations))
    }

    @Test func relaunchResumesDurablePrefixAndReReadsTheSmallerLimit() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = UploadDriverHost()
        let file = MessageAttachment(mime: "application/octet-stream", filename: "resume.bin", data: Data(repeating: 7, count: 6 * 1_048_576 + 27))
        let firstStore = ChatUploadStore(root: root)
        let first = ChatUpload(client: client, store: firstStore)
        await #expect(throws: (any Error).self) { _ = try await first.upload(file, session: "ses", harness: "opencode", messageID: "same", index: 0) }
        #expect(await client.begins == 1)
        #expect(await client.prefix > 0)
        await client.reconnect(limit: 262_144)
        let second = ChatUpload(client: client, store: ChatUploadStore(root: root))
        let path = try await second.upload(file, session: "ses", harness: "opencode", messageID: "same", index: 0)
        let resumedMethods = await client.resumedMethods
        #expect(resumedMethods.first == "upload.status")
        #expect(Array(resumedMethods.suffix(2)) == ["upload.chunk", "upload.finish"])
        #expect(path == "/project/.cortexkit/uploads/resume.bin")
        #expect(await client.begins == 1)
        #expect(await client.largestAfterReconnect <= 262_144)
        #expect(await client.maximumConcurrent == 1)
        #expect(await client.bytes == file.data)
        #expect(await client.digest == AttachmentUploadPlan.digestHex(of: file.data))
        #expect(try await second.upload(file, session: "ses", harness: "opencode", messageID: "same", index: 0) == path)
        #expect(await client.finishes == 1)
        #expect(await client.begins == 1)
        let later = ChatUpload(client: client, store: ChatUploadStore(root: root), now: { Date().addingTimeInterval(25 * 60 * 60) })
        _ = try await later.upload(file, session: "ses", harness: "opencode", messageID: "same", index: 0)
        #expect(await client.begins == 1)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func aRecoveredChunkReplyContinuesWithoutReadingUploadStatus() async throws {
        try await verifyLostChunkReply(recoveryStatus: .recorded, retryTitle: nil, resumedOffset: 4)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func anExpiredChunkReplyResumesOnTheNextOutboxAttempt() async throws {
        try await verifyLostChunkReply(recoveryStatus: .expired, retryTitle: "Upload interrupted", resumedOffset: 4)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func aChunkProvedNotExecutedRetriesTheSameOffset() async throws {
        try await verifyLostChunkReply(recoveryStatus: .notFound, retryTitle: "The computer isn't ready", resumedOffset: 0)
    }

    @MainActor
    private func verifyLostChunkReply(recoveryStatus: UploadRecoveryStatus, retryTitle: String?, resumedOffset: Int) async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        let fixture = try await UploadWireFixture.connected(limit: 4, defaultDeadlineMs: 100, log: log)
        defer { Task { await fixture.manager.disconnect() } }
        let client = try #require(ModuleRoutedClient.sessionSender(over: fixture.manager))
        let store = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let sentStore = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let sender = UploadFixtureSender(upload: PromptUploadSend(client: client, store: store, sentStore: sentStore))
        let clock = OutboxTestClock()
        let outbox = MessageOutbox(uploadStore: store, now: { clock.now })
        defer { outbox.stop() }
        let attachment = MessageAttachment(mime: "application/octet-stream", filename: "clip.bin", data: Data(0..<8))
        let upload = SentMessage(text: "Upload")
        let text = SentMessage(text: "After the upload")
        var interruption: OutboxStanding?
        outbox.observe(session: "s", owner: outbox) { [weak outbox] event in
            // Queuing the text wakes the worker, so capture the upload's retry card before the next attempt.
            guard event == .failed(.waiting), interruption == nil else { return }
            clock.now.addTimeInterval(SendProblem.alertDelay + 1)
            interruption = outbox?.standing(for: upload.id)
        }
        let chunkReceived = await fixture.peer.dropNextReply(for: "upload.chunk", recoveryStatus: recoveryStatus)
        outbox.enqueue(record: upload, session: "s", computer: client.computerID, attachments: [attachment],
                       sender: sender, store: sentStore, route: .occipital)
        var chunks = chunkReceived.makeAsyncIterator()
        try #require(await chunks.next() != nil)
        outbox.enqueue(record: text, session: "s", computer: client.computerID, attachments: [],
                       sender: sender, store: sentStore, route: .occipital)
        try #require(await fixture.peer.calls.map(\.method) == ["upload.begin", "upload.chunk"])

        fixture.clock.advance(byMilliseconds: 5_101)
        let waits = UploadFixtureWaits()
        try #require(await waits.eventually { outbox.hasAcceptance(recordID: upload.id) && outbox.hasAcceptance(recordID: text.id) })
        if let retryTitle {
            try #require(interruption?.problem?.title == retryTitle)
            #expect(interruption?.provablyUnsent == true)
        } else {
            #expect(interruption == nil)
        }
        let calls = await fixture.peer.calls
        let chunkCount = resumedOffset == 0 ? 2 : 1
        let expected = ["upload.begin", "upload.chunk"] + (retryTitle != nil ? ["upload.status"] : [])
            + Array(repeating: "upload.chunk", count: chunkCount)
            + ["upload.finish", "session.enqueue_user_message", "session.enqueue_user_message"]
        try #require(calls.map(\.method) == expected)
        #expect(calls.map(\.connection) == [1, 1] + Array(repeating: 2, count: expected.count - 2))
        let statusConnections = await fixture.peer.effectStatusConnections
        #expect(Set(statusConnections) == [2])
        let fields = try calls.map { try #require(JSONSerialization.jsonObject(with: $0.params) as? [String: Any]) }
        let id = try #require(fields[1]["upload_id"] as? String)
        #expect(fields[2..<(calls.count - 2)].allSatisfy { $0["upload_id"] as? String == id })
        let offsets = zip(calls, fields).filter { $0.0.method == "upload.chunk" }.map { $0.1["offset"] as? Int }
        #expect(offsets == (resumedOffset == 0 ? [0, 0, 4] : [0, 4]))
        #expect(fields[calls.count - 2]["clientMessageId"] as? String == upload.id)
        #expect(fields[calls.count - 1]["clientMessageId"] as? String == text.id)
        #expect(await fixture.peer.verifiedDigest)
        let rows = try await uploadWriteLog(log)
        #expect(rows.map(\.operation) == ["upload.begin", "upload.chunk"] + Array(repeating: "upload.chunk", count: chunkCount) + ["upload.finish"])
        let lostOutcome = switch recoveryStatus {
        case .recorded: "settled"
        case .expired, .bodyOmitted: "own-effect-unknown"
        case .notFound: "undispatched"
        }
        #expect(rows.map(\.outcome) == ["settled", lostOutcome] + Array(repeating: "settled", count: chunkCount + 1))
        #expect(rows.map(\.byteCount) == [0, 4] + Array(repeating: 4, count: chunkCount) + [0])
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func aLostTextEnqueueReplyIsDeliveredWithoutSendingAgain() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await UploadWireFixture.connected(defaultDeadlineMs: 100)
        defer { Task { await fixture.manager.disconnect() } }
        let sender = try #require(LiveAlfonChatSender(client: fixture.manager, session: "s")
            .routed(to: .occipital, harness: "broca"))
        let store = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let uploadStore = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let outbox = MessageOutbox(uploadStore: uploadStore)
        defer { outbox.stop() }
        let events = OutboxEventLog()
        outbox.observe(session: "s", owner: events) { events.events.append($0) }
        let text = SentMessage(text: "Just text")
        await store.append(text, forSession: "s")
        let dropped = await fixture.peer.dropNextReply(for: "session.enqueue_user_message")
        outbox.enqueue(record: text, session: "s", computer: fixture.manager.computerID, attachments: [], sender: sender, store: store)
        var replies = dropped.makeAsyncIterator()
        try #require(await replies.next() != nil)
        fixture.clock.advance(byMilliseconds: 5_101)

        try #require(await UploadFixtureWaits().eventually {
            events.events.contains { event in
                if case let .delivered(id, _) = event { return id == text.id }
                return false
            }
        })
        #expect(await store.messages(forSession: "s").first?.deliveredAt != nil)
        #expect(outbox.visibleProblem(for: text.id) == nil)
        #expect(!events.events.contains(.failed(.uncertain)))
        let calls = await fixture.peer.calls
        #expect(calls.map(\.method) == ["session.enqueue_user_message"])
        #expect(calls.map(\.connection) == [1])
        #expect(await fixture.peer.effectStatusConnections == [2])
    }

    @MainActor
    @Test(.timeLimit(.minutes(1)))
    func aTextEnqueueProvedNotSentWaitsAndRetriesUnderTheSameID() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await UploadWireFixture.connected(defaultDeadlineMs: 100)
        defer { Task { await fixture.manager.disconnect() } }
        let sender = try #require(LiveAlfonChatSender(client: fixture.manager, session: "s")
            .routed(to: .occipital, harness: "broca"))
        let store = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let uploadStore = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let clock = OutboxTestClock()
        let sleep = HeldSleep()
        let retry: Duration = .seconds(17)
        let outbox = MessageOutbox(uploadStore: uploadStore,
                                   retryInterval: retry, sleep: { await sleep.sleep($0) }, now: { clock.now })
        defer { outbox.stop() }
        let text = SentMessage(text: "Just text")
        await store.append(text, forSession: "s")

        let dropped = await fixture.peer.dropNextReply(for: "session.enqueue_user_message", recoveryStatus: .notFound)
        outbox.enqueue(record: text, session: "s", computer: fixture.manager.computerID, attachments: [],
                       sender: sender, store: store, route: .occipital)
        var replies = dropped.makeAsyncIterator()
        try #require(await replies.next() != nil)
        fixture.clock.advance(byMilliseconds: 5_101)

        let waits = UploadFixtureWaits()
        try #require(await waits.eventually { await sleep.waiting(for: retry) == 1 })
        clock.now.addTimeInterval(SendProblem.alertDelay + 1)
        let standing = try #require(outbox.standing(for: text.id))
        #expect(standing.problem?.kind == .waiting)
        #expect(standing.problem?.title == "The computer isn't ready")
        #expect(standing.provablyUnsent)
        let beforeRetry = await fixture.peer.calls.filter { $0.method == "session.enqueue_user_message" }
        #expect(beforeRetry.count == 1)

        await sleep.end(retry)
        try #require(await waits.eventually { await store.messages(forSession: "s").first?.deliveredAt != nil })
        #expect(outbox.visibleProblem(for: text.id) == nil)
        let enqueues = await fixture.peer.calls.filter { $0.method == "session.enqueue_user_message" }
        #expect(enqueues.map(\.connection) == [1, 2])
        let ids = try enqueues.map { call in
            let params = try #require(JSONSerialization.jsonObject(with: call.params) as? [String: Any])
            return try #require(params["clientMessageId"] as? String)
        }
        #expect(ids == Array(repeating: text.id, count: 2))
    }

    @Test(.timeLimit(.minutes(1))) func aRecordedButOmittedReplyStillFencesLaterUploadWrites() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        let fixture = try await UploadWireFixture.connected(limit: 4, defaultDeadlineMs: 100, log: log)
        defer { Task { await fixture.manager.disconnect() } }
        let uploader = ChatUpload(client: fixture.manager)
        let bytes = Data(0..<8)
        let begun = try await uploader.begin(session: "s", harness: "broca", name: "clip.bin",
            mime: "application/octet-stream", size: bytes.count, sha256: AttachmentUploadPlan.digestHex(of: bytes))
        let id = try #require(begun["upload_id"] as? String)
        let lost = await fixture.peer.dropNextReply(for: "upload.chunk", recoveryStatus: .bodyOmitted)
        let first = Task {
            try await fixture.manager.uploadCall(method: "upload.chunk", params: ["upload_id": id, "offset": 0], payload: bytes.prefix(4))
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

    @Test(.timeLimit(.minutes(1))) func anUploadGoesOnAfterAnEarlierChunkThatGotNoAnswer() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await UploadWireFixture.connected(limit: 4, defaultDeadlineMs: 100)
        defer { Task { await fixture.manager.disconnect() } }
        let client = try #require(ModuleRoutedClient.sessionSender(over: fixture.manager))
        let store = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let uploader = ChatUpload(client: client, store: store)
        let attachment = MessageAttachment(mime: "application/octet-stream", filename: "clip.bin", data: Data(0..<8))
        let reply = try await uploader.begin(session: "s", harness: "broca", name: attachment.filename,
            mime: attachment.mime, size: attachment.byteCount, sha256: attachment.sha256)
        let id = try #require(reply["upload_id"] as? String)
        let key = try uploader.key(attachment, session: "s", harness: "broca", messageID: "m", index: 0)
        try await store.save(.init(id: id, expiresAt: Date().addingTimeInterval(60)), key: key)
        let dropped = await fixture.peer.dropNextReply(for: "upload.chunk")
        // A different SDK caller abandoned its wait after the bytes were written.
        let earlier = Task {
            try await fixture.session.callManagement(target: FedManagementTarget(moduleID: "occipital"),
                method: "upload.chunk", params: FedJSONObject.snapshot(["upload_id": id, "offset": 0]), payload: Data(0..<4))
        }
        defer { earlier.cancel() }
        var chunks = dropped.makeAsyncIterator()
        try #require(await chunks.next() != nil)
        earlier.cancel()
        await #expect(throws: CancellationError.self) { _ = try await earlier.value }

        let waiting = Task {
            try await uploader.upload(attachment, session: "s", harness: "broca", messageID: "m", index: 0)
        }
        try #require(await UploadFixtureWaits().eventually { await fixture.peer.calls.count == 3 })
        #expect(await fixture.peer.calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.status"])
        #expect(await fixture.peer.calls.map(\.connection) == [1, 1, 1])

        fixture.clock.advance(byMilliseconds: 5_101)
        // The next chunk waits, or it comes back unsent as the connection is
        // replaced. Then the outbox tries again a little later, and the upload
        // goes on from where it was. A try that meets the replacement can fail
        // as well.
        var isDone = (try? await waiting.value) != nil
        for _ in 0..<100 where !isDone {
            isDone = (try? await uploader.upload(attachment, session: "s", harness: "broca", messageID: "m", index: 0)) != nil
            if !isDone { try await Task.sleep(for: .milliseconds(20)) }
        }
        #expect(isDone)
        let later = await fixture.peer.calls.dropFirst(3)
        #expect(!later.isEmpty && later.allSatisfy { $0.connection > 1 }, "\(later.map(\.connection))")
        #expect(await fixture.peer.verifiedDigest)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func aPollDuringTheReplacementDialDoesNotCancelUploadRecovery() async throws {
        let dialGate = HeldSleep()
        let hold: Duration = .seconds(17)
        let fixture = try await UploadWireFixture.connected(limit: 4, defaultDeadlineMs: 100, beforeDial: { connection in
            if connection == 2 { await dialGate.sleep(hold) }
        })
        defer { Task { await fixture.manager.disconnect() } }
        let uploader = ChatUpload(client: fixture.manager)
        let bytes = Data(0..<4)
        let begin = try await uploader.begin(session: "s", harness: "broca", name: "clip.bin",
            mime: "application/octet-stream", size: bytes.count, sha256: AttachmentUploadPlan.digestHex(of: bytes))
        let id = try #require(begin["upload_id"] as? String)
        let dropped = await fixture.peer.dropNextReply(for: "upload.chunk")
        let write = Task {
            try await fixture.manager.uploadCall(method: "upload.chunk", params: ["upload_id": id, "offset": 0], payload: bytes)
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
        let readyCount = Mutex(0)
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
        let uploader = ChatUpload(client: fixture.manager)
        let bytes = Data(0..<4)
        let begin = try await uploader.begin(session: "s", harness: "broca", name: "clip.bin",
            mime: "application/octet-stream", size: bytes.count, sha256: AttachmentUploadPlan.digestHex(of: bytes))
        let id = try #require(begin["upload_id"] as? String)
        let dropped = await fixture.peer.dropNextReply(for: "upload.chunk")
        let write = Task {
            try await fixture.manager.uploadCall(method: "upload.chunk", params: ["upload_id": id, "offset": 0], payload: bytes)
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

    @Test(arguments: [UploadWriteInterruption.fencedLocally, .ownEffectUnknown])
    func interruptedUploadShowsTheRetryCardWithoutMarkingTheMessageUncertain(_ interruption: UploadWriteInterruption) {
        let error = UndispatchedCallError(interruption)
        let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date(), computerName: "fixture")
        #expect(SendFailureDisposition(error) == .notEnqueued)
        #expect(problem.kind == .waiting)
        #expect(problem.title == "Upload interrupted")
        #expect(problem.explanation == "Part of an attachment didn't arrive. Your phone sends it again.")
        #expect(problem.detail == "It is not known whether this change was applied.")
    }

    @Test(.timeLimit(.minutes(1))) func cancellingAChatRouteLeavesTheDispatchedChunkToSettle() async throws {
        let fixture = try await UploadWireFixture.connected(limit: 4)
        defer { Task { await fixture.manager.disconnect() } }
        let uploader = ChatUpload(client: fixture.manager)
        let bytes = Data(0..<8)
        let reply = try await uploader.begin(session: "s", harness: "broca", name: "clip.bin",
            mime: "application/octet-stream", size: bytes.count, sha256: AttachmentUploadPlan.digestHex(of: bytes))
        let id = try #require(reply["upload_id"] as? String)
        let lifetime = SessionRouteLifetime()
        let gate = SessionRouteClient(base: fixture.manager, lifetime: lifetime, computerID: "upload-test")
        let held = await fixture.peer.dropNextReply(for: "upload.chunk", holdingReply: true)
        let first = Task { try await gate.uploadCall(method: "upload.chunk", params: ["upload_id": id, "offset": 0], payload: bytes.prefix(4)) }
        var chunks = held.makeAsyncIterator()
        try #require(await chunks.next() != nil)
        lifetime.invalidate()
        first.cancel()
        await Task.yield()
        try await fixture.peer.releaseHeldReply()
        await #expect(throws: CancellationError.self) { _ = try await first.value }

        _ = try await uploader.request(.uploadChunk, params: ["upload_id": id, "offset": 4], payload: bytes.suffix(4))
        #expect(await fixture.peer.calls.map(\.connection) == [1, 1, 1])
        #expect(await fixture.peer.bytes == bytes)
    }

    @Test(.timeLimit(.minutes(1))) func aRecoveredBeginReplySuppliesTheIDWithoutReadingUploadStatus() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await UploadWireFixture.connected(defaultDeadlineMs: 100)
        defer { Task { await fixture.manager.disconnect() } }
        let uploader = ChatUpload(client: fixture.manager, store: ChatUploadStore(root: root))
        let file = MessageAttachment(mime: "application/octet-stream", filename: "clip.bin", data: Data(0..<8))
        let dropped = await fixture.peer.dropNextReply(for: "upload.begin")
        let transfer = Task { try await uploader.upload(file, session: "s", harness: "broca", messageID: "m", index: 0) }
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
        let uploader = ChatUpload(client: fixture.manager, store: ChatUploadStore(root: root))
        let file = MessageAttachment(mime: "application/octet-stream", filename: "clip.bin", data: Data(0..<8))
        let droppedBegin = await fixture.peer.dropNextReply(for: "upload.begin")
        let transfer = Task { try await uploader.upload(file, session: "s", harness: "broca", messageID: "m", index: 0) }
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

    @Test func healthyFifteenMiBUploadFixtureTiming() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.manager.disconnect() } }
        let client = try #require(ModuleRoutedClient.sessionSender(over: fixture.manager))
        let upload = ChatUpload(client: client, store: ChatUploadStore(root: root))
        let bytes = Data(repeating: 7, count: 15 * 1_048_576)
        let url = root.appendingPathComponent("clip.mp4")
        try bytes.write(to: url)
        let file = MessageAttachment(mime: "video/mp4", filename: "clip.mp4", file: ChatAttachmentFile(
            url: url, byteCount: bytes.count, sha256: AttachmentUploadPlan.digestHex(of: bytes)))
        let start = ContinuousClock.now
        _ = try await upload.upload(file, session: "s", harness: "broca", messageID: "fixture", index: 0)
        print("15 MiB upload fixture: \(ContinuousClock.now - start)")
        #expect(await fixture.peer.verifiedDigest)
    }

    @Test func movedRouteNeverDispatchesAndDropsLateRawReply() async throws {
        let client = UploadDriverHost()
        let lifetime = SessionRouteLifetime()
        let gate = SessionRouteClient(base: client, lifetime: lifetime, computerID: "test")
        let call = Task { try await gate.uploadCall(method: "upload.chunk", params: ["offset": 0], payload: Data([1])) }
        while await client.chunkCalls == 0 { await Task.yield() }
        lifetime.invalidate()
        await #expect(throws: (any Error).self) { _ = try await call.value }
        let count = await client.chunkCalls
        await #expect(throws: (any Error).self) { _ = try await gate.uploadCall(method: "upload.chunk", params: ["offset": 1], payload: Data([2])) }
        #expect(await client.chunkCalls == count)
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

private struct RawUploadReply: ManagementClient {
    let body: Data
    func call(method: String, params: [String: any Sendable]) async throws -> Data { throw FedFailure.disconnected }
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        body
    }
}

private struct UploadFixtureSender: AlfonChatSender {
    let upload: PromptUploadSend
    var session = "s"
    var harness = "broca"
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        try await upload.send(session: session, harness: harness, text: text, attachments: attachments, messageID: clientMessageID)
    }
}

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
    let clears = Mutex(0)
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

/// A contiguous-prefix host that breaks the transfer after its first chunk.
private actor UploadDriverHost: ManagementClient {
    nonisolated let computerID: String? = "driver-host"
    var limit = 8_388_608
    var begins = 0
    var finishes = 0
    var prefix: Int { bytes.count }
    var bytes = Data()
    var digest = ""
    var failed = false
    var reconnected = false
    var concurrent = 0
    var maximumConcurrent = 0
    var largestAfterReconnect = 0
    var chunkCalls = 0
    private(set) var resumedMethods: [String] = []
    func reconnect(limit: Int) { self.limit = limit; reconnected = true }
    func uploadPayloadLimit() async throws -> Int { limit }
    func call(method: String, params: [String: any Sendable]) async throws -> Data { throw FedFailure.disconnected }
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)? = nil) async throws -> Data {
        guard dispatchAllowed?() ?? true else { throw UndispatchedCallError(SessionRoutePending()) }
        if reconnected { resumedMethods.append(method) }
        var result: [String: any Sendable]
        switch method {
        case "upload.begin":
            begins += 1; bytes = Data(); digest = params["sha256"] as? String ?? ""
            result = ["upload_id": "durable-id", "chunk_bytes": 1_048_576,
                      "expires_at": Date().addingTimeInterval(48 * 60 * 60).timeIntervalSince1970 * 1000]
        case "upload.status": result = ["committed": bytes.count]
        case "upload.chunk":
            chunkCalls += 1
            concurrent += 1; maximumConcurrent = max(maximumConcurrent, concurrent)
            defer { concurrent -= 1 }
            let offset = params["offset"] as? Int ?? 0
            let payload = payload ?? Data()
            if reconnected { largestAfterReconnect = max(largestAfterReconnect, payload.count) }
            if !reconnected, offset >= 1_048_576 { failed = true; throw FedFailure.disconnected }
            guard offset <= bytes.count else { throw ManagementCallError(message: "unrelated prose", code: "offset_gap") }
            if offset == bytes.count { bytes.append(payload) }
            try await Task.sleep(for: .milliseconds(2))
            result = ["committed": bytes.count]
        case "upload.finish":
            finishes += 1
            guard digest == AttachmentUploadPlan.digestHex(of: bytes) else { throw ChatUploadRefusal(code: "checksum_mismatch") }
            result = ["path": "/project/.cortexkit/uploads/resume.bin", "size": bytes.count]
        default: result = ["aborted": true]
        }
        return try JSONSerialization.data(withJSONObject: result)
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
    @Test func aPreparingProofNeverErasesKnownPriorDeliveryUncertainty() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = ChatUploadStore(root: root.appendingPathComponent("Journal"))
        let id = UUID().uuidString
        try await journal.preparing(computer: "c", session: "ses", message: id)
        let attachment = MessageAttachment(mime: "image/jpeg", filename: "photo.jpg", data: Data([1]))
        let disk = OutboxPersistence(directory: root.appendingPathComponent("Outbox"))
        // The preparing journal is still fresh, but an earlier enqueue is
        // outside the message resend window and could have arrived.
        let createdAt = Date().addingTimeInterval(-MessageOutbox.resendWindow)
        await disk.save(.init(recordID: id, session: "ses", text: "", createdAt: createdAt, attachments: [.init(filename: attachment.filename, mime: attachment.mime)], phase: .dispatching, problem: nil, mayHaveArrived: true, computer: "c", route: .occipital, lastAttemptRoute: .occipital), attachments: [attachment])
        let scripted = ScriptedSender([])
        let box = MessageOutbox(uploadStore: journal)
        defer { box.stop() }
        await box.start(persistence: disk) { _, _ in UploadRestoreSender(base: scripted) }
        #expect(box.standing(for: id)?.problem?.kind == .uncertain)
        #expect(await scripted.clientMessageIDs.isEmpty)
    }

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

    @Test func importedPhotoGoesThroughTheHeadRouteAndFilesLeaveAfterDelivery() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.session.disconnect() } }
        let registry = SessionRouteRegistry()
        let computer = try #require(fixture.manager.computerID)
        registry.publish(SessionRouteBinding(computer: 0, harness: "opencode", session: "ses_photo", route: .occipital), computerID: computer)
        let id = FedShareCodec.mintShareID()
        let photo = SharePhoto(file: id + "-0.jpg")
        try ShareFolder.writeDurably(Data([8, 4, 2]), to: photo.url(in: root))
        let item = ShareInboxItem(id: id, createdAt: Date(), target: .agent(agentId: "agent", session: "ses_photo", harness: "opencode", computer: computer), text: "", state: .notSent, photos: [photo])
        let ledger = FedShareLedger(directoryURL: root)
        #expect(try ShareHandOff.moveToInbox(item, claim: nil, ledger: ledger, root: root))
        let box = MessageOutbox(sharePhotoRoot: root)
        defer { box.stop() }
        let store = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let importer = ShareInboxImporter(root: root, outbox: box, store: store, client: { _ in fixture.manager }, makeSender: { client, session in
            SessionRouteOutboxSender(base: LiveAlfonChatSender(client: client, session: session), session: session, computerID: computer, registry: registry)
        }, onShareRefused: { Issue.record("\($0)") })
        await importer.drain()
        #expect(await WatchTestSupport.eventually { !box.holds(recordID: id) })
        let calls = await fixture.peer.calls
        #expect(calls.contains { $0.method == "upload.chunk" && $0.payload == Data([8, 4, 2]) })
        #expect(!calls.contains { $0.method.hasPrefix("attachment.") })
        let sent = try #require(calls.last)
        let params = try #require(JSONSerialization.jsonObject(with: sent.params) as? [String: Any])
        #expect(params["clientMessageId"] as? String == id)
        #expect(params["session"] as? String == "ses_photo")
        #expect(params["harness"] as? String == "opencode")
        #expect(!FileManager.default.fileExists(atPath: try photo.url(in: root).path))
        let record = try #require(await store.messages(forSession: "ses_photo").first)
        #expect(record.attachments.count == 1)
        #expect(record.deliveredAt != nil)
    }

    @Test func missingSharePhotoIsReportedInsteadOfSendingTextOnly() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = ShareInboxItem(id: "old-photo-share", createdAt: Date(), target: .agent(agentId: "agent", session: "ses", harness: "opencode", computer: "c"), text: "", state: .notSent, photos: [SharePhoto(file: "missing.jpg")])
        try item.save(to: root)
        let client = UploadDriverHost()
        let box = MessageOutbox(sharePhotoRoot: root)
        defer { box.stop() }
        var messages: [String] = []
        let importer = ShareInboxImporter(root: root, outbox: box, store: SentMessageStore(directory: root.appendingPathComponent("Sent")), client: { _ in client }, onShareRefused: { messages.append($0) })
        await importer.drain()
        #expect(messages == ["A shared photo couldn't be read. Open the share again to send it."])
        #expect(ShareInboxItem.loadAll(from: root).count == 1)
        #expect(await client.begins == 0)
    }

    @Test func anAppGroupFileHandoffRecordsItsPathsBeforeTheEnqueueReturns() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.session.disconnect() } }
        let computer = try #require(fixture.manager.computerID)
        let session = "ses_file_\(UUID().uuidString)"
        let registry = SessionRouteRegistry()
        registry.publish(SessionRouteBinding(computer: 0, harness: "opencode", session: session, route: .occipital),
                         computerID: computer)
        let id = FedShareCodec.mintShareID()
        let source = root.appendingPathComponent("log.txt")
        try Data("Log contents\n".utf8).write(to: source)
        let draft = try ShareFile.stage(from: source, name: "log.txt", mime: "text/plain", in: root)
        let file = try draft.copy(for: id, index: 0, in: root)
        draft.remove(in: root)
        let item = ShareInboxItem(id: id, createdAt: Date(),
            target: .agent(agentId: "agent", session: session, harness: "opencode", computer: computer),
            text: "Here is the log", state: .notSent, files: [file])
        let ledger = FedShareLedger(directoryURL: root)
        #expect(try ShareHandOff.moveToInbox(item, claim: nil, ledger: ledger, root: root))
        let box = MessageOutbox(persistence: OutboxPersistence(directory: root.appendingPathComponent("Outbox")),
                                sharePhotoRoot: root)
        let store = SentMessageStore.shared
        defer {
            box.stop()
            Task { await store.remove(id: id, forSession: session) }
        }
        let importer = ShareInboxImporter(root: root, outbox: box, store: store, client: { _ in fixture.manager },
            makeSender: { client, session in
                SessionRouteOutboxSender(base: LiveAlfonChatSender(client: client, session: session), session: session,
                                         computerID: computer, registry: registry)
            }, onShareRefused: { Issue.record(Comment(rawValue: $0)) })
        _ = await fixture.peer.dropNextReply(for: "session.enqueue_user_message", holdingReply: true)
        await importer.drain()
        try #require(await WatchTestSupport.eventually {
            await fixture.peer.calls.contains { $0.method == "session.enqueue_user_message" }
        })
        let call = try #require(await fixture.peer.calls.last)
        let params = try #require(JSONSerialization.jsonObject(with: call.params) as? [String: Any])
        let path = "/project/.cortexkit/uploads/log.txt"
        #expect(params["text"] as? String == "Here is the log\n\nUploaded file: \(path)")
        #expect(params["clientMessageId"] as? String == id)
        let record = try #require(await SentMessageStore().messages(forSession: session).first)
        #expect(record.id == id)
        #expect(record.clientMessageID == id)
        #expect(record.text == item.text)
        #expect(record.attachments.map(\.filename) == ["log.txt"])
        #expect(record.uploadedPaths == [path])
        #expect(record.deliveredAt == nil)
        try await fixture.peer.releaseHeldReply()
        #expect(await WatchTestSupport.eventually { !box.holds(recordID: id) })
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

private struct UploadRestoreSender: AlfonChatSender {
    let base: ScriptedSender
    func resolvedSender() async -> ResolvedChatSender? { .init(route: .occipital, sender: self) }
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        try await base.send(text, attachments, clientMessageID: clientMessageID)
    }
}

@MainActor
extension ChatUploadTests {
    @Test func relaunchResumesUploadingButNeverMislabelsAnEnqueueThatStarted() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = UploadDriverHost()
        let session = "ses-" + UUID().uuidString
        let attachment = MessageAttachment(mime: "application/octet-stream", filename: "interrupted.bin", data: Data(repeating: 4, count: 2 * 1_048_576))
        let id = UUID().uuidString
        let sender = try #require(LiveAlfonChatSender(client: occipitalTestSender(host), session: session, route: .occipital, harness: "opencode").routed(to: .occipital, harness: "opencode"))
        await #expect(throws: (any Error).self) { _ = try await sender.send("", [attachment], clientMessageID: id) }
        #expect(try await ChatUploadStore.shared.isPreparing(computer: host.computerID, session: session, message: id))
        for enqueueStarted in [false, true] {
            let disk = OutboxPersistence(directory: root.appendingPathComponent(enqueueStarted ? "started" : "uploading"))
            if enqueueStarted {
                try await ChatUploadStore.shared.enqueueStarting(computer: host.computerID, session: session, message: id)
                // A repeat attempt must not erase proof that an earlier enqueue
                // may have arrived, even while its attachment step is running.
                try await ChatUploadStore.shared.preparing(computer: host.computerID, session: session, message: id)
                #expect(try await !ChatUploadStore.shared.isPreparing(computer: host.computerID, session: session, message: id))
            }
            // Only a provably unsent upload can resume past the resend window.
            let createdAt = Date().addingTimeInterval(-MessageOutbox.resendWindow)
            let stored = OutboxPersistence.Stored(recordID: id, session: session, text: "", createdAt: createdAt, attachments: [.init(filename: attachment.filename, mime: attachment.mime)], phase: .dispatching, problem: nil, mayHaveArrived: false, computer: host.computerID, route: .occipital, lastAttemptRoute: .occipital)
            await disk.save(stored, attachments: [attachment])
            let scripted = ScriptedSender([])
            let box = MessageOutbox()
            await box.start(persistence: disk) { _, _ in UploadRestoreSender(base: scripted) }
            if enqueueStarted {
                #expect(box.holds(recordID: id))
                #expect(box.standing(for: id)?.problem?.kind == .uncertain)
                #expect(await scripted.clientMessageIDs.isEmpty)
            } else {
                #expect(await WatchTestSupport.eventually { !box.holds(recordID: id) })
                #expect(await scripted.clientMessageIDs == [id])
            }
            box.stop()
        }
    }
}

@MainActor
extension ChatUploadTests {
    @Test func recoverableUploadRefusalsWaitAndPermanentOnesNameTheComputer() {
        for code in ["upload_expired", "upload_unknown", "checksum_mismatch", "chunk_mismatch", "offset_gap"] {
            let error = UndispatchedCallError(ChatUploadRefusal(code: code))
            let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date(), computerName: "Desk")
            #expect(problem.kind == .waiting)
            #expect(problem.title == "Upload interrupted")
            #expect(problem.explanation == "Part of an attachment didn't arrive. Your phone sends it again.")
            #expect(problem.detail?.contains(code) == true)
            #expect(!problem.explanation.contains(code))
        }
        let permanent = [
            "upload_too_large": "Desk refused the file as too large.",
            "disk_floor": "Desk needs more free space before it can take this file.",
            "destination_unsafe": "Desk cannot safely save this file.",
            "upload_not_yours": "Desk refused this upload because it belongs to another device.",
        ]
        for (code, sentence) in permanent {
            let error = UndispatchedCallError(ChatUploadRefusal(code: code))
            let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date(), computerName: "Desk")
            #expect(problem.kind == .refused)
            #expect(problem.explanation == sentence)
            #expect(problem.detail?.contains(code) == true)
            #expect(!problem.title.contains(code))
            #expect(!problem.explanation.contains(code))
        }
    }

    @Test func unknownUploadCodeStaysInTechnicalDetailsOnly() {
        let code = "future_upload_refusal"
        let error = ChatUploadRefusal(code: code)
        #expect(error.errorDescription == "The computer refused the upload.")
        let problem = SendProblem.forError(UndispatchedCallError(error), phoneIsOnline: true, at: Date(), computerName: "Desk")
        #expect(problem.kind == .refused)
        #expect(!problem.title.contains(code))
        #expect(!problem.explanation.contains(code))
        #expect(problem.detail?.contains(code) == true)
    }

    @Test func aChunkMismatchRetryBeginsAFreshUpload() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = MismatchUploadHost()
        let uploader = ChatUpload(client: host, store: ChatUploadStore(root: root))
        let file = MessageAttachment(mime: "application/octet-stream", filename: "retry.bin", data: Data([1, 2, 3]))
        await #expect(throws: ChatUploadRefusal(code: "chunk_mismatch")) {
            _ = try await uploader.upload(file, session: "ses", harness: "opencode", messageID: "same-message", index: 0)
        }
        do {
            #expect(try await uploader.upload(file, session: "ses", harness: "opencode", messageID: "same-message", index: 0) == "/project/retry.bin")
        } catch { Issue.record("A fresh upload did not recover from the mismatched chunk: \(error)") }
        #expect(await host.begins == 2)
    }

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

    @Test func occipitalUploadReferencesHaveExactTextBytesAndNeverParts() async throws {
        let cases: [(String, [String], String)] = [
            ("typed", [], "typed"),
            ("typed", ["one.bin"], "typed\n\nUploaded file: /project/.cortexkit/uploads/one.bin"),
            ("typed", ["one.bin", "two.png"], "typed\n\nUploaded file: /project/.cortexkit/uploads/one.bin\nUploaded file: /project/.cortexkit/uploads/two.png"),
            ("", ["one.bin", "two.png"], "Uploaded file: /project/.cortexkit/uploads/one.bin\nUploaded file: /project/.cortexkit/uploads/two.png"),
        ]
        let recorded = try UploadSamples.object("06-send-linking-path.request.json")
        #expect(recorded["parts"] == nil)
        #expect((recorded["text"] as? String)?.contains("/.cortexkit/uploads/") == true)
        for (typed, names, expected) in cases {
            let fixture = try await UploadWireFixture.connected()
            let sender = try #require(LiveAlfonChatSender(client: fixture.manager, session: "ses_head").routed(to: .occipital, harness: "opencode"))
            let files = names.map { MessageAttachment(mime: $0.hasSuffix("png") ? "image/png" : "application/octet-stream", filename: $0, data: Data([3])) }
            #expect(try await sender.send(typed, files, clientMessageID: UUID().uuidString) == .delivered)
            let call = try #require(await fixture.peer.calls.last)
            let params = try #require(JSONSerialization.jsonObject(with: call.params) as? [String: Any])
            #expect(Data((params["text"] as? String ?? "").utf8) == Data(expected.utf8))
            #expect(params["parts"] == nil)
            // The path-upload recording predates the phone's explicit steer mode.
            #expect(Set(params.keys) == Set(recorded.keys).union(["mode"]))
            #expect(params["mode"] as? String == "steer")
            await fixture.session.disconnect()
        }
    }

    @Test func singlePhotoPreviewDoesNotUseThePluralLiteral() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AlfonsoShare/ShareFormView.swift"), encoding: .utf8)
        #expect(!source.contains("return \"\\(model.content.photos.count) photos\""))
        #expect(source.contains("title = content.photoSummary"))
    }
}

private actor MismatchUploadHost: ManagementClient {
    var begins = 0
    var committed = 0
    func call(method: String, params: [String: any Sendable]) async throws -> Data { throw FedFailure.disconnected }
    func uploadPayloadLimit() async throws -> Int { 1_048_576 }
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        let result: [String: Any]
        switch method {
        case "upload.begin":
            begins += 1; committed = 0
            result = ["upload_id": "id-\(begins)", "chunk_bytes": 1_048_576, "expires_at": Date().addingTimeInterval(86400).timeIntervalSince1970 * 1000]
        case "upload.chunk":
            if params["upload_id"] as? String == "id-1" { throw ManagementCallError(message: "misleading prose", code: "chunk_mismatch") }
            committed = payload?.count ?? 0
            result = ["committed": committed]
        case "upload.status": result = ["committed": committed]
        case "upload.finish": result = ["path": "/project/retry.bin", "size": committed]
        default: result = [:]
        }
        return try JSONSerialization.data(withJSONObject: result)
    }
}

@MainActor
extension ChatUploadTests {
    @Test func pathReferenceFormatterPinsZeroOneTwoAndEmptyText() {
        #expect(Data(ChatUpload.messageText("typed\r\n", uploadedPaths: []).utf8) == Data("typed\r\n".utf8))
        #expect(Data(ChatUpload.messageText("typed", uploadedPaths: ["/a"]).utf8) == Data("typed\n\nUploaded file: /a".utf8))
        #expect(Data(ChatUpload.messageText("typed", uploadedPaths: ["/a", "/b"]).utf8) == Data("typed\n\nUploaded file: /a\nUploaded file: /b".utf8))
        #expect(Data(ChatUpload.messageText("", uploadedPaths: ["/a", "/b"]).utf8) == Data("Uploaded file: /a\nUploaded file: /b".utf8))
    }

    @Test func repeatUploadEnqueuesIdenticalTextUnderTheSameMessageId() async throws {
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.session.disconnect() } }
        let sender = try #require(LiveAlfonChatSender(client: fixture.manager, session: "ses_repeat").routed(to: .occipital, harness: "opencode"))
        let id = UUID().uuidString
        let file = MessageAttachment(mime: "image/png", filename: "photo.png", data: Data([7, 3]))
        for _ in 0..<2 { #expect(try await sender.send("Look", [file], clientMessageID: id) == .delivered) }
        let calls = await fixture.peer.calls
        #expect(calls.filter { $0.method == "upload.begin" }.count == 1)
        #expect(calls.filter { $0.method == "upload.finish" }.count == 1)
        let enqueues = calls.filter { $0.method == "session.enqueue_user_message" }
        #expect(enqueues.count == 2)
        let firstCall = try #require(enqueues.first)
        let lastCall = try #require(enqueues.last)
        let first = try #require(JSONSerialization.jsonObject(with: firstCall.params) as? [String: Any])
        let last = try #require(JSONSerialization.jsonObject(with: lastCall.params) as? [String: Any])
        #expect(NSDictionary(dictionary: first) == NSDictionary(dictionary: last))
        #expect(Data((first["text"] as? String ?? "").utf8) == Data("Look\n\nUploaded file: /project/.cortexkit/uploads/photo.png".utf8))
        #expect(first["clientMessageId"] as? String == id)
        #expect(first["parts"] == nil)
    }

    @Test func unsupportedEnqueueIsHeldWithoutAutomaticRetry() async throws {
        let root = try UploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await UploadWireFixture.connected()
        defer { Task { await fixture.session.disconnect() } }
        await fixture.peer.refuseEnqueue(code: "unsupported")
        let sender = try #require(LiveAlfonChatSender(client: fixture.manager, session: "ses_unsupported").routed(to: .occipital, harness: "opencode"))
        let sleeper = HeldSleep()
        let box = MessageOutbox(retryInterval: .seconds(60), sleep: { await sleeper.sleep($0) })
        defer { box.stop() }
        let record = SentMessage(text: "file")
        let store = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        box.enqueue(record: record, session: "ses_unsupported", computer: fixture.manager.computerID,
            attachments: [MessageAttachment(mime: "image/png", filename: "photo.png", data: Data([1]))], sender: sender, store: store, route: .occipital)
        #expect(await WatchTestSupport.eventually { box.standing(for: record.id)?.problem?.kind == .refused })
        #expect(await sleeper.waiting(for: .seconds(60)) == 0)
        #expect(await fixture.peer.calls.filter { $0.method == "session.enqueue_user_message" }.count == 1)
        #expect(box.holds(recordID: record.id))
    }

    @Test func uploadWithoutTargetHarnessWaitsBeforeAnyOperation() async throws {
        let host = MismatchUploadHost()
        let uploader = ChatUpload(client: host)
        let file = MessageAttachment(mime: "image/png", filename: "photo.png", data: Data([1]))
        do {
            _ = try await uploader.upload(file, session: "ses_head", harness: nil, messageID: "held", index: 0)
            Issue.record("An upload guessed a harness")
        } catch {
            #expect(error.provedNotSent)
            #expect(error.unwrappingUndispatched is SessionRoutePending)
        }
        #expect(await host.begins == 0)
    }

    @Test func photoSummaryUsesSingularAndPlural() {
        let photo = SharePhoto(file: "photo.jpg")
        #expect(SharedContent(photos: [photo]).photoSummary == "1 photo")
        #expect(SharedContent(photos: [photo, photo]).photoSummary == "2 photos")
    }

    @Test func shareSendShowsProgressBeforePlanningDurablePhotoCopies() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("AlfonsoShare/ShareViewController.swift"), encoding: .utf8)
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
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AlfonsoShare/ShareViewController.swift"), encoding: .utf8)
        #expect(source.contains("self?.cancel(model)"))
        #expect(source.contains("else { model.discardStagingAttachments() }"), "cancel must clean staging except while the file queue owns it")
        #expect(source.contains("else {\n            model.discardStagingAttachments()"))
    }
}

@MainActor
extension ChatUploadTests {
    @Test func headAndWorkerBeginsCarryOnlyTheirOwnTargetHarnessAndFields() async throws {
        for (harness, session) in [("opencode", "ses_head"), ("broca", "alfonso:bg_worker")] {
            let fixture = try await UploadWireFixture.connected()
            let sender = try #require(LiveAlfonChatSender(client: fixture.manager, session: session).routed(to: .occipital, harness: harness))
            let file = MessageAttachment(mime: "image/jpeg", filename: "photo.jpg", data: Data([1, 2, 3]))
            #expect(try await sender.send("Look", [file], clientMessageID: UUID().uuidString) == .delivered)
            let begin = try #require(await fixture.peer.calls.first { $0.method == "upload.begin" })
            let params = try #require(JSONSerialization.jsonObject(with: begin.params) as? [String: Any])
            #expect(NSDictionary(dictionary: params) == NSDictionary(dictionary: [
                "session": session, "harness": harness, "name": "photo.jpg", "mime": "image/jpeg",
                "size": 3, "sha256": "039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81", "prompt": true,
            ]))
            #expect(begin.module == "occipital")
            #expect(params["sessionId"] == nil)
            #expect(params["callerDirectory"] == nil)
            await fixture.session.disconnect()
        }
    }
}

// thalamus, crates/thalamus-app-reader/test-vectors/phone-reader-upload-reference-v1:
// annotated tag 8f2805271e724bf2c034b0176afc7005af62076e,
// commit b22c104f603e21c91d7c0a2c52d53e4951dbecf7.
private enum UploadReferenceSamples {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-upload-reference-v1")
    static func data(_ name: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(name)) }
    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
    }
}

@MainActor
extension ChatUploadTests {
    @Test func pinnedUploadReferenceRecordingsAreByteForByte() throws {
        let manifest = try UploadReferenceSamples.data("SHA256SUMS")
        #expect(AttachmentUploadPlan.digestHex(of: manifest) == "aa1f83c3afdee5114aff8d0e6df8edb294461208460ed83809aa2e6962d5c7f1")
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 32)
        for line in lines {
            let fields = line.split(separator: " ")
            #expect(AttachmentUploadPlan.digestHex(of: try UploadReferenceSamples.data(String(fields[1]))) == String(fields[0]))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: UploadReferenceSamples.root.path).count == 34)
    }

    @Test func recordedHeadAndWorkerBeginsUseTheRealUploadBuilderAndWirePath() async throws {
        for prefix in ["00-broca-upload-begin", "10-head-upload-begin"] {
            let fixture = try await UploadWireFixture.connected()
            let recorded = try UploadReferenceSamples.object(prefix + ".request.json")
            let session = try #require(recorded["session"] as? String)
            let harness = try #require(recorded["harness"] as? String)
            let name = try #require(recorded["name"] as? String)
            let mime = try #require(recorded["mime"] as? String)
            let size = try #require(recorded["size"] as? Int)
            let sha = try #require(recorded["sha256"] as? String)
            await fixture.peer.answerNext(try UploadReferenceSamples.data(prefix + ".json"))
            let client = try #require(ModuleRoutedClient.sessionSender(over: fixture.manager))
            // The recording retains the PNG's hash and length, not its bytes.
            // Exercise the same metadata builder upload() uses, over real Fed.
            _ = try await ChatUpload(client: client).begin(session: session, harness: harness,
                name: name, mime: mime, size: size, sha256: sha)
            let call = try #require(await fixture.peer.calls.last)
            let params = try #require(JSONSerialization.jsonObject(with: call.params) as? [String: Any])
            #expect(call.method == "upload.begin")
            #expect(call.module == "occipital")
            #expect(NSDictionary(dictionary: params) == NSDictionary(dictionary: recorded))
            #expect(params["sessionId"] == nil)
            #expect(params["callerDirectory"] == nil)
            await fixture.session.disconnect()
        }
    }

    @Test func formatterProducesTheRecordedHeadAndWorkerSendTextExactly() throws {
        let typed = "Probe from the phone's recorder: I uploaded a small image. Reply with one short sentence naming its file name."
        for (finishName, sendName) in [("02-broca-upload-finish", "03-broca-send"), ("12-head-upload-finish", "13-head-send")] {
            let finish = try UploadReferenceSamples.object(finishName + ".json")
            let path = try #require((finish["result"] as? [String: Any])?["path"] as? String)
            let send = try UploadReferenceSamples.object(sendName + ".request.json")
            let text = try #require(send["text"] as? String)
            #expect(send["parts"] == nil)
            #expect(Data(ChatUpload.messageText(typed, uploadedPaths: [path]).utf8) == Data(text.utf8))
            #expect(text.hasSuffix("\n\nUploaded file: " + path))
        }
    }
}
