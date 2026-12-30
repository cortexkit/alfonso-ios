import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ConnectionRuleSigningTests {
    private static let fonso = "agent_cedar", subject = "@example/plugin-mail", action = "save_note"
    private static let connection = "plugin-example__mail", machine = "0000000000000000000000000000000a"
    private static let grant = "00000000000000000000000000000001"
    private static let row = "fleet-allow:00000000000000000000000000000001:f2da86d789a9ae49"
    nonisolated private static let ms: Int64 = 1_800_000_000_000
    nonisolated private static let date = Date(timeIntervalSince1970: Double(ms) / 1_000)
    private static var place: SignedCard.Place { .init(thisComputer: machine, fonsos: .known([])) }

    private static func sample(_ name: String) throws -> [String: Any] {
        let url = TestFolders.fixtures.appendingPathComponent("rules-prepare-v1/\(name).json")
        return try BatchFixtures.object(Data(contentsOf: url))
    }

    private static func frame(_ name: String) throws -> Data {
        ConnectionsFixture.data(try SigningSamples.object(sample(name), "reply"))
    }

    private static func body(_ name: String, _ operation: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: frame(name), method: operation.rawValue,
                                            source: FedManagementClient.moduleSource(for: operation.rawValue))
    }

    private static func read(_ body: Data) throws -> RuleAccess {
        try RuleAccess(body, for: fonso, subject: subject, tool: action, place: place)
    }

    private static func rule() throws -> ConnectionWire.RuleAdd {
        try .init(connectionID: connection, action: action, holder: .agent(fonso), target: nil, effect: .allow)
    }

    private static func signed() throws -> RecordSigning.Signed {
        let prepared = try #require(read(body("prepare-tool", .rulesPrepare)).records)
        let toSign = try prepared.prepare(nowMs: ms, clock: .phone, key: SignedPhone.fingerprint)
        let signature = try SignedPhone.signatures(over: toSign.bytes).small
        let publish = try toSign.publish(signature: signature, publicKey: SignedPhone.publicKey)
        return .init(publish: publish, digests: toSign.digests,
                     registration: .init(facts: SignedPhone.facts, keyFingerprint: SignedPhone.fingerprint, session: 1))
    }

    private static func published(_ signed: RecordSigning.Signed) -> ConnectionsFixtureClient.Reply {
        published(digest: signed.digests[0])
    }

    private static func published(digest: String) -> ConnectionsFixtureClient.Reply {
        .body(ConnectionsFixture.data(["records": [["id": grant, "record_digest": digest, "state": "queued"]]]))
    }

    private static func listedBody() throws -> Data {
        // The fixture stores the result from Plexus. The paired phone gets that same grants array through Approvals.
        let rows = try SigningSamples.objects(sample("permissions-list"), "reply", "result", "grants")
        let listed = ConnectionsFixture.data(["result": ["modules": [["module": "plexus", "status": "ok", "grants": rows]]]])
        return try FedManagementClient.decodeReply(body: listed, method: FedOperation.permissionsListAll.rawValue)
    }

    @Test func allTaggedRepliesUseTheProductionDecoders() throws {
        let request = try ConnectionWire.Request.prepareRule(Self.rule())
        #expect(FedManagementClient.moduleSource(for: request.method).moduleID == "plexus")
        #expect(FedOperation.rulesPrepare.isMutation == false)
        let sent = try SigningSamples.object(Self.sample("prepare-tool"), "request", "params")
        let actual = try request.checkedParams()
        #expect(try SigningSamples.canonical(actual) == SigningSamples.canonical(sent))
        let read = try Self.read(Self.body("prepare-tool", .rulesPrepare))
        guard case .shared(let grant, let digest, _) = read.access else { Issue.record("Expected one shared rule"); return }
        #expect(grant.permission.computers.count == 2)
        #expect(grant.lines.count == 1)
        #expect(grant.lines.first?.text.contains(Self.action) == true)
        #expect(try Self.signed().digests == [digest])
        let local: [(String, RuleAccess.OnlyHereReason, Int64?)] = [
            ("prepare-stays-here", .staysHere, nil),
            ("prepare-stays-here-until", .staysHere, 1_800_000_060_001),
            ("prepare-only-this-computer", .thisComputerOnly, nil),
        ]
        for (file, reason, from) in local {
            let read = try Self.read(Self.body(file, .rulesPrepare))
            guard case .onlyHere(let said, let time) = read.access else { Issue.record("Expected an empty preparation: \(file)"); continue }
            #expect(said == reason && time == from)
            #expect(read.records == nil)
        }
        for (file, unchanged) in [("add-tool", false), ("add-tool-again", true)] {
            let receipt = try JSONDecoder().decode(ConnectionWire.SharedRuleReceipt.self, from: Self.body(file, .rulesAdd))
            #expect(receipt.accepted?.id == Self.row && receipt.accepted?.unchanged == unchanged)
        }
        for (file, code) in [("add-tool-taken-away", "grant_changed"), ("add-grant-changed", "grant_changed"),
                             ("add-stopped-by-deny", "stopped_by_deny")] {
            // These arrive as error frames: the tracked transport throws a module refusal, not a result body.
            do {
                _ = try ConnectionsFixtureClient.Reply.refusal(Self.frame(file)).read()
                Issue.record("The refusal was read as an add receipt: \(file)")
            } catch {
                #expect(ConnectionWire.Refusal(error)?.code == code)
            }
        }
        let list = ConnectionWire.SharedRuleList.inPermissionsList(try Self.listedBody())
        #expect(list?.acceptedID(grantID: Self.grant, digest: digest) == Self.row)
    }

    @Test func lostAnswerRepeatsOnlyTheSameContainerAndPublishesOnlyAfterAcceptance() async throws {
        let client = ConnectionsFixtureClient()
        let acceptance = ConnectionLatch()
        await client.enqueue(.rulesAdd, .lost("effect"))
        await client.enqueueLookup(.lookupIndeterminate)
        // A local rule for the same action is not evidence that the container was taken.
        await client.respond(.permissionsListAll, .body(ConnectionsFixture.permissionList([ConnectionsFixture.permissionRow(id: Self.row)])))
        await client.enqueue(.rulesAdd, .body(try Self.body("add-tool-again", .rulesAdd)), gate: acceptance)
        let signed = try Self.signed()
        await client.respond(.fleetRecordPublish, Self.published(signed))
        let sender = ConnectionRuleSending(try Self.rule(), on: client.source, signature: signed, now: { Self.date })
        let sent = Task { await sender.send { { true } } }
        defer { Task { await acceptance.release() } }
        try await readTestProgress("the retry did not reach Plexus") { await client.writes.count >= 2 }
        let before = await client.writes
        #expect(before.map(\.method) == ["rules.add", "rules.add"])
        let container = try #require(signed.publish.containers.first)
        #expect(before.map { $0.params["container_b64url"] as? String } == [container, container])
        await acceptance.release()
        guard case .accepted(let id, true) = await sent.value else { Issue.record("Unchanged must count as acceptance"); return }
        #expect(id == Self.row)
        let writes = await client.writes
        #expect(writes.map(\.method) == ["rules.add", "rules.add", "fleet.record_publish"])
        #expect(writes.last?.params["containers_b64url"] as? [String] == [container])
        #expect(writes.last?.params["subject_names"] as? [String: String] == [Self.subject: "Mail"])
    }

    @Test func permissionListSettlesTheExactSharedRuleInsteadOfSendingItAgain() async throws {
        let client = ConnectionsFixtureClient()
        await client.enqueue(.rulesAdd, .lost("effect"))
        await client.enqueueLookup(.lookupIndeterminate)
        await client.respond(.permissionsListAll, .body(try Self.listedBody()))
        let signed = try Self.signed()
        await client.respond(.fleetRecordPublish, Self.published(signed))
        let sender = ConnectionRuleSending(try Self.rule(), on: client.source, signature: signed, now: { Self.date })
        guard case .accepted(let id, _) = await sender.send(gate: { { true } }) else { Issue.record("Shared rule was not found"); return }
        #expect(id == Self.row)
        #expect(await client.writes.map(\.method) == ["rules.add", "fleet.record_publish"])
    }

    @Test(arguments: ["fonso", "tool"])
    func changedDraftCannotDispatchAnAlreadySignedRule(changed: String) async throws {
        let client = ConnectionsFixtureClient()
        var connection = ConnectionsFixture.row(id: Self.connection)
        connection["plugin"] = Self.subject
        await client.respond(.connectionsOverview, .body(ConnectionsFixture.overview([connection])))
        await client.agents([(Self.fonso, "Cedar"), ("agent_birch", "Birch")])
        await client.respond(.policiesList, .body(ConnectionsFixture.policies([
            ConnectionsFixture.policy(action: Self.action, targets: []),
            ConnectionsFixture.policy(action: "read_note", targets: []),
        ])))
        let model = ConnectionsModel()
        defer { model.close() }
        model.updateComputers([client.source], accountID: "signed-in")
        model.open()
        model.show(.init(computerID: client.id, connectionID: Self.connection))
        try await readTestProgress { model.policies.value != nil && model.agent(Self.fonso) != nil && model.operations.contains(.rulesAdd) }
        let presentation = try #require(model.presentation)
        let id = try #require(model.openRuleDraft(presentation))
        model.chooseWho(.agent(Self.fonso), in: id)
        _ = model.chooseAction(Self.action, in: id)
        let decision = try #require(model.ruleDecision(in: id))
        let blocked = ConnectionLatch()
        await client.holdDispatch(blocked)
        let sender = ConnectionRuleSending(decision.request, on: client.source, signature: try Self.signed(), now: { Self.date })
        let sent = Task { await sender.send { model.watchRule(decision) } }
        defer { Task { await blocked.release() } }
        try await readTestProgress { await client.dispatchAttempts == 1 }
        if changed == "fonso" { model.chooseWho(.agent("agent_birch"), in: id) }
        else { _ = model.chooseAction("read_note", in: id) }
        await blocked.release()
        guard case .held = await sent.value else { Issue.record("The changed rule was not held"); return }
        #expect(await client.writes.isEmpty)
    }

    @Test func retryableRefusalKeepsTheSameSignedContainer() async throws {
        let client = ConnectionsFixtureClient()
        let retry = ConnectionsFixture.data(["code": "resync_pending", "detail": ["retryable": true]])
        await client.enqueue(.rulesAdd, .refusal(retry))
        await client.enqueue(.rulesAdd, .body(try Self.body("add-tool", .rulesAdd)))
        let signed = try Self.signed()
        await client.respond(.fleetRecordPublish, Self.published(signed))
        let sender = ConnectionRuleSending(try Self.rule(), on: client.source, signature: signed, now: { Self.date })
        guard case .retryable(uncertain: false) = await sender.send(gate: { { true } }) else { Issue.record("The same signature should stay available"); return }
        #expect(await client.writes.map(\.method) == ["rules.add"])
        guard case .accepted = await sender.send(gate: { { true } }) else { Issue.record("The retry did not settle"); return }
        let writes = await client.writes
        #expect(writes.map(\.method) == ["rules.add", "rules.add", "fleet.record_publish"])
        let containers = writes.prefix(2).compactMap { $0.params["container_b64url"] as? String }
        #expect(containers.count == 2 && Set(containers).count == 1)
    }

    @Test(arguments: ["add-grant-changed", "add-tool-taken-away", "add-stopped-by-deny"])
    func refusalDoesNotPublishOrFallBackToALocalRule(file: String) async throws {
        let client = ConnectionsFixtureClient()
        await client.enqueue(.rulesAdd, .refusal(try Self.frame(file)))
        let sender = ConnectionRuleSending(try Self.rule(), on: client.source, signature: try Self.signed(), now: { Self.date })
        let result = await sender.send(gate: { { true } })
        if file == "add-stopped-by-deny" {
            guard case .refused(let error) = result else { Issue.record("Expected the standing refusal"); return }
            #expect(ConnectionWire.Refusal(error)?.code == "stopped_by_deny")
        } else {
            guard case .changed = result else { Issue.record("Expected to prepare the rule again"); return }
        }
        #expect(await client.writes.map(\.method) == ["rules.add"])
    }

    @Test func refusedPublishSaysTheRuleStillCountsHereAndCloseRefreshesIt() async throws {
        let client = ConnectionsFixtureClient(ConfigConsentClient.sampleComputer, withSession: true)
        await client.enqueue(.fleetRecordPublish, .refused("record_conflict"))
        let (model, page, host, phone, _) = try await Self.openSharedRule(on: client)
        defer { host.close(); model.close() }
        try host.tap(label: PermissionSigningWords.button(.current()))
        try await readTestProgress { host.texts().contains(Self.hereOnlyLine) }
        #expect(model.feedback != .saved)
        #expect(phone.approvalMaker.signatures == 1)
        #expect(await client.writes.map(\.method) == ["rules.add", "fleet.record_publish"])
        let reads = await client.calls.filter { $0.method == "policies.list" }.count
        try host.tap(label: "Close")
        try await readTestProgress { page.presentedViewController == nil }
        try await readTestProgress { await client.calls.filter { $0.method == "policies.list" }.count > reads }
        #expect(model.feedback == .saved)
    }

    @Test(arguments: [false, true])
    func lostPublishSettlesOrRepeatsTheSameContainerWithoutAnotherSignature(retained: Bool) async throws {
        let client = ConnectionsFixtureClient(ConfigConsentClient.sampleComputer, withSession: true)
        let success = Self.published(try Self.signed())
        await client.enqueue(.fleetRecordPublish, .lost("effect"))
        await client.enqueueLookup(retained ? success : .lookupIndeterminate)
        await client.enqueue(.fleetRecordPublish, success)
        let (model, page, host, phone, _) = try await Self.openSharedRule(on: client)
        defer { host.close(); model.close() }
        try host.tap(label: PermissionSigningWords.button(.current()))
        try await readTestProgress { page.presentedViewController == nil }
        #expect(await client.lookups == 1)
        let writes = await client.writes
        #expect(writes.map(\.method) == (retained ? ["rules.add", "fleet.record_publish"] : ["rules.add", "fleet.record_publish", "fleet.record_publish"]))
        let containers = try #require(writes.first?.params["container_b64url"] as? String)
        for write in writes.dropFirst() { #expect(write.params["containers_b64url"] as? [String] == [containers]) }
        #expect(phone.approvalMaker.signatures == 1)
        #expect(model.feedback == .saved)
    }

    @Test func tryAgainPublishesOnlyEvenIfTheDraftHasChanged() async throws {
        let client = ConnectionsFixtureClient(ConfigConsentClient.sampleComputer, withSession: true)
        await client.enqueue(.fleetRecordPublish, .refused("record_conflict"))
        await client.enqueue(.fleetRecordPublish, Self.published(try Self.signed()))
        let (model, page, host, phone, _) = try await Self.openSharedRule(on: client)
        defer { host.close(); model.close() }
        try host.tap(label: PermissionSigningWords.button(.current()))
        try await readTestProgress { host.texts().contains(Self.hereOnlyLine) }
        let draftID = try #require(model.draft?.id)
        model.chooseWho(.anyLocal, in: draftID)
        try host.tap(label: PermissionSigningWords.tryAgain)
        try await readTestProgress { page.presentedViewController == nil }
        let writes = await client.writes
        #expect(writes.map(\.method) == ["rules.add", "fleet.record_publish", "fleet.record_publish"])
        let container = try #require(writes.first?.params["container_b64url"] as? String)
        for write in writes.dropFirst() { #expect(write.params["containers_b64url"] as? [String] == [container]) }
        #expect(phone.approvalMaker.signatures == 1)
    }

    @Test func deliveryCutoffRemovesThePublishRetryWithoutAddingAgain() async throws {
        let client = ConnectionsFixtureClient(ConfigConsentClient.sampleComputer, withSession: true)
        await client.enqueue(.fleetRecordPublish, .refused("record_conflict"))
        let (model, _, host, phone, clock) = try await Self.openSharedRule(on: client)
        defer { host.close(); model.close() }
        try host.tap(label: PermissionSigningWords.button(.current()))
        try await readTestProgress { host.view(label: PermissionSigningWords.tryAgain) != nil }
        let until = try Self.signed().publish.deliverUntilMs
        clock.advance(Double(until - Self.ms) / 1_000 + 1)
        #expect(host.view(label: PermissionSigningWords.tryAgain) == nil)
        #expect(host.texts().contains(Self.hereOnlyLine))
        #expect(await client.writes.map(\.method) == ["rules.add", "fleet.record_publish"])
        #expect(phone.approvalMaker.signatures == 1)
    }

    private static let hereOnlyLine = "The rule counts on Studio. It hasn't reached your other computers yet."

    private static func openSharedRule(on client: ConnectionsFixtureClient) async throws
        -> (ConnectionsModel, ConnectionPage, ConnectionsPageHost, ChoicePhone, MovableClock) {
        let phone = ChoicePhone()
        try await phone.register()
        let clock = MovableClock(date)
        var keys = PermissionSigningKeys(registry: phone.registry)
        keys.hasPasscode = { true }
        keys.ownFonsos = { [name = fonso] in [name: "Cedar"] }
        var row = ConnectionsFixture.row(id: connection)
        row["plugin"] = subject
        await client.agents([(fonso, "Cedar")])
        await client.respond(.connectionsOverview, .body(ConnectionsFixture.overview([row])))
        await client.respond(.policiesList, .body(ConnectionsFixture.policies([ConnectionsFixture.policy(action: action, targets: [])])))
        await client.respond(.rulesPrepare, .body(try body("prepare-tool", .rulesPrepare)))
        await client.respond(.rulesAdd, .body(try body("add-tool", .rulesAdd)))
        let model = ConnectionsModel()
        model.ruleSigningPhone = .init(keys: keys, machineIDs: { [id = client.id, machine] in [id: machine] }, now: { clock.now })
        model.updateComputers([.init(id: client.id, name: "Studio", client: client)], accountID: "signed-in")
        model.open()
        let key = ConnectionKey(computerID: client.id, connectionID: connection)
        model.show(key)
        let page = ConnectionPage(model: model, key: key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try ConnectionsPageHost(page)
        do {
            try await readTestProgress { model.policies.value != nil && model.agent(fonso) != nil && !model.isCheckingEditOperations }
            try host.tap("connection-add-rule")
            try await readTestProgress { page.presentedViewController?.viewIfLoaded?.window != nil && page.presentedViewController?.transitionCoordinator == nil }
            let sheet = try #require(page.presentedViewController as? ConnectionRuleSheet)
            let id = try #require(model.draft?.id)
            model.chooseWho(.agent(fonso), in: id)
            try host.tap("connection-rule-submit")
            let button = PermissionSigningWords.button(.current())
            try await readTestProgress {
                sheet.presentedViewController?.viewIfLoaded?.window != nil && sheet.presentedViewController?.transitionCoordinator == nil
                    && (host.view(label: button) as? UIControl)?.isEnabled == true
            }
        } catch {
            host.close()
            model.close()
            throw error
        }
        return (model, page, host, phone, clock)
    }

    @Test func localNoticeRoundsUpAndIncludesTheDayOnlyWhenNeeded() throws {
        let received: Int64 = 1_800_000_060_001
        let rounded = Date(timeIntervalSince1970: 1_800_000_120)
        let dayBefore = try #require(Calendar.current.date(byAdding: .day, value: -1, to: rounded))
        let today = try #require(ConnectionRuleSheet.localScopeLine(.staysHere, fromMs: received, now: rounded))
        let next = try #require(ConnectionRuleSheet.localScopeLine(.staysHere, fromMs: received, now: dayBefore))
        #expect(today.contains(SentenceValues(now: rounded).time(rounded)))
        #expect(next.contains(SentenceValues(now: dayBefore).dayAndTime(rounded, month: .wide)))
        #expect(today != next)
        #expect(ConnectionRuleSheet.localScopeLine(.thisComputerOnly, fromMs: nil, now: rounded) == nil)
    }

    @Test func emptyPreparedRecordsNeverOpenAnAllComputersReview() async throws {
        let client = ConnectionsFixtureClient()
        let hold = ConnectionLatch()
        await client.respond(.rulesPrepare, .body(try Self.body("prepare-stays-here", .rulesPrepare)))
        await client.enqueue(.rulesAdd, .body(ConnectionsFixture.data(["outcome": "unchanged", "rule_id": "rule"])), gate: hold)
        let model = try await ConnectionsFixture.open(client)
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try ConnectionsPageHost(page)
        defer { host.close(); model.close(); Task { await hold.release() } }
        try host.tap("connection-add-rule")
        try await readTestProgress { page.presentedViewController?.viewIfLoaded?.window != nil && page.presentedViewController?.transitionCoordinator == nil }
        try host.choose("Any Fonso", on: "connection-rule-who")
        try host.tap("connection-rule-submit")
        // The person reads it first. Only the next press makes the rule.
        try await readTestProgress { host.texts().contains("Counts on this computer only.") }
        #expect(await client.writes.isEmpty)
        try host.tap("connection-rule-submit")
        try await readTestProgress { await client.writes.count == 1 }
        let sheet = try #require(page.presentedViewController as? ConnectionRuleSheet)
        #expect(sheet.presentedViewController == nil)
        #expect(host.texts().contains("Counts on this computer only."))
        #expect(!host.texts().contains { $0.localizedCaseInsensitiveContains("all your computers") })
        #expect(await client.writes.first?.params["container_b64url"] == nil)
        await hold.release()
        try await readTestProgress { model.feedback == .unchanged }
    }
}
