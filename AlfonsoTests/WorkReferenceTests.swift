import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct WorkReferenceTests {
    private static let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/work")
    private static let artifacts = UIKitComparison.ReviewArtifacts(area: "work").folder

    private enum State: String, CaseIterable {
        case graphMissing, graphLoading, graphUnsupported, graphFailed, graphUnpaired, graphNotFound, graphInvalid
        case graphEmpty, graphFinished, graphLive, graphStale, transcriptMissing, transcriptLoading
        case transcriptEmpty, transcriptFailed, transcriptLoaded

        var witness: String {
            switch self {
            case .graphMissing: "This run can't be shown"
            case .graphLoading: "Reading how it ran"
            case .graphUnsupported: "doesn't show how runs went yet"
            case .graphFailed: "Couldn't read how this ran"
            case .graphUnpaired: "shows how this ran only to a phone"
            case .graphNotFound: "has no record of this run"
            case .graphInvalid: "couldn't understand the request for this run"
            case .graphEmpty: "0 of 0 done"
            case .graphFinished: "First survey, Done"
            case .graphLive: "Showing 25 of 27 steps"
            case .graphStale: "Couldn't refresh"
            case .transcriptMissing: "This transcript can't be opened"
            case .transcriptLoading: "Harbour transcript"
            case .transcriptEmpty: "No messages yet"
            case .transcriptFailed: "Conversation unavailable"
            case .transcriptLoaded: "Harbour field report"
            }
        }

        var graphReply: WorkGraphFixtureComputer.Reply? {
            switch self {
            case .graphLoading: .holding
            case .graphUnsupported: .unsupported
            case .graphFailed: .failed
            case .graphUnpaired: .refused(.operatorCarrierRequired)
            case .graphNotFound: .refused(.workNotFound)
            case .graphInvalid: .refused(.invalidRequest)
            case .graphEmpty: .graph(count: 0)
            case .graphFinished: .graph(count: 25)
            case .graphLive: .graph(count: 25, live: true, truncated: true)
            case .graphStale: .graph(count: 25, live: true)
            default: nil
            }
        }
    }

    @Test func workAccessibilityAndRenderMatrix() async throws {
        let environment = ProcessInfo.processInfo.environment
        let mode = environment["ALFONSO_WORK_CAPTURE"]
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try #require(scene.keyWindow)
        let previousController = window.rootViewController
        let previousStyle = window.overrideUserInterfaceStyle
        let previousSize = window.traitOverrides.contains(UITraitPreferredContentSizeCategory.self)
            ? window.traitOverrides.preferredContentSizeCategory : nil
        defer {
            window.rootViewController = previousController
            window.overrideUserInterfaceStyle = previousStyle
            if let previousSize { window.traitOverrides.preferredContentSizeCategory = previousSize }
            else { window.traitOverrides.remove(UITraitPreferredContentSizeCategory.self) }
        }
        try #require(PairedComputerList.load().isEmpty)
        func currentGeometry() -> String {
            let bounds = scene.effectiveGeometry.coordinateSpace.bounds
            return "\(Int(bounds.width))x\(Int(bounds.height))"
        }
        if let expected = environment["ALFONSO_WORK_GEOMETRY"] {
            for _ in 0..<60 where currentGeometry() != expected { try await Task.sleep(for: .milliseconds(50)) }
            try #require(currentGeometry() == expected)
        }
        let geometry = currentGeometry()
        let directory = Self.artifacts.appendingPathComponent("after")
        let pictures = UIKitComparison.ReviewArtifacts(folder: directory)
        let before = Self.artifacts.appendingPathComponent("before")
        let review = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("diff"),
            referencePNGFolder: mode == "after" ? before : nil)
        for style: UIUserInterfaceStyle in [.light, .dark] {
            window.overrideUserInterfaceStyle = style
            let selected = mode == "after" ? environment["ALFONSO_WORK_STATES"]?.split(separator: ",").map(String.init) : nil
            for state in State.allCases where selected?.contains(state.rawValue) ?? true {
                let sizes: [UIContentSizeCategory] = state.rawValue.hasPrefix("transcript")
                    && state != .transcriptMissing ? [.large, .accessibilityExtraLarge] : [.large]
                for size in sizes {
                    window.traitOverrides.preferredContentSizeCategory = size
                    let stem = "work-\(state.rawValue)-\(geometry)-\(style == .light ? "light" : "dark")"
                        + (size == .large ? "" : "-axl")
                    let root = UIViewController()
                    root.view.backgroundColor = AgentPagePalette.UIColors.paper
                    root.navigationItem.backButtonDisplayMode = .minimal
                    let navigation = RootNavigationController(rootViewController: root)
                    window.rootViewController = navigation
                    let controller: UIViewController
                    let graphComputer = state.graphReply.map(WorkGraphFixtureComputer.init)
                    if state.rawValue.hasPrefix("graph") {
                        controller = WorkGraphViewController(route: WorkGraphLaunchFixture.route,
                            client: graphComputer, computerName: "Studio", sceneState: .foregroundActive,
                            openStep: { $0.session == nil ? nil : {} })
                    } else {
                        let route = WorkTranscriptRoute(computerKey: "work-reference", harness: "broca",
                            session: "alfonso:bg_\(UUID().uuidString)", title: "Harbour transcript")
                        // As the router opens it: a worker's chat has no agent of its
                        // own until the directory names one, so no gear.
                        controller = WorkTranscriptViewController.make(route: route,
                            client: state == .transcriptMissing ? nil : TranscriptComputer(state: state),
                            levelWiring: .fixture(level: nil), pushPeerThread: { _ in })
                    }
                    navigation.pushViewController(controller, animated: false)
                    var seen: [UIKitComparison.Element] = []
                    var found = false
                    for _ in 0..<140 {
                        window.layoutIfNeeded()
                        seen = UIKitComparison.accessibility(in: window)
                        // The transcript's UIKit collection exposes its content on
                        // demand to VoiceOver, outside the window walker used here.
                        found = state == .transcriptLoaded ? hasTranscriptRows(in: controller.view)
                            : seen.contains(where: { $0.label?.contains(state.witness) == true })
                        if found { break }
                        if state == .graphStale, seen.contains(where: { $0.label == "First survey, Done" }) {
                            await graphComputer?.disconnect()
                        }
                        try await Task.sleep(for: .milliseconds(40))
                    }
                    #expect(found, "\(stem): missing \(state.witness); saw \(seen.compactMap(\.label).prefix(20))")
                    guard found else { continue }
                    try await Task.sleep(for: .milliseconds(160))
                    let capture = try mode == "after" ? UIKitComparison.capture(window) : nil
                    if let capture {
                        try capture.writeAccessibility(to: pictures.folder, named: stem)
                        try pictures.writeReferencePNG(capture.png, named: stem)
                    }
                    let transcriptViewport: CGRect? = state == .transcriptLoaded
                        ? (controller as? ConversationScreenController).map { $0.chat.view.convert($0.chat.view.bounds, to: window) }
                        : nil
                    let graphViewport = (controller as? WorkGraphViewController).flatMap { graph in
                        graph.view.subviews.first { $0 is ChartScrollView && !$0.isHidden }
                            .map { $0.convert($0.bounds, to: window) }
                    }
                    let select: (([UIKitComparison.Element]) -> [UIKitComparison.Element])? =
                        transcriptViewport.map { viewport in { visibleTranscript($0, in: viewport) } }
                        ?? graphViewport.map { viewport in { visibleOpeningGraph($0, in: viewport) } }
                    let differences = try UIKitComparison.compare(window, referenceIn: Self.references, named: stem,
                        review: review, capture: capture, allowTruncationOf: allowedOriginalTruncations(for: state),
                        select: select)
                    if !differences.isEmpty { print("Work \(stem): \(differences.joined(separator: "; "))") }
                    #expect(differences.isEmpty, "\(stem): \(differences.prefix(6).joined(separator: "; "))")
                    checkTaps(in: controller.view, window: window, clip: window.bounds, name: stem)
                    checkTaps(in: navigation.navigationBar, window: window, clip: window.bounds, name: stem)
                }
            }
        }
    }

    private func visibleTranscript(_ elements: [UIKitComparison.Element], in viewport: CGRect) -> [UIKitComparison.Element] {
        // UICollectionView can retain a different number of offscreen rows on
        // reattachment. Keep the bar and all transcript elements reaching the viewport.
        let chrome: Set<String> = ["Back", "Harbour transcript", ChatDetailGear.accessibilityLabel]
        return elements.filter { element in
            chrome.contains(element.label ?? "") || element.frame?.intersects(viewport) != false
        }.enumerated().map { order, element in
            var element = element
            element.readingOrder = order
            return element
        }
    }

    private func visibleOpeningGraph(_ elements: [UIKitComparison.Element], in viewport: CGRect) -> [UIKitComparison.Element] {
        // Keep the summary and navigation above the chart as well as every
        // element intersecting the opening viewport. Cards below it are lazy.
        elements.filter { element in
            guard let frame = element.frame else { return true }
            return frame.maxY <= viewport.minY || frame.intersects(viewport)
        }.enumerated().map { order, element in
            var element = element
            element.readingOrder = order
            return element
        }
    }

    private func allowedOriginalTruncations(for state: State) -> Set<String> {
        guard [.graphFinished, .graphLive, .graphStale].contains(state) else { return [] }
        // The source limits card titles to two lines and status to one. These
        // fixture strings already showed an ellipsis in the original cards.
        return ["Check the condition of the west harbour approach lights",
                "Done · Checked against the harbour survey", "Running · Checked against the harbour survey",
                "Failed · Checked against the harbour survey", "Waiting for review · Checked against the harbour survey",
                "Not started · Checked against the harbour survey", "Cancelled · Checked against the harbour survey",
                "Unknown · Checked against the harbour survey"]
    }

    @Test func unchangedLiveGraphDoesNotApplyOrReconfigure() async throws {
        let client = WorkGraphFixtureComputer(.graph(count: 200, live: true))
        let fixedClock = Date(timeIntervalSince1970: 1_800_000_000)
        let controller = WorkGraphViewController(route: WorkGraphLaunchFixture.route, client: client,
            computerName: nil, sceneState: .foregroundActive, clock: { fixedClock }, openStep: { _ in nil })
        controller.loadViewIfNeeded()
        controller.setSceneState(.background)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        let model = try #require(controller.model)
        await model.poll()
        controller.refresh()
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        let scroll = try #require(controller.view.subviews.compactMap { $0 as? ChartScrollView }.first)
        let canvas = try #require(scroll.chart as? WorkGraphCanvas)
        scroll.layoutIfNeeded()

        let drawing = try #require(model.drawing)
        let gutter: CGFloat = 20
        let overscan = WorkGraphGeometry.cardHeight + WorkGraphGeometry.layerGap
        let viewport = canvas.convert(scroll.bounds, from: scroll).insetBy(dx: -overscan, dy: -overscan)
        let expectedIDs = drawing.layout.layers.joined().filter { id in
            guard let origin = drawing.origins[id] else { return false }
            let frame = CGRect(x: origin.x + gutter, y: origin.y + gutter,
                               width: WorkGraphGeometry.cardWidth, height: WorkGraphGeometry.cardHeight)
            return frame.intersects(viewport)
        }
        try #require(!expectedIDs.isEmpty && expectedIDs.count < drawing.origins.count)
        let expectedLabels = expectedIDs.compactMap { drawing.stepByID[$0] }.map {
            WorkGraphPresentation.step($0, now: fixedClock, ownerName: nil, receivedAt: model.receivedAt[$0.id]).accessibilityLabel
        }
        let mounted = canvas.subviews.compactMap { $0 as? WorkGraphStepCard }
        try #require(mounted.compactMap(\.accessibilityLabel) == expectedLabels)
        let panelFrames = drawing.layout.groups.map { WorkGraphCanvas.frame(of: $0, in: drawing.layout) }
        let expectedScenery = (panelFrames + drawing.tiles.map(\.frame))
            .map { $0.offsetBy(dx: gutter, dy: gutter) }
            .filter { $0.intersects(viewport) }
        #expect(canvas.subviews.filter { !($0 is WorkGraphStepCard) }.map(\.frame) == expectedScenery)
        let snapshots = controller.snapshotsApplied
        let cards = controller.cardsConfigured
        let headers = controller.headersConfigured
        #expect(snapshots == 1)
        #expect(cards == expectedIDs.count)
        #expect(headers > 0)
        await model.poll()
        controller.refresh()
        #expect(await client.reads == 2)
        #expect(controller.snapshotsApplied == snapshots)
        #expect(controller.cardsConfigured == cards)
        #expect(controller.headersConfigured == headers)
    }

    @Test func chartFocusCanWalkEveryCardInBothDirections() async throws {
        let client = WorkGraphFixtureComputer(.graph(count: 200))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var opened: [String] = []
        let controller = WorkGraphViewController(route: WorkGraphLaunchFixture.route, client: client,
            computerName: nil, sceneState: .background, clock: { now }, openStep: { node in
                guard node.session != nil else { return nil }
                return { opened.append(node.id) }
            })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        let model = try #require(controller.model)
        await model.poll()
        controller.refresh()
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        let scroll = try #require(controller.view.subviews.compactMap { $0 as? ChartScrollView }.first)
        let canvas = try #require(scroll.chart as? WorkGraphCanvas)
        scroll.layoutIfNeeded()

        let drawing = try #require(model.drawing)
        let steps = try drawing.layout.layers.joined().map { id in
            let origin = try #require(drawing.origins[id])
            let node = try #require(drawing.stepByID[id])
            let frame = CGRect(x: origin.x + 20, y: origin.y + 20,
                               width: WorkGraphGeometry.cardWidth, height: WorkGraphGeometry.cardHeight)
            let label = WorkGraphPresentation.step(node, now: now, ownerName: nil,
                                                   receivedAt: model.receivedAt[id]).accessibilityLabel
            return (id: id, frame: frame, label: label, canOpen: node.session != nil)
        }
        try #require(steps.count == 200)
        let overscan = WorkGraphGeometry.cardHeight + WorkGraphGeometry.layerGap
        var firstMount: [String: WorkGraphStepCard] = [:]
        for (zoom, order) in [(scroll.zoomScale, steps), (CGFloat(1.25), Array(steps.reversed()))] {
            scroll.setZoomScale(zoom, animated: false)
            scroll.layoutIfNeeded()
            var focused: [String] = []
            for step in order {
                scroll.scrollRectToVisible(canvas.convert(step.frame, to: scroll), animated: false)
                scroll.layoutIfNeeded()
                let viewport = canvas.convert(scroll.bounds, from: scroll)
                let area = viewport.insetBy(dx: -overscan, dy: -overscan)
                let reachable = canvas.accessibilityElements?.compactMap { $0 as? WorkGraphStepCard } ?? []
                try #require(reachable.compactMap(\.accessibilityLabel) == steps.filter { $0.frame.intersects(area) }.map(\.label))
                let card = try #require(reachable.first { $0.frame == step.frame })
                #expect(card.superview === canvas && card.frame.intersects(viewport))
                if let original = firstMount[step.id] { #expect(card === original) }
                else { firstMount[step.id] = card }

                // The hosted test can request focus but does not run VoiceOver.
                UIAccessibility.post(notification: .layoutChanged, argument: card)
                focused.append(try #require(card.accessibilityLabel))
                #expect(card.accessibilityTraits == (step.canOpen ? .button : .staticText))
                let before = opened.count
                #expect(card.accessibilityActivate() == step.canOpen)
                #expect(Array(opened.dropFirst(before)) == (step.canOpen ? [step.id] : []))
            }
            #expect(focused == order.map(\.label))
        }
        #expect(controller.cardsConfigured == 200)
    }

    @Test func theLiveGraphUsesAnOpeningRelativeTickAndStopsWhenCovered() async throws {
        let client = WorkGraphFixtureComputer(.graph(count: 25, live: true))
        let ticks = TickGate()
        let fixedClock = Date(timeIntervalSince1970: 1_800_000_017)
        var clockReads = 0
        let controller = WorkGraphViewController(route: WorkGraphLaunchFixture.route, client: client,
            computerName: nil, sceneState: .foregroundActive, clock: {
                clockReads += 1
                return fixedClock
            }, sleep: { await ticks.wait($0) }, openStep: { _ in nil })
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)
        defer { controller.viewDidDisappear(false); ticks.advance() }
        try #require(await eventually { ticks.intervals.count == 1 })
        #expect(ticks.intervals == [.seconds(1)])
        let first = clockReads
        await Task.yield()
        #expect(clockReads == first)

        ticks.advance()
        try #require(await eventually { ticks.intervals.count == 2 })
        #expect(clockReads == first + 1)
        #expect(ticks.intervals == [.seconds(1), .seconds(1)])

        controller.viewDidDisappear(false)
        ticks.advance()
        await Task.yield()
        #expect(ticks.intervals.count == 2)
    }

    @Test func theShownTranscriptTitleScalesWithoutReopening() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        let route = WorkTranscriptRoute(computerKey: "work-reference", harness: "broca",
            session: "alfonso:bg_\(UUID().uuidString)", title: "Harbour transcript")
        let page = WorkTranscriptViewController.make(route: route, client: TranscriptComputer(state: .transcriptLoading),
            levelWiring: .fixture(level: nil), pushPeerThread: { _ in })
        let navigation = UINavigationController(rootViewController: UIViewController())
        window.traitOverrides.preferredContentSizeCategory = .large
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        navigation.pushViewController(page, animated: false)
        func titleWidth() -> CGFloat? {
            window.layoutIfNeeded()
            return UIKitComparison.accessibility(in: window).first { $0.label == route.title }?.frame?.width
        }
        try #require(await eventually { titleWidth() != nil })
        let initial = try #require(titleWidth())
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        #expect(await eventually { (titleWidth() ?? 0) > initial + 10 })
        #expect(navigation.topViewController === page)
    }

    private func eventually(_ ready: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if ready() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return ready()
    }

    @MainActor private final class TickGate {
        private(set) var intervals: [Duration] = []
        private var next: CheckedContinuation<Void, Never>?

        func wait(_ interval: Duration) async {
            intervals.append(interval)
            await withCheckedContinuation { next = $0 }
        }

        func advance() {
            let pending = next
            next = nil
            pending?.resume()
        }
    }

    private func checkTaps(in view: UIView, window: UIWindow, clip: CGRect, name: String) {
        guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return }
        let frame = view.convert(view.bounds, to: window)
        let visible = view.clipsToBounds ? clip.intersection(frame) : clip
        guard !visible.isEmpty else { return }
        if let control = view as? UIControl, control.isEnabled, !frame.isEmpty {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            if visible.contains(center) {
                let hit = window.hitTest(center, with: nil)
                #expect(hit === control || hit?.isDescendant(of: control) == true,
                        "\(name): \(control.accessibilityLabel ?? String(describing: type(of: control))) misses its center")
            }
        }
        for child in view.subviews { checkTaps(in: child, window: window, clip: visible, name: name) }
    }

    private func hasTranscriptRows(in view: UIView) -> Bool {
        if let list = view as? TranscriptCollectionView,
           list.visibleCells.contains(where: { $0 is TranscriptRowCell }) { return true }
        return view.subviews.contains(where: { hasTranscriptRows(in: $0) })
    }

    private struct TranscriptComputer: ModuleRoutingClient {
        let state: State
        private let chat: ChatListComputer
        var computerID: String? { "work-reference" }

        init(state: State) {
            self.state = state
            let reports: [ChatListSample] = state != .transcriptLoaded ? [] : (1...30).map { number in
                let words = "Harbour field report \(number). The approach lights are working."
                return number.isMultiple(of: 2) ? .passage(words, message: number) : .person(words, message: number)
            }
            // An empty chat has had no run, or the Simple view would speak of hidden work.
            chat = ChatListComputer(reports + [.chat(isWorking: false, reports.isEmpty ? ["lastRun": NSNull()] : [:])])
        }

        func isOperationAvailable(_ method: String) async -> Bool { true }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try await chat.call(method: method, params: params)
        }

        func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
            switch state {
            case .transcriptLoading: ScriptedWatch()
            case .transcriptFailed: throw ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
            default: try await chat.watch(method: method, params: params)
            }
        }

        // Only Chat Views is asked here.
        func isOperationAvailable(_ method: String, module: String) async -> Bool { true }
        func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
            try await call(method: method, params: params)
        }
        func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
            try await watch(method: method, params: params)
        }
    }
}
