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
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secrets-page-fleet-v1")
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

@MainActor
struct SecretsPageFleetTests {
    private typealias Samples = SecretsPageFleetSamples

    nonisolated static let listCases = ["forwarded", "catch_up_incomplete", "copy_live", "copy_unconfirmed", "copy_removal_pending", "copy_removed",
                            "two_digests", "copy_secret_missing_here"]

    @Test func theSamplesAreTheRecordedOnes() throws {
        let cases = try Data(contentsOf: Samples.folder.appendingPathComponent("cases.json"))
        #expect(Hex.lowercase(Data(SHA256.hash(data: cases))) == Samples.casesSHA256)
        let sums = try String(contentsOf: Samples.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        #expect(sums == "\(Samples.casesSHA256)  cases.json\n")
    }

    /// Every recorded `secret.list` case has a decoding test here, so a case
    /// added to the samples can't go unread.
    @Test func everyListCaseIsCovered() throws {
        let cases = try Samples.cases()
        // Read the phone route directly: `Samples.exchange` records an issue
        // for a missing route even under `try?`, and some cases have none.
        let phoneRequests = cases.compactMapValues { value -> [String: Any]? in
            guard let phone = (value as? [String: Any])?["phone"] as? [String: Any] else { return nil }
            return phone["request"] as? [String: Any] ?? [:]
        }
        let listed = phoneRequests.filter { $0.value["method"] as? String == "secret.list" }.keys
        #expect(Set(listed) == Set(Self.listCases + ["fleet_own_grants"]))
        // The only cases without a phone route record exchanges between two
        // vaults that the phone never makes, so a new case the phone should
        // read can't be skipped here unnoticed.
        let phoneless = Set(cases.keys).subtracting(phoneRequests.keys)
        #expect(phoneless == ["grant_states"], "cases without a phone route: \(phoneless.sorted())")
    }

    @Test(arguments: listCases) func aRecordedListDecodesToItsModel(_ name: String) throws {
        let expected = try Samples.expected(name)
        for route in ["phone", "desktop"] {
            let body = try Samples.data(try Samples.result(name, route: route))
            #expect(try SecretReply.inventory(from: body) == expected, "\(name) on the \(route) route")
            #expect(try SecretReply.list(from: body) == expected.secrets, "\(name) on the \(route) route")
        }
    }

    @Test func aForwardingVaultReadsAsBefore() throws {
        let inventory = try SecretReply.inventory(from: Samples.data(try Samples.result("forwarded")))
        #expect(inventory.fleet == nil)
        #expect(inventory.secrets.allSatisfy { $0.fleetGrants.isEmpty })
        // Fleet members on a reply without `mode` are not read: only a fleet
        // vault's listing carries them.
        var stray = try Samples.result("forwarded")
        var secrets = try #require(stray["secrets"] as? [[String: Any]])
        secrets[0]["fleet_grants"] = "not read"
        stray["secrets"] = secrets
        stray["catch_up"] = ["complete": false]
        #expect(try SecretReply.inventory(from: Samples.data(stray)) == inventory)
    }

    /// The vault's own grants, including a sudo grant on a local program and
    /// an ssh signing grant on an enrolled key, as the vault records them.
    @Test func thisComputersGrantsDecode() throws {
        let head = SecretFleetGrant.Holder.agent(agentID: "agent_head", workers: false)
        for route in ["phone", "desktop"] {
            let inventory = try SecretReply.inventory(from: Samples.data(try Samples.result("fleet_own_grants", route: route)))
            #expect(inventory.secrets.map(\.name) == ["deploy-key", "root-sudo"], "\(route) route")
            #expect(inventory.secrets.first?.fleetGrants == Samples.ownGrantsExpected(), "\(route) route")
            let sudo = SecretFleetGrant(
                grantID: "01JFWD0000000000000000R00T", holder: head, duration: "once", expiresAtMillis: 1_766_000_300_000,
                localUse: try SecretLocalGrant(object: ["program": "sudo", "use": "sudo_password", "target": ["user": "root"]],
                                               duration: "once"),
                state: .live)
            #expect(inventory.secrets.last?.fleetGrants == [sudo], "\(route) route")
            let ssh = SecretFleetGrant(
                grantID: "01JFWD00000000000000000SSH", holder: head, duration: "session", expiresAtMillis: 1_766_086_400_000,
                localUse: try SecretLocalGrant(
                    object: ["program": "ssh", "use": "ssh_sign", "target": ["user": "alice", "host": "127.0.0.1", "port": 22]],
                    duration: "session"),
                state: .live)
            let key = SecretSSHKeySummary(credentialID: "signing:deploy-ssh", incarnation: "fedcba9876543210fedcba9876543210",
                                          fingerprint: "SHA256:ACp7het+5at0PuMIyNhhqe8OXAJ9oehORSHEyzwQYcg", grants: [],
                                          fleetGrants: [ssh])
            #expect(inventory.sshKeys == [key], "\(route) route")
        }
    }

    @Test(arguments: ["forwarded", "fleet2", "", "FLEET"]) func aReservedModeIsRefused(_ mode: String) throws {
        var result = try Samples.result("copy_live")
        result["mode"] = mode
        let body = try Samples.data(result)
        #expect(throws: SecretReplyFault.malformed("mode")) { try SecretReply.inventory(from: body) }
        #expect(throws: SecretReplyFault.malformed("mode")) { try SecretReply.list(from: body) }
    }

    @Test func aNullModeIsRefused() throws {
        var result = try Samples.result("forwarded")
        result["mode"] = NSNull()
        #expect(throws: SecretReplyFault.malformed("mode")) { try SecretReply.inventory(from: Samples.data(result)) }
    }

    /// A reserved mode leaves the page without a list, on the line it shows
    /// for any reply it can't read.
    @Test func aReservedModeShowsNoList() async throws {
        var result = try Samples.result("copy_live")
        result["mode"] = "fleet2"
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretList, .body(try Samples.text(result)))
        let model = SecretsViewModel(home: .fixed(session: fixture.session(), memberID: SecretFakeVault.memberID,
                                                  computerName: "Studio"))
        await model.reload()
        #expect(model.entries.isEmpty)
        #expect(model.fleetPage == nil)
        #expect(model.phase == .failed(TroubleNote(SecretsViewModel.readFailureLine(
            .transport(SecretReplyFault.malformed("mode").sentence), computer: "Studio"))))
    }

    @Test func anUnknownStateDrawsWithoutAStateLine() throws {
        var result = try Samples.result("copy_live")
        var others = try #require(result["other_computers"] as? [[String: Any]])
        var secrets = try #require(others[0]["secrets"] as? [[String: Any]])
        var grants = try #require(secrets[0]["fleet_grants"] as? [[String: Any]])
        grants[0]["state"] = "migrating"
        secrets[0]["fleet_grants"] = grants
        others[0]["secrets"] = secrets
        result["other_computers"] = others
        let inventory = try SecretReply.inventory(from: Samples.data(result))
        let grant = try #require(inventory.fleet?.otherComputers.first?.secrets.first?.grants.first)
        #expect(grant.state == .other("migrating"))
        #expect(grant.offersRevoke)
        #expect(SecretFleetPresentation.copyStateLine(grant.state, computer: "Studio") == nil)
        #expect(SecretFleetPresentation.ownStateLine(grant.state) == nil)
    }

    @Test func stateLinesUseTheDesignsWords() {
        #expect(SecretFleetPresentation.ownStateLine(.held)?.0 == "Not active yet")
        #expect(SecretFleetPresentation.ownStateLine(.removed)?.0 == "Removing…")
        #expect(SecretFleetPresentation.ownStateLine(.live) == nil)
        #expect(SecretFleetPresentation.copyStateLine(.live, computer: "Studio")?.0 == "Allowed on Studio")
        #expect(SecretFleetPresentation.copyStateLine(.held, computer: "Studio")?.0 == "Not active yet on Studio")
        #expect(SecretFleetPresentation.copyStateLine(.removed, computer: "Studio")?.0 == "Removed on Studio")
        #expect(SecretFleetPresentation.copyStateLine(.unconfirmed, computer: "Studio")?.0 == "Not confirmed by Studio")
        #expect(SecretFleetPresentation.copyStateLine(.held, computer: nil)?.0
            == "Not active yet on a computer that isn't paired here")
        #expect(SecretFleetPresentation.unpairedHeading == "A computer that isn't paired here")
        #expect(SecretFleetPresentation.mayDifferNote("Studio") == "May not be the same key as Studio's")
        #expect(SecretFleetPresentation.catchUpLine("Studio")
            == "Studio is still catching up with your other computers. Permissions show here when it's done.")
    }

    @Test func revokeIsOfferedOnEveryGrantButARemovedOneAndAFlows() throws {
        let removed = try #require(try Samples.expected("copy_removed").fleet?.otherComputers.first?.secrets.first?.grants.first)
        #expect(!removed.offersRevoke)
        let own = Samples.ownGrantsExpected()
        #expect(own.map(\.offersRevoke) == [true, true, true, true, true, false])
    }

    // MARK: Computers

    /// A copy's computer is named by matching `fed-computer:<id>` against each
    /// pairing's static key: the id is the first 16 bytes of the key's
    /// SHA-256, in lowercase hex.
    @Test func aCopysComputerIsNamedFromItsPairing() throws {
        let key = "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"
        let bytes = try #require(Hex.data(key, length: 64))
        let id = "fed-computer:" + Hex.lowercase(Data(SHA256.hash(data: bytes).prefix(16)))
        #expect(id == "fed-computer:300c9c9603b92a4b39ed3958bf924011")
        let pairings: [(key: String, name: String?)] = [
            (key: String(repeating: "ab", count: 32), name: "Laptop"), (key: key, name: "Studio"),
        ]
        #expect(SecretFleetPresentation.computerName(id, pairings: pairings) == "Studio")
        #expect(SecretFleetPresentation.computerName(Samples.studio, pairings: pairings) == nil)
    }

    @Test func thePageNamesPairedComputersAndGroupsCopies() async throws {
        let key = "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"
        var result = try Samples.result("copy_secret_missing_here")
        var others = try #require(result["other_computers"] as? [[String: Any]])
        others[0]["computer"] = "fed-computer:300c9c9603b92a4b39ed3958bf924011"
        result["other_computers"] = others
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretList, .body(try Samples.text(result)))
        let home = SecretHome.Home(computerKey: "laptop-key", computerName: "Laptop", memberID: SecretFakeVault.memberID)
        let model = SecretsViewModel(home: SecretsHomeModel(
            computers: [SecretHomeComputer(key: key, name: "Studio", client: fixture.vault)],
            session: fixture.session(), home: home))
        await model.reload()
        let page = try #require(model.fleetPage)
        #expect(page.catchUpComplete)
        #expect(page.groups(for: "deploy-key").map(\.computer) == ["Studio"])
        #expect(page.onlyElsewhere == ["studio-only-key"])
        #expect(page.groups(for: "studio-only-key").map(\.computer) == [nil])
        #expect(page.secretName(ofCopy: "0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e") == "studio-only-key")
    }

    @Test func nothingAboutPermissionsShowsWhileCatchingUp() async throws {
        var result = try Samples.result("copy_secret_missing_here")
        result["catch_up"] = ["complete": false]
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretList, .body(try Samples.text(result)))
        let model = SecretsViewModel(home: .fixed(session: fixture.session(), memberID: SecretFakeVault.memberID,
                                                  computerName: "Laptop"))
        await model.reload()
        let page = try #require(model.fleetPage)
        #expect(!page.catchUpComplete)
        #expect(page.groups(for: "deploy-key").isEmpty)
        #expect(page.onlyElsewhere.isEmpty)
    }

    @Test func emptySecretsNamesTheVaultComputerAlreadyShownOnThePage() {
        let fixture = SecretSessionFixture()
        let model = SecretsViewModel(home: .fixed(session: fixture.session(), memberID: SecretFakeVault.memberID,
                                                   computerName: "Workshop"))
        #expect(model.emptyLine == "No secrets are stored on Workshop yet.")
    }

    // MARK: Revoke

    /// Revoke on another computer's copy goes to this computer's vault as
    /// `secret.revoke_grant {grant_id}`, once, and the page reads the list
    /// again whatever the answer.
    @Test func revokeOnACopySendsItsGrantIDOnce() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretList, .body(try Samples.text(try Samples.result("copy_live"))))
        await fixture.vault.always(.secretRevokeGrant,
                                   .body(try Samples.text(try Samples.result("copy_removed_revoke"))))
        let model = SecretsViewModel(home: .fixed(session: fixture.session(), memberID: SecretFakeVault.memberID,
                                                  computerName: "Laptop"))
        await model.reload()
        let copy = try #require(model.fleetPage?.groups(for: "deploy-key").first?.copies.grants.first)
        let reads = await fixture.vault.calls(.secretList).count
        await model.revoke(try #require(copy.agentSummary), on: model.session)
        // The fake records every parameter name a call carried in `keys`, so
        // the expected call names `grant_id` there too.
        let revokes = await fixture.vault.calls(.secretRevokeGrant)
        #expect(revokes == [.init(method: "secret.revoke_grant", params: ["grant_id": "0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a"],
                                  keys: ["grant_id"])], "the phone sent \(revokes)")
        #expect(await fixture.vault.calls(.secretList).count == reads + 1)
    }

    /// The other computer goes on listing the permission until it has heard of
    /// the revoke. The page says so and doesn't offer Revoke again, also if the
    /// vault doesn't mark the row as being removed.
    @Test func aRevokedCopySaysThatItStillCountsUntilItsComputerHasHeardOfIt() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretList, .body(try Samples.text(try Samples.pendingRemovalFromAnOlderVault())))
        await fixture.vault.always(.secretRevokeGrant, .body(try Samples.text(try Samples.result("copy_removed_revoke"))))
        let model = SecretsViewModel(home: .fixed(session: fixture.session(), memberID: SecretFakeVault.memberID,
                                                  computerName: "Laptop"))
        let page = SecretsScreen(model: model, directory: SecretUseSamples.directory(), sceneState: .foregroundInactive)
        page.view.frame = CGRect(x: 0, y: 0, width: 402, height: 2_000)
        func shows(_ line: String) -> Bool {
            page.view.setNeedsLayout()
            page.view.layoutIfNeeded()
            return Self.labels(in: page.view).contains { $0.text == line }
        }
        let still = "Removing… It still counts on a computer that isn't paired here until that computer has heard of it."
        await model.reload()
        #expect(shows("Allowed on a computer that isn't paired here") && shows("Revoke") && !shows(still))

        let copy = try #require(model.fleetPage?.groups(for: "deploy-key").first?.copies.grants.first)
        await model.revoke(try #require(copy.agentSummary), on: model.session)
        await model.reload()
        #expect(shows(still) && !shows("Revoke") && !shows("Allowed on a computer that isn't paired here"))
        #expect(model.notice == nil)

        await fixture.vault.always(.secretList, .body(try Samples.text(try Samples.result("copy_removed"))))
        await model.reload()
        #expect(shows("Removed on a computer that isn't paired here") && !shows("Revoke") && !shows(still))
        #expect(model.revokedElsewhere.isEmpty)
    }

    /// The vault says itself that a permission was removed on one of the
    /// person's devices. This page never revoked it and still says so.
    @Test func aCopyRemovedOnAnotherDeviceSaysSo() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretList, .body(try Samples.text(try Samples.result("copy_removal_pending"))))
        let model = SecretsViewModel(home: .fixed(session: fixture.session(), memberID: SecretFakeVault.memberID,
                                                  computerName: "Laptop"))
        let page = SecretsScreen(model: model, directory: SecretUseSamples.directory(), sceneState: .foregroundInactive)
        page.view.frame = CGRect(x: 0, y: 0, width: 402, height: 2_000)
        await model.reload()
        page.view.layoutIfNeeded()
        let texts = Self.labels(in: page.view).compactMap(\.text)
        #expect(texts.contains("Removing… It still counts on a computer that isn't paired here until that computer has heard of it."))
        #expect(!texts.contains("Revoke") && model.revokedElsewhere.isEmpty)
    }

    /// The phone's request body for a copy is the one the vault recorded.
    @Test func theRevokeRequestIsTheRecordedOne() throws {
        let exchange = try Samples.exchange("copy_removed_revoke", route: "phone")
        let request = try #require(exchange["request"] as? [String: Any])
        #expect(request["method"] as? String == FedOperation.secretRevokeGrant.rawValue)
        let params = try #require(request["params"] as? [String: String])
        #expect(SecretRequest.revokeGrant(grantID: "0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c") == params)
        #expect(try SecretReply.revokeOutcome(from: Samples.data(try Samples.result("copy_removed_revoke"))))
    }

    // MARK: Layout

    private static let now = Date(timeIntervalSince1970: 1_766_000_000)

    private static func copyRow(_ category: UIContentSizeCategory, width: CGFloat, state: SecretFleetGrant.State = .live,
                                directory: AgentCreatureDirectory) throws -> UIView {
        let grant = SecretFleetGrant(grantID: "0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a",
                                     holder: .agent(agentID: "agent-A", workers: false), duration: "permanent", state: state)
        let summary = try #require(grant.agentSummary)
        let agent = SecretPresentation.agent(summary) { directory.entry(agentID: $0) }
        let line = try #require(SecretFleetPresentation.copyStateLine(state, computer: "Studio"))
        return SecretGrantRow(grant: summary, agent: agent, isRevoking: false, revoke: {},
                              stateLine: (line.0, SecretFleetColors.color(line.1)), offersRevoke: grant.offersRevoke)
            .box(width: width, category: category, now: now, directory: directory).make()
    }

    private static func words(_ row: UIView) throws -> UIView {
        try #require(row.subviews.first { $0.tag == 1 })
    }

    private static func lines(_ words: UIView) -> [String] {
        words.subviews.sorted { $0.frame.minY < $1.frame.minY }.map { view in
            (view as? UILabel).flatMap { $0.attributedText?.string ?? $0.text } ?? view.accessibilityLabel ?? ""
        }
    }

    private static func labels(in view: UIView) -> [UILabel] {
        view.subviews.flatMap { ($0 as? UILabel).map { [$0] } ?? [] + labels(in: $0) }
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func copyRowsKeepTheirThreeLines(_ category: UIContentSizeCategory) throws {
        let row = try Self.copyRow(category, width: 370, directory: SecretUseSamples.directory())
        #expect(Self.lines(try Self.words(row)) == ["ALF", "Until revoked · Not used yet", "Allowed on Studio"])
    }

    /// At the largest accessibility size the face and words take the row's
    /// width and Revoke sits on its own line under the words, starting where
    /// they start, so its label never breaks inside the word.
    @Test func rowsStackAtTheLargestAccessibilitySize() throws {
        let width: CGFloat = 370
        let category = UIContentSizeCategory.accessibilityExtraExtraExtraLarge
        let row = try Self.copyRow(category, width: width, directory: SecretUseSamples.directory())
        let words = try Self.words(row)
        let button = try #require(row.subviews.first { $0 is SecretActionButton })
        // Layout can land a hair off whole points, so positions and widths
        // are compared to within half a point.
        #expect(abs(words.frame.minX - (16 + 42)) < 0.5, "words start at \(words.frame.minX)")
        #expect(abs(words.frame.width - (width - 32 - 42)) < 0.5, "words are \(words.frame.width) wide")
        #expect(button.frame.minY >= words.frame.maxY)
        #expect(abs(button.frame.minX - words.frame.minX) < 0.5, "Revoke starts at \(button.frame.minX)")
        let revoke = try #require(Self.labels(in: button).first)
        let font = SecretTypography.chip.font(category)
        #expect(revoke.frame.height < 2 * font.lineHeight, "Revoke wrapped onto a second line")

        let side = try Self.copyRow(.large, width: width, directory: SecretUseSamples.directory())
        let sideButton = try #require(side.subviews.first { $0 is SecretActionButton })
        #expect(sideButton.frame.minX > (try Self.words(side)).frame.maxX, "Revoke sits beside the words at default sizes")
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func aRemovedCopyHasNoRevokeAndTakesTheWidth(_ category: UIContentSizeCategory) throws {
        let row = try Self.copyRow(category, width: 370, state: .removed, directory: SecretUseSamples.directory())
        #expect(!row.subviews.contains { $0 is SecretActionButton })
        #expect(try Self.words(row).frame.width == 370 - 32 - 42)
        #expect(Self.lines(try Self.words(row)).last == "Removed on Studio")
    }
}
