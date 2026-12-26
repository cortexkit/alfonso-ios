import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The vault's recorded `secret.request_flow_approval` calls, made with its
/// fleet mode on and off, replayed through the phone's own readers. The vault
/// recorded these bytes from its real handlers, so they are the independent
/// reference: every value below is read from a sample, never written here.
enum FlowRequestFleetSamples {
    static let folder = SecretFleetReaderSamples.taggedFolder

    /// The SHA-256 of each file as copied from claustrum's
    /// `secret-fleet-readers-v1` tag. The tag carries no SHA256SUMS, so the
    /// copy is pinned here.
    static let sha256: [String: String] = [
        "README.md": "afb6a2b028d1a37146b0d2ad2d16f6e4034da8b23f716d7116bcea442799cea2",
        "approve-envelopes.json": "3d0976c45747a2eb545aaf6fd8ad068ba323005de101bb7edd98b54f95835042",
        "card-answers.json": "8143724d8f9f9b0f629f6db2e27bd33820ba97519ca881eba24fdffd5b3b7b06",
        "check.rs": "64e52443753ae7c484de8324e86b78c9880e9fb9007ee867e4e776453c0829ec",
        "flow-requests.json": "4bcdd8d407e6af22ff794a6623079c5e5fc697c2239a6961cd6e902750e25179",
        "removals.json": "22d19cd146e3f33d1d950da1ca60fea2685cb8e24eb5eb6d7bfe92de6913e3dc",
        "switch-cards.json": "3741bfff40612a38288bb3dcb7b37eb3ba0b057b09f93f0f4d75387fdf41f8f4",
    ]

    /// The calls recorded for one case of `flow-requests.json` in one vault
    /// mode, in the order they were made.
    static func calls(_ name: String, mode: String, folder: URL = SecretFleetReaderSamples.folder) throws -> [[String: Any]] {
        let bytes = try Data(contentsOf: folder.appendingPathComponent("flow-requests.json"))
        let cases = try #require(try JSONSerialization.jsonObject(with: bytes) as? [[String: Any]])
        let matching = cases.filter { $0["case"] as? String == name && $0["mode"] as? String == mode }
        try #require(matching.count == 1, "\(name) in \(mode) mode")
        return try #require(matching[0]["calls"] as? [[String: Any]])
    }

    static func object(_ value: Any?, _ label: String) throws -> [String: Any] {
        try #require(value as? [String: Any], "\(label)")
    }

    static func integer(_ value: Any?) -> Int64? {
        (value as? NSNumber)?.int64Value
    }

    static func base64URL(_ value: Any?) throws -> Data {
        try #require((value as? String).flatMap(Base64URL.decode))
    }

    /// Compares a flow identity the phone read with a recorded flow or holder
    /// object, member by member. A holder object carries more members
    /// (`kind`, `machine_id`); only the four that name the install are compared.
    static func expect(_ flow: SecretFlowIdentity, equals value: Any?, _ label: String) throws {
        let object = try self.object(value, label)
        #expect(flow.flowID == object["flow_id"] as? String, "\(label)")
        #expect(flow.installID == object["install_id"] as? String, "\(label)")
        #expect(flow.version == integer(object["version"]), "\(label)")
        #expect(flow.codeHash == object["code_hash"] as? String, "\(label)")
    }

    /// Reads a reply's connection statement with the phone's statement reader
    /// and checks every field against the statement's own JSON, the reply
    /// that carried it and the request that asked for it.
    static func connectStatement(_ call: [String: Any], _ label: String) throws -> (SecretFlowStatement, Data) {
        #expect(call["method"] as? String == "secret.request_flow_approval", "\(label)")
        let request = try object(call["request"], label)
        let reply = try object(call["reply"], label)
        #expect(reply["status"] as? String == "approval_required", "\(label)")
        let bytes = try base64URL(reply["statement_b64url"])
        let statement = try SecretFlowStatement(bytes: bytes)
        let root = try SecretStatementReader.object(bytes)

        #expect(root["v"] as? String == SecretFlowStatement.connectTag, "\(label)")
        #expect(statement.requestID == root["request_id"] as? String, "\(label)")
        #expect(statement.requestID == reply["request_id"] as? String, "\(label)")
        #expect(statement.memberID == root["member_id"] as? String, "\(label)")
        #expect(statement.askingMemberID == nil, "\(label)")
        #expect(statement.requestExpiresAtMillis == integer(root["request_expires_at_ms"]), "\(label)")
        #expect(statement.requestExpiresAtMillis == integer(reply["expires_at_ms"]), "\(label)")
        #expect(root["durations"] as? [String] == [SecretModule.Duration.version.rawValue], "\(label)")
        try expect(statement.flow, equals: root["flow"], label)
        try expect(statement.flow, equals: request["flow"], label)

        let connect = try object(root["connect"], label)
        let connectRef = try #require(connect["connect_ref"] as? String)
        let name = try #require(connect["name"] as? String)
        let provider = try #require(connect["provider"] as? String)
        #expect(statement.entry == .connect(connectRef: connectRef, name: name, provider: provider), "\(label)")
        #expect(connectRef == request["connect_ref"] as? String, "\(label)")
        #expect(name == request["name"] as? String, "\(label)")
        #expect(provider == request["provider"] as? String, "\(label)")

        let use = try object(root["use"], label)
        let host = try #require(use["host"] as? String)
        let pathPrefix = try #require(use["path_prefix"] as? String)
        let location = try #require(use["location"] as? String)
        let methods = try #require(use["methods"] as? [String])
        #expect(statement.use == .apiKey(host: host, pathPrefix: pathPrefix, location: location, methods: methods), "\(label)")
        let target = try object(request["target"], label)
        #expect(host == target["host"] as? String, "\(label)")
        #expect(pathPrefix == target["path"] as? String, "\(label)")
        #expect(methods == request["methods"] as? [String], "\(label)")
        return (statement, bytes)
    }

    /// Checks a saved-key reply's signed grant record against the reply that
    /// carried it. SignedKit reads it when it stands on a card
    /// (`FlowGrantFleetReplayTests`).
    static func checkGrantRecord(_ call: [String: Any], _ label: String) throws {
        #expect(call["method"] as? String == "secret.request_flow_approval", "\(label)")
        let reply = try object(call["reply"], label)
        let holder = try object(try object(reply["binding"], label)["holder"], label)
        let served = try #require(SignedPermission.Served(reply["grant"]), "\(label)")
        let record = try object(JSONSerialization.jsonObject(with: served.record), label)
        #expect(record["issuer"] as? String == "claustrum", "\(label)")
        #expect(record["computers"] as? [String] == (holder["machine_id"] as? String).map { [$0] }, "\(label)")
        #expect(integer(record["deliver_until_ms"]) == integer(reply["deliver_until_ms"]), "\(label)")
        #expect(record["payload_digest"] as? String == served.payloadDigest, "\(label)")
    }
}

struct FlowRequestFleetReplayTests {
    private typealias Samples = FlowRequestFleetSamples

    @Test func theFolderHoldsExactlyThePinnedCopyOfTheTag() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: Samples.folder.path).sorted()
        #expect(names == Samples.sha256.keys.sorted())
        for (name, expected) in Samples.sha256 {
            let bytes = try Data(contentsOf: Samples.folder.appendingPathComponent(name))
            #expect(Hex.lowercase(Data(SHA256.hash(data: bytes))) == expected, "\(name)")
        }
    }

    @Test func aConnectionItemReadsAsTodaysConnectStatementInBothModes() throws {
        let fleetCalls = try Samples.calls("connection-item", mode: "fleet", folder: Samples.folder)
        let forwardedCalls = try Samples.calls("connection-item", mode: "forwarded")
        let declaredCalls = try Samples.calls("declared-connection-only", mode: "fleet", folder: Samples.folder)
        try #require(fleetCalls.count == 1 && forwardedCalls.count == 1 && declaredCalls.count == 1)
        let (fleet, _) = try Samples.connectStatement(fleetCalls[0], "connection-item fleet")
        let (forwarded, _) = try Samples.connectStatement(forwardedCalls[0], "connection-item forwarded")
        let (declared, _) = try Samples.connectStatement(declaredCalls[0], "declared-connection-only fleet")

        // Switching the vault to fleet mode changes only the request's id and times.
        for other in [forwarded, declared] {
            #expect(other.memberID == fleet.memberID)
            #expect(other.askingMemberID == fleet.askingMemberID)
            #expect(other.flow == fleet.flow)
            #expect(other.entry == fleet.entry)
            #expect(other.use == fleet.use)
        }
    }

    @Test func aForwardedVaultIgnoresTheClientFeaturesMember() throws {
        let calls = try Samples.calls("member-present", mode: "forwarded")
        try #require(calls.count == 1)
        let request = try Samples.object(calls[0]["request"], "request")
        let reply = try Samples.object(calls[0]["reply"], "reply")
        #expect(request["client_features"] as? [String] == ["flow-install-grants"])
        #expect(reply["status"] as? String == "approval_required")
        #expect(reply["grant"] == nil && reply["binding"] == nil)

        let bytes = try Samples.base64URL(reply["statement_b64url"])
        let statement = try SecretFlowStatement(bytes: bytes)
        let root = try SecretStatementReader.object(bytes)
        #expect(root["v"] as? String == SecretFlowStatement.tag)
        #expect(statement.requestID == reply["request_id"] as? String)
        #expect(statement.requestExpiresAtMillis == Samples.integer(reply["expires_at_ms"]))
        #expect(statement.memberID == root["member_id"] as? String)
        #expect(statement.askingMemberID == nil)
        try Samples.expect(statement.flow, equals: request["flow"], "member-present")
        let secret = try Samples.object(root["secret"], "secret")
        let expectedSecret = SecretStatementSecret(
            name: try #require(secret["name"] as? String), kind: try #require(secret["kind"] as? String),
            incarnation: try #require(secret["incarnation"] as? String))
        #expect(statement.entry == .secret(expectedSecret))
        #expect(statement.entry.name == request["name"] as? String)
        let use = try Samples.object(root["use"], "use")
        let target = try Samples.object(request["target"], "target")
        let expectedUse = SecretFlowStatement.Use.apiKey(
            host: try #require(target["host"] as? String), pathPrefix: try #require(target["path"] as? String),
            location: try #require(use["location"] as? String), methods: try #require(request["methods"] as? [String]))
        #expect(statement.use == expectedUse)
        #expect(use["host"] as? String == target["host"] as? String)
        #expect(use["path_prefix"] as? String == target["path"] as? String)
        #expect(use["methods"] as? [String] == request["methods"] as? [String])
    }

    @Test func aMixedBatchReadsItsGrantAndItsStatementAndThePhoneApprovesTheStatement() async throws {
        // The tagged vault still serves v1 here; the fleet v2.1 mixed cards are replayed in FleetConnectVaultTests.
        let calls = try Samples.calls("mixed-flow-and-connection-batch", mode: "fleet", folder: Samples.folder)
        try #require(calls.count == 3)

        // The saved-key item: a signed fleet grant row.
        try Samples.checkGrantRecord(calls[0], "mixed saved key")
        let binding = try Samples.object(try Samples.object(calls[0]["reply"], "reply")["binding"], "binding")

        // The connection item: today's connect statement, for the same install.
        let (statement, bytes) = try Samples.connectStatement(calls[1], "mixed connection")
        try Samples.expect(statement.flow, equals: binding["holder"], "mixed holder")

        // The phone's approval of that statement, for the installed version.
        #expect(calls[2]["method"] as? String == "secret.approve")
        let approveRequest = try Samples.object(calls[2]["request"], "approve request")
        let recorded = try Samples.base64URL(approveRequest["envelope_b64url"])
        let recordedObject = try SecretStatementReader.object(recorded)
        let issuedAt = try #require(Samples.integer(recordedObject["issued_at_ms"]))
        let fingerprint = try #require(recordedObject["device_fingerprint"] as? String)
        let clock: @Sendable () -> Date = { Date(timeIntervalSince1970: Double(issuedAt) / 1000) }
        let request = SecretUseRequest(
            requestID: statement.requestID, statement: bytes, expiresAtMillis: statement.requestExpiresAtMillis)
        #expect(request.statementSHA256 == Hex.lowercase(Data(SHA256.hash(data: bytes))))
        #expect(SecretApprovalDispatchCheck(requests: [request], duration: .version, clock: clock).currentFault == nil)

        // The recorded issue time and device fingerprint are injected, so every
        // other member must come out byte for byte as the vault recorded it.
        let signed = try await SecretApproval(
            signer: SecretSoftwareSigner(seed: Data(repeating: 7, count: 32)),
            deviceFingerprint: fingerprint, clock: clock
        ).approve([request], duration: .version, cardRef: nil, reason: "Approve")
        #expect(signed.envelope == recorded)
        let items = try #require(recordedObject["items"] as? [[String: Any]])
        #expect(items.count == 1)
        #expect(items.first?["request_id"] as? String == statement.requestID)
        #expect(items.first?["statement_sha256"] as? String == request.statementSHA256)

        // The vault's answer to that approval.
        let reply = try JSONSerialization.data(withJSONObject: try Samples.object(calls[2]["reply"], "approve reply"))
        let results = try SecretReply.results(from: reply)
        #expect(results == [SecretItemResult(requestID: statement.requestID, outcome: .granted)])
    }

    @Test func automationsDeclaredGrantReadsAndItsUndeclaredRequestIsRefused() throws {
        let declared = try Samples.calls("declared", mode: "fleet")
        try #require(declared.count == 1)
        try Samples.checkGrantRecord(declared[0], "declared")

        let refused = try Samples.calls("undeclared-refused", mode: "fleet")
        try #require(refused.count == 1)
        let reply = try Samples.object(refused[0]["reply"], "reply")
        let error = try Samples.object(reply["error"], "error")
        #expect(error["code"] as? String == "client_feature_required")
        let detail = try Samples.object(error["detail"], "detail")
        #expect(detail["feature"] is String)
    }
}
