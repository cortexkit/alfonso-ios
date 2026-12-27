import Foundation
import SubcFed
import Synchronization
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct FlowKeyNeededTests {
    enum Sample: String, CaseIterable {
        case first = "overview-first-waiting"
        case update = "overview-update-waiting"
        case updateDetails = "details-update-waiting"
        case second = "overview-two-connections-one-granted"
        case bound = "overview-bound-unavailable"
        case granted = "overview-granted-mid-wait"
        case deadline = "overview-deadline"
        case replacement = "overview-replacement-attempt"

        var title: String? {
            switch self {
            case .first, .update, .updateDetails, .replacement: "OpenAI"
            case .second: "OpenAI · openai-second"
            case .bound, .granted, .deadline: nil
            }
        }

        var reference: String? {
            switch self {
            case .first: "00000000000000000000000000000001"
            case .update, .updateDetails, .replacement: "00000000000000000000000000000002"
            case .second: "00000000000000000000000000000042"
            case .bound, .granted, .deadline: nil
            }
        }

        func result() throws -> Data {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/flows-phone-v1-connect-needed/\(rawValue).json")
            let exchange = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let response = try #require(exchange["response"] as? [String: Any])
            let result = try #require(response["result"] as? [String: Any])
            return try JSONSerialization.data(withJSONObject: result)
        }
    }

    @Test(arguments: Sample.allCases)
    func theEightRepliesSupplyOnlyTheirOwnDetailActions(_ sample: Sample) async throws {
        let client = try Computer(sample: sample)
        let summary = try await Self.summary(sample, client: client)
        let computer = sample == .second ? "  " : "Studio"
        let route = Self.route(summary, client: client, computer: computer)
        #expect(Self.keyActions(in: Self.detailViews(summary, route)).isEmpty)
        await client.serve(try Self.replySettingVault(sample.result(), to: client.vault))
        let local = try await Self.summary(sample, client: client)
        let labels = Self.keyActions(in: Self.detailViews(local, route)).compactMap(\.accessibilityLabel)
        let shownComputer = sample == .second ? "Unnamed computer" : "Studio"
        #expect(labels == (sample.title.map { ["Add key for \($0) on \(shownComputer)"] } ?? []))
        #expect(summary.keyNeeds.map(\.connectRef) == (sample.reference.map { [$0] } ?? []))
        if sample == .bound { #expect(summary.waitingOn == "keys" && summary.connectNeeded == nil) }
        if sample == .granted { #expect(summary.updatePending?.waitingOn == "keys" && summary.updatePending?.connectNeeded == nil) }
        if sample == .deadline { #expect(summary.installDeclineReason == "keys_deadline_elapsed") }
    }

    @Test func theReaderIgnoresUnknownMembersButRejectsWrongKnownTypes() throws {
        var details = try #require(JSONSerialization.jsonObject(with: Sample.updateDetails.result()) as? [String: Any])
        var update = try #require(details["update_pending"] as? [String: Any])
        var needs = try #require(update["connect_needed"] as? [[String: Any]])
        needs[0]["future"] = true
        #expect(try JSONDecoder().decode(FlowKeyNeed.self, from: JSONSerialization.data(withJSONObject: needs[0])).provider == "openai")
        needs[0]["connect_ref"] = 42
        let bad = try JSONSerialization.data(withJSONObject: needs[0])
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(FlowKeyNeed.self, from: bad) }
        update.removeValue(forKey: "connect_needed")
        details["update_pending"] = update
        #expect(try FlowDetails(reply: JSONSerialization.data(withJSONObject: details)).flow.updatePending?.version == 2)
    }

    enum UnverifiedVault: CaseIterable { case missing, malformed, wrongType, mismatched }

    @Test(arguments: UnverifiedVault.allCases)
    func unverifiedVaultKeepsNeedTextButCannotStartSave(_ vault: UnverifiedVault) async throws {
        let client = try Computer(sample: .first)
        let sample = try Sample.first.result()
        let reply = switch vault {
        case .missing: try Self.replySettingVault(sample, to: nil)
        case .malformed: try Self.replySettingVault(sample, to: "not a member ID")
        case .wrongType: try Self.replySettingVault(sample, to: 42)
        case .mismatched: sample
        }
        await client.serve(reply)
        let flow = try await Self.summary(.first, client: client)
        let need = try #require(flow.keyNeeds.first)
        let route = Self.route(flow, client: client)
        let views = Self.detailViews(flow, route)
        let labels = views.flatMap { AgentDetailsTestPage.labels(in: $0) }.compactMap(\.text)
        #expect(labels.contains("Waiting for key access"))
        #expect(labels.contains("Key needed"))
        #expect(labels.contains("OpenAI"))
        #expect(Self.keyActions(in: views).isEmpty)

        let provider = try #require(await route.provider(need.provider))
        let reads = await client.calls
        let authentication = Authentication()
        let sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x13, count: 32))
        let save = FlowKeySave(route: route, need: need, provider: provider, originName: "Example flow",
            dependencies: .init(authenticator: authentication, loadKey: { sender }), now: { 20_000 }, changed: {}, saved: {})
        let attempt = save.save(.apiKey("Invented test key"))
        #expect(attempt == nil)
        await attempt?.value
        #expect(save.state == .closed)
        #expect(await authentication.calls == 0)
        #expect(await client.calls == reads)
        #expect(await client.deposits.isEmpty)
    }

    enum Recheck: CaseIterable { case replacement, missing, expired, differentInstall, differentVault, missingVault, live }

    @Test(arguments: Recheck.allCases)
    func depositOnlyFollowsARecheckedNeedOnItsComputer(_ recheck: Recheck) async throws {
        let client = try Computer(sample: .first)
        let other = try Computer(sample: .first, id: String(repeating: "bb", count: 32))
        let summary = try await Self.summary(.first, client: client)
        let need = try Self.localNeed(try #require(summary.keyNeeds.first), client: client)
        let route = Self.route(summary, client: client)
        let answer: Data = switch recheck {
        case .replacement: try Sample.replacement.result()
        case .missing: try Sample.bound.result()
        case .expired: try Self.replacingFirstNeed(in: Sample.first.result(), with: need, expiry: 20_000)
        case .differentInstall: try Self.replacingFirstNeed(in: Sample.replacement.result(), with: need, preserveInstall: true)
        case .differentVault: try Self.replacingFirstNeed(in: Sample.first.result(), with: need, vault: other.vault)
        case .missingVault: try Self.replySettingVault(Sample.first.result(), to: nil)
        case .live: try Self.replacingFirstNeed(in: Sample.first.result(), with: need)
        }
        await client.serve(answer)
        if recheck == .live { await client.setProviderConnected() }
        let provider = try #require(await route.provider(need.provider))
        #expect(provider.keyForm == .apiKey)
        if recheck == .live {
            #expect(provider.status == .connected)
            let request = CatalogSignIns.Request(addresses: [], providers: [need.provider])
            var catalog = CatalogSignIns()
            try catalog.receive(await client.connectionStatus(request), for: request)
            #expect(catalog.providers[need.provider]?.keyForm == nil)
        }
        let authentication = Authentication()
        let sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x13, count: 32))
        var changed = 0
        var saved = 0
        let save = FlowKeySave(route: route, need: need, provider: provider, originName: "Example flow",
            dependencies: .init(authenticator: authentication, loadKey: { sender }), now: { 20_000 },
            changed: { changed += 1 }, saved: { saved += 1 })
        await (try #require(save.save(.apiKey("Invented test key"), label: "Sample"))).value
        #expect(await authentication.calls == 1)
        #expect(await Array(client.calls.suffix(recheck == .live ? 2 : 1)) == (recheck == .live
            ? [FedOperation.flowOverview.rawValue, FedOperation.keyDeposit.rawValue] : [FedOperation.flowOverview.rawValue]))
        #expect(await other.calls.isEmpty)
        if recheck == .live {
            #expect(changed == 0 && saved == 1)
            #expect(save.state == .outcome(.saved(id: "vault/receipt")))
            #expect(await client.deposits == [.init(member: client.vault, ref: need.connectRef, provider: "openai", label: "Sample")])
        } else {
            #expect(changed == 1 && saved == 0)
            #expect(save.state == .closed)
            #expect(await client.deposits.isEmpty)
        }
    }

    enum BindingChange: CaseIterable { case unpaired, accountReplaced, clientReplaced, sameIdentity }

    @Test(arguments: BindingChange.allCases, [false, true])
    func queuedDepositRequiresItsOriginalLiveBinding(_ change: BindingChange, retry: Bool) async throws {
        let client = try Computer(sample: .first)
        let replacement = try Computer(sample: .first, id: client.id)
        let live = try await Self.liveSaveRoute(client)
        let store = live.store
        let authentication = Authentication()
        let sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x13, count: 32))
        var saved = 0
        var changed = 0
        let save = FlowKeySave(route: live.route, need: live.need, provider: live.provider, originName: "Example flow",
            dependencies: .init(authenticator: authentication, loadKey: { sender }), now: { 20_000 },
            changed: { changed += 1 }, saved: { saved += 1 })
        let gate = ReadGate()
        await client.gateDeposit(on: gate, afterFirstCheck: retry)
        defer { Task { await gate.release() } }
        let attempt = try #require(save.save(.apiKey("Invented test key")))
        try #require(await WatchTestSupport.eventually { await gate.isWaiting })
        #expect(save.state == .sending)
        #expect(await client.deposits.isEmpty)

        let peers: [CatalogInstalledStore.Computer] = switch change {
        case .unpaired: []
        case .clientReplaced: [.init(publicKey: client.id, client: replacement)]
        case .accountReplaced, .sameIdentity: [.init(publicKey: client.id, client: client)]
        }
        let accountID = change == .accountReplaced ? "replacement-account" : Self.accountID
        store.setLiveBindings(accountID: accountID, computers: peers)
        let stillLive = change == .sameIdentity
        #expect(live.route.bindingIsLive == stillLive)
        await gate.release()
        await attempt.value

        #expect(await client.dispatchChecks == (retry ? [true, stillLive] : [stillLive]))
        #expect(await authentication.calls == 1)
        #expect(await replacement.calls.isEmpty)
        #expect(changed == 0)
        if stillLive {
            #expect(saved == 1)
            #expect(save.state == .outcome(.saved(id: "vault/receipt")))
            #expect(await client.deposits == [.init(member: client.vault, ref: live.need.connectRef, provider: "openai", label: nil)])
        } else {
            #expect(saved == 0)
            #expect(save.state == .closed)
            #expect(await client.deposits.isEmpty)
        }
    }

    @Test func aReceiptReturningAfterRetirementDoesNotUpdateTheForm() async throws {
        let client = try Computer(sample: .first)
        let live = try await Self.liveSaveRoute(client)
        let sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x13, count: 32))
        var callbacks = 0
        let save = FlowKeySave(route: live.route, need: live.need, provider: live.provider, originName: "Example flow",
            dependencies: .init(authenticator: Authentication(), loadKey: { sender }), now: { 20_000 },
            changed: { callbacks += 1 }, saved: { callbacks += 1 })
        let gate = ReadGate()
        await client.gateDepositReply(on: gate)
        defer { Task { await gate.release() } }
        let attempt = try #require(save.save(.apiKey("Invented test key")))
        try #require(await WatchTestSupport.eventually { await gate.isWaiting })
        try #require(await client.deposits.count == 1)
        live.store.setLiveBindings(accountID: Self.accountID, computers: [])
        save.startWatching()
        #expect(save.state == .closed)
        save.close()
        await gate.release()
        await attempt.value
        #expect(save.state == .closed)
        #expect(callbacks == 0)
        #expect(await client.deposits.count == 1)
    }

    @Test(arguments: [false, true])
    func failedFinalReadKeepsNeedForAFreshVerifiedSave(replacedBeforeRetry: Bool) async throws {
        let client = try Computer(sample: .first)
        let live = try await Self.liveSaveRoute(client)
        let authentication = Authentication()
        let sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x13, count: 32))
        var changed = 0
        var saved = 0
        func open() -> FlowKeySave {
            FlowKeySave(route: live.route, need: live.need, provider: live.provider, originName: "Example flow",
                dependencies: .init(authenticator: authentication, loadKey: { sender }), now: { 20_000 },
                changed: { changed += 1 }, saved: { saved += 1 })
        }
        await client.failNextOverview()
        let first = open()
        await (try #require(first.save(.apiKey("Invented test key")))).value
        #expect(first.state == .failed(.connectionUnavailable))
        #expect(await authentication.calls == 1)
        #expect(await client.calls.last == FedOperation.flowOverview.rawValue)
        #expect(await client.deposits.isEmpty)
        #expect(changed == 0 && saved == 0)
        first.close()

        if replacedBeforeRetry {
            await client.serve(try Self.replySettingVault(Sample.replacement.result(), to: client.vault))
        }
        let reopened = open()
        let previousCalls = await client.calls.count
        await (try #require(reopened.save(.apiKey("Invented test key")))).value
        #expect(await authentication.calls == 2)
        let reads: [FedOperation] = [.secretDepositKeys, .connectDescribe, .secretDepositKeys, .flowOverview]
        let operations = replacedBeforeRetry ? reads : reads + [.keyDeposit]
        #expect(await Array(client.calls.dropFirst(previousCalls)) == operations.map(\.rawValue))
        if replacedBeforeRetry {
            #expect(reopened.state == .closed)
            #expect(changed == 1 && saved == 0)
            #expect(await client.deposits.isEmpty)
        } else {
            #expect(reopened.state == .outcome(.saved(id: "vault/receipt")))
            #expect(changed == 0 && saved == 1)
            #expect(await client.deposits.map(\.ref) == [live.need.connectRef])
        }
    }

    @Test func aRefusedDefaultKeyIsSavedUnderANameAsANewDeposit() async throws {
        let form = try await OpenForm(taken: [""])
        defer { form.host.close() }
        #expect(try form.nameField.accessibilityLabel == "Label (optional)")
        try form.send(name: nil)
        try await form.waitFor(OpenForm.unnamed)
        #expect(form.save.state == .editing)
        #expect(try form.nameField.accessibilityLabel == "Name")
        #expect(form.text.contains("Name") && !form.text.contains("Label (optional)"))
        #expect(try form.nameField.accessibilityHint == OpenForm.unnamed)
        #expect(try form.keyIsEmpty && !form.canSave)
        #expect(form.tally.announced == [OpenForm.unnamed])

        // A redraw rebuilds the line without reading it aloud again.
        form.host.window.traitOverrides.preferredContentSizeCategory = .extraLarge
        try await form.waitFor(OpenForm.unnamed)
        #expect(form.tally.announced == [OpenForm.unnamed])

        try form.fill("API key", with: "Invented test key")
        #expect(try !form.canSave)
        try form.fill("Name", with: "not a name")
        try form.nameField.sendActions(for: .editingDidEnd)
        try await form.waitFor(CatalogKeyFields.labelRequirement)
        #expect(!form.text.contains(OpenForm.unnamed))
        try form.fill("Name", with: "openai-second")
        try form.nameField.sendActions(for: .editingDidEnd)
        try await form.host.wait { !form.text.contains(CatalogKeyFields.labelRequirement) }
        #expect(try form.nameField.accessibilityHint == nil)
        #expect(await form.client.deposits.count == 1)

        try form.send(name: "openai-second")
        try await form.host.wait { form.save.state == .outcome(.saved(id: "vault/receipt")) }
        #expect(await form.client.deposits.map(\.label) == [nil, "openai-second"])
        #expect(await form.client.deposits.map(\.ref) == [form.need.connectRef, form.need.connectRef])
        #expect(await Set(form.client.depositIDs).count == 2)
        #expect(await form.authentication.calls == 2)
        let save: [FedOperation] = [.secretDepositKeys, .connectDescribe, .secretDepositKeys, .flowOverview, .keyDeposit]
        #expect(await Array(form.client.calls.suffix(5)) == save.map(\.rawValue))
        #expect(form.tally.changed == 0 && form.tally.saved == 1)
        #expect(form.tally.announced == [OpenForm.unnamed])
    }

    @Test func aTakenNameIsBlockedUntilThePersonChoosesAnother() async throws {
        let form = try await OpenForm(taken: ["Work", "Work-2"])
        defer { form.host.close() }
        try form.send(name: "Work")
        try await form.waitFor(OpenForm.taken("Work"))
        #expect(try form.nameField.text == "Work")
        #expect(try form.nameField.accessibilityHint == OpenForm.taken("Work"))
        #expect(try form.keyIsEmpty)

        let calls = await form.client.calls
        try form.fill("API key", with: "Invented test key")
        #expect(try !form.canSave)
        // A disabled control still runs its actions when they are sent directly.
        try form.send(name: "Work")
        #expect(form.save.save(.apiKey("Invented test key"), label: "Work") == nil)
        #expect(form.save.save(.apiKey("Invented test key")) == nil)
        #expect(form.save.state == .editing)
        #expect(await form.client.calls == calls)

        // An empty field still needs a name, but only the refusal itself is read aloud.
        try form.fill("Name", with: "")
        try form.nameField.sendActions(for: .editingDidEnd)
        try await form.waitFor(OpenForm.unnamed)
        #expect(!form.text.contains(OpenForm.taken("Work")))
        #expect(try !form.canSave)
        #expect(form.tally.announced == [OpenForm.taken("Work")])

        try form.send(name: "Work-2")
        try await form.waitFor(OpenForm.taken("Work-2"))
        #expect(form.tally.announced == [OpenForm.taken("Work"), OpenForm.taken("Work-2")])
        try form.fill("API key", with: "Invented test key")
        for refused in ["Work", "Work-2"] {
            try form.fill("Name", with: refused)
            #expect(try !form.canSave, "\(refused)")
        }
        // Names are compared exactly, so another capitalization is another name.
        try form.send(name: "work")
        try await form.host.wait { form.save.state == .outcome(.saved(id: "vault/receipt")) }
        #expect(await form.client.deposits.map(\.label) == ["Work", "Work-2", "work"])
        #expect(await Set(form.client.depositIDs).count == 3)
        #expect(await form.authentication.calls == 3)
    }

    /// `unconfirmed` answers with a body this app can't read and leaves nothing to look up.
    enum DepositFault: CaseIterable { case unconfirmed, lostReply, notSent }
    enum LookupAnswer: CaseIterable { case exists, saved, notSent, silent }

    @Test(arguments: [LookupAnswer.exists, .saved, .notSent])
    func aStatusCheckThatAnswersSettlesALostReply(_ answer: LookupAnswer) async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        try await form.lose(.lostReply, name: nil)
        #expect(form.save.state == .outcome(.checkable(effect: "invented-effect")))
        #expect(form.shows("Check status") && !form.shows("Try again"))
        await form.client.answerLookup(with: answer)
        try form.press("Check status")
        switch answer {
        case .exists:
            // The lookup names this very save, so another key holds the name.
            try await form.waitFor(OpenForm.unnamed)
            #expect(form.save.state == .editing)
            #expect(try form.keyIsEmpty && !form.canSave)
            #expect(form.tally.announced == [OpenForm.unnamed])
        case .saved: try await form.host.wait { form.save.state == .outcome(.saved(id: "vault/receipt")) }
        case .notSent, .silent: try await form.host.wait { form.save.state == .outcome(.notSent) }
        }
        #expect(form.kept == nil)
        #expect(form.tally.saved == (answer == .saved ? 1 : 0))
        #expect(await form.client.deposits.count == 1)
    }

    @Test(arguments: [DepositFault.unconfirmed, .lostReply])
    func tryAgainSendsTheIdenticalRequestWithoutAnotherIdentityCheck(_ fault: DepositFault) async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        try await form.lose(fault, name: "Work")
        if fault == .lostReply { try await form.checkWithoutAnAnswer() }
        #expect(form.shows("Try again") && !form.shows("Check status"))
        #expect(form.text.contains(OpenForm.tryAgain))
        #expect(await form.client.deposits.count == 1)

        await form.client.failDeposits(with: nil)
        try form.press("Try again")
        try await form.host.wait { form.save.state == .outcome(.saved(id: "vault/receipt")) }
        let requests = await form.client.requests
        try #require(requests.count == 2)
        #expect(requests[0] == requests[1])
        #expect(requests[0]["label"] == "Work" && requests[0]["ciphertext_b64url"]?.isEmpty == false)
        let resend: [FedOperation] = [.secretDepositKeys, .flowOverview, .keyDeposit]
        #expect(await Array(form.client.calls.suffix(3)) == resend.map(\.rawValue))
        #expect(await form.authentication.calls == 1)
        #expect(form.tally.saved == 1 && form.tally.changed == 0)
        #expect(form.kept == nil)
    }

    @Test(arguments: [false, true])
    func tryAgainThatFindsTheNameTakenStartsANewDeposit(reopened: Bool) async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        try await form.lose(.unconfirmed, name: "Work")
        if reopened { try await form.reopen() }
        await form.client.failDeposits(with: nil)
        await form.client.refuseNames(["Work"])
        try form.press("Try again")
        try await form.waitFor(OpenForm.taken("Work"))
        #expect(try form.nameField.text == "Work" && form.keyIsEmpty)
        #expect(form.kept == nil)

        try form.send(name: "Work-2")
        try await form.host.wait { form.save.state == .outcome(.saved(id: "vault/receipt")) }
        let ids = await form.client.depositIDs
        try #require(ids.count == 3)
        #expect(ids[0] == ids[1] && ids[1] != ids[2])
        #expect(await form.client.deposits.map(\.label) == ["Work", "Work", "Work-2"])
        #expect(await Set(form.client.deposits.map(\.ref)) == [form.need.connectRef])
        #expect(await form.authentication.calls == 2)
        #expect(form.tally.announced == [OpenForm.taken("Work")])
    }

    /// The computer can refuse the phone itself before the vault looks at the
    /// request, which leaves the first send unanswered.
    @Test(arguments: ["phone_not_registered", "secret_home_elsewhere", "store_error", "invented_refusal"])
    func tryAgainRefusedForAnotherReasonKeepsTheRequest(_ code: String) async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        try await form.lose(.unconfirmed, name: nil)
        await form.client.refuseDeposits(withCode: code)
        await (try #require(form.save.tryAgain())).value
        #expect(form.save.state == .outcome(.unconfirmed) && form.save.canTryAgain)
        #expect(form.kept != nil)
        #expect(await form.client.deposits.count == 2)
    }

    /// The first send had the same bytes, so it was refused in the same way.
    @Test(arguments: [("invalid_field", CatalogKeyClient.Refusal.invalid), ("account_id_required", .setupOnComputer)])
    func tryAgainRefusedForWhatWasSentSettlesTheSave(_ code: String, _ refusal: CatalogKeyClient.Refusal) async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        try await form.lose(.unconfirmed, name: nil)
        await form.client.refuseDeposits(withCode: code)
        await (try #require(form.save.tryAgain())).value
        #expect(form.save.state == .outcome(.refused(refusal)) && !form.save.canTryAgain)
        #expect(form.kept == nil)
        #expect(await form.client.deposits.count == 2)
    }

    @Test func tryAgainThatConflictsShowsTheRefusalAndDropsTheRequest() async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        try await form.lose(.unconfirmed, name: nil)
        await form.client.refuseDeposits(withCode: "deposit_conflict")
        try form.press("Try again")
        try await form.waitFor("The computer didn’t save this key. Nothing was replaced.")
        #expect(form.save.state == .outcome(.refused(.conflict)))
        #expect(form.kept == nil && !form.shows("Try again"))
        #expect(await form.client.deposits.count == 2)
    }

    @Test(arguments: DepositFault.allCases)
    func aSecondLostAnswerStaysOnTryAgain(_ second: DepositFault) async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        try await form.lose(.lostReply, name: nil)
        try await form.checkWithoutAnAnswer()
        // A resend that never left the phone doesn't say what became of the first send.
        await form.client.failDeposits(with: second)
        try form.press("Try again")
        try #require(await WatchTestSupport.eventually { await form.client.deposits.count == 2 })
        try await form.host.wait { form.save.state == .outcome(.unconfirmed) && form.shows("Try again") }
        #expect(!form.shows("Check status"))
        #expect(form.text.contains(OpenForm.tryAgain))
        #expect(form.kept != nil)

        await form.client.failDeposits(with: nil)
        try form.press("Try again")
        try await form.host.wait { form.save.state == .outcome(.saved(id: "vault/receipt")) }
        let requests = await form.client.requests
        #expect(requests.count == 3 && Set(requests).count == 1)
        #expect(await form.authentication.calls == 1)
    }

    @Test func aFailedRecheckBeforeTryAgainSendsNothingAndKeepsTheRequest() async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        try await form.lose(.unconfirmed, name: nil)
        await form.client.failNextOverview()
        await (try #require(form.save.tryAgain())).value
        #expect(form.save.state == .outcome(.unconfirmed) && form.save.canTryAgain)
        #expect(form.kept != nil)
        #expect(await form.client.deposits.count == 1)
    }

    @Test func leavingAndReopeningTheFormKeepsTheRequest() async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        try await form.lose(.unconfirmed, name: nil)
        try await form.reopen()
        #expect(form.save.state == .outcome(.unconfirmed))
        #expect(form.shows("Try again") && !form.shows("API key") && !form.shows(OpenForm.saveTitle))
        #expect(form.text.contains(OpenForm.tryAgain))
        #expect(form.save.save(.apiKey("Invented test key")) == nil)
        #expect(await form.client.deposits.count == 1)

        // Leaving while Try again is still checking keeps the request too.
        let gate = ReadGate()
        defer { Task { await gate.release() } }
        await form.client.gateOverview(on: gate)
        let attempt = try #require(form.save.tryAgain())
        try #require(await WatchTestSupport.eventually { await gate.isWaiting })
        try await form.reopen()
        await gate.release()
        await attempt.value
        #expect(await form.client.deposits.count == 1)

        await form.client.failDeposits(with: nil)
        try form.press("Try again")
        try await form.host.wait { form.save.state == .outcome(.saved(id: "vault/receipt")) }
        let requests = await form.client.requests
        #expect(requests.count == 2 && Set(requests).count == 1)
        #expect(await form.authentication.calls == 1)
    }

    @Test func aFormReopenedDuringTheSendShowsItsAnswer() async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        let gate = ReadGate()
        defer { Task { await gate.release() } }
        await form.client.gateDepositReply(on: gate)
        await form.client.failDeposits(with: .unconfirmed)
        try form.send(name: nil)
        try #require(await WatchTestSupport.eventually { await gate.isWaiting })
        try await form.reopen()
        #expect(form.save.state == .sending)
        #expect(!form.shows("Try again") && !form.shows("API key"))
        await gate.release()
        try await form.host.wait { form.shows("Try again") }
        #expect(await form.client.deposits.count == 1)
    }

    @Test func theBackgroundStopsTryAgainBeforeItSends() async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        try await form.lose(.unconfirmed, name: nil)
        let gate = ReadGate()
        defer { Task { await gate.release() } }
        await form.client.gateOverview(on: gate)
        let attempt = try #require(form.save.tryAgain())
        try #require(await WatchTestSupport.eventually { await gate.isWaiting })
        let scene = try #require(form.host.window.windowScene)
        NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        await gate.release()
        await attempt.value
        #expect(form.save.state == .outcome(.unconfirmed))
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        try await form.host.wait { form.shows("Try again") }
        #expect(await form.client.deposits.count == 1)
    }

    enum DroppedRequest: CaseIterable { case needGone, needReplaced, expired, keyChanged }

    @Test(arguments: DroppedRequest.allCases)
    func aRequestThatCanNoLongerSettleIsDroppedAndNotSent(_ reason: DroppedRequest) async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        try await form.lose(.unconfirmed, name: nil)
        try #require(form.kept != nil)
        await form.client.failDeposits(with: nil)
        switch reason {
        case .needGone: await form.client.serve(try Sample.bound.result())
        case .needReplaced: await form.client.serve(try Self.replySettingVault(Sample.replacement.result(), to: form.client.vault))
        case .expired: form.clock.now = try #require(form.need.expiresAtMs)
        case .keyChanged: await form.client.changeDepositKey()
        }
        try form.press("Try again")
        if reason == .keyChanged {
            // The first send may have arrived before the change, so the page can't say the key wasn't saved.
            try await form.waitFor("Check on the computer before adding another key.")
            #expect(form.save.state == .outcome(.unconfirmed))
            #expect(!form.shows("Try again") && form.shows("Back to automation"))
            #expect(form.tally.changed == 0)
            #expect(form.kept == nil)
            try await form.reopen()
            #expect(form.save.state == .editing && form.shows("API key"))
        } else {
            try await form.host.wait { form.tally.changed == 1 }
            #expect(form.save.state == .closed)
            #expect(form.kept == nil)
        }
        #expect(await form.client.deposits.count == 1)
        #expect(await form.authentication.calls == 1)
        #expect(form.tally.saved == 0)
    }

    enum OtherOwner: CaseIterable { case computer, account, pairing, connectRef, install, provider }

    @Test(arguments: OtherOwner.allCases)
    func aKeptRequestStaysWithItsComputerAccountPairingAndNeed(_ owner: OtherOwner) async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        try await form.lose(.unconfirmed, name: nil)
        try #require(form.kept != nil)
        let other = try Computer(sample: .first, id: String(repeating: "bb", count: 32))
        let own = CatalogInstalledStore.Computer(publicKey: form.client.id, client: form.client)
        var route = form.route
        var need = form.need
        func changedNeed(_ change: (inout [String: Any]) -> Void) throws -> FlowKeyNeed {
            var wire = Self.wireNeed(form.need)
            change(&wire)
            return try JSONDecoder().decode(FlowKeyNeed.self, from: JSONSerialization.data(withJSONObject: wire))
        }
        switch owner {
        case .computer:
            form.store.setLiveBindings(accountID: Self.accountID, computers: [own, .init(publicKey: other.id, client: other)])
            route = Self.boundRoute(like: form.route, client: other, store: form.store)
        case .account:
            form.store.setLiveBindings(accountID: "replacement-account", computers: [own])
            route = Self.boundRoute(like: form.route, client: form.client, store: form.store, account: "replacement-account")
        case .pairing:
            form.store.setLiveBindings(accountID: Self.accountID, computers: [])
            form.store.setLiveBindings(accountID: Self.accountID, computers: [own])
            route = Self.boundRoute(like: form.route, client: form.client, store: form.store)
        case .connectRef: need = try changedNeed { $0["connect_ref"] = "00000000000000000000000000000009" }
        case .install:
            need = try changedNeed {
                $0["install"] = ["flow_install_id": "another-install", "flow_version": form.need.install.version,
                                 "flow_code_hash": form.need.install.codeHash]
            }
        case .provider: need = try changedNeed { $0["provider"] = "anthropic" }
        }
        try #require(route.bindingIsLive)
        let deposits = try #require(FlowKeyDeposits.current(on: route))
        #expect(deposits.deposit(for: need, at: form.clock.now) == nil)
        // The original route finds the request only while its account and pairing last.
        #expect((form.kept != nil) == (owner != .account && owner != .pairing))
    }

    @Test func theFlowsAddKeyButtonOpensTheUnsettledSave() async throws {
        let client = try Computer(sample: .first)
        let original = try await Self.summary(.first, client: client)
        let listed = try Self.localNeed(try #require(original.keyNeeds.first), client: client)
        await client.serve(try Self.replacingFirstNeed(in: Sample.first.result(), with: listed, expiry: Int64.max))
        let flow = try await Self.summary(.first, client: client)
        let route = Self.route(flow, client: client)
        let sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x13, count: 32))
        let first = FlowKeySave(route: route, need: try #require(flow.keyNeeds.first), provider: try await route.provider(listed.provider),
            originName: "Example flow", dependencies: .init(authenticator: Authentication(), loadKey: { sender }), changed: {}, saved: {})
        await client.failDeposits(with: .unconfirmed)
        await (try #require(first.save(.apiKey("Invented test key")))).value
        #expect(first.state == .outcome(.unconfirmed))
        first.close()

        let root = UIViewController()
        let host = try Host(root)
        defer { host.close() }
        try await host.show()
        let detail = Self.sheet(flow, route)
        PaperSheetStyle.apply(to: detail)
        root.present(detail, animated: false)
        try await host.wait { !Self.keyActions(in: [detail.view]).isEmpty && detail.transitionCoordinator == nil }
        try #require(Self.keyActions(in: [detail.view]).first).sendActions(for: .touchUpInside)
        try await host.wait {
            let navigation = detail.presentedViewController as? UINavigationController
            return navigation?.topViewController is CatalogKeyPage && navigation?.transitionCoordinator == nil
        }
        let page = try #require((detail.presentedViewController as? UINavigationController)?.topViewController as? CatalogKeyPage)
        try await host.wait { CatalogKeyUIKitFixture.mountedControl("Try again", in: page) != nil }
        #expect(CatalogKeyUIKitFixture.mountedControl("API key", in: page) == nil)
        #expect(!Self.keyActions(in: [detail.view]).isEmpty)

        await client.failDeposits(with: nil)
        try CatalogKeyUIKitFixture.control("Try again", in: page).sendActions(for: .touchUpInside)
        try await host.wait { page.flowSaveForTesting?.state == .outcome(.saved(id: "vault/receipt")) }
        let requests = await client.requests
        #expect(requests.count == 2 && Set(requests).count == 1)
    }

    @Test func aFlowReadWithoutTheNeedDropsItsRequest() async throws {
        let form = try await OpenForm()
        defer { form.host.close() }
        try await form.lose(.unconfirmed, name: nil)
        let deposits = try #require(FlowKeyDeposits.current(on: form.route))
        deposits.receive(try await form.route.read(), on: form.route, at: form.clock.now)
        #expect(form.kept != nil)
        await form.client.serve(try Sample.bound.result())
        deposits.receive(try await form.route.read(), on: form.route, at: form.clock.now)
        #expect(form.kept == nil)
        #expect(await form.client.deposits.count == 1)
    }

    enum NeedEnd: CaseIterable { case expired, replaced }

    @Test(arguments: NeedEnd.allCases, [false, true])
    func aNeedThatEndsAroundARefusalSendsNothingMore(_ end: NeedEnd, duringDeposit: Bool) async throws {
        let form = try await OpenForm(taken: [""])
        defer { form.host.close() }
        let gate = ReadGate()
        defer { Task { await gate.release() } }
        if duringDeposit { await form.client.gateDepositReply(on: gate) }
        try form.send(name: nil)
        if duringDeposit {
            try #require(await WatchTestSupport.eventually { await gate.isWaiting })
        } else {
            try await form.waitFor(OpenForm.unnamed)
        }
        switch end {
        case .expired: form.clock.now = try #require(form.need.expiresAtMs)
        case .replaced: await form.client.serve(try Self.replySettingVault(Sample.replacement.result(), to: form.client.vault))
        }
        if duringDeposit { await gate.release() } else { try form.send(name: "openai-second") }
        try await form.host.wait { form.tally.changed == 1 }
        #expect(form.save.state == .closed)
        #expect(await form.client.deposits.count == 1)
        #expect(await form.authentication.calls == (end == .replaced && !duringDeposit ? 2 : 1))
        #expect(form.tally.saved == 0)
        #expect(form.tally.announced == (duringDeposit ? [] : [OpenForm.unnamed]))
    }

    @Test func theReplacementWatchRunsAgainAfterARefusal() async throws {
        let form = try await OpenForm(taken: [""])
        defer { form.host.close() }
        let expiry = try #require(form.need.expiresAtMs)
        // The watch wakes when the need expires, so one restarted here wakes every 300 ms.
        form.clock.now = expiry - 300
        try form.send(name: nil)
        try await form.waitFor(OpenForm.unnamed)
        #expect(form.tally.changed == 0)
        form.clock.now = expiry
        try await form.host.wait { form.tally.changed == 1 }
        #expect(form.save.state == .closed)
        #expect(await form.client.deposits.count == 1)
    }

    @Test func aRefusalInTheBackgroundWaitsForTheFormToReturn() async throws {
        let form = try await OpenForm(taken: ["Work"])
        defer { form.host.close() }
        let gate = ReadGate()
        await form.client.gateDepositReply(on: gate)
        defer { Task { await gate.release() } }
        try form.send(name: "Work")
        try #require(await WatchTestSupport.eventually { await gate.isWaiting })
        let scene = try #require(form.host.window.windowScene)
        NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        await gate.release()
        try await form.host.wait { CatalogKeyUIKitFixture.mountedControl("Name", in: form.page) != nil }
        #expect(form.tally.announced.isEmpty)
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        try await form.waitFor(OpenForm.unnamed)
        #expect(try (form.nameField.text ?? "").isEmpty && form.keyIsEmpty)
        #expect(form.tally.announced == [OpenForm.unnamed])
        #expect(await form.client.deposits.count == 1)
    }

    @Test func theCatalogFormStillEndsWhenAKeyExists() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let fixture = try await KeyUI.open()
        await fixture.client.refuseExistingKey()
        try await fixture.host { _, sheet, parent in
            let page = try await KeyUI.openChild(in: sheet, from: parent)
            let field = try KeyUI.field("API key", in: page)
            field.text = "Invented key"
            field.sendActions(for: .editingChanged)
            try KeyUI.control(OpenForm.saveTitle, in: page).sendActions(for: .touchUpInside)
            try await readTestProgress("The refusal did not appear") { KeyUI.text(in: page).contains("A key is already saved") }
            #expect(KeyUI.text(in: page).contains("Nothing was replaced. To change the existing key, use Studio (paired)."))
            #expect(KeyUI.mountedControl("Back to review", in: page) != nil)
            #expect(KeyUI.mountedControl("API key", in: page) == nil)
            #expect(KeyUI.mountedControl(OpenForm.saveTitle, in: page) == nil)
            #expect(await fixture.client.count(.deposit) == 1)
        }
    }

    enum OpenReplacement: CaseIterable { case newReference, missingVault, mismatchedVault }

    @Test(arguments: OpenReplacement.allCases)
    func aProjectedFlowOpensTheCatalogFormOnTheComputerThatListedIt(_ change: OpenReplacement) async throws {
        let client = try Computer(sample: .first)
        let other = try Computer(sample: .first, id: String(repeating: "bb", count: 32))
        let original = try await Self.summary(.first, client: client)
        let need = try Self.localNeed(try #require(original.keyNeeds.first), client: client)
        let localReply = try Self.replacingFirstNeed(in: Sample.first.result(), with: need, expiry: Int64.max)
        await client.serve(localReply)
        let flow = try await Self.summary(.first, client: client)
        let store = CatalogReviewStore()
        store.setLiveBindings(accountID: Self.accountID, computers: [.init(publicKey: client.id, client: client)])
        let model = FlowsModel(computers: [.init(id: other.id, name: "Office", client: other),
            .init(id: client.id, name: "Studio", client: client, keyBinding: store.binding(accountID: Self.accountID, computerKey: client.id))])
        let browser = FlowBrowserData(model: model, catalog: FlowCatalog(), zoneID: { nil }, agentName: { _ in "Cedar" },
                                      personaName: { $0 }, avatar: { _ in nil })
        let root = MenuScrollPage()
        let host = try Host(root)
        defer { host.close() }
        try await host.show()
        browser.open(.init(flow: flow, computerID: client.id, computerName: "Studio"), from: root)
        let detail = try #require(root.presentedViewController as? FlowSheet)
        try await host.wait { detail.transitionCoordinator == nil && detail.view.window != nil }
        let button = try #require(Self.buttons(in: [detail.view]).first { $0.accessibilityLabel == "Add key for OpenAI on Studio" })
        button.sendActions(for: .touchUpInside)
        try await host.wait {
            let navigation = detail.presentedViewController as? UINavigationController
            return navigation?.topViewController is CatalogKeyPage && navigation?.transitionCoordinator == nil
        }
        let navigation = try #require(detail.presentedViewController as? UINavigationController)
        let form = try #require(navigation.topViewController as? CatalogKeyPage)
        let save = try #require(form.flowSaveForTesting)
        #expect(save.route.computerID == client.id)
        #expect(save.need.connectRef == "00000000000000000000000000000001")
        #expect(save.need.vault == client.vault)
        #expect(host.labels.contains("Save on: Studio"))
        #expect(await other.calls.isEmpty)
        if change == .newReference { try host.capture("add-key-form-402x874-light") }

        let replacement: Data
        switch change {
        case .newReference:
            let replacementClient = try Computer(sample: .replacement)
            let updated = try await Self.summary(.replacement, client: replacementClient)
            let newNeed = try Self.localNeed(try #require(updated.keyNeeds.first), client: client)
            replacement = try Self.replacingFirstNeed(in: Sample.replacement.result(), with: newNeed, expiry: Int64.max)
        case .missingVault:
            replacement = try Self.replySettingVault(localReply, to: nil)
        case .mismatchedVault:
            replacement = try Self.replySettingVault(localReply, to: other.vault)
        }
        await client.serve(replacement)
        await save.checkForReplacement()
        try await host.wait { detail.presentedViewController == nil && host.labels.contains("This key request changed. Check the automation again.") }
        if change == .newReference {
            try await host.wait { host.labels.contains("Add key for OpenAI on Studio") }
            try host.capture("changed-402x874-light")
        } else {
            try await host.wait { host.labels.contains("OpenAI, on Studio") }
            #expect(Self.keyActions(in: [detail.view]).isEmpty)
        }
        #expect(save.state == .closed)
        #expect(await other.calls.isEmpty)
        #expect(await client.deposits.isEmpty)
    }

    @Test func captureTheDetailInLightDarkAndLargestText() async throws {
        guard TestRenders.isEnabled else { return }
        for (name, sample, mixed, style, category) in [
            ("one-need-light", Sample.first, false, UIUserInterfaceStyle.light, UIContentSizeCategory.large),
            ("one-need-dark", .first, false, .dark, .large),
            ("one-of-two-granted", .second, false, .light, .large),
            ("two-needs", .first, true, .light, .large),
            ("two-needs-largest", .first, true, .light, .accessibilityExtraExtraExtraLarge),
        ] {
            let client = try Computer(sample: sample)
            var reply = try sample.result()
            if mixed {
                var answer = try Self.object(reply)
                var rows = try #require(answer["flows"] as? [[String: Any]])
                let firstRow = try #require(rows.first)
                let firstNeed = try #require((firstRow["connect_needed"] as? [[String: Any]])?.first)
                let secondAnswer = try Self.object(Sample.second.result())
                let secondRow = try #require((secondAnswer["flows"] as? [[String: Any]])?.first)
                var secondNeed = try #require((secondRow["connect_needed"] as? [[String: Any]])?.first)
                secondNeed["install"] = firstNeed["install"]
                rows[0]["connect_needed"] = [firstNeed, secondNeed]
                answer["flows"] = rows
                reply = try JSONSerialization.data(withJSONObject: answer)
            }
            await client.serve(try Self.replySettingVault(reply, to: client.vault))
            let summary = try await Self.summary(sample, client: client)
            let route = Self.route(summary, client: client)
            let root = UIViewController()
            root.view.backgroundColor = PaperPalette.paper
            let host = try Host(root, style: style, category: category)
            defer { host.close() }
            try await host.show()
            let detail = Self.sheet(summary, route)
            PaperSheetStyle.apply(to: detail)
            root.present(detail, animated: false)
            try await host.wait {
                AgentDetailsTestPage.labels(in: detail.view).contains { $0.text == "No runs yet." }
                    && Self.buttons(in: [detail.view]).filter { $0.accessibilityLabel?.hasPrefix("Add key for ") == true }.count == summary.keyNeeds.count
            }
            if category.isAccessibilityCategory {
                let waiting = try #require(AgentDetailsTestPage.labels(in: detail.view).first { $0.text == "Waiting for key access" })
                let frame = waiting.convert(waiting.bounds, to: detail.scroll)
                detail.scroll.setContentOffset(CGPoint(x: 0, y: max(0, frame.minY)), animated: false)
                host.window.layoutIfNeeded()
            }
            try host.capture("detail-402x874-\(name)")
        }
    }

    @Test func captureTheFlowsFormRecheckingAndSaved() async throws {
        guard TestRenders.isEnabled else { return }
        let client = try Computer(sample: .first)
        let flow = try await Self.summary(.first, client: client)
        let need = try Self.localNeed(try #require(flow.keyNeeds.first), client: client)
        await client.serve(try Self.replacingFirstNeed(in: Sample.first.result(), with: need))
        let route = Self.route(flow, client: client)
        let gate = ReadGate()
        await client.gateOverview(on: gate)
        defer { Task { await gate.release() } }
        let sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x13, count: 32))
        let provider = try #require(await route.provider(need.provider))
        let save = FlowKeySave(route: route, need: need, provider: provider, originName: "Example flow",
            dependencies: .init(authenticator: Authentication(), loadKey: { sender }), now: { 20_000 }, changed: {}, saved: {})
        let form = CatalogKeyPage(flow: save)
        let nav = UINavigationController(rootViewController: form)
        nav.setNavigationBarHidden(true, animated: false)
        let host = try Host(nav)
        defer { host.close() }
        try await host.show()
        let task = try #require(save.save(.apiKey("Invented test key")))
        try await host.wait { host.labels.contains("Checking the automation…") }
        try host.capture("add-key-rechecking-402x874-light")
        await gate.release()
        await task.value
        try await host.wait { host.labels.contains("Back to automation") }
        #expect(host.labels.contains("Studio saved the key."))
        try host.capture("add-key-saved-402x874-light")

        for (name, style, category) in [
            ("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large),
            ("dark", .dark, .large),
            ("largest", .light, .accessibilityExtraExtraExtraLarge),
        ] {
            let form = try await OpenForm(taken: [""], style: style, category: category)
            defer { form.host.close() }
            try form.send(name: nil)
            try await form.waitFor(OpenForm.unnamed)
            if category.isAccessibilityCategory {
                try form.scrollToTop(of: "Name")
            }
            try form.host.capture("add-key-name-needed-402x874-\(name)")

            let lost = try await OpenForm(style: style, category: category)
            defer { lost.host.close() }
            try await lost.lose(.unconfirmed, name: nil)
            try #require(lost.text.contains(OpenForm.tryAgain))
            if category.isAccessibilityCategory { try lost.scrollToTop(of: "Couldn’t confirm the save") }
            try lost.host.capture("add-key-try-again-402x874-\(name)")
        }
    }
}

private extension FlowKeyNeededTests {
    static let accountID = "flow-key-account"

    static func object(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func summary(_ sample: Sample, client: Computer) async throws -> FlowSummary {
        if sample == .updateDetails { return try await client.flowDetails(flowID: Computer.flowID).flow }
        return try #require(try await client.flowOverview(.init(agentID: "agent_0123456789abcdef")).flows.first)
    }

    static func route(_ flow: FlowSummary, client: Computer, computer: String = "Studio", store: CatalogReviewStore? = nil) -> FlowKeyRoute {
        let store = store ?? CatalogReviewStore()
        store.setLiveBindings(accountID: accountID, computers: [.init(publicKey: client.id, client: client)])
        return FlowKeyRoute(flowID: flow.flowId, computerID: client.id, computerName: computer,
            client: client, projectedQuery: flow.projected == true ? .init() : nil,
            binding: store.binding(accountID: accountID, computerKey: client.id))
    }

    /// The same flow's route as one computer or account would open it now.
    static func boundRoute(like route: FlowKeyRoute, client: Computer, store: CatalogReviewStore,
                           account: String = accountID) -> FlowKeyRoute {
        FlowKeyRoute(flowID: route.flowID, computerID: client.id, computerName: route.computerName, client: client,
                     projectedQuery: route.projectedQuery, binding: store.binding(accountID: account, computerKey: client.id))
    }

    static func liveSaveRoute(_ client: Computer) async throws -> (
        route: FlowKeyRoute, store: CatalogReviewStore, need: FlowKeyNeed, provider: CatalogSignIns.Provider
    ) {
        let flow = try await summary(.first, client: client)
        let need = try localNeed(try #require(flow.keyNeeds.first), client: client)
        await client.serve(try replacingFirstNeed(in: Sample.first.result(), with: need))
        let store = CatalogReviewStore()
        let route = Self.route(flow, client: client, store: store)
        return (route, store, need, try #require(await route.provider(need.provider)))
    }

    static func sheet(_ flow: FlowSummary, _ route: FlowKeyRoute) -> FlowSheet {
        let detail = FlowSheet(flow: flow, audience: "Cedar", computerName: route.displayName, showsComputer: false,
            ownerName: "Cedar", showsClose: true, loadDetails: { FlowDetails(flow: flow) }, uninstall: nil)
        detail.keyRoute = route
        return detail
    }

    static func buttons(in views: [UIView]) -> [UIButton] {
        views.flatMap { view in
            (view as? UIButton).map { [$0] } ?? buttons(in: view.subviews)
        }
    }

    static func detailViews(_ flow: FlowSummary, _ route: FlowKeyRoute) -> [UIView] {
        sheet(flow, route).render(width: 362, category: .large).map { $0.make() }
    }

    static func keyActions(in views: [UIView]) -> [UIButton] {
        buttons(in: views).filter { $0.accessibilityLabel?.hasPrefix("Add key for ") == true }
    }

    static func replySettingVault(_ data: Data, to vault: Any?) throws -> Data {
        func setVault(in row: inout [String: Any]) {
            if var needs = row["connect_needed"] as? [[String: Any]] {
                for i in needs.indices { needs[i]["vault"] = vault }
                row["connect_needed"] = needs
            }
            if var update = row["update_pending"] as? [String: Any] {
                setVault(in: &update)
                row["update_pending"] = update
            }
        }

        var reply = try object(data)
        if var flows = reply["flows"] as? [[String: Any]] {
            for i in flows.indices { setVault(in: &flows[i]) }
            reply["flows"] = flows
        } else {
            setVault(in: &reply)
        }
        return try JSONSerialization.data(withJSONObject: reply)
    }

    static func localNeed(_ need: FlowKeyNeed, client: Computer) throws -> FlowKeyNeed {
        let data = try JSONSerialization.data(withJSONObject: wireNeed(need, vault: client.vault))
        return try JSONDecoder().decode(FlowKeyNeed.self, from: data)
    }

    static func wireNeed(_ need: FlowKeyNeed, vault: String? = nil, expiry: Int64? = nil) -> [String: Any] {
        var wire: [String: Any] = ["provider": need.provider, "name": need.name, "connect_ref": need.connectRef,
            "install": ["flow_install_id": need.install.id, "flow_version": need.install.version, "flow_code_hash": need.install.codeHash]]
        wire["vault"] = vault ?? need.vault
        wire["expires_at_ms"] = expiry ?? need.expiresAtMs
        return wire
    }

    static func replacingFirstNeed(in data: Data, with need: FlowKeyNeed, expiry: Int64? = nil, vault: String? = nil,
                                   preserveInstall: Bool = false) throws -> Data {
        var answer = try object(data)
        var rows = try #require(answer["flows"] as? [[String: Any]])
        var needs = try #require(rows.first?["connect_needed"] as? [[String: Any]])
        var wire = wireNeed(need, vault: vault, expiry: expiry)
        if preserveInstall { wire["install"] = needs.first?["install"] }
        needs[0] = wire
        rows[0]["connect_needed"] = needs
        answer["flows"] = rows
        return try JSONSerialization.data(withJSONObject: answer)
    }

    @MainActor final class Host {
        let window: UIWindow
        private let root: UIViewController
        private weak var previous: UIWindow?

        init(_ root: UIViewController, style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large) throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            self.root = root
            previous = scene.keyWindow
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
        }

        func show() async throws { try await AppearanceProbe().show(root, in: window) }
        func close() { window.isHidden = true; previous?.makeKey() }

        var labels: [String] { UIKitComparison.accessibility(in: window).compactMap(\.label) }

        func wait(_ condition: () -> Bool) async throws {
            try #require(await WatchTestSupport.eventually {
                self.window.layoutIfNeeded()
                return condition()
            }, "Expected a page state; VoiceOver reads: \(labels)")
        }

        func capture(_ name: String) throws {
            guard let folder = try TestRenders.folder("phone") else { return }
            try #require(window.bounds.size == CGSize(width: 402, height: 874))
            let capture = try UIKitComparison.capture(window)
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: name)
            try capture.writeAccessibility(to: folder, named: name)
        }
    }

    final class Clock: Sendable {
        private let milliseconds = Mutex<Int64>(20_000)
        var now: Int64 {
            get { milliseconds.withLock { $0 } }
            set { milliseconds.withLock { $0 = newValue } }
        }
    }

    @MainActor final class Tally {
        var changed = 0
        var saved = 0
        var announced: [String] = []
    }

    /// The automation's real form on a computer that already holds keys with the
    /// `taken` names. An empty name is the provider's default key.
    @MainActor final class OpenForm {
        typealias KeyUI = CatalogKeyUIKitFixture
        static let saveTitle = "Verify it’s you to save"
        static let unnamed = "Another OpenAI key is already saved. Give this one a name."
        static let tryAgain = "Studio may already have the key. Try again sends the same key and won’t add a second one."
        static func taken(_ name: String) -> String { "A key named \(name) already exists. Choose another name." }

        let client: Computer
        let need: FlowKeyNeed
        let route: FlowKeyRoute
        private(set) var save: FlowKeySave
        private(set) var page: CatalogKeyPage
        let host: Host
        let authentication: Authentication
        let clock: Clock
        let tally: Tally
        let store: CatalogReviewStore
        private let navigation: UINavigationController
        private let openSave: () -> FlowKeySave

        init(taken: Set<String> = [], style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large) async throws {
            let client = try Computer(sample: .first)
            let live = try await FlowKeyNeededTests.liveSaveRoute(client)
            await client.refuseNames(taken)
            let authentication = Authentication()
            let clock = Clock()
            let tally = Tally()
            let sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x13, count: 32))
            let openSave = {
                FlowKeySave(route: live.route, need: live.need, provider: live.provider, originName: "Example flow",
                    dependencies: .init(authenticator: authentication, loadKey: { sender }), now: { clock.now },
                    changed: { tally.changed += 1 }, saved: { tally.saved += 1 })
            }
            let save = openSave()
            let page = CatalogKeyPage(flow: save, ownerCheck: { .faceID })
            page.announce = { tally.announced.append($0) }
            let navigation = UINavigationController(rootViewController: page)
            navigation.setNavigationBarHidden(true, animated: false)
            self.client = client
            self.authentication = authentication
            self.clock = clock
            self.tally = tally
            need = live.need
            route = live.route
            store = live.store
            self.navigation = navigation
            self.openSave = openSave
            self.save = save
            self.page = page
            host = try Host(navigation, style: style, category: category)
            try await host.show()
        }

        /// Leaves the form and opens it again for the same need.
        func reopen() async throws {
            page.hide()
            save = openSave()
            page = CatalogKeyPage(flow: save, ownerCheck: { .faceID })
            page.announce = { [tally] in tally.announced.append($0) }
            navigation.setViewControllers([page], animated: false)
            try await host.wait { page.view.window != nil && !KeyUI.text(in: page).isEmpty }
        }

        /// The sealed request still waiting for a definite answer.
        var kept: FlowKeyDeposit? { FlowKeyDeposits.current(on: route)?.deposit(for: need, at: clock.now) }

        func shows(_ title: String) -> Bool { KeyUI.mountedControl(title, in: page) != nil }
        func press(_ title: String) throws { try KeyUI.control(title, in: page).sendActions(for: .touchUpInside) }

        /// Saves a key whose answer doesn't arrive.
        func lose(_ fault: DepositFault, name: String?) async throws {
            await client.failDeposits(with: fault)
            try send(name: name)
            try await waitFor("Couldn’t confirm the save")
        }

        func checkWithoutAnAnswer() async throws {
            await client.answerLookup(with: .silent)
            try press("Check status")
            try await host.wait { shows("Try again") }
        }

        func scrollToTop(of title: String) throws {
            let views = KeyUI.descendants(page.view)
            let scroll = try #require(views.compactMap { $0 as? UIScrollView }.first)
            let caption = try #require(views.first { ($0 as? UILabel)?.text == title })
            let end = scroll.contentSize.height - scroll.bounds.height
            let top = caption.convert(caption.bounds, to: scroll).minY
            scroll.setContentOffset(CGPoint(x: 0, y: max(0, min(top, end))), animated: false)
            host.window.layoutIfNeeded()
        }

        var text: [String] { KeyUI.text(in: page) }
        var canSave: Bool { get throws { try KeyUI.control(Self.saveTitle, in: page).isEnabled } }
        var keyIsEmpty: Bool { get throws { try (KeyUI.field("API key", in: page).text ?? "").isEmpty } }
        var nameField: CatalogKeyTextField {
            get throws {
                try KeyUI.field(KeyUI.mountedControl("Name", in: page) == nil ? "Label (optional)" : "Name", in: page)
            }
        }

        func fill(_ title: String, with text: String) throws {
            let field = try KeyUI.field(title, in: page)
            field.text = text
            field.sendActions(for: .editingChanged)
        }

        func send(name: String?) throws {
            try fill("API key", with: "Invented test key")
            if let name {
                let field = try nameField
                field.text = name
                field.sendActions(for: .editingChanged)
            }
            try KeyUI.control(Self.saveTitle, in: page).sendActions(for: .touchUpInside)
        }

        func waitFor(_ line: String) async throws { try await host.wait { text.contains(line) } }
    }

    actor Authentication: OperatorAuthenticating {
        private(set) var calls = 0

        func authenticate(action: OperatorAction) async throws {
            guard case .saveCatalogKey = action else { throw Fault.unexpected }
            calls += 1
        }
    }

    enum Fault: Error { case unexpected }

    actor ReadGate {
        private var released = false
        private var waiting: CheckedContinuation<Void, Never>?
        var isWaiting: Bool { waiting != nil }

        func wait() async {
            guard !released else { return }
            await withCheckedContinuation { waiting = $0 }
        }

        func release() {
            released = true
            waiting?.resume()
            waiting = nil
        }
    }

    actor Computer: ManagementClient {
        static let flowID = "example--flow-watch_fa0c99df808d3088"
        nonisolated let id: String
        nonisolated var computerID: String? { id }
        nonisolated let vault: String
        private let sample: Sample
        private var reply: Data
        private var overviewGate: ReadGate?
        private var overviewWillFail = false
        private var depositGate: (gate: ReadGate, afterFirstCheck: Bool)?
        private var depositReplyGate: ReadGate?
        private var providerConnected = false
        private(set) var calls: [String] = []
        private(set) var deposits: [Deposit] = []
        private(set) var depositIDs: [String] = []
        private(set) var requests: [[String: String]] = []
        private(set) var dispatchChecks: [Bool] = []
        private var takenNames: Set<String> = []
        private var depositFault: DepositFault?
        private var refusalCode: String?
        private var lookup = LookupAnswer.exists
        private var depositKeyByte = "03"
        private static let receipt = Data(#"{"id":"vault/receipt","incarnation":"00000000000000000000000000000001"}"#.utf8)

        struct Deposit: Equatable, Sendable {
            let member: String
            let ref: String
            let provider: String
            let label: String?
        }

        init(sample: Sample, id: String = String(repeating: "aa", count: 32)) throws {
            self.id = id
            vault = try #require(SecretVaultMembers.memberID(computerID: id))
            self.sample = sample
            reply = try sample.result()
        }

        func serve(_ reply: Data) { self.reply = reply }
        func gateOverview(on gate: ReadGate) { overviewGate = gate }
        func failNextOverview() { overviewWillFail = true }
        func gateDeposit(on gate: ReadGate, afterFirstCheck: Bool) { depositGate = (gate, afterFirstCheck) }
        func gateDepositReply(on gate: ReadGate) { depositReplyGate = gate }
        func setProviderConnected() { providerConnected = true }
        func refuseNames(_ names: Set<String>) { takenNames = names }
        func failDeposits(with fault: DepositFault?) { depositFault = fault }
        func refuseDeposits(withCode code: String) { refusalCode = code }
        func answerLookup(with answer: LookupAnswer) { lookup = answer }
        func changeDepositKey() { depositKeyByte = "05" }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            calls.append(method)
            switch method {
            case FedOperation.flowOverview.rawValue where sample != .updateDetails:
                let gate = overviewGate
                overviewGate = nil
                await gate?.wait()
                if overviewWillFail {
                    overviewWillFail = false
                    throw URLError(.timedOut)
                }
                return reply
            case FedOperation.flowDetails.rawValue where sample == .updateDetails:
                #expect(params["flow_id"] as? String == Self.flowID)
                return reply
            case FedOperation.connectDescribe.rawValue:
                #expect(params["providers"] as? [String] == ["openai"])
                return try JSONSerialization.data(withJSONObject: ["providers": ["openai": [
                    "display_name": "OpenAI", "mode": "key", "connected": providerConnected,
                ]]])
            case FedOperation.secretDepositKeys.rawValue:
                let key = ["state": "current", "key_id": "0123456789abcdef", "pub": String(repeating: depositKeyByte, count: 32)]
                return try JSONSerialization.data(withJSONObject: ["member_id": vault, "keys": [key]])
            default: throw Fault.unexpected
            }
        }

        func callTracked(method: String, params: [String: any Sendable],
                         dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
            guard method == FedOperation.keyDeposit.rawValue else { throw Fault.unexpected }
            if let queued = depositGate {
                depositGate = nil
                if queued.afterFirstCheck { try checkDispatch(dispatchAllowed) }
                await queued.gate.wait()
            }
            try checkDispatch(dispatchAllowed)
            calls.append(method)
            deposits.append(.init(member: try #require(params["member_id"] as? String), ref: try #require(params["connect_ref"] as? String),
                                  provider: try #require(params["provider"] as? String), label: params["label"] as? String))
            depositIDs.append(try #require(params["deposit_id"] as? String))
            requests.append(try #require(params as? [String: String]))
            if let gate = depositReplyGate {
                depositReplyGate = nil
                await gate.wait()
                #expect(!Task.isCancelled)
            }
            if takenNames.contains(params["label"] as? String ?? "") {
                throw ManagementCallError(message: "Invented refusal", code: "exists")
            }
            if let refusalCode { throw ManagementCallError(message: "Invented refusal", code: refusalCode) }
            switch depositFault {
            case .notSent: throw FedFailure.mutationNotSent(code: "not_sent")
            case .unconfirmed: return ManagementTrackedReply(body: Data("{}".utf8), effect: nil)
            case .lostReply: throw ManagementTrackedCallError(effect: "invented-effect", underlying: FedFailure.disconnected)
            case nil: break
            }
            return ManagementTrackedReply(body: Self.receipt, effect: nil)
        }

        func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
            #expect(effect == "invented-effect" && method == FedOperation.keyDeposit.rawValue)
            switch lookup {
            case .exists: throw ManagementCallError(message: "Invented refusal", code: "exists")
            case .saved: return Self.receipt
            case .notSent: throw FedFailure.mutationNotSent(code: "not_sent")
            case .silent: throw FedFailure.disconnected
            }
        }

        private func checkDispatch(_ dispatchAllowed: (@Sendable () -> Bool)?) throws {
            let allowed = dispatchAllowed?() == true
            dispatchChecks.append(allowed)
            guard allowed else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        }
    }
}
