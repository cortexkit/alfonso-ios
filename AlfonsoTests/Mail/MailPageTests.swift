import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct MailPageTests {
    private func navigation(_ rig: MailTestRig) -> (UINavigationController, MailNavigation) {
        let stack = UINavigationController(rootViewController: UIViewController())
        let visit = MailNavigation(driver: rig.driver, mails: rig.mails, visit: rig.visit, navigation: stack, openSignIns: { _ in }, end: {})
        visit.makePage = { [weak visit] route in visit?.make(route) }
        visit.start()
        return (stack, visit)
    }

    private func steps(_ stack: UINavigationController) -> [MailRoute.Step] {
        stack.viewControllers.compactMap { ($0 as? MailPageController)?.route.step }
    }

    @Test func aThirdPageAssignmentPopsBothPagesWhenTheRulesReturnToTheList() async throws {
        let rig = try MailTestRig()
        defer { rig.mails.stop() }
        let (stack, visit) = navigation(rig)
        defer { visit.finish() }
        let rule = try await rig.edit()
        try #require(await WatchTestSupport.eventually { steps(stack) == [.list, .pick, .rule] })
        rig.driver.send(.pressed(button: try #require(rule.main).number))
        try #require(await WatchTestSupport.eventually { rig.driver.list != nil })
        try #require(await WatchTestSupport.eventually { steps(stack) == [.list] })
    }

    @Test func aCancelledSwipeNeverSendsBack() async throws {
        let rig = try MailTestRig()
        defer { rig.mails.stop() }
        let (stack, visit) = navigation(rig)
        defer { visit.finish() }
        _ = try await rig.edit()
        try #require(await WatchTestSupport.eventually { steps(stack) == [.list, .pick, .rule] })
        visit.finishedSwipe(from: .rule, cancelled: true, removed: false)
        #expect(rig.driver.rule != nil)
        #expect(steps(stack) == [.list, .pick, .rule])
        visit.finishedSwipe(from: .rule, cancelled: true, removed: true)
        #expect(rig.driver.rule != nil)
        visit.finishedSwipe(from: .rule, cancelled: false, removed: true)
        #expect(rig.driver.pick != nil)
        try #require(await WatchTestSupport.eventually { steps(stack) == [.list, .pick] })
    }

    @Test func anAssignedRuleHasNoPickerUnderItAndUnassignUsesASheet() async throws {
        let rig = try MailTestRig(withAssignments: true)
        defer { rig.mails.stop() }
        rig.driver.open()
        try #require(await WatchTestSupport.eventually { rig.driver.list?.rows.isEmpty == false })
        let row = try #require(rig.driver.list?.rows.first)
        rig.driver.send(.pressed(button: row.open.number))
        #expect(MailRoute.steps(for: rig.driver.turn.page) == [.list, .rule])
        let remove = try #require(rig.driver.rule?.unassign)
        rig.driver.send(.pressed(button: remove.number))
        guard case .unassign(let sheet) = rig.driver.turn.page else { Issue.record("Expected the Unassign sheet"); return }
        #expect(MailRoute.steps(for: rig.driver.turn.page) == [.list, .rule])
        rig.driver.send(.pressed(button: sheet.cancel.number))
        #expect(rig.driver.rule != nil)
        rig.driver.send(.back)
        #expect(MailRoute.steps(for: rig.driver.turn.page) == [.list])
    }

    @Test func aCommaPasteAndReturnMakeSenderChipsThroughTheRules() async throws {
        let rig = try MailTestRig()
        defer { rig.mails.stop() }
        _ = try await rig.edit()
        rig.driver.send(.addRule(field: .from))
        rig.driver.send(.typedFrom(text: "ada@example.org,"))
        #expect(rig.driver.rule?.from?.addresses.map(\.address) == ["ada@example.org"])
        rig.driver.send(.typedFrom(text: "one@example.org, two@example.org"))
        rig.driver.send(.endedFrom)
        #expect(Set(rig.driver.rule?.from?.addresses.map(\.address) ?? []) == ["ada@example.org", "one@example.org", "two@example.org"])
        #expect(rig.driver.rule?.from?.typed == "")
    }

    /// The person types a sender and presses the button, without Return in between.
    @Test func aPressTakesTheSenderThatIsStillBeingTyped() async throws {
        let rig = try MailTestRig()
        defer { rig.mails.stop() }
        _ = try await rig.edit()
        let page = MailPageController(.init(fonso: MailSamples.fonso.id, step: .rule), send: { rig.driver.send($0) }, back: {})
        rig.driver.send(.addRule(field: .from))
        rig.driver.send(.typedFrom(text: "ada@example.org"))
        page.show(try #require(rig.driver.turn.page))
        let main = try #require(rig.driver.rule?.main)
        #expect(main.works)
        page.press(.pressed(button: main.number))
        #expect(rig.driver.rule?.from?.addresses.map(\.address) == ["ada@example.org"])
        #expect(rig.driver.rule?.main?.waits == true, "the change is on its way")

        let other = try MailTestRig()
        defer { other.mails.stop() }
        _ = try await other.edit()
        let wrong = MailPageController(.init(fonso: MailSamples.fonso.id, step: .rule), send: { other.driver.send($0) }, back: {})
        other.driver.send(.addRule(field: .from))
        other.driver.send(.typedFrom(text: "Ada at example"))
        wrong.show(try #require(other.driver.turn.page))
        wrong.press(.pressed(button: try #require(other.driver.rule?.main).number))
        #expect(other.driver.rule?.main?.waits == false && other.driver.rule?.from?.issue != nil)
    }

    @Test func aSharedUpdateDoesNotReplaceMarkedJapaneseText() async throws {
        let rig = try MailTestRig()
        defer { rig.mails.stop() }
        _ = try await rig.edit()
        rig.driver.send(.addRule(field: .from))
        let prior = "あ"
        rig.driver.send(.typedFrom(text: prior))
        let shown = try #require(rig.driver.rule?.from?.typed)
        #expect(!MailPageController.replacesDraft(current: "あき", with: shown, lastSent: prior, editing: true, composing: true))
        #expect(!MailPageController.replacesDraft(current: "あき", with: "", lastSent: prior, editing: true, composing: true))
        #expect(MailPageController.replacesDraft(current: "ada@example.org,", with: "", lastSent: prior, editing: true, composing: false))
    }
}
