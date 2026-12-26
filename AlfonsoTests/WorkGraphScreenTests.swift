import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Which work opens as a chart, what its card's button says, and where the
/// chart's steps are drawn.
@MainActor
struct WorkGraphScreenTests {
    @Test func tilesDoNotDrawEveryEdgeOnADeepGraph() {
        let nodes = (0..<180).map { step in
            WorkGraphNode(id: "n\(step)", kind: "execution", label: "Step", state: .running,
                          parents: step == 0 ? [] : ["n\(step - 1)"])
        }
        let layout = WorkGraphLayout(nodes: nodes)
        let drawing = WorkGraphDrawing(layout: layout)
        let first = drawing.tiles[0].links
        #expect(first.contains { $0.from.y == WorkGraphCanvas.cardHeight && !$0.dashed })
        #expect(!first.contains { $0.from.y > WorkGraphGeometry.tileSide })
        let visits = drawing.tiles.reduce(0) { $0 + $1.links.count }
        #expect(visits < 2 * layout.edges.count)
    }

    private func entry(kind: String, runner: String? = "broca") -> AgentWorkEntry {
        let session = runner.map { #", "session": {"runner": "\#($0)", "session": "ses_x"}"# } ?? ""
        let json = #"{"kind": "\#(kind)", "id": "ct_1", "title": "Review", "status": "running"\#(session)}"#
        return try! JSONDecoder().decode(AgentWorkEntry.self, from: Data(json.utf8))
    }

    @Test func consultsAndCampaignsOpenAsACharts() {
        #expect(WorkGraphRoute.opens(entry(kind: "consult")))
        #expect(WorkGraphRoute.opens(entry(kind: "spec_campaign")))
        #expect(!WorkGraphRoute.opens(entry(kind: "mason")))
        #expect(!WorkGraphRoute.opens(entry(kind: "sidekick")))
        #expect(!WorkGraphRoute.opens(entry(kind: "something_new")))
    }

    /// A consult or campaign never offers a transcript, even with a session:
    /// its chart is the way in, and each step opens its own.
    @Test func aChartedRunOffersItsChartNotATranscript() {
        #expect(AgentHistoryPresentation.opening(of: entry(kind: "consult"), running: false)
            == .init(title: "Show how it ran", symbol: "point.3.connected.trianglepath.dotted"))
        #expect(AgentHistoryPresentation.opening(of: entry(kind: "spec_campaign"), running: true)
            == .init(title: "Show how it's running", symbol: "point.3.connected.trianglepath.dotted"))
        #expect(AgentHistoryPresentation.opening(of: entry(kind: "mason"), running: false)
            == .init(title: "Open transcript", symbol: "text.bubble.fill"))
        #expect(AgentHistoryPresentation.opening(of: entry(kind: "mason"), running: true)
            == .init(title: "Open live transcript", symbol: "text.bubble.fill"))
    }

    /// Rows show prefrontal's short title; the card shows the full brief, which
    /// prefrontal's samples carry separately.
    @Test func cardsShowTheBriefUnderTheShortTitle() throws {
        let page = try AgentDetailsSampleTests.page("broca-work")
        let mason = try #require(page.work.first)
        #expect(AgentHistoryPresentation.title(of: mason) == "Fix retry handling")
        #expect(AgentHistoryPresentation.prompt(of: mason)
            == "Fix retry handling in the provider client. Keep the public API unchanged.")
    }

    /// A brief that's missing, blank, or after trimming exactly the title
    /// shown isn't shown.
    @Test func aBriefThatAddsNothingIsLeftOut() throws {
        func entry(title: String, prompt: String?) throws -> AgentWorkEntry {
            var object: [String: Any] = ["kind": "mason", "id": "wi_1", "title": title, "status": "done"]
            object["prompt"] = prompt
            return try JSONDecoder().decode(AgentWorkEntry.self, from: JSONSerialization.data(withJSONObject: object))
        }
        #expect(AgentHistoryPresentation.prompt(of: try entry(title: "Fix it", prompt: nil)) == nil)
        #expect(AgentHistoryPresentation.prompt(of: try entry(title: "Fix it", prompt: "  \n")) == nil)
        #expect(AgentHistoryPresentation.prompt(of: try entry(title: "Fix it", prompt: " Fix it ")) == nil)
        #expect(AgentHistoryPresentation.prompt(of: try entry(title: "Fix it", prompt: "Fix it now.")) == "Fix it now.")
    }

    /// "Show all" appears only when the brief runs past its folded lines.
    @Test func onlyALongBriefOffersShowAll() {
        #expect(!AgentWorkPrompt.isLong("One line."))
        #expect(!AgentWorkPrompt.isLong((1...6).map(String.init).joined(separator: "\n")))
        #expect(AgentWorkPrompt.isLong((1...7).map(String.init).joined(separator: "\n")))
        #expect(AgentWorkPrompt.isLong(String(repeating: "word ", count: 80)))
    }

    /// Only a step on a runner the phone reads transcripts from opens one.
    @Test func onlyAStepOnARunnerThePhoneReadsOpensATranscript() {
        #expect(WorkTranscriptRoute.opens(runner: "broca"))
        #expect(!WorkTranscriptRoute.opens(runner: "opencode"))
    }

    /// Each step sits in its layer at its x, so steps never overlap and a
    /// child is always below its parent. The chart opens centred on its
    /// first steps.
    @Test func stepsAreDrawnWhereTheLayoutPutsThem() throws {
        let graph = try WorkGraphSamples.graph("live-consult")
        let layout = WorkGraphLayout(nodes: graph.nodes)
        var origins: Set<String> = []
        for (id, position) in layout.positions {
            let origin = WorkGraphCanvas.origin(of: position)
            #expect(origins.insert("\(origin.x),\(origin.y)").inserted, "two steps share a place: \(id)")
            #expect(origin.x == CGFloat(position.x) * (WorkGraphCanvas.cardWidth + WorkGraphCanvas.columnGap))
            #expect(origin.y == CGFloat(position.layer) * (WorkGraphCanvas.cardHeight + WorkGraphCanvas.layerGap))
        }
        for edge in layout.edges {
            let parent = try #require(layout.positions[edge.parent])
            let child = try #require(layout.positions[edge.child])
            #expect(WorkGraphCanvas.origin(of: child).y > WorkGraphCanvas.origin(of: parent).y)
        }
        let size = WorkGraphCanvas.size(of: layout)
        // Four seats: four cards and three gaps wide, opening centred
        // between the second and third seats, under Classify and Gather.
        #expect(size.width == 4 * WorkGraphCanvas.cardWidth + 3 * WorkGraphCanvas.columnGap)
        #expect(WorkGraphCanvas.topCentre(of: layout) == size.width / 2)
        #expect(size.height == CGFloat(layout.layers.count) * WorkGraphCanvas.cardHeight
            + CGFloat(layout.layers.count - 1) * WorkGraphCanvas.layerGap)
    }

    /// The details page offers a chart for consults and campaigns, and the
    /// screen keeps its reads in its own task.
    @Test func theChartIsWiredFromTheDetailsPage() throws {
        let host = try Self.source("Alfonso/Home/HomeShellLiveHost.swift")
        #expect(host.contains("if WorkGraphRoute.opens(entry) {"))
        let root = try Self.source("Alfonso/Navigation/RootRouter.swift")
        #expect(root.contains("case let .workGraph(route)"))
        let screen = try Self.source("Alfonso/WorkGraph/WorkGraphViewController.swift")
        #expect(screen.contains("if let model, model.shouldPoll {"))
        #expect(screen.contains("polling?.cancel()"))
        // The chart zooms and pans, kept sideways on its first steps and
        // opened at the topmost running or answer-waiting step.
        #expect(screen.contains("scroll.openCentredOn = margin + WorkGraphCanvas.topCentre(of: drawing.layout)"))
        #expect(screen.contains("scroll.openingTargetFrame = WorkGraphOpening.topmostRunningStep(in: drawing.layout, nodes: graph.nodes)"))
        #expect(screen.contains("override func viewDidDisappear(_ animated: Bool)"))
        #expect(screen.contains("model?.setVisible(false)"))
        #expect(screen.contains("model?.setAppActive(state == .foregroundActive)"))
        #expect(root.contains("for case let page as WorkGraphViewController in navigation.viewControllers { page.setSceneState(state) }"))
    }

    private static func source(_ path: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(path), encoding: .utf8)
    }
}


/// How the chart opens and zooms, on the real scroll view in a window.
@MainActor
struct ZoomableChartTests {
    private func mounted(chart: CGSize, centredOn x: CGFloat) throws -> (UIWindow, ChartScrollView) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        let root = UIViewController()
        let scroll = ChartScrollView(chart: UIView())
        scroll.chartSize = chart
        scroll.openCentredOn = x
        root.view = scroll
        window.rootViewController = root
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        root.view.layoutIfNeeded()
        scroll.layoutIfNeeded()
        return (window, scroll)
    }

    /// A chart a little wider than the screen opens fitting its width, so
    /// nothing is cut off; a very wide one opens at the readable floor,
    /// centred on its first steps; a narrow one opens at reading size.
    @Test func theChartOpensFittedOrCentredOnItsFirstSteps() throws {
        // Compared outside the macro: inside #expect, a bare 400 / 414 is
        // worked out on its own, as whole numbers.
        let fitted: CGFloat = 400.0 / 414.0
        #expect(abs(ChartScrollView.openingZoom(chartWidth: 414, screenWidth: 400) - fitted) < 0.0001)
        #expect(ChartScrollView.openingZoom(chartWidth: 300, screenWidth: 400) == 1)
        #expect(ChartScrollView.openingZoom(chartWidth: 2_000, screenWidth: 400) == 0.65)

        let (window, scroll) = try mounted(chart: CGSize(width: 2_000, height: 3_000), centredOn: 1_200)
        defer { window.isHidden = true }
        #expect(abs(scroll.zoomScale - 0.65) < 0.001)
        let middle = (scroll.contentOffset.x + scroll.bounds.width / 2) / scroll.zoomScale
        #expect(abs(middle - 1_200) < 1, "opened centred on \(middle), not on the first steps")
        #expect(scroll.contentOffset.y <= 0, "opened below the chart's top")
    }

    /// A double tap shows the whole width, and another returns to reading
    /// size around the tapped point.
    @Test func aDoubleTapFitsTheWidthThenReturnsToReadingSize() throws {
        let (window, scroll) = try mounted(chart: CGSize(width: 1_200, height: 3_000), centredOn: 600)
        defer { window.isHidden = true }
        #expect(abs(scroll.minimumZoomScale - 400.0 / 1_200) < 0.001)
        scroll.toggleZoom(at: CGPoint(x: 600, y: 100), animated: false)
        #expect(abs(scroll.zoomScale - scroll.minimumZoomScale) < 0.001)
        scroll.toggleZoom(at: CGPoint(x: 900, y: 400), animated: false)
        #expect(abs(scroll.zoomScale - 1) < 0.001)
        let middle = scroll.contentOffset.x + scroll.bounds.width / 2
        #expect(abs(middle - 900) < 1, "didn't zoom in around the tapped point: \(middle)")
    }

    /// Links are drawn in squares no larger than one tile, covering the
    /// whole chart with no gap or overlap.
    @Test func linksAreDrawnInTilesCoveringTheChart() {
        let size = CGSize(width: 1_500, height: 3_500)
        let tiles = WorkGraphCanvas.tiles(for: size)
        #expect(tiles.count == 8)
        #expect(tiles.allSatisfy { $0.width <= WorkGraphCanvas.tileSide && $0.height <= WorkGraphCanvas.tileSide })
        #expect(tiles.reduce(0) { $0 + $1.width * $1.height } == size.width * size.height)
        #expect(tiles.map(\.maxX).max() == size.width && tiles.map(\.maxY).max() == size.height)
        #expect(WorkGraphCanvas.tiles(for: .zero).isEmpty)
    }
}
