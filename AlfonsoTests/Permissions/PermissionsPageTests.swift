import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct PermissionsPageTests {
    private typealias Rules = PermissionRules
    private typealias Input = PermissionsDesignFixture.Input
    private static let cedar = Rules.HolderKey.fonso(id: "cedar")
    private static let alder = Rules.HolderKey.fonso(id: "agent-alf")
    private nonisolated static let now = Date(timeIntervalSince1970: 1_060)

    private func screen(_ input: Input, route: PermissionsRoute = .holders, navigator: ScreenNavigator? = nil,
                        scene: UIScene.ActivationState = .foregroundInactive) -> PermissionsScreen {
        PermissionsScreen(driver: input.driver, fleet: input.fleet, route: route, sceneState: scene, navigator: navigator,
                          clock: .init(now: { input.hands.now }, sleep: { _ in try await Task.sleep(for: .seconds(600)) }))
    }

    private func words(_ sentence: SharedSentence, in input: Input) -> String {
        PermissionSays(now: input.hands.now)(sentence).text
    }

    private func heading(_ row: Rules.Row, in input: Input) -> String {
        PermissionSays(now: input.hands.now).whole(row.title).text
    }

    @Test func rosterShowsFonsosAndTheirCreaturesAndSearchesTheirRows() async throws {
        let input = try await PermissionsDesignFixture.make(now: Self.now)
        var routes: [ScreenRoute] = []
        let page = screen(input, navigator: .init(open: { routes.append($0) }, close: {}))
        let host = try ConnectionsPageHost(page)
        defer { host.close() }

        // The scroll page mounts only the rows near the viewport. Walk it a screen at a time.
        var found: Set<String> = []
        let end = max(0, page.scroll.contentSize.height - page.scroll.bounds.height + page.scroll.adjustedContentInset.bottom)
        let step = max(1, page.scroll.bounds.height / 2)
        for offset in stride(from: CGFloat.zero, through: end + step, by: step) {
            page.scroll.contentOffset.y = min(end, offset)
            _ = host.texts()
            let views = host.descendants(page.view)
            for name in PermissionsDesignFixture.names {
                guard let row = views.first(where: { $0 is UIControl && $0.accessibilityLabel == name }) else { continue }
                let expected = input.fleet.agents[name.lowercased()]?.creature
                #expect(expected != nil)
                #expect(host.descendants(row).compactMap { ($0 as? UIImageView)?.image }.contains { $0 === expected })
                found.insert(name)
            }
        }
        #expect(found == Set(PermissionsDesignFixture.names))
        for key in Rules.HolderKey.standing {
            let group = try #require(input.driver.holder(key)?.holder)
            #expect(host.texts().contains(words(group.title, in: input)))
        }

        page.scroll.contentOffset.y = 0
        _ = host.texts()
        let field = try #require(host.descendants(page.view).compactMap { $0 as? UITextField }.first)
        field.text = "calendar"
        field.sendActions(for: .editingChanged)
        let title = "Read the shared calendar"
        _ = host.texts()
        let result = try #require(host.view(label: title))
        let marked = try #require(host.descendants(result).compactMap { ($0 as? UILabel)?.attributedText }.first { $0.string == title })
        let match = (title as NSString).range(of: "calendar")
        let matchedFont = marked.attribute(.font, at: match.location, effectiveRange: nil) as? UIFont
        let otherFont = marked.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        #expect(matchedFont?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)
        #expect(otherFont?.fontDescriptor.symbolicTraits.contains(.traitBold) == false)
        try host.tap(label: title)
        // Two of its permissions have this title.
        let rows = try #require(input.driver.search("calendar")?.groups.first { $0.holder.fonso == "ada" }?.rows)
        #expect(routes.count == 1 && rows.contains { routes == [.permissions(.row(.fonso(id: "ada"), $0.key))] })

        field.text = "no such task xyz"
        field.sendActions(for: .editingChanged)
        let empty = try #require(input.driver.search("no such task xyz")?.empty)
        #expect(host.texts().contains(words(empty, in: input)))
        #expect(host.view(label: title) == nil)
    }

    @Test func holderDrawsTheRulesOrderIncludingWorkersInTheSameList() async throws {
        let input = try await PermissionsDesignFixture.make(now: Self.now)
        let rows = try #require(input.driver.holder(Self.cedar)?.rows)
        let titles = rows.map { heading($0, in: input) }
        #expect(titles.count == 7)
        #expect(titles.contains("Read files") && titles.contains("Read notes"))
        let page = screen(input, route: .holder(Self.cedar))
        let host = try ConnectionsPageHost(page)
        defer { host.close() }
        var positions: [String: CGFloat] = [:]
        let end = max(0, page.scroll.contentSize.height - page.scroll.bounds.height + page.scroll.adjustedContentInset.bottom)
        let step = max(1, page.scroll.bounds.height / 2)
        for offset in stride(from: CGFloat.zero, through: end + step, by: step) {
            page.scroll.contentOffset.y = min(end, offset)
            _ = host.texts()
            for label in host.descendants(page.view).compactMap({ $0 as? UILabel }) where titles.contains(label.text ?? "") {
                positions[label.text ?? ""] = label.convert(label.bounds, to: page.scroll).minY
            }
        }
        #expect(positions.keys.sorted { (positions[$0] ?? 0) < (positions[$1] ?? 0) } == titles)
    }

    @Test func revokeWaitsForTheSheetAndSendsOnlyOnce() async throws {
        let original = try PretendPermissions.recorded("permissions-v1/list-all-ok.json", "reply")
        let input = await PermissionsDesignFixture.recorded(original, now: Self.now)
        let rows = try #require(input.driver.holder(Self.alder)?.rows)
        let row = try #require(rows.first { heading($0, in: input) == "github.com" })
        let page = screen(input, route: .row(Self.alder, row.key))
        let host = try ConnectionsPageHost(page)
        defer { host.close() }
        let label = try #require(host.descendants(page.view).compactMap { $0 as? UILabel }.first { $0.text == "github.com" })
        try press("Revoke", beside: label, host: host)
        let question = try await question(on: page, in: input)
        #expect(host.texts().contains("Revoke this permission?"))
        #expect(input.hands.said.calls.isEmpty)

        let message = "No more access to the garden notebook."
        var list = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var modules = try #require(list["modules"] as? [[String: Any]])
        for index in modules.indices where modules[index]["grants"] != nil {
            let grants = try #require(modules[index]["grants"] as? [[String: Any]])
            modules[index]["grants"] = grants.filter { $0["id"] as? String != "grt_03" }
        }
        list["version"] = "after-revoke"
        list["modules"] = modules
        let after = try JSONSerialization.data(withJSONObject: list)
        let reply = try JSONSerialization.data(withJSONObject: ["outcome": "revoked", "message": message])
        input.hands.change { $0.end = .answer(body: reply); $0.lists["studio"] = .answer(body: after) }
        let choice = try #require(question.choices.first)
        let button = try #require(host.view(label: words(choice.button, in: input)) as? UIControl)
        try host.hit(button)
        button.sendActions(for: .touchUpInside)
        button.sendActions(for: .touchUpInside)
        try await readTestProgress { page.presentedViewController == nil && host.texts().contains(message) }
        #expect(input.hands.said.calls.map(\.params) == [#"{"module":"cerebellum","id":"grt_03"}"#])
        #expect(input.driver.holder(Self.alder)?.rows.contains { $0.key == row.key } == false)
    }

    @Test func aRecordedOrganizerRuleShowsItsScopeAndTheComputersRevocationMessage() async throws {
        typealias Samples = AbilityChangesRecordings
        let list = try Samples.sample("a standing rule", in: "permissions")
        let listReply = try #require(list["reply"] as? [String: Any])
        let grants = try #require(listReply["grants"] as? [[String: Any]])
        let grant = try #require(grants.first)
        let subject = try #require(grant["subject_label"] as? String)
        let scope = try #require(grant["scope_label"] as? String)
        // The recording is the module's answer. The phone reads it inside the computer's whole list.
        guard case let .answer(body) = try PretendPermissions.list(grants, module: "cerebellum") else {
            Issue.record("The organizer list was not wrapped as an answer")
            return
        }
        let input = await PermissionsDesignFixture.recorded(body, now: Self.now)
        let holder = Rules.HolderKey.fonso(id: "settings-agent")
        input.driver.know([Rules.Fonso(id: "settings-agent", name: "Ada")])
        let row = try #require(input.driver.holder(holder)?.rows.first)
        #expect(heading(row, in: input) == subject)
        let page = screen(input, route: .holder(holder))
        let host = try ConnectionsPageHost(page)
        defer { host.close() }
        let title = try #require(host.descendants(page.view).compactMap { $0 as? UILabel }.first { $0.text == subject })
        #expect(host.texts().contains { $0.contains(scope) })
        #expect(host.texts().contains { $0.contains("Studio") })

        let removal = try Samples.sample("a removal turns all changes off", in: "permissions")
        let reply = try #require(removal["reply"] as? [String: Any])
        let message = try #require(reply["message"] as? String)
        let request = try #require(removal["request"] as? [String: Any])
        let params = try #require(request["params"] as? [String: Any])
        let expected = try Samples.json(["module": "cerebellum", "id": #require(params["id"] as? String)])
        let empty = try PretendPermissions.list([], module: "cerebellum", version: "after-revoke")
        let answer = try Samples.json(reply)

        try press("Revoke", beside: title, host: host)
        let question = try await question(on: page, in: input)
        // Not before the question stands: a list without the permission takes the question away.
        input.hands.change { $0.end = .answer(body: answer); $0.lists["studio"] = empty }
        let choice = try #require(question.choices.first)
        try host.tap(label: words(choice.button, in: input))
        try await readTestProgress { page.presentedViewController == nil && host.texts().contains(message) }
        let calls = input.hands.said.calls
        #expect(calls.count == 1)
        let actual = try #require(calls.first?.params)
        #expect(try Samples.json(JSONSerialization.jsonObject(with: Data(actual.utf8))) == expected)
        #expect(input.driver.holder(holder)?.rows.contains { $0.key == row.key } != true)
    }

    @Test func aSharedPermissionCanBeRevokedOnlyOnTheChosenComputer() async throws {
        let body = try PretendPermissions.recorded("permissions-fleet-v1/served-list-applied.json", "reply")
        var list = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        var modules = try #require(list["modules"] as? [[String: Any]])
        var rows = try #require(modules[0]["grants"] as? [[String: Any]])
        var fleet = try #require(rows[0]["fleet"] as? [String: Any])
        var computers = try #require(fleet["computers"] as? [[String: Any]])
        let machines = computers.compactMap { $0["machine_id"] as? String }
        try #require(machines.count == 2)
        computers[0]["state"] = "applied"
        computers[0]["this_computer"] = nil
        computers[1]["this_computer"] = true
        fleet["computers"] = computers
        rows[0]["fleet"] = fleet
        rows[0]["id"] = "other-copy"
        modules[0]["grants"] = rows
        list["modules"] = modules
        let other = try JSONSerialization.data(withJSONObject: list)
        let hands = PretendPermissions(["desk": .answer(body: body), "travel": .answer(body: other)], now: Self.now)
        let driver = PermissionDriver(computers: [.init(id: "desk", name: "Desk", machine: machines[0]),
                                                   .init(id: "travel", name: "Travel", machine: machines[1])], hands: hands, now: { Self.now })
        let input = Input(driver: driver, hands: hands, fleet: PermissionsFleetContext())
        await driver.readForTest()
        let page = screen(input, route: .holder(Self.alder))
        let host = try ConnectionsPageHost(page)
        defer { host.close() }
        try host.tap(label: "Revoke")
        let question = try await question(on: page, in: input)
        let labels = question.choices.map { words($0.label.title, in: input) }
        #expect(labels.contains("On all computers"))
        let onlyThere = try #require(question.choices.first { words($0.label.title, in: input) == "Only on Travel" })
        try host.tap(label: "Only on Travel")
        #expect(host.view(label: "Only on Travel")?.accessibilityTraits.contains(.selected) == true)
        try host.tap(label: words(onlyThere.button, in: input))
        try await readTestProgress { hands.said.calls.count == 1 }
        let call = try #require(hands.said.calls.first)
        #expect(call.computer == "travel")
        #expect(call.params.contains("other-copy"))
        #expect(!call.params.contains("all_computers"))
    }

    @Test(arguments: ["Confirm…", "Confirm all…", "Allow again…"])
    func eachSigningActionDrawsThePreparedSheet(_ action: String) async throws {
        let input: Input
        let holder: Rules.HolderKey
        if action == "Allow again…" {
            let lift = try PretendPermissions.liftPreparation()
            input = await PermissionsDesignFixture.recorded(lift.list, now: lift.now, preparation: lift.preparation)
            holder = .anyFonso
        } else {
            input = try await PermissionsDesignFixture.confirmation(all: action == "Confirm all…")
            holder = .fonso(id: "agent-cedar")
        }
        input.hands.change { $0.leavesTheCheckOpen = true }
        let page = screen(input, route: .holder(holder))
        let host = try ConnectionsPageHost(page)
        defer { input.hands.change { $0.leavesTheCheckOpen = false }; host.close() }
        try host.tap(label: action)
        let sheet = try await signingSheet(on: page, in: input)
        #expect(sheet.parts.count == (action == "Confirm all…" ? 2 : 1))
        #expect(host.texts().contains(words(sheet.title, in: input)))
        #expect(input.hands.said.prepared.count == 1)
        #expect(input.hands.said.signed.isEmpty)
        let button = try #require(sheet.button)
        try host.tap(label: VerificationWords.after(words(button, in: input)))
        try await readTestProgress {
            _ = host.texts()
            return page.presentedViewController?.isModalInPresentation == true && input.hands.said.signed.count == 1
        }
        #expect((host.view(label: "Cancel") as? UIControl)?.isEnabled == false)
        let empty = try PretendPermissions.list([], module: "plexus", version: "no-longer-listed")
        input.hands.change { $0.lists["studio"] = empty }
        await input.driver.readForTest()
        try await readTestProgress {
            _ = host.texts()
            return input.hands.said.closedChecks == 1 && page.presentedViewController?.isModalInPresentation == false
        }
        // The sheet stays and says that the permissions have changed. The person can try again or leave it.
        #expect(host.view(label: "Try again") != nil)
        try host.tap(label: "Cancel")
        try await readTestProgress { page.presentedViewController == nil }
        #expect(input.hands.said.signed.count == 1)
    }

    /// The list was from before the computer kept refusals for all computers, so the tap asked for a plain removal. The computer wants a
    /// signature, and the sheet for it comes by itself.
    @Test func aRefusalThatNeedsASignatureOpensItsSheetAfterTheFirstQuestion() async throws {
        let lift = try PretendPermissions.liftPreparation()
        var old = try #require(JSONSerialization.jsonObject(with: lift.list) as? [String: Any])
        var modules = try #require(old["modules"] as? [[String: Any]])
        let rows = try #require(modules[0]["grants"] as? [[String: Any]])
        modules[0]["grants"] = rows.prefix(1).map { row in row.filter { $0.key != "fleet" } }
        (old["modules"], old["version"]) = (modules, "before")
        let input = await PermissionsDesignFixture.recorded(try JSONSerialization.data(withJSONObject: old), now: lift.now, preparation: lift.preparation)
        let page = screen(input, route: .holder(.anyFonso))
        let host = try ConnectionsPageHost(page)
        defer { host.close() }
        try host.tap(label: "Allow again…")
        let question = try await question(on: page, in: input)
        input.hands.change {
            $0.end = .answer(body: Data(#"{"outcome":"refused","code":"lift_required"}"#.utf8))
            $0.lists["studio"] = .answer(body: lift.list)
        }
        try host.tap(label: words(try #require(question.choices.first).button, in: input))
        let sheet = try await signingSheet(on: page, in: input)
        #expect(input.hands.said.calls.count == 1 && input.hands.said.prepared.count == 1)
        #expect(host.texts().contains(words(sheet.title, in: input)))
    }

    /// Nobody knows what counts again on a computer that doesn't answer, so the sheet says so and doesn't promise that Fonsos ask again.
    @Test func theSheetSaysWhichComputerCouldKnowMore() async throws {
        let lift = try PretendPermissions.liftPreparation()
        let hands = PretendPermissions(["studio": .answer(body: lift.list)], now: lift.now)
        hands.change { $0.preparation = .answer(body: lift.preparation) }
        let driver = PermissionDriver(computers: [.init(id: "studio", name: "Studio"), .init(id: "laptop", name: "Laptop")], hands: hands, now: { lift.now })
        let input = Input(driver: driver, hands: hands, fleet: PermissionsFleetContext())
        await driver.readForTest()
        let page = screen(input, route: .holder(.anyFonso))
        let host = try ConnectionsPageHost(page)
        defer { host.close() }
        try host.tap(label: "Allow again…")
        _ = try await signingSheet(on: page, in: input)
        try await readTestProgress { host.texts().contains("Laptop isn’t answering") }
        // What counted there before can count again, and nobody can see from here whether something did.
        #expect(host.texts().contains("If it has an older permission for this, that permission counts there again without a question."))
        #expect(!host.texts().contains { $0.contains("ask again") })
        if let folder = try TestRenders.folder("permission-sheet") {
            let picture = UIGraphicsImageRenderer(bounds: host.window.bounds).image { _ in host.window.drawHierarchy(in: host.window.bounds, afterScreenUpdates: true) }
            try picture.pngData()?.write(to: folder.appendingPathComponent("not-known.png"))
        }
    }

    @Test(arguments: [Rules.Blocked.noScreenLock, .notAccepted, .preparing])
    func blockedSigningExplainsWhyAndPreparingClearsWithoutAnotherTap(_ blocked: PermissionRules.Blocked) async throws {
        let input = try await PermissionsDesignFixture.confirmation()
        input.hands.change { $0.blocked = blocked }
        let page = screen(input, route: .holder(.fonso(id: "agent-cedar")))
        let host = try ConnectionsPageHost(page)
        defer { host.close() }
        try host.tap(label: "Confirm…")
        let sheet = try await signingSheet(on: page, in: input)
        let sign = VerificationWords.after(words(try #require(sheet.button), in: input))
        guard case let .sheet(blockedSheet)? = input.driver.asking(cannotSign: blocked) else {
            Issue.record("The rules did not say why signing was blocked")
            return
        }
        let reason = try #require(blockedSheet.blocked)
        try await readTestProgress { host.texts().contains(words(reason, in: input)) }
        #expect(host.view(label: sign) == nil)
        #expect(input.hands.said.signed.isEmpty)
        if blocked == .preparing {
            input.hands.change { $0.blocked = nil }
            try await readTestProgress {
                (host.view(label: sign) as? UIControl)?.isEnabled == true
            }
            #expect(!host.texts().contains(words(reason, in: input)))
            #expect(input.hands.said.prepared.count == 1)
        }
    }

    private func signingSheet(on page: PermissionsScreen, in input: Input) async throws -> Rules.Sheet {
        try await readTestProgress {
            guard case .sheet? = input.driver.asking(), let sheet = page.presentedViewController as? PermissionAskSheet else { return false }
            return sheet.viewIfLoaded?.window != nil && sheet.transitionCoordinator == nil
        }
        guard case let .sheet(sheet) = input.driver.asking() else { throw CancellationError() }
        return sheet
    }

    @Test(arguments: [false, true])
    func aStoppedPermissionLeadsToItsRefusal(_ sameHolder: Bool) async throws {
        var permission = PretendPermissions.row("blocked", "Read the greenhouse notes", of: "agent-cedar", at: Self.now)
        permission["stopped_by"] = "refusal"
        let refusingHolder = sameHolder ? "agent-cedar" : "agent-alf"
        let target = Rules.HolderKey.fonso(id: refusingHolder)
        var refusal = PretendPermissions.row("refusal", "Keep the greenhouse notes private", of: refusingHolder, at: Self.now)
        refusal["effect"] = "deny"
        let unrelated = (0..<18).map { PretendPermissions.row("check-\($0)", "Measure seedlings \($0)", of: "agent-cedar", at: Self.now) }
        guard case let .answer(body) = try PretendPermissions.list([permission, refusal] + unrelated) else { return }
        let input = await PermissionsDesignFixture.recorded(body, now: Self.now)
        let cedar = Rules.HolderKey.fonso(id: "agent-cedar")
        let stopped = try #require(input.driver.holder(cedar)?.rows.first { heading($0, in: input) == "Read the greenhouse notes" })
        let deny = try #require(input.driver.holder(target)?.rows.first { $0.refusal })
        let link = try #require(stopped.lines.first { $0.leadsTo == deny.key })
        let label = try #require(PermissionSays(now: Self.now)(link.says).first?.text)
        var routes: [ScreenRoute] = []
        let page = screen(input, route: .row(cedar, stopped.key), navigator: .init(open: { routes.append($0) }, close: {}))
        let host = try ConnectionsPageHost(page)
        defer { host.close() }
        func refusalIsVisible() -> Bool {
            host.window.layoutIfNeeded()
            return host.descendants(page.view).contains {
                guard let title = $0 as? UILabel, title.text == heading(deny, in: input) else { return false }
                return page.scroll.bounds.contains(title.convert(title.bounds, to: page.scroll))
            }
        }
        #expect(!refusalIsVisible())
        try host.tap(label: label)
        if sameHolder {
            #expect(routes.isEmpty)
            try await readTestProgress { refusalIsVisible() }
        } else {
            #expect(routes == [.permissions(.row(target, deny.key))])
        }
        #expect(input.hands.said.calls.isEmpty)
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func restoredPermissionsAndLongNamesFit(_ category: UIContentSizeCategory) async throws {
        let restored = try PretendPermissions.recorded("permissions-went-back-v1/list-phone.json", "reply")
        let now = Date(timeIntervalSince1970: 1_798_059_660)
        let computer = PermissionDriver.Computer(id: "studio", name: "Linden Studio Where the Community Research Archive Is Kept")
        let input = await PermissionsDesignFixture.recorded(restored, now: now, computer: computer, canDismissRestored: true)
        let name = "Alder Who Looks After the Greenhouse and Its Seed Catalogue"
        input.driver.know([Rules.Fonso(id: "agent-alf", name: name)])
        try await readTestProgress { input.driver.page()?.restored.first?.dismiss != nil }
        let restore = try #require(input.driver.page()?.restored.first)
        let page = screen(input)
        let host = try ConnectionsPageHost(page, category: category)
        defer { host.close() }
        #expect(host.texts().contains(words(restore.words, in: input)))
        #expect(host.texts().contains { $0.contains(computer.name) })
        #expect(UIKitComparison.truncations(in: host.window).isEmpty)
        let button = try #require(host.view(label: name) as? UIControl)
        try host.hit(button)
        #expect(UIKitComparison.truncations(in: host.window).isEmpty)
    }

    @Test func aHiddenPageStopsPollingAndReadsAsSoonAsItReturns() async throws {
        let list = try PretendPermissions.list([])
        let hands = PretendPermissions(["desk": list], now: Self.now)
        let driver = PermissionDriver(computers: [.init(id: "desk", name: "Desk")], hands: hands,
                                      now: { Self.now }, readInterval: .milliseconds(150))
        let input = Input(driver: driver, hands: hands, fleet: PermissionsFleetContext())
        let page = screen(input, scene: .foregroundActive)
        let navigation = UINavigationController(rootViewController: page)
        let host = try ConnectionsPageHost(navigation)
        defer { host.close() }
        try await readTestProgress { hands.said.reads.count >= 2 }
        navigation.pushViewController(UIViewController(), animated: false)
        let before = hands.said.reads.count
        try await Task.sleep(for: .milliseconds(450))
        #expect(hands.said.reads.count == before)
        _ = navigation.popViewController(animated: false)
        try await readTestProgress { hands.said.reads.count > before }
        #expect(hands.said.reads[before] == "desk")
    }

    private func press(_ title: String, beside label: UILabel, host: ConnectionsPageHost) throws {
        var parent = label.superview
        while let view = parent {
            if let button = host.descendants(view).compactMap({ $0 as? UIControl }).first(where: { $0.accessibilityLabel == title }) {
                try host.hit(button)
                try #require(button.isEnabled)
                UIView.performWithoutAnimation { button.sendActions(for: .touchUpInside) }
                return
            }
            parent = view.superview
        }
        Issue.record("No \(title) button beside \(label.text ?? "the row")")
    }

    private func question(on page: PermissionsScreen, in input: Input) async throws -> Rules.QuestionWords {
        try await readTestProgress {
            guard case .question? = input.driver.asking(), let sheet = page.presentedViewController as? PermissionAskSheet else { return false }
            return sheet.viewIfLoaded?.window != nil && sheet.transitionCoordinator == nil
        }
        guard case let .question(question) = input.driver.asking() else { throw CancellationError() }
        return question
    }
}
