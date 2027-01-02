import CryptoKit
import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct BotLinksDriverTests {
    @Test func lostAnswerReadsAListAfterTheCallAndNeverSendsAgain() async throws {
        let rig = try await Rig(list: "all_states_and_roles", fonso: "agent_clio")
        defer { rig.visits.stop() }
        rig.hands.holdSend = true
        try rig.removeTelegram()
        try #require(await rig.until { rig.hands.sends.count == 1 })
        rig.peer.serial.withLock { $0 = 2 }
        rig.hands.list = try Rig.body("empty")
        rig.hands.finish(.lost)
        try #require(await rig.until { !rig.driver.isWorking })
        #expect(rig.hands.sends.map(\.operation) == [FedOperation.chatBotsRemove.rawValue])
        #expect(rig.hands.readSessions.contains(2))
        #expect(rig.hands.deleted == ["apikey:juniper"])
    }

    @Test func aSecondChangeCannotLeaveWhileOneIsUnderWay() async throws {
        let rig = try await Rig(list: "all_states_and_roles", fonso: "agent_clio")
        defer { rig.visits.stop() }
        rig.hands.holdSend = true
        try rig.removeTelegram()
        try #require(await rig.until { rig.hands.sends.count == 1 })
        try rig.removeTelegram()
        rig.hands.finish(.body(text: "{}"))
        try #require(await rig.until { !rig.driver.isWorking })
        #expect(rig.hands.sends.count == 1)
    }

    @Test func leavingDuringConnectTakesBackTheUnusedReceiptOnce() async throws {
        let rig = try await Rig(list: "empty", fonso: "agent_cedar")
        defer { rig.visits.stop() }
        rig.hands.deposits = [.saved(.init(id: "apikey:unused", incarnation: "receipt"))]
        rig.hands.holdSend = true
        try rig.connectTelegram()
        try #require(await rig.until { rig.hands.sends.count == 1 })
        rig.visits.leave(rig.driver, token: rig.visit)
        rig.hands.finish(.refused(text: #"{"code":"verify_refused"}"#))
        try #require(await rig.until { rig.hands.sends.count == 2 })
        #expect(rig.hands.sends.map(\.operation) == [FedOperation.chatBotsConnect.rawValue, FedOperation.keyTakeBack.rawValue])
        #expect(rig.hands.sends.last?.body.contains("apikey:unused") == true)
        #expect(rig.hands.sends.last?.body.contains("receipt") == true)
    }

    @Test func twoExistingLabelsRetryOnlyTheDeposit() async throws {
        let rig = try await Rig(list: "empty", fonso: "agent_cedar")
        defer { rig.visits.stop() }
        rig.hands.deposits = [.refused(.exists), .refused(.exists), .saved(.init(id: "apikey:third", incarnation: "receipt"))]
        try rig.connectTelegram()
        try #require(await rig.until { !rig.driver.isWorking })
        #expect(rig.hands.labels.count == 3)
        #expect(Set(rig.hands.labels).count == 3)
        #expect(rig.hands.sends.map(\.operation) == [FedOperation.chatBotsConnect.rawValue])
    }

    @Test func backgroundKeepsPastedFieldsAndLetsTheDepositAndConnectFinish() async throws {
        let rig = try await Rig(list: "empty", fonso: "agent_cedar")
        defer { rig.visits.stop() }
        rig.hands.holdLabels = true
        rig.hands.deposits = [.saved(.init(id: "apikey:kept", incarnation: "receipt"))]
        try rig.connectTelegram()
        try #require(await rig.until { rig.hands.labelWaiter != nil })
        let before = rig.driver.fieldsCleared
        rig.visits.wentAway()
        #expect(rig.driver.fieldsCleared == before)
        rig.hands.finishLabels()
        try #require(await rig.until { !rig.driver.isWorking })
        #expect(rig.hands.labels.count == 1)
        #expect(rig.hands.sends.map(\.operation) == [FedOperation.chatBotsConnect.rawValue])
        #expect(rig.driver.fieldsCleared == before + 1)
    }

    @Test func aReadThatCannotReconnectEndsWithoutAnAnswer() async throws {
        let rig = try await Rig(list: "all_states_and_roles", fonso: "agent_clio")
        defer { rig.visits.stop() }
        #expect(rig.telegram != nil)
        rig.peer.serial.withLock { $0 = nil }
        #expect(rig.telegram != nil)
        rig.driver.returnedFromCard()
        try #require(await rig.until {
            if case .page(let page) = rig.driver.draw(.page) { return !page.trouble.isEmpty }
            return false
        })
        #expect(rig.peer.reaches.withLock { $0 } == 1)
    }

    @Test func aCompletedChangeReadsBeforeTheVaultCanAskToDelete() async throws {
        let rig = try await Rig(list: "all_states_and_roles", fonso: "agent_clio")
        defer { rig.visits.stop() }
        rig.hands.holdSend = true
        try rig.removeTelegram()
        try #require(await rig.until { rig.hands.sendWaiter != nil })
        rig.hands.list = try Rig.body("empty")
        rig.hands.finish(.body(text: #"{"credential":"apikey:juniper"}"#))
        try #require(await rig.until { !rig.driver.isWorking })
        #expect(rig.hands.steps.suffix(3) == [.send, .read, .delete])
        #expect(rig.telegram == nil)
    }

    @Test func moveNoticeOnlyUsesTheListOfTheComputerTheFonsoLeaves() async throws {
        let hands = Hands(list: try Rig.body("all_states_and_roles"))
        let source = Peer()
        let other = Peer(computer: "other")
        let notice = try #require(await BotLinksMoveNotice.read(fonso: "agent_clio", name: "Clio", computerName: "studio",
                                                                on: source, hands: hands))
        let target = BotLinks.Computer(id: "other", name: "other")
        let warning = try #require(notice.sentence(to: target, on: source, languages: ["en"]))
        #expect(CauseText().string(warning).contains("Telegram"))
        #expect(notice.sentence(to: target, on: other, languages: ["en"]) == nil)
        source.serial.withLock { $0 = 2 }
        #expect(notice.sentence(to: target, on: source, languages: ["en"]) == nil)
        hands.list = .noAnswer
        #expect(await BotLinksMoveNotice.read(fonso: "agent_clio", name: "Clio", computerName: "studio",
                                             on: source, hands: hands) == nil)
    }

    @Test(arguments: ["remove_telegram", "verify_refused", "unreadable", "empty"])
    func signInsCanDeleteOnlyAfterItsOneRemovalWasAnsweredOrFoundGone(_ ending: String) async throws {
        let rig = try await Rig(list: "all_states_and_roles", fonso: "agent_clio")
        defer { rig.visits.stop() }
        let peer = try #require(rig.visits.pairedPeer("birch"))
        let prepared = await BotLinksTokenDeletion.prepare(provider: "telegram-bot", key: "apikey:juniper",
            peers: [peer], isEveryonePaired: true, names: ["agent_clio": "Clio"], languages: ["en"], hands: rig.hands,
            clock: .init(wait: { _ in }))
        guard case .prompt(let deletion) = prepared else { Issue.record("Expected the bot-removal question"); return }
        #expect(CauseText().string(deletion.words.goes) == "This also removes @juniper_bot on Telegram.")
        rig.hands.holdSend = true
        let before = rig.hands.steps.count
        let change = Task { await deletion.removeBot(mayLeave: { true }) }
        try #require(await rig.until { rig.hands.sendWaiter != nil })
        let reply: BotLinks.Answer
        switch ending {
        case "remove_telegram", "verify_refused":
            guard case .body(let body) = try Rig.body(ending) else { throw ManagementDispatchVeto() }
            reply = ending == "verify_refused" ? .refused(text: body) : .body(text: body)
        default:
            rig.hands.list = ending == "empty" ? try Rig.body("empty") : .noAnswer
            reply = .lost
        }
        rig.hands.sendWaiter?.resume(returning: reply)
        let result = await change.value
        switch result {
        case .proceed: #expect(ending == "empty" || ending == "remove_telegram")
        case .keep: #expect(ending == "unreadable" || ending == "verify_refused")
        }
        #expect(Array(rig.hands.steps.dropFirst(before)) == (reply == .lost ? [.send, .read] : [.send]))
        if case .proceed = await deletion.removeBot(mayLeave: { true }) { Issue.record("Confirmation was used twice") }
        #expect(rig.hands.sends.count == 1)
    }

    @Test func allowUnderAFingerUsesThePersonAndNameFromTheOldDrawing() async throws {
        let rig = try await Rig(list: "all_states_and_roles", fonso: "agent_cedar")
        defer { rig.visits.stop() }
        rig.hands.list = try Rig.waiting(name: "Sam Ortiz")
        let revision = rig.driver.revision
        rig.driver.returnedFromCard()
        try #require(await rig.until { rig.driver.revision > revision })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let visit = try #require(BotLinksVisit(rig.visits, fonso: "agent_cedar", name: "Cedar", computer: "birch"))
        let page = BotLinksPageController(.init(fonso: "agent_cedar", step: .chat("cb_000000000002")), visits: rig.visits, visit: visit) { _ in }
        window.rootViewController = UINavigationController(rootViewController: page)
        defer { window.isHidden = true; window.rootViewController = nil }
        window.makeKeyAndVisible()
        func allow() -> UIButton? {
            func find(_ view: UIView) -> UIButton? {
                if let button = view as? UIButton, button.accessibilityLabel == "Allow for Cedar" { return button }
                return view.subviews.lazy.compactMap(find).first
            }
            window.layoutIfNeeded()
            return find(page.view)
        }
        try #require(await rig.until { allow() != nil })
        let button = try #require(allow())
        page.touch(true)
        rig.hands.list = try Rig.waiting(name: "A changed name")
        let before = rig.driver.revision
        rig.driver.returnedFromCard()
        try #require(await rig.until { rig.driver.revision > before })
        #expect(allow() === button)
        button.sendActions(for: .touchUpInside)
        page.touch(false)
        try #require(await rig.until { rig.hands.sends.count == 1 })
        let body = try #require(rig.hands.sends.first?.body)
        #expect(body.contains("cp_fixture_sam"))
        #expect(body.contains("Sam Ortiz"))
        #expect(!body.contains("A changed name"))
    }

    @Test func rendersTheBotLinksPagesForReview() async throws {
        guard let folder = try TestRenders.folder(UIDevice.current.userInterfaceIdiom == .pad ? "bot-links-ipad" : "bot-links-iphone") else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let variants: [(String, [String], UIUserInterfaceStyle, UIContentSizeCategory)] = [
            ("light", ["en"], .light, .large), ("dark", ["en"], .dark, .large),
            ("large-text", ["en"], .light, .accessibilityExtraExtraExtraLarge), ("tr", ["tr"], .light, .large),
        ]
        let pages: [(String, String, String, BotLinksRoute.Step)] = [
            ("list", "all_states_and_roles", "agent_clio", .list),
            ("discord", "all_states_and_roles", "agent_clio", .chat("cb_00000000000e")),
            ("telegram-connect", "empty", "agent_cedar", .connect(.telegram)),
            ("slack-connect", "empty", "agent_cedar", .connect(.slack)),
            ("slack-waiting", "slack_pending", "agent_fixture", .connect(.slack)),
            ("switched-off", "all_states_and_roles", "agent_clio", .chat("cb_000000000015")),
        ]
        for (variant, languages, style, textSize) in variants {
            let window = UIWindow(windowScene: scene)
            window.frame = scene.screen.bounds
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = textSize
            defer { window.isHidden = true; window.rootViewController = nil }
            for (name, tape, fonso, step) in pages {
                let rig = try await Rig(list: tape, fonso: fonso, languages: languages)
                defer { rig.visits.stop() }
                let visit = try #require(BotLinksVisit(rig.visits, fonso: fonso, name: "Cedar", computer: "birch"))
                let controller = BotLinksPageController(.init(fonso: fonso, step: step), visits: rig.visits, visit: visit) { _ in }
                let navigation = UINavigationController(rootViewController: controller)
                navigation.setNavigationBarHidden(true, animated: false)
                window.rootViewController = navigation
                window.makeKeyAndVisible()
                window.layoutIfNeeded()
                let picture = try UIKitComparison.capture(window)
                try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(picture.png, named: "\(name)-\(variant)")
                try picture.writeAccessibility(to: folder, named: "\(name)-\(variant)")
            }
        }
    }

    @Test func aNewerCompletedReadCannotBeOverwrittenByAnOlderOne() async throws {
        let rig = try await Rig(list: "empty", fonso: "agent_clio")
        defer { rig.visits.stop() }
        rig.hands.holdRead = true
        rig.driver.returnedFromCard()
        try #require(await rig.until { rig.hands.readWaiter != nil })
        let old = try #require(rig.hands.readWaiter)
        rig.hands.readWaiter = nil
        rig.hands.holdRead = false
        rig.hands.list = try Rig.body("all_states_and_roles")
        rig.driver.returnedFromCard()
        try #require(await rig.until { rig.telegram != nil })
        old.resume(returning: try Rig.body("empty"))
        try #require(await rig.until { rig.hands.readsResumed == 1 })
        #expect(rig.telegram != nil)
    }

    @Test func accountExitPreventsAChangeAndAnyFollowUpAfterAReply() async throws {
        let rig = try await Rig(list: "all_states_and_roles", fonso: "agent_clio")
        rig.hands.holdSend = true
        try rig.removeTelegram()
        try #require(await rig.until { rig.hands.sends.count == 1 })
        rig.account.revoke()
        rig.visits.stop()
        rig.hands.finish(.body(text: #"{"credential":"apikey:juniper"}"#))
        try #require(await rig.until { rig.hands.sendsResumed == 1 })
        #expect(rig.driver.draw(.page) == nil)
        #expect(rig.hands.deleted.isEmpty)
        #expect(rig.hands.sends.count == 1)
    }

    @Test func sealedTokenGoesOnlyToTheFonsosComputer() async throws {
        let recipient = Curve25519.KeyAgreement.PrivateKey()
        let sender = try SecretDepositKey(privateKeyRawRepresentation: Curve25519.KeyAgreement.PrivateKey().rawRepresentation)
        let computer = String(repeating: "1", count: 64)
        let other = String(repeating: "2", count: 64)
        let member = try #require(ComputerFingerprint.vaultMember(computerID: computer))
        let keys = try JSONSerialization.data(withJSONObject: ["member_id": member, "keys": [[
            "state": "current", "key_id": String(repeating: "a", count: 16),
            "pub": recipient.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined(),
        ]]])
        let peer = Peer(computer: computer, keys: keys)
        let wrong = Peer(computer: other, keys: keys)
        let hands = AppBotLinksHands(loadKey: { sender })
        let save = try JSONDecoder().decode(BotLinks.Save.self, from: Data(#"{"number":1,"provider":"telegram-bot","fields":["bot_token"],"label":"work"}"#.utf8))
        let material = SealedKey.Material.namedFields(["bot_token": "fixture-paste"])
        let refused = await hands.save(save, material: { material }, computer: computer, on: wrong, mayLeave: { true })
        #expect(refused == .notSent)
        let saved = await hands.save(save, material: { material }, computer: computer, on: peer, mayLeave: { true })
        #expect(saved == .saved(.init(id: "apikey:telegram-bot:work", incarnation: String(repeating: "a", count: 32))))
        #expect(wrong.targets.withLock { $0 }.isEmpty)
        let targets = peer.targets.withLock { $0 }
        #expect(targets == [member])
    }

    @MainActor private final class Rig {
        let hands: Hands
        let peer = Peer()
        let account = RevocableLease()
        let visit = UUID()
        let visits: BotLinkVisits
        let driver: BotLinksDriver

        init(list: String, fonso: String, languages: [String] = ["en"]) async throws {
            let hands = Hands(list: try Self.body(list))
            self.hands = hands
            visits = BotLinkVisits(hands: hands, account: account, languages: languages)
            visits.know([.init(key: "birch", name: "studio", client: peer, isLive: { true })])
            driver = try #require(visits.visit(fonso: fonso, name: "Cedar", computer: "birch", token: visit))
            driver.show(visit, true)
            try #require(await until { self.hands.readSessions.count > 0 && self.driver.available && self.driver.revision >= 2 })
        }

        static func body(_ name: String) throws -> BotLinks.Heard {
            let file = try BotLinksWireTests.fixture("bot-links-v1-pretag/operations.json")
            let samples = try #require(file["samples"] as? [[String: Any]])
            let reply = try #require(samples.first { $0["name"] as? String == name }?["reply"] as? [String: Any])
            let data = try JSONSerialization.data(withJSONObject: #require(reply["body"]))
            return .body(text: String(decoding: data, as: UTF8.self))
        }

        static func waiting(name: String) throws -> BotLinks.Heard {
            guard case .body(let text) = try body("all_states_and_roles") else { throw ManagementDispatchVeto() }
            var list = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            var people = try #require(list["people"] as? [[String: Any]])
            people.removeAll { $0["person_id"] as? String == "cp_fixture_sam" && $0["role"] as? String != "allowed" }
            let index = try #require(people.firstIndex { $0["person_id"] as? String == "cp_fixture_sam" })
            people[index]["all"] = nil
            people[index]["role"] = "waiting"
            people[index]["fonsos"] = ["agent_cedar"]
            people[index]["name"] = name
            list["people"] = people
            return .body(text: String(decoding: try JSONSerialization.data(withJSONObject: list), as: UTF8.self))
        }

        var telegram: BotLinks.Chat? {
            if case .chat(let chat) = driver.draw(.chat(id: "cb_000000000001")) { return chat }
            return nil
        }

        func removeTelegram() throws {
            let chat = try #require(telegram)
            let drawing = BotLinks.Drawing.chat(id: "cb_000000000001")
            if case .ask(let question) = driver.press(.init(visit: visit, drawing: drawing, number: chat.remove.number)) {
                _ = driver.press(.init(visit: visit, drawing: drawing, number: question.yes.number))
            }
        }

        func connectTelegram() throws {
            let drawing = BotLinks.Drawing.setup(service: .telegram)
            guard case .setup(let setup) = driver.draw(drawing) else { Issue.record("Expected the Telegram setup"); return }
            let button = try #require(setup.steps.first { !$0.fields.isEmpty }?.button)
            driver.pressToken(.init(visit: visit, drawing: drawing, number: button.number), service: .telegram, values: [" pasted "])
        }

        func until(_ condition: @MainActor () -> Bool) async -> Bool {
            await WatchTestSupport.eventually(seconds: 2) { condition() }
        }
    }

    private final class Peer: BotLinksConnection {
        let serial = LockedValue<UInt64?>(1)
        let computerID: String?
        let keys: Data?
        let targets = LockedValue<[String]>([])
        let reaches = LockedValue<Int>(0)

        init(computer: String = "birch", keys: Data? = nil) {
            computerID = computer
            self.keys = keys
        }

        nonisolated func presenceSessionSerial() -> UInt64? { serial.withLock { $0 } }
        func botLinksOffers() async -> BotLinksOffers? {
            presenceSessionSerial().map { .init(session: $0, github: false, chats: true, watch: false, takeBack: true) }
        }
        func botLinksConnectionChanges() async -> AsyncStream<Void> { AsyncStream { _ in } }
        func reach() async { reaches.withLock { $0 += 1 } }
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            guard method == FedOperation.secretDepositKeys.rawValue, let keys else { throw ManagementDispatchVeto() }
            return keys
        }
        func callTracked(method: String, params: [String: any Sendable],
                         dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
            guard method == FedOperation.keyDeposit.rawValue, dispatchAllowed?() == true,
                  let member = params["member_id"] as? String else { throw ManagementDispatchVeto() }
            #expect(params["connect_ref"] == nil)
            #expect(params["bot_token"] == nil)
            #expect(params["ciphertext_b64url"] is String)
            targets.withLock { $0.append(member) }
            return .init(body: try JSONSerialization.data(withJSONObject: [
                "id": "apikey:telegram-bot:work", "incarnation": String(repeating: "a", count: 32),
            ]), effect: nil)
        }
        func callBotLinksRead(_ method: FedOperation, params: [String: any Sendable], session: UInt64) async throws -> Data {
            throw ManagementDispatchVeto()
        }
        func callBotLinksChange(_ change: BotLinksWire.Change, session: UInt64,
                                atWrite: @escaping @Sendable (Bool) -> Bool) async throws -> ManagementTrackedReply {
            throw ManagementDispatchVeto()
        }
        func callBotKeyRemoval(params: [String: any Sendable], session: UInt64,
                               atWrite: @escaping @Sendable (Bool) -> Bool) async throws -> ManagementTrackedReply {
            throw ManagementDispatchVeto()
        }
        func watchBotLinks(session: UInt64) async throws -> any ManagementWatch { throw ManagementDispatchVeto() }
    }

    @MainActor private final class Hands: BotLinksHands {
        enum Step: Equatable { case read, send, delete }
        var steps: [Step] = []
        var list: BotLinks.Heard
        var holdRead = false
        var readWaiter: CheckedContinuation<BotLinks.Heard, Never>?
        var readsResumed = 0
        var readSessions: [UInt64] = []
        var sends: [BotLinks.Send] = []
        var holdSend = false
        var sendWaiter: CheckedContinuation<BotLinks.Answer, Never>?
        var sendsResumed = 0
        var deleted: [String] = []
        var deposits: [BotTokenDeposit] = []
        var labels: [String] = []
        var holdLabels = false
        var labelWaiter: CheckedContinuation<[String]?, Never>?

        init(list: BotLinks.Heard) { self.list = list }
        func offers(on client: any BotLinksConnection) async -> BotLinksOffers? { await client.botLinksOffers() }
        func read(_ operation: FedOperation, fonso: String, on client: any BotLinksConnection, session: UInt64) async -> BotLinks.Heard {
            readSessions.append(session)
            steps.append(.read)
            if holdRead {
                let answer = await withCheckedContinuation { readWaiter = $0 }
                readsResumed += 1
                return answer
            }
            return list
        }
        func watch(on client: any BotLinksConnection, session: UInt64, ready: @MainActor () -> Void,
                   changed: @MainActor () -> Void) async {}
        func send(_ send: BotLinks.Send, on client: any BotLinksConnection, session: UInt64,
                  mayLeave: @escaping @Sendable () -> Bool) async -> BotLinks.Answer {
            guard mayLeave() else { return .lost }
            sends.append(send)
            steps.append(.send)
            if holdSend {
                let answer = await withCheckedContinuation { sendWaiter = $0 }
                sendsResumed += 1
                return answer
            }
            return .body(text: "{}")
        }
        func finish(_ answer: BotLinks.Answer) {
            holdSend = false
            sendWaiter?.resume(returning: answer)
            sendWaiter = nil
        }
        func keyLabels(_ provider: String, on client: any BotLinksConnection) async -> [String]? {
            if holdLabels { return await withCheckedContinuation { labelWaiter = $0 } }
            return []
        }
        func finishLabels() {
            labelWaiter?.resume(returning: [])
            labelWaiter = nil
        }
        func save(_ save: BotLinks.Save, material: @MainActor () -> SealedKey.Material?, computer: String, on client: any BotLinksConnection,
                  mayLeave: @escaping @Sendable () -> Bool) async -> BotTokenDeposit {
            guard mayLeave(), material() != nil, !deposits.isEmpty else { return .notSent }
            labels.append(save.label)
            return deposits.removeFirst()
        }
        func delete(_ id: String, on client: any BotLinksConnection, mayLeave: @escaping @Sendable () -> Bool) async -> Bool {
            deleted.append(id)
            steps.append(.delete)
            return true
        }
        func open(_ address: String) async -> Bool { false }
    }
}
