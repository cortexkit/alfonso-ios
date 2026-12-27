import SubcChatAskSupport
import UIKit

/// A measured, frame-laid thread inside the page's existing scroll view.
/// Distant turns reserve space without creating a text view or loading photos.
final class AskClarificationThreadView: UIView {
    struct Input: Equatable {
        var entries: [AskThreadEntry]
        let attachmentTitles: [Int: String]
        let project: ProjectInformation?
        let mentions: MentionDisplaySnapshot
        let linkComputer: Int?
        let recipient: AskClarificationRecipient
        /// The Fonso that a question lies with, which speaks in the thread
        /// where the person does in their own questions.
        var answerer: String? = nil
    }

    struct Row {
        let view: UIView
        var receipt: AskClarificationReceipt? = nil
    }

    private(set) var input: Input
    private let heading = AskPageUI.section(String(localized: .Asks.talkTitle))
    private let makeRow: (Int, Input, AskProseDiagrams?) -> Row
    private let removeRow: (Int) -> Void
    private let relayout: (AskClarificationThreadView) -> Void
    private var rows: [Int: Row] = [:]
    private var exactHeights: [Int: CGFloat] = [:]
    private var estimates: [CGFloat] = []
    private var preceding: (geometry: Geometry, heights: [CGFloat], exact: [Int: CGFloat])?
    private var frames: [CGRect] = []
    private var preparation: Task<Void, Never>?
    // Diagrams in agent turns, laid out at the bubble width of
    // `diagramsGeometry`. A turn that may hold one is built only once they are
    // ready, so its first measured height already includes them.
    private var diagrams: [Int: AskProseDiagrams] = [:]
    private var diagramsGeometry: Geometry?
    // Shared turns keep the previous thread's diagrams while this one prepares,
    // so a new turn arriving doesn't blank the diagrams above it.
    private var carriedDiagrams: (geometry: Geometry, turns: Int)?
    private var measuredFor: Geometry?
    private var headingHeight: CGFloat = 0
    private var lastViewportTop: CGFloat?
    private var prefetchesBelow = true
    private var laidOut = false
    private var updating = false
    private(set) var rowsBuilt = 0

    init(input: Input, preceding previous: AskClarificationThreadView? = nil,
         makeRow: @escaping (Int, Input, AskProseDiagrams?) -> Row, removeRow: @escaping (Int) -> Void,
         relayout: @escaping (AskClarificationThreadView) -> Void) {
        self.input = input
        self.makeRow = makeRow
        self.removeRow = removeRow
        self.relayout = relayout
        super.init(frame: .zero)
        // Keep the displayed heights of shared turns as estimates while the
        // new thread measures. Titles or mentions can change their exact heights.
        if let previous, let geometry = previous.measuredFor {
            let shared = zip(input.entries, previous.input.entries).prefix {
                $0.0.withoutDeliveryReceipt == $0.1.withoutDeliveryReceipt
            }.count
            let heights = previous.frames.prefix(shared).map(\.height)
            let sameTextInputs = input.attachmentTitles == previous.input.attachmentTitles
                && input.project == previous.input.project && input.mentions == previous.input.mentions
            let exact = sameTextInputs ? previous.exactHeights.filter { index, height in
                heights.indices.contains(index) && heights[index] == height
            } : [:]
            preceding = (geometry, heights, exact)
            if previous.diagramsGeometry == geometry {
                diagrams = previous.diagrams.filter { $0.key < shared }
                carriedDiagrams = (geometry, shared)
            }
        }
        addSubview(heading)
        accessibilityElements = [heading]
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitDisplayScale.self]) { (view: Self, _) in
            view.invalidateGeometry()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    var mountedRowCount: Int { rows.count }
    var preparedRowCount: Int { estimates.count }
    /// The heights measured off the main thread, before any turn is built.
    var preparedHeights: [CGFloat] { estimates }

    func updateReceipts(to entries: [AskThreadEntry]) -> Bool {
        let previous = input.entries
        if previous == entries { return true }
        guard previous.count == entries.count, zip(previous, entries).allSatisfy({
            $0.0.withoutDeliveryReceipt == $0.1.withoutDeliveryReceipt
        }) else { return false }
        input.entries = entries
        for (index, row) in rows where previous[index].deliveredMs != entries[index].deliveredMs {
            row.receipt?.update(deliveredMs: entries[index].deliveredMs)
        }
        return true
    }

    func firstTurn(in viewport: CGRect) -> (index: Int, frame: CGRect)? {
        frames.firstIndex { $0.intersects(viewport) }.map { ($0, frames[$0]) }
    }

    func frame(of entry: AskThreadEntry, near index: Int) -> CGRect? {
        let turn = entry.withoutDeliveryReceipt
        if frames.indices.contains(index), input.entries[index].withoutDeliveryReceipt == turn { return frames[index] }
        guard let match = input.entries.firstIndex(where: { $0.withoutDeliveryReceipt == turn }),
              frames.indices.contains(match) else { return nil }
        return frames[match]
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let height = heading.sizeThatFits(CGSize(width: max(0, size.width - 4), height: size.height)).height
        let fallback = precedingHeights(for: geometry(for: size.width))
        let content = input.entries.indices.reduce(CGFloat.zero) { $0 + 8 + rowHeight($1, fallback: fallback) }
        return CGSize(width: size.width, height: height + content)
    }

    private func precedingHeights(for geometry: Geometry) -> [CGFloat] {
        guard let preceding, preceding.geometry == geometry else { return [] }
        return preceding.heights
    }

    private func rowHeight(_ index: Int, fallback: [CGFloat]) -> CGFloat {
        if let exact = exactHeights[index] { return exact }
        if estimates.indices.contains(index) { return estimates[index] }
        if fallback.indices.contains(index) { return fallback[index] }
        let entry = input.entries[index]
        return 64 + (entry.attachments?.isEmpty == false ? 101 : 0) + CGFloat(entry.attachmentIndexes?.count ?? 0) * 20
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        let size = heading.sizeThatFits(CGSize(width: bounds.width - 4, height: .greatestFiniteMagnitude))
        heading.frame = CGRect(x: 2, y: 0, width: size.width, height: size.height)
        headingHeight = size.height
        prepare(width: bounds.width)
        recalculateFrames()
        laidOut = true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            // A page update can move this thread into a new card, which takes it out of
            // the window for a moment while the page stays open. Cancel only if it is
            // still out of the window on the next turn.
            Task { @MainActor [weak self] in
                guard let self, self.window == nil else { return }
                self.cancelPreparation()
            }
        } else { setNeedsLayout() }
    }

    private func invalidateGeometry() {
        cancelPreparation()
        exactHeights.removeAll()
        relayout(self)
        setNeedsLayout()
    }

    private func cancelPreparation() {
        preparation?.cancel()
        preparation = nil
        measuredFor = nil
    }

    private func recalculateFrames() {
        let width = Self.cardWidth(for: bounds.width)
        let fallback = precedingHeights(for: geometry(for: bounds.width))
        var y = headingHeight
        frames = input.entries.indices.map { index in
            y += 8
            let height = rowHeight(index, fallback: fallback)
            let x = input.entries[index].who == "user" ? bounds.width - width : 0
            defer { y += height }
            return CGRect(x: x, y: y, width: width, height: height)
        }
        for (index, row) in rows { row.view.frame = frames[index] }
    }

    private static func cardWidth(for pageWidth: CGFloat) -> CGFloat {
        max(0, min(324, pageWidth - 36))
    }

    func updateViewport() {
        guard laidOut, !updating, let window, !frames.isEmpty else { return }
        var parent = superview
        while let candidate = parent, !(candidate is UIScrollView) { parent = candidate.superview }
        let area: CGRect
        if let scroll = parent as? UIScrollView {
            area = convert(scroll.bounds.inset(by: scroll.adjustedContentInset), from: scroll)
        } else {
            area = convert(window.bounds, from: window)
        }
        guard area.height > 0 else { return }
        if let top = lastViewportTop, top != area.minY { prefetchesBelow = area.minY > top }
        lastViewportTop = area.minY
        let prefetched = CGRect(x: area.minX, y: prefetchesBelow ? area.minY : area.minY - area.height,
                                width: area.width, height: 2 * area.height)
        updating = true
        defer { updating = false }
        let desired = frames.indices.filter { frames[$0].intersects(prefetched) }
        let retained = Set(desired)
        for index in rows.keys.filter({ !retained.contains($0) }) {
            rows.removeValue(forKey: index)?.view.removeFromSuperview()
            removeRow(index)
        }
        var changedHeights = false
        let current = geometry(for: bounds.width)
        let carried = carriedDiagrams.flatMap { $0.geometry == current ? $0.turns : nil } ?? 0
        let diagramsReady = diagramsGeometry == current
        for index in desired {
            let existing = rows[index]
            if existing == nil, !diagramsReady, index >= carried, Self.mayDrawDiagram(input.entries[index]) { continue }
            let row = existing ?? makeRow(index, input, diagrams[index])
            if exactHeights[index] == nil {
                let fitted = row.view.sizeThatFits(CGSize(width: frames[index].width, height: .greatestFiniteMagnitude))
                changedHeights = changedHeights || abs(fitted.height - frames[index].height) > 0.01
                exactHeights[index] = fitted.height
            }
            if existing == nil {
                rows[index] = row
                rowsBuilt += 1
                var frame = frames[index]
                frame.size.height = exactHeights[index] ?? frame.height
                row.view.frame = frame
                addSubview(row.view)
                row.view.layoutIfNeeded()
                AskPageUI.nameProse(in: row.view)
            }
        }
        accessibilityElements = [heading] + desired.compactMap { rows[$0]?.view }
        if changedHeights {
            // Let the page capture the old frames before the new heights move them.
            relayout(self)
            setNeedsLayout()
        }
    }
}

extension AskThreadEntry {
    var withoutDeliveryReceipt: Self {
        var entry = self
        entry.deliveredMs = nil
        return entry
    }
}

private extension AskClarificationThreadView {
    struct Geometry: Equatable, Sendable {
        let width: CGFloat
        let category: UIContentSizeCategory
        let scale: CGFloat
    }

    // Only value inputs and immutable font and style objects cross to the detached
    // measurement, which is why marking this Sendable by hand is safe. The room
    // transcript measures its posts off the main thread the same way.
    struct Measurement: @unchecked Sendable {
        let input: Input
        let geometry: Geometry
        let prose: ProseStyle
        let meta: UIFont
        let caption: UIFont
    }

    func geometry(for width: CGFloat) -> Geometry {
        Geometry(width: Self.cardWidth(for: width), category: traitCollection.preferredContentSizeCategory,
                 scale: max(1, traitCollection.displayScale))
    }

    func prepare(width: CGFloat) {
        let geometry = geometry(for: width)
        guard geometry.width > 24, geometry != measuredFor else { return }
        cancelPreparation()
        measuredFor = geometry
        exactHeights = preceding?.geometry == geometry ? (preceding?.exact ?? [:]) : [:]
        let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        let input = Measurement(input: input, geometry: geometry, prose: AskPageProse.body, meta: AskPageFonts.meta, caption: caption)
        preparation = Task.detached(priority: .utility) { [weak self] in
            let diagrams = await Self.prepareDiagrams(input)
            guard !Task.isCancelled else { return }
            let heights = Self.measure(input, diagrams: diagrams)
            guard !Task.isCancelled else { return }
            await self?.install(heights, diagrams: diagrams, for: geometry)
        }
    }

    func install(_ heights: [CGFloat], diagrams: [Int: AskProseDiagrams], for geometry: Geometry) {
        guard !Task.isCancelled, measuredFor == geometry, heights.count == input.entries.count else { return }
        preparation = nil
        estimates = heights
        self.diagrams = diagrams
        diagramsGeometry = geometry
        preceding = nil
        relayout(self)
        setNeedsLayout()
    }

    nonisolated static func mayDrawDiagram(_ entry: AskThreadEntry) -> Bool {
        entry.who == "agent" && ChatDiagrams.mayContainDiagram(entry.text)
    }

    /// Laid out from the agent's own text at the bubble's text width, the
    /// width `measure` gives the turn's prose.
    nonisolated static func prepareDiagrams(_ plan: Measurement) async -> [Int: AskProseDiagrams] {
        var prepared: [Int: AskProseDiagrams] = [:]
        for (index, entry) in plan.input.entries.enumerated() where mayDrawDiagram(entry) {
            guard !Task.isCancelled else { break }
            prepared[index] = await AskProseDiagrams.prepare(entry.text, width: plan.geometry.width - 24)
        }
        return prepared
    }

    nonisolated static func measure(_ plan: Measurement, diagrams: [Int: AskProseDiagrams]) -> [CGFloat] {
        let meter = RoomRowTextMeter()
        let width = plan.geometry.width - 24
        let scale = plan.geometry.scale
        func rounded(_ value: CGFloat) -> CGFloat { ceil(value * scale) / scale }
        let meta = rounded(plan.meta.lineHeight)
        let style = MarkdownProseStyle.page(plan.prose)
        return plan.input.entries.enumerated().compactMap { index, entry in
            guard !Task.isCancelled else { return nil }
            let prose: CGFloat
            if entry.who == "agent" {
                let parsed = MarkdownBlock.parse(TextReferenceLinks.markdown(entry.text, project: plan.input.project))
                prose = AskProseLayout.height(AskProseLayout.pieces(parsed, measuring: MarkdownBlock.parse(entry.text),
                    mentions: plan.input.mentions, width: width, category: plan.geometry.category, style: style,
                    diagrams: diagrams[index]))
            } else {
                let text = NSAttributedString(string: entry.text, attributes: [.font: plan.prose.font])
                prose = rounded(meter.size(text, width: width, rounds: false).height)
            }
            let references = (entry.attachmentIndexes ?? []).reduce(CGFloat.zero) { height, index in
                let title = plan.input.attachmentTitles[index] ?? String(localized: .Asks.attachmentNumber(index: index))
                let text = NSAttributedString(string: title, attributes: [.font: plan.caption])
                return height + 5 + rounded(meter.size(text, width: max(1, width - 24), rounds: false).height)
            }
            let showsPhotos = (entry.attachments ?? []).contains { $0.mime.lowercased().hasPrefix("image/") }
            return 24 + 2 * meta + 10 + prose + references + (showsPhotos ? 101 : 0)
        }
    }
}
