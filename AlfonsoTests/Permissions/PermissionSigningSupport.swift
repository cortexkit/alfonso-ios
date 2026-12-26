import CryptoKit
import Foundation
import SignedKit
import Synchronization
import Testing
import UIKit
@testable import Alfonso

/// The recorded calls behind "Confirm…" and "Allow again…" (`permissions-sign-v1`).
enum SigningSamples {
    typealias Object = [String: Any]
    static let folder = SignedSample.fixtures.appendingPathComponent("permissions-sign-v1")
    static let confirmations = ["one_permission", "a_permission_that_replaced_another", "several_rows_of_one_record", "two_records"]
    static let lifts = ["two_denials_of_the_same_computers", "denials_of_other_computers"]

    static func file(_ name: String) throws -> Object { try BatchFixtures.object(Data(contentsOf: folder.appendingPathComponent("\(name).json"))) }

    static func object(_ value: Any?, _ path: String...) throws -> Object {
        try #require(path.reduce(value) { ($0 as? Object)?[$1] } as? Object, "\(path)")
    }

    static func objects(_ value: Any?, _ path: String...) throws -> [Object] {
        try #require(path.reduce(value) { ($0 as? Object)?[$1] } as? [Object], "\(path)")
    }

    static func decoded(_ text: Any?) throws -> Object {
        try BatchFixtures.object(#require((text as? String).flatMap(Base64URL.decode)))
    }

    static func listed(_ form: String) throws -> Object { try object(file("list"), form, "reply") }

    /// The page of a computer that has the records which a recording asks about: each row as its module lists it.
    static func page(for recording: Object, version: String = "v") throws -> Object {
        let prepare = try object(recording, "prepare")
        let action = try object(prepare, "params")["action"] as? String
        let targets = try objects(prepare, "params", "targets")
        let records = try objects(prepare, "module_records").map { try decoded(object($0, "reply")["container_b64url"]) }
        var rows: [Object] = []
        for container in records {
            let record = try object(container, "record"), payload = try decoded(container["payload"])
            let digest = try Hex.lowercase(Data(SHA256.hash(data: canonical(record))))
            let ids = targets.filter { $0["record_digest"] as? String == digest }.compactMap { $0["id"] as? String }
            try #require(!ids.isEmpty, "the digest of a record is the one that was asked for")
            for (index, row) in try objects(payload, "rows").enumerated() {
                let id = index < ids.count ? ids[index] : "\(ids[0])-\(index)"
                rows.append(try self.row(id, row, record: record, digest: digest, endsAtMs: payload["expires_at_ms"], denies: action == "lift"))
            }
        }
        return self.page(rows, version: version)
    }

    static func page(_ rows: [Object], version: String = "v") -> Object {
        ["version": version, "modules": [["module": "plexus", "status": "ok", "grants": rows] as Object]]
    }

    static func canonical(_ value: Any) throws -> Data { try #require(SecretCanonicalJSON.encode(value)) }

    private static func row(_ id: String, _ row: Object, record: Object, digest: String, endsAtMs: Any?, denies: Bool) throws -> Object {
        let holder = try object(row, "holder"), subject = try object(row, "subject"), resource = try object(row, "resource")
        let agent = holder["agent_id"] as? String
        let key = "\(agent.map { "agent:\($0)" } ?? "every_agent")|\(subject["kind"]!):\(subject["id"]!)|\(resource["kind"]!):\(resource["key"]!)"
        var fleet: Object = ["record_digest": digest, "row_key": key]
        fleet[denies ? "deny_id" : "grant_id"] = record["id"]
        func states(_ ids: [String]) -> [Object] {
            ids.enumerated().map { ["machine_id": $1, "name": $0 == 0 ? "Studio" : "Laptop", "state": "pending", "this_computer": $0 == 0] }
        }
        fleet["computers"] = (record["computers"] as? [String]).map(states) ?? record["computers"]
        var listed: Object = ["id": id, "module": "plexus", "scope": "target_rule", "subject_label": "Send email",
                              "scope_label": "Sending email to \(resource["label"]!)", "granted_at_ms": 5_000, "fleet": fleet]
        listed["holder"] = agent.map { ["kind": "agent", "agent_id": $0] } ?? ["kind": "every_agent", "label": "Every Fonso"]
        listed["agent_id"] = agent
        if let endsAtMs, !(endsAtMs is NSNull) { listed["expires_at_ms"] = endsAtMs }
        if denies {
            listed["effect"] = "deny"
            listed["line"] = "No Fonso may send email with Gmail to \(resource["label"]!)."
        } else {
            listed["waiting"] = ["reason": "needs_check"]
        }
        return listed
    }

    /// One refusal and the lift that takes back this one alone.
    static func singleLift() throws -> Object {
        var recording = try object(file("lift"), "denials_of_other_computers")
        var prepare = try object(recording, "prepare")
        var params = try object(prepare, "params"), reply = try object(prepare, "reply")
        params["targets"] = Array(try objects(params, "targets").suffix(1))
        reply["records"] = Array(try objects(reply, "records").suffix(1))
        for step in ["params", "reply"] {
            var publish = try object(recording, "publish"), its = try object(publish, step)
            let name = step == "params" ? "containers_b64url" : "records"
            its[name] = Array(try #require(its[name] as? [Any]).suffix(1))
            publish[step] = its
            recording["publish"] = publish
        }
        prepare["module_records"] = Array(try objects(prepare, "module_records").suffix(1))
        (prepare["params"], prepare["reply"]) = (params, reply)
        recording["prepare"] = prepare
        return recording
    }

    /// The single refusal with these holders in place of everybody, one row for each. Its bytes say so, and all digests fit.
    static func lift(for agents: [String]) throws -> Object {
        var recording = try singleLift(), prepare = try object(recording, "prepare"), reply = try object(prepare, "reply")
        var one = try objects(reply, "records")[0], deny = try objects(one, "denies")[0]
        var record = try decoded(deny["record_b64url"]), payload = try decoded(deny["payload_b64url"]), lift = try decoded(one["record_b64url"])
        let row = try objects(payload, "rows")[0]
        payload["rows"] = agents.map { row.merging(["holder": ["kind": "agent", "agent_id": $0]]) { $1 } }
        let bytes = try canonical(payload)
        func digest(_ data: Data) -> String { Hex.lowercase(Data(SHA256.hash(data: data))) }
        record["payload_digest"] = digest(bytes)
        let recordBytes = try canonical(record), recordDigest = digest(recordBytes)
        lift["lifts"] = try objects(lift, "lifts").map { $0.merging(["deny_digest": recordDigest]) { $1 } }
        deny["record_b64url"] = Base64URL.encode(recordBytes)
        deny["payload_b64url"] = Base64URL.encode(bytes)
        one["record_b64url"] = Base64URL.encode(try canonical(lift))
        one["denies"] = [deny]
        reply["records"] = [one]
        // The computer has names of its own for them.
        reply["names"] = Dictionary(uniqueKeysWithValues: agents.map { ($0, "Juniper") })
        var params = try object(prepare, "params")
        params["targets"] = try objects(params, "targets").map { $0.merging(["record_digest": recordDigest]) { $1 } }
        prepare["module_records"] = try objects(prepare, "module_records").map { asked in
            var asked = asked
            var container = try decoded(object(asked, "reply")["container_b64url"])
            (container["record"], container["payload"]) = (record, Base64URL.encode(bytes))
            asked["reply"] = try object(asked, "reply").merging(["container_b64url": Base64URL.encode(canonical(container))]) { $1 }
            return asked
        }
        (prepare["params"], prepare["reply"]) = (params, reply)
        recording["prepare"] = prepare
        return recording
    }

    static func rows(_ page: Object) throws -> [Object] { try objects(objects(page, "modules")[0], "grants") }

    /// A page with one of its rows changed.
    static func changing(_ page: Object, row index: Int = 0, _ change: (inout Object) throws -> Void) throws -> Object {
        var rows = try rows(page)
        try change(&rows[index])
        return self.page(rows, version: "changed")
    }

    /// The page of a computer that has taken in what a recording publishes, or only the records at these places.
    static func confirmed(_ recording: Object, only places: [Int]? = nil) throws -> Object {
        let page = try page(for: recording), answers = try objects(recording, "publish", "reply", "records")
        var rows = try rows(page)
        for index in places ?? Array(answers.indices) {
            var fleet = try object(rows[index], "fleet")
            fleet["grant_id"] = answers[index]["id"]
            fleet["record_digest"] = answers[index]["record_digest"]
            rows[index]["fleet"] = fleet
            rows[index]["waiting"] = nil
        }
        return self.page(rows, version: "confirmed")
    }

    /// The parameters of `fleet.record_publish` with every signature blank.
    static func unsigned(_ params: Object) throws -> Object {
        var params = params
        let containers: [String] = try #require(params["containers_b64url"] as? [String])
        params["containers_b64url"] = try containers.map { text in
            var container = try decoded(text)
            try #require(container["signature"] as? String != nil)
            container["signature"] = ""
            return container
        }
        return params
    }

    static func answer(_ recording: Object) throws -> ConfigConsentClient.Reply { try ChoiceSamples.framed(object(recording, "publish", "reply")) }
}

/// The page of one computer, "Studio", with the phone's real client, keys and models.
@MainActor
final class SigningPhone {
    let phone = ChoicePhone()
    let fleet = PermissionsFleetContext()
    let page: PermissionsFleetViewModel
    /// Shortly after the recorded records were made.
    nonisolated private static let start = Date(timeIntervalSince1970: 12)
    private let clock = Clock()

    private final class Clock: Sendable {
        private let value = Mutex(SigningPhone.start)
        var now: Date { value.withLock { $0 } }
        func pass(_ seconds: TimeInterval) { value.withLock { $0 += seconds } }
    }

    /// The person takes this long until they've verified that it's them.
    func takes(_ seconds: TimeInterval) { phone.approvalMaker.onSignature = { [clock] in clock.pass(seconds) } }

    func pass(_ seconds: TimeInterval) { clock.pass(seconds) }

    var client: ConfigConsentClient { phone.client }

    /// `signs` is false for a build without the key, as on a simulator.
    init(signs: Bool = true, passcode: Bool = true, knows fonsos: [String: String] = ["agent-cedar": "Cedar", "agent-marble": "Marble"]) {
        var keys = PermissionSigningKeys(registry: phone.registry)
        keys.hasPasscode = { passcode }
        keys.ownFonsos = { fonsos }
        let clock = clock
        page = PermissionsFleetViewModel(
            computers: [.init(id: ConfigConsentClient.sampleComputer, name: "Studio", client: phone.client)],
            resolveAgentNames: { _ in [:] }, fleet: fleet, signingKeys: signs ? keys : nil, now: { clock.now })
        fleet.publish(["agent-cedar": .init(name: "Cedar", computerID: nil, creature: nil),
                       "agent-marble": .init(name: "Marble", computerID: nil, creature: nil)])
    }

    func list(_ pages: SigningSamples.Object...) async throws {
        for page in pages { await client.script(.permissionsListAll, try ChoiceSamples.framed(page)) }
    }

    /// The computer knows this phone's key, and the page has read its list.
    func open(_ list: SigningSamples.Object) async throws {
        try await phone.register()
        try await self.list(list)
        await page.reload()
        try #require(page.computerNotices.isEmpty)
    }

    var rows: [LocatedPermissionGrant] { page.sections.flatMap(\.grants) }

    func row(_ id: String) throws -> LocatedPermissionGrant { try #require(rows.first { $0.grant.id == id }, "\(id) in \(rows.map(\.grant.id))") }

    func shown(_ id: String) throws -> PermissionRowPresentation { page.rowPresentation(try row(id), now: Self.start) }

    /// Presses on the rows that a recording asks about, and lets the computer answer as it did. A sheet asks by itself, so for
    /// one it's `prepares: false`.
    func press(_ recording: SigningSamples.Object, on list: SigningSamples.Object? = nil, prepares: Bool = true) async throws -> PermissionSigning {
        try await open(list ?? SigningSamples.page(for: recording))
        await client.script(.permissionsPrepare, try ChoiceSamples.framed(SigningSamples.object(recording, "prepare", "reply")))
        let ids = try SigningSamples.objects(recording, "prepare", "params", "targets").compactMap { $0["id"] as? String }
        let action: PreparedRecords.Action = try SigningSamples.object(recording, "prepare", "params")["action"] as? String == "lift" ? .lift : .confirm
        let signing = try #require(page.signing(action, ids.map(row)))
        if prepares { await signing.prepare() }
        return signing
    }

    func say(yes signing: PermissionSigning) async throws {
        await signing.confirm(try #require(signing.content), reason: "Confirm this permission?")
    }

    func published() async -> [SigningSamples.Object] { await client.calls(.fleetRecordPublish).map { $0.mapValues { $0 as Any } } }

    /// Every sentence of what is signed.
    func sentences(_ signing: PermissionSigning) -> [String] { signing.content?.parts.flatMap { $0.sentences.map(\.line.text) } ?? [] }
}
