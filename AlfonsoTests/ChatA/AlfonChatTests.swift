import Foundation
import CryptoKit
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

private enum S3SendSamples {
    static func expectWireParams(_ params: [String: any Sendable], toMatch request: [String: Any]) throws {
        let phoneSession = request["sessionId"] as? String ?? "phone-session"
        let callerDirectory = request["callerDirectory"] as? String ?? "/phone"
        let wire = try FedManagementClient.wireParams(
            params, harness: "ck-app", sessionID: phoneSession, callerDirectory: callerDirectory,
            method: "session.enqueue_user_message")
        let actual = try #require(JSONSerialization.jsonObject(with: wire.jsonData()) as? [String: Any])
        var expected = request
        // These send recordings predate the phone's explicit steer mode.
        expected["mode"] = "steer"
        expected["sessionId"] = phoneSession
        expected["callerDirectory"] = callerDirectory
        #expect(Set(actual.keys) == ["harness", "session", "text", "clientMessageId", "sessionId", "callerDirectory", "mode"])
        #expect(actual as NSDictionary == expected as NSDictionary)
    }

    static func folder(_ set: String) -> URL {
        TestFolders.fixtures.appendingPathComponent("\(set)")
    }
    static func data(_ set: String, _ file: String) throws -> Data {
        try Data(contentsOf: folder(set).appendingPathComponent(file))
    }
    static func body(_ set: String, _ file: String) throws -> Data {
        try FedManagementClient.decodeReply(body: data(set, file), method: "session.enqueue_user_message")
    }
    static func object(_ set: String, _ file: String) throws -> [String: Any] {
        let raw = try JSONSerialization.jsonObject(with: body(set, file))
        return try #require(JSONKeyNormalizer.camelize(raw) as? [String: Any])
    }
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
struct AlfonChatSendSampleTests {
    @Test(arguments: [
        ("phone-reader-broca-echo-v1", "0f548590e0707a956e31e0389abbb76f4724036224bff2c3225a1cd18cf0e9a2", 12, "f2ff649f8b2c600bbc0ef00cb81d204d7f992b1eaff3031cbd32619724dd1d27"),
        ("phone-reader-broca-sends-v1", "e12409ca133015ab84f9d319233f74f17397f2f358d3c4d58f26ac538b2eb465", 20, "dabc7bf856d99fd5ff9db9a327f6bf2e048a89a4aff754e981c845d8cd0f4c83"),
        ("phone-reader-no-runner-v1", "0aa061805aa3827ee434d63c22cc2a23ff63d3c64a89bb7f8ec555abfeb7c0e5", 33, "445f0cfc1ef3b924ab11bd7281eaef1ad8b37570039146ca54348bd7e7f799de"),
    ])
    func everyProducerFileMatchesThePinnedManifest(_ set: String, _ digest: String, _ count: Int, _ readmeDigest: String) throws {
        let manifest = try S3SendSamples.data(set, "SHA256SUMS")
        #expect(S3SendSamples.digest(manifest) == digest)
        #expect(S3SendSamples.digest(try S3SendSamples.data(set, "README.md")) == readmeDigest)
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == count)
        for line in lines {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(fields.count == 2)
            #expect(S3SendSamples.digest(try S3SendSamples.data(set, String(fields[1]))) == String(fields[0]))
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: S3SendSamples.folder(set).path)
        #expect(Set(files) == Set(lines.map { String($0.split(separator: " ").last!) } + ["README.md", "SHA256SUMS"]))
    }

    @Test func recordedSendsAndEchoReplayThroughTheSenderAndTimeline() async throws {
        for (set, requestFile, receiptFile, pageFile, rowID) in [
            ("phone-reader-broca-echo-v1", "06-new-send-receipt.request.json", "06-new-send-receipt.json", "07-new-newest-page-after-send.json", "m8"),
            ("phone-reader-broca-sends-v1", "04-send-receipt.request.json", "04-send-receipt.json", "05-newest-page-after-send.json", "m12"),
        ] {
            let request = try #require(JSONSerialization.jsonObject(with: S3SendSamples.data(set, requestFile)) as? [String: Any])
            let id = try #require(request["clientMessageId"] as? String)
            let text = try #require(request["text"] as? String)
            let session = try #require(request["session"] as? String)
            let client = S3RoutingClient(reply: try S3SendSamples.body(set, receiptFile))
            let harness = try #require(request["harness"] as? String)
            let computer = try #require(client.computerID)
            let params = try JSONSerialization.data(withJSONObject: ["session": session, "harness": harness,
                "text": text, "clientMessageId": id, "mode": "steer"])
            let end = await SendingCalls(client: { key in key == computer ? client : nil }).run(
                .init(computer: computer, service: "occipital", operation: "session.enqueue_user_message", params: params))
            guard case .answered = end else { Issue.record("the recorded receipt did not come back"); continue }
            let call = try #require(await client.calls.first)
            #expect(call.module == "occipital")
            try S3SendSamples.expectWireParams(call.params, toMatch: request)
            let page = AgentTranscriptDecoder.decode(try S3SendSamples.object(set, pageFile))
            let row = try #require(page.messages.first { $0.messageID == rowID })
            #expect(row.isFromUser)
            #expect(row.clientMessageID == (set.contains("echo") ? id : nil))
            if set.contains("echo") {
                var record = SentMessage(id: id, text: text, sentAt: Date(timeIntervalSince1970: 1))
                record.attachments = [SentAttachment(filename: "photo.png", mime: "image/png", encodedByteCount: 1, thumbnail: Data([7]))]
                let sorted = page.messages.sorted { $0.ordinal < $1.ordinal }
                let entries = try await ChatScreenSupport.drawnRows(ChatListSample.page(sorted), sent: [record])
                let turns = entries.compactMap { entry -> AgentTranscriptMessage? in
                    if case .turn(let turn) = entry { return turn }
                    return nil
                }
                let echoed = try #require(turns.first { $0.messageID == rowID })
                #expect(echoed.localPreviews == [Data([7])])
                #expect(turns.count { $0.messageID == rowID } == 1)
                #expect(entries.allSatisfy { $0.sentRecord == nil })
            }
        }
    }

    @Test func recordedRefusalUsesItsCodeNotItsWording() throws {
        let raw = try S3SendSamples.data("phone-reader-broca-sends-v1", "07-send-after-run-ended.json")
        let object = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        var changed = object
        changed["message"] = "accepted and delivered"
        for reply in [raw, try JSONSerialization.data(withJSONObject: changed)] {
            do {
                _ = try FedManagementClient.decodeReply(body: reply, method: "session.enqueue_user_message")
                Issue.record("Refusal was read as a receipt")
            } catch {
                guard case let .refused(code, _, _) = CallEnd(error) else { Issue.record("Expected refusal"); continue }
                #expect(code == "task_paused")
            }
        }
    }

    @Test func recordedPagesAndDetailsFromBothSendSetsReplayThroughPhoneDecoders() throws {
        for set in ["phone-reader-broca-echo-v1", "phone-reader-broca-sends-v1"] {
            let files = try FileManager.default.contentsOfDirectory(atPath: S3SendSamples.folder(set).path)
            for file in files where file.hasSuffix(".json") && !file.hasSuffix(".request.json") {
                if file.contains("page") {
                    let page = AgentTranscriptDecoder.decode(try S3SendSamples.object(set, file))
                    #expect(!page.messages.isEmpty)
                    #expect(page.messages.allSatisfy { $0.messageID != nil })
                    #expect(Set(page.messages.map(\.ordinal)).count == page.messages.count)
                } else if file.contains("details") {
                    let details = try WorkSessionDetails.decode(S3SendSamples.body(set, file))
                    #expect(details.model != nil)
                }
            }
        }
    }

    @Test func routeHintsSurviveTopLevelAndNestedRefusalDecoding() throws {
        let bytes = try S3SendSamples.data("phone-reader-no-runner-v1", "04-head-send.refusal.json")
        let refusal = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let nested = try JSONSerialization.data(withJSONObject: ["error": refusal])
        for data in [bytes, nested] {
            do {
                _ = try FedManagementClient.decodeReply(body: data, method: "session.enqueue_user_message")
                Issue.record("A route refusal was read as a receipt")
            } catch {
                #expect((error as? ManagementCallError)?.routeHint == .runner(nil))
                #expect(error.managementCode == "not_found")
                #expect(SendFailureDisposition(error) == .notEnqueued)
            }
        }
        #expect(ManagementRouteHint.decode(["runner": "thalamus-harness"]) == .runner("thalamus-harness"))
        #expect(ManagementRouteHint.decode(["runner": 7]) == nil)
        #expect(ManagementRouteHint.decode([:]) == nil)
    }
}

private actor S3RoutingClient: ModuleRoutingClient {
    struct Call: Sendable {
        let method: String
        let module: String?
        let params: [String: any Sendable]
    }
    nonisolated let computerID: String?
    private let reply: Data
    private(set) var calls: [Call] = []
    init(reply: Data = Data(#"{"ok":true}"#.utf8), computerID: String? = "s3-computer") {
        self.reply = reply
        self.computerID = computerID
    }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, module: nil, params: params))
        return reply
    }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        calls.append(Call(method: method, module: module, params: params))
        return reply
    }
    func isOperationAvailable(_ method: String) async -> Bool { false }
    func isOperationAvailable(_ method: String, module: String) async -> Bool { module == "occipital" }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        throw ManagementCallError(message: "unused watch")
    }
}
