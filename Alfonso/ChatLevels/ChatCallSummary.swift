import Foundation

/// Input for the shared wording rule, used both while a call runs and in
/// its finished group. Keep the strings intact so `ChatFoldWorker` can
/// decode them off the main thread. The provider's fields are not the
/// call's arguments or its output.
struct ChatCallSummary: Equatable, Sendable {
    let tool: String
    private let view: ToolDisplayView?
    private let record: String?
    private let start: String?

    init(tool: String, view: ToolDisplayView?, callKey: String, cache: ToolDisplayCache) {
        self.tool = tool
        self.view = view
        record = cache.records[callKey]
        start = record == nil ? cache.starts[callKey] : nil
    }

    func request() throws -> String {
        var input: [String: Any] = ["tool": tool]
        if let view, let fields = ToolCallJSON.decode(view.json) as? [String: Any],
           let summary = fields["summary"] as? [[String: Any]] {
            input["summary"] = summary
            input["record"] = record.flatMap(ToolCallJSON.decode)
            input["start"] = start.flatMap(ToolCallJSON.decode)
        }
        let data = try JSONSerialization.data(withJSONObject: input)
        return String(decoding: data, as: UTF8.self)
    }
}

/// The library has already shortened the subject and included any count.
/// The trailing ellipsis alone belongs to the moving line's presentation.
struct ChatMovingLine: Decodable, Equatable, Sendable {
    let now: String
    let what: String?

    var title: String {
        var text = now
        if let what, !what.isEmpty { text += " " + what }
        return text.hasSuffix("…") ? text : text + "…"
    }
}
