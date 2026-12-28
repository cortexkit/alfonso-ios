import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ToolRowSamples {
    static let tallerRow = """
        <ToolHeader icon="terminal" title="Command" />
        <Slot width="fill" lines={3} needs={view.record}>
        <ToolText text="Saved" />
        </Slot>
        """

    static let recordAndCompletion = """
        <ToolHeader icon="terminal" title="Command">
        <Slot width="short" needs={view.record}>
        <Badge text="Saved" />
        </Slot>
        </ToolHeader>
        <Slot width="fill" needs={view.completion}>
        <Badge text="Done" />
        </Slot>
        """

    static let now: UInt64 = 1_793_500_010_000
    nonisolated static let retiredDigest = "6e3239281ade150b0935a2ca239ead0f7f922ab0fdeeffc470a19fc0fbf3ddb0"
    nonisolated static let replyDigest = "a6ea6f5d65a8e71f9794c1a19da76730fe3c83eb22387d3d2aeaa0d9fc440963"
    static let folder = TestFolders.fixtures
        .appendingPathComponent("phone-reader-tool-display-v12")
    static func data(_ file: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(file + ".json")) }
    static func reply(_ file: String, _ operation: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: data(file), method: operation.rawValue)
    }
    static func message() throws -> AgentTranscriptMessage {
        var message = try #require(AgentTranscriptDecoder.decode(ToolDisplayWire.object(
            reply("01-page-with-call-keys", .sessionTranscriptPage))).messages.first)
        message.text = ""; message.reasoning = []
        message.blockSummaries = ["bash"]
        message.toolCalls = [try #require(message.toolCalls.first)]
        return message
    }

    static func cache() throws -> ToolDisplayCache {
        var cache = ToolDisplayCache()
        let call = try #require(message().toolCalls.first)
        _ = try cache.mergeViews(reply("02-views", .displayViews), requested: [call.schemaPin!])
        try cache.insertTemplate(reply("04-template", .displayTemplate), digest: cache.views[call.schemaPin!]!.row!)
        cache.loadingWindowMs = 5_000
        return cache
    }

    static func display(_ cache: ToolDisplayCache, client: ToolDisplayFake = ToolDisplayFake()) -> ToolDisplayStore {
        let display = ToolDisplayStore(client: client, harness: "opencode", session: "ses_head")
        display.restore(cache)
        return display
    }

    static func replaceTemplate(_ cache: inout ToolDisplayCache, call: AgentToolCall, edit: (inout [String: Any]) -> Void) throws {
        let pin = try #require(call.schemaPin), view = try #require(cache.views[pin])
        var document = try #require(ToolCallJSON.decode(cache.templates[view.row!]!) as? [String: Any])
        edit(&document)
        let json = try #require(ToolCallJSON.encode(document)), digest = ToolDisplayCache.digest(json)
        cache.templates[digest] = json
        var answer = try #require(ToolCallJSON.decode(view.json) as? [String: Any])
        answer["row"] = digest
        cache.views[pin] = ToolDisplayView.decode(answer)
    }

    static func descendants<T: UIView>(_ view: UIView, _ type: T.Type) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, type) }
    }
}

actor ToolRowProbe {
    enum Mode: Sendable { case normal, failure, differentHeight, budget }
    let mode: Mode
    private(set) var count = 0
    private(set) var allOffMain = true
    init(mode: Mode = .normal) { self.mode = mode }
    func prepare(_ template: ToolRowTemplate, _ input: ToolCallTemplateInput, _ width: CGFloat, _ textSize: String) async -> ToolRowMeasurement? {
        count += 1; allOffMain = allOffMain && !Thread.isMainThread
        let filled = RichJSON.parse(input.view)?["record"] != .null
        if filled, mode == .failure { return nil }
        if filled, mode == .budget {
            return await ToolRowPreparer(engine: .isolatedForTesting(), budget: .nanoseconds(1))
                .prepare(template: template, input: input, width: width, textSize: textSize)
        }
        var result = await ToolRowPreparer.shared.prepare(template: template, input: input, width: width, textSize: textSize)
        if filled, mode == .differentHeight { result?.height += 12 }
        return result
    }
}
