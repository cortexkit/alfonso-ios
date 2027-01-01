import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct RemovedComputerKeysTests: AsyncPredicateTestWaits {
    private static let id = RemoveComputerSamples.laptop
    private static let homeKey = String(repeating: "a", count: 64)
    private static let otherKey = String(repeating: "b", count: 64)
    private static let checkID = "0123456789abcdef0123456789abcdef"
    private static let languages = ["en"]

    /// The person's computer has just restarted, and its vault isn't unlocked yet.
    private static let locked = #"{"error":{"code":"vault_locked","class":"transient"}}"#
    /// The vault has no keys of this phone for the pairing.
    private static let unknownPhone = #"{"error":{"code":"phone_not_registered","class":"permanent"}}"#

    @Test(arguments: ["names", "more", "empty", "check_unknown", "not_paired", "no_list", "unknown"])
    func recordedAnswersEitherNameKeysOrKeepTheWarning(_ fixture: String) async throws {
        try await withTemporaryFolder { folder in
            let rig = try await Rig(folder: folder)
            let checkRefusal = ["not_paired", "no_list", "unknown"].contains(fixture)
            await rig.home.always(.secretCopiesCheck, .body(try Self.recorded(checkRefusal ? fixture : "taken")))
            await rig.home.always(.secretCopies, .body(try Self.recorded(checkRefusal ? "names" : fixture)))
            let visit = try rig.visit()
            visit.start()
            // A vault that doesn't know the list yet can learn it while the page is open.
            let asksAgain = ["no_list", "unknown"].contains(fixture)
            try #require(await eventually { await rig.home.calls(.secretCopiesCheck).count >= (asksAgain ? 2 : 1) })
            try await remove(visit)
            try #require(await eventually { !visit.isReadingKeyList })
            let checks = await rig.home.calls(.secretCopiesCheck)
            #expect(asksAgain || checks.count == 1)
            #expect(checks.allSatisfy { $0.params == ["fingerprint": "19bd195f8fa9ecb95fdaa8ddd5c96f91"] })
            let names = await rig.home.calls(.secretCopies)
            #expect(names.map(\.params) == (checkRefusal ? [] : [["check_id": Self.checkID]]))
            let card = try keyCard(visit)
            let saved = try rig.store.list(Self.id, languages: Self.languages)
            switch fixture {
            case "names":
                #expect(card.names?.rows.map(\.name) == ["Claude", "OpenAI", "build-key", "sudo"])
                #expect(card.names?.more == nil && saved?.page.rows.count == 4)
            case "more":
                #expect(card.names?.rows.map(\.name) == ["key-000", "key-001", "key-002"])
                #expect(card.names?.more.map(Self.text) == "197 more" && saved?.page.rows.count == 200)
            default:
                #expect(card.names == nil && saved == nil && !visit.hasKeptKeyList)
                #expect(Self.text(card.title) == "Change the keys and passwords that it had")
                #expect(Self.text(card.open) == "Open Sign-ins & keys")
            }
            if let named = card.names {
                #expect(Self.text(named.open) == "Open the list")
                #expect(Self.text(named.incomplete) == "This list may be incomplete. Check your other computers, too.")
            }
        }
    }

    @Test func removalConfirmsWhileCheckIsHeldAndNamesRetryAfterTheSheetCloses() async throws {
        try await withTemporaryFolder { folder in
            let rig = try await Rig(folder: folder)
            let held = SecretTestGate()
            await rig.home.hold(.secretCopiesCheck, on: held)
            defer { Task { await held.release() } }
            await rig.home.script(.secretCopies, .lost, .body(Self.locked), .body(try Self.recorded("names")))
            let visit = try rig.visit()
            visit.start()
            try #require(await eventually { await rig.home.calls(.secretCopiesCheck).count == 1 })
            try await remove(visit)
            #expect(try keyCard(visit).names == nil && !visit.isBusy)
            #expect(await rig.home.calls(.secretCopies).isEmpty)
            #expect(visit.close())
            await held.release()
            try #require(await eventually { visit.hasKeptKeyList && !visit.isReadingKeyList })
            #expect(await rig.home.calls(.secretCopies).map(\.params) == Array(repeating: ["check_id": Self.checkID], count: 3))
            #expect(try rig.store.list(Self.id, languages: Self.languages)?.page.rows.count == 4)
            #expect(await rig.other.calls(.secretCopiesCheck).isEmpty)
            #expect(await rig.other.calls(.secretCopies).isEmpty)
        }
    }

    @Test func checkRetriesWhileRemovalIsUnconfirmedAndOnlyTheVerifiedHomeGetsEitherRead() async throws {
        try await withTemporaryFolder { folder in
            let rig = try await Rig(folder: folder)
            await rig.home.script(.secretCopiesCheck, .lost, .body(Self.locked), .body(try Self.recorded("taken")))
            let visit = try rig.visit()
            visit.start()
            try #require(await eventually { !visit.isReadingKeyList })
            #expect(await rig.home.calls(.secretCopiesCheck).count == 3)
            #expect(await rig.home.calls(.secretCopies).isEmpty)
            try await remove(visit)
            try #require(await eventually { visit.hasKeptKeyList && !visit.isReadingKeyList })
            #expect(await rig.home.calls(.secretCopies).count == 1)
            let other = await rig.other.calls
            #expect(other.map(\.method) == [FedOperation.secretHome.rawValue])
            for operation in [FedOperation.secretCopiesCheck, .secretCopies] {
                #expect(!operation.isMutation && operation.schedulesAsRead)
                #expect(FedManagementClient.moduleSource(for: operation.rawValue).moduleID == SecretModule.moduleID)
            }
        }
    }

    /// The vault answers only phones whose keys it holds, and a phone hands them in only once it needs them.
    @Test func aPhoneThatTheVaultDoesNotKnowHandsInItsKeysAndAsksOnceMore() async throws {
        try await withTemporaryFolder { folder in
            let rig = try await Rig(folder: folder)
            rig.readiness = [.notRegistered(.transport("lost", mayHaveRun: true)), .ready]
            await rig.home.script(.secretCopiesCheck, .body(Self.unknownPhone), .body(Self.unknownPhone), .body(try Self.recorded("taken")))
            let visit = try rig.visit()
            visit.start()
            try #require(await eventually { !visit.isReadingKeyList })
            #expect(rig.registered == [Self.homeKey, Self.homeKey] && rig.retries == 1)
            #expect(await rig.home.calls(.secretCopiesCheck).count == 3)
            try await remove(visit)
            try #require(await eventually { visit.hasKeptKeyList && !visit.isReadingKeyList })
            #expect(rig.registered.count == 2)
            #expect(await rig.other.calls.map(\.method) == [FedOperation.secretHome.rawValue])
        }
    }

    @Test func aPhoneWhoseKeysTheVaultRefusesGetsNoListAndNobodyIsAskedAgain() async throws {
        try await withTemporaryFolder { folder in
            let rig = try await Rig(folder: folder)
            rig.readiness = [.notRegistered(.refused(SecretRefusal(code: "phone_not_attested")))]
            await rig.home.always(.secretCopiesCheck, .body(Self.unknownPhone))
            let visit = try rig.visit()
            visit.start()
            try #require(await eventually { !visit.isReadingKeyList })
            try await remove(visit)
            #expect(rig.registered.count == 1 && rig.retries == 0)
            #expect(try keyCard(visit).names == nil && !visit.hasKeptKeyList)
        }
    }

    @Test func ticksSurviveRestartAndAnotherRemovalReopensNewRowsWithoutDroppingOldOpenOnes() async throws {
        try await withTemporaryFolder { folder in
            let rig = try await Rig(folder: folder)
            let first = try rig.visit()
            try await completeChecklist(first, with: rig)
            _ = try rig.store.list(Self.id, languages: Self.languages, row: 1)
            let restarted = try #require(AppStores(relaunching: rig.stores).removedComputerKeyLists)
            let before = try #require(try restarted.list(Self.id, languages: Self.languages))
            #expect(before.page.rows.map(\.changed) == [false, true, false, false])

            await rig.home.always(.secretCopies, .body(#"{"items":[{"domain":"credential","kind":"api_key","name":"OpenAI"},{"domain":"credential","kind":"account","name":"Google"},{"domain":"credential","kind":"account","name":"Claude"}]}"#))
            let second = try rig.visit()
            try await completeChecklist(second, with: rig)
            let renewedStore = try #require(AppStores(relaunching: rig.stores).removedComputerKeyLists)
            let latest = try #require(try renewedStore.list(Self.id, languages: Self.languages))
            #expect(latest.page.rows.map(\.name) == ["OpenAI", "Google", "Claude", "build-key", "sudo"])
            #expect(latest.page.rows.map(\.changed) == [false, false, false, false, false])
            #expect(try keyCard(second).names?.more.map(Self.text) == "2 more")
        }
    }

    @Test func theLocalFileIsCountedButNotClearedOrBackedUpAndGoesWhenThePhoneLeaves() async throws {
        try await withTemporaryFolder { folder in
            let rig = try await Rig(folder: folder)
            try await completeChecklist(rig.visit(), with: rig)
            let file = rig.stores.places.removedComputerKeyLists
            let bytes = try Data(contentsOf: file)
            #expect(!String(decoding: bytes, as: UTF8.self).contains("oauth:"))
            #expect(!String(decoding: bytes, as: UTF8.self).contains("apikey:"))
            let stored = try #require(JSONSerialization.jsonObject(with: bytes) as? [[String: Any]])
            #expect(stored.first?["id"] as? String == Self.id)
            #expect(stored.first?["list"] is [String: Any])
            #expect(rig.stores.removedComputerKeyListBytes > 0)
            for row in StorageRow.allCases { await rig.stores.storage.clear(row) }
            #expect(FileManager.default.fileExists(atPath: file.path))
            _ = try rig.store.list(Self.id, languages: Self.languages, row: 0)
            #expect(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
            try await rig.stores.forgetAccount()
            #expect(try rig.store.kept(Self.id) == nil)
            #expect(!FileManager.default.fileExists(atPath: file.path))
            #expect(AppStores(temporaryFolder: folder.appendingPathComponent("demo"), reachesOutside: false).removedComputerKeyLists == nil)
        }
    }

    @Test func unreadableListsAreSetAsideByteForByte() async throws {
        try await withTemporaryFolder { folder in
            let stores = AppStores(temporaryFolder: folder)
            let file = stores.places.removedComputerKeyLists
            try FileManager.default.createDirectory(at: stores.places.own, withIntermediateDirectories: true)
            let broken = Data(#"[{"id":"a","list":{"computer":"Laptop"}}]"#.utf8)
            try broken.write(to: file)
            let restarted = try #require(stores.removedComputerKeyLists)
            #expect(try restarted.kept("a") == nil)
            #expect(!FileManager.default.fileExists(atPath: file.path))
            let moved = try #require(FileManager.default.contentsOfDirectory(at: stores.places.own, includingPropertiesForKeys: nil).first)
            #expect(try Data(contentsOf: moved) == broken)
            #expect(try moved.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        }
    }

    @Test func theLastTickCanBeUndoneUntilTheChecklistPageIsPopped() async throws {
        try await withTemporaryFolder { folder in
            let rig = try await Rig(folder: folder)
            await rig.home.always(.secretCopies, .body(#"{"items":[{"domain":"credential","kind":"api_key","name":"OpenAI"}]}"#))
            try await completeChecklist(rig.visit(), with: rig)
            let kept = try #require(try rig.store.list(Self.id, languages: Self.languages))
            let page = RemovedComputerKeysPage(id: Self.id, store: rig.store, kept: kept, languages: Self.languages, close: {})
            let nav = UINavigationController(rootViewController: UIViewController())
            nav.pushViewController(page, animated: false)
            let open = try row("OpenAI", on: page)
            #expect(open.accessibilityValue == "API key, Not changed yet" && !open.accessibilityTraits.contains(.selected))
            open.sendActions(for: .touchUpInside)
            #expect(try rig.store.list(Self.id, languages: Self.languages)?.isDone == true)
            #expect(rig.store.cards(languages: Self.languages).isEmpty)
            let ticked = try row("OpenAI", on: page)
            #expect(ticked.accessibilityValue == "API key, Changed" && ticked.accessibilityTraits.contains([.selected, .button]))
            ticked.sendActions(for: .touchUpInside)
            #expect(try rig.store.list(Self.id, languages: Self.languages)?.isDone == false)
            let openAgain = try row("OpenAI", on: page)
            openAgain.sendActions(for: .touchUpInside)
            #expect(try rig.store.kept(Self.id) != nil)
            nav.popViewController(animated: false)
            #expect(try rig.store.kept(Self.id) == nil)
        }
    }

    @Test func picturesOfTheNamedWarningChecklistAndSignInsCard() async throws {
        guard let output = try TestRenders.folder("removed-computer-keys") else { return }
        try await withTemporaryFolder { folder in
            let rig = try await Rig(folder: folder)
            let examples = #"{"items":[{"domain":"credential","kind":"api_key","name":"OpenAI"},{"domain":"credential","kind":"account","name":"Google"},{"domain":"secret","kind":"local_program","computer":"Studio","name":"sudo"},{"domain":"secret","kind":"agent_api_key","name":"build-key"},{"domain":"credential","kind":"api_key","name":"Stripe"},{"domain":"secret","kind":"site_login","name":"shop.example.com"},{"domain":"secret","kind":"agent_api_key","name":"deploy-key"}]}"#
            await rig.home.always(.secretCopies, .body(examples))
            let visit = try rig.visit()
            try await completeChecklist(visit, with: rig)
            let preview = try keyCard(visit)
            #expect(preview.names?.more.map(Self.text) == "4 more")
            _ = try rig.store.list(Self.id, languages: Self.languages, row: 0)
            _ = try rig.store.list(Self.id, languages: Self.languages, row: 1)
            let kept = try #require(try rig.store.list(Self.id, languages: Self.languages))
            let renders = AccountDeletionRenderTests()
            let looks: [(String, UIUserInterfaceStyle, UIContentSizeCategory)] = [
                ("light", .light, .large), ("dark", .dark, .large), ("largest-text", .light, .accessibilityExtraExtraExtraLarge),
            ]
            for (look, style, category) in looks {
                let host = UIViewController()
                host.view.backgroundColor = PaperPalette.paper
                try await renders.draw("warning-\(look)", page: host, style: style, category: category, into: output) { host in
                    let sheet = RemoveComputerSheet(visit: visit)
                    await withCheckedContinuation { done in host.present(sheet, animated: false) { done.resume() } }
                }
                let checklist = RemovedComputerKeysPage(id: Self.id, store: rig.store, kept: kept, languages: Self.languages, close: {})
                try await renders.draw("checklist-\(look)", page: checklist, style: style, category: category, into: output)
                let computer = ConnectionsFixtureClient()
                let signIns = UnifiedSignInsModel {
                    .init(account: "fixture-account", accountVisit: ObjectIdentifier(computer),
                          sources: [.init(computer: .init(key: computer.id, name: "Home"), client: computer)])
                }
                let services: [(String, String, String)] = [
                    ("oauth:google:one", "Google", "account"), ("oauth:google:two", "Google", "account"),
                    ("oauth:linear", "Linear", "account"), ("apikey:openai", "OpenAI", "api_key"),
                    ("apikey:stripe", "Stripe", "api_key"),
                ]
                let rows = services.map { id, name, kind -> [String: Any] in
                    ["id": id, "incarnation": "original", "kind": kind, "name": name, "status": ["state": "ok"]]
                }
                await computer.respond(.connectorsList, .body(ConnectionsFixture.data(["rows": rows])))
                await computer.respond(.connectionsOverview, .body(ConnectionsFixture.overview([])))
                await signIns.reload()
                let list = UnifiedSignInsPage(model: signIns, keyLists: rig.store, navigator: .init(open: { _ in }, close: {}))
                let signInsPage = SignInsHome(signIns: list, makeSecrets: nil, close: {})
                try await renders.draw("sign-ins-\(look)", page: signInsPage, style: style, category: category, into: output)
            }
        }
    }

    private func row(_ name: String, on page: RemovedComputerKeysPage) throws -> UIButton {
        let content = MenuBox.column(page.render(width: 350, category: .large), gap: 12, width: 350).make()
        return try #require(views(content).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == name })
    }

    private func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }

    private func completeChecklist(_ visit: RemoveComputerVisit, with _: Rig) async throws {
        visit.start()
        try #require(await eventually { !visit.isReadingKeyList })
        try await remove(visit)
        try #require(await eventually { visit.hasKeptKeyList && !visit.isReadingKeyList })
    }

    @Test(arguments: ["target-is-home", "silent-main", "old-home", "invalid-check-id"])
    func noCopiesReadGoesToAnUnverifiedOrRemovedComputer(_ condition: String) async throws {
        try await withTemporaryFolder { folder in
            let rig = try await Rig(folder: folder, homeKey: condition == "target-is-home" ? Self.id : Self.homeKey)
            switch condition {
            case "silent-main":
                await rig.home.always(.secretHome, .lost)
                await rig.other.always(.secretHome, .body(#"{"home":true,"mode":"fleet"}"#))
            case "old-home": await rig.home.withhold(.secretCopies)
            case "invalid-check-id":
                await rig.home.always(.secretCopiesCheck, .body(#"{"check_id":"A123456789abcdef0123456789abcdef"}"#))
            default: break
            }
            let visit = try rig.visit()
            visit.start()
            if condition == "silent-main" {
                try #require(await eventually { rig.retries > 0 })
            } else {
                try #require(await eventually { !visit.isReadingKeyList })
            }
            try await remove(visit)
            #expect(visit.close())
            try #require(await eventually { !visit.isReadingKeyList })
            #expect(await rig.home.calls(.secretCopiesCheck).count == (condition == "invalid-check-id" ? 1 : 0))
            #expect(await rig.home.calls(.secretCopies).isEmpty)
            #expect(await rig.other.calls.map(\.method).allSatisfy { $0 == FedOperation.secretHome.rawValue })
            #expect(try keyCard(visit).names == nil && rig.store.cards(languages: Self.languages).isEmpty)
        }
    }

    private func keyCard(_ visit: RemoveComputerVisit) throws -> (title: SharedSentence, names: RemovalRules.KeyNames?, open: SharedSentence) {
        try #require(visit.turn.page.cards.compactMap { card in
            if case let .keys(title, _, names, open) = card { return (title, names, open) }
            return nil
        }.first)
    }

    private func remove(_ visit: RemoveComputerVisit) async throws {
        try #require(await eventually { visit.turn.page.button?.works == true })
        visit.press()
        try #require(await eventually { visit.turn.removed?.first?.id == Self.id })
    }

    private static func text(_ words: SharedSentence) -> String { PermissionSays(now: Date())(words).text }

    private static func recorded(_ name: String) throws -> String {
        let file = TestFolders.fixtures.appendingPathComponent("secret-copies-v1/cases.jsonl")
        let prefix = #"{"case":"\#(name)","reply":"#
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        let line = try #require(lines.first { $0.hasPrefix(prefix) })
        let reply = line.dropFirst(prefix.count).dropLast()
        let method: FedOperation = ["taken", "not_paired", "no_list", "unknown"].contains(name) ? .secretCopiesCheck : .secretCopies
        let body = try FedManagementClient.decodeReply(body: Data(#"{"result":\#(reply)}"#.utf8),
                                                       method: method.rawValue, module: SecretModule.moduleID)
        return String(decoding: body, as: UTF8.self)
    }

    @MainActor private final class Rig {
        let stores: AppStores
        let store: RemovedComputerKeyLists
        let home: SecretFakeVault
        let other: SecretFakeVault
        let computers: [SecretHomeComputer]
        var retries = 0
        /// The computers that got the phone's keys, and what came of it, in this order. After that it always works.
        var registered: [String?] = []
        var readiness: [SecretPhoneReadiness] = []

        init(folder: URL, homeKey: String = RemovedComputerKeysTests.homeKey) async throws {
            stores = AppStores(temporaryFolder: folder)
            store = try #require(stores.removedComputerKeyLists)
            home = SecretFakeVault(computerID: homeKey, memberID: SecretHomes.member("1"))
            other = SecretFakeVault(computerID: otherKey, memberID: SecretHomes.member("2"))
            computers = [.init(key: homeKey, name: "Home", client: home), .init(key: otherKey, name: "Studio", client: other)]
            await home.always(.secretHome, .body(SecretHomes.homeBody(home: true, memberID: home.vaultMemberID)))
            await other.always(.secretHome, .body(SecretHomes.homeBody(home: false, memberID: home.vaultMemberID)))
            for vault in [home, other] { await vault.advertise([.secretCopiesCheck, .secretCopies]) }
            await home.always(.secretCopiesCheck, .body(try recorded("taken")))
            await home.always(.secretCopies, .body(try recorded("names")))
        }

        func visit() throws -> RemoveComputerVisit {
            let ask = try RemoveComputerSamples.row("phone (off): challenge").reply.came
            let send = try RemoveComputerSamples.row("phone (off): decide").reply.came
            return try RemoveComputerVisit(target: .init(id: id, name: RemoveComputerSamples.name), languages: languages,
                work: .init(now: { 0 }, request: { kind, _ in kind == .ask ? ask : send },
                            check: { _ in nil }, makeKey: { _, _ in .made }, sign: { _, _, _ in .body(body: "signed") }, removed: { _ in [] }),
                vault: .init(lists: store, findHome: { [computers] removing in
                    await SecretCopiesVault.findHome(in: computers, main: computers.first?.key, removing: removing)
                }, register: { [weak self] client in
                    self?.registered.append(client.computerID)
                    guard let self, !readiness.isEmpty else { return .ready }
                    return readiness.removeFirst()
                }, isCurrent: { true }, isPaired: { _ in true }, retryPause: { [weak self] in
                    self?.retries += 1
                    try await Task.sleep(for: .milliseconds(10))
                }))
        }
    }
}
