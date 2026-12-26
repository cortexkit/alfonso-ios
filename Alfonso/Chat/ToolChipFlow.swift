import CoreGraphics
import Foundation

/// The leading argument answers what the tool did without opening its details.
@MainActor
enum ToolChipPresentation {
    static func text(name: String, call: AgentToolCall?) -> String {
        if let call, let search = ResumedSearch(call: call) { return search.title }
        guard let call, let argument = ToolCallDetailViewController.summary(for: call) else { return name }
        let singleLine = argument.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !singleLine.isEmpty else { return name }
        let keyArgument = singleLine.count > 80 ? String(singleLine.prefix(80)) + "…" : singleLine
        return "\(name) · \(keyArgument)"
    }
}

/// Where the line breaks fall for a run of tool chips, as a function of sizes
/// alone.
///
/// The chips themselves are UIKit views; this holds every decision that can be
/// wrong about their arrangement — which chip goes on which row — and takes
/// only plain sizes, so both the measurement before insertion and the laid-out
/// rows share one rule, and a test can drive it directly.
enum FlowLayout {
    static func rows(sizes: [CGSize], availableWidth: CGFloat, spacing: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for (index, size) in sizes.enumerated() {
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            // An item wider than the whole line still gets its own row rather than
            // being dropped: it will overflow, which is visible and debuggable,
            // where a silently missing chip is neither.
            if needed > availableWidth, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
                current.append(index: index, size: size, spacing: spacing)
            } else {
                current.append(index: index, size: size, spacing: spacing)
            }
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }

    struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0

        mutating func append(index: Int, size: CGSize, spacing: CGFloat) {
            width += indices.isEmpty ? size.width : spacing + size.width
            height = max(height, size.height)
            indices.append(index)
        }
    }
}
