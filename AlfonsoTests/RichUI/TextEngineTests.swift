import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

extension EngineTests {
    @Suite("Rich text metrics through the engine")
    struct TextEngineTests {
        private struct NaNMetrics: OccipitalMetricsProvider {
            func lineHeight(style: OccipitalTextStyle) -> Double { .nan }
            func height(text: String, style: OccipitalTextStyle, width: Double, maxLines: Int?) -> Double { .nan }
            func width(text: String, style: OccipitalTextStyle) -> Double { .nan }
        }

        private static let layout = "{\"width\":\"320\",\"content_size_category\":\"large\",\"network\":\"unknown\",\"placement\":\"row\"}"
        private static let badge = OccipitalRequest.measureBlock(
            tree: "{\"m\":\"root\",\"k\":[{\"c\":\"Badge\",\"p\":{\"tone\":\"success\"},\"k\":[{\"t\":\"17 passed ✅\"}]}]}",
            path: "[0]", layout: layout
        )
        private static let callout = OccipitalRequest.measureBlock(
            tree: "{\"m\":\"root\",\"k\":[{\"c\":\"Callout\",\"p\":{\"tone\":\"info\",\"title\":\"Paging fixed\",\"description\":\"The second page came back empty after its cursor expired, so the loader now refreshes the cursor before every request.\"},\"k\":[]}]}",
            path: "[0]", layout: layout
        )

        private struct Measured {
            let height: Double
            let boxes: [(width: Double, height: Double)]
        }

        private func measured(_ execution: OccipitalExecution) throws -> Measured {
            #expect(execution.legacyReason == nil, "\(String(describing: execution.legacyReason))")
            let call = try #require(execution.calls.first)
            let response = try #require(call.response)
            let object = try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
            let known = try #require((object["height"] as? [String: Any])?["known"] as? String, "\(response)")
            let boxes = try #require(object["boxes"] as? [[String: Any]])
            return Measured(
                height: try #require(Double(known)),
                boxes: try boxes.map { box in
                    (try #require(Double(box["width"] as? String ?? "")), try #require(Double(box["height"] as? String ?? "")))
                }
            )
        }

        @Test func realMetricsMeasureABadgeAndACallout() async throws {
            let engine = OccipitalEngine.isolatedForTesting()
            await engine.setMetricsProvider { OccipitalFixedMetrics() }
            let stub = await engine.prepare(Self.badge)
            await engine.useRichTextMetrics()
            let badge = await engine.prepare(Self.badge)
            let callout = await engine.prepare(Self.callout)
            let stubBadge = try measured(stub)
            let realBadge = try measured(badge)
            let realCallout = try measured(callout)
            for result in [realBadge, realCallout] {
                #expect(result.height.isFinite && result.height > 0)
                #expect(!result.boxes.isEmpty)
                for box in result.boxes {
                    #expect(box.width.isFinite && box.width > 0)
                    #expect(box.height.isFinite && box.height > 0)
                }
            }
            // A Badge is L(caption1) plus fixed padding, so the only difference
            // from the stub's 20 pt line is the real caption1 line height,
            // which proves the engine measured with the TextKit metrics.
            let lineHeight = Double(RichTextMeasurer().l(.caption1))
            #expect(stubBadge.height - realBadge.height == 20 - lineHeight)
        }

        @Test func nanMetricsChooseLegacyWithoutCrashing() async {
            let engine = OccipitalEngine.isolatedForTesting()
            await engine.setMetricsProvider { NaNMetrics() }
            let badge = await engine.prepare(Self.badge)
            let callout = await engine.prepare(Self.callout)
            #expect(badge.legacyReason == .library(.measureError))
            #expect(callout.legacyReason == .library(.measureError))
        }
    }
}
