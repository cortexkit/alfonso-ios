import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// The vault's `secrets-page-fleet-v1.2` samples (tag at claustrum b81d0ee5),
/// copied byte for byte into `Fixtures/secrets-page-fleet-v1`. Every reply came from the vault's real `secret.list` and
/// `secret.revoke_grant` handlers, on the phone route (`phone`) and the
/// Desktop's (`desktop`).
enum SecretsPageFleetSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("secrets-page-fleet-v1")
    /// The digest `SHA256SUMS` records for `cases.json`.
    static let casesSHA256 = "fb7b2a9db9e3a8ad3fcd84969ccd9b87c16b3d852f93a22f32b4f208eb55a7f8"
    /// The two other computers the samples name.
    static let studio = "fed-computer:2222bbbb2222bbbb2222bbbb2222bbbb"
    static let third = "fed-computer:3333cccc3333cccc3333cccc3333cccc"

    static func cases() throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent("cases.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func exchange(_ name: String, route: String) throws -> [String: Any] {
        let named = try #require(try cases()[name] as? [String: Any], "\(name): no such case")
        return try #require(named[route] as? [String: Any], "\(name): no \(route) route")
    }

    /// The `result` body a route answered for one case.
    static func result(_ name: String, route: String = "phone") throws -> [String: Any] {
        let reply = try #require(try exchange(name, route: route)["reply"] as? [String: Any])
        return try #require(reply["result"] as? [String: Any])
    }

    static func data(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func text(_ object: [String: Any]) throws -> String {
        String(decoding: try data(object), as: UTF8.self)
    }

    // MARK: Expected models

    static func deployKey(grants: [SecretGrantSummary] = [], fleetGrants: [SecretFleetGrant] = []) -> SecretListEntry {
        SecretListEntry(
            name: "deploy-key", kind: "agent_api_key", incarnation: "0123456789abcdef0123456789abcdef", state: "active",
            scope: .apiKey(host: "api.example.test", pathPrefix: "/v1", location: "authorization_bearer"),
            grants: grants, flowGrants: [], fleetGrants: fleetGrants)
    }

    /// A permanent copy held by `agent_build`, as every copy in the samples is.
    static func copy(_ id: String, digest: String, state: SecretFleetGrant.State, isBeingRemoved: Bool = false) -> SecretFleetGrant {
        SecretFleetGrant(grantID: id, holder: .agent(agentID: "agent_build", workers: false), duration: "permanent",
                         recordDigest: digest, state: state, isBeingRemoved: isBeingRemoved)
    }

    /// The recorded list with a copy that was revoked and still counts on its
    /// computer, as the vault sent it before these recordings: the row
    /// doesn't say that its removal is on its way.
    static func pendingRemovalFromAnOlderVault() throws -> [String: Any] {
        var result = try result("copy_removal_pending")
        var computers = try #require(result["other_computers"] as? [[String: Any]])
        var secrets = try #require(computers[0]["secrets"] as? [[String: Any]])
        var grants = try #require(secrets[0]["fleet_grants"] as? [[String: Any]])
        try #require(grants[0].removeValue(forKey: "removing") as? Bool == true)
        secrets[0]["fleet_grants"] = grants
        computers[0]["secrets"] = secrets
        result["other_computers"] = computers
        return result
    }

    static func copies(_ computer: String, _ name: String, fresh: Bool, _ grants: [SecretFleetGrant]) -> SecretOtherComputer {
        SecretOtherComputer(memberID: computer, secrets: [SecretFleetCopies(name: name, hasFreshReport: fresh, grants: grants)])
    }

    static func fleet(_ others: [SecretOtherComputer], complete: Bool = true) -> SecretFleetListing {
        SecretFleetListing(catchUpComplete: complete, otherComputers: others)
    }

    /// What each recorded `secret.list` reply must decode to.
    static func expected(_ name: String) throws -> SecretInventory {
        switch name {
        case "forwarded":
            let grant = SecretGrantSummary(
                grantID: "01JFWD0000000000000000GRNT", scope: .init(owner: "reserved:prefrontal", kind: "head", ref: "scope"),
                coverage: "scope", duration: "permanent", expiresAtMillis: nil, lastUsedMillis: nil, agentID: .named("agent_build"))
            return SecretInventory(secrets: [deployKey(grants: [grant])], sshKeys: [])
        case "catch_up_incomplete":
            return SecretInventory(secrets: [deployKey()], sshKeys: [], fleet: fleet([], complete: false))
        case "copy_live":
            return SecretInventory(secrets: [deployKey()], sshKeys: [], fleet: fleet([copies(studio, "deploy-key", fresh: true, [
                copy("0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a",
                     digest: "94ce3f14a3cb369ac8389ab898f44026fe4c59e6b81f37d3121dddeb94b23907", state: .live),
            ])]))
        case "copy_unconfirmed":
            return SecretInventory(secrets: [deployKey()], sshKeys: [], fleet: fleet([copies(studio, "deploy-key", fresh: false, [
                copy("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b",
                     digest: "f47f86d520769728ac018205cef05f1f40a096dcd9c58aaf8165db79e1145e92", state: .unconfirmed),
            ])]))
        case "copy_removal_pending", "copy_removed":
            return SecretInventory(secrets: [deployKey()], sshKeys: [], fleet: fleet([copies(studio, "deploy-key", fresh: false, [
                copy("0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c",
                     digest: "929e35301b9ae0c3ca029b41293db105873857a4dee28492f9460565d14bedc1",
                     state: name == "copy_removed" ? .removed : .live, isBeingRemoved: name == "copy_removal_pending"),
            ])]))
        case "two_digests":
            return SecretInventory(secrets: [deployKey()], sshKeys: [], fleet: fleet([copies(studio, "deploy-key", fresh: true, [
                copy("0d0d0d0d0d0d0d0d0d0d0d0d0d0d0d0d",
                     digest: "973b71144a0d216a7aad357ec7844b17d23610ec53f584dc1214d2b122864a62", state: .unconfirmed),
                copy("0d0d0d0d0d0d0d0d0d0d0d0d0d0d0d0d",
                     digest: "ce1d1e657ff9c86bb8dce31b1ad32021e73b653e9edffe098a9cd2e2b8a2888d", state: .held),
            ])]))
        case "copy_secret_missing_here":
            return SecretInventory(secrets: [deployKey()], sshKeys: [], fleet: fleet([
                copies(studio, "deploy-key", fresh: false, [
                    copy("0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f",
                         digest: "b15661264457e2da61be9d90fa86e9607f8196905a17cded610187963ca06a29", state: .unconfirmed),
                ]),
                copies(third, "studio-only-key", fresh: false, [
                    copy("0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e",
                         digest: "354b730a3b4e66b6c677887e1a79f74061fe94a851a6532cc2560989f789cf21", state: .unconfirmed),
                ]),
            ]))
        default:
            Issue.record("\(name): no expectation written")
            throw CancellationError()
        }
    }

    /// The grants `fleet_own_grants` records on this computer's own secrets,
    /// in its order.
    static func ownGrantsExpected() -> [SecretFleetGrant] {
        let head = SecretFleetGrant.Holder.agent(agentID: "agent_head", workers: false)
        return [
            SecretFleetGrant(grantID: "01010101010101010101010101010101", holder: head, duration: "permanent",
                             recordDigest: "0aaca0a882bd40109c1a7c5be4a7b9ebd0b692f16839795dc7bd49e6a31e6b90", state: .live),
            SecretFleetGrant(grantID: "01JFWD00000000000000001NCE", holder: head, duration: "once",
                             expiresAtMillis: 1_766_000_300_000, state: .live),
            SecretFleetGrant(grantID: "01JFWD0000000000000000SESS", holder: head, duration: "session",
                             expiresAtMillis: 1_766_003_600_000, lastUsedMillis: 1_765_999_970_000, state: .live),
            SecretFleetGrant(grantID: "02020202020202020202020202020202", holder: .agent(agentID: "agent_lead", workers: true),
                             duration: "permanent",
                             recordDigest: "21e029c6a0975ff996068d39207e40013668b02fbc348b0899286efba0d5e8ca", state: .live),
            SecretFleetGrant(grantID: "03030303030303030303030303030303", holder: .agent(agentID: "agent_quick", workers: false),
                             duration: "hour", expiresAtMillis: 1_766_001_800_000,
                             recordDigest: "41b1916c4ae634f2e84707adbabf5c4f1774799948f48d6ef3159b9ef80a6747", state: .live),
            SecretFleetGrant(grantID: "04040404040404040404040404040404",
                             holder: .flow(flowID: "nightly-deploy", version: 3, installID: "install-1"), duration: "version",
                             lastUsedMillis: 1_765_999_880_000, methods: ["GET", "POST"],
                             recordDigest: "0065253dae6feef779612ac2488fc2de7f494d4ba2b3433f7b01dc1dd57123e6", state: .live),
        ]
    }
}
