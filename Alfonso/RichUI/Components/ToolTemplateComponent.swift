import UIKit

extension NSAttributedString.Key {
    static let toolOpenItem = Self("alfonso.toolOpenItem")
}

/// Occipital's tool catalog 1.1 leaves. The evaluator resolves each Slot's `needs` and
/// emits `waiting`, so a completion Slot can wait beside a filled record Slot.
enum ToolTemplateComponent: Equatable, Sendable {
    case slot(waiting: Bool, lines: Int)
    case shellOutput(task: String?)
    case elapsed(start: Double?, end: Double?)
    case agent(id: String)
    case model(id: String)
    case openItem(id: String, label: String)
    case diff
    case fileContent(path: String, text: String)
    case cardHeader(title: String, subtitle: String?)
    case codeBlock(code: String, language: String?)

    init?(node: RichJSON) {
        guard node["e"] == nil else { return nil }
        let props = node["p"]
        switch node["c"]?.string {
        case "Slot":
            self = .slot(waiting: props?["waiting"] == .bool(true),
                         lines: Int(min(max(Self.number(props?["lines"]) ?? 1, 1), 3)))
        case "ShellOutput": self = .shellOutput(task: props?["task"]?.string)
        case "Elapsed": self = .elapsed(start: Self.number(props?["start"]), end: Self.number(props?["end"]))
        case "Agent": self = .agent(id: props?["id"]?.string ?? "")
        case "Model": self = .model(id: props?["id"]?.string ?? "")
        case "OpenItem":
            guard let id = props?["id"]?.string, let label = props?["label"]?.string else { return nil }
            self = .openItem(id: id, label: label)
        case "Diff": self = .diff
        case "FileContent":
            guard let path = props?["path"]?.string, let text = props?["text"]?.string else { return nil }
            self = .fileContent(path: path, text: text)
        case "CardHeader":
            guard let title = props?["title"]?.string else { return nil }
            let subtitle = props?["subtitle"]?.string.map { RichLayout.clip($0, RichLayout.clipBody) }
            self = .cardHeader(title: RichLayout.clip(title, RichLayout.clipTitle), subtitle: subtitle)
        case "CodeBlock":
            guard let code = props?["codeString"]?.string else { return nil }
            self = .codeBlock(code: code, language: props?["language"]?.string)
        default: return nil
        }
    }

    static func slotPadding(_ node: RichJSON) -> CGFloat {
        node["c"]?.string == "Slot" && node["p"]?["box"]?.string == "code" ? RichLayout.codePad : 0
    }

    private static func number(_ value: RichJSON?) -> Double? {
        let text: String?
        switch value {
        case .number(let number)?: text = number
        default: text = value?["number"]?.string
        }
        guard let text, let number = Double(text), number.isFinite else { return nil }
        return number
    }
}

struct ToolSlotTiming: Equatable, Sendable {
    var finishedAtMs: Double?
    var loadingWindowMs: Double?
    var notKept = false
    /// A failed fill must hide the old children even if their needs was present.
    var fillFailed = false
    /// A page detail request has no record-loading deadline of its own.
    var waitsIndefinitely = false

    enum Look: Equatable { case filled, loading, notKept }

    func look(waiting: Bool, nowMs: Double) -> Look {
        if fillFailed { return .notKept }
        if !waiting { return .filled }
        if waitsIndefinitely, !notKept { return .loading }
        guard !notKept, let finishedAtMs, finishedAtMs.isFinite,
              let loadingWindowMs, loadingWindowMs.isFinite, loadingWindowMs > 0,
              nowMs.isFinite, max(nowMs - finishedAtMs, 0) < loadingWindowMs else { return .notKept }
        return .loading
    }

    var deadlineMs: Double? {
        guard let finishedAtMs, let loadingWindowMs else { return nil }
        let deadline = finishedAtMs + loadingWindowMs
        return deadline.isFinite ? deadline : nil
    }
}

/// Conversation-owned capabilities only. There are no handlers for template
/// state changes, refreshing reads, composing messages or opening web addresses.
@MainActor
struct ToolComponentContext {
    var timing = ToolSlotTiming()
    var profile: OccipitalToolTemplateProfile = .row
    var nowMs: () -> Double = { Date().timeIntervalSince1970 * 1_000 }
    var reduceMotion: () -> Bool = { UIAccessibility.isReduceMotionEnabled }
    var directory: AgentCreatureDirectory = .shared
    /// The model catalog's names for the models these rows draw, from the
    /// computer that runs them. Left nil, a model row keeps this phone's own
    /// words formed from the id.
    var modelNames: ModelNamesStore? = nil
    var links: ChatLinks = .shared
    var linkScope: ChatLinkScope?
    /// The host resolves only work cards it can actually present on this computer.
    var workItemAction: (String) -> (() -> Void)? = { _ in nil }
    var shellAction: (String) -> (() -> Void)? = { _ in nil }
    var peerAction: (String) -> (() -> Void)? = { _ in nil }
    var openFile: ((ToolPageFile, UIView) -> Void)?
    var selectFileSource: (String, Bool) -> Void = { _, _ in }
    var setExpanded: (String, Bool) -> Void = { _, _ in }
    var copyText: (String) -> Void = { TextCopyDestination().copy($0) }
    var pageTitle: String?
    var shellOutputView: (([Int], ToolPageShellOutput, CGFloat) -> UIView)?
    var pictureThumbnail: ToolPagePictureView.Load?
    /// The whole picture, for looking at it over the full screen.
    var pictureWhole: (@Sendable (String) async -> Data?)?
    var registerPicture: ((ToolPagePictureView) -> Void)?

    /// Template hosts pass the computer's client to share the Chat details cache.
    init(client: (any ManagementClient)? = nil) {
        modelNames = client.map { ModelNamesStore.shared(client: $0) }
    }

    func pageLayout(category: UIContentSizeCategory, sourcePaths: Set<String> = []) -> ToolPageLayout {
        ToolPageLayout(category: category, sourcePaths: sourcePaths, title: pageTitle,
                       canOpen: { id in itemAction(id: id) != nil })
    }

    func itemAction(id: String, source: UIView? = nil) -> (() -> Void)? {
        if let taskID = Self.shellTaskID(id) { return shellAction(taskID) }
        if WorkItemReference.matches(id) { return workItemAction(id) }
        if id.hasPrefix("peer:agent_") { return peerAction(String(id.dropFirst("peer:".count))) }
        guard let url = URL(string: id) else { return nil }
        let target = ChatLinkTarget(url)
        switch target {
        case .ask, .artifact, .file: break
        default: return nil
        }
        guard links.opens(target, scope: linkScope) else { return nil }
        return { [weak source] in links.open(target, words: "", scope: linkScope, source: source) }
    }

    func fileScope(for call: AgentToolCall, records: ToolCallRecordsReply, detail: ToolCallDetailReply?) -> ToolPageFileScope? {
        guard let computer = linkScope?.client.computerID else { return nil }
        return ToolPageFileScope(callKey: call.callKey, tool: call.name, records: records, detail: detail,
                                 machineID: ComputerMachineIDs.load()[computer])
    }

    static func shellTaskID(_ id: String) -> String? {
        guard id.hasPrefix("shell:"), id.count > "shell:".count else { return nil }
        return String(id.dropFirst("shell:".count))
    }
}

extension RichComponentViews {
    /// The tree renderer supplies library-measured boxes and already positioned
    /// Slot children. Reply components keep their existing drawing path.
    @MainActor
    static func makeTool(
        node: RichJSON, box: RichMeasuredBox, context: ToolComponentContext,
        content: UIView? = nil
    ) -> UIView? {
        guard let component = ToolTemplateComponent(node: node) else {
            guard let reply = RichComponent(node: node) else { return nil }
            return make(reply, box: box.size, state: box.state, typography: .tool)
        }
        switch component {
        case .slot(let waiting, let lines):
            return ToolSlotView(box: box.size, waiting: waiting, lines: lines, context: context, content: content,
                                padding: ToolTemplateComponent.slotPadding(node))
        case .shellOutput:
            return content ?? UIView(frame: CGRect(origin: .zero, size: box.size))
        case .elapsed(let start, let end):
            return ToolElapsedView(box: box.size, start: start, end: end, nowMs: context.nowMs)
        case .agent(let id): return ToolIdentityView(box: box.size, agentID: id, directory: context.directory)
        case .model(let id): return ToolIdentityView(box: box.size, modelID: id, names: context.modelNames)
        case .openItem(let id, let label):
            guard context.profile == .page else { return nil }
            let view = ToolOpenItemView(box: box.size, id: id, label: label, context: context)
            return view.button == nil ? nil : view
        case .diff:
            guard context.profile == .page else { return nil }
            return ToolDiffView(box: box.size, diff: ToolDiff(hunks: node["p"]?["hunks"]?.array ?? []),
                                path: node["p"]?["path"]?.string)
        case .cardHeader(let title, let subtitle):
            guard context.profile == .page else { return nil }
            return ToolCardHeaderView(box: box.size, title: title, subtitle: subtitle)
        case .codeBlock(let code, let language):
            guard context.profile == .page else { return nil }
            return ToolCodeBlockView(box: box.size, code: code, language: language)
        case .fileContent:
            return nil // The page preparer supplies the selected face and its measured box.
        }
    }

    /// OpenItem is inline page prose. Occipital deliberately defers its text
    /// measurement to the host, exactly as it does for Styled and Markdown.
    @MainActor
    static func toolProseSize(node: RichJSON, width: CGFloat) -> CGSize? {
        guard case .openItem(_, let label) = ToolTemplateComponent(node: node) else { return nil }
        return RichStyledView.measuredSize(text: label, width: width)
    }
}

/// Geometry belongs to Occipital. These views only draw inside its box.
@MainActor
class ToolMeasuredView: UIView {
    let measuredSize: CGSize

    init(box: CGSize) {
        measuredSize = box
        super.init(frame: CGRect(origin: .zero, size: box))
        clipsToBounds = true
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var intrinsicContentSize: CGSize { measuredSize }
    override func sizeThatFits(_ size: CGSize) -> CGSize { measuredSize }
}
