import CryptoKit
import Foundation
import SignedKit
@testable import Alfonso

/// What one permission card says, in the form of `Fixtures/signed-permission-readings-v1`. The README there describes it.
///
/// Everything is made of the library's facts here, so a reading that is equal to the table's is a card that the phone shows,
/// signs and answers as it did when the table was made.
enum PermissionReading {
    typealias Object = [String: Any]

    static let folder = "signed-permission-readings-v1"
    static let signature = "<signature>"

    /// The table's entries by the name of their card.
    static func table() throws -> (samples: [String: String], cards: [String: Object]) {
        let file = SignedSample.fixtures.appendingPathComponent("\(folder)/readings.json")
        guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object,
              let samples = root["samples"] as? [String: String], let cards = root["cards"] as? [String: Object]
        else { throw CocoaError(.fileReadCorruptFile) }
        return (samples, cards)
    }

    /// Writes the table anew as the library reads the samples now, one card to a line.
    static func write(_ samples: [SignedSample], to file: URL) throws {
        func line(_ name: String, _ value: Any) throws -> String {
            let text = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
            return "\"\(name)\": " + String(decoding: text, as: UTF8.self)
        }
        let cards = try samples.sorted { $0.name < $1.name }.map { try line($0.name, library($0)) }
        let files = Set(samples.map { String($0.name.prefix { $0 != "#" && $0 != " " }) }).sorted()
        let sums = try files.map {
            try "  " + line($0, Hex.lowercase(Data(SHA256.hash(data: Data(contentsOf: SignedSample.fixtures.appendingPathComponent($0))))))
        }
        let text = "{\n\"cards\": {\n\(cards.joined(separator: ",\n"))\n},\n\"samples\": {\n\(sums.joined(separator: ",\n"))\n}\n}\n"
        try Data(text.utf8).write(to: file)
    }

    /// Every recorded permission card: those that a computer has served, and the owners' payloads as they draw them.
    static func samples() throws -> [SignedSample] {
        try SignedSample.served().filter { try $0.object()["kind"] as? String == "grant" } + SignedSample.rendered()
    }

    static func library(_ sample: SignedSample) throws -> Object {
        let phone = try SignedPhone(sample.object())
        let card = try SignedCard(sample.data, place: .init(thisComputer: nil, thisVault: SignedSample.home(sample.object()),
                                                                  fonsos: .judgedByApp))
        let contents = card.contents
        guard contents.onlyNo.isEmpty else { return ["can_be_allowed": false] }
        var permissions: [SignedCard.Permission] = []
        switch contents.facts {
        case let .permission(permission): permissions = [permission]
        case let .permissions(several): permissions = several
        default: throw CocoaError(.fileReadCorruptFile)
        }
        return try [
            "can_be_allowed": true,
            "now_ms": phone.now,
            "signs_a_list": contents.signsAList,
            "permissions": permissions.map(facts),
            "choices": contents.choices.map { choice -> Object in
                let toSign = try card.prepare(.init(choice: choice.id, nowMs: phone.now, clock: .computer, key: SignedPhone.fingerprint))
                let signed = try SignedPhone.signatures(over: toSign.bytes).small
                guard case let .toTheCard(text) = try toSign.answer(signature: signed, publicKey: SignedPhone.publicKey,
                                                                    clientFeatures: []) else { throw CocoaError(.featureUnsupported) }
                let blank = text.replacingOccurrences(of: Base64URL.encode(signed), with: signature)
                return try ["id": choice.id, "signs": SignedReading.text(toSign.bytes),
                            "answer": JSONSerialization.jsonObject(with: Data(blank.utf8))]
            },
        ]
    }

    /// A yes signed with the test's key, as the app sends it.
    static func approval(of card: SignedCard, choice: String, nowMs: Int64) throws -> GrantAnswer.Approval? {
        let toSign = try card.prepare(.init(choice: choice, nowMs: nowMs, clock: .computer, key: SignedPhone.fingerprint))
        return try GrantAnswer.Approval(choice, toSign, madeAtMs: nowMs, signer: SignedPhone.fingerprint,
                                        signature: SignedPhone.signatures(over: toSign.bytes).small, publicKey: SignedPhone.publicKey)
    }

    /// One text for each reading, so that two can be compared.
    static func text(_ reading: Object) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: reading, options: [.sortedKeys, .prettyPrinted,
                                                                                       .withoutEscapingSlashes]), as: UTF8.self)
    }

    /// A member that isn't there, spelled so that JSON has it.
    private static func or(_ value: (any Sendable)?) -> Any { value.map { $0 as Any } ?? NSNull() }

    private static func facts(_ permission: SignedCard.Permission) -> Object {
        [
            "issuer": permission.issuer,
            "decision": permission.decision.rawValue,
            "replaces": permission.replaces,
            "records": permission.records.map { record -> Object in
                ["grant_id": record.grantID, "fleet_id": record.fleet, "issued_at_ms": record.issuedAtMs,
                 "deliver_until_ms": record.deliverUntilMs, "expires_at_ms": or(record.endsAtMs)]
            },
            "computers": permission.computers.map(computer),
            "rows": permission.rows.map(row),
            "request_expires_at_ms": or(permission.request?.endsAtMs),
        ]
    }

    private static func computer(_ computer: SignedCard.Computer) -> Object {
        ["machine_id": computer.machineID, "short_id": computer.shortID, "name": or(computer.name),
         "name_source": computer.namedBy, "needs_id": computer.needsID]
    }

    private static func row(_ row: SignedCard.Row) -> Object {
        var holder: Object = ["id": row.holder.id, "name": or(row.holder.name?.name), "name_source": row.holder.name?.namedBy ?? ""]
        switch row.holder {
        case let .fonso(_, workers):
            holder["kind"] = "agent"
            if let workers { holder["workers"] = workers }
        case .project: holder["kind"] = "project"
        case .package: holder["kind"] = "package"
        case .computer: holder["kind"] = "computer"
        case let .automation(automation):
            holder["kind"] = "flow"
            holder["install_id"] = automation.installID
            holder["version"] = automation.version
            holder["code_hash"] = automation.codeHash
            holder["machine_id"] = or(automation.computer?.machineID)
        }
        let goesTo: Any = switch row.subject.destination {
        case let .key(rules, location): ["hosts": rules.map(\.text), "location": location] as Object
        case let .login(origins): ["origins": origins] as Object
        case let .sudo(users, computer): ["sudo_users": users, "machine_id": computer.machineID] as Object
        case nil: NSNull()
        }
        return [
            "key": row.key,
            "holder": holder,
            "subject": ["kind": row.subject.kind.rawValue, "id": row.subject.name.id, "name": or(row.subject.name.name),
                        "name_source": row.subject.name.namedBy] as Object,
            "goes_to": goesTo,
            "resource": row.resource.map { ["kind": $0.kind.rawValue, "key": $0.key, "label": $0.label] as Any } ?? NSNull(),
            "abilities": row.abilities.map {
                [$0.isSet ? "group" : "action", $0.effect.rawValue, $0.id, $0.digest, $0.label]
            },
            "methods": row.methods,
        ]
    }
}
