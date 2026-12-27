import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The `permissions-secret-fleet-served-v1` samples (Approvals tag at commit
/// 2c02d253), copied byte for byte and checked against the `SHA256SUMS`
/// recorded with them. Approvals (Cingulate) served the Credential Vault's fleet
/// permission rows through its real `permissions.list_all` and
/// `permissions.revoke` handlers, in the `permissions-fleet-v1` shape: each
/// file is one frame with its `request` and the `reply` as the handler
/// returned it, the `result` body the phone receives.
enum ServedFleetPermissionSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/permissions-secret-fleet-served-v1")
    /// The digest of `SHA256SUMS` itself, which covers every other file.
    static let sumsSHA256 = "8da26f486394542a5de1ce2f6e38b97cef962ba9d3496cd8079acd77ef4bd0a5"
    static let files: Set<String> = [
        "README.md", "list-all.json", "list-all-agent.json", "non-home-list-and-revoke.json",
        "non-home-revoke-legacy.json", "revoke-legacy.json", "revoke-local.json", "revoke-local-legacy.json",
        "revoke-repeated.json", "revoke-targets-this-computer.json",
    ]
    /// The vault's provider module, which every recorded row names.
    static let module = "claustrum"
    /// The two local `once` rows the full lists open with: saved-key
    /// permissions granted on the computer that serves the list, with no
    /// fleet record.
    static let sudoID = "03QCPC7PZ80000000000000001"
    static let sshID = "03QCPC7PZ80000000000000002"
    static let localScopes: Set<String> = ["local_sudo", "local_ssh_sign"]
    /// The fleet rows `list-all.json` lists after the local ones.
    static let teamID = "fleet:agent+workers:agent_example_a|secret:search-key|*"
    static let aloneID = "fleet:agent:agent_example_a|secret:search-key|*"

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func object(_ value: Any?) throws -> [String: Any] {
        try #require(value as? [String: Any])
    }

    static func frame(_ name: String) throws -> [String: Any] {
        try object(try JSONSerialization.jsonObject(with: data(name)))
    }

    /// The files that record a revoke together with the list read after it.
    static let revokesWithListAfter = [
        "revoke-targets-this-computer.json", "revoke-local.json", "revoke-local-legacy.json",
        "non-home-revoke-legacy.json",
    ]

    /// The `permissions.list_all` frame recorded after the revoke in `name`.
    static func listAfter(_ name: String) throws -> [String: Any] {
        try object(try frame(name)["list_after"])
    }

    /// The recorded `permissions.list_all` frames: each file's own list, and
    /// every list read after a revoke.
    static func listFrames() throws -> [(String, [String: Any])] {
        try ["list-all.json", "list-all-agent.json", "non-home-list-and-revoke.json"].map { ($0, try frame($0)) }
            + revokesWithListAfter.map { ("\($0) list_after", try listAfter($0)) }
    }

    /// A recorded reply as the phone's transport hands it on: wrapped in the
    /// `result` envelope and decoded by the production reply decoder, which
    /// camelizes every permissions reply.
    static func served(_ reply: Any?, method: FedOperation) throws -> String {
        let envelope = try JSONSerialization.data(withJSONObject: ["result": try object(reply)], options: [.sortedKeys])
        return String(decoding: try FedManagementClient.decodeReply(body: envelope, method: method.rawValue), as: UTF8.self)
    }

    /// The recorded rows of a `permissions.list_all` reply's one module.
    static func rows(_ frame: [String: Any]) throws -> [[String: Any]] {
        let modules = try #require(try object(frame["reply"])["modules"] as? [[String: Any]])
        try #require(modules.count == 1 && modules[0]["module"] as? String == module && modules[0]["status"] as? String == "ok")
        return try #require(modules[0]["grants"] as? [[String: Any]])
    }

    /// A recorded `permissions.list_all` frame through the production reader:
    /// the reply, and the one module's rows, which must all decode.
    static func reading(_ name: String, frame: [String: Any]) throws -> (PermissionsListReply, [PermissionGrant]) {
        let data = Data(try served(frame["reply"], method: .permissionsListAll).utf8)
        let reply = try PermissionsReplyParser.listReply(from: data)
        guard case let .inventory(_, modules, _) = reply else {
            Issue.record("\(name): read as unchanged")
            throw CancellationError()
        }
        try #require(modules.count == 1, "\(name)")
        guard case let .listed(grants, unreadableRows) = modules[0].state else {
            Issue.record("\(name): \(module) read as \(modules[0].state)")
            throw CancellationError()
        }
        #expect(modules[0].module == module, "\(name)")
        #expect(unreadableRows == 0, "\(name): \(unreadableRows) unreadable rows")
        return (reply, grants)
    }
}

/// The served frames replayed through the phone's production Permissions
/// reader, fleet page model and revoke path. Every recorded row reads, under
/// the holder it names; Revoke is offered on each; a tap sends one single-row
/// `permissions.revoke` equal to the recorded one, and its answer settles as
/// the page settles any revoke. The phone never sends the batch revoke
/// (`targets`) three of the frames record, so for those only the answer and
/// the lists are decoded.
@MainActor
struct SecretFleetPermissionsReplayTests {
    private typealias S = ServedFleetPermissionSamples

    /// The computer the page reads; the recordings name it `this_computer`.
    static let computerID = "computer-a"

    @Test func samplesMatchTheirRecordedSums() throws {
        let sums = try S.data("SHA256SUMS")
        #expect(Hex.lowercase(Data(SHA256.hash(data: sums))) == S.sumsSHA256)
        var named = Set<String>()
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2, "unexpected line in SHA256SUMS")
            let name = String(parts[1])
            named.insert(name)
            #expect(Hex.lowercase(Data(SHA256.hash(data: try S.data(name)))) == String(parts[0]), "\(name) is not the recorded file")
        }
        #expect(named == S.files)
    }

    /// Every frame is a `permissions-fleet-v1` frame on the operator route.
    @Test func everyFrameIsServedOnTheOperatorRoute() throws {
        var frames = try S.files.subtracting(["README.md"]).map { ($0, try S.frame($0)) }
        frames.append(("non-home revoke", try S.object(try S.frame("non-home-list-and-revoke.json")["revoke"])))
        for name in S.revokesWithListAfter {
            frames.append(("\(name) list_after", try S.listAfter(name)))
        }
        for (name, frame) in frames {
            #expect(frame["tag"] as? String == "permissions-fleet-v1", "\(name)")
            let route = try S.object(frame["route"])
            #expect(route["operator_surface"] as? Bool == true && route["sim_surface"] as? Bool == false, "\(name)")
            #expect([FedOperation.permissionsListAll.rawValue, FedOperation.permissionsRevoke.rawValue]
                .contains(frame["method"] as? String ?? ""), "\(name)")
        }
    }

    /// Every recorded row decodes, none unreadable, with the labels, times,
    /// holder and methods the recording gives it. Each fleet row serves on the
    /// one computer that answered (`this_computer`), the computer the page
    /// reads. A local row has no fleet record: its holder names the agent's
    /// scope, and the row names the card it was granted through.
    @Test func everyRecordedRowReads() throws {
        for (name, frame) in try S.listFrames() {
            #expect(frame["method"] as? String == FedOperation.permissionsListAll.rawValue, "\(name)")
            let rows = try S.rows(frame)
            let (_, grants) = try S.reading(name, frame: frame)
            try #require(grants.count == rows.count, "\(name): \(rows.count - grants.count) rows didn't decode")
            for (row, grant) in zip(rows, grants) {
                let id = try #require(row["id"] as? String)
                let holder = try S.object(row["holder"])
                #expect(grant.id == id && grant.module == S.module, "\(id)")
                #expect(grant.subjectLabel == row["subject_label"] as? String, "\(id)")
                #expect(grant.scope == row["scope"] as? String && grant.scopeLabel == row["scope_label"] as? String, "\(id)")
                #expect(grant.grantedAtMs == (row["granted_at_ms"] as? NSNumber)?.int64Value, "\(id)")
                #expect(grant.expiresAtMs == (row["expires_at_ms"] as? NSNumber)?.int64Value, "\(id)")
                #expect(grant.methods == row["methods"] as? [String], "\(id)")
                #expect(grant.holderKind == holder["kind"] as? String, "\(id)")
                #expect(grant.grantsAccess && !grant.revokePending && !grant.isPlexusRule, "\(id)")
                switch holder["kind"] as? String {
                case "agent":
                    let agent = try #require(holder["agent_id"] as? String)
                    #expect(grant.agentID == agent && grant.holderAgentID == agent, "\(id)")
                    // `workers` is recorded on every fleet agent holder. With
                    // true, the Fonso's workers may also use the grant, and it
                    // goes under the Fonso's "and its workers" entry; with
                    // false or absent, under the Fonso's own. Either way the
                    // agent holds it, never one of its workers.
                    let workers = holder["workers"] as? Bool ?? false
                    #expect(grant.holderWorkers == workers, "\(id)")
                    #expect(PermissionsViewModel.holder(of: grant) == (workers ? .agentAndWorkers(agent) : .agent(agent)), "\(id)")
                    if row["fleet"] != nil { #expect(holder["workers"] is Bool, "\(id)") }
                    #expect(!grant.isThroughWorker && !grant.isHeldByFlow, "\(id)")
                case "flow":
                    #expect(grant.holderFlowID == holder["flow_id"] as? String && grant.holderFlowID != nil, "\(id)")
                    #expect(grant.agentID == nil && grant.owningAgentID == nil, "\(id)")
                    #expect(grant.isHeldByFlow && PermissionsViewModel.holder(of: grant) == .flows, "\(id)")
                default:
                    Issue.record("\(name): a holder this test doesn't expect: \(holder)")
                }
                if let fleet = row["fleet"] {
                    let computers = try #require(try S.object(fleet)["computers"] as? [[String: Any]])
                    #expect(computers.count == 1 && computers[0]["this_computer"] as? Bool == true, "\(id)")
                    #expect(grant.holderScopeRef == nil && grant.cardRef == nil, "\(id)")
                } else {
                    #expect(S.localScopes.contains(grant.scope), "\(id): a row without a fleet record that isn't local")
                    #expect(holder["kind"] as? String == "agent" && holder["workers"] == nil, "\(id)")
                    #expect(grant.holderScopeRef == holder["scope_ref"] as? String && grant.holderScopeRef != nil, "\(id)")
                    #expect(grant.cardRef == row["card_ref"] as? String && grant.cardRef != nil, "\(id)")
                }
            }
        }
    }

    /// `list-all.json`: the two local rows (checked on their own below), then
    /// both agent rows (with workers and without) and the flow row. The two
    /// agent rows read alike, for the same agent with the same labels, and
    /// differ only by id and by whether the agent's workers may use them; the
    /// flow row reads its methods.
    @Test func theFleetListReadsAgentWorkersAndFlowRows() throws {
        let frame = try S.frame("list-all.json")
        let (_, grants) = try S.reading("list-all.json", frame: frame)
        let byID = Dictionary(uniqueKeysWithValues: grants.map { ($0.id, $0) })
        let alone = try #require(byID[S.aloneID])
        let team = try #require(byID[S.teamID])
        let flow = try #require(byID[
            "fleet:flow:0000000000000000000000000000000a:flow_web_index:flowinst_9c41d2:3:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc|secret:search-key|*"])
        let sudo = try #require(byID[S.sudoID])
        let ssh = try #require(byID[S.sshID])
        #expect(grants.count == 5)
        #expect(grants == [sudo, ssh, team, alone, flow])
        #expect(team.holderWorkers && team.isForFonsoAndWorkers)
        #expect(!alone.holderWorkers && !alone.isForFonsoAndWorkers)
        for grant in [alone, team] {
            #expect(grant.holderKind == "agent" && grant.owningAgentID == "agent_example_a")
            #expect(grant.subjectLabel == "search-key" && grant.scopeLabel == "use search-key on api.search.test/v1")
            #expect(grant.methods == nil && grant.expiresAtMs == nil)
        }
        #expect(flow.holderFlowID == "flow_web_index" && flow.methods == ["GET"] && flow.expiresAtMs == nil)
        // `list-all-agent.json` answers a request filtered to one agent, which
        // the phone doesn't send; its rows are the two local rows and the two
        // agent rows above.
        let agentFrame = try S.frame("list-all-agent.json")
        #expect(try S.object(agentFrame["request"]) as NSDictionary == ["agent_id": "agent_example_a"] as NSDictionary)
        let (_, agentGrants) = try S.reading("list-all-agent.json", frame: agentFrame)
        #expect(agentGrants == [sudo, ssh, team, alone])
    }

    /// The two local `once` rows both full lists open with (`local_sudo`,
    /// `local_ssh_sign`) carry no `fleet` record: each was granted on the
    /// computer that serves the list and nowhere else. They read as the
    /// agent's own rows, with their card, holder scope and expiry. On the page
    /// they sit in that agent's section, on the computer that answered, after
    /// its fleet rows (a section is ordered by subject label), and each offers
    /// Revoke.
    @Test func theLocalOnceRowsReadAsLocalRowsAndOfferRevoke() async throws {
        for name in ["list-all.json", "list-all-agent.json"] {
            let frame = try S.frame(name)
            let rows = try S.rows(frame)
            try #require(rows.count > 2, "\(name)")
            #expect(rows.prefix(2).map { $0["id"] as? String } == [S.sudoID, S.sshID], "\(name)")
            #expect(rows.prefix(2).map { $0["scope"] as? String } == ["local_sudo", "local_ssh_sign"], "\(name)")
            #expect(rows.prefix(2).allSatisfy { $0["fleet"] == nil }, "\(name): a local row has a fleet record")
            #expect(rows.dropFirst(2).allSatisfy { $0["fleet"] != nil }, "\(name): a fleet row has no fleet record")
            let (_, grants) = try S.reading(name, frame: frame)
            try #require(grants.count == rows.count, "\(name)")
            for (row, grant) in zip(rows.prefix(2), grants.prefix(2)) {
                #expect(grant.id == row["id"] as? String && grant.module == S.module, "\(name)")
                #expect(grant.holderKind == "agent" && grant.owningAgentID == "agent_example_a", "\(grant.id)")
                #expect(PermissionsViewModel.holder(of: grant) == .agent("agent_example_a"), "\(grant.id)")
                #expect(!grant.isThroughWorker && !grant.isHeldByFlow, "\(grant.id)")
                #expect(grant.holderScopeRef == "head-scope", "\(grant.id)")
                #expect(grant.cardRef == row["card_ref"] as? String && grant.cardRef != nil, "\(grant.id)")
                #expect(grant.expiresAtMs == 4_102_445_400_000 && grant.methods == nil, "\(grant.id)")
            }
        }

        let (page, vault) = try await Self.page(list: S.frame("list-all.json"))
        #expect(page.unreadableModules.isEmpty && page.computerNotices.isEmpty)
        let section = try #require(page.sections.first { $0.holder == .agent("agent_example_a") })
        #expect(section.grants.map(\.grant.id) == [S.aloneID, S.sshID, S.sudoID])
        #expect(section.sourceGroups.isEmpty, "a local row was read as a worker's")
        let local = section.grants.filter { [S.sudoID, S.sshID].contains($0.grant.id) }
        try #require(local.count == 2)
        for row in local {
            #expect(row.computerID == Self.computerID && row.computerName == "Study computer", "\(row.grant.id)")
            #expect(page.canRevoke(row), "\(row.grant.id) doesn't offer Revoke")
            #expect(!page.isRevoking(row), "\(row.grant.id)")
        }
        #expect(await vault.calls(.permissionsRevoke).isEmpty)
    }

    /// The page, fed `list-all.json`: the agent's "and its workers" section
    /// holding the row with `workers: true`, then the agent's own section
    /// holding the other agent row and the two local rows, then the Flows
    /// section holding the flow row. Nothing is unreadable, and Revoke is
    /// offered on every row.
    @Test func thePageListsEveryRowAndOffersRevoke() async throws {
        let (page, vault) = try await Self.page(list: S.frame("list-all.json"))
        #expect(page.unreadableModules.isEmpty && page.computerNotices.isEmpty && page.revokeNotices.isEmpty)
        let sections = page.sections
        #expect(sections.map(\.holder) == [.agentAndWorkers("agent_example_a"), .agent("agent_example_a"), .flows])
        try #require(sections.count == 3)
        #expect(sections[0].grants.map(\.grant.id) == [S.teamID])
        #expect(sections[1].grants.map(\.grant.id) == [S.aloneID, S.sshID, S.sudoID])
        #expect(sections.prefix(2).allSatisfy { $0.sourceGroups.isEmpty }, "an agent row was read as a worker's")
        #expect(sections.last?.grants.map(\.grant.holderFlowID) == ["flow_web_index"])
        let rows = sections.flatMap(\.grants)
        #expect(rows.count == 5)
        for row in rows {
            #expect(row.computerID == Self.computerID)
            #expect(page.canRevoke(row), "\(row.grant.id) doesn't offer Revoke")
        }
        #expect(await vault.calls(.permissionsRevoke).isEmpty)
    }

    /// `revoke-legacy.json` (`revoked`) and `revoke-repeated.json`
    /// (`already_gone`): tapping Revoke on the recorded row sends exactly the
    /// recorded single-row request, once, and either answer settles as any
    /// revoke does: no notice, and a reload that no longer lists the row.
    /// The reload answers with the list Approvals recorded after that same
    /// row was revoked (`revoke-targets-this-computer.json`'s `list_after`).
    /// Approvals recorded that list after also revoking the local sudo row,
    /// so three of the five rows are left.
    @Test func revokeSendsTheRecordedRequestAndSettles() async throws {
        let after = try S.listAfter("revoke-targets-this-computer.json")
        for (name, outcome) in [("revoke-legacy.json", PermissionRevokeOutcome.revoked),
                                ("revoke-repeated.json", .alreadyGone)] {
            let frame = try S.frame(name)
            #expect(frame["method"] as? String == FedOperation.permissionsRevoke.rawValue, "\(name)")
            let request = try #require(frame["request"] as? [String: String], "\(name)")
            #expect(Set(request.keys) == ["module", "id"], "\(name)")
            let reply = try S.served(frame["reply"], method: .permissionsRevoke)
            #expect(try PermissionsReplyParser.revokeOutcome(from: Data(reply.utf8)) == outcome, "\(name)")

            let (page, vault) = try await Self.page(list: S.frame("list-all.json"), then: after)
            await vault.script(.permissionsRevoke, .body(reply))
            let row = try #require(page.sections.flatMap(\.grants).first { $0.grant.id == request["id"] }, "\(name)")
            try #require(page.canRevoke(row), "\(name)")
            await page.revoke(row)

            let sent = await vault.calls(.permissionsRevoke)
            #expect(sent.map(\.params) == [request], "\(name): the request differs")
            #expect(sent.first?.params["id"].map { Array($0.utf8) } == request["id"].map { Array($0.utf8) }, "\(name)")
            #expect(sent.first?.targets == nil, "\(name): a batch revoke was sent")
            #expect(page.revokeNotices.isEmpty, "\(name): \(page.revokeNotices)")
            #expect(!page.isRevoking(row), "\(name)")
            #expect(await vault.calls(.permissionsListAll).count == 2, "\(name): no reload after the revoke")
            let left = page.sections.flatMap(\.grants).map(\.grant.id)
            #expect(left.count == 3 && !left.contains(row.grant.id), "\(name): \(left)")
        }
    }

    /// `revoke-targets-this-computer.json` records a batch revoke (`targets`),
    /// which the phone never sends; only the list read after it is replayed:
    /// it decodes in full and no longer lists the revoked row.
    @Test func theListAfterTheBatchRevokeDecodes() async throws {
        let frame = try S.frame("revoke-targets-this-computer.json")
        let request = try S.object(frame["request"])
        let targets = try #require(request["targets"] as? [[String: Any]])
        #expect(request["scope"] as? String == "this_computer" && targets.count == 1)
        let revokedID = try #require(targets[0]["id"] as? String)
        let after = try S.object(frame["list_after"])
        let (_, grants) = try S.reading("list_after", frame: after)
        #expect(grants.count == 3 && !grants.map(\.id).contains(revokedID))
        let (page, _) = try await Self.page(list: after)
        #expect(page.unreadableModules.isEmpty)
        #expect(page.sections.flatMap(\.grants).count == 3)
    }

    /// `revoke-local.json`: Approvals revoked the local sudo row with a batch
    /// revoke (`targets`), which the phone never sends, and recorded the list
    /// read after it. Only the frame is decoded: its one target is the sudo
    /// row, the batch answer reports it revoked, and the list after it no
    /// longer lists the sudo row and still lists the SSH row.
    @Test func theBatchRevokeOfTheSudoRowDecodes() throws {
        let frame = try S.frame("revoke-local.json")
        #expect(frame["method"] as? String == FedOperation.permissionsRevoke.rawValue)
        let request = try S.object(frame["request"])
        #expect(request["scope"] as? String == "this_computer")
        let targets = try #require(request["targets"] as? [[String: Any]])
        try #require(targets.count == 1)
        let target = try #require(targets[0] as? [String: String])
        #expect(Set(target.keys) == ["module", "id"] && target["id"] == S.sudoID && target["module"] == S.module)

        // The batch answer through the production reply decoder: one result,
        // the sudo row, revoked.
        let reply = try S.object(try JSONSerialization.jsonObject(
            with: Data(try S.served(frame["reply"], method: .permissionsRevoke).utf8)))
        let results = try #require(reply["results"] as? [[String: Any]])
        try #require(results.count == 1)
        #expect(results[0]["id"] as? String == target["id"] && results[0]["module"] as? String == target["module"])
        #expect(results[0]["outcome"] as? String == "revoked")

        let (_, left) = try S.reading("revoke-local.json list_after", frame: try S.listAfter("revoke-local.json"))
        #expect(!left.map(\.id).contains(S.sudoID), "the sudo row is still listed")
        #expect(left.map(\.id).contains(S.sshID), "the SSH row is gone")
    }

    /// `revoke-local-legacy.json` records the single-row revoke the phone
    /// sends for the local sudo row: a tap on that row sends exactly that
    /// request, once, with no `targets`; the recorded answer settles it with
    /// no notice; and the reload, answered with the list recorded after it,
    /// no longer lists the sudo row and still lists the SSH row.
    @Test func theSudoRowRevokeReplaysTheRecordedRequest() async throws {
        let legacy = try S.frame("revoke-local-legacy.json")
        #expect(legacy["method"] as? String == FedOperation.permissionsRevoke.rawValue)
        let request = try #require(legacy["request"] as? [String: String])
        #expect(Set(request.keys) == ["module", "id"])
        #expect(request["id"] == S.sudoID && request["module"] == S.module, "the recorded revoke names another row")
        let reply = try S.served(legacy["reply"], method: .permissionsRevoke)
        #expect(try PermissionsReplyParser.revokeOutcome(from: Data(reply.utf8)) == .revoked)
        let after = try S.listAfter("revoke-local-legacy.json")
        let recordedLeft = try S.rows(after).compactMap { $0["id"] as? String }
        #expect(!recordedLeft.contains(S.sudoID) && recordedLeft.contains(S.sshID))

        let (page, vault) = try await Self.page(list: S.frame("list-all.json"), then: after)
        await vault.script(.permissionsRevoke, .body(reply))
        let row = try #require(page.sections.flatMap(\.grants).first { $0.grant.id == S.sudoID })
        try #require(page.canRevoke(row))
        await page.revoke(row)

        let sent = await vault.calls(.permissionsRevoke)
        #expect(sent.map(\.params) == [request], "the request differs")
        #expect(sent.first?.params["id"].map { Array($0.utf8) } == request["id"].map { Array($0.utf8) })
        #expect(sent.first?.params["module"].map { Array($0.utf8) } == request["module"].map { Array($0.utf8) })
        #expect(sent.first?.keys == ["module", "id"], "the request carried more than the row")
        #expect(sent.first?.targets == nil, "a batch revoke was sent")
        #expect(page.revokeNotices.isEmpty, "\(page.revokeNotices)")
        #expect(!page.isRevoking(row))
        #expect(await vault.calls(.permissionsListAll).count == 2, "no reload after the revoke")
        let left = page.sections.flatMap(\.grants).map(\.grant.id)
        #expect(!left.contains(S.sudoID), "the sudo row is still listed")
        #expect(left.contains(S.sshID), "the SSH row is gone")
        #expect(Set(left) == Set(recordedLeft), "the page doesn't show the recorded list: \(left)")
    }

    /// `non-home-list-and-revoke.json`: the row reads with its expiry and
    /// offers Revoke. `non-home-revoke-legacy.json` records the single-row
    /// revoke the phone sends for it: the tap sends exactly that request,
    /// once, the recorded answer settles it with no notice, and the reload,
    /// answered with the list recorded after it, no longer lists the row.
    @Test func theNonHomeRowRevokeReplaysTheRecordedRequest() async throws {
        let frame = try S.frame("non-home-list-and-revoke.json")
        let rows = try S.rows(frame)
        try #require(rows.count == 1)
        let legacy = try S.frame("non-home-revoke-legacy.json")
        #expect(legacy["method"] as? String == FedOperation.permissionsRevoke.rawValue)
        let request = try #require(legacy["request"] as? [String: String])
        #expect(Set(request.keys) == ["module", "id"])
        let reply = try S.served(legacy["reply"], method: .permissionsRevoke)
        #expect(try PermissionsReplyParser.revokeOutcome(from: Data(reply.utf8)) == .revoked)
        let after = try S.listAfter("non-home-revoke-legacy.json")

        let (page, vault) = try await Self.page(list: frame, then: after)
        #expect(page.unreadableModules.isEmpty && page.computerNotices.isEmpty)
        let shown = page.sections.flatMap(\.grants)
        try #require(shown.count == 1, "the row didn't decode")
        let grant = shown[0].grant
        #expect(grant.id == "fleet:agent:agent-three|secret:review-key|*" && grant.module == S.module)
        #expect(grant.owningAgentID == "agent-three" && grant.holderKind == "agent")
        #expect(grant.expiresAtMs == 1_797_771_455_724)
        #expect(page.sections.map(\.holder) == [.agent("agent-three")])
        #expect(page.canRevoke(shown[0]), "the row doesn't offer Revoke")
        #expect(request["id"] == grant.id && request["module"] == grant.module, "the recorded revoke names another row")

        await vault.script(.permissionsRevoke, .body(reply))
        await page.revoke(shown[0])
        let sent = await vault.calls(.permissionsRevoke)
        #expect(sent.map(\.params) == [request], "the request differs")
        #expect(sent.first?.params["id"].map { Array($0.utf8) } == request["id"].map { Array($0.utf8) })
        #expect(sent.first?.keys == ["module", "id"], "the request carried more than the row")
        #expect(sent.first?.targets == nil, "a batch revoke was sent")
        #expect(page.revokeNotices.isEmpty, "\(page.revokeNotices)")
        #expect(!page.isRevoking(shown[0]))
        #expect(await vault.calls(.permissionsListAll).count == 2, "no reload after the revoke")
        #expect(page.sections.flatMap(\.grants).isEmpty, "the revoked row is still listed")
    }

    // MARK: A Fonso's keys for itself and its workers

    /// `list-all.json`'s one module with its rows replaced by `rows`, under
    /// `module`.
    private static func list(_ rows: [[String: Any]], module: String = S.module) throws -> [String: Any] {
        var frame = try S.frame("list-all.json")
        var reply = try S.object(frame["reply"])
        reply["modules"] = [["module": module, "status": "ok", "grants": rows]]
        frame["reply"] = reply
        return frame
    }

    /// One recorded row of `list-all.json`, by id.
    private static func recordedRow(_ id: String) throws -> [String: Any] {
        try #require(try S.rows(S.frame("list-all.json")).first { $0["id"] as? String == id })
    }

    /// The recorded flow row of `list-all.json`.
    private static func recordedFlowRow() throws -> [String: Any] {
        try #require(try S.rows(S.frame("list-all.json")).first { ($0["holder"] as? [String: Any])?["kind"] as? String == "flow" })
    }

    /// A copy of a recorded agent row given to another Fonso: the recordings
    /// hold one Fonso only, so the row's owner, holder and id name `agent`
    /// instead, and nothing else changes.
    private static func moved(_ row: [String: Any], to agent: String) throws -> [String: Any] {
        var row = row
        var holder = try S.object(row["holder"])
        holder["agent_id"] = agent
        row["holder"] = holder
        row["agent_id"] = agent
        row["id"] = try #require(row["id"] as? String).replacingOccurrences(of: "agent_example_a", with: agent)
        return row
    }

    /// A copy of a recorded row with its holder's `workers` set to `value`,
    /// or taken out when `value` is nil.
    private static func withWorkers(_ row: [String: Any], _ value: Any?) throws -> [String: Any] {
        var row = row
        var holder = try S.object(row["holder"])
        holder["workers"] = value
        row["holder"] = holder
        return row
    }

    /// Home's fleet naming each Fonso, all on the computer the page reads.
    private static func fleet(_ names: [String: String]) -> PermissionsFleetContext {
        let fleet = PermissionsFleetContext()
        fleet.publish(names.mapValues { .init(name: $0, computerID: computerID, creature: nil) })
        return fleet
    }

    /// `list-all.json` on the page: the row with `workers: true` sits under
    /// "CKDESK and its workers", right before CKDESK's own section, as on
    /// Desktop. The name is the one CKDESK's own section shows, whether Home's
    /// fleet or the inventory's own lookup supplied it.
    @Test func aFonsosKeysForItsWorkersSitRightBeforeItsOwn() async throws {
        let (page, _) = try await Self.page(list: S.frame("list-all.json"), fleet: Self.fleet(["agent_example_a": "CKDESK"]))
        #expect(page.sections.map(\.title) == ["CKDESK and its workers", "CKDESK", "Automations"])
        #expect(page.sections.map(\.holder) == [.agentAndWorkers("agent_example_a"), .agent("agent_example_a"), .flows])
        let (resolved, _) = try await Self.page(list: S.frame("list-all.json"), names: ["agent_example_a": "CKDESK"])
        #expect(resolved.sections.map(\.title) == ["CKDESK and its workers", "CKDESK", "Automations"])
        let (unnamed, _) = try await Self.page(list: S.frame("list-all.json"))
        #expect(unnamed.sections.map(\.title) == ["Unknown Fonso and its workers", "Unknown Fonso", "Automations"])
    }

    /// A Fonso whose only rows are for it and its workers has no section of
    /// its own; its "and its workers" section stands where its own would be,
    /// between the Fonsos named before and after it. The other two Fonsos'
    /// rows are copies of the recorded own row (see `moved`).
    @Test func aFonsoWithOnlyKeysForItsWorkersKeepsItsPlace() async throws {
        let alone = try Self.recordedRow(S.aloneID)
        let rows = [try Self.recordedRow(S.teamID), try Self.moved(alone, to: "agent_b"),
                    try Self.moved(alone, to: "agent_d"), try Self.recordedFlowRow()]
        let names = ["agent_example_a": "CKDESK", "agent_b": "Birch", "agent_d": "Dogwood"]
        let (page, _) = try await Self.page(list: Self.list(rows), fleet: Self.fleet(names))
        #expect(page.unreadableModules.isEmpty)
        #expect(page.sections.map(\.title) == ["Birch", "CKDESK and its workers", "Dogwood", "Automations"])
        #expect(page.sections.map(\.holder) == [.agent("agent_b"), .agentAndWorkers("agent_example_a"), .agent("agent_d"), .flows])
        #expect(page.sections[1].grants.map(\.grant.id) == [S.teamID])
    }

    /// Two Fonsos, each with both kinds of row: each pair stays together,
    /// "and its workers" first, and the pairs follow the Fonsos' names. The
    /// second Fonso's rows are copies of the recorded pair (see `moved`).
    @Test func twoFonsosEachKeepTheirPair() async throws {
        let team = try Self.recordedRow(S.teamID), alone = try Self.recordedRow(S.aloneID)
        let rows = [team, alone, try Self.moved(team, to: "agent_b"), try Self.moved(alone, to: "agent_b")]
        let (page, _) = try await Self.page(list: Self.list(rows),
                                            fleet: Self.fleet(["agent_example_a": "CKDESK", "agent_b": "Alder"]))
        #expect(page.unreadableModules.isEmpty)
        let sections = page.sections
        #expect(sections.map(\.title) == ["Alder and its workers", "Alder", "CKDESK and its workers", "CKDESK"])
        #expect(sections.map(\.holder) == [.agentAndWorkers("agent_b"), .agent("agent_b"),
                                           .agentAndWorkers("agent_example_a"), .agent("agent_example_a")])
        #expect(sections.map { $0.grants.map(\.grant.id) } == [
            [S.teamID.replacingOccurrences(of: "agent_example_a", with: "agent_b")],
            [S.aloneID.replacingOccurrences(of: "agent_example_a", with: "agent_b")],
            [S.teamID], [S.aloneID],
        ])
    }

    /// The revoke confirmation names who will have to ask again: the Fonso and
    /// its workers for the shared row, the Fonso alone for its own.
    @Test func theRevokeConfirmationNamesTheFonsoAndItsWorkers() async throws {
        func rows(_ page: PermissionsFleetViewModel) throws -> (team: LocatedPermissionGrant, alone: LocatedPermissionGrant) {
            let rows = page.sections.flatMap(\.grants)
            return (try #require(rows.first { $0.grant.id == S.teamID }), try #require(rows.first { $0.grant.id == S.aloneID }))
        }
        let (page, _) = try await Self.page(list: S.frame("list-all.json"), fleet: Self.fleet(["agent_example_a": "CKDESK"]))
        let named = try rows(page)
        #expect(page.revokeConfirmationMessage(for: named.team) == "This revokes it on Study computer. CKDESK and its workers will have to ask again.")
        #expect(page.revokeConfirmationMessage(for: named.alone) == "This revokes it on Study computer. CKDESK will have to ask again.")
        let (resolved, _) = try await Self.page(list: S.frame("list-all.json"), names: ["agent_example_a": "CKDESK"])
        #expect(resolved.revokeConfirmationMessage(for: try rows(resolved).team)
            == "This revokes it on Study computer. CKDESK and its workers will have to ask again.")
        let (unnamed, _) = try await Self.page(list: S.frame("list-all.json"))
        #expect(unnamed.revokeConfirmationMessage(for: try rows(unnamed).team)
            == "This revokes it on Study computer. The Fonso and its workers will have to ask again.")
    }

    /// The refusal and email-rule confirmations name the holder the same way.
    /// No recording holds such a row for a Fonso and its workers, so both are
    /// copies of the recorded shared row: one made a refusal (`effect: deny`),
    /// one moved to Apple Mail's email-rule scope.
    @Test func theRefusalAndEmailConfirmationsNameTheFonsoAndItsWorkers() async throws {
        let fleet = Self.fleet(["agent_example_a": "CKDESK"])
        var refusal = try Self.recordedRow(S.teamID)
        refusal["effect"] = "deny"
        let (refusals, _) = try await Self.page(list: Self.list([refusal]), fleet: fleet)
        let refusalRow = try #require(refusals.sections.first?.grants.first)
        #expect(refusals.sections.map(\.title) == ["CKDESK and its workers"])
        #expect(refusals.revokeConfirmationMessage(for: refusalRow)
            == "This removes the refusal on Study computer. CKDESK and its workers can then do again what you allowed before, unless another refusal covers it.")

        var email = try Self.recordedRow(S.teamID)
        email["module"] = "cerebellum"
        email["scope"] = "email_send"
        let (emails, _) = try await Self.page(list: Self.list([email], module: "cerebellum"), fleet: fleet)
        let emailRow = try #require(emails.sections.first?.grants.first)
        try #require(emailRow.grant.isEmailRule)
        #expect(emails.revokeConfirmationMessage(for: emailRow).split(separator: "\n").first == "CKDESK and its workers")
    }

    /// `workers` reads as a boolean, false when absent: the recorded shared row
    /// with `workers` taken out, or null, reads as the Fonso's own. A value
    /// that isn't a boolean makes the row unreadable rather than guessing who
    /// may use the key. All are copies of the recorded shared row.
    @Test func workersIsABooleanAndAbsentMeansFalse() throws {
        func read(_ row: [String: Any]) throws -> (grants: [PermissionGrant], unreadable: Int) {
            let frame = try Self.list([row])
            let data = Data(try S.served(frame["reply"], method: .permissionsListAll).utf8)
            guard case let .inventory(_, modules, _) = try PermissionsReplyParser.listReply(from: data),
                  modules.count == 1, case let .listed(grants, unreadable) = modules[0].state else {
                Issue.record("the list didn't read")
                throw CancellationError()
            }
            return (grants, unreadable)
        }
        let team = try Self.recordedRow(S.teamID)
        let recorded = try read(team)
        #expect(recorded.grants.map(\.holderWorkers) == [true] && recorded.unreadable == 0)
        for value in [nil, NSNull()] as [Any?] {
            let reading = try read(try Self.withWorkers(team, value))
            try #require(reading.grants.count == 1 && reading.unreadable == 0, "\(String(describing: value))")
            let grant = reading.grants[0]
            #expect(!grant.holderWorkers && !grant.isForFonsoAndWorkers, "\(String(describing: value))")
            #expect(PermissionsViewModel.holder(of: grant) == .agent("agent_example_a"), "\(String(describing: value))")
        }
        for value in ["true", 1, 0] as [Any] {
            let reading = try read(try Self.withWorkers(team, value))
            #expect(reading.grants.isEmpty && reading.unreadable == 1, "\(value)")
        }
    }

    /// A saved list keeps the flag. A grant saved before the flag existed
    /// doesn't decode, so the page reads the computer again in full instead of
    /// restoring a shared key as the Fonso's own.
    @Test func savedGrantsKeepTheWorkersFlag() throws {
        let (_, grants) = try S.reading("list-all.json", frame: S.frame("list-all.json"))
        let team = try #require(grants.first { $0.id == S.teamID })
        let data = try JSONEncoder().encode(team)
        #expect(try JSONDecoder().decode(PermissionGrant.self, from: data) == team)
        var object = try S.object(try JSONSerialization.jsonObject(with: data))
        #expect(object.removeValue(forKey: "holderWorkers") as? Bool == true)
        let older = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(PermissionGrant.self, from: older) }
    }

    /// A one-computer fleet page, already read once, whose computer answers
    /// that first read with `list` and every later read with `then` (or with
    /// `list` again when `then` is nil).
    private static func page(
        list: [String: Any], then: [String: Any]? = nil,
        fleet: PermissionsFleetContext = PermissionsFleetContext(), names: [String: String] = [:]
    ) async throws -> (PermissionsFleetViewModel, SecretFakeVault) {
        let vault = SecretFakeVault(computerID: computerID)
        await vault.script(.permissionsListAll, .body(try S.served(list["reply"], method: .permissionsListAll)))
        await vault.always(.permissionsListAll, .body(try S.served((then ?? list)["reply"], method: .permissionsListAll)))
        let page = PermissionsFleetViewModel(
            computers: [PermissionsComputer(id: computerID, name: "Study computer", client: vault)],
            resolveAgentNames: { ids in names.filter { ids.contains($0.key) } }, fleet: fleet)
        await page.reload()
        return (page, vault)
    }
}
