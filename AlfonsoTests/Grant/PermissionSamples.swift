import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Draws a permission as its computer does, for a card that no computer has recorded. The app only compares such a drawing
/// with what is signed, so a mistake here makes a card that nobody can allow.
enum DrawnPermission {
    typealias Object = [String: Any]

    struct Names {
        typealias Name = (name: String, source: String)
        var computers: [String: Name] = [:]
        var holders: [String: Name] = [:]
        var subjects: [String: Name] = [:]
    }

    static func card(_ payload: Object, names: Names = .init()) throws -> Object {
        let rows = try #require(payload["rows"] as? [Object])
        let listed = try #require(payload["computers"] as? [String])
        let flows = rows.compactMap { ($0["holder"] as? Object)?["machine_id"] as? String }
        let programs = rows.compactMap { (($0["subject"] as? Object)?["destination"] as? Object)?["machine_id"] as? String }
        let all = Set(listed + flows + programs)
        func short(_ id: String) -> String {
            var length = 8
            while all.contains(where: { $0 != id && $0.hasPrefix(id.prefix(length)) }) { length += 1 }
            return String(id.prefix(length))
        }
        func computer(_ id: String) -> Object {
            let name = names.computers[id] ?? ("Unknown computer ‹\(short(id))›", "unknown")
            return ["name": name.name, "name_source": name.source]
        }
        let shown = listed.map { computer($0)["name"] as? String }
        let drawn = try rows.map { try row($0, names: names, computer: computer) }
        let bots = rows.allSatisfy { ($0["subject"] as? Object)?["kind"] as? String == "bot" }
        let title = switch payload["decision"] as? String {
        case "install": "Install this?"
        case "install_and_use": "Install and allow this access?"
        case "keep_existing": bots ? "Keep what your bots can do today?" : "Keep these permissions?"
        default: "Allow this access?"
        }
        let same: [String: Any] = payload.filter { ["decision", "expires_at_ms", "replaces"].contains($0.key) }
        return same.merging([
            "title": title, "rows": drawn.map(\.shown),
            "computers": listed.enumerated().map { index, id in
                computer(id).merging(["machine_id": id, "short_id": short(id),
                                      "clash": shown.filter { $0 == shown[index] }.count > 1]) { one, _ in one }
            },
            "expert": payload.filter { ["issuer", "grant_id"].contains($0.key) }.merging(["rows": drawn.map(\.expert)]) { $1 },
        ] as Object) { $1 }
    }

    private static func row(_ row: Object, names: Names, computer: (String) -> Object) throws -> (shown: Object, expert: Object) {
        let signed = try #require(row["holder"] as? Object)
        let kind = try #require(signed["kind"] as? String)
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "|", with: "%7C").replacingOccurrences(of: "*", with: "%2A")
        }
        func named(_ id: String, _ name: Names.Name?) -> Object {
            ["id": id, "name": name?.name ?? id, "name_source": name?.source ?? "unknown"]
        }
        var holder: Object
        var key: String
        switch kind {
        case "computer":
            holder = ["id": "computer", "name": "This computer", "name_source": "fixed"]
            key = "computer"
        case "flow":
            let id = try #require(signed["flow_id"] as? String)
            let (machine, install) = try (#require(signed["machine_id"] as? String), #require(signed["install_id"] as? String))
            let (version, code) = try (#require(signed["version"]), #require(signed["code_hash"] as? String))
            holder = ["id": id, "name": id, "name_source": "payload", "flow": [
                "machine_id": machine, "computer": computer(machine), "flow_id": id, "install_id": install, "version": version,
                "code_hash_short": String(code.prefix(12)),
            ] as Object]
            let ids = [id, install].map { escaped($0).replacingOccurrences(of: ":", with: "%3A") }
            key = "flow:\(machine):\(ids[0]):\(ids[1]):\(version):\(code)"
        default:
            let member = ["agent": "agent_id", "project": "project_root", "package": "name"][kind] ?? ""
            let id = try #require(signed[member] as? String)
            holder = named(id, names.holders[id])
            if let workers = signed["workers"] { holder["workers"] = workers }
            key = (signed["workers"] as? Bool == true ? "agent+workers:" : "\(kind):") + escaped(id)
        }
        let what = try #require(row["subject"] as? Object)
        let (subjectKind, subjectID) = try (#require(what["kind"] as? String), #require(what["id"] as? String))
        var subject = subjectKind == "secret" ? ["id": subjectID, "name": "Secret \(subjectID)", "name_source": "payload"]
            : named(subjectID, names.subjects[subjectID])
        if let destination = what["destination"] as? Object {
            let use = try #require(destination["use"] as? Object)
            let rules = use["rules"] as? [[String: String]] ?? [use.compactMapValues { $0 as? String }]
            subject["destination"] = destination
            if let machine = destination["machine_id"] as? String {
                subject["destination_computer"] = computer(machine)
                subject["destination_line"] = "Used by sudo on \(computer(machine)["name"] ?? "")"
            } else if destination["kind"] as? String == "site_login" {
                let origins = try use["origins"] as? [String] ?? [#require(use["origin"] as? String)]
                subject["destination_line"] = "Sent only to " + origins.joined(separator: ", ")
            } else {
                subject["destination_line"] = "Sent only to "
                    + rules.map { ($0["host"] ?? "") + ($0["path_prefix"] ?? "") }.joined(separator: ", ")
            }
        }
        let resource = row["resource"] as? Object
        key += "|\(subjectKind):\(escaped(subjectID))|"
        key += resource.map { "\($0["kind"] ?? ""):\(escaped($0["key"] as? String ?? ""))" } ?? "*"
        let (groups, actions) = (row["groups"] as? [Object] ?? [], row["actions"] as? [Object] ?? [])
        func labels(_ effect: String) -> [Any] { (groups + actions).filter { $0["effect"] as? String == effect }.compactMap { $0["label"] } }
        var shown: Object = [
            "row_key": key, "holder": holder, "subject": subject,
            "resource": resource.map { ["key": $0["key"], "label": $0["label"]].compactMapValues(\.self) as Any } ?? NSNull(),
            "reads": labels("read"), "changes": labels("change"), "sends": labels("send"),
        ]
        var expert: Object = ["row_key": key, "actions": actions.map { ["id": $0["id"], "definition_digest": $0["definition_digest"]]
                .compactMapValues(\.self) }]
        if !groups.isEmpty {
            shown["groups"] = groups.map { ["label": $0["label"], "effect": $0["effect"]].compactMapValues(\.self) }
            expert["groups"] = groups.map { ["id": $0["id"], "digest": $0["digest"]].compactMapValues(\.self) }
        }
        if let methods = row["methods"] { shown["methods"] = methods }
        return (shown, expert)
    }
}

/// Permission cards made from the owner's recorded payloads, with one thing changed at a time.
struct BatchFixtures {
    typealias Object = [String: Any]

    static let start: Int64 = 1_800_000_000_000
    let firstComputer = "10000000000000000000000000000000"
    let secondComputer = "20000000000000000000000000000000"
    let deadline: Int64 = 1_800_000_100_000
    let outer: Object
    let payloads: [String: Object]

    init() throws {
        let single = try #require(Self.vectors("grant-card-v2.1/cases.json").first {
            $0["case"] as? String == "keep-existing-37-rows"
        })
        let get = try #require(single["get"] as? Object)
        let reply = try #require(get["reply"] as? Object)
        var wire = try #require(reply["result"] as? Object)
        wire["expiresAtMs"] = deadline
        outer = wire
        var payloads: [String: Object] = [:]
        for vector in try Self.vectors("grant-secrets-v1/valid.json") {
            let name = try #require(vector["case"] as? String)
            let text = try #require(vector["payload_utf8"] as? String)
            payloads[name] = try Self.object(Data(text.utf8))
        }
        self.payloads = payloads
    }

    static func object(_ bytes: Data) throws -> Object {
        try #require(try JSONSerialization.jsonObject(with: bytes) as? Object)
    }

    static func vectors(_ path: String) throws -> [Object] {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let root = try object(Data(contentsOf: directory.appendingPathComponent("Fixtures/\(path)")))
        return try #require(root["cases"] as? [Object])
    }

    func hexID(_ index: Int) -> String { String(format: "%032x", index) }

    /// The three members of a permission on a card. The record is made for exactly this payload.
    static func signed(_ payload: Object, fleetID: String = String(repeating: "f", count: 32), recordIssuer: String? = nil,
                       issuedAtMs: Int64 = start, deliverUntilMs: Int64 = start + 600_000,
                       names: DrawnPermission.Names = .init()) throws -> Object {
        let payloadBytes = try #require(SecretCanonicalJSON.encode(payload))
        let record: [String: Any?] = [
            "kind": "fleet-grant/v1", "id": payload["grant_id"], "fleet_id": fleetID,
            "issuer": recordIssuer ?? payload["issuer"], "computers": payload["computers"],
            "payload_digest": Hex.lowercase(Data(SHA256.hash(data: payloadBytes))),
            "issued_at_ms": issuedAtMs, "deliver_until_ms": deliverUntilMs,
        ]
        let recordBytes = try #require(SecretCanonicalJSON.encode(record.compactMapValues(\.self)))
        return ["record_b64url": Base64URL.encode(recordBytes), "payload_b64url": Base64URL.encode(payloadBytes),
                "card": try DrawnPermission.card(payload, names: names)]
    }

    func entry(
        _ index: Int, using vector: String = "agent-secret", computers: [String]? = nil,
        issuer: String = "claustrum", recordIssuer: String? = nil, fleetID: String = String(repeating: "f", count: 32),
        decision: String = "keep_existing", deliverUntilMs: Int64 = start + 600_000, issuedAtMs: Int64 = start,
        names: DrawnPermission.Names = .init(), edit: (inout Object) throws -> Void = { _ in }
    ) throws -> Object {
        var body = try #require(payloads[vector])
        body["grant_id"] = hexID(index)
        body["computers"] = computers ?? [firstComputer, secondComputer]
        body["issuer"] = issuer
        body["decision"] = decision
        try edit(&body)
        return try Self.signed(body, fleetID: fleetID, recordIssuer: recordIssuer, issuedAtMs: issuedAtMs,
                               deliverUntilMs: deliverUntilMs, names: names)
    }

    func pair() throws -> [Object] { try [entry(1), entry(2, using: "flow-api-key")] }

    func batch(_ entries: [Object], issuer: String = "claustrum") -> Object {
        wire(["records": entries] as Object, issuer: issuer).merging(["signatureList": true]) { $1 }
    }

    /// A served card with this body.
    func wire(_ grant: Any, issuer: String = "claustrum", expiresAtMs: Int64? = nil) -> Object {
        var wire = outer
        wire["grant"] = grant
        wire["requesterLabel"] = "reserved:\(issuer)"
        if let expiresAtMs { wire["expiresAtMs"] = expiresAtMs }
        return wire
    }

    func read(_ entries: [Object]) throws -> PermissionCard { try card(["records": entries] as Object) }

    /// The card with this body, as the app reads it.
    func card(_ grant: Object, sourceLocation: SourceLocation = #_sourceLocation) throws -> PermissionCard {
        let payload = grant["payload_b64url"] ?? (grant["records"] as? [Object])?.first?["payload_b64url"]
        let bytes = try #require((payload as? String).flatMap(Base64URL.decode), sourceLocation: sourceLocation)
        let said = try Self.object(bytes)
        let record = try ElicitationRecord(wire: wire(grant, issuer: said["issuer"] as? String ?? "claustrum"))
        #expect(!record.inputsUnreadable, sourceLocation: sourceLocation)
        return try #require(record.permissionCard, sourceLocation: sourceLocation)
    }

    func expectUnreadable(_ wire: Object, _ context: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let record = try ElicitationRecord(wire: wire)
        #expect(record.inputsUnreadable && record.permissionCard == nil, context, sourceLocation: sourceLocation)
    }
}
