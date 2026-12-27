import Foundation
import SubcFed
import Testing
@testable import Alfonso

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

/// The card is read strictly, through the app's own reply path and decoder,
/// and any part that doesn't match makes the whole card unreadable.
@MainActor
struct FlowSecretsParseTests {
    /// The served card reads in full: the flow's signed identity and one item
    /// per secret, each from its own statement.
    @Test func theServedCardReads() throws {
        let record = try FlowSecretsSamples.phoneRecord()
        #expect(record.kind == "flow_install")
        #expect(record.isFlowInstallSecrets)
        #expect(!record.isSecretUse)
        let summary = try #require(FlowSecretsCard.summary(record, members: .oneFakeVault))
        let entries = try #require(record.flowSecrets?.entries)
        let statements = try entries.map { entry in
            try SecretFlowStatement(bytes: #require(entry.statementB64URL.flatMap(Base64URL.decode)))
        }
        let identity = try SecretFlowIdentity.sample
        #expect(summary.flow == identity)
        #expect(statements.map(\.memberID) == Array(repeating: SecretFakeVault.memberID, count: 2))
        #expect(entries.map(\.requestID) == [FlowSecretsSamples.firstID, FlowSecretsSamples.secondID])
        #expect(statements.map(\.entry.name) == ["key", "other-key"])
        #expect(statements.allSatisfy {
            $0.use == .apiKey(host: "x.test", pathPrefix: "/repos/a", location: "header:X-Api-Key", methods: ["GET"])
        })
        #expect(summary.expiresAtMs == 1_700_000_600_000)
    }
    /// A statement whose flow names version 8 on a card for version 7.
    @Test func aMismatchedFlowIsUnreadable() throws {
        try expectUnreadable(try FlowSecretsSamples.record(withSecretsOf: "mismatched-flow.json"))
        // Each field is compared on its own.
        for (key, value) in [("flow_id", "other-flow"), ("install_id", "install-B"),
                             ("code_hash", String(repeating: "f", count: 64))] as [(String, Any)] {
            let statement = try FlowSecretsSamples.statement { object in
                var flow = object["flow"] as? [String: Any] ?? [:]
                flow[key] = value
                object["flow"] = flow
            }
            try expectUnreadable(try FlowSecretsSamples.record { body in
                body["secrets"] = FlowSecretsSamples.entries([(FlowSecretsSamples.firstID, statement)])
            })
        }
    }

    /// Durations other than exactly `["version"]`.
    @Test func wrongDurationsAreUnreadable() throws {
        try expectUnreadable(try FlowSecretsSamples.record(withSecretsOf: "wrong-durations.json"))
        for durations in [["version", "version"], ["permanent"], [], ["version", "permanent"]] {
            let statement = try FlowSecretsSamples.statement { $0["durations"] = durations }
            try expectUnreadable(try FlowSecretsSamples.record { body in
                body["secrets"] = FlowSecretsSamples.entries([(FlowSecretsSamples.firstID, statement)])
            })
        }
    }

    /// Seventeen entries, whether they share a request id (Cingulate's
    /// sample) or each name their own; sixteen distinct ones are readable.
    @Test func seventeenEntriesAreUnreadable() throws {
        try expectUnreadable(try FlowSecretsSamples.record(withSecretsOf: "seventeen-entries.json"))
        func card(_ count: Int) throws -> ElicitationRecord {
            let items = try (1...count).map { n in
                let id = FlowSecretsSamples.requestID(n)
                return (id, try FlowSecretsSamples.statement { $0["request_id"] = id })
            }
            return try FlowSecretsSamples.record { $0["secrets"] = FlowSecretsSamples.entries(items) }
        }
        try expectUnreadable(try card(17))
        #expect(FlowSecretsCard.summary(try card(16), members: .oneFakeVault) != nil)
    }

    /// Two entries for one request, no entries, a missing identity, an entry
    /// naming another statement's request, a statement that isn't JCS, an
    /// agent's statement, and two vaults on one card.
    @Test func everyOtherMismatchIsUnreadable() throws {
        try expectUnreadable(try FlowSecretsSamples.record(withSecretsOf: "duplicate-request.json"))
        try expectUnreadable(try FlowSecretsSamples.record { $0["secrets"] = [] })
        try expectUnreadable(try FlowSecretsSamples.record { $0["secrets"] = "none" })
        try expectUnreadable(try FlowSecretsSamples.record { $0["flow_identity"] = nil })
        try expectUnreadable(try FlowSecretsSamples.record { body in
            var identity = body["flow_identity"] as? [String: Any] ?? [:]
            identity["version"] = 0
            body["flow_identity"] = identity
        })
        let first = try FlowSecretsSamples.statement()
        try expectUnreadable(try FlowSecretsSamples.record { body in
            body["secrets"] = FlowSecretsSamples.entries([(FlowSecretsSamples.secondID, first)])
        })
        var pretty = try FlowSecretsSamples.statementObject()
        pretty["request_id"] = FlowSecretsSamples.firstID
        let notCanonical = try JSONSerialization.data(withJSONObject: pretty, options: [.prettyPrinted])
        try expectUnreadable(try FlowSecretsSamples.record { body in
            body["secrets"] = FlowSecretsSamples.entries([(FlowSecretsSamples.firstID, notCanonical)])
        })
        let agentStatement = try SecretVectors.cases()[0].statementBytes[0]
        try expectUnreadable(try FlowSecretsSamples.record { body in
            body["secrets"] = FlowSecretsSamples.entries([(FlowSecretsSamples.firstID, agentStatement)])
        })
        let otherVault = try FlowSecretsSamples.statement { object in
            object["request_id"] = FlowSecretsSamples.secondID
            object["member_id"] = "fed-computer:33333333333333333333333333333333"
        }
        try expectUnreadable(try FlowSecretsSamples.record { body in
            body["secrets"] = FlowSecretsSamples.entries([
                (FlowSecretsSamples.firstID, first), (FlowSecretsSamples.secondID, otherVault),
            ])
        })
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

    private func expectUnreadable(
        _ record: ElicitationRecord, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        #expect(record.isFlowInstallSecrets, sourceLocation: sourceLocation)
        #expect(FlowSecretsCard.summary(record, members: .oneFakeVault) == nil, sourceLocation: sourceLocation)
    }
}

extension SecretFlowIdentity {
    /// The identity every sample names.
    static var sample: SecretFlowIdentity {
        get throws {
            try SecretFlowIdentity(object: [
                "flow_id": "daily-fetch", "version": 7, "install_id": "install-A",
                "code_hash": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            ] as [String: Any])
        }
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
