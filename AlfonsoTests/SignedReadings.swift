import CryptoKit
import Foundation
import SignedKit
@testable import Alfonso

/// A recorded card, in the form in which a computer serves it.
struct SignedSample: Sendable {
    typealias Object = [String: Any]

    /// The first place where it stands: `folder/file.json#/member/0/member`.
    let name: String
    let data: Data

    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    static let kinds: Set<String> = ["grant", "config_plan", "flow_install", "secret_use", "vault_access"]

    func object() throws -> Object {
        guard let object = try JSONSerialization.jsonObject(with: data) as? Object else { throw CocoaError(.fileReadCorruptFile) }
        return object
    }

    /// Every card of a signed kind that stands anywhere in the fixtures, each once, in the order of the files.
    static func served() throws -> [Self] {
        guard let files = FileManager.default.enumerator(at: fixtures, includingPropertiesForKeys: nil) else { return [] }
        let paths = files.compactMap { ($0 as? URL)?.path }.filter { $0.hasSuffix(".json") }.sorted()
        var seen = Set<Data>()
        var found: [Self] = []
        func collect(_ value: Any, at name: String) throws {
            if let object = value as? Object {
                if object["elicitationId"] is String, let kind = object["kind"] as? String, kinds.contains(kind),
                   object["options"] is [Any] {
                    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
                    if seen.insert(data).inserted { found.append(Self(name: name, data: data)) }
                }
                for key in object.keys.sorted() { if let value = object[key] { try collect(value, at: "\(name)/\(key)") } }
            } else if let list = value as? [Any] {
                for (index, value) in list.enumerated() { try collect(value, at: "\(name)/\(index)") }
            }
        }
        for path in paths {
            guard let value = try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) else { continue }
            try collect(value, at: String(path.dropFirst(fixtures.path.count + 1)) + "#")
        }
        return found
    }

    /// The owners' lists of payloads, with the card that each is drawn as, put into the frame of a served card.
    static func rendered() throws -> [Self] {
        try ["grant-payload-v1", "grant-payload-v2.1", "grant-repository-owners-v1", "grant-secrets-v1"].flatMap { folder in
            try cases("\(folder)/valid.json").flatMap { vector -> [Self] in
                guard let payload = vector["payload_utf8"] as? String, let record = vector["record"] as? Object,
                      let renders = vector["renders"] as? [Object] else { throw CocoaError(.fileReadCorruptFile) }
                return try renders.map { render in
                    let card = try JSONSerialization.jsonObject(with: Data((render["card_jcs"] as? String ?? "").utf8))
                    return try Self(name: "\(folder)/valid.json \(vector["case"] ?? "?") \(render["mode"] ?? "?")",
                                    data: permissionCard(record: record, payload: Data(payload.utf8), card: card))
                }
            }
        }
    }

    /// The vault of the computer that a card was made for, by its first statement. The samples come from several computers. A
    /// phone knows it from the pairing instead, and never from the card.
    static func home(_ card: Any?) -> String? {
        if let entries = card as? [Any] { return entries.lazy.compactMap(home).first }
        guard let members = card as? Object else { return nil }
        for name in members.keys.sorted() {
            if name.hasSuffix("statement_b64url"), let bytes = (members[name] as? String).flatMap(Base64URL.decode),
               let says = (try? JSONSerialization.jsonObject(with: bytes)) as? Object,
               let home = ["asking_member_id", "member_id", "computer"].lazy.compactMap({ says[$0] as? String }).first { return home }
            if let home = home(members[name]) { return home }
        }
        return nil
    }

    static func cases(_ file: String) throws -> [Object] {
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtures.appendingPathComponent(file))) as? Object
        guard let cases = root?["cases"] as? [Object] else { throw CocoaError(.fileReadCorruptFile) }
        return cases
    }

    /// A vector's payload. Those that aren't text or are very long are written in another way.
    static func payload(_ vector: Object) throws -> Data {
        if let text = vector["payload_utf8"] as? String { return Data(text.utf8) }
        if let digits = vector["payload_hex"] as? String, let bytes = HexEncoding.decode(digits) { return bytes }
        if let parts = vector["payload_repeat"] as? Object, let unit = parts["utf8"] as? String, let count = parts["count"] as? Int {
            return Data(String(repeating: unit, count: count).utf8)
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    /// The vectors have only the facts of a record that a payload is checked against. Its issuer is the payload's own, since
    /// a record from somebody else is another case.
    static func permissionCard(record facts: Object, payload: Data, card: Any) throws -> Data {
        let said = (try? JSONSerialization.jsonObject(with: payload)) as? Object
        let issuer = said?["issuer"] as? String ?? "claustrum"
        var record = facts
        let issued = facts["issued_at_ms"] as? Int64 ?? 0
        record["kind"] = "fleet-grant/v1"
        record["issuer"] = issuer
        record["fleet_id"] = String(repeating: "f", count: 32)
        record["deliver_until_ms"] = issued + 600_000
        guard let bytes = SecretCanonicalJSON.encode(record) else { throw CocoaError(.coderInvalidValue) }
        let served: Object = [
            "elicitationId": "el_1", "kind": "grant", "state": "pending", "prompt": "Allow?", "round": 1,
            "subject": ["label": "Sample"], "target": ["kind": "grant", "label": "Grant"],
            "requesterLabel": "reserved:\(issuer)", "default": "decline", "onExpiry": "deny",
            "createdAtMs": issued, "expiresAtMs": issued + 300_000,
            "grant": ["record_b64url": Base64URL.encode(bytes), "payload_b64url": Base64URL.encode(payload), "card": card],
            "options": [["id": "approve", "label": "Approve", "effect": "grant"],
                        ["id": "decline", "label": "Decline", "effect": "decline"]],
        ]
        return try JSONSerialization.data(withJSONObject: served, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}

/// The phone that reads a sample. It's paired with the computers that the sample names, because a card of a computer that
/// the phone doesn't know never comes to it, and it has a key that lies in the open.
struct SignedPhone {
    static let key: P256.Signing.PrivateKey = {
        do { return try P256.Signing.PrivateKey(rawRepresentation: Data(repeating: 7, count: 32)) }
        catch { fatalError("a fixed test key: \(error)") }
    }()
    static var publicKey: Data { key.publicKey.x963Representation }
    static var fingerprint: String { Hex.lowercase(Data(SHA256.hash(data: publicKey))) }
    static let pairing = String(repeating: "1", count: 32)
    static let facts = ConfigConsentComputerFacts(computer: String(repeating: "01", count: 32), deviceFingerprint: pairing,
                                                  pairingID: "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:3")

    /// The machine id of the card's computer, as an automation's permissions name it.
    let machineID: String?
    /// The vault ids of the paired computers. The first one is the card's own.
    let members: [String]
    /// A moment at which the card waits.
    let now: Int64

    init(_ card: SignedSample.Object) {
        func said(_ encoded: Any?) -> SignedSample.Object? {
            guard let bytes = (encoded as? String).flatMap(Base64URL.decode) else { return nil }
            return (try? JSONSerialization.jsonObject(with: bytes)) as? SignedSample.Object
        }
        let items = (card["secretUse"] as? SignedSample.Object)?["items"] as? [SignedSample.Object] ?? []
        let secrets = (card["flowInstall"] as? SignedSample.Object)?["secrets"] as? [SignedSample.Object] ?? []
        let access = (card["vaultAccess"] as? SignedSample.Object).map { [$0] } ?? []
        let statements = (items + secrets + access).compactMap { said($0["statement_b64url"]) }
        let payload = secrets.lazy.compactMap { said(($0["grant"] as? SignedSample.Object)?["payload_b64url"]) }.first
        let row = (payload?["rows"] as? [SignedSample.Object])?.first
        machineID = (row?["holder"] as? SignedSample.Object)?["machine_id"] as? String
        let vault = statements.lazy.compactMap { $0["member_id"] as? String }.first
        let asks = statements.lazy.compactMap { $0["asking_member_id"] as? String }.first
        members = [asks, vault].compactMap(\.self)
        let grant = card["grant"] as? SignedSample.Object
        let payloads = ((grant?["records"] as? [SignedSample.Object]) ?? grant.map { [$0] } ?? []).compactMap { said($0["payload_b64url"]) }
        let ends = ((statements + payloads).flatMap { [$0["request_expires_at_ms"], $0["expires_at_ms"]] } + [card["expiresAtMs"]])
            .compactMap { $0 as? Int64 }.min()
        // A minute before the first thing on it ends, or when it was made if that's later.
        let made = card["createdAtMs"] as? Int64
        now = ends.map { ends in max(ends - 60_000, made.flatMap { $0 < ends ? $0 : nil } ?? .min) } ?? made ?? 1_800_000_000_000
    }

    /// A signature with the smaller one of its two possible `s`, and its twin with the larger one. Both are good.
    static func signatures(over bytes: Data) throws -> (small: Data, large: Data) {
        let raw = [UInt8](try key.signature(for: bytes).rawRepresentation)
        let order: [UInt8] = [255, 255, 255, 255, 0, 0, 0, 0] + Array(repeating: 255, count: 8)
            + [0xBC, 0xE6, 0xFA, 0xAD, 0xA7, 0x17, 0x9E, 0x84, 0xF3, 0xB9, 0xCA, 0xC2, 0xFC, 0x63, 0x25, 0x51]
        var other = Array(repeating: UInt8(0), count: 32)
        var borrow = 0
        for index in (0..<32).reversed() {
            let digit = Int(order[index]) - Int(raw[32 + index]) - borrow
            borrow = digit < 0 ? 1 : 0
            other[index] = UInt8(digit + borrow * 256)
        }
        let der = try [Array(raw[32...]), other].sorted { $0.lexicographicallyPrecedes($1) }.map {
            try P256.Signing.ECDSASignature(rawRepresentation: Data(raw[..<32] + $0)).derRepresentation
        }
        return (der[0], der[1])
    }
}

/// What a reader says of a card, field by field, so that two readers can be compared. The app has no reader of its own for
/// permission cards (`PermissionReading`).
struct SignedReading {
    /// Whether it's a card that is answered with a signature at all.
    var isSigned = true
    /// Whether the person can say yes to it here. If not, `why` has the reader's own reason, which is only printed.
    var offersYes = false
    var why = ""
    var fields: [String: String] = [:]

    /// The names of the fields that differ, each with what the app and the library say. Only a card that both would let the
    /// person allow has fields that matter.
    static func differences(app: Self, library: Self) -> [String: String] {
        if app.isSigned != library.isSigned {
            return ["is signed": "app: \(app.isSigned) \(app.why), library: \(library.isSigned) \(library.why)"]
        }
        if app.offersYes != library.offersYes {
            return ["offers yes": "app: \(app.offersYes) \(app.why), library: \(library.offersYes) \(library.why)"]
        }
        guard app.offersYes else { return [:] }
        return Set(app.fields.keys).union(library.fields.keys).reduce(into: [:]) { found, name in
            let (one, other) = (app.fields[name], library.fields[name])
            if one != other { found[name] = "app: \(one ?? "nothing"), library: \(other ?? "nothing")" }
        }
    }
}

// MARK: The app's own readers

extension SignedReading {
    /// What the app's Swift readers say, through the same record that its pages use.
    static func app(_ card: SignedSample.Object, phone: SignedPhone) -> Self {
        let record: ElicitationRecord
        do { record = try ElicitationRecord(wire: card, vault: SignedSample.home(card)) } catch { return Self(why: "\(error)") }
        switch record.kind {
        case "flow_install": return install(record, phone: phone)
        case "secret_use": return secretUse(record, phone: phone)
        case ConfigPlanCard.kind: return settings(record, phone: phone)
        case VaultAccessCard.kind: return vaultAccess(record, phone: phone)
        default: return Self(isSigned: false)
        }
    }

    private static func install(_ record: ElicitationRecord, phone: SignedPhone) -> Self {
        guard record.isFlowInstallSecrets, let wire = record.flowSecrets else { return Self(isSigned: false, why: "plain install") }
        guard !record.inputsUnreadable, let yes = record.soleOrdinaryOption(effect: .grant)?.id else { return Self(why: "options") }
        var reading = Self(offersYes: true)
        reading.fields["choices"] = yes
        var signed: [Data?]
        if wire.requiresVaultFlowAnswer {
            guard let body = FlowSecretsCard.grantsBody(record, filingMachineID: phone.machineID, filingMemberID: phone.members.first)
            else { return Self(why: "unreadable") }
            guard body.connections.isEmpty || body.connections.allSatisfy(\.statement.isFleetEntry) else {
                return Self(why: FlowSecretsCard.unsupportedAnswerLine)
            }
            let requests = body.connections.map(\.request)
            if body.items.isEmpty {
                // The app asks the vault once for each connection, all behind one check of the person.
                signed = requests.map { envelope([$0], .version, fingerprint: SignedPhone.fingerprint, phone: phone) }
            } else if body.signsList {
                let vault = requests.isEmpty ? nil
                    : envelope(requests, .version, fingerprint: SignedPhone.fingerprint, phone: phone)
                signed = [body.signatureList(envelope: vault)?.text(fingerprint: SignedPhone.fingerprint)]
            } else {
                signed = [SignatureList.text(only: body.items[0].permission.served.record, fingerprint: SignedPhone.fingerprint)]
            }
            reading.fields["signs a list"] = "\(body.signsList)"
        } else {
            guard let body = FlowSecretsCard.body(record, members: SecretVaultMembers(memberIDs: phone.members)) else {
                return Self(why: "unreadable")
            }
            signed = [envelope(body.items.map(\.request), .version, fingerprint: SignedPhone.pairing, phone: phone)]
            reading.fields["signs a list"] = "false"
        }
        reading.fields["takes a list"] = "\(record.signatureList)"
        reading.fields["sign \(yes)"] = signed.map(text).joined(separator: "\n")
        return reading
    }

    private static func secretUse(_ record: ElicitationRecord, phone: SignedPhone) -> Self {
        let items = SecretUseCard.items(record, members: SecretVaultMembers(memberIDs: phone.members))
        let readable = items.filter { $0.readable != nil }
        guard record.soleOrdinaryOption(effect: .grant) != nil, SecretUseCard.bodyProblem(record) == nil,
              !SecretUseCard.hasOnlyUnattributedRequests(items), !SecretUseCard.hasOnlyUnattributedRequests(readable),
              !readable.isEmpty else {
            return Self(why: "unreadable")
        }
        var reading = Self(offersYes: true)
        let lengths = SecretUseCard.offeredDurations(readable)
        reading.fields["choices"] = lengths.map(\.rawValue).joined(separator: " ")
        reading.fields["requests"] = readable.compactMap(\.requestID).joined(separator: " ")
        let requests = readable.compactMap(\.readable?.request)
        let fingerprint = SecretApprovalMode(requests) == .fleet ? SignedPhone.fingerprint : SignedPhone.pairing
        for length in lengths {
            reading.fields["sign \(length.rawValue)"] = text(envelope(requests, length, fingerprint: fingerprint, phone: phone))
        }
        return reading
    }

    private static func settings(_ record: ElicitationRecord, phone: SignedPhone) -> Self {
        guard let plan = record.configPlan, let binding = ConfigPlanCard.binding(record),
              record.option(id: ConfigPlanCard.approveChoice) != nil else { return Self(why: "unreadable") }
        guard ConfigPlanCard.isFullyShown(plan) else { return Self(why: "not fully shown") }
        let statement = ConfigConsentStatement(facts: SignedPhone.facts, card: binding, decision: .approved,
                                               issuedAtMs: UInt64(clamping: phone.now))
        return Self(offersYes: true, fields: ["choices": "approve", "sign approve": text(statement.canonicalBytes)])
    }

    private static func vaultAccess(_ record: ElicitationRecord, phone: SignedPhone) -> Self {
        guard let statement = record.vaultAccess, VaultAccessCard.Choice.allow.isOffered(on: record) else {
            return Self(why: "unreadable")
        }
        let bytes = try? VaultAccessApproval.envelope(for: statement, fingerprint: SignedPhone.pairing, issuedAtMillis: phone.now)
        return Self(offersYes: true, fields: ["choices": "allow", "sign allow": text(bytes)])
    }

    private static func envelope(_ requests: [SecretUseRequest], _ length: SecretModule.Duration, fingerprint: String,
                                 phone: SignedPhone) -> Data? {
        try? SecretApproval.envelope(requests, decision: .allow, duration: length, deviceFingerprint: fingerprint,
                                     now: Date(timeIntervalSince1970: Double(phone.now) / 1_000))
    }

    static func text(_ bytes: Data?) -> String { bytes.map { String(decoding: $0, as: UTF8.self) } ?? "nothing" }
}

// MARK: The shared library

extension SignedReading {
    static func library(_ data: Data, phone: SignedPhone) -> Self {
        let card: SignedCard
        do throws(Refusal) {
            card = try SignedCard(data, place: .init(thisComputer: phone.machineID,
                                                      thisVault: SignedSample.home(try? JSONSerialization.jsonObject(with: data)),
                                                      fonsos: .judgedByApp))
        } catch {
            return Self(isSigned: ![.notHere(why: .otherKind), .notHere(why: .plainInstall)].contains(error), why: "\(error)")
        }
        let contents = card.contents
        guard contents.onlyNo.isEmpty, !contents.choices.isEmpty else {
            return Self(why: "\(contents.onlyNo) \(contents.nothingOn.map { "\($0)" } ?? "")")
        }
        var reading = Self(offersYes: true)
        reading.fields["choices"] = contents.choices.map(\.id).joined(separator: " ")
        switch contents.facts {
        case .secretUse: reading.fields["requests"] = contents.on.joined(separator: " ")
        case .install:
            reading.fields["signs a list"] = "\(contents.signsAList)"
            reading.fields["takes a list"] = "\(contents.takesAList)"
        case .permission, .permissions, .settings, .vaultAccess, nil: break
        }
        for choice in contents.choices {
            let toSign: ToSign
            do throws(Refusal) {
                toSign = try card.prepare(.init(
                    choice: choice.id, nowMs: phone.now, clock: .computer, key: SignedPhone.fingerprint, pairing: SignedPhone.pairing,
                    session: .init(computer: SignedPhone.facts.computer, pairing: SignedPhone.facts.deviceFingerprint,
                                   pairingID: SignedPhone.facts.pairingID)))
            } catch {
                reading.fields["sign \(choice.id)"] = "\(error)"
                continue
            }
            reading.fields["sign \(choice.id)"] = text(toSign.bytes)
        }
        return reading
    }

    static func answer(_ toSign: ToSign, signature: Data) throws -> String {
        guard case let .toTheCard(text) = try toSign.answer(signature: signature, publicKey: SignedPhone.publicKey, clientFeatures: []),
              let members = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? SignedSample.Object else { return "no answer to a card" }
        return SecretCanonicalJSON.encode(members).map { String(decoding: $0, as: UTF8.self) } ?? "not canonical"
    }
}
