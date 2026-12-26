import CryptoKit
import Foundation
import SignedKit
import Testing
@testable import Alfonso

/// "Keep these permissions?" for plugins, when a second computer joins: Service Connections' own recording of what it files.
struct KeptPluginPermissionsTests {
    private typealias Object = [String: Any]

    private func file(_ name: String) throws -> Object {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/keep-permissions-v1")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("\(name).json"))) as? Object)
    }

    /// The filed card as Approvals serves it, which draws each permission and names who it's for.
    private func card(_ name: String) throws -> PermissionCard {
        let params = try #require((file(name)["request"] as? Object)?["params"] as? Object)
        let filed = try #require(params["grant"] as? Object)
        var names = DrawnPermission.Names()
        names.computers = [String(repeating: "0", count: 31) + "a": ("Studio", "paired"), String(repeating: "0", count: 31) + "b": ("Laptop", "paired")]
        names.holders = ["agent_birch": ("Birch", "directory"), "agent_cedar": ("Cedar", "directory")]
        for (id, subject) in filed["subject_names"] as? [String: String] ?? [:] { names.subjects[id] = (subject, "guard") }
        func drawn(_ entry: Object) throws -> Object {
            let payload = try BatchFixtures.object(#require((entry["payload_b64url"] as? String).flatMap(Base64URL.decode)))
            return try entry.merging(["card": DrawnPermission.card(payload, names: names)]) { $1 }
        }
        var served = filed
        served["subject_names"] = nil
        if let records = filed["records"] as? [Object] { served["records"] = try records.map(drawn) } else { served = try drawn(served) }
        return try BatchFixtures().card(served)
    }

    /// Who, with what, for what, and what they may do. What runs without a question says "Always".
    private func said(_ card: PermissionCard) -> [String] {
        card.rows.map { row in
            ([row.holder.shownName, row.subject.shownName, row.resource?.label].compactMap(\.self) + row.abilities.map(\.label)).joined(separator: " · ")
        }
    }

    private static let mail = "Birch · Mail (me@example.com) · anna@example.com · Always send email"
    private static let note = "Cedar · Mail · Always use save_note"
    private static let post = "Cedar · Post · Change things after asking you · Read"

    /// One card and one check for all of them, each with a record of its own.
    @Test(arguments: [
        ("card-three", [mail, note, post]), ("card-one", [post]), ("card-after-one-ended", [mail, note]), ("card-after-update", [post]),
        ("move-card", ["Cedar · Mail · Change things after asking you · Read", note, "Cedar · Mail (me@example.com) · anna@example.com · Always send email"]),
    ])
    func theCardSaysWhatIsKept(_ name: String, _ lines: [String]) throws {
        let card = try card(name)
        #expect(card.keepsExisting && card.title == "Keep these permissions?")
        #expect(said(card) == lines)
        #expect(card.permissions.count == lines.count && card.says.allSatisfy { $0.rows.count == 1 })
        // Another form of a permission that was signed before takes its place.
        #expect(card.says.flatMap(\.replaces).count == (name == "card-after-update" ? 1 : 0))
    }

    /// Approvals' recording of the same card: what it serves reads the same, and each device's one signature is over what
    /// this phone would sign for it.
    @Test func approvalsServesTheSameCardAndTakesTheListAsThePhoneMakesIt() throws {
        typealias S = SignatureListSamples
        let sample = S(folder: "grant-card-batch-v2", card: "plugins")
        let served = try sample.served()
        let record = try ElicitationRecord(wire: served)
        let card = try #require(record.permissionCard)
        #expect(record.signatureList && card.keepsExisting && card.title == "Keep these permissions?")
        #expect(said(card) == [Self.mail, Self.note, Self.post])

        let nowMs = try SignedPhone(served).now
        let devices = try S.object(S.file(sample.folder, "signing-input"), "two-records")
        for name in ["local-desktop", "paired-desktop", "paired-phone"] {
            let proof = try S.object(sample.recorded(name), "answer", "params", "grantListSignature")
            let key = try S.decoded(S.object(devices, name), "public_key_b64url")
            let fingerprint = Hex.lowercase(Data(SHA256.hash(data: key)))
            #expect(proof["signer"] as? String == fingerprint)
            let toSign = try #require(card.prepare(PermissionCard.approve, key: fingerprint, nowMs: nowMs, clock: .computer))
            #expect(try SecretSignature.isValid(S.decoded(proof, "signature_b64url"), for: toSign.bytes, publicKey: key), "\(name)")
        }
    }
}
