import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The pure rules for where a run's chart opens and when "What's running" shows.
@MainActor
struct WorkGraphOpeningRuleTests {
    private func node(_ id: String, _ state: WorkGraphState, parents: [String] = [],
                      runState: WorkerRunState? = nil) -> WorkGraphNode {
        WorkGraphNode(id: id, kind: "execution", label: id, state: state, parents: parents, runState: runState)
    }

    @Test func onlyRunningAndAnswerWaitingStepsCount() {
        let running = node("legacy", .running)
        let explicitRunning = node("running", .running, runState: WorkerRunState(state: "running", sinceMs: 1_000))
        let answer = node("answer", .running,
                          runState: WorkerRunState(state: "waiting", sinceMs: 1_000, waitingOn: "answer"))
        for qualifying in [running, explicitRunning, answer] {
            #expect(WorkGraphOpening.isRunningOrWaitingForAnswer(qualifying))
            let drawn = WorkGraphPresentation.step(qualifying, now: Date(timeIntervalSince1970: 10)).state
            #expect(drawn == .running || drawn == .waitingForAnswer)
        }

        let excluded = [
            node("research", .running, runState: WorkerRunState(state: "waiting", sinceMs: 1_000, waitingOn: "research")),
            node("otherWait", .running, runState: WorkerRunState(state: "waiting", sinceMs: 1_000, waitingOn: "tool")),
            node("pausedRun", .running, runState: WorkerRunState(state: "paused", sinceMs: 1_000)),
            node("pending", .pending),
            node("paused", .paused),
            node("review", .delivered),
            node("done", .done),
            node("failed", .failed),
            node("cancelled", .cancelled),
            node("skipped", .skipped),
            node("unknown", .unknown("later")),
        ]
        for node in excluded {
            #expect(!WorkGraphOpening.isRunningOrWaitingForAnswer(node), "\(node.id) must not count as running")
        }
    }

    @Test func topmostChoiceRunningWaitingSeveralAndNone() {
        // A chain done -> answer-waiting -> running picks the higher answer-waiting step.
        let chain = [
            node("a", .done), node("b", .running, parents: ["a"],
                                   runState: WorkerRunState(state: "waiting", sinceMs: 1, waitingOn: "answer")),
            node("c", .running, parents: ["b"]),
        ]
        #expect(WorkGraphOpening.topmostRunningStep(in: WorkGraphLayout(nodes: chain), nodes: chain) == "b")

        // Several in one layer: the leftmost of them in that layer.
        let fan = [
            node("root", .done),
            node("left", .running, parents: ["root"]),
            node("right", .running, parents: ["root"]),
            node("later", .running, parents: ["left"]),
        ]
        #expect(WorkGraphOpening.topmostRunningStep(in: WorkGraphLayout(nodes: fan), nodes: fan) == "left")
        let fanDoneLeft = [
            node("root", .done),
            node("left", .done, parents: ["root"]),
            node("right", .running, parents: ["root"]),
        ]
        #expect(WorkGraphOpening.topmostRunningStep(in: WorkGraphLayout(nodes: fanDoneLeft), nodes: fanDoneLeft) == "right")

        // None: research waits, review waits, pauses and not-started steps leave the top.
        let none = [
            node("n0", .done), node("n1", .pending, parents: ["n0"]), node("n2", .paused, parents: ["n1"]),
            node("n3", .delivered, parents: ["n2"]), node("n4", .running, parents: ["n3"],
                runState: WorkerRunState(state: "waiting", sinceMs: 1, waitingOn: "research")),
        ]
        #expect(WorkGraphOpening.topmostRunningStep(in: WorkGraphLayout(nodes: none), nodes: none) == nil)
    }

    @Test func openingOffsetForNoneAndSmallGraphsStaysAtTop() {
        let insets = UIEdgeInsets(top: 12, left: 20, bottom: 8, right: 0)
        let top = WorkGraphOpening.contentOffset(
            for: nil, viewportSize: CGSize(width: 400, height: 700), zoom: 1,
            contentSize: CGSize(width: 2_000, height: 5_000), insets: insets,
            baseOffset: CGPoint(x: 120, y: 900))
        #expect(top.y == -12)
        #expect(top.x == 120)

        // A graph smaller than the viewport never scrolls into empty space.
        let smallTarget = CGRect(x: 40, y: 360, width: 178, height: 92)
        let small = WorkGraphOpening.contentOffset(
            for: smallTarget, viewportSize: CGSize(width: 400, height: 700), zoom: 1,
            contentSize: CGSize(width: 420, height: 520), insets: .zero,
            baseOffset: CGPoint(x: 0, y: 0))
        #expect(small.y == 0)
        #expect(smallTarget.maxY - small.y <= 700)
    }

    @Test func positionSitsInUpperThirdNearEndAndAtAnyZoom() {
        let viewport = CGSize(width: 400, height: 800)
        // Mid-chart at zoom 1: card top lands a quarter down the viewport, inside its upper third.
        let target = CGRect(x: 100, y: 1_500, width: 178, height: 92)
        let mid = WorkGraphOpening.contentOffset(
            for: target, viewportSize: viewport, zoom: 1,
            contentSize: CGSize(width: 800, height: 8_000), insets: .zero, baseOffset: .zero)
        let midTopOnScreen = target.minY - mid.y
        #expect(abs(midTopOnScreen - 200) < 0.001)
        #expect(midTopOnScreen >= 0 && midTopOnScreen <= viewport.height / 3)

        // Zoomed in and zoomed out: the card's on-screen position accounts for zoom.
        for zoom: CGFloat in [0.5, 0.65, 1.5, 2] {
            let scaledSize = CGSize(width: 800 * zoom, height: 8_000 * zoom)
            let offset = WorkGraphOpening.contentOffset(
                for: target, viewportSize: viewport, zoom: zoom,
                contentSize: scaledSize, insets: .zero, baseOffset: .zero)
            let topOnScreen = target.minY * zoom - offset.y
            #expect(abs(topOnScreen - 200) < 0.001, "zoom \(zoom) put card top at \(topOnScreen)")
        }

        // Near the end: clamped so the bottom of the chart is not pulled past the viewport.
        let nearEnd = CGRect(x: 100, y: 4_780, width: 178, height: 92)
        let endOffset = WorkGraphOpening.contentOffset(
            for: nearEnd, viewportSize: viewport, zoom: 1,
            contentSize: CGSize(width: 800, height: 5_000), insets: .zero, baseOffset: .zero)
        #expect(endOffset.y == CGFloat(4_200), "the chart's end at the screen's end")
        let endTopOnScreen = nearEnd.minY - endOffset.y
        #expect(endTopOnScreen >= 0 && nearEnd.maxY - endOffset.y <= viewport.height)
    }

    @Test func sidewaysKeepsVisibleTargetOrCentresOffscreenTarget() {
        let viewport = CGSize(width: 400, height: 800)
        let content = CGSize(width: 3_000, height: 8_000)
        let visibleTarget = CGRect(x: 120, y: 2_000, width: 178, height: 92)
        let kept = WorkGraphOpening.contentOffset(
            for: visibleTarget, viewportSize: viewport, zoom: 1,
            contentSize: content, insets: .zero, baseOffset: CGPoint(x: 50, y: 900))
        #expect(kept.x == 50, "already-visible target sideways should not move")

        let farRight = CGRect(x: 2_400, y: 2_000, width: 178, height: 92)
        let moved = WorkGraphOpening.contentOffset(
            for: farRight, viewportSize: viewport, zoom: 1,
            contentSize: content, insets: .zero, baseOffset: CGPoint(x: 50, y: 900))
        #expect(abs((farRight.midX - moved.x) - viewport.width / 2) < 0.001)
    }

    @Test func buttonVisibilityFollowsAnyRunningStepOnScreen() {
        let visible = CGRect(x: 0, y: 1_000, width: 400, height: 600)
        let above = CGRect(x: 20, y: 100, width: 178, height: 92)
        let below = CGRect(x: 20, y: 2_000, width: 178, height: 92)
        let inside = CGRect(x: 20, y: 1_200, width: 178, height: 92)
        let straddlingTop = CGRect(x: 20, y: 980, width: 178, height: 40)

        #expect(!WorkGraphOpening.showsWhatsRunning(runningFrames: [], visibleRect: visible))
        #expect(WorkGraphOpening.showsWhatsRunning(runningFrames: [above, below], visibleRect: visible))
        #expect(!WorkGraphOpening.showsWhatsRunning(runningFrames: [above, inside, below], visibleRect: visible))
        #expect(!WorkGraphOpening.showsWhatsRunning(runningFrames: [above, straddlingTop], visibleRect: visible))
        #expect(!WorkGraphOpening.showsWhatsRunning(runningFrames: [above], visibleRect: .zero))
    }
}

private struct OpeningStepSpec {
    let id: String
    let state: String
    let parents: [String]
    var waitingOn: String? = nil
}

private func openingGraphData(version: String, rootState: String = "running",
                              specs: [OpeningStepSpec]) throws -> Data {
    let nodes: [[String: Any]] = specs.map { spec in
        var dict: [String: Any] = [
            "id": spec.id, "kind": "execution", "label": spec.id,
            "state": spec.state, "parents": spec.parents,
        ]
        if let waitingOn = spec.waitingOn {
            dict["runState"] = ["state": "waiting", "sinceMs": 1_700_000_000_000, "waitingOn": waitingOn]
        }
        return dict
    }
    let graph: [String: Any] = [
        "id": "ct_opening", "kind": "campaign", "title": "A day of work",
        "state": rootState, "version": version, "nodes": nodes,
    ]
    return try JSONSerialization.data(withJSONObject: graph)
}

/// A chain of `count` layers where `overrides` replaces a layer's state and
/// optional run-state wait reason.
private func chainData(version: String, count: Int,
                       overrides: [Int: (state: String, waitingOn: String?)]) throws -> Data {
    let specs = (0..<count).map { index -> OpeningStepSpec in
        let override = overrides[index]
        return OpeningStepSpec(id: "s\(index)", state: override?.state ?? "done",
                               parents: index == 0 ? [] : ["s\(index - 1)"],
                               waitingOn: override?.waitingOn)
    }
    return try openingGraphData(version: version, specs: specs)
}

final class WorkGraphOpeningClient: ManagementClient, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data

    init(data: Data) { self.data = data }

    func setData(_ data: Data) { lock.withLock { self.data = data } }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        lock.withLock { data }
    }
}

@MainActor
private final class FocusRecorder {
    var elements: [Any?] = []
}

@MainActor
private struct HostedOpeningChart {
    let margin: CGFloat = 20
    let window: UIWindow
    let previousKeyWindow: UIWindow?
    let controller: WorkGraphViewController
    let model: WorkGraphModel
    let scroll: ChartScrollView
    let canvas: WorkGraphCanvas

    func layout() {
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        scroll.layoutIfNeeded()
    }

    func cardTopInViewport(_ id: String) throws -> CGFloat {
        let origin = try #require(model.drawing?.origins[id])
        return (origin.y + margin) * scroll.zoomScale - scroll.contentOffset.y
    }

    func buttonInAccessibilityElements() -> Bool {
        let button = controller.whatsRunningButton
        return (controller.view.accessibilityElements ?? []).contains { ($0 as? UIView) === button }
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        previousKeyWindow?.makeKey()
    }

    static func host(client: any ManagementClient, reduceMotion: Bool = true,
                     focus: FocusRecorder = FocusRecorder(),
                     size: CGSize = CGSize(width: 393, height: 852)) throws -> HostedOpeningChart {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let route = WorkGraphRoute(computerKey: nil, workID: "ct_opening", title: "Run", tint: .neutral)
        let controller = WorkGraphViewController(
            route: route, client: client, computerName: nil, sceneState: .background,
            reduceMotion: { reduceMotion }, focusElement: { element in focus.elements.append(element) },
            openStep: { _ in nil })
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        let scroll = try #require(controller.view.subviews.compactMap { $0 as? ChartScrollView }.first)
        let canvas = try #require(scroll.chart as? WorkGraphCanvas)
        return HostedOpeningChart(window: window, previousKeyWindow: previous, controller: controller,
                                  model: try #require(controller.model), scroll: scroll, canvas: canvas)
    }
}

/// Hosted checks on `WorkGraphViewController`: opening at what runs, the
/// button's life and press, and staying still under the reader.
@MainActor
@Suite(.serialized)
struct WorkGraphOpeningScreenTests {
    @Test func opensAtTopmostRunningOrAnswerWaitingStepInUpperThird() async throws {
        var overrides: [Int: (state: String, waitingOn: String?)] = [:]
        for index in 0..<30 { overrides[index] = ("done", nil) }
        overrides[8] = ("running", "answer")
        overrides[9] = ("running", nil)
        let client = WorkGraphOpeningClient(data: try chainData(version: "1", count: 30, overrides: overrides))
        let host = try HostedOpeningChart.host(client: client)
        defer { host.close() }

        await host.model.poll()
        host.controller.refresh()
        host.layout()

        let top = try host.cardTopInViewport("s8")
        #expect(abs(top - host.scroll.bounds.height / 4) < 2, "card top in viewport \(top), height \(host.scroll.bounds.height)")
        #expect(top >= 0 && top <= host.scroll.bounds.height / 3)
        #expect(host.canvas.cardView(for: "s8") != nil, "opened-at card should be mounted")
        #expect(host.controller.whatsRunningButton.isHidden, "a running step is on screen, so the button hides")
        #expect(!host.buttonInAccessibilityElements())
    }

    @Test func opensAtTopWhenNothingRunsOrWaitsForAnAnswer() async throws {
        var overrides: [Int: (state: String, waitingOn: String?)] = [:]
        for index in 0..<16 { overrides[index] = ("done", nil) }
        overrides[2] = ("pending", nil)
        overrides[4] = ("paused", nil)
        overrides[6] = ("delivered", nil)
        overrides[8] = ("running", "research")
        overrides[10] = ("running", "tool")
        let client = WorkGraphOpeningClient(data: try chainData(version: "1", count: 16, overrides: overrides))
        let host = try HostedOpeningChart.host(client: client)
        defer { host.close() }

        await host.model.poll()
        host.controller.refresh()
        host.layout()

        #expect(abs(host.scroll.contentOffset.y - (-host.scroll.contentInset.top)) < 1,
                "opened at y \(host.scroll.contentOffset.y) instead of the top")
        #expect(host.controller.whatsRunningButton.isHidden)
    }

    @Test func buttonComesAndGoesAndPressJumpsAndFocusesUnderReduceMotion() async throws {
        var initial: [Int: (state: String, waitingOn: String?)] = [:]
        for index in 0..<36 { initial[index] = (index < 28 ? "done" : "pending", nil) }
        let client = WorkGraphOpeningClient(data: try chainData(version: "1", count: 36, overrides: initial))
        let focus = FocusRecorder()
        let host = try HostedOpeningChart.host(client: client, reduceMotion: true, focus: focus)
        defer { host.close() }

        await host.model.poll()
        host.controller.refresh()
        host.layout()
        let button = host.controller.whatsRunningButton
        #expect(button.isHidden)
        #expect(button.accessibilityLabel == "What's running")
        #expect(button.accessibilityTraits.contains(.button))

        // A step deep below starts running: the button appears while none is on screen.
        var runningBelow = initial
        runningBelow[26] = ("running", nil)
        client.setData(try chainData(version: "2", count: 36, overrides: runningBelow))
        await host.model.poll()
        host.controller.refresh()
        host.layout()
        let topBeforePress = try host.cardTopInViewport("s26")
        #expect(topBeforePress >= host.scroll.bounds.height)
        #expect(!button.isHidden && button.isUserInteractionEnabled)
        #expect(host.buttonInAccessibilityElements())
        let safe = host.controller.view.safeAreaLayoutGuide.layoutFrame
        #expect(button.frame.maxY <= safe.maxY - 1, "button must stand clear of the home bar")
        #expect(button.frame.minX >= safe.minX && button.frame.maxX <= safe.maxX)

        // With Reduce Motion, a press lands at the step at once and focuses it.
        button.sendActions(for: .touchUpInside)
        let topAfterPress = try host.cardTopInViewport("s26")
        #expect(abs(topAfterPress - host.scroll.bounds.height / 4) < 2)
        #expect(button.isHidden && !host.buttonInAccessibilityElements())
        #expect(focus.elements.count == 1)
        #expect((focus.elements.last as? UIView) === host.canvas.cardView(for: "s26"))

        // Scrolling away from all running steps brings the button back.
        host.scroll.scrollViewWillBeginDragging(host.scroll)
        host.scroll.setContentOffset(CGPoint(x: host.scroll.contentOffset.x, y: 0), animated: false)
        host.layout()
        #expect(!button.isHidden)

        // Once nothing runs or waits for an answer, the button goes and stays away.
        client.setData(try chainData(version: "3", count: 36, overrides: initial))
        await host.model.poll()
        host.controller.refresh()
        host.layout()
        #expect(button.isHidden && !host.buttonInAccessibilityElements())
    }

    @Test func firstGraphArrivingLaterOpensAtRunningStepUnlessTouched() async throws {
        var overrides: [Int: (state: String, waitingOn: String?)] = [:]
        for index in 0..<30 { overrides[index] = ("done", nil) }
        overrides[24] = ("running", nil)
        let data = try chainData(version: "1", count: 30, overrides: overrides)

        // Untouched until the first answer arrives: takes the opening position then.
        let untouchedClient = GatedWorkGraphClient()
        let untouched = try HostedOpeningChart.host(client: untouchedClient)
        defer { untouched.close() }
        let firstPoll = Task { await untouched.model.poll() }
        await untouchedClient.waitForCalls(1)
        untouchedClient.reply(0, with: data)
        await firstPoll.value
        untouched.controller.refresh()
        untouched.layout()
        let untouchedTop = try untouched.cardTopInViewport("s24")
        #expect(abs(untouchedTop - untouched.scroll.bounds.height / 4) < 2)

        // Touched before the first answer: the page stays where the reader left it.
        let touchedClient = GatedWorkGraphClient()
        let touched = try HostedOpeningChart.host(client: touchedClient)
        defer { touched.close() }
        let secondPoll = Task { await touched.model.poll() }
        await touchedClient.waitForCalls(1)
        touched.scroll.scrollViewWillBeginDragging(touched.scroll)
        touchedClient.reply(0, with: data)
        await secondPoll.value
        touched.controller.refresh()
        touched.layout()
        #expect(abs(touched.scroll.contentOffset.y - (-touched.scroll.contentInset.top)) < 2)
        let touchedTop = try touched.cardTopInViewport("s24")
        #expect(touchedTop > touched.scroll.bounds.height / 3)
    }

    @Test func refreshAfterScrollingAndZoomingMovesNothing() async throws {
        var initial: [Int: (state: String, waitingOn: String?)] = [:]
        for index in 0..<30 { initial[index] = ("done", nil) }
        initial[18] = ("running", nil)
        let client = WorkGraphOpeningClient(data: try chainData(version: "1", count: 30, overrides: initial))
        let host = try HostedOpeningChart.host(client: client)
        defer { host.close() }

        await host.model.poll()
        host.controller.refresh()
        host.layout()
        let initialTop = try host.cardTopInViewport("s18")
        #expect(abs(initialTop - host.scroll.bounds.height / 4) < 2)

        // The reader zooms in and pans to a spot of their own.
        host.scroll.scrollViewWillBeginZooming(host.scroll, with: host.canvas)
        host.scroll.setZoomScale(1.25, animated: false)
        host.scroll.scrollViewWillBeginDragging(host.scroll)
        host.scroll.setContentOffset(CGPoint(x: host.scroll.contentOffset.x, y: 900), animated: false)
        host.layout()
        let offsetAfterTouch = host.scroll.contentOffset
        let zoomAfterTouch = host.scroll.zoomScale

        // A new answer makes a higher step run and lengthens the chart.
        var later = initial
        later[18] = ("done", nil)
        later[3] = ("running", nil)
        let specs = (0..<40).map { index in
            OpeningStepSpec(id: "s\(index)", state: later[index]?.state ?? "pending",
                            parents: index == 0 ? [] : ["s\(index - 1)"])
        }
        client.setData(try openingGraphData(version: "2", specs: specs))
        await host.model.poll()
        host.controller.refresh()
        host.layout()

        #expect(abs(host.scroll.contentOffset.x - offsetAfterTouch.x) < 1)
        #expect(abs(host.scroll.contentOffset.y - offsetAfterTouch.y) < 1)
        #expect(abs(host.scroll.zoomScale - zoomAfterTouch) < 0.001)
        let topOfNewRunning = try host.cardTopInViewport("s3")
        #expect(topOfNewRunning < 0, "page must not move to the new running step by itself")
        #expect(!host.controller.whatsRunningButton.isHidden, "button still reports the offscreen running step")
    }

    @Test func largestAccessibilityTextIsNotCutInButton() async throws {
        var initial: [Int: (state: String, waitingOn: String?)] = [:]
        for index in 0..<30 { initial[index] = ("done", nil) }
        initial[24] = ("running", nil)
        let client = WorkGraphOpeningClient(data: try chainData(version: "1", count: 30, overrides: initial))
        let host = try HostedOpeningChart.host(client: client)
        defer { host.close() }

        await host.model.poll()
        host.controller.refresh()
        host.layout()
        host.scroll.scrollViewWillBeginDragging(host.scroll)
        host.scroll.setContentOffset(CGPoint(x: host.scroll.contentOffset.x, y: 0), animated: false)
        host.layout()
        let button = host.controller.whatsRunningButton
        try #require(!button.isHidden)

        host.window.traitOverrides.preferredContentSizeCategory = .large
        host.layout()
        button.layoutIfNeeded()
        let largeFontSize = try #require(button.titleLabel?.font?.pointSize)

        host.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        host.layout()
        button.layoutIfNeeded()
        let label = try #require(button.titleLabel)
        let font = try #require(label.font)
        #expect(!button.isHidden)
        #expect(font.pointSize > largeFontSize, "button text did not scale with accessibility text size")
        #expect(label.numberOfLines == 0)
        #expect(label.lineBreakMode == .byWordWrapping)

        let text = button.configuration?.title ?? label.text ?? "What's running"
        let needed = PaperText.size(text, font: font, width: max(1, label.bounds.width))
        #expect(needed.height <= label.bounds.height + 1.5,
                "text needs \(needed.height)pt height, label has \(label.bounds.height)")
        #expect(button.bounds.insetBy(dx: -1, dy: -1).contains(label.frame),
                "label frame \(label.frame) escapes button bounds \(button.bounds)")
        let safe = host.controller.view.safeAreaLayoutGuide.layoutFrame
        #expect(button.frame.minX >= safe.minX && button.frame.maxX <= safe.maxX)
        #expect(button.frame.maxY <= safe.maxY - 1)
    }
}
