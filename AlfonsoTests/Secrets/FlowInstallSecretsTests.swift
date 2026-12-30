import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Cingulate's flow-install secret samples, pinned byte for byte.
struct FlowSecretsSampleTests {
    /// `SHA256SUMS` is the file the producer published, every file in the
    /// folder is listed in it, and each matches its listed hash.
    @Test func theSamplesArePinnedByteForByte() throws {
        let sums = try FlowSecretsSamples.bytes("SHA256SUMS")
        #expect(FlowSecretsSamples.sha256(sums) == FlowSecretsSamples.sumsSHA256)
        let listed = Dictionary(uniqueKeysWithValues: String(decoding: sums, as: UTF8.self)
            .split(separator: "\n").map { line in
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                return (String(parts[1]), String(parts[0]))
            })
        let files = try FileManager.default.contentsOfDirectory(atPath: FlowSecretsSamples.folder.path)
            .filter { $0 != "SHA256SUMS" }
        #expect(Set(files) == Set(listed.keys), "a file is missing from the folder or from SHA256SUMS")
        #expect(listed.count == 15)
        for (name, digest) in listed {
            #expect(FlowSecretsSamples.sha256(try FlowSecretsSamples.bytes(name)) == digest, "\(name)")
        }
    }
}

/// A served card carries the complete statements that the vault wrote for the automation.
@MainActor
struct FlowSecretsParseTests {
    /// The card shows the flow's signed identity and carries one statement per secret.
    @Test func theServedCardReads() throws {
        let record = try FlowSecretsSamples.phoneRecord()
        #expect(record.kind == "flow_install")
        #expect(record.isFlowInstallSecrets)
        #expect(!record.isSecretUse)
        let row = try #require(AgentPagePresentation.attentionApprovals(consents: [record], unreadable: [],
            directory: AgentCreatureDirectory(), members: .oneFakeVault, computerNames: ["Studio"]).first)
        let entries = try #require(record.flowSecrets?.entries)
        let statements = try entries.map { entry in
            try SecretFlowStatement(bytes: #require(entry.statementB64URL.flatMap(Base64URL.decode)))
        }
        let identity = try SecretFlowIdentity.sample
        #expect(statements.allSatisfy { $0.flow == identity })
        #expect(row.question == "Install the automation “daily-fetch”?")
        #expect(statements.map(\.memberID) == Array(repeating: SecretFakeVault.memberID, count: 2))
        #expect(entries.map(\.requestID) == [FlowSecretsSamples.firstID, FlowSecretsSamples.secondID])
        #expect(statements.map(\.entry.name) == ["key", "other-key"])
        #expect(statements.allSatisfy {
            $0.use == .apiKey(host: "x.test", pathPrefix: "/repos/a", location: "header:X-Api-Key", methods: ["GET"])
        })
        #expect(row.approvalExpiry == 1_700_000_600_000)
    }
    /// The automation statement parser on its own: methods must be uppercase,
    /// sorted and unrepeated, and a login carries none.
    @Test func theParserChecksMethods() throws {
        #expect(throws: Never.self) { try SecretFlowStatement(bytes: FlowSecretsSamples.statement()) }
        for methods in [[], ["get"], ["POST", "GET"], ["GET", "GET"], [String(repeating: "A", count: 17)]] {
            let bytes = try FlowSecretsSamples.statement { object in
                var use = object["use"] as? [String: Any] ?? [:]
                use["methods"] = methods
                object["use"] = use
            }
            #expect(throws: SecretReplyFault.malformed("use")) { try SecretFlowStatement(bytes: bytes) }
        }
        let loginWithMethods = try FlowSecretsSamples.statement { object in
            object["secret"] = ["name": "login", "kind": "site_login", "incarnation": "fedcba9876543210fedcba9876543210"]
            object["use"] = ["origin": "https://x.test", "methods": ["GET"]]
        }
        #expect(throws: SecretReplyFault.malformed("use")) { try SecretFlowStatement(bytes: loginWithMethods) }
    }

}

/// Cingulate's v2 flow-install secret samples, pinned byte for byte.
struct FlowSecretsV2SampleTests {
    /// `SHA256SUMS` is the file the producer published, every file in the
    /// folder is listed in it and matches its listed hash, and it lists the
    /// vault vector file under the digest the vault published for it.
    @Test func theSamplesArePinnedByteForByte() throws {
        let sums = try FlowSecretsV2Samples.bytes("SHA256SUMS")
        #expect(FlowSecretsSamples.sha256(sums) == FlowSecretsV2Samples.sumsSHA256)
        let listed = Dictionary(uniqueKeysWithValues: String(decoding: sums, as: UTF8.self)
            .split(separator: "\n").map { line in
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                return (String(parts[1]), String(parts[0]))
            })
        let files = try FileManager.default.contentsOfDirectory(atPath: FlowSecretsV2Samples.folder.path)
            .filter { $0 != "SHA256SUMS" }
        #expect(Set(files) == Set(listed.keys), "a file is missing from the folder or from SHA256SUMS")
        #expect(listed.count == 7)
        for (name, digest) in listed {
            #expect(FlowSecretsSamples.sha256(try FlowSecretsV2Samples.bytes(name)) == digest, "\(name)")
        }
        #expect(listed["secret-flow-approval-v2.json"] == SecretForwardedVectors.flow.sha256)
    }

    /// The served card decodes through the production reply path and carries
    /// the vault's statement bytes unchanged.
    @Test func theServedCardCarriesTheVaultsStatements() throws {
        let record = try FlowSecretsV2Samples.phoneRecord()
        #expect(record.isFlowInstallSecrets)
        let vectors = try SecretForwardedVectors.cases(SecretForwardedVectors.flow)
        #expect(record.flowSecrets?.entries?.map(\.statementB64URL) == vectors.map { Base64URL.encode($0.bytes) })
    }
}
