import CryptoKit
import Foundation
import Testing
@testable import Alfonso

@MainActor
struct PermissionsKeptRemovalTests {
    private static let sourceID = "paired-listing-key"
    private static let failed = "Revoked on Study computer. It couldn’t be confirmed elsewhere. Revoke it on any computer below where it’s still active."
    private static let removed = ["Revoked on Study computer"]
    private static let waiting = ["Juniper hasn’t confirmed this yet. It may still have access."]
    private static let complete = ["Revoked on all computers.", "Cedar: Revoked", "Juniper: Revoked"]
    private static let failedTwo = [failed, "Cedar: Pending", "Juniper: Active"]

    @Test func manifestMatchesTheTaggedCorpus() throws {
        let manifest = try Data(contentsOf: Self.folder.appendingPathComponent("SHA256SUMS"))
        #expect(Hex.lowercase(Data(SHA256.hash(data: manifest))) == "e420d6d5b84afc6227517514b856e95048bb99047eb83a49ca8cf891a89c8c4b")
    }

    @Test func pairedPhoneHandlerRepliesListKeptRowsWithoutDispatching() async throws {
        let cases: [(String, [String])] = [
            ("pending", Self.removed),
            ("malformed-confirmation", Self.failedTwo),
            ("complete", Self.complete),
            ("error-then-record", Self.complete),
            ("record-then-error", Self.complete),
            ("failed", Self.failedTwo),
            ("failed-not-found", Self.failedTwo),
            ("failed-mixed", [Self.failed, "Cedar: Revoked", "Juniper: Expired", "Birch: Replaced",
                              "Maple: Active", "Alder: Not confirmed"]),
        ]
        for (name, expected) in cases {
            let frame = try Self.frame("kept-\(name)-paired-phone")
            let route = try Self.object(frame["route"])
            #expect(route["harness"] as? String == "fed-phone:device", "\(name)")
            #expect(route["operator_surface"] as? Bool == true, "\(name)")
            #expect(frame["method"] as? String == FedOperation.permissionsListAll.rawValue, "\(name)")
            let (page, client) = try await Self.page(reading: frame)
            let row = try Self.onlyRow(on: page)
            let display = page.rowPresentation(row, now: Date())
            #expect(row.computerID == Self.sourceID, "\(name)")
            #expect(row.grant.id == "provider-row" && row.grant.keptRemoval.isKept, "\(name)")
            #expect(!row.grant.grantsAccess && !row.grant.revokePending, "\(name)")
            #expect(!display.broad && !display.canRevoke && !display.revoking, "\(name)")
            #expect(display.details == ["hire helpers without asking again"] + expected, "\(name)")
            #expect(display.warnings == (name == "pending" ? Self.waiting : []), "\(name)")
            #expect(page.coverageLines.isEmpty && page.unreadableModules.isEmpty, "\(name)")
            await page.revoke(row)
            #expect(await client.calls.map(\.method) == [FedOperation.permissionsListAll.rawValue], "\(name)")
        }
    }

    @Test func keepsPartialAndLocalRemovalSeparateFromCompletedRemoval() async throws {
        for (name, expected) in [
            ("kept-awaiting-removal-record", Self.removed),
            ("kept-removal-in-progress", Self.removed),
            ("kept-local-removal", ["Revoked on Study computer."]),
        ] {
            let (page, client) = try await Self.page(reading: Self.frame(name))
            let row = try Self.onlyRow(on: page)
            #expect(row.grant.keptRemoval.isKept && !page.canRevoke(row), "\(name)")
            let display = page.rowPresentation(row, now: Date())
            #expect(Array(display.details.dropFirst()) == expected, "\(name)")
            #expect(display.warnings == (name == "kept-local-removal" ? [] : Self.waiting), "\(name)")
            await page.revoke(row)
            #expect(await client.calls.map(\.method) == [FedOperation.permissionsListAll.rawValue], "\(name)")
        }
    }

    /// A permission is revoked. Below a "Don't allow" that word would say the opposite of what happened, so a refusal is removed.
    @Test func aRefusalThatIsGoneIsRemovedAndNotRevoked() async throws {
        for (name, details, warnings) in [
            ("kept-awaiting-removal-record", ["Removed on Study computer"], ["Not confirmed yet on Juniper. The refusal may still apply there."]),
            ("kept-local-removal", ["Removed on Study computer."], []),
        ] {
            let frame = try Self.frame(name)
            var grant = try Self.row(in: frame)
            grant["effect"] = "deny"
            let (page, _) = try await Self.page(reading: Self.replacingRow(in: frame, with: grant))
            let display = page.rowPresentation(try Self.onlyRow(on: page), now: Date())
            #expect(display.details.contains(details[0]) && display.warnings == warnings, "\(name): \(display)")
            #expect(!(display.details + display.warnings).contains { $0.contains("evoked") }, "\(name)")
        }
    }

    @Test func failedSourceComesFromTheListingRouteEvenWithoutAMatchingFleetEntry() async throws {
        let frame = try Self.frame("kept-failed-paired-phone")
        var grant = try Self.row(in: frame)
        var fleet = try Self.object(grant["fleet"])
        var members = try #require(fleet["computers"] as? [[String: Any]])
        members.removeFirst()
        fleet["computers"] = members
        grant["fleet"] = fleet
        var revoke = try Self.object(grant["revoke"])
        revoke["computers"] = (try #require(revoke["computers"] as? [[String: Any]])).suffix(1).map { $0 }
        grant["revoke"] = revoke
        let (page, _) = try await Self.page(reading: Self.replacingRow(in: frame, with: grant))
        let row = try Self.onlyRow(on: page)
        #expect(Array(page.rowPresentation(row, now: Date()).details.dropFirst()) == [Self.failed, "Juniper: Active"])
    }

    @Test func staleTapsCannotRemoveAKeptRowOrItsReplacement() async throws {
        let active = try Self.frame("applied")
        let failed = try Self.frame("kept-failed-paired-phone")
        for order in ["error-then-record", "record-then-error"] {
            let completed = try Self.frame("kept-\(order)-paired-phone")
            var replacement = try Self.row(in: active)
            var fleet = try Self.object(replacement["fleet"])
            fleet["grant_id"] = "00000000000000000000000000000003"
            replacement["fleet"] = fleet
            let (page, client) = try await Self.page(reading: active)
            let reviewed = try Self.onlyRow(on: page)
            try #require(page.canRevoke(reviewed))

            await client.script(.permissionsListAll, .body(try Self.served(failed)), .body(try Self.served(completed)),
                                .body(try Self.served(Self.replacingRow(in: active, with: replacement))))
            await page.reload()
            let failedRow = try Self.onlyRow(on: page)
            #expect(Array(page.rowPresentation(failedRow, now: Date()).details.dropFirst()) == Self.failedTwo)
            #expect(!page.canRevoke(reviewed))
            await page.revoke(reviewed)

            await page.reload()
            let completedRow = try Self.onlyRow(on: page)
            #expect(Array(page.rowPresentation(completedRow, now: Date()).details.dropFirst()) == Self.complete, "\(order)")
            await page.revoke(failedRow)

            await page.reload()
            let current = try Self.onlyRow(on: page)
            #expect(current.id == reviewed.id && current.grant.subjectLabel == reviewed.grant.subjectLabel)
            #expect(current.grant.grantsAccess && page.canRevoke(current))
            #expect(!page.canRevoke(reviewed) && !page.canRevoke(completedRow))
            await page.revoke(reviewed)
            await page.revoke(completedRow)
            #expect(await client.calls.map(\.method) == Array(repeating: FedOperation.permissionsListAll.rawValue, count: 4))
        }
    }

    @Test func malformedServedRemovalMarkersNeverReadAsLiveOrAsSuccess() async throws {
        let frame = try Self.frame("kept-complete-paired-phone")
        let recorded = try Self.row(in: frame)
        let complete = try Self.object(recorded["revoke"])
        let computers = try #require(complete["computers"])
        let cases: [Any] = [
            NSNull(),
            complete.merging(["scope": "unknown_scope"]) { _, incoming in incoming },
            complete.merging(["complete": 1]) { _, incoming in incoming },
            complete.merging(["record": ["id": "missing-digest"]]) { _, incoming in incoming },
            complete.merging(["failed": ["code": "signer_removed"]]) { _, incoming in incoming },
            ["scope": "all_computers", "complete": true, "computers": computers],
            ["scope": "all_computers", "failed": ["code": "BAD CODE"], "computers": computers],
        ]
        for (index, revoke) in cases.enumerated() {
            var grant = recorded
            grant["revoke"] = revoke
            grant["group"] = "danger"
            let (page, client) = try await Self.page(reading: Self.replacingRow(in: frame, with: grant))
            let row = try Self.onlyRow(on: page)
            #expect(row.grant.keptRemoval == .unreadable, "case \(index)")
            let display = page.rowPresentation(row, now: Date())
            #expect(!row.grant.grantsAccess && !display.broad && !display.canRevoke, "case \(index)")
            #expect(display.details.last == "It isn’t known whether this was revoked.", "case \(index)")
            #expect(page.coverageLines.isEmpty, "case \(index)")
            await page.revoke(row)
            #expect(await client.calls.map(\.method) == [FedOperation.permissionsListAll.rawValue], "case \(index)")
        }
    }

    @Test func completionIsNotInferredAndUnknownRemovalStatesAreNotConfirmed() async throws {
        let frame = try Self.frame("kept-complete-paired-phone")
        var grant = try Self.row(in: frame)
        var revoke = try Self.object(grant["revoke"])
        var computers = try #require(revoke["computers"] as? [[String: Any]])
        revoke.removeValue(forKey: "complete")
        grant["revoke"] = revoke
        let (page, client) = try await Self.page(reading: Self.replacingRow(in: frame, with: grant))
        let partial = try Self.onlyRow(on: page)
        // Without the word that it's complete it's never called that.
        #expect(Array(page.rowPresentation(partial, now: Date()).details.dropFirst()) == ["Revoked on Study computer and Juniper"])
        computers[0]["state"] = "future_state"
        revoke["computers"] = computers
        revoke["complete"] = true
        grant["revoke"] = revoke
        await client.script(.permissionsListAll, .body(try Self.served(Self.replacingRow(in: frame, with: grant))))
        await page.reload()
        let unknown = try Self.onlyRow(on: page)
        #expect(unknown.grant.keptRemoval == .unreadable)
        #expect(!page.canRevoke(unknown))
        #expect(page.rowPresentation(unknown, now: Date()).details.last == "It isn’t known whether this was revoked.")
    }

    @Test func completionRequiresTheSameTargetsAndAResultTimeOnEach() async throws {
        let frame = try Self.frame("kept-complete-paired-phone")
        let recorded = try Self.row(in: frame)
        let complete = try Self.object(recorded["revoke"])
        let computers = try #require(complete["computers"] as? [[String: Any]])
        var noTime = computers
        noTime[0].removeValue(forKey: "result_at_ms")
        var nonnumericTime = computers
        nonnumericTime[0]["result_at_ms"] = true
        var mismatched = computers
        mismatched[0]["machine_id"] = "0000000000000000000000000000000c"
        for (caseName, entries) in [("missing result time", noTime), ("boolean result time", nonnumericTime),
                                    ("different targets", mismatched), ("missing target", Array(computers.dropFirst())),
                                    ("duplicate target", [computers[0], computers[0]])] {
            var removal = complete
            removal["computers"] = entries
            var grant = recorded
            grant["revoke"] = removal
            let (page, client) = try await Self.page(reading: Self.replacingRow(in: frame, with: grant))
            let row = try Self.onlyRow(on: page)
            #expect(row.grant.keptRemoval == .unreadable, "\(caseName)")
            #expect(page.rowPresentation(row, now: Date()).details.last == "It isn’t known whether this was revoked.", "\(caseName)")
            #expect(!row.grant.grantsAccess && !page.canRevoke(row), "\(caseName)")
            await page.revoke(row)
            #expect(await client.calls.map(\.method) == [FedOperation.permissionsListAll.rawValue], "\(caseName)")
        }
    }

    @Test func savedRowsKeepTheRemovalStateWithoutKeepingTheFailureCode() async throws {
        let (page, _) = try await Self.page(reading: Self.frame("kept-failed-mixed-paired-phone"))
        let grant = try Self.onlyRow(on: page).grant
        let data = try JSONEncoder().encode(grant)
        #expect(!String(decoding: data, as: UTF8.self).contains("signer_removed"))
        #expect(try JSONDecoder().decode(PermissionGrant.self, from: data) == grant)
        var oldCache = try Self.object(JSONSerialization.jsonObject(with: data))
        oldCache.removeValue(forKey: "keptRemoval")
        let oldData = try JSONSerialization.data(withJSONObject: oldCache)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(PermissionGrant.self, from: oldData) }
    }

    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/permissions-fleet-v1")

    private static func object(_ value: Any?) throws -> [String: Any] {
        try #require(value as? [String: Any])
    }

    private static func frame(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent("served-list-\(name).json"))
        return try object(JSONSerialization.jsonObject(with: data))
    }

    private static func row(in frame: [String: Any]) throws -> [String: Any] {
        let reply = try object(frame["reply"])
        let modules = try #require(reply["modules"] as? [[String: Any]])
        try #require(modules.count == 1)
        let grants = try #require(modules[0]["grants"] as? [[String: Any]])
        try #require(grants.count == 1)
        return grants[0]
    }

    private static func replacingRow(in frame: [String: Any], with grant: [String: Any]) throws -> [String: Any] {
        var frame = frame
        var reply = try object(frame["reply"])
        let version = try #require(reply["version"] as? String)
        let module = try #require(grant["module"] as? String)
        reply["version"] = "\(version)-modified"
        reply["modules"] = [["module": module, "status": "ok", "grants": [grant]]]
        frame["reply"] = reply
        return frame
    }

    private static func served(_ frame: [String: Any]) throws -> String {
        try ServedFleetPermissionSamples.served(frame["reply"], method: .permissionsListAll)
    }

    private static func page(reading frame: [String: Any]) async throws -> (PermissionsFleetViewModel, SecretFakeVault) {
        let client = SecretFakeVault(computerID: sourceID)
        await client.script(.permissionsListAll, .body(try served(frame)))
        let page = PermissionsFleetViewModel(
            computers: [.init(id: sourceID, name: "  Study computer  ", client: client)],
            resolveAgentNames: { _ in [:] })
        await page.reload()
        return (page, client)
    }

    private static func onlyRow(on page: PermissionsFleetViewModel) throws -> LocatedPermissionGrant {
        let rows = page.sections.flatMap(\.grants)
        try #require(rows.count == 1)
        return rows[0]
    }
}
