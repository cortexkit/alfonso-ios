import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct AgentWorkCardReferenceTests {
    private static let writeReview = ProcessInfo.processInfo.environment["ALFONSO_WRITE_WORK_CARD_REVIEW"] == "1"
    private static let fixture = TestFolders.fixtures
        .appendingPathComponent("uikit-port/agent-work-card", isDirectory: true)
    private static let artifacts = UIKitComparison.ReviewArtifacts(area: "agent-work-card").folder

    private enum State: String, CaseIterable {
        case running, waiting, paused, delivered, failed, tokenCounts, unreportedCounts, unreadableCounts, unlisted

        var status: String {
            switch self {
            case .running: "running"
            case .waiting: "waiting"
            case .paused: "paused"
            case .delivered, .tokenCounts, .unreportedCounts, .unreadableCounts, .unlisted: "delivered"
            case .failed: "failed"
            }
        }

        var expected: String {
            switch self {
            case .running: "Running"
            case .waiting: "Waiting"
            case .paused: "Owner review"
            case .delivered: "Delivered"
            case .failed: "Failed"
            case .tokenCounts, .unreportedCounts: "TOKENS · WHOLE SESSION"
            case .unreadableCounts: "Token use couldn't be read."
            case .unlisted: "This work is no longer listed."
            }
        }

        var readsCounts: Bool { self == .tokenCounts || self == .unreportedCounts || self == .unreadableCounts }
    }

    @Test
    func workCardReferenceMatrix() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry), "Unexpected geometry \(geometry)")
        let review = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("diff"),
            referencePNGFolder: Self.artifacts.appendingPathComponent("before"))
        let after = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("after"))
        for state in State.allCases {
            let model = AgentDetailsModel(agentID: "work-card-fixture", client: try client(state))
            await model.refresh()
            try #require((model.entry(id: "wi_work_card") != nil) == (state != .unlisted))
            for style in [UIUserInterfaceStyle.light, .dark] {
                for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                    let name = "agent-work-card-\(state.rawValue)-\(geometry)-\(style == .light ? "light" : "dark")"
                        + (category == .large ? "" : "-axxxl")
                    let sheet = AgentWorkCard(
                        entryID: "wi_work_card", entryKind: "mason", model: model, tint: .neutral,
                        loadSessionDetails: loader(state), openTranscript: { _ in {} })
                    try await withSheet(sheet, in: scene, style: style, category: category) { window in
                        let initial = UIKitComparison.accessibility(in: window)
                        if !initial.contains(where: { $0.label?.contains(state.expected) == true }), state.readsCounts,
                           let scroll = scrollView(in: sheet.view) {
                            scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height
                                - scroll.bounds.height + scroll.adjustedContentInset.bottom)), animated: false)
                            try await Task.sleep(for: .milliseconds(90))
                        }
                        let capture = try UIKitComparison.capture(window)
                        try #require(capture.accessibility.contains { $0.label?.contains(state.expected) == true },
                                     "\(name): \(capture.accessibility.map(\.label))")
                        let differences = try UIKitComparison.compare(window, referenceIn: Self.fixture,
                            named: name, review: review, capture: capture)
                        if Self.writeReview || !differences.isEmpty {
                            try after.writeReferencePNG(capture.png, named: name)
                            try capture.writeAccessibility(to: after.folder, named: name)
                        }
                        #expect(differences.isEmpty, "\(name): \(differences.joined(separator: "; "))")
                        if state == .tokenCounts, let scroll = scrollView(in: sheet.view) {
                            #expect(scroll.frame.maxY == sheet.view.bounds.maxY)
                            let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                            if bottom > 1 {
                                scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
                                window.layoutIfNeeded()
                                #expect(abs(scroll.contentOffset.y - bottom) <= 1)
                                let id = try #require(UIKitComparison.accessibility(in: window).first { $0.label == "wi_work_card" })
                                #expect(id.frame.map(window.bounds.intersects) == true)
                                if Self.writeReview {
                                    try after.writeReferencePNG(UIKitComparison.capture(window).png, named: "\(name)-bottom")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func bothWorkRoutesShowTheCardAndItsButtonsWork() async throws {
        let client = try client(.delivered, kind: "consult", fleet: BoardUITestComputer(lanes: [], agents: ["work-card-fixture"]))
        var routes: [WorkGraphRoute] = []
        let coordinator = HomeShellLiveCoordinator(client: client, pushGraph: { routes.append($0) }, fleetCache: nil)
        let home = HomeViewController(pageProvider: coordinator)
        coordinator.attach(to: home)
        _ = await coordinator.pollOnce()
        let id = "work-card-fixture"
        let details = try #require(coordinator.detailsController(for: id) as? AgentDetailsPageController)
        await details.source.details.refresh()
        let entry = try #require(details.source.details.entry(id: "wi_work_card"))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let previous = scene.keyWindow
        window.rootViewController = home
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        home.openDetails(id)
        details.perform(.tab(.work))
        let row = AgentDetailsRow.ID.work(entry.key, .finished)
        try #require(await WatchTestSupport.eventually { details.preparationSettled && details.rowIDs.contains(row) })
        let action = try #require(details.preparedRow(row)?.action)
        try await measureOpens(from: details, in: window, route: "Work tab") { details.perform(action) }
        try #require(await WatchTestSupport.eventually { routes.count == 5 })

        let chat = try #require(home.openChat(id))
        try #require(await WatchTestSupport.eventually { chat.isInView && chat.viewIfLoaded?.window === window })
        let wake = try #require(chat.linkScope.openWakeWorkItem)
        try await measureOpens(from: chat, in: window, route: "wake work") { wake(entry.id) }
        try #require(await WatchTestSupport.eventually { routes.count == 10 })
        #expect(routes.map(\.workID) == Array(repeating: entry.id, count: 10))
    }

    private func measureOpens(from presenter: UIViewController, in window: UIWindow, route: String,
                              open: () -> Void) async throws {
        var records: [ScreenOpenProbe.Measurement] = []
        for _ in 0..<5 { records.append(try await checkWorkOpen(from: presenter, in: window, open: open)) }
        let content = records.map { $0.contentShows * 1_000 }
        let longest = records.map { $0.longestIteration * 1_000 }
        print("WORK_CARD_OPEN \(route): content \(content) ms, median \(content.sorted()[2]) ms, longest \(longest.max() ?? 0) ms")
    }

    private func checkWorkOpen(from presenter: UIViewController, in window: UIWindow,
                               open: () -> Void) async throws -> ScreenOpenProbe.Measurement {
        let result = try await ScreenOpenProbe.measure(in: window, contentLabel: "Review the sync history", open: open)
        let sheet = try #require(presenter.presentedViewController as? AgentWorkCard)
        let presentation = try #require(sheet.sheetPresentationController)
        #expect(presentation.detents.map(\.identifier) == [.medium, .large])
        presentation.animateChanges { presentation.selectedDetentIdentifier = .large }
        try await Task.sleep(for: .milliseconds(500))
        func brief(in view: UIView) -> UITextView? {
            if let text = view as? UITextView, text.text.hasPrefix("Check how the sync history") { return text }
            return view.subviews.lazy.compactMap(brief).first
        }
        let folded = try #require(brief(in: sheet.view))
        #expect(folded.textContainer.maximumNumberOfLines == 6)
        try await press("Show all", in: sheet.view, window: window)
        #expect(control("Show all", in: sheet.view) == nil)
        let expanded = try #require(brief(in: sheet.view))
        #expect(expanded.textContainer.maximumNumberOfLines == 0)
        try await press("Show how it ran", in: sheet.view, window: window)
        try #require(await WatchTestSupport.eventually { presenter.presentedViewController == nil })
        return result
    }

    private func control(_ label: String, in view: UIView) -> UIControl? {
        if let control = view as? UIControl, control.accessibilityLabel == label || (control as? UIButton)?.currentTitle == label {
            return control
        }
        return view.subviews.lazy.compactMap { control(label, in: $0) }.first
    }

    /// Waits until a finger would reach the button: on a slow machine the sheet still grows when a part of a second is over.
    private func press(_ label: String, in view: UIView, window: UIWindow) async throws {
        let button = try #require(control(label, in: view))
        func isReached() -> Bool {
            window.layoutIfNeeded()
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
            let hit = window.hitTest(point, with: nil)
            return hit === button || hit?.isDescendant(of: button) == true
        }
        try #require(await WatchTestSupport.eventually { isReached() }, "nothing reaches \(label)")
        button.sendActions(for: .touchUpInside)
    }

    private func withSheet(_ sheet: UIViewController, in scene: UIWindowScene, style: UIUserInterfaceStyle,
                           category: UIContentSizeCategory, check: (UIWindow) async throws -> Void) async throws {
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        let root = UIViewController()
        root.view.backgroundColor = AgentPagePalette.UIColors.paper
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        sheet.modalPresentationStyle = .pageSheet
        sheet.sheetPresentationController?.detents = [.medium(), .large()]
        sheet.sheetPresentationController?.selectedDetentIdentifier = .large
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        root.present(sheet, animated: false)
        defer { root.dismiss(animated: false) }
        try await Task.sleep(for: .milliseconds(250))
        try await check(window)
    }

    private func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    private func client(_ state: State, kind: String = "mason", fleet: (any ManagementClient)? = nil) throws -> WorkCardFixtureClient {
        var entry: [String: Any] = [
            "id": "wi_work_card", "kind": kind, "status": state.status,
            "title": "Review the sync history", "model": "openai/gpt-6.1-sol", "variant": "high",
            "prompt": "Check how the sync history presents work.\n\nRead the running entry.\nInspect the model fields.\n"
                + "Check the usage rows.\nOpen the transcript.\nReview the summary.",
        ]
        if state == .paused { entry["pausedReason"] = "Owner review" }
        if state.status == "delivered" || state == .failed {
            entry["startedAtMs"] = 1_731_326_400_000
            entry["endedAtMs"] = 1_731_330_600_000
        }
        if state.status == "delivered" { entry["score"] = 8.5 }
        let body: [String: Any] = ["work": state == .unlisted ? [] : [entry], "timeline": ["events": []]]
        return WorkCardFixtureClient(result: try JSONSerialization.data(withJSONObject: body), fleet: fleet)
    }

    private func loader(_ state: State) -> (AgentWorkEntry) -> WorkSessionDetailsLoader? {
        { _ in
            switch state {
            case .tokenCounts:
                { try WorkSessionDetails.decode(Data(#"{"usage":{"inputTokens":14222,"cachedInputTokens":3600,"cacheWriteTokens":179,"outputTokens":812,"reasoningTokens":317,"steps":68,"unreportedSteps":3}}"#.utf8)) }
            case .unreportedCounts:
                { try WorkSessionDetails.decode(Data(#"{"usage":{}}"#.utf8)) }
            case .unreadableCounts: { throw ManagementCallError(message: "Fixture failure") }
            default: nil
            }
        }
    }
}

private struct WorkCardFixtureClient: ManagementClient {
    let result: Data
    let fleet: (any ManagementClient)?
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == "agent.details" { return result }
        if let fleet { return try await fleet.call(method: method, params: params) }
        throw ManagementCallError(message: "Unexpected fixture method: \(method)")
    }
}
