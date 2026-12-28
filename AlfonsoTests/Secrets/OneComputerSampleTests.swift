import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The recorded changes that keep a key or a secret on one computer, replayed
/// through the app's own client.
@Suite struct OneComputerSampleTests {
    private typealias Rows = OneComputerRows

    @Test func theSamplesMatchTheirSums() throws {
        let sums = try String(contentsOf: OneComputerSamples.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let lines = sums.split(separator: "\n").map { $0.split(separator: " ", omittingEmptySubsequences: true) }
        #expect(lines.count == 2)
        for line in lines {
            let data = try Data(contentsOf: OneComputerSamples.folder.appendingPathComponent(String(line[1])))
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == String(line[0]), "\(line[1])")
        }
    }

    /// The list row that a recorded request was made from.
    private func row(_ recorded: ManageSamples.Case) throws -> [String: Any] {
        let params = recorded.params
        var items = (params["items"] as? [[String: Any]])?.compactMap { item in
            (item["item_id"] as? String).flatMap { id in (item["version"] as? Int).map { (id, $0) } }
        }
        // This request leaves out the versions of a synced row.
        if recorded.name == "invalid_params.items" { items = [("33333333333333333333333333333333", 1)] }
        let only = params["this_computer_only"] as? Bool == false
        let incarnation = try #require(params["incarnation"] as? String)
        if let id = params["credential_id"] as? String { return Rows.key(id, incarnation: incarnation, items: items, only: only) }
        return Rows.secret(try #require(params["name"] as? String), incarnation: incarnation, items: items, only: only)
    }

    @Test func everyRecordedRequestIsTheOneTheAppSends() async throws {
        // Two requests are wrong on purpose, and the app must not be able to
        // make them. The other two act on rows that offer no such change.
        let wrong: Set<String> = ["invalid_params.items", "invalid_params.items_when_clearing"]
        let notOffered: Set<String> = ["this_computer_only_not_applicable", "manage_home_elsewhere"]
        var replayed = 0
        for recorded in try OneComputerSamples.cases() where !notOffered.contains(recorded.name) {
            let label: Comment = "\(recorded.operation) \(recorded.name)"
            let vault = OneComputerVault(key: "one", member: "1")
            let reply = try ManageSamples.body(recorded.reply, method: recorded.operation)
            await vault.answer(reply)
            let row = try row(recorded)
            let result: SignInChangeResult
            if recorded.operation == FedOperation.manageSetThisComputerOnly.rawValue {
                let key = try #require(try SignInList.decode(ManageSamples.json(["rows": [row]])).rows.first, label)
                let change = try #require(key.changeComputers, label)
                result = await SignInsClient(client: vault).send(change) { true }
            } else {
                let body = try ManageSamples.json(["secrets": [row]])
                let secret = try #require(try SecretReply.list(from: body).first, label)
                result = await SignInsClient(client: vault).send(try #require(secret.changeComputers, label))
            }
            let sent = try #require(await vault.sent.first, label)
            #expect(sent.method == recorded.operation, label)
            if wrong.contains(recorded.name) {
                #expect(sent.params != recorded.params as NSDictionary, label)
                continue
            }
            #expect(sent.params == recorded.params as NSDictionary, label)
            #expect(await vault.sent.count == 1, label)
            if recorded.group == "success" {
                #expect(result == .done, label)
            } else {
                #expect(result == .refused(try #require(SignInRefusal(reply: reply))), label)
            }
            replayed += 1
        }
        #expect(replayed > 35)
    }

    @Test func theVaultAcceptsVersionsInTheirOwnOrder() throws {
        let row = Rows.secret("atlas-api", incarnation: "one", items: [("b", 2), ("a", 1)])
        let entry = try #require(try SecretReply.list(from: ManageSamples.json(["secrets": [row]])).first)
        let items = try #require(entry.changeComputers?.params["items"] as? [[String: any Sendable]])
        #expect(items.map { $0["item_id"] as? String } == ["a", "b"])
    }

    /// The recorded lists of a synced secret: what says that it's shared, and
    /// what says that two computers have different values.
    @Test func theRecordedListsSayWhatIsSynced() throws {
        for (name, versions, hasConflict) in [
            ("delete_granted", [SignInVersion(itemID: SyncedChangeSamples.laptopItem, version: 1)], false),
            ("delete_refused_two_versions", [SignInVersion(itemID: SyncedChangeSamples.laptopItem, version: 1),
                                             SignInVersion(itemID: SyncedChangeSamples.studioItem, version: 1)], true),
        ] {
            let step = try #require(try SyncedChangeSamples.steps(name).first)
            let entry = try #require(try SecretReply.list(from: Data(step.text().utf8)).first)
            #expect(entry.sharing == SecretSharing(versions: versions, hasConflict: hasConflict), "\(name)")
            #expect((entry.changeComputers == nil) == hasConflict, "\(name)")
        }
    }

    @Test func everyRefusalOfItsOwnHasItsSentence() throws {
        func line(_ operation: FedOperation, _ name: String) throws -> String {
            let refusal = try #require(SignInRefusal(reply: OneComputerSamples.body(operation, name)), "\(name)")
            return SignInsWords.oneComputerRefusal(refusal, name: "atlas-api", computer: "Studio")
        }
        let changed = "This has changed in the meantime. Look at it again."
        for operation in SignInsWire.oneComputerChanges {
            #expect(try line(operation, "sync_not_ready") == "Sharing between your computers is off on Studio, so this stays there.")
            #expect(try line(operation, "sync_update_needed") == "Update CortexKit on Studio first.")
            #expect(try line(operation, "sync_conflict_unresolved") == "Two computers saved different keys under this name. Choose one first.")
            #expect(try line(operation, "phone_not_registered") == "Studio doesn’t know this phone any more. Pair it again under Computers.")
            for name in ["statement_outdated", "row_changed", "not_found.target", "reviewed_set.stale"] {
                #expect(try line(operation, name) == changed, "\(name)")
            }
            #expect(try line(operation, "approval_declined") == "You declined. Nothing was changed.")
            #expect(try line(operation, "approval_unavailable") == "The confirmation timed out. Nothing was changed. Try again.")
        }
        for recorded in try OneComputerSamples.cases() where recorded.group == "refusals" {
            let refusal = try #require(SignInRefusal(reply: ManageSamples.body(recorded.reply, method: recorded.operation)))
            let code = recorded.name.split(separator: ".").first.map(String.init) ?? recorded.name
            #expect(!SignInsWords.oneComputerRefusal(refusal, name: "atlas-api", computer: "Studio").contains(code), "\(recorded.name)")
        }
    }
}
