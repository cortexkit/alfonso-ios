import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport
import AlfonsoBase

@MainActor @Suite(.serialized)
struct KeyEditTests: AsyncPredicateTestWaits {
    private typealias Vault = KeyEditTestVault

    @Test func recordingsMatchTheVaultManifest() throws { try Vault.samples.checkManifest() }

    @Test func newerBlockedAndLastTryWordsDoNotHideTheRestOfTheButton() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let button = try decoder.decode(KeyEditRules.Button.self, from: Data(
            #"{"blocked":"new_block","under_way":true,"last_try":"new_end","lines":[]}"#.utf8))
        #expect(button.blocked == .other && button.lastTry == .other && button.underWay)
    }

    @Test func websitesPressSendsTheRecordedBodyOnce() async throws {
        let rig = Vault()
        try await rig.prepare(rows: [Vault.row(host: "old.example")])
        let model = try await rig.model()
        let visit = try Vault.visit(model, entropy: 91)
        let reply = try Vault.sample("phone-scope", "result")
        await rig.vault.script(.manageSecretEdit, try Vault.reply(reply))
        visit.changeWebsite(0, to: "x.test/reports")
        visit.leaveWebsite(0)
        #expect(await rig.vault.keyEditBodies(.manageSecretEdit).isEmpty)
        visit.press(.websites)
        try #require(await eventually { visit.page.saveWebsites.lastTry == .done })
        let sent = await rig.vault.keyEditBodies(.manageSecretEdit)
        try #require(sent.count == 1)
        try same(ServedSampleFolder.parsed(sent[0]), Vault.sample("phone-scope", "params"))
    }

    @Test func replacementPressSendsTheRecordedBodyAndForgetsTheKeyAndSeal() async throws {
        let rig = Vault()
        let row = Vault.row()
        try await rig.prepare(rows: [row])
        let model = try await rig.model()
        let visit = try Vault.visit(model)
        await rig.vault.script(.secretDeposit, try Vault.reply(Vault.sample("phone-value", "result")))
        replacement(visit, value: " \t\(Vault.value)\n")
        visit.press(.key)
        try #require(await eventually { visit.page.replaceKey.lastTry == .done })
        let bodies = await rig.vault.keyEditBodies(.secretDeposit)
        try #require(bodies.count == 1)
        var sent = try ServedSampleFolder.parsed(bodies[0])
        let plain = try await rig.open(sent, aad: aad(row: row, member: Vault.member))
        #expect(SecretFraming.decodeDepositPlaintext(kind: "agent_api_key", bytes: plain) == .apiKey(Vault.value))
        sent["ciphertext_b64url"] = "<opaque>"
        sent["enc_b64url"] = "<opaque>"
        try same(sent, Vault.sample("phone-value", "params"))
        #expect(!visit.page.replaceOpen)
        #expect(!visit.hasInputForTesting && !visit.hasSealForTesting)
    }

    @Test func lossSendsNothingOnItsOwnAndTheSecondPressReusesTheSeal() async throws {
        let rig = Vault()
        try await rig.prepare(rows: [Vault.row()])
        let model = try await rig.model()
        let visit = try Vault.visit(model)
        await rig.vault.script(.secretDeposit, .lost, try Vault.reply(Vault.sample("phone-value", "repeat", "result")))
        replacement(visit)
        visit.press(.key)
        try #require(await eventually { visit.page.replaceKey.lastTry == .unclear && model.listsRead == 2 })
        // A higher revision cannot settle a lost replacement, even after the requested list read finished.
        var later = Vault.row()
        later["revision"] = 2
        try await rig.list([later])
        await model.refresh()
        #expect(visit.page.replaceKey.lastTry == .unclear)
        let before = await rig.vault.keyEditBodies(.secretDeposit)
        try #require(before.count == 1)
        #expect(visit.hasInputForTesting && visit.hasSealForTesting)
        visit.press(.key)
        try #require(await eventually { visit.page.replaceKey.lastTry == .done })
        let sent = await rig.vault.keyEditBodies(.secretDeposit)
        #expect(sent == [before[0], before[0]])
        #expect(await rig.vault.calls(.secretDepositKeys).count == 1)
    }

    @Test func rowChangedKeepsTheDraftButTheNextPressGetsANewIDAndSeal() async throws {
        let rig = Vault()
        try await rig.prepare(rows: [Vault.row()])
        let model = try await rig.model()
        let visit = try Vault.visit(model)
        var row = Vault.row(host: "new.example")
        row["revision"] = 2
        let refused: Vault.Object = ["error": ["code": "row_changed", "class": "permanent", "row": row]]
        await rig.vault.script(.secretDeposit, try Vault.reply(refused), try Vault.reply(Vault.sample("phone-value", "result")))
        replacement(visit)
        visit.press(.key)
        try #require(await eventually { visit.page.replaceKey.lastTry == .changed })
        #expect(visit.hasInputForTesting)
        #expect(!visit.hasSealForTesting)
        #expect(visit.page.currentWebsites == ["new.example"])
        visit.press(.key)
        try #require(await eventually { visit.page.replaceKey.lastTry == .done })
        let sent = try await rig.vault.keyEditBodies(.secretDeposit).map(ServedSampleFolder.parsed)
        try #require(sent.count == 2)
        #expect(sent[0]["deposit_id"] as? String != sent[1]["deposit_id"] as? String)
        #expect(sent[0]["enc_b64url"] as? String != sent[1]["enc_b64url"] as? String)
        #expect((sent[1]["replaces"] as? Vault.Object)?["revision"] as? Int == 2)
    }

    @Test(arguments: ["back", "pairing", "account"])
    func leavingForgetsTheKeyAndSeal(_ reason: String) async throws {
        let rig = Vault()
        try await rig.prepare(rows: [Vault.row()])
        let model = try await rig.model()
        let leases = PairingLeases()
        leases.set(accountID: "test-account", computers: [.init(publicKey: "studio", client: rig.vault)])
        let lease = try #require(leases.lease(accountID: "test-account", computerKey: "studio"))
        let visit = try Vault.visit(model, lease: lease)
        await rig.vault.script(.secretDeposit, .lost)
        replacement(visit)
        visit.press(.key)
        try #require(await eventually { visit.page.replaceKey.lastTry == .unclear })
        try #require(visit.hasInputForTesting && visit.hasSealForTesting)
        switch reason {
        case "pairing": leases.set(accountID: "test-account", computers: [])
        case "account": leases.set(accountID: nil, computers: [])
        default: visit.close()
        }
        try #require(await eventually { visit.page.closed })
        #expect(!visit.hasInputForTesting && !visit.hasSealForTesting)
        #expect(await rig.vault.keyEditBodies(.secretDeposit).count == 1)
    }

    @Test func aDepositKeyForAnotherMemberIsNotPreparedOrSent() async throws {
        let rig = Vault()
        try await rig.prepare(rows: [Vault.row()], keyMember: SecretFakeVault.memberID)
        let visit = try Vault.visit(try await rig.model())
        replacement(visit)
        visit.press(.key)
        try #require(await eventually { visit.page.replaceKey.lastTry == .notReached })
        #expect(await rig.vault.calls(.secretDepositKeys).count == 1)
        #expect(await rig.vault.keyEditBodies(.secretDeposit).isEmpty)
        #expect(visit.hasInputForTesting && !visit.hasSealForTesting)
    }

    @Test func notSentAndLostAndARefusalHaveDifferentEnds() async throws {
        let rig = Vault()
        try await rig.prepare(rows: [Vault.row(host: "old.example")])
        let model = try await rig.model()
        let visit = try Vault.visit(model)
        await rig.vault.script(.manageSecretEdit, .notDispatched, .errorFrame("fed_reply_timeout"), .refusal("invalid_params", "permanent"))
        visit.changeWebsite(0, to: "x.test")
        visit.press(.websites)
        try #require(await eventually { visit.page.saveWebsites.lastTry == .notReached })
        #expect(model.listsRead == 1)
        visit.press(.websites)
        try #require(await eventually { visit.page.saveWebsites.lastTry == .unclear && model.listsRead == 2 })
        visit.changeWebsite(0, to: "other.example")
        visit.press(.websites)
        try #require(await eventually { visit.page.saveWebsites.lastTry == .refused })
        #expect(await rig.vault.keyEditBodies(.manageSecretEdit).count == 3)
    }

    @Test func aLoginReplacementLeavesTheUserNameAndCodesEmpty() async throws {
        let rig = Vault()
        let row = Vault.login()
        try await rig.prepare(rows: [row])
        let visit = try Vault.visit(try await rig.model(), name: "studio-login")
        await rig.vault.script(.secretDeposit, try Vault.reply(Vault.sample("phone-value", "result")))
        replacement(visit, value: " a synthetic password \t")
        visit.press(.key)
        try #require(await eventually { visit.page.replaceKey.lastTry == .done })
        let body = try ServedSampleFolder.parsed(#require(await rig.vault.keyEditBodies(.secretDeposit).first))
        let plain = try await rig.open(body, aad: aad(row: row, member: Vault.member))
        #expect(SecretFraming.decodeDepositPlaintext(kind: "site_login", bytes: plain)
            == .siteLogin(username: "", password: " a synthetic password \t", otpauth: nil))
    }

    @Test func phoneRegistrationCanRepeatTheSameBodyOnceInsideThePress() async throws {
        let rig = Vault()
        try await rig.prepare(rows: [Vault.row(host: "old.example")])
        let model = try await rig.model()
        let visit = try Vault.visit(model, entropy: 91)
        await rig.vault.script(.manageSecretEdit, .refusal("phone_not_registered", "permanent"),
                               try Vault.reply(Vault.sample("phone-scope", "result")))
        visit.changeWebsite(0, to: "x.test/reports")
        visit.press(.websites)
        try #require(await eventually { visit.page.saveWebsites.lastTry == .done })
        let sends = await rig.vault.keyEditBodies(.manageSecretEdit)
        try #require(sends.count == 2)
        #expect(sends[0] == sends[1])
        #expect(await rig.vault.calls(.secretPhoneKeysRegister).count == 2)
    }

    @Test func backDuringAWebsiteSaveReadsOnceAndDoesNotSendAgain() async throws {
        let rig = Vault()
        try await rig.prepare(rows: [Vault.row(host: "old.example")])
        let model = try await rig.model()
        let visit = try Vault.visit(model, entropy: 91)
        let gate = SecretTestGate()
        defer { Task { await gate.release() } }
        await rig.vault.hold(.manageSecretEdit, on: gate)
        await rig.vault.script(.manageSecretEdit, .lost)
        visit.changeWebsite(0, to: "x.test/reports")
        visit.press(.websites)
        try #require(await eventually { await rig.vault.keyEditBodies(.manageSecretEdit).count == 1 })
        visit.close()
        #expect(visit.page.saveWebsites.lastTry == .leftUnclear)
        try #require(await eventually { model.listsRead == 2 })
        await gate.release()
        #expect(await rig.vault.keyEditBodies(.manageSecretEdit).count == 1)
        #expect(model.listsRead == 2)
    }

    @Test func aKeptCardEditsItsOwnVaultNotTheVaultOfTheSecretsPage() async throws {
        let studio = Vault(key: "studio")
        let travel = Vault(key: "travel", member: SecretFakeVault.memberID)
        var local = Vault.row(host: "local.example")
        local["this_computer_only"] = true
        try await studio.prepare(rows: [Vault.row("a-shared-key")], fleet: true)
        try await travel.prepare(rows: [local], fleet: true)
        let gate = SecretTestGate()
        await travel.vault.hold(.secretHome, on: gate)
        let home = SecretsHomeModel(computers: [
            .init(key: "studio", name: "Studio", client: studio.vault),
            .init(key: "travel", name: "Travel", client: travel.vault),
        ], makeSession: { client in
            client.computerID == "travel" ? travel.fixture.session(over: travel.vault) : studio.fixture.session(over: studio.vault)
        })
        let model = SecretsViewModel(home: home, ownerCheck: .passcode)
        let load = Task { await model.reload() }
        let studioFirst = await eventually { model.entries.first?.name == "a-shared-key" }
        await gate.release()
        await load.value
        try #require(studioFirst)
        await model.oneComputer.readAll()
        let localCard = try #require(model.oneComputer.cards.first)
        try #require(localCard.answers)
        var selected: (SecretListEntry, SecretsViewModel)?
        let screen = SecretsScreen(model: model, sceneState: .foregroundInactive, onEdit: { selected = ($0, $1) })
        let built = MenuBox.column(screen.render(width: 366, category: .large), gap: 12, width: 366).make()
        let label = try #require(localCard.model.editCard(for: localCard.entry)?.label)
        let buttons = descendants(built).compactMap { $0 as? UIControl }
            .filter { $0.accessibilityLabel == PermissionSays(now: .now)(label).text }
        // The local card is the second by name. Its button must carry its own model, even while the other card is on screen.
        try #require(buttons.count == 2)
        buttons[1].sendActions(for: .touchUpInside)
        let picked = try #require(selected)
        #expect(picked.1 === localCard.model)
        let visit = try Vault.visit(picked.1, name: picked.0.name)
        await travel.vault.script(.manageSecretEdit, try Vault.reply(Vault.sample("phone-scope", "result")))
        visit.changeWebsite(0, to: "travel.example")
        visit.press(.websites)
        try #require(await eventually { visit.page.saveWebsites.lastTry == .done })
        #expect(await studio.vault.keyEditBodies(.manageSecretEdit).isEmpty)
        #expect(await travel.vault.keyEditBodies(.manageSecretEdit).count == 1)
    }

    @Test func cardsUseTheCapabilityAndTheRecordedAmberAndPermissionLines() async throws {
        let rig = Vault()
        let coverage = try Vault.sample("flow-coverage", "list", "before")
        let waiting = try Vault.sample("list-awaits", "waiting")
        let behind = try Vault.sample("list-behind", "before")
        let waitsRow = Vault.row("waiting-key").merging(["awaits": try #require(waiting["awaits"])]) { _, recorded in recorded }
        let behindRow = Vault.row("behind-key").merging(["behind": try #require(behind["behind"])]) { _, recorded in recorded }
        try await rig.prepare(rows: [coverage, waitsRow, behindRow], fleet: true)
        let model = try await rig.model()
        let front = try #require(model.entries.first(where: { $0.name == "reporting" }))
        let awaited = try #require(model.entries.first(where: { $0.name == "waiting-key" }))
        let late = try #require(model.entries.first(where: { $0.name == "behind-key" }))
        let normal = try #require(model.editCard(for: front))
        #expect(normal.offerEdit && !normal.dim)
        let waitsCard = try #require(model.editCard(for: awaited))
        #expect(waitsCard.offerEdit && waitsCard.dim && waitsCard.awaits != nil)
        let behindCard = try #require(model.editCard(for: late))
        #expect(behindCard.offerEdit && !behindCard.dim && behindCard.behind != nil)
        #expect(normal.coverage["55555555555555555555555555555555"] != nil)
        await rig.vault.provide([])
        await model.refresh()
        #expect(model.editCard(for: front)?.offerEdit == false)
        #expect(model.editCard(for: awaited)?.offerEdit == false)
        await rig.vault.provide([SecretModule.editSavedKey])
        await rig.vault.withhold(.secretDeposit)
        await model.refresh()
        #expect(model.editCard(for: front)?.offerEdit == false)
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    @Test func pictures() async throws {
        guard let folder = try TestRenders.folder("key-edit") else { return }
        let looks: [(String, UIUserInterfaceStyle, UIContentSizeCategory)] = [
            ("light", .light, .large), ("dark", .dark, .large), ("largest-text", .light, .accessibilityExtraExtraExtraLarge),
        ]
        for (look, style, category) in looks {
            for state in ["card", "websites", "replacement", "waiting"] {
                let rig = Vault()
                var row = Vault.row()
                row["rules"] = [["host": "api.example.com"], ["host": "old.example.com"]]
                row.removeValue(forKey: "host")
                row["edit_keeps"] = ["permissions": 3, "automations": 1]
                var rows = [row]
                if state == "card" { rows.append(Vault.login()) }
                if state == "waiting" {
                    rows[0]["rules"] = [["host": "api.example.com"], ["host": "reports.example.com", "path_prefix": "/v2"]]
                    rows[0]["behind"] = [["computer": "fed-computer:00000000000000000000000000000002", "name": "Laptop"]]
                    var waiting = Vault.row("build-key", host: "ci.example.com")
                    waiting["awaits"] = ["computer": "fed-computer:00000000000000000000000000000002", "name": "Laptop"]
                    rows.append(waiting)
                }
                try await rig.prepare(rows: rows)
                let model = try await rig.model()
                let visit = try Vault.visit(model)
                defer { visit.close() }
                let editPage = KeyEditPage(visit: visit, close: {})
                let showsEdit = state == "websites" || state == "replacement"
                let page: UIViewController = showsEdit ? editPage : SecretsScreen(model: model, onEdit: { _, _ in })
                try await picture("\(state)-\(look)", page: page, style: style, category: category, folder: folder) {
                    if state == "websites" {
                        visit.changeWebsite(1, to: "reports.example.com/v2")
                        visit.leaveWebsite(1)
                    } else if state == "replacement" {
                        visit.openReplace()
                        let sheet = KeyReplaceSheet(visit: visit, width: 402, shield: .never)
                        await withCheckedContinuation { continuation in editPage.present(sheet, animated: false) { continuation.resume() } }
                        #expect(RootPairingBatchPresentation.topPresenter(from: editPage) === sheet)
                    }
                }
            }
        }
    }

    private func picture(_ name: String, page: UIViewController, style: UIUserInterfaceStyle,
                         category: UIContentSizeCategory, folder: URL, prepare: () async -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        page.view.frame = window.bounds
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        await prepare()
        try await Task.sleep(for: .milliseconds(500))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        var drawn = false
        let bytes = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(drawn, "UIKit did not draw \(name)")
        try bytes.write(to: folder.appendingPathComponent("\(name).png"), options: .atomic)
        if page.presentedViewController != nil {
            await withCheckedContinuation { continuation in page.dismiss(animated: false) { continuation.resume() } }
        }
    }

    private func replacement(_ visit: KeyEditVisit, value: String = Vault.value) {
        visit.openReplace()
        visit.changeKey(value)
    }

    private func same(_ actual: Vault.Object, _ expected: Vault.Object) throws {
        #expect(try JSONSerialization.data(withJSONObject: actual, options: [.sortedKeys])
            == JSONSerialization.data(withJSONObject: expected, options: [.sortedKeys]))
    }

    private func aad(row: Vault.Object, member: String) throws -> Data {
        let rules = try KeyEditRules(name: try #require(row["name"] as? String), memberID: member, computer: "Studio")
        _ = try rules.handle(.access(connected: true, changes: .allowed))
        _ = try rules.handle(.read(id: rules.beginRead(), reading: .row(body: ServedSampleFolder.bytes(row)), rulePorts: true))
        _ = try rules.handle(.openReplace)
        _ = try rules.handle(.keyChanged(looked: .fine))
        let turn = try rules.handle(.press(part: .key, unixMs: Vault.time, random: [214, 118, 76, 97, 239, 185, 147, 2, 189, 95]))
        guard case let .key(_, _, _, _, _, aad, _, _) = turn.actions.first else { throw CocoaError(.coderReadCorrupt) }
        return aad
    }
}
