import CryptoKit
import Foundation
import os
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoBase

/// Paired computers as the Permissions page meets them: what their lists say, and what the page has asked of them.
final class PretendPermissions: PermissionHands {
    typealias Rules = PermissionRules

    struct State {
        /// What each computer answers when it's read. One without an answer doesn't answer at all.
        var lists: [String: Rules.ReadEnd] = [:]
        var reads: [String] = []
        var calls: [Rules.Call] = [], prepared: [Rules.Prepare] = [], seen: [Rules.Seen] = [], signed: [Data] = []
        var end = Rules.CallEnd.answer(body: Data(#"{"outcome":"revoked"}"#.utf8))
        var preparation = Rules.ReadEnd.noAnswer
        var blocked: Rules.Blocked?
        var offersPutAway = false
        /// The system's question stays open until its task is cancelled.
        var leavesTheCheckOpen = false
        var closedChecks = 0
        var unexpected = 0
    }

    let key = P256.Signing.PrivateKey()
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    let now: Date

    init(_ lists: [String: Rules.ReadEnd] = [:], now: Date = Date()) {
        self.now = now
        state.withLockUnchecked { $0.lists = lists }
    }

    var said: State { state.withLockUnchecked { $0 } }
    func change(_ change: (inout State) -> Void) { state.withLockUnchecked { change(&$0) } }

    func read(_ call: Rules.Call) async -> Rules.ReadEnd {
        state.withLockUnchecked { $0.reads.append(call.computer); return $0.lists[call.computer] ?? .noAnswer }
    }
    func prepare(_ call: Rules.Prepare) async -> Rules.ReadEnd { state.withLockUnchecked { $0.prepared.append(call); return $0.preparation } }
    func end(_ call: Rules.Call) async -> Rules.CallEnd { state.withLockUnchecked { $0.calls.append(call); return $0.end } }
    func putAway(_ note: Rules.Seen) async -> Bool { state.withLockUnchecked { $0.seen.append(note); return true } }
    func offers(_ operation: FedOperation, on computer: String) async -> Bool {
        operation == .permissionsWentBackSeen && state.withLockUnchecked { $0.offersPutAway }
    }
    func blocked(on computer: String) async -> Rules.Blocked? { state.withLockUnchecked { $0.blocked } }
    func publicKey(for computer: String) async -> Data? { key.publicKey.x963Representation }
    func sign(_ bytes: Data, reason: String, for computer: String) async -> Rules.SignEnd {
        if state.withLockUnchecked({ $0.signed.append(bytes); return $0.leavesTheCheckOpen }) {
            while !Task.isCancelled, state.withLockUnchecked({ $0.leavesTheCheckOpen }) {
                try? await Task.sleep(for: .milliseconds(5))
            }
            state.withLockUnchecked { $0.closedChecks += 1 }
            return .notVerified
        }
        guard let signature = try? key.signature(for: bytes) else { return .notPossible }
        return .signature(bytes: signature.derRepresentation)
    }
    func time(on computer: String) async -> Rules.SignTime { .init(ms: Int64(now.timeIntervalSince1970 * 1_000), clock: .computer) }
    func note(_ unexpected: Rules.Unexpected) { state.withLockUnchecked { $0.unexpected += 1 } }
}

extension PretendPermissions {
    /// Two refusals that a computer has filed, and what it prepared to take them back.
    static func liftPreparation() throws -> (list: Data, preparation: Data, now: Date) {
        let file = "permissions-sign-v1/lift.json", name = "two_denials_of_the_same_computers"
        let request = try #require(JSONSerialization.jsonObject(with: recorded(file, name, "prepare", "params")) as? [String: Any])
        let targets = try #require(request["targets"] as? [[String: Any]])
        let preparation = try recorded(file, name, "prepare", "reply")
        let records = try #require((JSONSerialization.jsonObject(with: preparation) as? [String: Any])?["records"] as? [[String: Any]])
        let denies = try #require(records.first?["denies"] as? [[String: Any]])
        var list = try #require(JSONSerialization.jsonObject(with: recorded("permissions-sign-v1/list.json", "with_the_feature", "reply")) as? [String: Any])
        var modules = try #require(list["modules"] as? [[String: Any]])
        let filed = try #require((modules[0]["grants"] as? [[String: Any]])?.first { $0["id"] as? String == "no-2" })
        // The recorded list has another pair of refusals than the recorded preparation.
        modules[0]["grants"] = try zip(denies, targets).flatMap { deny, target -> [[String: Any]] in
            let encoded = try #require(deny["payload_b64url"] as? String)
            let payload = try #require(Base64URL.decode(encoded))
            let rows = try #require((JSONSerialization.jsonObject(with: payload) as? [String: Any])?["rows"] as? [[String: Any]])
            let lines = try #require(deny["lines"] as? [String]), id = try #require(target["id"] as? String)
            return try rows.enumerated().map { index, row in
                let resource = try #require((row["resource"] as? [String: Any])?["key"] as? String)
                return filed.merging(["id": index == 0 ? id : "\(id)-\(index)", "line": lines[index], "scope_label": lines[index],
                    "fleet": ["computers": "fleet", "deny_id": deny["deny_id"] ?? "", "record_digest": target["record_digest"] ?? "",
                              "row_key": "every_agent|connection:connection:gmail-1|email:\(resource)"]]) { $1 }
            }
        }
        list["modules"] = modules
        return (try JSONSerialization.data(withJSONObject: list), preparation, Date(timeIntervalSince1970: 20))
    }

    /// One row of a list, as a computer files it. `holder` is a Fonso's id, or the kind of another holder.
    static func row(_ id: String, _ subject: String, of holder: String, kind: String = "agent", module: String = "calendar", broad: Bool = false,
                    at granted: Date, until: Date? = nil) -> [String: Any] {
        let isFonso = kind == "agent" || kind == "worker"
        var who: [String: Any] = ["kind": kind]
        switch kind {
        case "agent", "worker": who["agent_id"] = holder
        case "module": who["module_id"] = holder
        case "enrolled": who["name"] = holder
        case "flow": who["flow_id"] = holder
        default: break
        }
        var row: [String: Any] = ["id": id, "module": module, "holder": who, "subject_label": subject, "scope": "one_action", "scope_label": subject,
                                  "granted_at_ms": Int64(granted.timeIntervalSince1970 * 1_000)]
        if isFonso { row["agent_id"] = holder }
        if broad { row["group"] = "danger" }
        if let until { row["expires_at_ms"] = Int64(until.timeIntervalSince1970 * 1_000) }
        return row
    }

    static func list(_ rows: [[String: Any]], module: String = "calendar", version: String = "v1") throws -> Rules.ReadEnd {
        .answer(body: try JSONSerialization.data(withJSONObject: ["version": version, "modules": [["module": module, "status": "ok", "grants": rows]]]))
    }

    /// The answer of a recorded `permissions.list_all`.
    static func recorded(_ path: String, _ members: String...) throws -> Data {
        let file = try JSONSerialization.jsonObject(with: Data(contentsOf: TestFolders.fixtures.appendingPathComponent(path)))
        let reply = members.reduce(file as Any?) { ($0 as? [String: Any])?[$1] }
        return try JSONSerialization.data(withJSONObject: #require(reply))
    }
}

/// Three computers with thirty-eight Fonsos, modules, programs, automations and the person.
@MainActor
enum PermissionsDesignFixture {
    static let names = ["Ada", "Bram", "Cedar", "Dune", "Echo", "Fern", "Glen", "Hale", "Indigo", "Jade",
                        "Kai", "Lark", "Maple", "Nell", "Oak", "Pax", "Quinn", "Rain", "Reed", "Sage", "Tansy", "Teal",
                        "Uma", "Vale", "Vera", "Wade", "Wren", "Yale", "Yara", "Yew",
                        "Zara", "Zed", "Zeke", "Zella", "Zia", "Zinn", "Zora", "Zuri"]

    struct Input {
        let driver: PermissionDriver
        let hands: PretendPermissions
        let fleet: PermissionsFleetContext
    }

    static func recorded(_ body: Data, now: Date, computer: PermissionDriver.Computer = .init(id: "studio", name: "Studio"),
                         preparation: Data? = nil, canDismissRestored: Bool = false) async -> Input {
        let hands = PretendPermissions([computer.id: .answer(body: body)], now: now)
        hands.change {
            if let preparation { $0.preparation = .answer(body: preparation) }
            $0.offersPutAway = canDismissRestored
        }
        let driver = PermissionDriver(computers: [computer], hands: hands, now: { now })
        driver.know([PermissionRules.Fonso(id: "agent-cedar", name: "Cedar"), .init(id: "agent-alf", name: "Alder")])
        await driver.readForTest()
        return Input(driver: driver, hands: hands, fleet: PermissionsFleetContext())
    }

    /// One kept grant and the computer's matching preparation for confirming it.
    static func confirmation(all: Bool = false) async throws -> Input {
        var body = try PretendPermissions.recorded("permissions-sign-v1/list.json", "with_the_feature", "reply")
        let file = "permissions-sign-v1/confirm.json"
        let sample = all ? "two_records" : "one_permission"
        let prepare = try PretendPermissions.recorded(file, sample, "prepare", "reply")
        if all {
            // Route both recorded requests through one live holder's list. The prepared records retain their own identities and words.
            var list = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            var modules = try #require(list["modules"] as? [[String: Any]])
            var rows = try #require(modules[0]["grants"] as? [[String: Any]])
            var second = try #require(rows.first { $0["id"] as? String == "mail-1-agent-cedar" })
            var fleet = try #require(second["fleet"] as? [String: Any])
            let request = try PretendPermissions.recorded(file, sample, "prepare", "params")
            let params = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
            let target = try #require((params["targets"] as? [[String: Any]])?.last)
            let prepared = try #require(JSONSerialization.jsonObject(with: prepare) as? [String: Any])
            let confirmation = try #require((prepared["records"] as? [[String: Any]])?.last?["confirms"] as? [String: Any])
            fleet["grant_id"] = confirmation["grant_id"]
            fleet["record_digest"] = target["record_digest"]
            fleet["row_key"] = "agent:agent-marble|connection:connection:gmail-1|email:exact:ben@example.com"
            second["id"] = target["id"]
            second["scope_label"] = "Sending email to ben@example.com"
            second["fleet"] = fleet
            rows.append(second)
            modules[0]["grants"] = rows
            list["modules"] = modules
            body = try JSONSerialization.data(withJSONObject: list)
        }
        return await recorded(body, now: Date(timeIntervalSince1970: 20),
                              computer: .init(id: "studio", name: "Studio", machine: "10000000000000000000000000000000"), preparation: prepare)
    }

    /// The lists are read once. `silent` are the computers that haven't answered.
    static func make(now: Date = Date(), silent: Set<String> = []) async throws -> Input {
        let granted = now.addingTimeInterval(-3 * 86_400)
        let expiry = Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
        let avatarSamples = try await MentionRenderTestsHelpers.fleet().creatures
        let creatures = ["ALFONSO", "SUKI", "ALFONSO", "SUKI"]
        let fleet = PermissionsFleetContext()
        fleet.publish(Dictionary(uniqueKeysWithValues: names.enumerated().map { index, name in
            (name.lowercased(), .init(name: name, computerID: nil, creature: avatarSamples[creatures[index % creatures.count]]))
        }))
        var home: [[String: Any]] = []

        func row(_ title: String, id: String, of holder: String, kind: String = "agent", broad: Bool = false, until: Date? = nil) -> [String: Any] {
            PretendPermissions.row(id, title, of: holder, kind: kind, broad: broad, at: granted, until: until)
        }

        let first = [4, 2, 5, 1, 3, 8, 6, 4, 7, 2]
        let last = [7, 1, 4, 9, 3, 6, 4, 2]
        let subjects = ["Read the inbox", "Read reminders", "Write a note", "Show the weather", "List downloads",
                        "Open a document", "Read a message", "Send a reminder", "Read tasks"]
        for (index, name) in names.enumerated() where name != "Cedar" {
            let count = index < first.count ? first[index] : index >= 30 ? last[index - 30] : index % 8 + 1
            let agent = name.lowercased()
            for number in 0..<count {
                var subject = subjects[number]
                if number == 0, name == "Ada" { subject = "Read the shared calendar" }
                if number == 0, name == "Dune" { subject = "Update calendar events" }
                home.append(row(subject, id: "\(agent)-\(number)", of: agent))
            }
        }
        home += [row("Read calendar events", id: "cedar-read", of: "cedar"),
                 row("Read reminders", id: "cedar-reminders", of: "cedar"),
                 row("Read files", id: "cedar-worker-files", of: "cedar", kind: "worker"),
                 row("Read notes", id: "cedar-worker-notes", of: "cedar", kind: "worker")]
        let studio = [row("Run the backup flow", id: "cedar-backup", of: "cedar")]
        let laptop = [row("Create calendar events", id: "cedar-create", of: "cedar", until: expiry),
                      row("Full file access", id: "cedar-files", of: "cedar", broad: true)]
        for (kind, holder, count) in [("module", "calendar", 6), ("enrolled", "Reporting", 2), ("flow", "backup", 4), ("operator", "", 3)] {
            home += (0..<count).map { row(subjects[$0], id: "\(kind)-\($0)", of: holder, kind: kind) }
        }
        var lists = ["home": try PretendPermissions.list(home), "studio": try PretendPermissions.list(studio), "laptop": try PretendPermissions.list(laptop)]
        for computer in silent { lists[computer] = nil }
        let hands = PretendPermissions(lists, now: now)
        let driver = PermissionDriver(computers: [.init(id: "home", name: "home-mac"), .init(id: "studio", name: "mac-studio"), .init(id: "laptop", name: "work-laptop")],
                                      hands: hands, now: { now })
        driver.know(names.map { PermissionRules.Fonso(id: $0.lowercased(), name: $0) })
        await driver.readForTest()
        return Input(driver: driver, hands: hands, fleet: fleet)
    }
}
