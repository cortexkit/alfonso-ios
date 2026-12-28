import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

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
        let typed = ["sudo-typed", "ssh-passphrase"].contains(name)
        #expect(record.options.map(\.id) == (typed ? ["send", "decline"] : ["once", "hour", "session", "decline"]))
        #expect(record.options.map(\.label) == (typed ? ["Send", "Decline"] : ["Allow once", "Allow for 1 hour", "Allow for this session", "Decline"]))
        #expect(record.options.dropLast().allSatisfy { $0.effect.isGrant })
        #expect(record.options.last?.effect.isDecline == true)
        let phone = try ApprovalPageTestsHelpers.Phone(record)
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
