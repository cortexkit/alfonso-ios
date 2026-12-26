import Foundation
import SubcFed

struct NoticeRecord: Codable, Equatable, Sendable {
    let sender: String
    let view: String
    let key: String?
    let data: [String: FedJSONValue]

    struct FoldKey: Hashable {
        let sender: String
        let key: Data
    }

    var foldKey: FoldKey? { key.map { FoldKey(sender: sender, key: Data($0.utf8)) } }

    func templateInput(page: Bool = false) -> ToolCallTemplateInput? {
        guard !sender.isEmpty, view.hasPrefix("nv1:\(sender):") else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let bytes = try? encoder.encode(data) else { return nil }
        let fixed = #""call":{"phase":"answered","startedAtMs":null,"finishedAtMs":null,"isError":null,"outputBytes":null,"unanswered":null},"record":null,"completion":null,"start":null"#
        let view = "{" + fixed + (page ? #", "detail":null,"output":null,"live":null,"reads":null,"media":[]"# : "") + "}"
        return ToolCallTemplateInput(input: String(decoding: bytes, as: UTF8.self), inputTruncatedFields: [],
            view: view, nowMs: UInt64(Date().timeIntervalSince1970 * 1_000), zone: TimeZone.current.identifier, notice: true)
    }
}

/// Keep the admitted templates with the notice record so a later cache update
/// cannot change which templates a row uses. A record alone still folds.
struct NoticeCardSource: Codable, Equatable, Sendable {
    let record: NoticeRecord
    var row: ToolRowTemplate? = nil
    var page: ToolRowTemplate? = nil

    /// A card drawn without its module's templates.
    init(record: NoticeRecord) {
        self.record = record
    }

    init(record: NoticeRecord, templates: ToolDisplayStore.NoticeTemplates?) {
        self.record = record
        if let templates, templates.provider == record.sender {
            row = templates.row
            page = templates.page
        }
    }
}

struct OptionalNoticeRecord: Decodable {
    let value: NoticeRecord?

    init(from decoder: Decoder) throws { value = try? NoticeRecord(from: decoder) }
}

/// Bounds the record and view reads made beside a transcript page. Rows wait
/// for them before insertion, so a read that stalls must not hold the page
/// back. After one second the rows go in with what has arrived (a notice
/// without its record draws folded), even if the transport ignores
/// cancellation.
@MainActor
func withinNoticeRead<Value: Sendable>(_ load: @escaping @MainActor () async -> Value) async -> Value? {
    let (stream, result) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingOldest(1))
    let request = Task { result.yield(await load()); result.finish() }
    let deadline = Task {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        result.finish()
    }
    defer { request.cancel(); deadline.cancel() }
    var iterator = stream.makeAsyncIterator()
    return await iterator.next()
}
