import UIKit

struct ToolRowPrepared: Equatable, Sendable {
    let presentationID = UUID()
    var revision = UUID()
    var measurement: ToolRowMeasurement
    var timing: ToolSlotTiming
}

/// One layout recipe is used for the promised height and the realised frames.
/// Chip segments retain positional holes left by calls rejected by the decoder.
@MainActor
enum ToolCallRowsLayout {
    struct Segment {
        var range: Range<Int>
        var frame: CGRect
        var rich: ToolRowPrepared?
    }

    static func segments(names: [String], calls: [AgentToolCall], rows: [Int: ToolRowPrepared], width: CGFloat,
                         notices: SessionNoticesStore? = nil, showsToolDetails: Bool = false) -> [Segment] {
        var segments: [Segment] = []
        var position = 0, y: CGFloat = 0
        while position < names.count {
            let start = position
            let rich = rows[position]
            position += 1
            if rich == nil {
                while position < names.count, rows[position] == nil { position += 1 }
            }
            let range = start..<position
            let height = rich.map { $0.measurement.height + (showsToolDetails ? ToolDetailsLineView.reservedHeight : 0) }
                ?? ToolChipFlowView.height(names: Array(names[range]), calls: localCalls(calls, range: range),
                                           width: width, notices: notices, showsToolDetails: showsToolDetails)
            if !segments.isEmpty { y += ToolChipFlowView.spacing }
            segments.append(Segment(range: range, frame: CGRect(x: 0, y: y, width: width, height: height), rich: rich))
            y += height
        }
        return segments
    }

    static func height(names: [String], calls: [AgentToolCall], rows: [Int: ToolRowPrepared], width: CGFloat,
                       notices: SessionNoticesStore? = nil, showsToolDetails: Bool = false) -> CGFloat {
        segments(names: names, calls: calls, rows: rows, width: width,
                 notices: notices, showsToolDetails: showsToolDetails).last?.frame.maxY ?? 0
    }

    static func localCalls(_ calls: [AgentToolCall], range: Range<Int>) -> [AgentToolCall] {
        calls.filter { range.contains($0.index) }.map { call in
            var copy = call
            copy.index -= range.lowerBound
            return copy
        }
    }
}

@MainActor
final class ToolCallRowsView: UIView {
    private let names: [String]
    private let calls: [AgentToolCall]
    private var rows: [Int: ToolRowPrepared]
    private let context: ToolComponentContext
    private let onSelect: (AgentToolCall) -> Void
    private let onSelectTemplate: (AgentToolCall) -> Void
    private let notices: SessionNoticesStore?
    private let toolDetails: ToolContextDetailsStore?
    private let messageIDs: [String?]
    private var templateViews: [Int: ToolTemplateRowView] = [:]
    private var detailsLines: [ObjectIdentifier: ToolDetailsLineView] = [:]
    private var builtWidth: CGFloat = -1
    private(set) var segmentViews: [UIView] = []

    init(names: [String], calls: [AgentToolCall], rows: [Int: ToolRowPrepared], context: ToolComponentContext,
         notices: SessionNoticesStore? = nil, toolDetails: ToolContextDetailsStore? = nil, messageIDs: [String?] = [],
         onSelectTemplate: ((AgentToolCall) -> Void)? = nil,
         onSelect: @escaping (AgentToolCall) -> Void) {
        self.names = names; self.calls = calls; self.rows = rows; self.context = context; self.onSelect = onSelect
        self.onSelectTemplate = onSelectTemplate ?? onSelect
        self.notices = notices; self.toolDetails = toolDetails; self.messageIDs = messageIDs
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func height(for width: CGFloat) -> CGFloat {
        ToolCallRowsLayout.height(names: names, calls: calls, rows: rows, width: width,
                                  notices: notices, showsToolDetails: toolDetails != nil)
    }

    func updateSlots(_ next: [Int: ToolRowPrepared]) -> Bool {
        guard rows.mapValues(\.presentationID) == next.mapValues(\.presentationID) else { return false }
        for (position, prepared) in next where rows[position]?.revision != prepared.revision {
            templateViews[position]?.updateSlots(prepared, context: context)
        }
        rows = next
        return true
    }

    func visibleToolMessageIDs(in viewport: CGRect, relativeTo view: UIView) -> [String] {
        segmentViews.flatMap { segment -> [String] in
            if let chips = segment as? ToolChipFlowView {
                return chips.visibleToolMessageIDs(in: viewport, relativeTo: view)
            }
            guard let line = detailsLines[ObjectIdentifier(segment)], let id = line.messageID else { return [] }
            let area = segment.convert(segment.bounds, to: view).union(line.convert(line.bounds, to: view))
            return viewport.intersects(area) ? [id] : []
        }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: height(for: bounds.width))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, builtWidth != bounds.width else { return }
        builtWidth = bounds.width
        segmentViews.forEach { $0.removeFromSuperview() }
        detailsLines.values.forEach { $0.removeFromSuperview() }
        detailsLines = [:]
        templateViews = [:]
        segmentViews = ToolCallRowsLayout.segments(names: names, calls: calls, rows: rows, width: bounds.width,
            notices: notices, showsToolDetails: toolDetails != nil).map { segment in
            let view: UIView
            let start = segment.range.lowerBound
            var frame = segment.frame
            if let rich = segment.rich, let call = calls.first(where: { $0.index == start }) {
                var context = context
                context.timing = rich.timing
                let row = ToolTemplateRowView(prepared: rich, context: context) { [onSelectTemplate] in
                    onSelectTemplate(call)
                }
                templateViews[start] = row
                view = row
                frame.size.height = rich.measurement.height
                if let toolDetails {
                    let line = ToolDetailsLineView(call: call, messageID: messageIDs.indices.contains(start) ? messageIDs[start] : nil,
                                                   store: toolDetails)
                    line.frame = CGRect(x: frame.minX, y: frame.maxY, width: frame.width, height: ToolDetailsLineView.reservedHeight)
                    addSubview(line)
                    detailsLines[ObjectIdentifier(row)] = line
                }
            } else {
                let flow = ToolChipFlowView()
                let localIDs = segment.range.map { messageIDs.indices.contains($0) ? messageIDs[$0] : nil }
                flow.configure(names: Array(names[segment.range]), calls: ToolCallRowsLayout.localCalls(calls, range: segment.range),
                               notices: notices, toolDetails: toolDetails, messageIDs: localIDs) { [calls, onSelect] local in
                    if let original = calls.first(where: { $0.index == local.index + start }) { onSelect(original) }
                }
                view = flow
            }
            view.frame = frame
            addSubview(view)
            return view
        }
    }
}

/// All descendants draw inside library-measured boxes. The outer control owns
/// the call tap; native component controls, when present, own their own taps.
@MainActor
final class ToolTemplateRowView: UIControl {
    private let action: () -> Void
    private(set) var prepared: ToolRowPrepared
    private var updateViews: [[Int]: UIView] = [:]

    init(prepared: ToolRowPrepared, context: ToolComponentContext, action: @escaping () -> Void) {
        self.prepared = prepared; self.action = action
        super.init(frame: .zero)
        clipsToBounds = true
        for (index, node) in prepared.measurement.nodes.enumerated() {
            let view = Self.make(node, context: context, path: [index]) { updateViews[$0] = $1 }
            view.frame = node.frame
            addSubview(view)
        }
        addTarget(self, action: #selector(openCall), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = prepared.measurement.nodes.map(Self.text).joined(separator: " ")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: prepared.measurement.height)
    }

    @objc private func openCall() { action() }

    func updateSlots(_ prepared: ToolRowPrepared, context: ToolComponentContext) {
        let previous = self.prepared
        self.prepared = prepared
        var context = context
        context.timing = prepared.timing
        for (path, view) in updateViews {
            guard let node = Self.node(at: path[...], in: prepared.measurement.nodes) else { continue }
            let old = Self.node(at: path[...], in: previous.measurement.nodes)
            if let header = view as? ToolHeaderView {
                let failed = node.node["p"]?["failed"] == .bool(true)
                if failed != (old?.node["p"]?["failed"] == .bool(true)) { header.updateFailed(failed) }
            } else if let slot = view as? ToolSlotView, node != old || previous.timing != prepared.timing,
                      case let .slot(waiting, _) = ToolTemplateComponent(node: node.node) {
                slot.update(waiting: waiting, context: context,
                            content: node.children.isEmpty ? nil : Self.content(node, context: context, interactive: false))
            }
        }
        accessibilityLabel = prepared.measurement.nodes.map(Self.text).joined(separator: " ")
    }

    private static func node(at path: ArraySlice<Int>, in nodes: [ToolRowNode]) -> ToolRowNode? {
        guard let index = path.first, nodes.indices.contains(index) else { return nil }
        return path.count == 1 ? nodes[index] : node(at: path.dropFirst(), in: nodes[index].children)
    }

    private static func content(_ measured: ToolRowNode, context: ToolComponentContext, path: [Int] = [],
                                interactive: Bool,
                                register: ([Int], UIView) -> Void = { _, _ in }) -> UIView {
        let container = UIView(frame: CGRect(origin: .zero, size: measured.box.size))
        container.clipsToBounds = true
        for (index, child) in measured.children.enumerated() {
            let view = make(child, context: context, path: path + [index],
                            interactive: interactive, isStatusContent: measured.isHeaderStatusSlot, register: register)
            view.frame = child.frame
            container.addSubview(view)
        }
        return container
    }

    static func make(_ measured: ToolRowNode, context: ToolComponentContext, path: [Int],
                     interactive: Bool = false, isStatusContent: Bool = false,
                     register: ([Int], UIView) -> Void = { _, _ in }) -> UIView {
        let node = measured.node
        let container = node["c"]?.string == "Slot"
            ? content(measured, context: context, path: path, interactive: interactive)
            : content(measured, context: context, path: path, interactive: interactive, register: register)
        let view: UIView
        if let block = measured.pageBlock, context.profile == .page {
            view = ToolPageBlockView(box: measured.box.size, block: block, context: context)
        } else if let output = measured.shellOutput, let makeOutput = context.shellOutputView {
            view = makeOutput(path, output, measured.box.size.width)
        } else if let prose = measured.prose {
            view = ToolRowProseView(prose: prose, box: measured.box.size, context: context,
                                    alignsToTrailingEdge: isStatusContent && ToolText.isMarkdown(node))
        } else if let file = measured.fileContent, context.profile == .page {
            view = ToolFileContentView(box: measured.box.size, file: file, context: context)
        } else if let header = measured.header {
            view = ToolHeaderView(measured: measured, layout: header, content: container)
            register(path, view)
        } else if node["c"]?.string == "Card" {
            if node["p"]?["appearance"]?.string != "clear" {
                container.backgroundColor = UIColor.secondarySystemBackground
                container.layer.cornerRadius = 10
            }
            view = container
        } else if let component = RichComponentViews.makeTool(node: node, box: measured.box, context: context,
                    content: measured.children.isEmpty ? nil : container) {
            view = component
            if let slot = component as? ToolSlotView { register(path, slot) }
        } else if node["c"]?.string == "OpenItem" {
            view = UIView()
        } else {
            view = ToolRowLeafView(measured: measured, profile: context.profile, isStatusContent: isStatusContent)
        }
        // Non-controls must not intercept the outer row's touch. Slot timers
        // and native clocks continue running when interaction is disabled.
        if !interactive, !(view is UIControl), !(view is ToolOpenItemView) { view.isUserInteractionEnabled = false }
        return view
    }

    private static func text(_ measured: ToolRowNode) -> String {
        let node = measured.node
        if node["c"]?.string == "ToolHeader" {
            let props = node["p"]
            return (ToolHeaderView.spokenText(props) + measured.children.map(text)
                + (props?["failed"] == .bool(true) ? ["failed"] : [])).joined(separator: " ")
        }
        return node["p"]?["code"]?.string ?? node["p"]?["text"]?.string ?? node["t"]?.string
            ?? measured.children.map(text).joined(separator: " ")
    }
}
