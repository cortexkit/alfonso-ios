import Foundation
import UIKit

struct ToolRowTemplate: Codable, Sendable, Equatable {
    var digest: String
    var source: Data
    var dialect: String

    static func admit(
        json: String, digest: String, version: OccipitalVersionDescriptor?,
        profile: OccipitalToolTemplateProfile = .row
    ) -> Self? {
        let expectedProfile = switch profile {
        case .row: "tool_row"
        case .page: "tool_page"
        }
        guard let version, let toolCatalog = version.toolCatalog, toolCatalog.version == "1.1",
              !version.executionDialect.isEmpty,
              let object = ToolCallJSON.decode(json) as? [String: Any],
              let canonical = ToolCallJSON.encode(object), ToolDisplayCache.digest(canonical) == digest,
              object["schema"] as? String == "occipital.template/1",
              object["profile"] as? String == expectedProfile,
              let catalog = object["catalog"] as? [String: Any],
              catalog["version"] as? String == toolCatalog.version,
              version.acceptsToolDigest(catalog["digest"] as? String ?? ""),
              object["executionDialect"] as? String == version.executionDialect,
              let reads = object["reads"] as? [Any], reads.isEmpty,
              let source = object["source"] as? String else { return nil }
        for sites in [object["sites"], object["pageSites"], (object["page"] as? [String: Any])?["sites"]] {
            if let sites, (sites as? [Any])?.isEmpty != true { return nil }
        }
        return Self(digest: digest, source: Data(source.utf8), dialect: version.executionDialect)
    }
}

enum ToolPagePrepared: Sendable {
    case appPage(id: String)
    case content(ToolRowMeasurement)
}

struct ToolPageLayout: Sendable {
    var category: UIContentSizeCategory = .large
    var sourcePaths: Set<String> = []
    var title: String?
    var expanded: Set<String> = []
    var canOpen: @MainActor @Sendable (String) -> Bool = { _ in false }
    /// Blocks drawn by the app instead of their ShellOutput template children.
    var shellOutputs: [String?: ToolPageShellOutput]?
    var resultFiles: [ToolResultFile] = []
    var fileScope: ToolPageFileScope?

    @MainActor func openable(_ ids: Set<String>) -> Set<String> {
        Set(ids.filter { canOpen($0) })
    }
}

/// The attributed string stays on the UI actor; worker-side geometry carries
/// only its immutable height and an identity for prepared-row comparisons.
@MainActor
final class ToolRowProse: Equatable {
    nonisolated let id = UUID()
    nonisolated let height: CGFloat
    let section: RichProseSection
    let maxLines: Int?

    nonisolated static func == (lhs: ToolRowProse, rhs: ToolRowProse) -> Bool { lhs.id == rhs.id }

    private init(section: RichProseSection, maxLines: Int?) {
        self.section = section; height = section.height; self.maxLines = maxLines
    }

    static func markdown(_ text: ToolText, width: CGFloat, limit: (lines: Int, height: CGFloat)?, isPage: Bool) -> ToolRowProse {
        let lines = isPage ? nil : text.cappedLines(limit?.lines)
        let string = text.attributedText()
        let measured = ceil(lines.map { RichProseScratch.measureToolRow(string, width: width, maxLines: $0) }
                            ?? RichProseScratch.measure(string, width: width))
        let height = min(measured, limit?.height ?? measured)
        let part = RichProseSection.RichProseText(
            blocks: [], attachments: [], tones: [], string: string, height: height, literalText: true, typography: .tool)
        return ToolRowProse(section: .init(parts: [.text(part)], height: height, typography: .tool), maxLines: lines)
    }

    static func prepare(_ node: RichJSON, width: CGFloat, limit: (lines: Int, height: CGFloat)?,
                        measure: @Sendable (RichJSON) async -> RichMeasuredBox?) async -> ToolRowProse? {
        let prose = proseNode(node)
        let block = node["m"] != nil ? prose : .object([("m", .string("p")), ("k", .array([prose]))])
        guard width > 0, limit?.height != 0 else {
            return ToolRowProse(section: .init(parts: [], height: 0, typography: .tool), maxLines: limit?.lines)
        }
        guard var section = await RichProseBuilder.section(nodes: [block], width: width, citationBase: 1,
                                                          typography: .tool, measure: measure) else { return nil }
        if let limit {
            var remaining = limit.height
            for index in section.parts.indices {
                if case .text(var text) = section.parts[index] {
                    text.height = min(remaining, ceil(RichProseScratch.measureToolRow(text.string, width: width, maxLines: limit.lines)))
                    section.parts[index] = .text(text)
                    remaining = max(0, remaining - text.height)
                }
            }
            section.height = limit.height - remaining
        }
        return ToolRowProse(section: section, maxLines: limit?.lines)
    }

    /// Translate tool-only inline nodes before using the reply prose builder.
    /// Reply trees still take their own unchanged serialization path.
    private static func proseNode(_ node: RichJSON) -> RichJSON {
        switch node["c"]?.string {
        case "InlineCode":
            return .object([("m", .string("code")), ("text", node["p"]?["code"] ?? .string(""))])
        case "Elapsed", "Agent", "Model", "OpenItem":
            return .object([("m", .string("tool-row-inline")), ("component", node)])
        default:
            guard var fields = node.members else { return node }
            if let children = fields.firstIndex(where: { $0.key == "k" }), let nodes = fields[children].value.array {
                fields[children].value = .array(nodes.map(proseNode))
            }
            return .object(fields)
        }
    }
}

struct ToolRowMeasureKey: Hashable, Sendable {
    var digest: String
    var input: String
    var truncatedFields: [String]
    var zone: String
    var width: CGFloat
    var textSize: String
}

struct ToolRowNode: Sendable, Equatable {
    var node: RichJSON
    var frame: CGRect
    var box: RichMeasuredBox
    var children: [ToolRowNode]
    var prose: ToolRowProse? = nil
    var fileContent: ToolFileContent? = nil
    var visibleLines: Int? = nil
    var header: ToolHeaderLayout? = nil
    var isHeaderStatusSlot = false
    var shellOutput: ToolPageShellOutput?
    var pageBlock: ToolPageBlock?
}

struct ToolRowMeasurement: Sendable, Equatable {
    var nodes: [ToolRowNode]
    var height: CGFloat
    var evaluationMs: Double
    var measuringMs: Double
    var pageTree: RichJSON? = nil
    var openItems: Set<String> = []

    var shellOutputTasks: Set<String?> {
        var tasks: Set<String?> = []
        func collect(_ node: ToolRowNode) {
            if case .shellOutput(let task) = ToolTemplateComponent(node: node.node) {
                tasks.insert(task)
                return
            }
            node.children.forEach(collect)
        }
        nodes.forEach(collect)
        return tasks
    }

    /// Late evaluations can fill Slots and recolor header icons. The original
    /// frames and all other content stay fixed.
    func fillingSlots(from next: Self) -> Self? {
        guard abs(height - next.height) <= 0.01,
              let nodes = Self.fillingSlots(nodes, from: next.nodes) else { return nil }
        var result = self
        result.nodes = nodes
        return result
    }

    private static func fillingSlots(_ old: [ToolRowNode], from new: [ToolRowNode]) -> [ToolRowNode]? {
        guard old.count == new.count else { return nil }
        var result: [ToolRowNode] = []
        for (var held, candidate) in zip(old, new) {
            guard held.node["c"] == candidate.node["c"], held.frame == candidate.frame,
                  held.box.size == candidate.box.size else { return nil }
            if held.node["c"]?.string == "Slot" {
                held = candidate
            } else {
                guard let children = fillingSlots(held.children, from: candidate.children) else { return nil }
                held.children = children
                if held.node["c"]?.string == "ToolHeader",
                   let fields = held.node.members, let props = held.node["p"]?.members {
                    let failed = candidate.node["p"]?["failed"] == .bool(true)
                    if failed != (held.node["p"]?["failed"] == .bool(true)) {
                        let nextProps = props.filter { $0.key != "failed" } + [("failed", .bool(failed))]
                        held.node = .object(fields.map { $0.key == "p" ? ("p", .object(nextProps)) : $0 })
                    }
                }
            }
            result.append(held)
        }
        return result
    }
}

/// Parsing and geometry stay off the UI actor, just like the engine's workers.
/// Every engine call in one preparation shares the same hard deadline.
actor ToolRowPreparer {
    // The first tool row can be prepared before startup installs the phone's
    // metrics. Measure with them from the first draw so glyphs fit their boxes.
    static let shared = ToolRowPreparer(textMetrics: OccipitalEngine.toolTextMetrics)
    private let engine: OccipitalEngine
    private let textMetrics: OccipitalMetricsFactory?
    private var cardMetrics: [String: (padding: CGFloat, gap: CGFloat)] = [:]

    private let budget: Duration
    init(engine: OccipitalEngine = .shared, budget: Duration = OccipitalEngine.preparationBudget,
         textMetrics: OccipitalMetricsFactory? = nil) {
        self.engine = engine; self.budget = budget
        self.textMetrics = textMetrics
    }

    func prepare(template: ToolRowTemplate, input: ToolCallTemplateInput,
                 width: CGFloat, textSize: String,
                 profile: OccipitalToolTemplateProfile = .row) async -> ToolRowMeasurement? {
        let deadline = ContinuousClock.now + budget
        return await OccipitalEngine.$preparationDeadline.withValue(deadline) {
            await evaluate(template: template, input: input, width: width, textSize: textSize,
                           profile: profile, deadline: deadline)
        }
    }

    func preparePage(template: ToolRowTemplate, input: ToolCallTemplateInput,
                     width: CGFloat, textSize: String, page: ToolPageLayout = .init()) async -> ToolPagePrepared? {
        let deadline = ContinuousClock.now + budget
        return await OccipitalEngine.$preparationDeadline.withValue(deadline) {
            let start = ContinuousClock.now
            guard let (tree, evaluatedAt) = await evaluateTree(
                template: template, input: input, profile: .page) else { return nil }
            let children = tree["k"]?.array ?? []
            if children.count == 1, children[0]["c"]?.string == "AppPage" {
                guard let id = children[0]["p"]?["id"]?.string else { return nil }
                return .appPage(id: id)
            }
            guard let measurement = await measurePage(tree, width: width, textSize: textSize, page: page,
                start: start, evaluatedAt: evaluatedAt, deadline: deadline)
            else { return nil }
            return .content(measurement)
        }
    }

    /// Switching a file's display or opening up an item reuses the evaluated
    /// page without fetching a record or evaluating the template again.
    func remeasurePage(_ tree: RichJSON, width: CGFloat, textSize: String, page: ToolPageLayout) async -> ToolRowMeasurement? {
        if let view = CallView(tree: tree) { return await prepare(view, width: width, page: page) }
        let start = ContinuousClock.now
        let deadline = start + budget
        return await OccipitalEngine.$preparationDeadline.withValue(deadline) {
            await measurePage(tree, width: width, textSize: textSize, page: page,
                              start: start, evaluatedAt: start, deadline: deadline)
        }
    }

    /// A page that the app's own library describes needs no template and no
    /// measuring by the engine: its blocks know their heights.
    func prepare(_ view: CallView, width: CGFloat, page: ToolPageLayout) async -> ToolRowMeasurement {
        let start = ContinuousClock.now
        let open = await page.openable(view.opens)
        var nodes: [ToolRowNode] = [], y: CGFloat = 0, last: RichJSON?
        for (part, block) in view.blocks(width: width, page: page, open: open) {
            if let last { y += CallView.gap(after: last, before: part) }
            let size = CGSize(width: width, height: block.height)
            nodes.append(ToolRowNode(node: part, frame: CGRect(origin: CGPoint(x: 0, y: y), size: size),
                                     box: RichMeasuredBox(size: size, state: .ready), children: [], pageBlock: block))
            y += block.height
            last = part
        }
        return ToolRowMeasurement(nodes: nodes, height: y, evaluationMs: 0, measuringMs: milliseconds(.now - start),
                                  pageTree: view.tree, openItems: open)
    }

    private func measurePage(_ tree: RichJSON, width: CGFloat, textSize: String, page: ToolPageLayout,
                             start: ContinuousClock.Instant, evaluatedAt: ContinuousClock.Instant,
                             deadline: ContinuousClock.Instant) async -> ToolRowMeasurement? {
        let ids = Self.openItemIDs(tree, replacingShellTasks: page.shellOutputs.map { Set($0.keys) } ?? [])
        let open = ids.isEmpty ? [] : await page.openable(ids)
        let visible = Self.addingPictures(
            page.resultFiles, to: Self.omittingItems(in: tree, unavailable: ids.subtracting(open), title: page.title) ?? tree)
        if visible["k"]?.array?.isEmpty == true {
            guard tree["k"]?.array?.isEmpty == false else { return nil }
            return ToolRowMeasurement(nodes: [], height: 0, evaluationMs: milliseconds(evaluatedAt - start),
                                      measuringMs: milliseconds(.now - evaluatedAt), pageTree: tree, openItems: open)
        }
        guard var measured = await measure(visible, width: width, textSize: textSize, profile: .page,
            start: start, evaluatedAt: evaluatedAt, deadline: deadline, page: page) else { return nil }
        measured.pageTree = tree
        measured.openItems = open
        return measured
    }

    static func openItemIDs(_ tree: RichJSON, replacingShellTasks: Set<String?> = []) -> Set<String> {
        var ids: Set<String> = []
        func visit(_ node: RichJSON) {
            if case .shellOutput(let task) = ToolTemplateComponent(node: node), replacingShellTasks.contains(task) { return }
            if case .openItem(let id, _) = ToolTemplateComponent(node: node) { ids.insert(id) }
            if let key = ToolPageBlock.openTargetList(node) {
                for entry in node["p"]?[key]?.array ?? [] {
                    // File rows and hits carry their resolved path and line in
                    // the measured block rather than as item IDs.
                    if let id = entry["record"]?["open"]?.string, !ToolPageFileScope.isFileID(id) { ids.insert(id) }
                }
            }
            node["k"]?.array?.forEach(visit)
        }
        visit(tree)
        return ids
    }

    /// A page shows every picture its call returned. A template that names one
    /// says where it goes; the others go above the first text output, because
    /// that text only describes them and can be long.
    private static func addingPictures(_ files: [ToolResultFile], to tree: RichJSON) -> RichJSON {
        guard !files.isEmpty, let fields = tree.members else { return tree }
        var named: Set<String> = []
        func collect(_ node: RichJSON) {
            if node["c"]?.string == ToolPageBlock.Kind.picture.rawValue, let id = node["p"]?["media"]?.string { named.insert(id) }
            node["k"]?.array?.forEach(collect)
        }
        collect(tree)
        let pictures = files.filter { $0.mime.hasPrefix("image/") && named.insert($0.id).inserted }
        guard !pictures.isEmpty else { return tree }
        let room = max(0, picturesOnAPage - (named.count - pictures.count))
        var added = pictures.prefix(room).map { file in
            RichJSON.object([("c", .string(ToolPageBlock.Kind.picture.rawValue)),
                             ("p", .object([("media", .string(file.id))])), ("k", .array([]))])
        }
        if case let more = pictures.count - added.count, more > 0 {
            added.append(.object([("c", .string(ToolPageBlock.Kind.hint.rawValue)),
                ("p", .object([("text", .string(String(localized: .RichUI.picturesNotShown(count: more))))])), ("k", .array([]))]))
        }
        var children = tree["k"]?.array ?? []
        let output = children.firstIndex { ["CodeBlock", "FileContent"].contains($0["c"]?.string ?? "") }
        children.insert(contentsOf: added, at: output ?? children.endIndex)
        return .object(fields.filter { $0.key != "k" } + [("k", .array(children))])
    }

    /// Each picture is a read of its own, so a call with many shows the first ones.
    private static let picturesOnAPage = 8

    private static func omittingItems(in node: RichJSON, unavailable: Set<String>, title: String?) -> RichJSON? {
        if node["c"]?.string == "Facts" {
            return ToolPageBlock.visibleFacts(node, title: title).isEmpty ? nil : node
        }
        if case .openItem(let id, _) = ToolTemplateComponent(node: node), unavailable.contains(id) { return nil }
        // On a page only a waiting Slot reserves space. A ready one with no
        // visible children contributes neither a box nor an inter-block gap.
        if case .slot(waiting: false, _) = ToolTemplateComponent(node: node),
           node["k"]?.array?.isEmpty != false { return nil }
        guard let children = node["k"]?.array, !children.isEmpty, let fields = node.members else { return node }
        let visible = children.compactMap { omittingItems(in: $0, unavailable: unavailable, title: title) }
        // A paragraph or Card that held only an unavailable link shouldn't
        // leave its inter-block gap or an empty outline behind.
        if visible.isEmpty, node["m"]?.string != "root", node["c"]?.string != "ShellOutput",
           node["p"]?["waiting"] != .bool(true) { return nil }
        return .object(fields.map { $0.key == "k" ? ("k", .array(visible)) : $0 })
    }

    private func evaluate(template: ToolRowTemplate, input: ToolCallTemplateInput,
                          width: CGFloat, textSize: String, profile: OccipitalToolTemplateProfile,
                          deadline: ContinuousClock.Instant) async -> ToolRowMeasurement? {
        let start = ContinuousClock.now
        guard let (tree, evaluatedAt) = await evaluateTree(
            template: template, input: input, profile: profile) else { return nil }
        if profile == .page {
            return await measurePage(tree, width: width, textSize: textSize, page: .init(), start: start,
                                     evaluatedAt: evaluatedAt, deadline: deadline)
        }
        return await measure(tree, width: width, textSize: textSize, profile: profile,
                             start: start, evaluatedAt: evaluatedAt, deadline: deadline)
    }

    private func evaluateTree(
        template: ToolRowTemplate, input: ToolCallTemplateInput,
        profile: OccipitalToolTemplateProfile
    ) async -> (tree: RichJSON, evaluatedAt: ContinuousClock.Instant)? {
        let evaluated = await engine.prepare(.toolTemplate(.init(
            source: template.source, profile: profile, executionDialect: template.dialect,
            input: input.input, truncatedFields: input.inputTruncatedFields,
            view: input.view, nowMs: input.nowMs, zone: input.zone, notice: input.notice)))
        guard let tree = Self.usableTree(evaluated) else { return nil }
        return (tree, .now)
    }

    private func measure(
        _ tree: RichJSON, width: CGFloat, textSize: String, profile: OccipitalToolTemplateProfile,
        start: ContinuousClock.Instant, evaluatedAt: ContinuousClock.Instant, deadline: ContinuousClock.Instant,
        page: ToolPageLayout = .init()
    ) async -> ToolRowMeasurement? {
        let placement = switch profile {
        case .row: "row"
        case .page: "page"
        }
        let layout = "{\"width\":\"\(RichComponentMeasure.decimal(width))\",\"content_size_category\":\"\(textSize)\",\"network\":\"unknown\",\"placement\":\"\(placement)\"}"
        // Empty flexible text reserves exactly the widths prose receives in a
        // Card. TextKit supplies its height below; fixed library boxes stay intact.
        guard let measured = await measure(Self.geometryTree(tree), layout: layout),
              let height = measured["height"]?["known"]?.string.flatMap(Double.init), height.isFinite, height >= 0,
              let boxes = boxes(measured) else { return nil }
        var nodes: [ToolRowNode] = []
        for (index, node) in (tree["k"]?.array ?? []).enumerated() {
            guard let prepared = await prepareNode(node, path: "/\(index)", boxes: boxes, layout: layout,
                                                   page: page, isPage: profile == .page) else { return nil }
            nodes.append(prepared)
        }
        let used = nodes.indices.reduce(CGFloat.zero) { $0 + (boxes["/\($1)"]?.size.height ?? 0) }
        let gap = nodes.count > 1 ? max(0, CGFloat(height) - used) / CGFloat(nodes.count - 1) : 0
        var y: CGFloat = 0
        for index in nodes.indices {
            nodes[index].frame.origin.y = y
            y += nodes[index].box.size.height + gap
        }
        guard (profile == .page || (!nodes.isEmpty && y > 0)), ContinuousClock.now < deadline else { return nil }
        return ToolRowMeasurement(nodes: nodes, height: y - (nodes.count > 1 ? gap : 0),
            evaluationMs: milliseconds(evaluatedAt - start), measuringMs: milliseconds(.now - evaluatedAt))
    }

    private func milliseconds(_ value: Duration) -> Double {
        Double(value.components.seconds) * 1_000 + Double(value.components.attoseconds) / 1e15
    }

    static func usableTree(_ result: OccipitalExecution) -> RichJSON? {
        guard result.legacyReason == nil, let response = result.calls.first?.response,
              let json = RichJSON.parse(response), json["outcome"]?.string == "ok",
              let tree = json["tree"], tree != .null else { return nil }
        return tree
    }

    private func measure(_ tree: RichJSON, layout: String) async -> RichJSON? {
        let result = await engine.prepare(.measureTree(tree: Self.json(tree), layout: layout), textMetrics: textMetrics)
        guard result.legacyReason == nil, let response = result.calls.first?.response else { return nil }
        return RichJSON.parse(response)
    }

    private func boxes(_ measured: RichJSON) -> [String: RichMeasuredBox]? {
        guard let values = measured["boxes"]?.array else { return nil }
        var boxes: [String: RichMeasuredBox] = [:]
        for value in values {
            guard let path = value["path"]?.string,
                  let width = value["width"]?.string.flatMap(Double.init), width.isFinite, width >= 0,
                  let height = value["height"]?.string.flatMap(Double.init), height.isFinite, height >= 0 else { return nil }
            let state: RichComponentState
            switch value["state"]?.string {
            case "ready": state = .ready
            case "loading": state = .loading
            case "held": state = .held
            case "unavailable": state = .unavailable
            default: return nil
            }
            boxes[path] = RichMeasuredBox(size: CGSize(width: width, height: height), state: state)
        }
        return boxes
    }

    private enum HeaderPlacement { case ordinary, statusSlot, statusContent }

    private func prepareNode(_ node: RichJSON, path: String, boxes: [String: RichMeasuredBox], layout: String,
                             page: ToolPageLayout, isPage: Bool,
                             textLimit: (lines: Int, height: CGFloat)? = nil,
                             headerPlacement: HeaderPlacement = .ordinary) async -> ToolRowNode? {
        guard var box = boxes[path] else { return nil }
        if let name = node["c"]?.string, let kind = ToolPageBlock.Kind(rawValue: name) {
            guard isPage else { return nil }
            let block = ToolPageBlock.measure(kind, node: node, path: path, width: box.size.width, page: page)
            box.size.height = block.height
            return ToolRowNode(node: node, frame: CGRect(origin: .zero, size: box.size), box: box,
                               children: [], pageBlock: block)
        }
        if case .shellOutput(let task) = ToolTemplateComponent(node: node),
           let output = page.shellOutputs?[task] {
            box.size.height = await ToolPageShellOutputView.height(for: output, width: box.size.width, category: page.category)
            return ToolRowNode(node: node, frame: CGRect(origin: .zero, size: box.size), box: box, children: [], shellOutput: output)
        }
        if case .fileContent(let path, let text) = ToolTemplateComponent(node: node) {
            var file = ToolFileContent(path: path, text: text)
            file.showsSource = page.sourcePaths.contains(path)
            box.size.height = file.height(width: box.size.width, category: page.category)
            return ToolRowNode(node: node, frame: CGRect(origin: .zero, size: box.size), box: box,
                               children: [], fileContent: file)
        }
        if node["c"]?.string == "OpenItem", let size = await RichComponentViews.toolProseSize(node: node, width: box.size.width) {
            box.size.height = min(size.height, textLimit?.height ?? size.height)
            return ToolRowNode(node: node, frame: CGRect(origin: .zero, size: box.size), box: box, children: [])
        }
        if ToolText.isMarkdown(node) {
            let prose = await ToolRowProse.markdown(ToolText(props: node["p"]), width: box.size.width,
                                                    limit: textLimit, isPage: isPage)
            box.size.height = prose.height
            return ToolRowNode(node: node, frame: CGRect(origin: .zero, size: box.size), box: box, children: [], prose: prose)
        }
        if Self.isProse(node) {
            var inlineLayout = RichJSON.parse(layout)?.members ?? []
            inlineLayout.removeAll { $0.key == "width" }
            inlineLayout.append(("width", .string(RichComponentMeasure.decimal(box.size.width))))
            let proseLayout = Self.json(.object(inlineLayout))
            guard let prose = await ToolRowProse.prepare(node, width: box.size.width, limit: textLimit, measure: { [self] inline in
                let root = RichJSON.object([("m", .string("root")), ("k", .array([inline]))])
                guard let result = await measure(root, layout: proseLayout) else { return nil }
                return await self.boxes(result)?["/0"]
            }) else { return nil }
            box.size.height = prose.height
            return ToolRowNode(node: node, frame: CGRect(origin: .zero, size: box.size), box: box, children: [], prose: prose)
        }
        let name = node["c"]?.string
        // Unlike a chat preview, a page must show every line of text and code.
        // Use the drawing views' full heights before placing the next block.
        if isPage, name == "TextContent" {
            let style = ToolRowLeafView.textContentStyle(node["p"])
            box.size.height = RichTextMeasurer(typography: .tool).t(node["p"]?["text"]?.string ?? "", style: style,
                                                                      width: box.size.width, maxLines: nil)
        } else if isPage, case .codeBlock(let code, let language) = ToolTemplateComponent(node: node) {
            box.size.height = ToolCodeBlockView.height(code: code, language: language, width: box.size.width)
        }
        var children: [ToolRowNode] = []
        if ["Card", "Slot", "ToolHeader", "ShellOutput"].contains(name ?? "") {
            let padding = ToolTemplateComponent.slotPadding(node)
            let limit = name == "Slot" && !isPage
                ? (Int(ToolRowLeafView.scalar(node["p"]?["lines"]) ?? "1") ?? 1, max(0, box.size.height - 2 * padding))
                : textLimit
            var remaining = limit?.1
            let childPlacement: HeaderPlacement = name == "ToolHeader" ? .statusSlot
                : headerPlacement == .statusSlot ? .statusContent : .ordinary
            for (index, child) in (node["k"]?.array ?? []).enumerated() {
                let childPath = path + "/\(index)"
                let childLimit = limit.map { (lines: $0.0, height: max(0, remaining ?? $0.1)) }
                guard let prepared = await prepareNode(child, path: childPath, boxes: boxes, layout: layout, page: page, isPage: isPage,
                    textLimit: childLimit, headerPlacement: childPlacement) else { return nil }
                children.append(prepared)
                if name == "Slot" { remaining = remaining.map { $0 - prepared.box.size.height } }
            }
        } else if ToolTemplateComponent(node: node) == nil, RichComponent(node: node) == nil,
                  !["InlineCode", "TextContent", "ToolText", "Stat", "Progress", "Divider"].contains(name ?? "") { return nil }
        var header: ToolHeaderLayout?
        if name == "Card" {
            guard let metrics = await metrics(for: node, layout: layout) else { return nil }
            let row = node["p"]?["direction"]?.string == "row"
            let available = max(0, box.size.width - 2 * metrics.padding)
            var x = metrics.padding, y = metrics.padding, lineHeight: CGFloat = 0
            for index in children.indices {
                let size = children[index].box.size
                if row {
                    if node["p"]?["wrap"] == .bool(true), x > metrics.padding, x + size.width > available + metrics.padding {
                        x = metrics.padding; y += lineHeight + metrics.gap; lineHeight = 0
                    }
                    children[index].frame.origin = CGPoint(x: x, y: y)
                    x += size.width + metrics.gap
                    lineHeight = max(lineHeight, size.height)
                    if node["p"]?["wrap"] == .bool(true), !Self.fixedWidth(children[index].node) {
                        x = metrics.padding; y += lineHeight + metrics.gap; lineHeight = 0
                    }
                } else {
                    children[index].frame.origin = CGPoint(x: x, y: y)
                    y += size.height + metrics.gap
                }
            }
            if row { Self.alignRow(&children, align: node["p"]?["align"]?.string) }
            if row, headerPlacement == .statusContent, let end = children.map(\.frame.maxX).max() {
                // Keep the Card's spacing and padding. A row already using the
                // whole width has no spare space to move into.
                let spare = max(0, box.size.width - metrics.padding - end)
                for index in children.indices { children[index].frame.origin.x += spare }
            }
        }
        if name == "Card" {
            let padding = await metrics(for: node, layout: layout)?.padding ?? 0
            box.size.height = max(padding * 2, (children.map { $0.frame.maxY }.max() ?? padding) + padding)
        } else if name == "Slot" || name == "ShellOutput" {
            var y: CGFloat = 0
            for index in children.indices {
                children[index].frame.origin.y = y
                y += children[index].box.size.height
            }
            if name == "ShellOutput" { box.size.height = y }
            else if isPage, node["p"]?["waiting"] != .bool(true) {
                box.size.height = y > 0 ? y + 2 * ToolTemplateComponent.slotPadding(node) : 0
            }
        } else if name == "ToolHeader" {
            let layout = ToolHeaderLayout(size: box.size, slot: children.first?.box.size ?? .zero,
                                          props: node["p"])
            if !children.isEmpty {
                var slot = children[0]
                slot.frame.origin = layout.slot.origin
                // Align each status component inside the reserved Slot.
                let interiorWidth = slot.box.size.width - 2 * ToolTemplateComponent.slotPadding(slot.node)
                for index in slot.children.indices {
                    slot.children[index].frame.origin.x = max(0, interiorWidth - slot.children[index].frame.width)
                }
                children[0] = slot
            }
            header = layout
        }
        return ToolRowNode(node: node, frame: CGRect(origin: .zero, size: box.size), box: box, children: children,
                           visibleLines: textLimit?.lines, header: header, isHeaderStatusSlot: headerPlacement == .statusSlot)
    }

    /// The tool catalog's rule for a Card row's `align` (`center`, `end`,
    /// otherwise the top): each child sits that way within its line, and a
    /// Slot's content, when shorter than the Slot's measured box, sits that way
    /// inside the box. Only positions move; every box keeps its measured size.
    static func alignRow(_ children: inout [ToolRowNode], align: String?) {
        let share: CGFloat = align == "center" ? 0.5 : align == "end" ? 1 : 0
        guard share > 0 else { return }
        let lines = Dictionary(grouping: children.indices, by: { children[$0].frame.origin.y })
        for indices in lines.values {
            let lineHeight = indices.map { children[$0].box.size.height }.max() ?? 0
            for index in indices {
                children[index].frame.origin.y += (lineHeight - children[index].box.size.height) * share
            }
        }
        for index in children.indices where children[index].node["c"]?.string == "Slot" {
            let content = children[index].children.map(\.box.size.height).reduce(0, +)
            let padding = ToolTemplateComponent.slotPadding(children[index].node)
            let spare = children[index].box.size.height - 2 * padding - content
            guard spare > 0 else { continue }
            for child in children[index].children.indices {
                children[index].children[child].frame.origin.y += spare * share
            }
        }
    }

    private static func isProse(_ node: RichJSON) -> Bool {
        node["m"]?.string != nil && node["m"]?.string != "root" || node["t"] != nil || node["c"]?.string == "Styled"
    }

    private static func fixedWidth(_ node: RichJSON) -> Bool {
        if node["c"]?.string == "Slot" { return node["p"]?["width"]?.string != "fill" }
        if node["c"]?.string == "ToolText" { return node["p"]?["width"]?.string == "natural" }
        return ["Badge", "InlineCode", "Elapsed", "Agent", "Model"].contains(node["c"]?.string ?? "")
    }

    private static func geometryTree(_ node: RichJSON) -> RichJSON {
        if isProse(node) || ToolText.isMarkdown(node) || ["OpenItem", "FileContent"].contains(node["c"]?.string ?? "")
            || ToolPageBlock.Kind(rawValue: node["c"]?.string ?? "") != nil {
            return .object([("c", .string("TextContent")), ("p", .object([("text", .string(""))])), ("k", .array([]))])
        }
        guard var members = node.members else { return node }
        // Only containers own independently laid-out children. Badge children
        // are its label, not a second set of boxes.
        if node["m"]?.string == "root" || ["Card", "Slot", "ToolHeader", "ShellOutput"].contains(node["c"]?.string ?? "") {
            members.removeAll { $0.key == "k" }
            members.append(("k", .array((node["k"]?.array ?? []).map(geometryTree))))
        }
        return .object(members)
    }

    /// Probe the catalog instead of duplicating its padding and gap tokens in
    /// the app. A one-child column exposes padding; a two-child column adds gap.
    private func metrics(for card: RichJSON, layout: String) async -> (padding: CGFloat, gap: CGFloat)? {
        var props = card["p"]?.members ?? []
        props.removeAll { ["direction", "wrap", "justify", "align"].contains($0.key) }
        props.append(("direction", .string("column")))
        let key = Self.json(.object(props)) + layout
        if let metrics = cardMetrics[key] { return metrics }
        let slot = RichJSON.object([("c", .string("Slot")), ("p", .object([
            ("width", .string("short")), ("waiting", .bool(true))
        ])), ("k", .array([]))])
        func root(_ count: Int) -> RichJSON {
            .object([("m", .string("root")), ("k", .array([
                .object([("c", .string("Card")), ("p", .object(props)), ("k", .array(Array(repeating: slot, count: count)))])]))])
        }
        guard let one = await measure(root(1), layout: layout), let first = boxes(one),
              let two = await measure(root(2), layout: layout), let second = boxes(two),
              let a = first["/0"]?.size.height, let child = first["/0/0"]?.size.height,
              let b = second["/0"]?.size.height else { return nil }
        let padding = max(0, (a - child) / 2), gap = max(0, b - 2 * child - 2 * padding)
        cardMetrics[key] = (padding, gap)
        return (padding, gap)
    }

    static func json(_ value: RichJSON) -> String {
        switch value {
        case .null: return "null"
        case .bool(let flag): return flag ? "true" : "false"
        case .number(let text): return text
        case .string(let text): return ToolCallJSON.encode(text) ?? "null"
        case .array(let items): return "[\(items.map(json).joined(separator: ","))]"
        case .object(let members): return "{\(members.map { "\(json(.string($0.key))):\(json($0.value))" }.joined(separator: ","))}"
        }
    }
}
