import Testing
import UIKit
@testable import Alfonso

@MainActor
struct SessionStepEstimateTests {
    private let stoppedNote = "Estimated from what streamed before the reply stopped."
    private let requestNote = "Estimated from the request that was sent."

    /// astrocyte's recorded Antigravity chat: its second request failed and
    /// reports no counts, so its prompt is 0. The context isn't empty then.
    @Test func aFailedRequestWithoutCountsDoesNotEmptyTheContext() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/usage-cache-steps-antigravity-v1")
        func served(_ name: String, _ operation: FedOperation) throws -> Data {
            try FedManagementClient.decodeReply(body: Data(contentsOf: folder.appendingPathComponent(name)),
                                                method: operation.rawValue)
        }
        let history = try JSONDecoder().decode(
            UsageCacheStepsReply.self, from: served("reply-cache-steps.json", .usageCacheSteps)).steps
        let feed = try JSONDecoder().decode(
            UsageStepsReply.self, from: served("reply-steps-read.json", .usageStepsRead)).rows
        for steps in [history, feed] {
            try #require(steps.map(\.stepRef) == ["ag-attempt-1", "ag-attempt-2", "ag-attempt-3"])
            #expect(SessionDiagnosticsPresentation.contextTokens(steps) == 43_500)
            #expect(SessionDiagnosticsPresentation.contextTokens(Array(steps.prefix(2))) == 42_000)
            #expect(SessionDiagnosticsPresentation.contextTokens([steps[1]]) == nil)
            #expect(SessionDiagnosticsPresentation.hitRate(steps) == 50_500.0 / 85_500)
        }
    }

    @Test func pinnedFeedKeepsReportedCountsAndMarksEstimates() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/usage-steps-estimated-v1/reply-feed-read.json")
        let body = try FedManagementClient.decodeReply(
            body: Data(contentsOf: fixture), method: FedOperation.usageStepsRead.rawValue)
        let rows = try JSONDecoder().decode(UsageStepsReply.self, from: body).rows
        try #require(rows.map(\.stepRef) == ["reported", "estimated", "crashed"])

        let (reported, stopped, crashed) = (rows[0], rows[1], rows[2])
        #expect(reported.estimated.isEmpty)
        #expect(reported.reasoning == 0)
        #expect(stopped.estimated == ["output"])
        #expect(stopped.reasoning == nil)
        #expect(crashed.estimated == ["input"])
        #expect(crashed.output == nil)
        #expect(crashed.cacheRead == nil)
        #expect(crashed.cacheWrite == nil)

        let reportedHeight = try checkRow(reported, figures: "New 84 · Out 12", spoken: "New 84 · Out 12", notes: [])
        let stoppedHeight = try checkRow(stopped, figures: "New 84 · Out ≈12", spoken: "New 84 · Out about 12", notes: [stoppedNote])
        let crashedHeight = try checkRow(crashed, figures: "New ≈64", spoken: "New about 64", notes: [requestNote])
        #expect(stoppedHeight > reportedHeight)
        #expect(crashedHeight > reportedHeight)
    }

    @Test func visibleEstimatesMarkAllFourCountsAndExplainBothSourcesInOrder() throws {
        let step = try feedRow(estimated: #"["cache_read", "input", "cache_write", "output"]"#)
        try checkRow(step, figures: "Read ≈0 · Wrote ≈24 · New ≈64 · Out ≈12",
                     spoken: "Read about 0 · Wrote about 24 · New about 64 · Out about 12",
                     notes: [stoppedNote, requestNote])
    }

    @Test func reasoningOnlyEstimateExplainsTheSourceWithoutMarkingOutput() throws {
        let step = try feedRow(estimated: #"["reasoning"]"#)
        #expect(step.estimated == ["reasoning"])
        try checkRow(step, figures: "Read 0 · Wrote 24 · New 64 · Out 12",
                     spoken: "Read 0 · Wrote 24 · New 64 · Out 12", notes: [stoppedNote])
    }

    @Test func cacheWriteSplitEstimateExplainsTheSourceWithoutMarkingTheTotal() throws {
        let step = try feedRow(estimated: #"["cache_write_5m"]"#)
        #expect(step.estimated == ["cache_write_5m"])
        try checkRow(step, figures: "Read 0 · Wrote 24 · New 64 · Out 12",
                     spoken: "Read 0 · Wrote 24 · New 64 · Out 12", notes: [requestNote])
    }

    @Test func unknownEstimateNamesAreIgnoredWithoutDroppingKnownNames() throws {
        let step = try feedRow(estimated: #"["future_counter", "output"]"#)
        #expect(step.estimated == ["output"])
        try checkRow(step, figures: "Read 0 · Wrote 24 · New 64 · Out ≈12",
                     spoken: "Read 0 · Wrote 24 · New 64 · Out about 12", notes: [stoppedNote])
    }

    @Test(arguments: [#""output""#, #"["output", 7]"#, "null"])
    func malformedEstimatedMemberDoesNotRefuseTheRow(member: String) throws {
        let step = try feedRow(estimated: member)
        #expect(step.estimated.isEmpty)
        try checkRow(step, figures: "Read 0 · Wrote 24 · New 64 · Out 12",
                     spoken: "Read 0 · Wrote 24 · New 64 · Out 12", notes: [])
    }

    private func feedRow(estimated member: String) throws -> CacheStepRow {
        try CacheStepRow.feedRow(Data("""
        {"cursor":"c1","step_ref":"step","occurred_at_ms":4000000000000,"verdict":"unknown",
         "prompt":88,"prompt_dropped":false,"input":64,"cache_read":0,"cache_write":24,"cache_write_5m":24,
         "output":12,"reasoning":3,"estimated":\(member)}
        """.utf8))
    }

    @discardableResult
    private func checkRow(_ step: CacheStepRow, figures: String, spoken: String, notes: [String]) throws -> CGFloat {
        let layout = SessionStepRow.Layout(step: step, reason: nil, now: Date(timeIntervalSince1970: 4_000_000_001))
        let row = SessionStepRow(layout: layout)
        let expectedLines = [figures] + notes
        #expect(SessionDiagnosticsPresentation.figures(step) == figures)
        #expect(layout.lines.map(\.text) == expectedLines)
        #expect(row.accessibilityLabel == (["Unknown", layout.time, spoken] + notes).joined(separator: ", "))

        let width: CGFloat = 366
        let height = layout.height(width: width)
        row.frame = CGRect(x: 0, y: 0, width: width, height: height)
        row.layoutIfNeeded()
        let labels = row.subviews.compactMap { $0 as? UILabel }.filter { label in
            label.text.map { expectedLines.contains($0) } ?? false
        }
        #expect(labels.compactMap(\.text) == expectedLines)
        let last = try #require(labels.last)
        #expect(abs(height - last.frame.maxY - 11) < 0.01)
        return height
    }
}
