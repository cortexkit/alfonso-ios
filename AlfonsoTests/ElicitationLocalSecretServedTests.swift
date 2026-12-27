import CryptoKit
import Foundation
import Testing
@testable import Alfonso

enum LocalSecretServedSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/local-secret-cards-served-v1")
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
        let phone = try ApprovalPageTests.Phone(record)
        phone.advance(1_000)
        let field = try #require(phone.page?.what?.field)
        #expect(field.maxBytes == UInt(input.maxBytes))
        func send() throws {
            let page = try #require(phone.page)
            let offer = try #require(page.options.first { $0.id == "send" })
            let tap = ApprovalPageTests.Rules.Tap(version: page.version, choices: page.choices, option: offer.id)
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
        guard case let .answer(number, call, _, _, _)? = phone.asked.last else {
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
        let expired = try ApprovalPageTests.Phone(record, at: expiresAt)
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

@MainActor
struct ElicitationLocalSecretServedTests {
    @Test func entireProducerFolderIsPinnedByteForByte() throws {
        let folder = LocalSecretServedSamples.folder
        let manifest = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
        #expect(LocalSecretServedSamples.digest(manifest) == "e7403ef894a0f53fdffa139d05f0d532586a97dc0841245ba23bf1d6561154cc")
        var names = Set<String>()
        for row in String(decoding: manifest, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            let name = String(parts[1])
            #expect(names.insert(name).inserted)
            #expect(LocalSecretServedSamples.digest(try Data(contentsOf: folder.appendingPathComponent(name))) == String(parts[0]), "\(name) changed")
        }
        #expect(names.count == 39)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == names.union(["SHA256SUMS"]))
    }

    @Test(arguments: LocalSecretServedSamples.ordinary)
    func listGetAndCreatedCardAgree(_ name: String) async throws {
        let client = try LocalSecretServedClient(name)
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_800_000_000) })
        #expect(await store.refresh())
        #expect(store.unreadable.isEmpty)
        #expect(store.pending.count == 1)
        let listed = try #require(store.pending.first)
        let fetched = try #require(await store.loadRecord(id: listed.id))
        let createdBytes = try LocalSecretServedSamples.bytes(name + "-watch-created")
        let notice = try JSONDecoder().decode(ConsentWatchNotice.self, from: createdBytes)
        #expect(notice.type == ConsentWatchNotice.changed)
        let created = try ElicitationRecord(wire: #require(LocalSecretServedSamples.object(createdBytes)["card"]))
        #expect(listed == fetched)
        #expect(created == fetched)
        #expect(fetched.elicitationID == "el_1")
        #expect(fetched.round == 0)
        #expect(fetched.kind == "consent")
        #expect(fetched.state == "pending")
        #expect(!fetched.inputsUnreadable)
        #expect(store.canAnswer(fetched))

        let reply = try await client.pendingConsents()
        #expect(reply.revision.hasSuffix(":secret-use"))
        #expect(reply.continuation == nil)
        let calls = await client.calls
        #expect(calls.map(\.method) == [FedOperation.consentListPending.rawValue, FedOperation.consentGet.rawValue,
                                       FedOperation.consentListPending.rawValue])
        #expect(calls.allSatisfy { $0.params["clientFeatures"] as? [String] == CingulateClientFeatures.declared })
    }

    @Test(arguments: LocalSecretServedSamples.ordinary)
    func productionPresentationPreservesFactsEffectsDefaultAndExpiry(_ name: String) async throws {
        let (_, record) = try await LocalSecretServedSamples.loaded(name)
        let request = try LocalSecretServedSamples.object(LocalSecretServedSamples.bytes(name + "-request"))
        #expect(record.title == request["title"] as? String)
        #expect(record.prompt == request["prompt"] as? String)
        let facts = try #require(request["facts"] as? [[String: String]])
        #expect(record.facts.map { [$0.label, $0.value] } == facts.map { [$0["label"]!, $0["value"]!] })
        #expect(record.facts.count == (name == "sudo-typed" ? 6 : 4))
        #expect(record.defaultOption?.id == "decline")
        #expect(ElicitationCardPresentation.defaultLine(record) == "If you don't answer: Decline")
        let typed = ["sudo-typed", "ssh-passphrase"].contains(name)
        #expect(record.options.map(\.id) == (typed ? ["send", "decline"] : ["once", "hour", "session", "decline"]))
        #expect(record.options.map(\.label) == (typed ? ["Send", "Decline"] : ["Allow once", "Allow for 1 hour", "Allow for this session", "Decline"]))
        #expect(record.options.dropLast().allSatisfy { $0.effect.isGrant })
        #expect(record.options.last?.effect.isDecline == true)
        let phone = try ApprovalPageTests.Phone(record)
        let offers = try #require(phone.page?.options)
        #expect(offers.map(\.id) == record.options.map(\.id))
        #expect(!offers.contains { $0.isDangerous })
        #expect(record.expiresAtMs == LocalSecretServedSamples.expiresAt)
        #expect(record.onExpiry == "deny")
        #expect(ElicitationCardPresentation.expiryLine(expiresAtMs: record.expiresAtMs, nowMs: LocalSecretServedSamples.filedAt) == "Expires in 10 min")
        #expect(ElicitationCardPresentation.expiryLine(expiresAtMs: record.expiresAtMs, nowMs: LocalSecretServedSamples.expiresAt) == "Expired")
        #expect(record.materialDamage == (name == "sudo-typed"))
        let note = try #require(AgentPagePresentation.attentionApprovals(consents: [record], unreadable: []).first)
        #expect(note.isHardToUndo == (name == "sudo-typed"))
        #expect((record.sealedTextInput != nil) == typed)
    }

    @Test(arguments: LocalSecretServedSamples.ordinary)
    func createdNoticeUsesTheStoresProductionWatchReader(_ name: String) async throws {
        let client = try LocalSecretServedClient(name)
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_800_000_000) }, noticeReadGap: .zero)
        let task = Task { await store.runWatches() }
        #expect(await WatchTestSupport.eventually { await client.watchOpens == 1 })
        await client.sendCreated(try LocalSecretServedSamples.bytes(name + "-watch-created"))
        let loaded = await WatchTestSupport.eventually { store.pending.count == 1 }
        task.cancel()
        await task.value
        #expect(loaded)
        #expect(store.pending.first?.elicitationID == "el_1")
        #expect(store.unreadable.isEmpty)
    }

    @Test(arguments: ["sudo-typed", "ssh-passphrase"])
    func recordedInputsEnforceTheirByteCapsAndSendSealedText(_ name: String) async throws {
        let client = try LocalSecretServedClient(name)
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_800_000_000) })
        let record = try #require(await store.loadRecord(id: "el_1"))
        let input = try #require(record.sealedTextInput)
        #expect(input.id == (name == "sudo-typed" ? "password" : "passphrase"))
        #expect(input.label == (name == "sudo-typed" ? "Password for alice on fake-computer" : "Passphrase for key /home/alice/.ssh/fake_ed25519"))
        #expect(input.maxBytes == 4096)
        #expect(Base64URL.encode(input.publicKey) == "0_vt24sUrJtHzJMRhKkuA7CAd628uXGRAeAQWvTGSlw")
        try await LocalSecretServedSamples.sendRecordedInput(record, input: input, through: client)
    }
}
