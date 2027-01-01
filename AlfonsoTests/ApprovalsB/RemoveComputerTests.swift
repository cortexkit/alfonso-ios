import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct RemoveComputerTests: AsyncPredicateTestWaits {
    private typealias Samples = RemoveComputerSamples

    @Test func theButtonRequiresTheHeaderAndTheKeyAndDoesNotExistInDemoOrWithoutAnAccount() async throws {
        let row = try Samples.row("device feature on")
        try await withTemporaryFolder { folder in
            try await withOwnStoresInUse {
                AppStores.use(AppStores(temporaryFolder: folder))
                let run = try Run(ask: row, device: Samples.laptop)
                let client = run.client
                let token = row.request.token
                let model = ComputersModel()
                model.update([.init(key: Samples.laptop, name: Samples.name, state: .answering, agentCount: 0)])
                @MainActor func environment(_ pages: AppPages) -> AppEnvironment {
                    AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "fixture",
                        enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                        pairingStateStore: InMemoryPairingStateStore(paired: true), pages: pages)
                }
                let live = environment(.all)
                let demo = environment(.served(by: []))
                let english = try #require(RemoveComputerOffer.word(.button))
                @MainActor func hasButton(_ environment: AppEnvironment, _ client: AccountClient) -> Bool {
                    let page = ComputerScreen(computerKey: Samples.laptop, model: model, attention: AttentionModel(),
                        canRemove: { true }, canRemoveFromAccount: { RemoveComputerOffer.allowed(in: environment, client: client) },
                        openRemoval: { _, _ in })
                    let view = MenuBox.column(page.render(width: 350, category: .large), gap: 16, width: 350).make()
                    return views(view).contains { $0.accessibilityLabel == english.text && $0.accessibilityTraits.contains(.button) }
                }
                live.deviceApprovals.model.actionKey = .ready(phoneKeyID: Samples.keyID)
                #expect(!hasButton(live, client))
                run.script(row)
                _ = try await DeviceApprovalCalls(transport: client, bearer: { token }).pendingEnrollments()
                #expect(hasButton(live, client))
                let record = try Samples.row("device record feature off")
                run.script(record)
                _ = try await client.deviceRecord(bearer: token)
                #expect(hasButton(live, client), "a different route without the feature doesn't erase the approvals answer")
                #expect(!hasButton(demo, client))
                var signedOut = client
                signedOut.installedDeviceBearer = { nil }
                #expect(!hasButton(live, signedOut))
                live.deviceApprovals.model.actionKey = .setupNeeded
                #expect(hasButton(live, client), "a phone that never approved anything makes its key with the removal")
                let offers = client.removalOfferStores.accountRemovalOffers
                #expect(!offers.offered(in: client.removalScope, canApprove: false, isDemo: false), "the account has another key for it")
                live.deviceApprovals.model.actionKey = .ready(phoneKeyID: Samples.keyID)
                var missing = row.reply
                missing.headers.removeValue(forKey: "ck-account-features")
                run.script(row, reply: missing)
                _ = try await DeviceApprovalCalls(transport: client, bearer: { token }).pendingEnrollments()
                #expect(!hasButton(live, client))
                run.script(row)
                _ = try await DeviceApprovalCalls(transport: client, bearer: { token }).pendingEnrollments()
                try #require(hasButton(live, client))
                client.deletionGate.finishSigningOut()
                #expect(!hasButton(live, client), "a new sign-in needs its own feature answer")
            }
        }
    }

    private func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }

    /// The only computer of the account is lost, and this phone never paired it. Nothing can confirm a pairing with it, but the
    /// way to its removal has to be there.
    @Test(arguments: [true, false]) func aLoneComputerThatThisPhoneNeverPairedCanStillBeRemoved(_ offered: Bool) async throws {
        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore())
        let lone = PairingLaunchFixture.remoteTarget().registryRow
        let computers = PairingComputerList.Fixture(account: AddComputerModel { [lone] },
                                                    remotePairing: PairingLaunchFixture.computers(.computers).remotePairing)
        var removed: [String] = []
        let page = PairComputerController(model: PairingLaunchFixture.flow(.pairComputer, environment: environment), environment: environment,
            fixtureComputers: computers, removeComputer: { target, _ in removed.append(target.id) }, canRemove: { offered })
        let navigation = UINavigationController(rootViewController: page)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, make: { navigation }) { _, _ in
            @MainActor func button(_ prefix: String) -> UIControl? {
                navigation.view.layoutIfNeeded()
                return views(navigation.view).compactMap { $0 as? UIControl }.first { $0.accessibilityLabel?.hasPrefix(prefix) == true }
            }
            try #require(await eventually { views(page.view).contains { $0.accessibilityLabel?.hasPrefix(lone.name) == true } })
            guard offered else {
                #expect(button(lone.name) == nil)
                return
            }
            try #require(button(lone.name)).sendActions(for: .touchUpInside)
            try #require(await eventually { navigation.topViewController is RemotePairingInstructions })
            let link = try #require(RemoveComputerOffer.word(.unpairedLink)).text
            try #require(await eventually { button(link) != nil })
            #expect(try WindowAccessibilityTree.elements(in: #require(navigation.view.window)).contains { $0.accessibilityLabel == link }, "VoiceOver can't reach it")
            #expect(button(String(localized: "Continue")) == nil)
            try #require(button(link)).sendActions(for: .touchUpInside)
            #expect(removed == [lone.x25519PubkeyHex])
        }
    }

    @Test(arguments: ["phone (off): challenge", "phone (enforced): challenge", "phone: desktop app challenge"])
    func recordedRemovalsUseThePhoneTokenAndExactlyOneRealSignature(_ name: String) async throws {
        let ask = try Samples.row(name)
        let app = name == "phone: desktop app challenge"
        let send = try Samples.row(app ? "phone: desktop app removal" : name.replacingOccurrences(of: "challenge", with: "decide"))
        let run = try Run(ask: ask)
        run.script(ask, send)
        run.visit.start()
        try #require(await eventually { run.visit.turn.page.button?.works == true })
        run.visit.press()
        try #require(await eventually { run.cleaned.count == 1 })
        let target = try ask.target()
        #expect(run.cleaned == [target])
        #expect(run.log.prompts.count == 1 && run.log.actionSignatures == 1)
        #expect(run.visit.turn.removed?.first?.id == target)
        let sent = EnrollFlowStub.sent(run.host)
        #expect(sent.map(\.path) == [ask.request.path, send.request.path])
        #expect(sent.map(\.authorization) == [ask.request.headers["Authorization"], send.request.headers["Authorization"]])
        #expect(sent.first?.body == ask.request.body.map { Data($0.utf8) })
        let proof = try #require(sent.last?.body)
        let object = try JSONDecoder().decode([String: String].self, from: proof)
        let challenge = try JSONDecoder().decode([String: String].self, from: Data(ask.reply.body.utf8))
        #expect(Set(object.keys) == ["challenge_id", "signature"])
        #expect(object["challenge_id"] == challenge["challenge_id"])
        try DeviceApprovalVerifier.verifyP256(signatureHex: try #require(object["signature"]),
            transcript: Data(try #require(challenge["transcript"]).utf8), publicKeyHex: run.signer.publicKeyHex)
    }

    @Test(arguments: ["phone: another phone not allowed", "phone: current phone refused",
                      "phone: target already gone", "phone: eleventh hour challenge", "device feature off"])
    func recordedRefusalsNeverSignOrUnpair(_ name: String) async throws {
        let row = try Samples.row(name)
        let run = try Run(ask: row)
        run.script(row)
        run.visit.start()
        try #require(await eventually { run.visit.turn.page.button == nil })
        #expect(run.cleaned.isEmpty && run.log.prompts.isEmpty)
        let sent = EnrollFlowStub.sent(run.host)
        #expect(sent.map(\.path) == [row.request.path])
        #expect(sent.first?.authorization == row.request.headers["Authorization"])
        #expect(sent.first?.body == row.request.body.map { Data($0.utf8) })
        #expect(run.visit.turn.removed == nil)
    }

    @Test func aChallengeForAnotherAccountActorKeyOrTargetOrForThisPhoneRefusesBeforeThePrompt() async throws {
        let ask = try Samples.row("phone (off): challenge")
        let run = try Run(ask: ask)
        let target = try ask.target()
        let challenge = try RemovalChallenge(json: Data(ask.reply.body.utf8))
        #expect(challenge.target.deviceID.rawValue == target)
        let notTarget = Samples.app
        let wrongAccount = "01K00000000000000000000D02"
        let others: [(DeviceApprovalCenter, String, String)] = [
            (try run.center(account: wrongAccount), wrongAccount, target),
            (try run.center(actor: notTarget), Samples.account, target),
            (try run.center(keyID: "01R0JWVT40DTP6SJBWNM2CKZVK"), Samples.account, target),
            (run.center, Samples.account, notTarget),
        ]
        for (center, account, target) in others {
            #expect(await center.signRemoval(ask.reply.body, target: target, name: Samples.name, account: account) == .refused)
        }
        // The challenge for adding a computer is compared in the same way.
        let (device, key) = (challenge.actor.deviceID, challenge.actor.keyID)
        #expect(await run.center.isThisPhone(device: device, key: key))
        for (center, _, _) in others[1...2] { #expect(await !center.isThisPhone(device: device, key: key)) }
        let own = try Samples.row("last approver: phone self challenge").reply.body
        let checked = try RemovalChallenge(json: Data(own.utf8))
        #expect(checked.actor.deviceID == checked.target.deviceID)
        #expect(await run.center.signRemoval(own, target: Samples.actor, name: Samples.name, account: Samples.account) == .refused)
        #expect(run.log.prompts.isEmpty)
    }

    /// Somebody's computer is stolen in the first week, and their phone has never approved anything.
    @Test func aPhoneWithoutAKeyMakesItAndSignsInOneCheck() async throws {
        let challenge = try Samples.row("phone (off): challenge").reply, receipt = try Samples.row("phone (off): decide").reply
        var checks: [DeviceApprovalCheck] = [], keyed: [RemovalRules.Keyed] = [.stopped, .made, .made], signed: [DeviceApprovalCheck?] = []
        var signatures: [RemovalRules.Signed] = [.stopped, .body(body: "the proof")], asked = 0
        let visit = try RemoveComputerVisit(target: .init(id: Samples.laptop, name: Samples.name), languages: ["en"], work: .init(hasKey: false,
            request: { kind, _ in
                guard kind == .ask else { return receipt.came }
                asked += 1
                return challenge.came
            }, check: { _ in
                checks.append(.once(reason: "test"))
                return checks.last
            }, makeKey: { _, again in
                #expect(!again)
                return keyed.removeFirst()
            }, sign: { _, _, check in
                signed.append(check)
                return signatures.removeFirst()
            }, removed: { _ in [] }))
        visit.start()
        #expect(asked == 0 && visit.turn.page.button?.works == true)
        visit.press()
        try #require(await eventually { keyed.count == 2 && !visit.isBusy })
        #expect(asked == 0 && visit.turn.page.button?.works == true)
        visit.press()
        try #require(await eventually { signed.count == 1 && !visit.isBusy })
        #expect(asked == 1 && checks.count == 2 && signed[0] === checks[1])
        // The check was for that press. The next one asks the person anew.
        visit.press()
        try #require(await eventually { signed.count == 2 && !visit.isBusy })
        #expect(signed[1] == nil && checks.count == 2)
        #expect(visit.turn.removed != nil, "the account's receipt counts")
        visit.close()
    }

    /// The phone has its key, and the account has lost it.
    @Test func aKeyThatTheAccountDoesNotKnowIsRegisteredWithTheNextPress() async throws {
        let challenge = try Samples.row("phone (off): challenge").reply.came, receipt = try Samples.row("phone (off): decide").reply.came
        var answers = [try Samples.row("phone: no registered action key").reply.came, challenge]
        var again: [Bool] = [], signed = 0
        let visit = try RemoveComputerVisit(target: .init(id: Samples.laptop, name: Samples.name), languages: ["en"], work: .init(
            request: { kind, _ in kind == .ask ? answers.removeFirst() : receipt }, check: { _ in .once(reason: "test") }, makeKey: { _, renews in
                again.append(renews)
                return .made
            }, sign: { _, _, _ in
                signed += 1
                return .body(body: "the proof")
            }, removed: { _ in [] }))
        visit.start()
        try #require(await eventually { answers.count == 1 && !visit.isBusy })
        #expect(again.isEmpty && visit.turn.page.button?.works == true)
        visit.press()
        try #require(await eventually { signed == 1 && !visit.isBusy })
        #expect(again == [true] && answers.isEmpty)
        #expect(visit.turn.removed != nil, "one press removes the computer, and the account's receipt counts")
        visit.close()
    }

    @Test func aKeyThatThePhoneHasByNowIsTheOne() async throws {
        let run = try Run(ask: Samples.row("phone (off): challenge"))
        #expect(await run.center.keyForRemoval(check: .once(reason: "test")) == .made)
        #expect(run.log.prompts.isEmpty)
    }

    @Test func renewedQuestionWithDifferentEntriesMustBeReadBeforeAnythingIsSigned() async throws {
        let ask = try Samples.row("phone (off): challenge")
        let run = try Run(ask: ask)
        var changed = ask.reply
        changed.headers["ck-removal-entries"] = "rendezvous:\(try ask.target())"
        run.script(ask)
        run.script(ask, reply: changed)
        run.visit.start()
        try #require(await eventually { run.visit.turn.page.button?.works == true })
        run.now = 300_000
        run.visit.press()
        try #require(await eventually { !run.visit.isBusy })
        #expect(EnrollFlowStub.sent(run.host).count == 2)
        #expect(run.log.prompts.isEmpty)
        #expect(run.visit.turn.page.button?.works == true)
        let says = PermissionSays(now: Date())
        #expect(run.visit.turn.page.lines.map { says($0).text } == ["Something changed on your account. Read it again."])
    }

    @Test(arguments: [false, true])
    func lostAnswerRepeatsTheSameBytesAndOnlyAConfirmedEndUnpairs(refusedAfterLoss: Bool) async throws {
        let ask = try Samples.row("phone (off): challenge")
        let send = try Samples.row("phone (off): decide")
        let run = try Run(ask: ask)
        run.script(ask)
        EnrollFlowStub.failNextCall(run.host, path: send.request.path, with: .networkConnectionLost)
        if refusedAfterLoss { run.script(send, reply: .init(status: 401, headers: [:], body: #"{"error":"auth_failed"}"#)) }
        else { run.script(send) }
        run.visit.start()
        try #require(await eventually { run.visit.turn.page.button?.works == true })
        run.visit.press()
        try #require(await eventually { !run.visit.isBusy })
        let posted = EnrollFlowStub.sent(run.host).filter { $0.path == send.request.path }
        try #require(posted.count == 2)
        #expect(posted[0].body != nil && posted[0].body == posted[1].body)
        #expect(run.log.actionSignatures == 1)
        if refusedAfterLoss {
            #expect(run.visit.turn.removed == nil && run.cleaned.isEmpty)
            #expect(PermissionSays(now: Date())(run.visit.turn.page.title).text.contains("isn’t known"))
        } else {
            try #require(await eventually { run.cleaned.count == 1 })
            #expect(run.cleaned == [Samples.laptop])
        }
    }

    @Test func initialQuestionClosesAndItsLateAnswerCannotReachAReopenedQuestion() async throws {
        let answer = Hold<RemovalRules.Came>()
        let freshAnswer = Hold<RemovalRules.Came>()
        func question(_ answer: Hold<RemovalRules.Came>) throws -> RemoveComputerVisit {
            try RemoveComputerVisit(target: .init(id: Samples.laptop, name: Samples.name),
                work: .init(request: { _, _ in await answer.wait() }, check: { _ in nil }, makeKey: { _, _ in .unreached }, sign: { _, _, _ in
                Issue.record("a closed question was signed"); return .refused
            }, removed: { _ in Issue.record("a closed question changed local pairings"); return [] }))
        }
        let visit = try question(answer)
        let sheet = RemoveComputerSheet(visit: visit)
        let first = visit.turn
        visit.start()
        try #require(await eventually { answer.waiting })
        #expect(sheet.canDismiss && !sheet.isModalInPresentation)
        sheet.dismissedInteractively()
        let reopened = try question(freshAnswer)
        let next = reopened.turn
        #expect(first.step == next.step, "both handles start numbering at one")
        reopened.start()
        try #require(await eventually { freshAnswer.waiting })
        let reply = try Samples.row("phone (off): challenge").reply.came
        answer.finish(reply)
        try #require(await eventually { answer.returned })
        #expect(visit.turn == first)
        #expect(reopened.turn == next)
        freshAnswer.finish(reply)
        try #require(await eventually { reopened.turn.page.button?.works == true })
    }

    @Test func checkSendAndAgreedRenewalCannotBeDismissed() async throws {
        let reply = try Samples.row("phone (off): challenge").reply.came
        let send = try Samples.row("phone (off): decide").reply.came
        let renewed = Hold<RemovalRules.Came>(), checking = Hold<RemovalRules.Signed>(), sending = Hold<RemovalRules.Came>()
        var asks = 0
        var now: Int64 = 0
        let visit = try RemoveComputerVisit(target: .init(id: Samples.laptop, name: Samples.name),
            work: .init(now: { now }, request: { operation, _ in
                switch operation {
                case .ask:
                    asks += 1
                    return asks == 1 ? reply : await renewed.wait()
                case .send: return await sending.wait()
                }
            }, check: { _ in nil }, makeKey: { _, _ in .unreached }, sign: { _, _, _ in await checking.wait() }, removed: { _ in [] }))
        let sheet = RemoveComputerSheet(visit: visit)
        visit.start()
        try #require(await eventually { visit.turn.page.button?.works == true })
        now = 300_000
        visit.press()
        try #require(await eventually { renewed.waiting })
        #expect(sheet.isModalInPresentation && !sheet.accessibilityPerformEscape() && !visit.close())
        renewed.finish(reply)
        try #require(await eventually { checking.waiting })
        #expect(sheet.isModalInPresentation && !sheet.accessibilityPerformEscape() && !visit.close())
        checking.finish(.body(body: "the signed bytes"))
        try #require(await eventually { sending.waiting })
        #expect(sheet.isModalInPresentation && !sheet.accessibilityPerformEscape() && !visit.close())
        sending.finish(send)
        try #require(await eventually { visit.turn.removed != nil })
        #expect(!sheet.isModalInPresentation && sheet.canDismiss)
    }

    @Test func aSignatureAfterExpiryIsNeverSentAndDoesNotPromptAgainByItself() async throws {
        let ask = try Samples.row("phone (off): challenge").reply.came
        let late = Hold<RemovalRules.Signed>()
        var clock: Int64 = 0
        var asks = 0
        var prompts = 0
        let visit = try RemoveComputerVisit(target: .init(id: Samples.laptop, name: Samples.name), languages: ["en"],
            work: .init(now: { clock }, request: { operation, _ in
                guard operation == .ask else { Issue.record("a late signature reached the service"); return .lost }
                asks += 1
                return ask
            }, check: { _ in nil }, makeKey: { _, _ in .unreached }, sign: { _, _, _ in prompts += 1; return await late.wait() }, removed: { _ in [] }))
        visit.start()
        try #require(await eventually { visit.turn.page.button?.works == true })
        visit.press()
        try #require(await eventually { late.waiting })
        clock = 300_000
        late.finish(.body(body: "not for sending"))
        try #require(await eventually { asks == 2 && visit.turn.page.button?.works == true })
        #expect(prompts == 1)
        let says = PermissionSays(now: Date())
        #expect(visit.turn.page.lines.map { says($0).text }
                == ["That took too long, so nothing was removed. You can still do it."])
    }

    @Test func anUnmatchedSuccessCannotUnpairAndALateLossDoesNotGoOutAgain() async throws {
        let ask = try Samples.row("phone (off): challenge").reply.came
        let send = try Samples.row("phone (off): decide").reply
        var mismatched = send
        mismatched.body = send.body.replacingOccurrences(of: #""scope":"account""#, with: #""scope":"entry""#)
        try #require(mismatched.body != send.body)
        for late in [false, true] {
            var clock: Int64 = 0
            var sends = 0
            let visit = try RemoveComputerVisit(target: .init(id: Samples.laptop, name: Samples.name), languages: ["en"],
                work: .init(now: { clock }, request: { operation, _ in
                    if operation == .ask { return ask }
                    sends += 1
                    if late { clock = 86_400_000; return .lost }
                    return mismatched.came
                }, check: { _ in nil }, makeKey: { _, _ in .unreached }, sign: { _, _, _ in .body(body: "signed bytes") }, removed: { _ in
                    Issue.record("a removal without a matching confirmation changed local pairings"); return []
                }))
            visit.start()
            try #require(await eventually { visit.turn.page.button?.works == true })
            visit.press()
            try #require(await eventually { !visit.isBusy })
            #expect(visit.turn.removed == nil)
            #expect(sends == (late ? 1 : 2))
            #expect(visit.turn.page.button?.press == .tryAgain)
        }
    }

    @Test func theBridgeRejectsUnknownHeadersAndIgnoresAnotherStepNumber() throws {
        let ask = try Samples.row("phone (off): challenge").reply
        let rules = try RemovalRules(start: .init(device: Samples.laptop, now: 0,
            words: .init(languages: ["en"], name: Samples.name, fonsos: [], loses: false)))
        guard case let .ask(number, _) = try #require(rules.firstTurn.step) else {
            Issue.record("a new handle did not ask for a challenge"); return
        }
        let wrongNumber = try rules.handle(.came(number: number + 1, came: ask.came, now: 1))
        #expect(wrongNumber.step == nil && wrongNumber.page == rules.firstTurn.page)
        #expect(throws: (any Error).self) {
            try rules.handle(.came(number: number, came: .reply(status: ask.status, body: Data(ask.body.utf8),
                headers: ["CK-Not-A-Removal-Header": "anything"]), now: 1))
        }
        let read = try rules.handle(.came(number: number, came: ask.came, now: 1))
        #expect(read.page.button?.works == true)
        guard case .sign = try rules.handle(.press(now: 1)).step else {
            Issue.record("a valid answer after malformed work did not enable signing"); return
        }
    }

    @Test func otherConnectionsKeepEveryEligibleEntryAndMarkDuplicateNamesAcrossTheList() async throws {
        let ask = try Samples.row("phone (off): challenge").reply.came
        let send = try Samples.row("phone (off): decide").reply.came
        func row(_ key: String, _ name: String, _ platform: String, serves: Bool = false) -> RdvRegistryRow {
            .init(x25519PubkeyHex: key, ed25519PubkeyHex: "", name: name, platform: platform,
                candidates: [], lastSeenMs: "1", online: true, reenrolledAfterTombstone: false,
                capabilities: serves ? ["fed-serve"] : [])
        }
        let other = String(repeating: "ab", count: 32)
        let serving = String(repeating: "ac", count: 32)
        let listed = [row(Samples.app, Samples.name, "macos"), row(other, "Office", "windows"),
                      row(serving, "Office", "linux", serves: true), row(Samples.actor, "Phone", "ios")]
        let visit = try RemoveComputerVisit(target: .init(id: Samples.laptop, name: Samples.name),
            work: .init(now: { 0 }, request: { operation, _ in operation == .ask ? ask : send },
                        check: { _ in nil }, makeKey: { _, _ in .unreached }, sign: { _, _, _ in .body(body: "signed bytes") }, removed: { _ in listed }))
        visit.start()
        try #require(await eventually { visit.turn.page.button?.works == true })
        visit.press()
        try #require(await eventually { visit.others.count == 2 })
        #expect(visit.others.map(\.row.x25519PubkeyHex) == [Samples.app, other])
        #expect(visit.others.map(\.name) == ["\(Samples.name) · Key e5cde201", "Office · Key abababab"])
    }

    /// The account's note reaches the question whether to remove this phone, before the button that removes works.
    @Test func removingThisPhoneSaysWhenNobodyCouldApproveADeviceAfterwards() async throws {
        let row = try Samples.row("last approver: phone self challenge")
        let run = try Run(ask: row, device: Samples.laptop)
        run.script(row)
        #expect(await run.center.isLastApprover())
        let sent = try #require(EnrollFlowStub.sent(run.host).first)
        #expect(sent.path == row.request.path)
        // The app writes the same members in another order.
        let members = try [#require(sent.body), Data(#require(row.request.body).utf8)].map {
            try #require(JSONSerialization.jsonObject(with: $0) as? [String: String])
        }
        #expect(members[0] == members[1])
        var without = row.reply
        without.headers.removeValue(forKey: "ck-last-approver")
        run.script(row, reply: without)
        #expect(await !run.center.isLastApprover())
        #expect(run.log.prompts.isEmpty)

        let warning = DeviceApprovalRemovePhonePresentation.lastApprover
        for last in [true, false] {
            let answer = Hold<Bool>()
            let sheet = RemoveThisPhoneSheet(isLastApprover: { await answer.wait() }, confirm: {})
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.rootViewController = sheet
            window.isHidden = false
            defer { window.isHidden = true }
            window.layoutIfNeeded()
            let remove = try #require(views(sheet.view).compactMap { $0 as? DeviceApprovalCapsule }
                .first { $0.accessibilityLabel == DeviceApprovalRemovePhonePresentation.confirmTitle })
            try #require(await eventually { answer.waiting })
            #expect(sheet.isAsking && !remove.isEnabled)
            answer.finish(last)
            try #require(await eventually { !sheet.isAsking })
            window.layoutIfNeeded()
            #expect(remove.isEnabled)
            #expect(views(sheet.view).contains { ($0 as? UILabel)?.text == warning } == last)
        }
    }

    @Test func pictures() async throws {
        guard let folder = try TestRenders.folder("remove-computer") else { return }
        let looks: [(String, UIUserInterfaceStyle, UIContentSizeCategory)] = [
            ("light", .light, .large), ("dark", .dark, .large), ("largest-text", .light, .accessibilityExtraExtraExtraLarge),
        ]
        let renders = AccountDeletionRenderTests()
        let ask = try Samples.row("phone (off): challenge").reply.came
        let send = try Samples.row("phone (off): decide").reply.came
        let refusal = try Samples.row("phone: another phone not allowed").reply.came
        for (look, style, category) in looks {
            for state in ["fetching", "question", "unknown", "refused", "removed"] {
                let host = UIViewController()
                host.view.backgroundColor = PaperPalette.paper
                let fetching = Hold<RemovalRules.Came>()
                let visits = try RemoveComputerVisit(target: .init(id: Samples.laptop, name: Samples.name),
                    fonsos: ["Cedar", "Mae"], losses: ["To Cedar: The letter is ready.", "An answer to a Fonso"], languages: ["en"],
                    work: .init(now: { 0 }, request: { operation, _ in
                        if operation == .send { return state == "unknown" ? .lost : send }
                        if state == "fetching" { return await fetching.wait() }
                        return state == "refused" ? refusal : ask
                    }, check: { _ in nil }, makeKey: { _, _ in .unreached }, sign: { _, _, _ in .body(body: "signed bytes") }, removed: { _ in
                        [.init(x25519PubkeyHex: Samples.app, ed25519PubkeyHex: "", name: "Study", platform: "macos",
                               candidates: [], lastSeenMs: String(Int64(Date().timeIntervalSince1970 * 1000) - 259_200_000),
                               online: false, reenrolledAfterTombstone: false)]
                    }))
                try await renders.draw("\(state)-\(look)", page: host, style: style, category: category, into: folder) { page in
                    let sheet = RemoveComputerSheet(visit: visits, canOpenKeys: { true })
                    await withCheckedContinuation { continuation in page.present(sheet, animated: false) { continuation.resume() } }
                    switch state {
                    case "unknown", "removed":
                        _ = await eventually { visits.turn.page.button?.works == true }
                        visits.press()
                        _ = await eventually { state == "unknown" ? !visits.isBusy : !visits.others.isEmpty }
                    case "question": _ = await eventually { visits.turn.page.button?.works == true }
                    case "refused": _ = await eventually { visits.turn.page.button == nil }
                    default: break
                    }
                }
                fetching.finish(.notSent)
            }
            // The question for this phone itself, while the account is asked and when nobody else could approve a device.
            for state in ["phone-asking", "phone-last-approver"] {
                let host = UIViewController()
                host.view.backgroundColor = PaperPalette.paper
                let answer = Hold<Bool>()
                try await renders.draw("\(state)-\(look)", page: host, style: style, category: category, into: folder) { page in
                    let sheet = RemoveThisPhoneSheet(isLastApprover: { await answer.wait() }, confirm: {})
                    await withCheckedContinuation { continuation in page.present(sheet, animated: false) { continuation.resume() } }
                    _ = await eventually { answer.waiting }
                    guard state == "phone-last-approver" else { return }
                    answer.finish(true)
                    _ = await eventually { !sheet.isAsking }
                }
                if answer.waiting { answer.finish(false) }
            }
        }
    }

    @MainActor private final class Hold<Value: Sendable> {
        private var continuation: CheckedContinuation<Value, Never>?
        var waiting: Bool { continuation != nil }
        private(set) var returned = false
        func wait() async -> Value {
            let value = await withCheckedContinuation { continuation = $0 }
            returned = true
            return value
        }
        func finish(_ value: Value) { continuation?.resume(returning: value); continuation = nil }
    }

    @MainActor private final class Run {
        private final class State { var now: Int64 = 0; var cleaned: [String] = [] }
        private let state: State
        var now: Int64 { get { state.now } set { state.now = newValue } }
        var cleaned: [String] { state.cleaned }
        let host: String
        let client: AccountClient
        let log: SignerLog
        let signer: SoftwareDeviceApprovalSigner
        let center: DeviceApprovalCenter
        let visit: RemoveComputerVisit

        init(ask: Samples.Row, device: String? = nil) throws {
            let host = EnrollFlowStub.newHost()
            // The phone's question about itself is recorded without a token, because it's asked without one.
            let token = try ask.request.headers["Authorization"] == nil ? Samples.row("phone (off): challenge").request.token : ask.request.token
            var client = AccountClient()
            client.rendezvousBaseURL = URL(string: "https://\(host)")!
            client.session = EnrollFlowStub.session()
            client.installedDeviceBearer = { token }
            client.deletionGate = AccountDeletionGate(defaults: MemorySettings())
            let scope = try #require(client.removalScope)
            let log = SignerLog()
            let signer = try SoftwareDeviceApprovalSigner.vectors(log: log)
            let center = try Self.center(client: client, signer: signer)
            let state = State()
            visit = try RemoveComputerVisit(target: .init(id: device ?? ask.target(), name: Samples.name), languages: ["en"],
                work: .init(now: { state.now }, request: { await client.removeOther($0, body: $1, scope: scope) },
                    check: { _ in nil }, makeKey: { await center.keyForRemoval(check: $0, again: $1) },
                    sign: { await center.signRemoval($0, target: $1.id, name: $1.name, account: scope.account, check: $2) },
                    removed: { state.cleaned.append($0.id); return [] }))
            self.host = host
            self.client = client
            self.log = log
            self.signer = signer
            self.center = center
            self.state = state
        }

        func script(_ rows: Samples.Row...) { rows.forEach { script($0, reply: $0.reply) } }

        func script(_ row: Samples.Row, reply: Samples.Row.Reply) {
            EnrollFlowStub.script(host, [.init(name: row.name, method: row.request.method, path: row.request.path,
                authorization: row.request.headers["Authorization"], requestBody: row.request.body,
                status: Int(reply.status), headers: reply.headers, body: Data(reply.body.utf8))])
        }

        func center(account: String = Samples.account, actor: String = Samples.actor, keyID: String = Samples.keyID) throws -> DeviceApprovalCenter {
            try Self.center(client: client, signer: signer, account: account, actor: actor, keyID: keyID)
        }

        private static func center(client: AccountClient, signer: SoftwareDeviceApprovalSigner, account: String = Samples.account,
                                   actor: String = Samples.actor, keyID: String = Samples.keyID) throws -> DeviceApprovalCenter {
            let key = try DeviceApprovalVectors.actionKey()
            return DeviceApprovalCenter(model: DeviceApprovalModel(),
                calls: DeviceApprovalCalls(transport: client, bearer: client.installedDeviceBearer), signer: signer,
                keys: MemoryActionKeyStore(.init(keyData: key.rawRepresentation, publicKeyHex: signer.publicKeyHex, phoneKeyID: keyID)),
                identity: { .init(account: account, deviceID: actor) }, forgetTapKey: {},
                connectControl: { .init(capabilities: nil, noticesHandled: false) })
        }
    }
}
