import CryptoKit
import Foundation
import Testing
@testable import Alfonso

enum LocalSecretServedSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("local-secret-cards-served-v1")
    static let ordinary = ["sudo-typed", "ssh-agent", "ssh-passphrase", "git-push", "git-fetch"]
    static let filedAt: Int64 = 1_800_000_000_000
    static let expiresAt: Int64 = 1_800_000_600_000

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
    }

    static func object(_ bytes: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor static func loaded(_ name: String) async throws -> (ElicitationStore, ElicitationRecord) {
        let client = try LocalSecretServedClient(name)
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_800_000_000) })
        let record = try #require(await store.loadRecord(id: "el_1"))
        return (store, record)
    }

    @MainActor static func sendRecordedInput(_ record: ElicitationRecord, input: SealedTextInput,
                                              through client: LocalSecretServedClient) async throws {
        let phone = try ApprovalPageTestsHelpers.Phone(record)
        phone.advance(1_000)
        let field = try #require(phone.page?.what?.field)
        #expect(field.maxBytes == UInt(input.maxBytes))
        func send() throws {
            let page = try #require(phone.page)
            let offer = try #require(page.options.first { $0.id == "send" })
            let tap = ApprovalPageTestsHelpers.Rules.Tap(version: page.version, choices: page.choices, option: offer.id)
            phone.tell(offer.takesTwoTaps && !offer.isArmed ? .tap(tap) : .send(tap))
        }
        for bytes in [0, input.maxBytes + 2] {
            phone.tell(.fieldChanged(version: field.version, bytes: UInt(bytes)))
            try send()
        }
        #expect(!phone.asked.contains { if case .seal = $0 { true } else { false } })

        let entry = SealedTextEntry(), box = ApprovalField()
        entry.text = String(repeating: "x", count: input.maxBytes)
        box.entry = entry
        let (version, key, info, maxBytes) = try phone.requestSeal(for: "send", bytes: entry.text.utf8.count)
        #expect(key == input.publicKey)
        let value = try #require(box.seal(to: key, info: info, maxBytes: maxBytes))
        phone.tell(.sealed(version: version, sealed: value))
        guard case let .answer(number, call, _, _, _, _)? = phone.asked.last else {
            Issue.record("The recorded card did not send the sealed value"); return
        }
        let now = phone.now
        let adapter = ApprovalCalls(client: { _ in client }, clock: { _ in nil }, now: { now }, clockAhead: { 0 })
        phone.tell(.answered(number: number, end: await adapter.answer(call, mayLeave: { true })))
        let answers = await client.calls.filter { $0.method == FedOperation.consentAnswer.rawValue }
        try #require(answers.count == 1)
        #expect(answers[0].params["choiceId"] as? String == "send")
        let sealed = try #require(answers[0].params["inputs"] as? [[String: String]])
        #expect(sealed.count == 1)
        #expect(sealed.first?["id"] == input.id)
        #expect(sealed.first?["ciphertext"] != nil)
        #expect(!sealed.flatMap(\.values).contains(entry.text))
        let expiresAt = try #require(record.expiresAtMs)
        let expired = try ApprovalPageTestsHelpers.Phone(record, at: expiresAt)
        let expiredPage = try #require(expired.page)
        expired.tell(.send(.init(version: expiredPage.version, choices: expiredPage.choices, option: "send")))
        #expect(!expired.asked.contains { if case .seal = $0 { true } else { false } })
        #expect(!expired.asked.contains { if case .answer = $0 { true } else { false } })
    }
}

/// Replays unary envelopes through the transport decoder, without reserializing the served reads.
actor LocalSecretServedClient: ManagementClient {
    struct Call: Sendable {
        let method: String
        let params: [String: any Sendable]
    }
    private let list: Data?
    private let get: Data
    private let answered: Data
    private let watchStream = ScriptedWatch()
    nonisolated let vaultMemberID: String?
    private(set) var calls: [Call] = []
    private(set) var watchOpens = 0

    init(_ name: String, folder: URL = LocalSecretServedSamples.folder, vaultMemberID: String? = nil,
         getOnly: Bool = false) throws {
        self.vaultMemberID = vaultMemberID
        list = getOnly ? nil : try Data(contentsOf: folder.appendingPathComponent(name + "-list-pending.json"))
        get = try Data(contentsOf: folder.appendingPathComponent(name + "-get-pending.json"))
        // Only the answer is a stand-in: this corpus pins pending reads, not answer replies.
        var record = try #require(LocalSecretServedSamples.object(get)["result"] as? [String: Any])
        record["state"] = "answered"
        record["answeredChoiceId"] = record["kind"] as? String == "secret_use" ? "allow" : "send"
        record["input_supplied"] = record["inputs"] != nil
        answered = try JSONSerialization.data(withJSONObject: ["result": ["ok": true, "elicitation": record]])
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, params: params))
        let body: Data
        switch method {
        case FedOperation.consentListPending.rawValue:
            guard let list else { throw ManagementCallError(message: "No served list reply") }
            body = list
        case FedOperation.consentGet.rawValue: body = get
        case FedOperation.consentAnswer.rawValue: body = answered
        default: throw ManagementCallError(message: "No served reply for \(method)")
        }
        return try FedManagementClient.decodeReply(body: body, method: method)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == FedOperation.consentWatchPending.rawValue else {
            throw ManagementWatchEnd(reason: "not_watch")
        }
        watchOpens += 1
        return watchStream
    }

    func sendCreated(_ bytes: Data) { watchStream.send(.notice(bytes)) }
}
