import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Cingulate's two served `secret_use` samples, pinned and read through the
/// app's decoders.
struct SecretUseSampleTests {
    /// Both samples are the bytes the brief and the folder's SHA256SUMS name.
    @Test func theSamplesArePinnedByteForByte() throws {
        let single = try SecretUseSamples.bytes("single-phone-get.json")
        let batch = try SecretUseSamples.bytes("batch-phone-get.json")
        #expect(SecretUseSamples.sha256(single) == SecretUseSamples.singleSHA256)
        #expect(SecretUseSamples.sha256(batch) == SecretUseSamples.batchSHA256)
        #expect(single.count == 1_439)
        #expect(batch.count == 2_196)

        let sums = String(decoding: try SecretUseSamples.bytes("SHA256SUMS"), as: UTF8.self)
        let listed = Dictionary(uniqueKeysWithValues: sums.split(separator: "\n").map { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            return (String(parts[1]), String(parts[0]))
        })
        #expect(listed["single-phone-get.json"] == SecretUseSamples.singleSHA256)
        #expect(listed["batch-phone-get.json"] == SecretUseSamples.batchSHA256)
        #expect(listed["README.md"] == SecretUseSamples.sha256(try SecretUseSamples.bytes("README.md")))
        // The vault vector file the samples were filed from is the one this
        // app already pins.
        #expect(listed["secret-approval-v1.json"] == SecretVectors.fileSHA256)
    }

    @Test func theSingleCardDecodes() throws {
        let record = try SecretUseSamples.record("single-phone-get.json")
        #expect(record.isSecretUse)
        #expect(record.elicitationID == "el_1")
        #expect(record.isPending)
        #expect(record.options.map(\.id) == ["allow", "decline"])
        #expect(record.secretUseItems?.count == 1)
        let items = SecretUseCard.items(record, members: .oneFakeVault)
        let statement = try #require(items.first?.statement)
        #expect(record.secretUseItems?.first?.statementB64URL.flatMap(Base64URL.decode) == (try SecretVectors.cases()[0].statementBytes[0]))
        #expect(statement.agentID == "agent-A")
        #expect(statement.secret.name == "key")
        #expect(SecretUseCard.earliestExpiry(items) == record.expiresAtMs)
    }

    @Test func theBatchCardDecodes() throws {
        let record = try SecretUseSamples.record("batch-phone-get.json")
        let items = SecretUseCard.items(record, members: .oneFakeVault)
        #expect(items.count == 2)
        #expect(items.allSatisfy { $0.readable != nil })
        #expect(items.map(\.statement?.requestID) == [SecretUseSamples.firstID, SecretUseSamples.secondID])
        #expect(SecretUseCard.earliestExpiry(items) == 1_700_000_600_000)
    }
}

/// The secret-use feature is declared on device builds only: a simulator has
/// no Secure Enclave and must never be offered these cards.
struct SecretUseFeatureTests {
    @Test func theFeatureIsDeclaredOnDevicesOnly() {
        let declared = CingulateClientFeatures.declared
        #expect(declared.first == ElicitationWireKeys.featureOptionGroup)
        #expect(ElicitationWireKeys.featureSecretUseApproval == "secret-use-approval")
        #if targetEnvironment(simulator)
        #expect(!declared.contains("secret-use-approval"))
        #else
        #expect(declared.contains("secret-use-approval"))
        #endif
    }

    /// A device reads fleet-mode cards too (`secret-use-envelope`), on the
    /// card list and each opened card; without it Cingulate hides them.
    /// Ordinary answers, a forwarded card's included, keep their features,
    /// and only a fleet allow declares it.
    @Test func fleetCardsAreReadOnDevicesOnly() {
        #expect(ElicitationWireKeys.featureSecretUseEnvelope == "secret-use-envelope")
        #expect(CingulateClientFeatures.device.filter { $0 == "secret-use-envelope" }.count == 1)
        #if targetEnvironment(simulator)
        #expect(!CingulateClientFeatures.declared.contains("secret-use-envelope"))
        #else
        #expect(CingulateClientFeatures.declared.contains("secret-use-envelope"))
        #endif
    }
}

/// Each statement is read strictly; an item that doesn't match is unreadable
/// and can't be allowed.
@MainActor
struct SecretUseStatementParseTests {
    @Test func anItemThatDoesNotMatchIsUnreadable() throws {
        let good = try SecretUseSamples.statement()
        var pretty = try SecretUseSamples.statementObject()
        pretty["agent_id"] = "agent-A"
        // The same content, not in JCS form: spaces and unsorted keys.
        let notCanonical = try JSONSerialization.data(withJSONObject: pretty, options: [.prettyPrinted])
        let wrongTag = try SecretUseSamples.statement { $0["v"] = "ck-secret-use-statement/v3" }
        let extraKey = try SecretUseSamples.statement { $0["agent"] = "ALF" }
        let unknownCoverage = try SecretUseSamples.statement { $0["coverage"] = "everyone" }
        let record = try SecretUseSamples.record(items: [
            (SecretUseSamples.firstID, good),
            (SecretUseSamples.firstID, notCanonical),
            (SecretUseSamples.firstID, wrongTag),
            (SecretUseSamples.firstID, extraKey),
            (SecretUseSamples.secondID, good),  // names the first request, not this one
            (SecretUseSamples.firstID, unknownCoverage),
            (nil, good),
            (SecretUseSamples.firstID, nil),
            (SecretUseSamples.firstID, good),  // a second item for one request
        ])
        let items = SecretUseCard.items(record, members: .oneFakeVault)
        #expect(items.map { $0.readable != nil } == [true, false, false, false, false, false, false, false, false])

    }

    /// The layer's parser refuses non-canonical bytes by itself.
    @Test func theParserRefusesBytesOutsideJCS() throws {
        let canonical = try SecretUseSamples.statement()
        #expect(try SecretUseStatement(bytes: canonical).agentID == "agent-A")
        var spaced = canonical
        spaced.insert(0x20, at: 1)
        #expect(throws: SecretReplyFault.malformed("statement")) { try SecretUseStatement(bytes: spaced) }
        let text = String(decoding: canonical, as: UTF8.self)
        let escaped = Data(text.replacingOccurrences(of: "/repos/a", with: "\\/repos\\/a").utf8)
        #expect(throws: SecretReplyFault.malformed("statement")) { try SecretUseStatement(bytes: escaped) }
    }
}

/// The agent is named by the statement's signed `agent_id`, from this phone's
/// own agent list, in all four cases. None hides Allow.
@MainActor
struct SecretUseAgentTests {
    private let directory = SecretUseSamples.directory()
    private func lookup(_ id: String) -> AgentCreatureDirectory.Entry? { directory.entry(agentID: id) }

    private func agent(_ statement: SecretUseStatement, _ lookup: (String) -> AgentCreatureDirectory.Entry?) -> SecretUseAgent {
        SecretUseCard.agent(agentID: statement.agentID, isWorker: statement.scope.kind == "worker", lookup: lookup)
    }

    @Test func aKnownAgentIsNamedFromTheAgentList() throws {
        let statement = try SecretUseStatement(bytes: SecretUseSamples.statement())
        let agent = agent(statement, lookup)
        #expect(agent.identity == .known(name: "ALF"))
        #expect(agent.title == "ALF")
        #expect(agent.note == nil)
    }

    @Test func theWorkerSamplesMatchTheirManifest() throws {
        let vectors = try SecretWorkerSamples.vectors()
        #expect(Set(vectors.compactMap { $0["case"] as? String }) == [
            "worker-local-v1", "worker-forwarded-v2", "worker-multi-host-v3", "worker-without-agent", "worker-grant-secret-list",
        ])
        let sums = try String(contentsOf: SecretWorkerSamples.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        #expect(sums == SecretWorkerSamples.digest + "  secret-worker-agent-v1.json\n")
    }

    @Test(arguments: ["worker-local-v1", "worker-forwarded-v2", "worker-multi-host-v3"])
    func aWorkerNamesItsHeadWithoutClaimingTheHeadAsked(_ name: String) throws {
        let creature = UIImage(systemName: "hare.fill")
        let directory = SecretUseSamples.directory(creature: creature)
        let bytes = try SecretWorkerSamples.statement(name)
        let vector = try SecretWorkerSamples.vector(name)
        #expect(SecretUseSamples.sha256(bytes) == vector["statement_sha256"] as? String)
        let statement = try SecretUseStatement(bytes: bytes)
        #expect(statement.scope.kind == "worker")
        #expect(statement.agentID == "agent_x")
        let agent = agent(statement) { directory.entry(agentID: $0) }
        #expect(agent.identity == .known(name: "ALF"))
        #expect(agent.title == "A worker of ALF")
        #expect(agent.asker.title == "A worker of ALF")
        #expect(agent.creature === creature)
        #expect(agent.tint == directory.entry(agentID: "agent_x")?.tint)
        let record = try SecretUseSamples.record(items: [(statement.requestID, bytes)])
        let members = statement.askingMemberID == nil ? SecretVaultMembers.oneFakeVault
            : SecretVaultMembers(memberIDs: [SecretForwardedVectors.askingMemberID, SecretForwardedVectors.homeMemberID])
        #expect(SecretUseCard.items(record, members: members).first?.statement == statement)
        let asker = SecretUseCard.asker(record, members: members) { directory.entry(agentID: $0) }
        #expect(asker.title == "A worker of ALF asks")
        #expect(asker.creature === creature)
        #expect(asker.tint == agent.tint)
    }

    @Test func anUnknownWorkerHeadIsNotPresentedAsTheWorkerID() throws {
        let bytes = try SecretWorkerSamples.statement()
        let statement = try SecretUseStatement(bytes: bytes)
        let unknown: (String) -> AgentCreatureDirectory.Entry? = { _ in nil }
        let agent = agent(statement, unknown)
        #expect(agent.title == "A worker of a Fonso this phone doesn't know")
        #expect(agent.creature == nil)
        #expect(agent.tint == .neutral)
        let record = try SecretUseSamples.record(items: [(statement.requestID, bytes)])
        #expect(SecretUseCard.asker(record, members: .oneFakeVault, lookup: unknown).title
            == "A worker of a Fonso this phone doesn't know asks")
    }

    @Test func aWorkerWithoutAnAgentKeepsTheUnnamedWording() throws {
        let bytes = try SecretWorkerSamples.statement("worker-without-agent")
        let vector = try SecretWorkerSamples.vector("worker-without-agent")
        #expect(SecretUseSamples.sha256(bytes) == vector["statement_sha256"] as? String)
        let statement = try SecretUseStatement(bytes: bytes)
        let agent = agent(statement, lookup)
        #expect(agent.title == "No Fonso was named")
        let record = try SecretUseSamples.record(items: [(statement.requestID, bytes)])
        #expect(SecretUseCard.asker(record, members: .oneFakeVault, lookup: lookup).title == "A Fonso asks")
    }

    @Test(arguments: [
        ("head", "head", "ALF asks"),
        ("worker", "worker", "A worker of ALF asks"),
        ("head", "worker", "A Fonso asks"),
        ("worker", "head", "A Fonso asks"),
        ("future-scope", "future-scope", "A Fonso asks"),
    ])
    func theTopBarNamesOnlyAUniformHeadOrWorkerScope(_ first: String, _ second: String, _ title: String) throws {
        func bytes(_ id: String, kind: String) throws -> Data {
            if kind == "worker" { return try SecretWorkerSamples.statement(requestID: id) }
            return try SecretUseSamples.statement { object in
                object["request_id"] = id
                object["agent_id"] = "agent_x"
                var scope = object["scope"] as? [String: Any] ?? [:]
                scope["kind"] = kind
                object["scope"] = scope
            }
        }
        let record = try SecretUseSamples.record(items: [
            (SecretUseSamples.firstID, bytes(SecretUseSamples.firstID, kind: first)),
            (SecretUseSamples.secondID, bytes(SecretUseSamples.secondID, kind: second)),
        ])
        let asker = SecretUseCard.asker(record, members: .oneFakeVault, lookup: lookup)
        #expect(SecretUseCard.items(record, members: .oneFakeVault).allSatisfy { $0.readable != nil })
        #expect(asker.title == title)
        #expect(asker.tint == (title == "A Fonso asks" ? .neutral : directory.entry(agentID: "agent_x")?.tint))
    }

    @Test func anUnknownIDIsShownRaw() throws {
        let statement = try SecretUseStatement(bytes: SecretUseSamples.statement { $0["agent_id"] = "agent-Q" })
        let agent = agent(statement, lookup)
        #expect(agent.identity == .unknown(id: "agent-Q"))
        #expect(agent.title == "agent-Q")
        #expect(agent.note == "Not one of your Fonsos.")
    }

    @Test func aNullIDSaysNoAgentWasNamed() throws {
        let statement = try SecretUseStatement(bytes: SecretUseSamples.statement { $0["agent_id"] = NSNull() })
        let agent = agent(statement, lookup)
        #expect(agent.identity == .unnamed)
        #expect(agent.title == "No Fonso was named")
    }
}

/// Cingulate's v2 `secret_use` samples, pinned byte for byte.
struct SecretUseV2SampleTests {
    /// `SHA256SUMS` is the file the producer published, every file in the
    /// folder is listed in it and matches its listed hash, and it lists the
    /// vault vector file under the digest the vault published for it.
    @Test func theSamplesArePinnedByteForByte() throws {
        let sums = try SecretUseV2Samples.bytes("SHA256SUMS")
        #expect(SecretUseSamples.sha256(sums) == SecretUseV2Samples.sumsSHA256)
        let listed = Dictionary(uniqueKeysWithValues: String(decoding: sums, as: UTF8.self)
            .split(separator: "\n").map { line in
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                return (String(parts[1]), String(parts[0]))
            })
        let files = try FileManager.default.contentsOfDirectory(atPath: SecretUseV2Samples.folder.path)
            .filter { $0 != "SHA256SUMS" }
        #expect(Set(files) == Set(listed.keys), "a file is missing from the folder or from SHA256SUMS")
        #expect(listed.count == 9)
        for (name, digest) in listed {
            #expect(SecretUseSamples.sha256(try SecretUseV2Samples.bytes(name)) == digest, "\(name)")
        }
        #expect(listed["secret-approval-v2.json"] == SecretForwardedVectors.use.sha256)
    }

    /// Both served cards decode through the production reply path, and each
    /// item carries the vault's statement bytes unchanged.
    @Test func theServedCardsCarryTheVaultsStatements() throws {
        let vectors = try SecretForwardedVectors.cases(SecretForwardedVectors.use)
        let single = try SecretUseV2Samples.record("single-phone-get.json")
        #expect(single.isSecretUse)
        #expect(single.secretUseItems?.map(\.statementB64URL) == [Base64URL.encode(vectors[0].bytes)])
        let batch = try SecretUseV2Samples.record("batch-phone-get.json")
        #expect(batch.secretUseItems?.map(\.requestID) == vectors.map(\.requestID))
        #expect(batch.secretUseItems?.map(\.statementB64URL) == vectors.map { Base64URL.encode($0.bytes) })
    }
}
