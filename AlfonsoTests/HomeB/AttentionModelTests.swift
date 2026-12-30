import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The bell's list: the computer problems each poll finds, what the bell
/// counts, hiding and muting a computer, the bell beside the filter, and the
/// line an agent's page shows when its computer stops answering.
@MainActor
struct AttentionModelTests {
    private static let computers: [(key: String?, name: String)] = [
        (key: "studio", name: "Studio"), (key: "vm", name: "Test VM"),
    ]

    private func problems(
        unreachable: Set<Int>, asksStale: [Int: Bool] = [:], approvalsStale: [Int: Bool] = [:],
        previous: [ComputerProblem] = [], now: Date = Date()
    ) -> [ComputerProblem] {
        ComputerProblem.problems(
            computers: Self.computers, unreachable: unreachable, asksStale: asksStale,
            approvalsStale: approvalsStale, previous: previous, now: now)
    }

    private func freshModel() throws -> (AttentionModel, UserDefaults) {
        let defaults = try #require(UserDefaults(suiteName: "attention-\(UUID().uuidString)"))
        return (AttentionModel(defaults: defaults), defaults)
    }

    // MARK: Problems

    /// Each computer that can't be read is listed as not answering, in the
    /// computers' order and by name. One with no name is "a computer", and
    /// one with no key yet is keyed by its place in the list.
    @Test func eachComputerThatCantBeReadIsListedByName() {
        #expect(problems(unreachable: [1, 0]).map(\.title) == ["Studio isn't answering", "Test VM isn't answering"])
        #expect(problems(unreachable: [1, 0]).map(\.computerKey) == ["studio", "vm"])
        let unnamed = ComputerProblem.problems(
            computers: [(key: nil, name: " ")], unreachable: [0], asksStale: [:], approvalsStale: [:],
            previous: [], now: Date())
        #expect(unnamed.map(\.title) == ["A computer isn't answering"])
        #expect(unnamed.map(\.computerKey) == ["computer-0"])
    }

    /// A problem keeps the time it was first seen while it lasts; one found
    /// later starts at the poll that found it.
    @Test func aProblemKeepsWhenItWasFirstSeen() {
        let first = Date(timeIntervalSince1970: 1_000)
        let later = Date(timeIntervalSince1970: 2_000)
        let earlier = problems(unreachable: [1], now: first)
        let now = problems(unreachable: [1], asksStale: [0: true], previous: earlier, now: later)
        #expect(now.map(\.kind) == [.notAnswering, .asksStale])
        #expect(now.map(\.since) == [first, later])
    }

    /// Approval cards are read from each computer, so a computer whose
    /// approval-card list keeps failing is named, like one whose asks list
    /// does. A computer that isn't answering explains its out-of-date cards,
    /// so they aren't listed beside it a second time.
    @Test func failingApprovalsNameTheirComputerUnlessItIsntAnswering() {
        let found = problems(unreachable: [1], approvalsStale: [0: true, 1: true])
        #expect(found.map(\.title) == ["Test VM isn't answering", "Approvals from Studio can't be refreshed"])
        #expect(found.map(\.computerKey) == ["vm", "studio"])
        #expect(problems(unreachable: [], approvalsStale: [1: false]).map(\.title)
            == ["Approvals from Test VM can't be read"])
    }

    // MARK: The model

    /// The bell's number counts approval cards and computer problems, never
    /// asks, which show on their agents' badges already. The bell shows while
    /// the list has anything, asks included.
    @Test func theBellCountsApprovalsAndProblemsButShowsForAsksToo() throws {
        let (list, _) = try freshModel()
        #expect(!list.hasAnything)
        list.otherAsks = [Self.item("ask_a")]
        #expect(list.hasAnything)
        #expect(list.badgeCount == 0, "the bell counted an ask")
        list.approvals = [Self.item("eli_c")]
        list.update(problems: problems(unreachable: [1]))
        #expect(list.badgeCount == 2)
    }

    /// A computer hidden until it's back leaves the list and the count while
    /// it stays down, and alerts again once a poll found it back and a later
    /// one finds it down. Hiding it leaves problems that aren't its alone.
    @Test func aHiddenComputerAlertsAgainOnceItHasBeenBack() throws {
        let (list, _) = try freshModel()
        let down = problems(unreachable: [1], approvalsStale: [0: true])
        list.update(problems: down)
        list.hideUntilBack("vm")
        #expect(list.visibleProblems.map(\.kind) == [.approvalsStale], "hiding a computer hid what isn't its")
        list.update(problems: down)
        #expect(list.visibleProblems.map(\.kind) == [.approvalsStale], "the computer came back while still down")
        list.update(problems: [])
        list.update(problems: down)
        #expect(list.visibleProblems.map(\.computerKey) == ["vm", "studio"], "the computer stayed hidden after it had been back")
    }

    /// A computer the reader muted is never listed, across launches, until
    /// it is unmuted.
    @Test func aMutedComputerStaysMutedAcrossLaunches() throws {
        let (list, defaults) = try freshModel()
        list.setMuted(true, computerKey: "vm")
        let relaunched = AttentionModel(defaults: defaults)
        relaunched.update(problems: problems(unreachable: [0, 1]))
        #expect(relaunched.visibleProblems.map(\.computerKey) == ["studio"])
        relaunched.setMuted(false, computerKey: "vm")
        #expect(relaunched.visibleProblems.map(\.computerKey) == ["studio", "vm"])
    }

    /// The order the reader picks is kept across launches, and the list's
    /// approval cards, agents' asks and other asks all follow it.
    @Test func theChosenOrderIsKeptAcrossLaunchesAndAppliesToEveryPart() throws {
        let (list, defaults) = try freshModel()
        #expect(list.order == .oldestFirst)
        let old = Self.timed("old", at: 1_000), new = Self.timed("new", at: 9_000)
        list.approvals = [old, new]
        list.otherAsks = [old, new]
        list.askGroups = [AgentPagePresentation.NeedsYouGroup(agentID: "a", name: "A", items: [old, new])]
        #expect(list.shownOtherAsks.map(\.id) == ["ask:old", "ask:new"])

        list.order = .newestFirst
        #expect(list.shownApprovals.map(\.id) == ["ask:new", "ask:old"])
        #expect(list.shownAskGroups.first?.items.map(\.id) == ["ask:new", "ask:old"])
        #expect(list.shownOtherAsks.map(\.id) == ["ask:new", "ask:old"])
        #expect(AttentionModel(defaults: defaults).order == .newestFirst, "the order wasn't kept across launches")
    }

    // MARK: The bell

    @Test func theFilterWearsADotOnlyWhileItHidesAFonsoThatWaits() throws {
        let home = HomeViewController(pageProvider: Pages())
        home.loadViewIfNeeded()
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        home.view.layoutIfNeeded()
        let filter = try #require(Self.button(labelled: "Filter", in: home.view))
        let dot = try #require(Self.first(FilterDot.self, in: home.view))
        #expect(dot.isHidden && filter.accessibilityValue == nil)

        let plain = filter.configuration?.image
        home.setFilterMark(.on)
        home.view.layoutIfNeeded()
        #expect(dot.isHidden && filter.accessibilityValue == "On" && filter.configuration?.image != plain)
        home.setFilterMark(.hidesWaiting)
        home.view.layoutIfNeeded()
        #expect(!dot.isHidden && filter.accessibilityValue == "On. A Fonso that it hides is waiting for you.")
        let button = filter.convert(filter.bounds, to: home.view)
        let place = dot.convert(dot.bounds, to: home.view)
        #expect(button.contains(place) && place.minX > button.midX && place.maxY < button.midY)

        home.setAttention(count: 2, showsBell: true)
        home.view.layoutIfNeeded()
        #expect(dot.convert(dot.bounds, to: home.view) == place, "the bell moved the dot")
        home.setFilterMark(.none)
        home.view.layoutIfNeeded()
        #expect(dot.isHidden && filter.accessibilityValue == nil && filter.configuration?.image == plain)
    }

    @Test func theGridOfTheIPadWearsTheSameDot() async throws {
        let chrome = PadShellChrome()
        let page = PadAgentGrid(chrome: chrome, attention: HomeFixturePages().attention, openAgent: { _ in },
                                openAsk: { _ in }, openFilter: {}, onEmptyAction: { _ in })
        page.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        page.view.layoutIfNeeded()
        page.refresh()
        let dot = try #require(Self.first(FilterDot.self, in: page.view))
        #expect(dot.isHidden)
        chrome.fleetFilterMark = .hidesWaiting
        try await readTestProgress("the dot didn't come") { !dot.isHidden }
        let filter = try #require(Self.button(labelled: "Filter Fonsos", in: page.view))
        #expect(filter.accessibilityValue == "On. A Fonso that it hides is waiting for you.")
        chrome.fleetFilterMark = .on
        try await readTestProgress("the dot stayed") { dot.isHidden }
        #expect(filter.accessibilityValue == "On")
    }

    /// The bell shows with its number while the list has anything. The
    /// capsule grows to the left for it, so the filter keeps its place, and
    /// a press opens the list.
    @Test func theBellJoinsTheFilterWithoutMovingIt() throws {
        let pages = Pages()
        let home = HomeViewController(pageProvider: pages)
        home.loadViewIfNeeded()
        home.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        home.view.layoutIfNeeded()
        let filter = try #require(Self.button(labelled: "Filter", in: home.view))
        let before = filter.convert(filter.bounds, to: home.view)
        #expect(home.bellButton.isHidden)

        home.setAttention(count: 12, showsBell: true)
        home.view.layoutIfNeeded()
        #expect(!home.bellButton.isHidden)
        #expect(home.bellButton.accessibilityValue == "12")
        #expect(Self.visibleLabel(saying: "9+", in: home.view), "a count over nine isn't shown as 9+")
        #expect(filter.convert(filter.bounds, to: home.view) == before, "the filter moved when the bell joined it")
        let bell = home.bellButton.convert(home.bellButton.bounds, to: home.view)
        #expect(bell.maxX <= before.minX + 0.5, "the bell isn't on the filter's left")
        // The number sits on the bell's corner without leaving its button,
        // whose glass would otherwise show it hanging off the rim.
        let badge = try #require(Self.label(saying: "9+", in: home.view))
        #expect(bell.contains(badge.convert(badge.bounds, to: home.view)), "the bell's number leaves its button")

        home.setAttention(count: 3, showsBell: true)
        home.view.layoutIfNeeded()
        let single = try #require(Self.label(saying: "3", in: home.view))
        #expect(bell.contains(single.convert(single.bounds, to: home.view)), "a one-digit number leaves the button")

        var pressed = 0
        home.onBell = { pressed += 1 }
        home.bellButton.sendActions(for: .touchUpInside)
        #expect(pressed == 1)

        home.setAttention(count: 0, showsBell: true)
        #expect(home.bellButton.accessibilityValue == nil)
        #expect(!Self.visibleLabel(saying: "0", in: home.view), "the bell showed a zero")
        home.setAttention(count: 0, showsBell: false)
        home.view.layoutIfNeeded()
        #expect(home.bellButton.isHidden)
        #expect(filter.convert(filter.bounds, to: home.view) == before)
    }

    // MARK: The agent page's line

    /// An agent whose computer isn't answering says so on its page. The line
    /// adds when the computer last answered only once `BoardTime.relative`
    /// would say more than "now" (from 90 seconds), so a minute ago shows no
    /// time and five minutes ago does.
    @Test func aPageSaysWhenItsComputerIsntAnswering() throws {
        let row = try JSONDecoder().decode(AgentFleetRow.self, from: Data(#"""
            {"agentId": "a", "displayName": "A",
             "residence": {"harness": "opencode", "state": "active", "session": "s"}}
            """#.utf8))
        let now = Date(timeIntervalSince1970: 100_000)
        func line(_ reach: AgentPagePresentation.ComputerReach) -> AgentPagePresentation.StateLine {
            AgentPagePresentation.stateLine(for: row, now: now, reach: reach)
        }
        #expect(line(.silent(lastAnswered: nil)) == .init(text: "Not answering", tone: .away))
        #expect(line(.silent(lastAnswered: now.addingTimeInterval(-60))).text == "Not answering")
        #expect(line(.silent(lastAnswered: now.addingTimeInterval(-300))).text == "Not answering · last seen 5m ago")
        #expect(!line(.answering).text.hasPrefix("Not answering"), "an answering computer's agent said it isn't")
    }

    // MARK: Helpers

    private static func item(_ id: String) -> AgentPagePresentation.NeedsYouItem {
        AgentPagePresentation.NeedsYouItem(
            source: .ask(requestID: id), question: "Question?", options: [],
            isBlocking: false, isHardToUndo: false, raisedAtMs: nil)
    }

    private static func timed(_ id: String, at time: Int64) -> AgentPagePresentation.NeedsYouItem {
        AgentPagePresentation.NeedsYouItem(
            source: .ask(requestID: id), question: "Question?", options: [],
            isBlocking: false, isHardToUndo: false, raisedAtMs: time)
    }

    private static func button(labelled label: String, in view: UIView) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityLabel == label { return button }
        for child in view.subviews {
            if let found = button(labelled: label, in: child) { return found }
        }
        return nil
    }

    private static func first<View: UIView>(_ type: View.Type, in view: UIView) -> View? {
        (view as? View) ?? view.subviews.lazy.compactMap { first(type, in: $0) }.first
    }

    private static func visibleLabel(saying text: String, in view: UIView) -> Bool {
        label(saying: text, in: view) != nil
    }

    private static func label(saying text: String, in view: UIView) -> UILabel? {
        if let label = view as? UILabel, label.text == text, !label.isHidden { return label }
        for child in view.subviews {
            if let found = label(saying: text, in: child) { return found }
        }
        return nil
    }

    /// Pages that are plain views, for a home screen with no agents.
    private final class Pages: HomePageProviding {
        func boardController(for agentID: String) -> UIViewController { UIViewController() }
        func chatController(for agentID: String) -> UIViewController { UIViewController() }
    }
}
