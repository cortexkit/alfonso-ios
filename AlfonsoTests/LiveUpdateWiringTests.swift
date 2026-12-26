import Foundation
import Testing
@testable import Alfonso

/// That the pipeline is actually WIRED, not merely correct.
///
/// The reactions live inside SwiftUI view bodies and delegate callbacks that
/// no unit test can evaluate end to end: a poll floor can be fully tested
/// while nothing starts it, and a toast host can render while nothing hosts
/// it. So these read the app's own sources, the same approach as the
/// navigation and deep-link guards. Each asserts it scanned the real file
/// first, so a moved or renamed file fails loudly rather than passing over
/// nothing.
struct LiveUpdateWiringTests {

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent(relativePath)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.count > 500, "scanned the wrong file: \(relativePath)")
        return text
    }

    // MARK: The detail screen

    @Test func theDetailScreenRunsThePollFloorInsideItsTask() throws {
        let detail = try source("Alfonso/Asks/AskDetailView.swift")
        #expect(detail.contains("final class AskDetailView: UIViewController"))

        // The floor runs inside the task the controller cancels on disappearance.
        #expect(detail.contains("refreshTask = Task") && detail.contains("refreshTask?.cancel()"))
        #expect(detail.contains("AskPollFloor.run("), """
            the ask detail no longer runs the poll floor; an open ask would \
            only learn of changes by leaving and coming back
            """)
        #expect(detail.contains("hub.focus(ask.requestID, openedPending: ask.isPending)"), """
            the ask detail never registers focus, so the pipeline cannot tell \
            the reader is looking at the ask it changes
            """)
        #expect(detail.contains("defocus(ask.requestID)"), """
            the ask detail never releases focus; a later change would treat a \
            covered or popped screen as still watched
            """)
    }

    @Test func theDetailScreenLeavesWhenItsAskIsGone() throws {
        let detail = try source("Alfonso/Asks/AskDetailView.swift")

        #expect(detail.contains("gone: model.goneAsk") && detail.contains("withObservationTracking { renderInput() }"), """
            the ask detail does not observe the gone signal, so a reader \
            stays on a screen whose subject no longer exists
            """)
        #expect(detail.contains("leaveGoneAsk("))
        // The leave preserves part-typed text before dismissing.
        #expect(detail.contains("preserveDraft("), """
            the auto-leave discards whatever was part-typed; leaving must be \
            destructive of the screen, not of the reader's words
            """)
        // And restores a preserved draft when the ask is opened again.
        #expect(detail.contains("restoreDraft()") && detail.contains("model.preservedDraft(requestID:"))
    }

    @Test func theDetailScreenReadsThePipelineRecordFirst() throws {
        let detail = try source("Alfonso/Asks/AskDetailView.swift")

        // The detail screen selects among the opened request, fetched detail,
        // and live record, so live updates refresh an already-open screen.
        #expect(detail.contains("model.currentRecord(opened: ask, detail: detail)"))
    }

    // MARK: The root

    @Test func theToastHostRidesAboveTheHomeScreen() throws {
        let root = try source("Alfonso/Navigation/RootViewController.swift")
        #expect(root.contains("final class RootViewController"))

        let host = root.components(separatedBy: "onOpen: { [weak self] route in")
        try #require(host.count > 1, """
            nothing hosts the toast view, so the pipeline's announcements \
            have nowhere to appear
            """)
        // The toast's View button hands its ask to the same held link a
        // tapped notification uses, and uncovers the home screen.
        #expect(host[1].prefix(300).contains("router.links.ask.value = NotificationTapRouting(claim: .ask(route.ask.requestID))"))
        #expect(host[1].prefix(200).contains("uncoverHome()"))
    }

    // MARK: The push arrival paths

    @Test func theBackgroundHandlerFeedsThePipeline() throws {
        let delegate = try source("Alfonso/Push/PushAppDelegate.swift")
        #expect(delegate.contains("class PushAppDelegate"))

        // Scan only the silent handler, so the foreground handler cannot
        // satisfy the check on its behalf.
        let handler = try PushWakeWiringTests().silentPushHandlerBody(delegate)
        #expect(handler.contains("switch SilentPushRoute(plaintext: plaintext)"))
        #expect(handler.contains("return await Self.handleLiveEvent(event) { askID in"))
    }

    @Test func theForegroundPresentationFeedsThePipeline() throws {
        let delegate = try source("Alfonso/Push/PushAppDelegate.swift")

        // The visible kinds arrive through willPresent while the app is open;
        // the banner shows AND the pipeline learns of the change. Both halves
        // must hold: a banner alone informs without navigating, and a
        // pipeline delivery alone would hide the system banner.
        let presentation = try #require(
            delegate.range(of: "willPresent notification"),
            "the presentation handler is gone")
        let afterPresentation = delegate[presentation.lowerBound...]
        #expect(afterPresentation.contains("LiveEvent.fromSealedPlaintext"))
        #expect(afterPresentation.contains("[.banner, .sound]"))
    }

    // MARK: The poll source

    @Test func theListPollDeliversItsDiffToThePipeline() throws {
        let model = try source("Alfonso/Projects/ProjectsViewModel.swift")
        #expect(model.contains("class ProjectsViewModel"))

        #expect(model.contains("AskPollDiff.events(before: previous, after: current,"), """
            the list poll no longer feeds the pipeline; a change only a poll \
            can see would never reach the screens
            """)
        #expect(model.contains("liveHub.deliver(event)"))
    }
}
