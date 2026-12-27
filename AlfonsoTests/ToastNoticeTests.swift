import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

/// The in-app notices: what each says, which agent it names, and when it is
/// held back.
@MainActor
struct ToastNoticeTests {
    private func record(_ json: String) throws -> AskRequest {
        try JSONDecoder().decode(AskRequest.self, from: Data(json.utf8))
    }

    /// The short headline says the same news as the sentence, and exists
    /// exactly where the sentence does, so no notice shows one without the
    /// other.
    @Test func theHeadlineFollowsTheSentence() throws {
        let pending = try record(LiveUpdateTestRecords.pending(id: "ask_a", session: "s"))
        let answered = try record(LiveUpdateTestRecords.resolved(id: "ask_a", answeredAt: 9_000))
        let withdrawn = try record(LiveUpdateTestRecords.resolved(id: "ask_a", canceledAt: 9_000))
        let cases: [(AskRequest, LiveEvent?, String?)] = [
            (pending, .askAppeared(requestID: "ask_a", eventAtMs: 1), "New ask"),
            (pending, .askThreadAppended(requestID: "ask_a", eventAtMs: 1), "New follow-up"),
            (pending, .askResolved(requestID: "ask_a", eventAtMs: 1), nil),
            (pending, nil, nil),
            (answered, .askResolved(requestID: "ask_a", eventAtMs: 9_000), nil),
            (withdrawn, .askResolved(requestID: "ask_a", eventAtMs: 1), "Withdrawn"),
        ]
        for (record, trigger, headline) in cases {
            #expect(LiveUpdateWording.headline(for: record, trigger: trigger) == headline)
            #expect((LiveUpdateWording.elsewhereAnnouncement(for: record, trigger: trigger) == nil)
                == (headline == nil), "the headline and the sentence disagree about saying anything")
        }
        #expect(LiveUpdateWording.tone(for: pending) == .needsYou)
        #expect(LiveUpdateWording.tone(for: answered) == .info)
    }

    /// A worker's ask names its lead agent; any other names the agent whose
    /// session asked. An ask from no listed agent names none.
    @Test func aNoticeNamesTheAgentThatAsked() throws {
        let directory = AgentCreatureDirectory()
        directory.update([
            .init(agentID: "lead", name: "ALF", harness: "opencode", session: "ses_lead", creature: nil),
            .init(agentID: "qta", name: "QTA", harness: "pi", session: "ses_qta", creature: nil),
        ])
        let byQTA = try record(LiveUpdateTestRecords.pending(id: "ask_a", session: "ses_qta"))
        #expect(directory.entry(for: ToastSubject(byQTA, headline: "New ask"))?.name == "QTA",
                "an ask from a pi session didn't find its agent")

        // The worker's own session is listed too, so only the lead agent's id
        // can name the right agent.
        directory.update([
            .init(agentID: "lead", name: "ALF", harness: "opencode", session: "ses_lead", creature: nil),
            .init(agentID: "worker", name: "Worker", harness: "broca", session: "ses_worker", creature: nil),
        ])
        var byWorker = try record(LiveUpdateTestRecords.pending(id: "ask_b", session: "ses_worker"))
        byWorker.headAgentId = "lead"
        #expect(directory.entry(for: ToastSubject(byWorker, headline: "New ask"))?.name == "ALF")

        let byStranger = try record(LiveUpdateTestRecords.pending(id: "ask_c", session: "ses_gone"))
        #expect(directory.entry(for: ToastSubject(byStranger, headline: "New ask")) == nil)
        // A session id that only ends like a listed one isn't that session.
        let byLookalike = try record(LiveUpdateTestRecords.pending(id: "ask_d", session: "lead"))
        #expect(directory.entry(for: ToastSubject(byLookalike, headline: "New ask")) == nil)
        #expect(ToastHostView.headline("New ask", agent: "QTA") == "QTA · New ask")
        #expect(ToastHostView.headline("New ask", agent: nil) == "New ask")
    }

    /// A notice about an ask carries its question and whether it waits on
    /// the reader; VoiceOver reads who, the news and the question.
    @Test func aNoticeCarriesItsAsk() throws {
        let center = ToastCenter()
        let pending = try record(LiveUpdateTestRecords.pending(id: "ask_a", session: "s"))
        center.show(
            "New ask waiting.", route: .forRecord(pending),
            subject: ToastSubject(pending, headline: "New ask"), tone: .needsYou)
        let toast = try #require(center.current)
        #expect(toast.subject?.question == "A test ask.")
        #expect(toast.tone == .needsYou)
        #expect(ToastHostView.spokenLabel(toast, agent: "QTA") == "QTA New ask waiting. A test ask.")
    }

    /// A notice names its ask by the route it opens or, when it opens
    /// nothing, by the ask it tells of. Only a notice about the ask being
    /// opened is put away.
    @Test func aNoticeIsPutAwayOnlyForItsOwnAsk() throws {
        let center = ToastCenter()
        let withdrawn = try record(LiveUpdateTestRecords.resolved(id: "ask_a", canceledAt: 9_000))
        center.show("This ask was withdrawn.", subject: ToastSubject(withdrawn, headline: "Withdrawn"))

        center.dismiss(aboutAsk: "ask_b")
        #expect(center.current != nil, "opening another ask put the notice away")
        center.dismiss(aboutAsk: "ask_a")
        #expect(center.current == nil, "a notice that opens nothing wasn't matched to its ask")
    }

    /// Tapping a notice opens its ask through the step a tapped notification
    /// takes, which puts the notice away, and a kept note shows under the
    /// question, without changing what VoiceOver reads.
    @Test func tappingANoticeGoesThroughTheStepThatPutsItAway() throws {
        func tapUncovers(_ source: String) -> Bool {
            guard let start = source.range(of: "onOpen: { [weak self] route in") else { return false }
            let action = source[start.upperBound...].prefix(300)
            return action.contains("router.links.ask.value = NotificationTapRouting")
                && action.contains("uncoverHome()")
        }
        func drawsTheNote(_ source: String) -> Bool {
            source.contains("note.text = toast.subject?.note") && source.contains("note.frame = CGRect(x: 62, y: question.frame.maxY + 5")
        }
        #expect(tapUncovers("""
            onOpen: { [weak self] route in
                router.links.ask.value = NotificationTapRouting(claim: .ask(route.ask.requestID))
                uncoverHome()
            }
            """))
        #expect(!tapUncovers("""
            onOpen: { [weak self] route in
                router.links.ask.value = NotificationTapRouting(claim: .ask(route.ask.requestID))
            }
            """), "the check passes a tap that leaves the notice")
        #expect(drawsTheNote("note.text = toast.subject?.note\nnote.frame = CGRect(x: 62, y: question.frame.maxY + 5"))
        #expect(!drawsTheNote("question.text = toast.subject?.question"),
                "the check passes a body that draws no note")

        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let root = try String(contentsOf: sources.appendingPathComponent("Alfonso/Navigation/RootViewController.swift"), encoding: .utf8)
        let host = try String(
            contentsOf: sources.appendingPathComponent("Alfonso/Live/ToastHostView.swift"), encoding: .utf8)
        #expect(tapUncovers(root), "tapping a notice leaves it over the ask it opened")
        #expect(drawsTheNote(host), "the notice doesn't show its kept note")
    }

    /// Opening the home screen's menu holds the notices back, and closing it
    /// lets them show again.
    @Test func aNoticeIsHeldWhileTheMenuIsOpen() async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let toasts = ToastCenter()
        let coordinator = HomeShellLiveCoordinator(client: FixtureManagementClient(), toasts: toasts, fleetCache: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = controller
        coordinator.attach(to: controller)
        window.makeKeyAndVisible()
        defer {
            coordinator.releaseToasts()
            window.isHidden = true
        }
        toasts.show("New ask waiting.")

        controller.onMenu?()
        #expect(await eventually { toasts.isHeld }, "a notice drew over the open menu")
        #expect(toasts.current != nil, "holding a notice removed it")

        let menu = try #require(controller.children.compactMap { $0 as? MenuDrawerViewController }.first)
        menu.requestClose?()
        #expect(await eventually { !toasts.isHeld }, "the notice stayed held after the menu closed")
    }

    /// Held notices neither appear in VoiceOver nor take touches.
    @Test func theNoticeViewDrawsNothingWhileHeld() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let toasts = ToastCenter()
        let host = ToastHostView(toasts: toasts, onOpen: { _ in })
        let window = UIWindow(windowScene: scene)
        let previous = scene.keyWindow
        let controller = UIViewController()
        controller.view = host
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        let message = "A still-current notice"
        toasts.show(message)
        try #require(await eventually { WindowAccessibilityTree.contains(label: message, in: window) })
        let card = try #require(host.subviews.first)
        let point = card.center
        try #require(await eventually { host.hitTest(point, with: nil) === card })
        toasts.setHeld(true)
        #expect(host.hitTest(point, with: nil) == nil)
        #expect(await eventually { host.subviews.isEmpty })
        #expect(toasts.current?.text == message)
        toasts.setHeld(false)
        #expect(await eventually { WindowAccessibilityTree.contains(label: message, in: window) })
    }

    /// The notice hangs below the title row: its top sits one clearance
    /// below the safe area's top, centred, in phone- and iPad-size windows.
    @Test func theNoticeHangsBelowTheTitleRow() async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for size in [CGSize(width: 393, height: 852), CGSize(width: 834, height: 1194)] {
            let geometry = try await noticeGeometry(in: size, scene: scene)
            #expect(abs(geometry.top - (geometry.safeTop + ToastHostView.clearanceBelowTitleRow)) < 0.5,
                    "a \(Int(size.width))pt-wide notice sits at \(geometry.top)pt, not below the title row")
            #expect(abs(geometry.cardMidX - geometry.hostMidX) < 0.5,
                    "the notice isn't centred in a \(Int(size.width))pt-wide window")
        }
    }

    private func noticeGeometry(in size: CGSize, scene: UIWindowScene) async throws
        -> (top: CGFloat, safeTop: CGFloat, cardMidX: CGFloat, hostMidX: CGFloat)
    {
        let toasts = ToastCenter()
        let host = ToastHostView(toasts: toasts, onOpen: { _ in })
        let window = UIWindow(windowScene: scene)
        let previous = scene.keyWindow
        let controller = UIViewController()
        controller.view = host
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        toasts.show("New ask waiting.")
        try #require(await eventually { host.subviews.first != nil },
            "no notice appeared in a \(Int(size.width))pt-wide window")
        window.layoutIfNeeded()
        host.layoutIfNeeded()
        let card = try #require(host.subviews.first)
        // The slide-in animates the card's transform, which moves its frame:
        // read the resting position from its centre and bounds instead.
        return (
            card.center.y - card.bounds.height / 2, host.safeAreaInsets.top, card.center.x, host.bounds.midX)
    }

    /// When the home screen is torn down while a drawer is open, the notices
    /// are released, so they don't stay hidden.
    @Test func goingAwayReleasesTheNotices() {
        let toasts = ToastCenter()
        let coordinator = HomeShellLiveCoordinator(client: FixtureManagementClient(), toasts: toasts, fleetCache: nil)
        toasts.setHeld(true)
        coordinator.releaseToasts()
        #expect(!toasts.isHeld)
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}
