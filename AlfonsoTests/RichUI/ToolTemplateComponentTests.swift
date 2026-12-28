import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

extension EngineTests.ToolTemplateComponentTests {
    @Test func repeatedSlotLayoutsKeepTheAttachedLoadingAnimation() async throws {
        let box = try #require(await OccipitalEngine.shared.measureComponent(
            tree: ComponentSamples.tree(#"{"c":"Slot","p":{"width":"short","waiting":true},"k":[]}"#),
            width: 320, network: .unknown))
        var context = ToolComponentContext()
        context.nowMs = { 1_000 }
        context.timing = ToolSlotTiming(finishedAtMs: 1_000, loadingWindowMs: 5_000)
        var motionReduced = false
        context.reduceMotion = { motionReduced }
        let view = ToolSlotView(box: box.size, waiting: true, lines: 1, context: context, content: nil)
        view.layoutIfNeeded()
        let gradient = try #require(view.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first)
        let animation = try #require(gradient.animation(forKey: "loading"))
        #expect(gradient.animation(forKey: "loading") === animation)
        for _ in 0..<5 {
            view.setNeedsLayout()
            view.layoutIfNeeded()
            #expect(gradient.animation(forKey: "loading") === animation)
        }
        view.update(waiting: true, context: context, content: nil)
        #expect(gradient.animation(forKey: "loading") === animation)
        for style: UIUserInterfaceStyle in [.light, .dark] {
            view.overrideUserInterfaceStyle = style
            view.setNeedsLayout()
            view.layoutIfNeeded()
            #expect(gradient.animation(forKey: "loading") === animation)
        }
        motionReduced = true
        NotificationCenter.default.post(name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        #expect(gradient.animation(forKey: "loading") == nil)
        motionReduced = false
        NotificationCenter.default.post(name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        let resumed = try #require(gradient.animation(forKey: "loading"))
        #expect(resumed !== animation)
        NotificationCenter.default.post(name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        #expect(gradient.animation(forKey: "loading") === resumed)
        view.update(waiting: false, context: context, content: nil)
        #expect(gradient.animation(forKey: "loading") == nil)
    }

    @Test func openItemMeasuresAndWrapsTheLabelOfAnOpenableItem() throws {
        let node = try #require(RichJSON.parse(#"{"c":"OpenItem","p":{"id":"ask_01234567","label":"A question with enough words to wrap across several lines"},"k":[]}"#))
        let size = try #require(RichComponentViews.toolProseSize(node: node, width: 100))
        #expect(size.height > RichTextStyleTable.lineHeight(for: .body))
        var context = ToolComponentContext()
        context.profile = .page
        #expect(RichComponentViews.makeTool(node: node, box: .init(size: size, state: .ready), context: context) == nil)
        let links = ChatLinks()
        links.openAsk = { _ in }
        links.setWaitingAsks(["ask_01234567"])
        context.links = links
        let view = try #require(RichComponentViews.makeTool(node: node,
            box: RichMeasuredBox(size: size, state: .ready), context: context) as? ToolOpenItemView)
        view.layoutIfNeeded()
        #expect(view.label.text == "A question with enough words to wrap across several lines")
        #expect(view.label.frame.size == size)
        #expect(view.label.numberOfLines == 0)
        #expect(view.button?.accessibilityLabel == view.label.text)
    }

    @Test func toolBadgeKeepsItsWarningTone() throws {
        let node = try #require(RichJSON.parse(#"{"c":"Badge","p":{"tone":"warning","text":"Timed out"},"k":[]}"#))
        let view = try #require(RichComponentViews.makeTool(node: node,
            box: RichMeasuredBox(size: CGSize(width: 100, height: 24), state: .ready), context: ToolComponentContext()) as? RichComponentView)
        #expect(view.component == .badge(tone: .warning, label: "Timed out"))
    }

    @Test func confirmedFilesAndArtifactsUseTheConversationReader() async throws {
        let artifactID = "art_0123456789abcdef"
        let computer = LinkComputer(files: ["/work/a.swift": .exists(size: 3, modifiedAtMs: 0)],
            artifacts: [artifactID: ArtifactSummary(id: artifactID, title: "Report", kind: "file",
                mime: "text/plain", byteCount: 4, url: nil)])
        let links = ChatLinks()
        let scope = ChatLinkScope(client: computer, links: links)
        var opened: [ChatDocument] = []
        scope.openDocument = { document, _ in opened.append(document) }
        let targets: [ChatLinkTarget] = [.file(path: "/work/a.swift", line: 12), .artifact(id: artifactID)]
        scope.check(targets)
        for _ in 0..<20 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(30))
        var context = ToolComponentContext()
        context.links = links
        context.linkScope = scope
        for id in ["/work/a.swift:12", artifactID] {
            let view = ToolOpenItemView(box: CGSize(width: 200, height: 24), id: id, label: id, context: context)
            view.layoutIfNeeded()
            let button = try #require(view.button)
            #expect(view.hitTest(CGPoint(x: 10, y: 10), with: nil) === button)
            button.sendActions(for: .touchUpInside)
        }
        #expect(opened.count == 2)
        #expect(opened.first == .file(path: "/work/a.swift", line: 12, size: 3))
    }

    @Test func slotLooksRenderInBothAppearancesAtTheSameMeasuredHeight() async throws {
        let waitingTree = ComponentSamples.tree(#"{"c":"Slot","p":{"width":"short","lines":{"number":"2"},"waiting":true},"k":[]}"#)
        let filledTree = ComponentSamples.tree(#"{"c":"Slot","p":{"width":"short","lines":{"number":"2"}},"k":[{"c":"TextContent","p":{"text":"Done"},"k":[]}]}"#)
        let loadingBox = try #require(await OccipitalEngine.shared.measureComponent(tree: waitingTree, width: 320, network: .unknown))
        let filledBox = try #require(await OccipitalEngine.shared.measureComponent(tree: filledTree, width: 320, network: .unknown))
        #expect(loadingBox.size.height == filledBox.size.height)
        #expect(loadingBox.size.width == filledBox.size.width)
        var context = ToolComponentContext()
        context.nowMs = { 1_000 }
        context.timing = ToolSlotTiming(finishedAtMs: 1_000, loadingWindowMs: 5_000)
        context.reduceMotion = { true }
        let content = UIView(frame: CGRect(origin: .zero, size: filledBox.size))
        content.backgroundColor = RichPalette.ink
        let view = ToolSlotView(box: loadingBox.size, waiting: true, lines: 2, context: context, content: nil)
        for style: UIUserInterfaceStyle in [.light, .dark] {
            view.overrideUserInterfaceStyle = style
            func image() -> Data? {
                view.setNeedsLayout()
                view.layoutIfNeeded()
                return UIGraphicsImageRenderer(size: view.measuredSize).image { view.layer.render(in: $0.cgContext) }.pngData()
            }
            view.update(waiting: true, context: context, content: nil)
            let loading = try #require(image())
            context.timing.notKept = true
            view.update(waiting: true, context: context, content: nil)
            let notKept = try #require(image())
            view.update(waiting: false, context: context, content: content)
            let filled = try #require(image())
            #expect(loading != notKept)
            #expect(notKept != filled)
            #expect(view.frame.size == loadingBox.size)
            context.timing.notKept = false
        }
    }

    @Test func openItemActionUsesTheLibraryTree() async throws {
        let source = #"Opened <OpenItem id="ask_01234567" label="the question" />."#
        let result = await OccipitalEngine.shared.prepare(.toolTemplate(.init(
            source: Data(source.utf8), profile: .page, nowMs: 1_000, zone: "UTC")))
        #expect(result.legacyReason == nil)
        let tree = try #require(result.calls.first?.response)
        func findItem(_ node: RichJSON) -> RichJSON? {
            if node["c"]?.string == "OpenItem" { return node }
            return (node["k"]?.array ?? []).compactMap(findItem).first
        }
        let node = try #require(RichJSON.parse(tree)?["tree"].flatMap(findItem))
        #expect(ToolTemplateComponent(node: node) == .openItem(id: "ask_01234567", label: "the question"))
        let size = try #require(RichComponentViews.toolProseSize(node: node, width: 100))
        let box = RichMeasuredBox(size: size, state: .ready)
        var context = ToolComponentContext()
        #expect(RichComponentViews.makeTool(node: node, box: box, context: context) == nil)
        context.profile = .page
        #expect(RichComponentViews.makeTool(node: node, box: box, context: context) == nil)
        let links = ChatLinks()
        links.openAsk = { _ in }
        links.setWaitingAsks(["ask_01234567"])
        context.links = links
        let view = try #require(RichComponentViews.makeTool(node: node, box: box, context: context) as? ToolOpenItemView)
        #expect(view.label.text == "the question")
        #expect(view.button != nil)
        #expect(view.intrinsicContentSize == size)
    }

    @Test func openItemIsRejectedInToolRows() async {
        let result = await OccipitalEngine.isolatedForTesting().prepare(.toolTemplate(.init(
            source: Data("""
                <ToolHeader icon="question" title="Question" />
                <Slot width="fill">
                <OpenItem id="ask_01234567" label="the question" />
                </Slot>
                """.utf8),
            profile: .row, nowMs: 1_000, zone: "UTC")))
        #expect(ToolRowPreparer.usableTree(result) == nil)
    }

    @Test(arguments: ["<Elapsed start={1000} end={2000} />",
                      "Words <Elapsed start={1000} end={2000} /> <Agent id=\"unknown-agent\" /> <Model id=\"unknown-model\" />."])
    func elapsedIsAPageComponentEvenInsideASlot(_ content: String) async throws {
        let engine = OccipitalEngine.isolatedForTesting()
        let page = await engine.prepare(.toolTemplate(.init(
            source: Data(content.utf8), profile: .page, nowMs: 2_000, zone: "UTC")))
        let tree = try #require(ToolRowPreparer.usableTree(page))
        #expect(nodes(tree, named: "Elapsed").count == 1)
        let row = "<ToolHeader icon=\"terminal\" title=\"Command\" />\n<Slot width=\"fill\">\n\(content)\n</Slot>"
        let rejected = await engine.prepare(.toolTemplate(.init(
            source: Data(row.utf8), profile: .row, nowMs: 2_000, zone: "UTC")))
        #expect(rejected.legacyReason == .library(.rejected))
        #expect(ToolRowPreparer.usableTree(rejected) == nil)
    }

    @Test func elapsedUsesNativeClockAndStopsAtTheEnd() async throws {
        #expect(ToolElapsedView.text(start: 1_000, end: 3_662_000, nowMs: 999_999) == "1:01:01")
        #expect(ToolElapsedView.text(start: 1_000, end: nil, nowMs: 62_500) == "1:01")
        #expect(ToolElapsedView.text(start: 1_000, end: 62_500, nowMs: 999_999) == "1:01")
        #expect(ToolElapsedView.text(start: 2_000, end: nil, nowMs: 1_000) == "0:00")
        #expect(ToolElapsedView.text(start: nil, end: nil, nowMs: 1_000) == "—")
        let box = try #require(await OccipitalEngine.shared.measureComponent(
            tree: ComponentSamples.tree(#"{"c":"Elapsed","p":{"start":{"number":"1000"},"end":null},"k":[]}"#),
            width: 320, network: .unknown))
        var now = 1_000.0
        let view = ToolElapsedView(box: box.size, start: 1_000, end: nil, nowMs: { now })
        let stopped = ToolElapsedView(box: box.size, start: 1_000, end: 2_000, nowMs: { now })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        let host = UIViewController()
        window.rootViewController = host
        host.view.addSubview(view)
        host.view.addSubview(stopped)
        window.isHidden = false
        defer { window.isHidden = true }
        #expect(view.label.text == "0:00")
        now = 3_100
        try await Task.sleep(for: .milliseconds(1_100))
        #expect(view.label.text == "0:02")
        #expect(stopped.label.text == "0:01")
        #expect(view.frame.size == box.size)
    }

    @Test func agentUsesPhoneFleetAndFallsBackToRawID() {
        let directory = AgentCreatureDirectory()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { _ in UIColor.blue.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 10, height: 10)) }
        directory.update([.init(agentID: "agent-1", name: "Hazel", harness: "claude", session: "session-1", creature: image)])
        let known = ToolIdentityView(box: CGSize(width: 200, height: 24), agentID: "agent-1", directory: directory)
        #expect(known.label.text == "Hazel")
        #expect(known.creature.image === image)
        let unknown = ToolIdentityView(box: known.measuredSize, agentID: "unknown-id", directory: directory)
        #expect(unknown.label.text == "unknown-id")
        #expect(unknown.creature.image == nil)
    }

    /// A model row names the model in this phone's words until the computer's
    /// catalog answers, and keeps the same measured box when it does: the row
    /// was measured before this view existed, so a longer name truncates.
    @Test func modelUsesChatDetailsWordsUntilTheCatalogAnswers() async throws {
        let plain = ToolIdentityView(box: CGSize(width: 250, height: 24), modelID: "anthropic/claude-opus-5-5", names: nil)
        #expect(plain.label.text == "Opus 5.5 · Anthropic")

        let client = ModelNamesFakeClient()
        client.answer(.reply(Data(#"{"models":{"anthropic/claude-opus-5-5":{"name":"Claude Opus 5.5","provider":"Anthropic"}}}"#.utf8)))
        let store = ModelNamesStore(client: client)
        let withNames = ToolIdentityView(box: CGSize(width: 250, height: 24), modelID: "anthropic/claude-opus-5-5", names: store)
        #expect(withNames.label.text == "Opus 5.5 · Anthropic", "no answer has arrived yet")
        #expect(withNames.label.text != "Claude Opus 5.5", "the phone's own words are not the catalog's")
        let box = withNames.frame

        await store.load(["anthropic/claude-opus-5-5"])
        #expect(store.label(for: "anthropic/claude-opus-5-5") == "Claude Opus 5.5 · Anthropic")
        try await ModelNamesTestsHelpers.drain()
        #expect(withNames.label.text == "Claude Opus 5.5 · Anthropic")
        #expect(withNames.measuredSize == box.size)
        #expect(withNames.intrinsicContentSize == box.size)
        #expect(withNames.sizeThatFits(CGSize(width: 100, height: 24)) == box.size)
    }

    @Test func openItemUsesChatAskRulesAndRechecksBeforeOpening() throws {
        let links = ChatLinks()
        var opened: [String] = []
        links.openAsk = { opened.append($0) }
        links.setWaitingAsks(["ask_01234567"])
        var context = ToolComponentContext()
        context.links = links
        let view = ToolOpenItemView(box: CGSize(width: 200, height: 24), id: "ask_01234567", label: "the question", context: context)
        try #require(view.button).sendActions(for: .touchUpInside)
        #expect(opened == ["ask_01234567"])
        links.setWaitingAsks([])
        view.button?.sendActions(for: .touchUpInside)
        #expect(opened == ["ask_01234567"])
        view.refreshAction()
        #expect(view.button == nil)
        #expect(view.label.isHidden)
    }

    @Test func workItemsRequireAResolvedCardAndUnsupportedActionsStayInert() throws {
        var context = ToolComponentContext()
        var opened = 0
        context.workItemAction = { id in id == "wi_known" ? { opened += 1 } : nil }
        let box = RichMeasuredBox(size: CGSize(width: 200, height: 24), state: .ready)
        let known = ToolOpenItemView(box: box.size, id: "wi_known", label: "the work item", context: context)
        try #require(known.button).sendActions(for: .touchUpInside)
        #expect(opened == 1)
        for id in ["wi_unknown", "ask_99999999", "art_01234567", "/not/confirmed", "https://example.com", "unknown"] {
            let view = ToolOpenItemView(box: box.size, id: id, label: id, context: context)
            #expect(view.button == nil)
            #expect(view.label.text == id)
            #expect(view.label.isHidden)
        }
        for name in ["SetView", "Refresh", "Prefill", "OpenUrl"] {
            let node = try #require(RichJSON.parse("{\"c\":\"\(name)\",\"p\":{},\"k\":[]}"))
            #expect(RichComponentViews.makeTool(node: node, box: box, context: context) == nil)
        }
        #expect(opened == 1)
    }
}

extension EngineTests {
    @Suite("Tool template components")
    @MainActor
    struct ToolTemplateComponentTests {
        private func evaluated(_ source: String, view: String = "{}") async throws -> RichJSON {
            let result = await OccipitalEngine.shared.prepare(.toolTemplate(.init(
                source: Data(source.utf8), profile: .row, view: view, nowMs: 1_000, zone: "UTC")))
            #expect(result.legacyReason == nil)
            let response = try #require(result.calls.first?.response)
            let json = try #require(RichJSON.parse(response))
            return try #require(json["tree"])
        }

        private func nodes(_ node: RichJSON, named name: String) -> [RichJSON] {
            (node["c"]?.string == name ? [node] : []) + (node["k"]?.array ?? []).flatMap { nodes($0, named: name) }
        }

        private func measured(_ node: String, width: CGFloat = 320) async throws -> (RichJSON, RichMeasuredBox) {
            let tree = ComponentSamples.tree(node)
            let json = try #require(RichJSON.parse(node))
            let execution = await OccipitalEngine.shared.prepare(.measureTree(tree: tree,
                layout: RichComponentMeasure.layoutJSON(width: width, network: .unknown)))
            let response = execution.calls.first?.response ?? "no response"
            let box = try #require(RichComponentMeasure.box(from: response), "\(node): \(response)")
            return (json, box)
        }

        @Test func slotsUseTheirOwnEvaluatedNeeds() async throws {
            let source = ToolRowSamples.recordAndCompletion
            let tree = try await evaluated(source, view: #"{"record":{"outcome":"held"},"completion":null}"#)
            let slots = nodes(tree, named: "Slot")
            #expect(slots.count == 2)
            let record = try #require(slots.first.flatMap(ToolTemplateComponent.init))
            let completion = try #require(slots.last.flatMap(ToolTemplateComponent.init))
            #expect(record == .slot(waiting: false, lines: 1))
            #expect(completion == .slot(waiting: true, lines: 1))
            #expect(slots.last?["k"]?.array?.isEmpty == true)
            let timing = ToolSlotTiming(finishedAtMs: 1_000, loadingWindowMs: 5_000)
            #expect(timing.look(waiting: false, nowMs: 1_001) == .filled)
            #expect(timing.look(waiting: true, nowMs: 1_001) == .loading)
        }

        @Test func nullFinishedTimeIsNotKept() {
            #expect(ToolSlotTiming(loadingWindowMs: 5_000).look(waiting: true, nowMs: 1_000) == .notKept)
        }

        @Test func absentWindowIsNotKept() {
            #expect(ToolSlotTiming(finishedAtMs: 1_000).look(waiting: true, nowMs: 1_000) == .notKept)
        }

        @Test func exactWindowBoundaryIsNotKept() {
            let timing = ToolSlotTiming(finishedAtMs: 1_000, loadingWindowMs: 5_000)
            #expect(timing.look(waiting: true, nowMs: 5_999) == .loading)
            #expect(timing.look(waiting: true, nowMs: 6_000) == .notKept)
            #expect(timing.look(waiting: true, nowMs: 6_001) == .notKept)
        }

        @Test func reportedNotKeptIsStillNotKeptInsideTheWindow() {
            #expect(ToolSlotTiming(finishedAtMs: 1_000, loadingWindowMs: 5_000, notKept: true)
                .look(waiting: true, nowMs: 1_001) == .notKept)
        }

        @Test func negativeElapsedCountsAsZeroAndPresentValuesStillFill() {
            let timing = ToolSlotTiming(finishedAtMs: 2_000, loadingWindowMs: 5_000)
            #expect(timing.look(waiting: true, nowMs: 1_000) == .loading)
            #expect(timing.look(waiting: false, nowMs: 100_000) == .filled)
            #expect(ToolSlotTiming(finishedAtMs: 0, loadingWindowMs: 0).look(waiting: true, nowMs: 0) == .notKept)
            #expect(ToolSlotTiming(fillFailed: true).look(waiting: false, nowMs: 0) == .notKept)
        }

        @Test func aRecordedCallHasItsRecordAndNoCompletion() throws {
            let data = try ToolDisplaySamples.data("05-records.json")
            let envelope = try #require(ToolCallJSON.decode(String(decoding: data, as: UTF8.self)) as? [String: Any])
            let reply = ToolCallRecordsReply.decode(try #require(envelope["result"] as? [String: Any]))
            #expect(reply.calls["ck_edit"]?.record != nil)
            #expect(reply.calls["ck_edit"]?.completion == nil)
        }

        @Test func deadlineExpiresWithoutWatchTrafficAndLateContentStillFills() async throws {
            let (_, box) = try await measured(#"{"c":"Slot","p":{"width":"short","lines":{"number":"2"},"waiting":true},"k":[]}"#)
            var context = ToolComponentContext()
            context.timing = ToolSlotTiming(finishedAtMs: context.nowMs(), loadingWindowMs: 100)
            let view = ToolSlotView(box: box.size, waiting: true, lines: 2, context: context, content: nil)
            let original = view.frame
            #expect(view.look == .loading)
            try await Task.sleep(for: .milliseconds(200))
            #expect(view.look == .notKept)
            #expect(view.frame == original)
            let content = UILabel(frame: CGRect(origin: .zero, size: box.size))
            content.text = "Done"
            view.update(waiting: false, context: context, content: content)
            #expect(view.look == .filled)
            #expect(!content.isHidden)
            #expect(view.frame == original)
            #expect(view.intrinsicContentSize == box.size)
        }

        @Test func loadingMovesUnlessReduceMotionIsOn() async throws {
            let (_, box) = try await measured(#"{"c":"Slot","p":{"width":"short","waiting":true},"k":[]}"#)
            var context = ToolComponentContext()
            context.nowMs = { 1_000 }
            context.timing = ToolSlotTiming(finishedAtMs: 1_000, loadingWindowMs: 5_000)
            context.reduceMotion = { false }
            let view = ToolSlotView(box: box.size, waiting: true, lines: 1, context: context, content: nil)
            view.layoutIfNeeded()
            #expect(view.layer.sublayers?.contains { $0.animation(forKey: "loading") != nil } == true)
            context.reduceMotion = { true }
            view.update(waiting: true, context: context, content: nil)
            #expect(view.look == .loading)
            #expect(view.layer.sublayers?.allSatisfy { $0.animationKeys()?.isEmpty ?? true } == true)
            context.timing.notKept = true
            context.reduceMotion = { false }
            view.update(waiting: true, context: context, content: nil)
            #expect(view.look == .notKept)
            #expect(view.layer.sublayers?.allSatisfy { $0.animationKeys()?.isEmpty ?? true } == true)
        }

        @Test func allNewComponentsDrawAtLibrarySizesAndReplyComponentsStillWork() async throws {
            let samples = [
                #"{"c":"Slot","p":{"width":"short","waiting":true},"k":[]}"#,
                #"{"c":"Elapsed","p":{"start":{"number":"1000"},"end":{"number":"2000"}},"k":[]}"#,
                #"{"c":"Agent","p":{"id":"unknown-agent"},"k":[]}"#,
                #"{"c":"Model","p":{"id":"anthropic/claude-opus-5-5"},"k":[]}"#,
                #"{"c":"Badge","p":{"text":"Done"},"k":[]}"#,
            ]
            for width: CGFloat in [160, 320, 430] {
                for sample in samples {
                    let (node, box) = try await measured(sample, width: width)
                    let view = try #require(RichComponentViews.makeTool(node: node, box: box, context: ToolComponentContext()))
                    view.layoutIfNeeded()
                    #expect(view.frame.size == box.size)
                    #expect(view.intrinsicContentSize == box.size)
                    #expect(view.clipsToBounds)
                    for style: UIUserInterfaceStyle in [.light, .dark] {
                        view.overrideUserInterfaceStyle = style
                        let image = UIGraphicsImageRenderer(size: box.size).image { view.layer.render(in: $0.cgContext) }
                        #expect(image.size == box.size)
                    }
                }
            }
        }
    }
}
