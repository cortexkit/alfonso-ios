import SignedKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct GrantPageRouteTests {
    private typealias Object = [String: Any]
    private let fixtureTime = Date(timeIntervalSince1970: 1_800_000_001)



    @Test func ordinaryPermissionCanBeApprovedFromTheMountedPageWithTheRegisteredKey() async throws {
        let sample = try vector("v1-main-paired-desktop-approve")
        let read = try reply("operator_get_pending", in: sample)
        let record = try ElicitationRecord(wire: result(read))
        let client = ConfigConsentClient()
        let (registry, maker) = try ConfigConsentKeyTestsHelpers.registry()
        await client.script(.consentKeyStatus, try ConfigConsentKeyTestsHelpers.reply("status_registered"))
        await registry.sessionReady(computerID: ConfigConsentKeyTestsHelpers.computer, client: client)
        try #require(registry.registration(computerID: ConfigConsentKeyTestsHelpers.computer) != nil)
        let keysBefore = maker.keysMade, now = fixtureTime
        let store = ElicitationStore(clients: [client], now: { now }, configConsent: registry)
        store.apply(page: .init(records: [record], unreadable: []))
        for _ in 0..<4 { await client.script(.consentGet, try body(read)) }
        await client.script(.consentAnswer, try body(reply("answer", in: sample)))

        let page = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], clock: { now })
        try await AppearanceProbe.withWindow(in: windowScene(), make: { page }) { window, _ in
            try await readTestProgress("The shared page did not offer to sign the permission") { store.desk.showing.page?.signed?.yes != nil }
            // Approval buttons ignore taps until their terms have been visible long enough to read.
            // A slow machine may still draw them after the second try. Once a yes is under way, the page isn't open anymore.
            for _ in 0..<40 {
                try await Task.sleep(for: .milliseconds(750))
                guard case .open? = store.desk.showing.page?.state else { break }
                guard let said = store.desk.showing.words?.signed?.yes else { break }
                let title = ApprovalText(now: store.desk.now()).plain(said)
                let allow = try control(in: page.view, matching: { $0.hasPrefix(title) })
                try bringIntoViewAndRequireHit(allow, in: window)
                #expect(allow.accessibilityActivate())
            }
            try await readTestProgress("The mounted approval did not settle") {
                guard case let .settled(receipt)? = store.desk.showing.page?.state, case .allowed = receipt.how else { return false }
                return true
            }
            if case let .settled(receipt)? = store.desk.showing.page?.state, case nil = receipt.outcome {} else {
                Issue.record("The approval did not settle independently of an execution report")
            }
            let writes = await client.calls(.consentAnswer)
            try #require(writes.count == 1)
            #expect(writes[0]["elicitationId"] as? String == record.elicitationID)
            #expect(writes[0]["choiceId"] as? String == "approve")
            #expect(writes[0]["grantSignature"] != nil)
            #expect(maker.signatures == 1 && maker.keysMade == keysBefore)
            #expect(await client.calls(.consentKeyRegister).isEmpty)
        }
    }


    @Test func openingTheSecondBellRowDeclinesOnlyThatComputersCardAfterTheFirstUpdates() async throws {
        let sample = try vector("v1-main-paired-desktop-decline")
        let read = try reply("operator_get_pending", in: sample)
        let secondWire = try result(read)
        var firstWire = secondWire
        firstWire["createdAtMs"] = 1_799_999_999_000
        let first = try ElicitationRecord(wire: firstWire)
        var second = try ElicitationRecord(wire: secondWire)
        second.computer = 1
        try #require(first.elicitationID == second.elicitationID && first.id != second.id)
        try #require(first.permissionCard != nil && second.permissionCard != nil)

        let firstClient = ConfigConsentClient()
        let secondClient = ConfigConsentClient(computerID: String(repeating: "02", count: 32))
        let (registry, maker) = try ConfigConsentKeyTestsHelpers.registry()
        let now = fixtureTime
        let store = ElicitationStore(clients: [firstClient, secondClient], now: { now }, configConsent: registry)
        store.apply(page: ElicitationListPage(records: [first, second], unreadable: []))
        for _ in 0..<4 { await secondClient.script(.consentGet, try body(read)) }
        await secondClient.script(.consentAnswer, try body(reply("answer", in: sample)))

        let domain = "GrantPageRouteTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = AttentionModel(defaults: defaults)
        let names = ["Study", "Travel"]
        model.tab = .approvals
        model.approvals = AgentPagePresentation.attentionApprovals(consents: store.pending, unreadable: [], computerNames: names)
        try #require(model.shownApprovals.map(\.source) == [.consent(cardKey: first.id), .consent(cardKey: second.id)])
        let nav = UINavigationController()
        nav.setNavigationBarHidden(true, animated: false)
        let clock = AttentionClock(now: { now }, sleep: { try await Task.sleep(for: $0) })
        // Keep the bell's rows and route mapper. The test host replaces the sheet's AppEnvironment
        // wiring so the destination can use two simulated clients and an isolated key registry.
        let list = AttentionListController(model: model, clock: clock, open: { [weak nav] item in
            guard case let .elicitation(route)? = AttentionRoute(item) else { return }
            let page = ElicitationScreen(elicitationID: route.elicitationID, store: store,
                verifiedComputerID: route.verifiedComputerID, computerNames: names, clock: { now }, underSheetHandle: true)
            nav?.pushViewController(page, animated: false)
        }, openAgent: { _ in })
        nav.setViewControllers([list], animated: false)

        try await AppearanceProbe.withWindow(in: windowScene(), make: { nav }) { window, _ in
            let rows = descendants(of: list.view, as: NeedsYouNoteView.self).sorted {
                $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY
            }
            try #require(rows.count == 2)
            try bringIntoViewAndRequireHit(rows[1], in: window)
            rows[1].sendActions(for: .touchUpInside)

            let page = try #require(nav.topViewController as? ElicitationScreen)
            #expect(page.elicitationID == second.id)
            try await readTestProgress("The signed request did not open on the second computer") {
                store.desk.open == store.deskRequest(for: second) && store.desk.showing.page?.options.contains { $0.id == "decline" && $0.isReady } == true
            }
            #expect(await firstClient.calls(.consentGet).isEmpty)
            let secondReads = await secondClient.calls(.consentGet)
            #expect(secondReads.allSatisfy { $0["elicitationId"] as? String == second.elicitationID })

            // A newer detail read changes the first computer's terms without touching the displayed card.
            let update = try reply("get", in: vector("keep-existing-37-rows"))
            await firstClient.script(.consentGet, try body(update))
            let updatedFirst = try #require(await store.loadRecord(id: first.id))
            try #require(updatedFirst.id == first.id && updatedFirst.permissionCard?.rows.count == 37)
            try #require(updatedFirst.isPending && updatedFirst != first)
            #expect(store.desk.open == store.deskRequest(for: second))

            // Approval buttons ignore taps until their terms have been visible long enough to read.
            try await Task.sleep(for: .milliseconds(750))
            let decline = try control(in: page.view, matching: { $0 == "Decline" })
            try bringIntoViewAndRequireHit(decline, in: window)
            #expect(decline.accessibilityActivate())
            try await readTestProgress("The bell destination did not show the recorded decline") {
                guard case let .settled(receipt)? = store.desk.showing.page?.state, case .declined = receipt.how else { return false }
                return store.pending.map(\.id) == [first.id]
            }
            #expect(store.desk.open == store.deskRequest(for: second))
            #expect(store.records[first.id] == updatedFirst && store.localState(id: first.id) == .none)
            #expect(store.pending.map(\.id) == [first.id])
            #expect(await firstClient.calls(.consentAnswer).isEmpty)
            let writes = await secondClient.calls(.consentAnswer)
            try #require(writes.count == 1)
            #expect(writes[0]["elicitationId"] as? String == second.elicitationID)
            #expect(writes[0]["choiceId"] as? String == "decline")
            #expect(writes[0]["grantSignature"] == nil && writes[0]["grantListSignature"] == nil)
            #expect(maker.signatures == 0)
        }
    }

    @Test func groupedPermissionActionsAreReachableInTheTabletPageAtTheLargestTextSize() async throws {
        let read = try reply("get", in: vector("keep-existing-37-rows"))
        let phone = try SignedApprovalTestPage.phone(result(read))
        try #require(phone.page?.signed?.yes != nil)
        phone.advance(1_000)
        let scene = try windowScene()
        let previous = try #require(scene.keyWindow)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous.makeKey() }
        let size = CGSize(width: 1180, height: 820)
        let category = UIContentSizeCategory.accessibilityExtraExtraExtraLarge
        window.frame = CGRect(origin: .zero, size: size)
        window.traitOverrides.preferredContentSizeCategory = category
        window.traitOverrides.horizontalSizeClass = .regular
        window.traitOverrides.verticalSizeClass = .regular
        try await AppearanceProbe().show(ApprovalCardTestHost(phone.view), in: window)
        let card = try #require(phone.view)
        try #require(card.bounds.size == size && card.traitCollection.preferredContentSizeCategory == category)
        let rows = descendants(of: card, as: UILabel.self).filter { $0.text?.hasSuffix("/37") == true }
        #expect(rows.compactMap(\.text) == (1...37).map { "\($0)/37" })
        let last = try #require(rows.last)
        card.scrollRectToVisible(last.convert(last.bounds, to: card), animated: false)
        window.layoutIfNeeded()
        // Scrolling stops at a whole pixel.
        #expect(card.contentOffset.y > 0 && card.bounds.insetBy(dx: -1, dy: -1).contains(last.convert(last.bounds, to: card)),
                "\(card.bounds) and \(last.convert(last.bounds, to: card)) of \(card.contentSize)")
        let yes = ApprovalText(now: phone.now).plain(try #require(phone.words?.signed?.yes))
        for label in [yes, "Decline"] {
            let button = try control(in: card, matching: { $0.hasPrefix(label) })
            try bringIntoViewAndRequireHit(button, in: window)
        }
        #expect(!phone.asked.contains { if case .answer = $0 { true } else { false } })
    }

    private func vector(_ name: String) throws -> Object {
        let url = TestFolders.fixtures
            .appendingPathComponent("grant-card-v2.3/cases.json")
        let fixture = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object)
        let cases = try #require(fixture["cases"] as? [Object])
        return try #require(cases.first { $0["case"] as? String == name })
    }

    private func reply(_ operation: String, in sample: Object) throws -> Object {
        let exchange = try #require(sample[operation] as? Object)
        return try #require(exchange["reply"] as? Object)
    }

    private func result(_ reply: Object) throws -> Object {
        try #require(reply["result"] as? Object)
    }

    private func body(_ value: Object) throws -> ConfigConsentClient.Reply {
        .body(try JSONSerialization.data(withJSONObject: value))
    }

    private func windowScene() throws -> UIWindowScene {
        try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    }

    private func descendants<T: UIView>(of root: UIView, as type: T.Type) -> [T] {
        root.subviews.flatMap { view in ((view as? T).map { [$0] } ?? []) + descendants(of: view, as: type) }
    }

    private func control(in root: UIView, matching label: (String) -> Bool) throws -> UIControl {
        let matches = descendants(of: root, as: UIControl.self).filter { $0.accessibilityLabel.map(label) == true }
        try #require(matches.count == 1)
        return matches[0]
    }

    private func bringIntoViewAndRequireHit(_ control: UIControl, in window: UIWindow) throws {
        window.layoutIfNeeded()
        var ancestor = control.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView {
                scroll.scrollRectToVisible(control.convert(control.bounds, to: scroll), animated: false)
                window.layoutIfNeeded()
            }
            ancestor = view.superview
        }
        try #require(control.window === window && control.isEnabled && !control.bounds.isEmpty)
        try #require(window.bounds.contains(control.convert(control.bounds, to: window)))
        let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        let hit = window.hitTest(center, with: nil)
        try #require(hit === control || hit?.isDescendant(of: control) == true, "\(control.accessibilityLabel ?? "Control") is not reachable")
    }
}
