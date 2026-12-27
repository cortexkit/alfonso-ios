import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct AskPageReferenceTests {
    private static let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/ask", isDirectory: true)
    private static let artifacts = UIKitComparison.ReviewArtifacts(area: "ask").folder
    /// The pages draw an ask's age against this clock. The pinned prefrontal sample records were asked two seconds into
    /// 1970, so against the real clock their age label grows by a day every day. The references were captured on
    /// 27 Nov 2026, when that label read "20784d", so the page renders at noon UTC that day.
    private static let captureDay = Date(timeIntervalSince1970: 1_795_780_800)

    private enum State: String, CaseIterable {
        case loading, gone, offline, pending, noOptions, stakes, clarification, evidence
        case answered, delivering, dismissed, cancelled, proceeded, form, formChoices
        case ownAnswer, unknownKind, earlierRounds, recordedRounds, longMarkdown
    }

    @Test func askAccessibilityAndRenderMatrix() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let key = try #require(scene.keyWindow)
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let usesSceneWindow = size.width != 402
        let window = usesSceneWindow ? key : UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let previous = window.rootViewController
        let previousStyle = window.overrideUserInterfaceStyle
        let previousSize = window.traitOverrides.contains(UITraitPreferredContentSizeCategory.self)
            ? window.traitOverrides.preferredContentSizeCategory : nil
        defer {
            if usesSceneWindow { window.rootViewController = previous }
            else {
                window.isHidden = true
                window.rootViewController = nil
                key.makeKey()
            }
            window.overrideUserInterfaceStyle = previousStyle
            if let previousSize { window.traitOverrides.preferredContentSizeCategory = previousSize }
            else { window.traitOverrides.remove(UITraitPreferredContentSizeCategory.self) }
        }
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        let geometries = ["402x874", "820x1180", "1180x820"]
        try #require(geometries.contains(geometry), "Unsupported reference geometry: \(geometry)")
        try await requireSwiftUIAccessibility(in: window)
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            for state in State.allCases {
                window.traitOverrides.preferredContentSizeCategory = .large
                let name = "\(state.rawValue)-\(geometry)-\(style == .light ? "light" : "dark")"
                do { try await capture(state, name: name, in: window) }
                catch is ExpectationFailedError { continue }
            }
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            let name = "offline-\(geometry)-\(style == .light ? "light" : "dark")-axl"
            try await capture(.offline, name: name, in: window)
        }
    }

    private func requireSwiftUIAccessibility(in window: UIWindow) async throws {
        let label = "Application accessibility check"
        window.rootViewController = UIHostingController(rootView: Text(label))
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(650))
        let snapshot = try UIKitComparison.capture(window)
        try #require(snapshot.accessibility.contains { $0.label == label }, """
            Application accessibility is off on this simulator. Enable it with
            xcrun simctl spawn <udid> defaults write com.apple.Accessibility ApplicationAccessibilityEnabled -bool true
            and repeat for AccessibilityEnabled, then restart the simulator.
            """)
    }

    private func fixture(_ state: State) throws -> AskRequest {
        switch state {
        case .form, .formChoices: return try AskFormVectors.record("kinds_get")
        case .ownAnswer: return try OwnAnswerVectors.open("single")
        case .unknownKind: return try AskFormVectors.record("unknown_kind_get")
        case .earlierRounds: return try AskFormVectors.record("two_round_open_get")
        case .recordedRounds: return try OwnAnswerVectors.answered("multi")
        case .longMarkdown: return try JSONDecoder().decode(AskRequest.self, from: AskPageLaunchFixture.record())
        default: break
        }
        var record: [String: Any] = [
            "requestID": "ask_reference", "askerSessionID": "ses_ask_reference", "question": "Review the release plan?",
            "askedAt": 4_102_444_800_000 as Int64,
        ]
        if state != .noOptions {
            record["options"] = [["label": "Proceed", "detail": "Publish the release notes."], ["label": "Wait"]]
        }
        switch state {
        case .stakes:
            record["blocking"] = true
            record["materialDamage"] = true
            record["reversibility"] = 0.1
            record["urgency"] = "high"
            record["context"] = "The **release notes** are ready."
            record["whyItMatters"] = "QA relies on the published notes."
            record["scope"] = "Release documentation only."
            record["defaultDecision"] = "Wait"
        case .clarification:
            record["thread"] = [
                ["who": "user", "text": "Has QA reviewed it?", "atMs": 4_102_444_800_000 as Int64],
                ["who": "agent", "text": "**Yes**, including the examples.", "atMs": 4_102_444_860_000 as Int64],
                ["who": "other", "text": "Review confirmed.", "atMs": 4_102_444_920_000 as Int64],
            ]
        case .evidence:
            record["answerPhotos"] = true
            record["attachments"] = [
                ["kind": "link", "title": "Documentation", "mime": "text/html", "url": "https://example.org/notes"],
                ["kind": "link", "title": "Missing address", "mime": "text/html"],
                ["index": 0, "title": "Release notes.md", "mime": "text/markdown", "byteCount": 540],
                ["title": "Missing identity", "mime": "application/octet-stream"],
            ]
        case .answered, .delivering:
            record["answeredAt"] = 4_102_444_850_000 as Int64
            record["answer"] = "Proceed"
            if state == .answered { record["resolution"] = "delivered" }
        case .dismissed, .cancelled:
            record["canceledAt"] = 4_102_444_850_000 as Int64
            record["resolution"] = state == .dismissed ? "dismissed" : "execution_completed"
            if state == .dismissed { record["answer"] = "The notes were already published." }
        case .proceeded:
            record["autoProceededAt"] = 4_102_444_850_000 as Int64
        default: break
        }
        return try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: record))
    }

    private func capture(_ state: State, name: String, in window: UIWindow) async throws {
        let ask = try fixture(state)
        let client = LiveUpdateTestClient(recordJSON: state == .gone ? "null" :
            String(decoding: try JSONEncoder().encode(ask), as: UTF8.self))
        if state == .offline { await client.setFailGets(true) }
        if state == .loading { await client.holdGets() }
        let environment = AppEnvironment(managementClient: client, transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
        let model = environment.projects.askEngine
        if state == .ownAnswer {
            model.syncFormDraft(with: ask)
            model.setFormValue(.own("Ship the web build alone"), question: "pick", requestID: ask.requestID)
        }
        let initial = [.loading, .gone, .offline].contains(state) ? nil : ask
        let host = AskRecordScreen(requestID: ask.requestID, engine: model, initial: initial, computerNames: ["Studio"],
            environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive, locale: Locale(identifier: "en_US"),
            now: { Self.captureDay })
        let navigation = UINavigationController(rootViewController: UIViewController())
        navigation.setNavigationBarHidden(true, animated: false)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(250))
        navigation.pushViewController(host, animated: false)
        try await Task.sleep(for: .milliseconds(650))
        if [.formChoices, .ownAnswer, .unknownKind, .earlierRounds].contains(state), let scroll = scroller(in: host.view) {
            let distance = max(0, min(130, scroll.contentSize.height - scroll.bounds.height))
            scroll.setContentOffset(CGPoint(x: 0, y: distance), animated: false)
            try await Task.sleep(for: .milliseconds(100))
        }
        // The system places a text's own element for VoiceOver a moment after the text, on a slow machine later than all of the waits above.
        try #require(await WatchTestSupport.eventually { UIKitComparison.accessibility(in: window).allSatisfy { $0.frame?.isEmpty == false } })
        let capture = try UIKitComparison.capture(window)
        if state == .loading { await client.releaseGets() }
        let labels = capture.accessibility.compactMap(\.label)
        try #require(labels.contains("Close"), "Unready \(name): \(labels); attached=\(host.view.window === window), key=\(window.isKeyWindow), hidden=\(window.accessibilityElementsHidden)")
        if let initial, ![.formChoices, .ownAnswer, .unknownKind, .earlierRounds].contains(state) {
            try #require(labels.contains { $0.localizedCaseInsensitiveContains(initial.question) }, "Unready \(name): \(labels)")
        }
        assertVisibleControlsHit(in: host.view, window: window, name: name)
        let review = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("diff"),
            referencePNGFolder: Self.artifacts.appendingPathComponent("before"))
        if ProcessInfo.processInfo.environment["ALFONSO_WRITE_ASK_REVIEW"] == "1" {
            let after = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("after"))
            try after.writeReferencePNG(capture.png, named: name)
            try capture.writeAccessibility(to: after.folder, named: name)
        }
        let differences = try UIKitComparison.compare(window, referenceIn: Self.references, named: name,
                                                        review: review, capture: capture)
        #expect(differences.isEmpty, "\(name): \(differences.joined(separator: "; "))")
    }

    private func scroller(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        return view.subviews.lazy.compactMap { scroller(in: $0) }.first
    }

    @Test func equalInputDoesNotReconfigureThePage() throws {
        let ask = try fixture(.form)
        let model = AskListViewModel(client: LiveUpdateTestClient())
        let fixed = Date(timeIntervalSince1970: 4_102_444_800)
        let page = AskDetailView(model: model, ask: ask, now: { fixed })
        page.loadViewIfNeeded()
        let before = page.viewsReconfigured
        #expect(before > 0)
        page.refreshContent()
        #expect(page.viewsReconfigured == before)
    }

    @Test func theHeavyProfileKeepsTheFormAndAddsTheFullDiscussion() throws {
        let evidence = try AskPageProfileInput.heavyEvidence()
        let light = try JSONDecoder().decode(AskRequest.self, from: AskPageLaunchFixture.record())
        let heavy = try JSONDecoder().decode(AskRequest.self, from: AskPageLaunchFixture.record(evidence: evidence))
        #expect(light.context == heavy.context)
        #expect(heavy.context?.split(whereSeparator: \.isWhitespace).count == 2_000)
        #expect(light.attachments?.count == 6)
        #expect(AskForm.currentRound(of: heavy)?.questions.count == 6)
        #expect(heavy.attachments?.count == 12)
        #expect(heavy.attachments?.filter { $0.index == nil && $0.kind != AskAttachment.linkKind }.count == 1)
        let turns = try #require(heavy.thread)
        #expect(turns.count == 40)
        #expect(turns.enumerated().allSatisfy { $0.element.who == ($0.offset.isMultiple(of: 2) ? "agent" : "user") })
        let withPhotos = turns.filter { $0.attachments?.isEmpty == false }
        #expect(withPhotos.count == 10)
        #expect(withPhotos.allSatisfy { (1...2).contains($0.attachments?.count ?? 0) })
        let sampleIndex = try #require(withPhotos.first?.attachments?.first?.index)
        let payload = try JSONDecoder().decode(AskAttachmentPayload.self, from: #require(evidence.replies[sampleIndex]))
        #expect(payload.data.flatMap { UIImage(data: $0) } != nil)
        let flag = AskPageLaunchFixture.argument
        #expect(AskPageProfileVariant.selected(from: [flag], launchArgument: flag) == .light)
        #expect(AskPageProfileVariant.selected(from: [flag, "heavy"], launchArgument: flag) == .heavy)
    }

    @Test func theDistantThreadIsMeasuredWithoutMountingItsRows() async throws {
        let evidence = try AskPageProfileInput.heavyEvidence()
        let record = try AskPageLaunchFixture.record(evidence: evidence)
        let ask = try JSONDecoder().decode(AskRequest.self, from: record)
        let model = AskListViewModel(client: LiveUpdateTestClient())
        let page = AskDetailView(model: model, ask: ask, sceneState: .foregroundInactive)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; prior?.makeKey() }
        window.layoutIfNeeded()
        let thread = try #require(page.clarificationThreadView)
        try #require(await WatchTestSupport.eventually { thread.preparedRowCount == 40 })
        #expect(thread.mountedRowCount == 0)
        #expect(thread.rowsBuilt == 0)
        let position = thread.convert(thread.bounds, to: page.scroll).minY
        page.scroll.setContentOffset(CGPoint(x: 0, y: position), animated: false)
        try #require(await WatchTestSupport.eventually { thread.mountedRowCount > 0 })
        #expect(thread.mountedRowCount < 40)
        #expect(page.clarificationThreadView === thread)
        page.scroll.setContentOffset(.zero, animated: false)
        #expect(thread.mountedRowCount == 0)
    }

    @Test func theLongBodyKeepsEveryParagraphReachableWithoutMountingAllLabels() async throws {
        let record = try AskPageLaunchFixture.record()
        let ask = try JSONDecoder().decode(AskRequest.self, from: record)
        let page = AskDetailView(model: AskListViewModel(client: LiveUpdateTestClient()), ask: ask,
                                 sceneState: .foregroundInactive)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; prior?.makeKey() }
        window.layoutIfNeeded()
        let body = try #require(page.paragraphViews.first)
        try #require(await WatchTestSupport.eventually { body.preparedParagraphCount == 200 })
        let elements = try (0..<body.accessibilityElementCount()).map { index in
            try #require(body.accessibilityElement(at: index) as? UIAccessibilityElement)
        }
        #expect(elements.count == 200)
        #expect(elements.allSatisfy { $0.accessibilityLabel == "Review release notes and verify the project remains ready today." })
        #expect(elements.map { $0.accessibilityFrame.minY } == elements.map { $0.accessibilityFrame.minY }.sorted())
        #expect((1..<100).contains(body.mountedParagraphCount))
        let last = try #require(elements.last)
        #expect(last.accessibilityFrame.minY > window.bounds.maxY)
        last.accessibilityElementDidBecomeFocused()
        #expect(page.scroll.contentOffset.y > 1_000)
        #expect(last.accessibilityFrame.minY < window.bounds.maxY)
        #expect((1..<100).contains(body.mountedParagraphCount))
    }

    @Test func distantEvidenceIsReachableBeforeAnyAttachmentControlsAreMade() async throws {
        let input = try AskPageProfileInput.heavyEvidence()
        let ask = try JSONDecoder().decode(AskRequest.self, from: AskPageLaunchFixture.record(evidence: input))
        let page = AskDetailView(model: AskListViewModel(client: LiveUpdateTestClient()), ask: ask,
                                 sceneState: .foregroundInactive)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; prior?.makeKey() }
        window.layoutIfNeeded()
        let rows = try #require(page.evidenceRowsView)
        try #require(await WatchTestSupport.eventually {
            rows.preparedRowCount == 12 && page.paragraphViews.first?.preparedParagraphCount == 200
        })
        #expect(rows.rowsBuilt == 0)
        let elements = try #require(rows.accessibilityElements as? [UIAccessibilityElement])
        #expect(elements.filter { $0.accessibilityTraits.contains(.button) }.count == 12)
        let link = try #require(elements.first { $0.accessibilityLabel == "Open Release checklist in the browser" })
        #expect(link.accessibilityTraits.contains(.link))
        let missing = try #require(elements.first { $0.accessibilityLabel == "Open Missing identity" })
        #expect(missing.accessibilityTraits.contains(.notEnabled))
        #expect(!missing.accessibilityActivate())
        let first = try #require(elements.first)
        first.accessibilityElementDidBecomeFocused()
        #expect(page.scroll.contentOffset.y > 1_000)
        #expect(rows.mountedRowCount > 0)
    }

    @Test func aShownProblemRelaysAfterDynamicTypeChanges() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let client = LiveUpdateTestClient()
        await client.setFailGets(true)
        let environment = AppEnvironment(managementClient: client, transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
        let page = AskRecordScreen(requestID: "dynamic-ask", engine: environment.projects.askEngine, computerNames: ["Studio"],
            environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
        window.traitOverrides.preferredContentSizeCategory = .large
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; prior?.makeKey() }
        func titleFrame() -> CGRect? {
            window.layoutIfNeeded()
            return UIKitComparison.accessibility(in: window).first { $0.label == "Can't reach Studio" }?.frame
        }
        try #require(await WatchTestSupport.eventually { titleFrame() != nil })
        let regular = try #require(titleFrame())
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        #expect(await WatchTestSupport.eventually { (titleFrame()?.height ?? 0) > regular.height })
        #expect(window.rootViewController === page)
    }

    @Test func theVisibleSilenceClockUpdatesWithoutRebuildingThePage() async throws {
        let raw = #"{"requestID":"ask_clock","question":"Proceed?","askedAt":1000,"defaultDecision":"Wait","silencePolicy":{"waitUntil":4120000190000}}"#
        let ask = try JSONDecoder().decode(AskRequest.self, from: Data(raw.utf8))
        let model = AskListViewModel(client: LiveUpdateTestClient(recordJSON: raw))
        var now = Date(timeIntervalSince1970: 4_120_000_000)
        let page = AskDetailView(model: model, ask: ask, sceneState: .foregroundInactive, now: { now },
                                 locale: Locale(identifier: "en_US"))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; prior?.makeKey() }
        window.layoutIfNeeded()
        func countdown() -> String? {
            UIKitComparison.accessibility(in: window).compactMap(\.label).first { $0.hasPrefix("Auto-proceeds ") }
        }
        let before = try #require(countdown())
        let reconfigurations = page.viewsReconfigured
        now = now.addingTimeInterval(61)
        #expect(await WatchTestSupport.eventually { countdown().map { $0 != before } == true })
        #expect(page.viewsReconfigured == reconfigurations)
    }

    /// A page left open past the deadline says what one opened then says, and
    /// never counts back up.
    @Test func theVisibleSilenceClockEndsAtItsDeadline() async throws {
        let raw = #"{"requestID":"ask_clock_end","question":"Proceed?","askedAt":1000,"defaultDecision":"Wait","silencePolicy":{"waitUntil":4120000190000}}"#
        let ask = try JSONDecoder().decode(AskRequest.self, from: Data(raw.utf8))
        let model = AskListViewModel(client: LiveUpdateTestClient(recordJSON: raw))
        var now = Date(timeIntervalSince1970: 4_120_000_189)
        var clockReads = 0
        let page = AskDetailView(model: model, ask: ask, sceneState: .foregroundInactive, now: {
            clockReads += 1
            return now
        }, locale: Locale(identifier: "en_US"))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; prior?.makeKey() }
        window.layoutIfNeeded()
        func labels() -> [String] { UIKitComparison.accessibility(in: window).compactMap(\.label) }
        #expect(labels().contains("Auto-proceeds 1 second from now"))
        let reconfigurations = page.viewsReconfigured

        now = now.addingTimeInterval(121)
        let passed = "Silence deadline passed — may auto-proceed at any moment."
        #expect(await WatchTestSupport.eventually { labels().contains(passed) })
        #expect(!labels().contains(where: { $0.hasPrefix("Auto-proceeds ") }))
        #expect(page.viewsReconfigured == reconfigurations)

        // The clock ticks each second, so a running one would read the time
        // again within this wait.
        let reads = clockReads
        try await Task.sleep(for: .milliseconds(1_500))
        #expect(clockReads == reads)
    }

    private func assertVisibleControlsHit(in root: UIView, window: UIWindow, name: String) {
        var reached = 0
        func verify(_ view: UIView, visible: CGRect) {
            guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return }
            let frame = view.convert(view.bounds, to: window)
            let center = CGPoint(x: frame.midX, y: frame.midY)
            let editable = (view as? UITextView)?.isEditable == true
            if ((view as? UIControl)?.isEnabled == true || editable), visible.contains(center), !frame.isEmpty {
                let hit = window.hitTest(center, with: nil)
                #expect(hit === view || hit?.isDescendant(of: view) == true,
                        "\(name): \(view.accessibilityLabel ?? String(describing: type(of: view))) did not take a tap at \(center)")
                reached += 1
            }
            let childVisible = view.clipsToBounds ? visible.intersection(frame) : visible
            guard !childVisible.isEmpty else { return }
            for subview in view.subviews { verify(subview, visible: childVisible) }
        }
        verify(root, visible: window.bounds)
        #expect(reached > 0, "\(name) did not exercise any tap targets")
    }
}

/// Wraps a native ask component for tests that render it alongside other views.
@MainActor struct AskSubviewFixture: UIViewRepresentable {
    let content: UIView
    var owner: UIViewController? = nil

    init(_ content: UIView, owner: UIViewController? = nil) {
        self.content = content
        self.owner = owner
    }

    func makeUIView(context: Context) -> UIView { content }
    func updateUIView(_ view: UIView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        uiView.sizeThatFits(CGSize(width: proposal.width ?? 366, height: .greatestFiniteMagnitude))
    }
}

@MainActor struct AskScreenFixture: UIViewControllerRepresentable {
    let controller: UIViewController
    init(_ controller: UIViewController) { self.controller = controller }
    func makeUIViewController(context: Context) -> UIViewController { controller }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}

@MainActor func renderAskSubview(_ view: UIView, width: CGFloat, style: UIUserInterfaceStyle = .light,
                                background: UIColor = AgentPagePalette.UIColors.paper) throws -> UIImage {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let prior = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    let controller = UIViewController()
    let size = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    window.overrideUserInterfaceStyle = style
    window.frame = CGRect(origin: .zero, size: size)
    window.rootViewController = controller
    controller.view.backgroundColor = background
    controller.view.addSubview(view)
    view.frame = CGRect(origin: .zero, size: size)
    window.makeKeyAndVisible()
    defer { window.isHidden = true; window.rootViewController = nil; prior?.makeKey() }
    controller.view.layoutIfNeeded()
    view.layoutIfNeeded()
    let format = UIGraphicsImageRendererFormat()
    format.scale = 2
    return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
}
