import Foundation
import Testing
@testable import Alfonso

/// Automations that came with their Fonso from another computer, and a copy whose time is up, from Automations' recorded lists.
struct FlowMovedTests {
    private static func rows(_ name: String) throws -> [String: FlowSummary] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/flows-phone-v1-moved/\(name).json")
        let overview = try JSONDecoder().decode(FlowOverview.self, from: Data(contentsOf: file))
        #expect(overview.unreadable == 0)
        return Dictionary(uniqueKeysWithValues: overview.flows.map { ($0.flowId, $0) })
    }

    @Test func aMovedFlowSaysWhatItWaitsForOrThatItDoesNotRun() throws {
        let rows = try Self.rows("overview-moved")
        let lines = try ["card", "key", "declined"].map { kind in
            let flow = try #require(rows["flow-phone-moved-\(kind)"])
            return (FlowPresentation.stateLabel(flow), FlowPresentation.tone(flow),
                    FlowPresentation.movedDetail(flow, computerName: "Studio") { _ in "Cedar" })
        }
        #expect(lines.map(\.0) == ["Waiting for approval", "Waiting for key access", "Not running"])
        #expect(lines.map(\.1) == [.attention, .attention, .problem])
        #expect(lines.map(\.2) == [
            "This came along when Cedar moved to Studio.",
            "This came along when Cedar moved to Studio.",
            "It came along when its Fonso moved here and doesn't run yet, because you declined its approval. "
                + "If you want it after all, ask its Fonso to install a new version of it.",
        ])
    }

    @Test func aCopyWhoseTimeIsUpIsRemoved() throws {
        let flow = try #require(Self.rows("overview-expired").values.first)
        #expect(FlowPresentation.stateLabel(flow) == "Removed")
        #expect(FlowPresentation.movedDetail(flow, computerName: "Studio") { _ in nil } == nil)
    }
}
