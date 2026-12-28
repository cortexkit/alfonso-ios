import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Reply components as the language library hands them over, one tree per
/// component, with the text a real reply would carry.
enum ComponentSamples {
    static let heightWidths: [CGFloat] = [320, 375, 393, 430]
    static let snapshotWidths: [CGFloat] = [320, 393]

    struct Case: Sendable {
        let name: String
        /// One-block tree JSON (`{"m":"root","k":[node]}`).
        let tree: String
        var network: RichNetwork = .unknown
        /// Markdown children of a callout, drawn by the chat's prose path.
        var prose: String?
        /// Measured by the text measurer instead of the library, which
        /// leaves Styled runs to the prose measurer.
        var styled = false
    }

    static func tree(_ node: String) -> String { #"{"m":"root","k":["# + node + "]}" }

    static let calloutProse = "The second page came back empty after its cursor expired. The fix is in `PageLoader.swift`: the cursor is now refreshed before **every** request."

    static let cases: [Case] = [
        Case(name: "badge", tree: tree(#"{"c":"Badge","p":{"tone":"success"},"k":[{"t":"17 passed"}]}"#)),
        Case(name: "styled", tree: tree(#"{"c":"Styled","p":{"tone":"muted"},"k":[{"t":"Sizes come from a scan two minutes ago, so a folder that grew since then reads smaller than it is."}]}"#), styled: true),
        Case(name: "callout", tree: tree(#"{"c":"Callout","p":{"tone":"warning","title":"testPaging failed","description":"The second page came back empty after its cursor expired, so the loader now refreshes the cursor before every request and retries once."},"k":[]}"#)),
        Case(name: "callout-prose", tree: tree(#"{"c":"Callout","p":{"tone":"info","title":"Paging fixed"},"k":[]}"#), prose: calloutProse),
        Case(name: "linkcard", tree: tree(#"{"c":"LinkCard","p":{"href":"https://limankahvesi.example/menu","title":"Liman Kahvesi menu","description":"Breakfast until noon, Turkish coffee, and the ferry-pier terrace in summer."},"k":[]}"#)),
        Case(name: "linkcard-network-no", tree: tree(#"{"c":"LinkCard","p":{"href":"https://limankahvesi.example/menu","title":"Liman Kahvesi menu","description":"Breakfast until noon."},"k":[]}"#), network: .no),
        Case(name: "referencechip", tree: tree(#"{"c":"ReferenceChip","p":{"label":"output of bash","source":{"snapshot":{"record_id":"7","state":"resolved"}}},"k":[]}"#)),
        Case(name: "citation", tree: tree(#"{"c":"Citation","p":{"source":{"snapshot":{"record_id":"12","state":"resolved"}}},"k":[]}"#)),
        Case(name: "image", tree: tree(#"{"c":"Image","p":{"image":{"handleRecord":"art_7f3a"},"aspect":"16:9","alt":"The new login screen","caption":"The new login screen, with the passkey button first"},"k":[]}"#)),
        Case(name: "imagegroup", tree: tree(#"{"c":"ImageGroup","p":{"images":[{"handleRecord":"art_k1"},{"handleRecord":"art_k2"},{"handleRecord":"art_k3"}],"aspect":"4:3","caption":"Kahve Durağı, inside and out"},"k":[]}"#)),
        Case(name: "map", tree: tree(#"{"c":"Map","p":{"places":{"snapshot":{"record_id":"14","state":"resolved"}},"aspect":"16:9"},"k":[]}"#)),
        Case(name: "chart", tree: tree(#"{"c":"Chart","p":{"kind":"bar","data":{"snapshot":{"record_id":"7","state":"resolved","value":[{"record":{"suite":"PageLoaderTests","seconds":{"number":"1.5"}}},{"record":{"suite":"CacheTests","seconds":{"number":"0.25"}}}]}},"x":"suite","y":"seconds","aspect":"16:9"},"k":[]}"#)),
        Case(name: "errorcell", tree: tree(#"{"c":"Table","e":"E_PROP_TYPE"}"#)),
        Case(name: "replyshortened", tree: tree(#"{"c":"ReplyShortened","p":{},"k":[]}"#)),
    ]

    enum Failure: Error { case unmeasured(String), unreadable(String) }

    /// A component ready to draw: its model, the box the library measured,
    /// and for a callout with children the prose view and its text.
    struct Measured {
        let component: RichComponent
        let box: RichMeasuredBox
        let network: RichNetwork
        let prose: String?

        @MainActor
        func view(state: RichComponentState) -> RichComponentView {
            var proseView: UIView?
            if let prose {
                let body = AgentTurnBodyView()
                body.render(text: prose)
                proseView = body
            }
            return RichComponentViews.make(component, box: box.size, state: state, network: network, prose: proseView, proseText: prose)
        }
    }

    @MainActor
    static func measure(_ sample: Case, width: CGFloat) async throws -> Measured {
        let node = try #require(RichJSON.parse(sample.tree)?["k"]?.array?.first)
        guard let component = RichComponent(node: node) else { throw Failure.unreadable(sample.name) }
        if sample.styled, case .styled(_, let text) = component {
            let box = RichMeasuredBox(size: RichStyledView.measuredSize(text: text, width: width), state: .ready)
            return Measured(component: component, box: box, network: sample.network, prose: nil)
        }
        // On a busy computer a measurement can run out of its time. The app then draws the reply as plain text; a test asks again.
        var measured: RichMeasuredBox?
        for _ in 0..<3 where measured == nil {
            measured = await OccipitalEngine.shared.measureComponent(tree: sample.tree, width: width, network: sample.network)
        }
        guard var box = measured else { throw Failure.unmeasured("\(sample.name) at \(width)") }
        if let prose = sample.prose {
            let height = AgentTurnBodyView.height(for: prose, width: RichCalloutView.contentWidth(width))
            box.size.height = RichCalloutView.measuredHeight(withoutChildren: box.size.height, proseHeight: height)
        }
        return Measured(component: component, box: box, network: sample.network, prose: sample.prose)
    }

    /// Runs `body` with the engine measuring with the phone's real text
    /// metrics, then restores the metrics that were installed before the test.
    @MainActor
    static func withRichMetrics(_ body: () async throws -> Void) async throws {
        let engine = OccipitalEngine.shared
        let previous = await engine.swapMetricsForTesting(.init(make: { RichTextMetricsProvider() }))
        do {
            try await body()
        } catch {
            await engine.swapMetricsForTesting(previous)
            throw error
        }
        await engine.swapMetricsForTesting(previous)
    }

    static func textViews(in view: UIView) -> [RichTextView] {
        view.subviews.flatMap { subview -> [RichTextView] in
            ((subview as? RichTextView).map { [$0] } ?? []) + textViews(in: subview)
        }
    }
}
