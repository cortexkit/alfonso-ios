import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Hosts the tool row renderer in the transcript's insets without opening a chat.
@MainActor
final class ToolRowPreviewTranscriptView: UIView {
    init(entry: AlfonChatEntry, width: CGFloat, prepared: [Int: ToolRowPrepared], onSelect: @escaping (AgentToolCall) -> Void) {
        let (names, calls) = Self.tools(entry)
        let flow = ToolCallRowsView(names: names, calls: calls, rows: prepared, context: .init(), onSelect: onSelect)
        super.init(frame: .zero)
        let horizontal = TranscriptRowView.horizontalPadding, vertical = TranscriptRowView.verticalPadding
        flow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(flow)
        NSLayoutConstraint.activate([
            flow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontal),
            flow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontal),
            flow.topAnchor.constraint(equalTo: topAnchor, constant: vertical),
            flow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vertical),
            flow.heightAnchor.constraint(equalToConstant: flow.height(for: width - 2 * horizontal)),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    static func height(entry: AlfonChatEntry, width: CGFloat, store: ToolRowStore) -> CGFloat {
        let (names, calls) = tools(entry)
        let contentWidth = width - 2 * TranscriptRowView.horizontalPadding
        let prepared = store.rows(for: entry, width: contentWidth)
        return ToolCallRowsLayout.height(names: names, calls: calls, rows: prepared, width: contentWidth)
            + 2 * TranscriptRowView.verticalPadding
    }

    private static func tools(_ entry: AlfonChatEntry) -> ([String], [AgentToolCall]) {
        switch entry {
        case .turn(let message): (message.blockSummaries, message.toolCalls)
        default: ([], [])
        }
    }
}
