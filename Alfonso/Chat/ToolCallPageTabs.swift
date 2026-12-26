import UIKit

enum ToolCallPageTab: Int, CaseIterable {
    case view, raw, tool

    var title: String {
        switch self {
        case .view: "View"
        case .raw: "Raw"
        case .tool: "Tool"
        }
    }

    /// A call opens on View, as on the desktop: its template when it has one,
    /// otherwise the plain view of its arguments and output.
    static let initial: Self = .view
}

@MainActor
struct ToolCallPageContent {
    var exact: AgentToolCall? = nil
    var target: AppPageTarget? = nil
    var template: ToolPageViewController? = nil
    /// The heading of a page that names the call better than the tool's name does.
    var title: String? = nil
}

/// A bounded row can supply input and an output size, but cannot supply output
/// text that was not recorded. Keep the two sources distinct in Raw.
struct ToolCallPageRaw {
    let input: String
    let output: String?
    let inputBytes: Int?
    let outputBytes: Int64?
    let shortened: Bool

    init(row: AgentToolCall, exact: AgentToolCall?) {
        let source = exact ?? row
        input = source.argumentsJSON.isEmpty ? source.input ?? "" : source.argumentsJSON
        output = source.output
        inputBytes = exact.flatMap { $0.argumentsJSON.isEmpty ? nil : $0.argumentsJSON.utf8.count }
        outputBytes = source.outputBytes ?? row.outputBytes
        shortened = source.argumentsTruncated || (exact == nil && !row.inputTruncatedFields.isEmpty)
    }

    static func size(_ bytes: Int64?, locale: Locale = .current) -> String {
        guard let bytes else { return "Not reported" }
        if bytes < 1024 { return "\(bytes) B" }
        return (Double(bytes) / 1024).formatted(.number.locale(locale).precision(.fractionLength(1))) + " KB"
    }
}

/// Built from transcript messages, not displayed rows. Hiding or grouping
/// calls in the chat cannot change which calls the sheet steps through.
struct ToolCallPageHistory: Sendable {
    struct Item: Sendable {
        let call: AgentToolCall
        let messageID: String?
    }

    struct Position {
        let label: String
        let before: Item?
        let after: Item?
    }

    private let items: [Item]
    private let keyedPositions: [String: Int]

    init(_ messages: [AgentTranscriptMessage] = []) {
        var items: [Item] = []
        var positions: [String: Int] = [:]
        for message in messages {
            for call in message.toolCalls {
                if let key = call.callKey {
                    guard positions[key] == nil else { continue }
                    positions[key] = items.count
                }
                items.append(Item(call: call, messageID: message.messageID))
            }
        }
        self.items = items
        keyedPositions = positions
    }

    private func index(of call: AgentToolCall) -> Int? {
        if let key = call.callKey { return keyedPositions[key] }
        return items.firstIndex { item in
            if let ordinal = call.messageOrdinal {
                return item.call.messageOrdinal == ordinal
                    && (item.call.partIndex ?? item.call.index) == (call.partIndex ?? call.index)
            }
            if let id = call.callID { return item.call.callID == id }
            return item.call == call
        }
    }

    func item(for call: AgentToolCall) -> Item? { index(of: call).map { items[$0] } }

    func position(of call: AgentToolCall) -> Position {
        guard let index = index(of: call) else {
            // A row can come from the live display before it is in history.
            return Position(label: "\(items.count + 1) of \(items.count + 1)", before: items.last, after: nil)
        }
        return Position(label: "\(index + 1) of \(items.count)", before: index > 0 ? items[index - 1] : nil,
                        after: index + 1 < items.count ? items[index + 1] : nil)
    }
}

struct ToolCallPageHeader {
    enum Outcome: Equatable {
        case refused, interrupted, failed, unanswered, running, done

        var label: String {
            switch self {
            case .refused: "Refused"
            case .interrupted: "Interrupted"
            case .failed: "Failed"
            case .unanswered: "No answer"
            case .running: "Running"
            case .done: "Done"
            }
        }

        var isDanger: Bool { self != .running && self != .done }
    }

    let title: String
    let subtitle: String?
    let author: String?
    let clock: String?
    let duration: String?
    let elapsed: String?
    let outcome: Outcome?

    init(call: AgentToolCall, title: String, subtitle: String?, author: String?,
         now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        self.title = title
        self.subtitle = subtitle
        self.author = author
        clock = call.startedAtMs.flatMap {
            let date = Date(timeIntervalSince1970: Double($0) / 1000)
            let time = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
            guard let hour = time.hour, let minute = time.minute, let second = time.second else { return nil }
            return String(format: "%02d:%02d:%02d", hour, minute, second)
        }
        outcome = Self.outcome(for: call)
        duration = Self.duration(start: call.startedAtMs, end: call.finishedAtMs)
        elapsed = outcome == .running ? call.startedAtMs.flatMap { ChatRunningTime.soFar(began: $0, now: now) } : nil
    }

    static func outcome(for call: AgentToolCall) -> Outcome? {
        switch call.unanswered {
        case "denied", "refused": return .refused
        case "interrupted": return .interrupted
        default: break
        }
        if call.hasFailed { return .failed }
        if call.unanswered != nil { return .unanswered }
        if call.phase == .running, call.finishedAtMs == nil { return .running }
        if call.phase == .answered || call.finishedAtMs != nil { return .done }
        return nil
    }

    private static func duration(start: Int64?, end: Int64?) -> String? {
        guard let start, let end else { return nil }
        let (ms, overflow) = end.subtractingReportingOverflow(start)
        guard !overflow, ms >= 0 else { return nil }
        switch ms {
        case 0..<1000: return "\(ms) ms"
        case 1000..<10000: return String(format: "%.1f s", Double(ms) / 1000)
        case 10000..<60000: return String(format: "%.0f s", Double(ms) / 1000)
        default: return String(format: "%.0f min", Double(ms) / 60000)
        }
    }
}
