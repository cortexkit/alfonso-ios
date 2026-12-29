import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Review images use the same Work tab and zooming graph views as the app,
/// with the pinned agent-details-v1 and work-graph-v1 fixture replies supplying
/// every work row and graph step.
@MainActor
@Suite(.serialized)
struct WorkTreeRenderTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_100)
    private let workNow = Date(timeIntervalSince1970: 1)
    private let width: CGFloat = 393

    @Test func exportsPausedWorkAndGraphsInLightAndDark() async throws {
        let suite = "paused-render-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AgentHistoryPreferences(defaults: defaults)
        let pausedNow = Date(timeIntervalSince1970: 600.7)
        let graphNow = Date(timeIntervalSince1970: 1_800_000_300)
        var shots: [(String, UIImage)] = []
        for (appearance, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let client = WorkTreeSampleClient([try WorkTreeTestsHelpers.agentReply("paused-work")])
            let source = try await AgentDetailsTestPage.source(client: client)
            let work = AgentDetailsPageController(source: source, preferences: preferences, openTranscript: { entry in
                guard entry.session != nil || WorkGraphRoute.opens(entry) else { return nil }
                return {}
            }, now: { pausedNow })
            shots.append(("paused-work-\(appearance)", try await snapshot(work, style: style, height: 1_200)))

            let graph = try WorkGraphSamples.graph("paused-campaign")
            let route = WorkGraphRoute(computerKey: "fixture", workID: graph.id, title: graph.title, tint: .neutral)
            let graphClient = RecordingWorkGraphClient(reply: try WorkGraphSamples.replyData("paused-campaign"))
            let screen = UINavigationController(rootViewController: WorkGraphViewController(route: route,
                client: graphClient, computerName: nil, sceneState: .foregroundActive, openStep: { _ in nil }))
            shots.append(("paused-campaign-\(appearance)", try await snapshot(screen, style: style, height: 852, verifyZoom: true)))

            let layout = WorkGraphLayout(nodes: graph.nodes)
            let paused = try #require(graph.nodes.first { $0.kind == "execution" && $0.state == .paused })
            let groupID = try #require(paused.group)
            let group = try #require(layout.groups.first { $0.groupID == groupID })
            let position = try #require(layout.positions[groupID])
            let header = CGRect(origin: WorkGraphCanvas.origin(of: position, in: layout),
                                size: CGSize(width: WorkGraphCanvas.cardWidth, height: WorkGraphCanvas.cardHeight))
            let focusFrame = WorkGraphCanvas.frame(of: group, in: layout).union(header).insetBy(dx: -8, dy: -8)
            let scale = min(1, (width - 24) / focusFrame.width)
            let steps = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, WorkGraphPresentation.step($0, now: graphNow)) })
            let canvas = WorkGraphCanvas(layout: layout, tint: .neutral, step: { steps[$0] }, open: { _ in nil })
            let summary = WorkGraphPresentation.summary(graph, now: graphNow)
            shots.append(("paused-campaign-focus-\(appearance)", render(canvas, clip: focusFrame,
                scale: scale, heading: summary, style: style)))
        }
        for (name, image) in shots {
            #expect(image.cgImage?.width == 1179, "\(name) is not 393pt at 3x")
            try exportPaused(image, name: name)
        }
        try exportPaused(contactSheet(shots), name: "contact-sheet")
        #expect(shots.count == 6)
    }

    private func exportPaused(_ image: UIImage, name: String) throws {
        let data = try #require(image.pngData())
        let review = UIKitComparison.ReviewArtifacts(area: "work")
        try UIKitComparison.ReviewArtifacts(folder: review.folder.appendingPathComponent("paused-renders"))
            .writeReferencePNG(data, named: name)
    }

    @Test func exportsLightAndDarkWorkTreesAndGroupedGraphs() async throws {
        let suite = "work-tree-render-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AgentHistoryPreferences(defaults: defaults)
        var shots: [(String, UIImage)] = []
        for (appearance, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            for name in ["delegation-tree", "slice-with-parent-off-page"] {
                // The off-page fixture is a continuation: its first page has
                // already supplied the running work items before this work page.
                let continuation = name == "slice-with-parent-off-page"
                let firstPage = Data(#"{"work":[],"running":[],"timeline":{"events":[]},"workCursor":"fixture"}"#.utf8)
                let reply = try WorkTreeTestsHelpers.agentReply(name)
                let client = WorkTreeSampleClient(continuation ? [firstPage, reply] : [reply])
                let source = try await AgentDetailsTestPage.source(client: client)
                if continuation { await source.details.loadMoreWork() }
                let view = AgentDetailsPageController(source: source, preferences: preferences, now: { workNow })
                let image = try await snapshot(view, style: style, height: 852)
                shots.append(("\(name)-\(appearance)", image))
            }
            for name in ["grouped-rounds-and-retries", "truncated-round-group"] {
                let graph = try WorkGraphSamples.graph(name)
                let layout = WorkGraphLayout(nodes: graph.nodes)
                let route = WorkGraphRoute(computerKey: "fixture", workID: graph.id, title: graph.title, tint: .neutral)
                let client = RecordingWorkGraphClient(reply: try WorkGraphSamples.replyData(name))
                let screen = UINavigationController(rootViewController: WorkGraphViewController(route: route,
                    client: client, computerName: nil, sceneState: .foregroundActive, openStep: { _ in nil }))
                let image = try await snapshot(screen, style: style, height: 852, verifyZoom: true)
                shots.append(("\(name)-default-\(appearance)", image))

                let steps = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, WorkGraphPresentation.step($0, now: now)) })
                let canvas = WorkGraphCanvas(layout: layout, tint: .neutral, step: { steps[$0] }, open: { _ in nil })
                let size = WorkGraphCanvas.size(of: layout)
                if name == "grouped-rounds-and-retries" {
                    let scale = (width - 24) / size.width
                    shots.append(("\(name)-overview-\(appearance)", render(canvas,
                        clip: CGRect(origin: .zero, size: size), scale: scale, heading: graph.title, style: style)))
                }
                let focus: CGRect
                if let group = layout.groups.first {
                    focus = WorkGraphCanvas.frame(of: group, in: layout)
                } else {
                    let seat = try #require(graph.nodes.first { $0.kind == "seat" })
                    let position = try #require(layout.positions[seat.id])
                    let origin = WorkGraphCanvas.origin(of: position, in: layout)
                    focus = CGRect(origin: origin, size: CGSize(width: WorkGraphCanvas.cardWidth, height: WorkGraphCanvas.cardHeight))
                }
                let clip = CGRect(x: max(0, focus.midX - width / 2), y: max(0, focus.minY - 16), width: width, height: 500)
                shots.append(("\(name)-crop-\(appearance)", render(canvas, clip: clip, style: style)))
            }
        }
        for (name, image) in shots {
            #expect(image.cgImage?.width == 1179, "\(name) is not 393pt at 3x")
            try export(image, name: name)
        }
        try export(contactSheet(shots), name: "contact-sheet")
        #expect(shots.count == 14)
    }

    private func render(_ canvas: WorkGraphCanvas, clip: CGRect, scale: CGFloat = 1,
                        heading: String? = nil, style: UIUserInterfaceStyle) -> UIImage {
        canvas.overrideUserInterfaceStyle = style
        canvas.layoutIfNeeded()
        let top: CGFloat = heading == nil ? 0 : 38
        let inset: CGFloat = heading == nil ? 0 : 12
        let size = CGSize(width: width, height: top + clip.height * scale + inset)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let traits = UITraitCollection(userInterfaceStyle: style)
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            AgentPagePalette.UIColors.paper.resolvedColor(with: traits).setFill()
            renderer.fill(CGRect(origin: .zero, size: size))
            if let heading {
                (heading as NSString).draw(at: CGPoint(x: inset, y: 12), withAttributes: [
                    .font: PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true),
                    .foregroundColor: AgentPagePalette.UIColors.ink.resolvedColor(with: traits),
                ])
            }
            let ctx = renderer.cgContext
            ctx.clip(to: CGRect(x: inset, y: top, width: clip.width * scale, height: clip.height * scale))
            ctx.translateBy(x: inset, y: top)
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -clip.minX, y: -clip.minY)
            canvas.layer.render(in: ctx)
        }
    }

    private func snapshot(_ host: UIViewController, style: UIUserInterfaceStyle, height: CGFloat,
                          verifyZoom: Bool = false) async throws -> UIImage {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(700))
        window.layoutIfNeeded()
        host.view.layoutIfNeeded()
        if verifyZoom {
            func chart(in view: UIView) -> ChartScrollView? {
                if let view = view as? ChartScrollView { return view }
                return view.subviews.lazy.compactMap { chart(in: $0) }.first
            }
            #expect(await WatchTestSupport.eventually { chart(in: host.view).map { !$0.isHidden && $0.chartSize.width > 0 } == true })
            let scroll = try #require(chart(in: host.view), "the real graph did not load")
            // The chart takes its opening zoom with the layout after it has loaded.
            #expect(await WatchTestSupport.eventually {
                abs(scroll.zoomScale - ChartScrollView.openingZoom(chartWidth: scroll.chartSize.width, screenWidth: scroll.bounds.width)) < 0.001
            })
            print("work tree render: default zoom \(scroll.zoomScale), chart \(scroll.chartSize), viewport \(scroll.bounds.size)")
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(bounds: host.view.bounds, format: format).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
    }

    private func export(_ image: UIImage, name: String) throws {
        let data = try #require(image.pngData())
        let review = UIKitComparison.ReviewArtifacts(area: "work")
        try UIKitComparison.ReviewArtifacts(folder: review.folder.appendingPathComponent("work-tree-renders"))
            .writeReferencePNG(data, named: name)
    }

    private func contactSheet(_ shots: [(String, UIImage)]) -> UIImage {
        let cell = CGSize(width: 393, height: 460)
        let columns = 4
        let rows = (shots.count + columns - 1) / columns
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: cell.width * CGFloat(columns), height: cell.height * CGFloat(rows)),
                                       format: format).image { context in
            UIColor.systemGray5.setFill()
            context.fill(CGRect(x: 0, y: 0, width: cell.width * CGFloat(columns), height: cell.height * CGFloat(rows)))
            for (index, shot) in shots.enumerated() {
                let origin = CGPoint(x: CGFloat(index % columns) * cell.width, y: CGFloat(index / columns) * cell.height)
                let area = CGRect(x: origin.x + 8, y: origin.y + 32, width: cell.width - 16, height: cell.height - 40)
                let scale = min(area.width / shot.1.size.width, area.height / shot.1.size.height)
                shot.1.draw(in: CGRect(x: area.midX - shot.1.size.width * scale / 2, y: area.minY,
                                      width: shot.1.size.width * scale, height: shot.1.size.height * scale))
                (shot.0 as NSString).draw(in: CGRect(x: origin.x + 8, y: origin.y + 8, width: cell.width - 16, height: 24),
                                         withAttributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.black])
            }
        }
    }
}
