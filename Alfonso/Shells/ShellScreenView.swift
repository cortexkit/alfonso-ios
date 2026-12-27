import UIKit

/// Fitting logs start at their first line. Longer ones open at their latest output.
enum ShellOutputLayout {
    enum Content { case lines, pty }
    enum Anchor { case topLeading, bottom }

    static let inset: CGFloat = 16

    static func anchor(for content: Content, fitting: Bool) -> Anchor {
        switch content {
        case .lines: fitting ? .topLeading : .bottom
        case .pty: .topLeading
        }
    }
}

/// One shell's live output and, when supported, the hold to stop it.
final class ShellScreenView: MenuScrollPage, UIScrollViewDelegate {
    private struct StopControls: Equatable {
        var notices: [String] = []
        var showsHold = false
    }

    private struct FrameInput: Equatable {
        let row: ShellRow
        let output: ShellOutputBuffer
        let liveUnavailable: Bool
        let stop: StopControls
    }

    private struct HeaderInput: Equatable {
        let title: String
        let command: String
        let width: CGFloat
    }

    private struct TextRunKey: Hashable {
        struct Line: Hashable {
            let id: Int
            let text: String
        }
        let lines: [Line]
        let width: CGFloat
    }

    private let row: ShellRow
    private let list: ShellsTabModel
    private let output: ShellOutputModel
    private let stop: ShellStopModel
    private let tint: CreatureTint
    private let who: String
    private let place: String
    private let fonsoName: String?
    private let computerName: String?
    private let observesScene: Bool
    private var sceneState: UIScene.ActivationState?
    private var outputTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var activeObserver: (any NSObjectProtocol)?
    private var inactiveObserver: (any NSObjectProtocol)?
    private let wash = CAGradientLayer()
    private var header: UIView?
    private var headerInput: HeaderInput?
    private var headerMark: UIView?
    private var shownMark: ShellsWording.Mark?
    private var measuredLines = ShellLineMeasurements()
    private var headingHeight: CGFloat = 0
    private var footer: UIView?
    private var endingHeight: CGFloat = 0
    private var stopArea: UIView?
    private var stopLayout: (controls: StopControls, width: CGFloat, category: UIContentSizeCategory)?
    private var newest: UIButton?
    private var following = true
    private var needsTail = true
    private var priorReceived: ShellOffsets?
    private var priorEnded = false
    private var isPTY = false
    private var visible = false

    init(row: ShellRow, list: ShellsTabModel, output: ShellOutputModel, tint: CreatureTint, who: String, place: String,
         fonsoName: String? = nil, computerName: String? = nil,
         sceneState: UIScene.ActivationState? = nil, clock: MenuPageClock = MenuPageClock()) {
        self.row = row
        self.list = list
        self.output = output
        stop = list.stop
        self.tint = tint
        self.who = who
        self.place = place
        self.fonsoName = fonsoName.flatMap { $0.isEmpty ? nil : $0 }
        self.computerName = computerName.flatMap { $0.isEmpty ? nil : $0 }
        self.sceneState = sceneState
        observesScene = sceneState == nil
        super.init(clock: clock, cadence: .periodic(1))
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { ShellOutputLayout.inset }
    override var scrollsUnderBottomSafeArea: Bool { false }
    override var topPadding: CGFloat { ShellOutputLayout.inset }
    override var bottomPadding: CGFloat { ShellOutputLayout.inset }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.layer.insertSublayer(wash, at: 0)
        updateWash()
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (page: Self, _) in page.updateWash() }
        scroll.delegate = self
        scroll.rowGap = 1
        scroll.layer.cornerRadius = 22
        scroll.layer.cornerCurve = .continuous
        scroll.backgroundColor = PaperPalette.card
        scroll.clipsToBounds = true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        visible = true
        if observesScene, let scene = view.window?.windowScene {
            sceneState = scene.activationState
            activeObserver = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: scene, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setSceneState(.foregroundActive) }
            }
            inactiveObserver = NotificationCenter.default.addObserver(forName: UIScene.willDeactivateNotification, object: scene, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setSceneState(.foregroundInactive) }
            }
        }
        startFollowingOutputIfActive()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        outputTask?.cancel()
        outputTask = nil
        statusTask?.cancel()
        statusTask = nil
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver); self.activeObserver = nil }
        if let inactiveObserver { NotificationCenter.default.removeObserver(inactiveObserver); self.inactiveObserver = nil }
    }

    private func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        startFollowingOutputIfActive()
    }

    private func startFollowingOutputIfActive() {
        guard visible, sceneState == .foregroundActive else {
            outputTask?.cancel()
            outputTask = nil
            statusTask?.cancel()
            statusTask = nil
            return
        }
        guard outputTask == nil else { return }
        outputTask = Task { [output] in await output.follow() }
        statusTask = Task { [weak self, stop, list] in
            var firstCheck = true
            var firstRead = true
            while !Task.isCancelled, self?.currentRow.canStop == true, self?.usesOriginalComputer == true {
                await stop.checkOffered(force: firstCheck)
                firstCheck = false
                guard !Task.isCancelled else { return }
                if stop.offered != false {
                    await ManagementReadPriority.withBackground(if: !firstRead) { await list.refreshForShellPage() }
                    firstRead = false
                }
                self?.refresh()
                try? await Task.sleep(for: ShellsTabModel.pollInterval)
            }
        }
    }

    private func updateWash() {
        wash.colors = [tint.washColor.resolvedColor(with: traitCollection).cgColor,
                       PaperPalette.paper.resolvedColor(with: traitCollection).cgColor]
        if !isPTY { PaperBorder.hairline.apply(to: scroll.layer, traits: traitCollection) }
    }

    override func scrollFrame(in content: CGRect) -> CGRect {
        CGRect(x: content.minX + 12, y: content.minY + headingHeight,
               width: max(0, content.width - 24), height: max(0, content.height - headingHeight - endingHeight - 8))
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        wash.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: 420)
        let body = view.safeAreaLayoutGuide.layoutFrame
        header?.frame.origin = CGPoint(x: body.minX + 20, y: body.minY + 12)
        footer?.frame.origin = CGPoint(x: body.minX + 22, y: scroll.frame.maxY + 8)
        stopArea?.frame.origin = CGPoint(x: body.midX - (stopArea?.bounds.width ?? 0) / 2,
                                         y: (footer?.frame.maxY ?? scroll.frame.maxY) + 8)
        if let newest, !newest.isHidden {
            let target = newest.sizeThatFits(CGSize(width: body.width - 24, height: 60))
            newest.frame = CGRect(x: body.midX - target.width / 2, y: scroll.frame.maxY - 22 - target.height,
                                  width: target.width, height: target.height)
        }
        if needsTail && !isPTY && scroll.bounds.height > 0 {
            scrollTail(animated: false)
            needsTail = false
        }
    }

    private var usesOriginalComputer: Bool { list.stop === stop }

    private var currentRow: ShellRow {
        ShellStopModel.latest(output.shown.ended, usesOriginalComputer ? list.state.rows[row.taskId] : nil,
                              stop.replyRow(for: row.taskId), row) ?? row
    }

    private var frameInput: FrameInput {
        let current = currentRow
        return FrameInput(row: current, output: output.shown, liveUnavailable: output.liveUnavailable,
                          stop: stopControls(for: current))
    }

    override func renderToken() -> MenuRenderToken { MenuRenderToken(frameInput) }

    /// The running time changes every second but isn't part of `frameInput`,
    /// so a clock tick updates only the header and leaves the log alone.
    override func refresh() {
        super.refresh()
        updateHeaderMark()
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let input = frameInput
        let screen = input.row.isPTY ? input.output.screen : nil
        if isPTY != (screen != nil) { scroll.contentOffset = .zero }
        isPTY = screen != nil
        newest?.isHidden = following || isPTY
        scroll.showsHorizontalScrollIndicator = !isPTY
        scroll.showsVerticalScrollIndicator = !isPTY
        if isPTY { scroll.layer.borderWidth = 0 }
        else { PaperBorder.hairline.apply(to: scroll.layer, traits: traitCollection) }
        if following && (priorReceived != input.output.received || priorEnded != input.row.hasEnded) {
            needsTail = true
        }
        priorReceived = input.output.received
        priorEnded = input.row.hasEnded
        updateHeader(input, width: width + 16)
        footer?.removeFromSuperview()
        footer = nil
        endingHeight = 0
        if isPTY && input.row.hasEnded {
            let end = ending(input.row, width: width + 12)
            let footer = end.make()
            footer.frame.size = end.size
            view.addSubview(footer)
            self.footer = footer
            endingHeight = end.size.height + 16
        }
        updateStopArea(input.stop, width: width + 12, category: category)
        updateAccessibilityOrder()
        view.setNeedsLayout()
        if let screen { return [pty(screen)] }
        return lines(input, width: width)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isPTY, scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating else { return }
        let atBottom = scrollView.contentOffset.y + scrollView.bounds.height >= scrollView.contentSize.height - 40
        if following != atBottom {
            following = atBottom
            setNewestVisible(!atBottom)
        }
    }

    private func resumeFollowing() {
        following = true
        setNewestVisible(false)
        scrollTail(animated: true)
    }

    private func setNewestVisible(_ visible: Bool) {
        if visible, newest == nil {
            var configuration = UIButton.Configuration.glass()
            configuration.cornerStyle = .capsule
            configuration.image = UIImage(systemName: "arrow.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
            configuration.imagePadding = 6
            configuration.contentInsets = .init(top: 8, leading: 14, bottom: 8, trailing: 14)
            configuration.baseForegroundColor = tint.accentColor
            var title = AttributedString(String(localized: .Shells.shellsNewest))
            title.font = PaperText.font(14, weight: .semibold, design: .rounded)
            configuration.attributedTitle = title
            let button = UIButton(configuration: configuration)
            button.accessibilityLabel = String(localized: .Shells.shellsNewest)
            button.addAction(UIAction { [weak self] _ in self?.resumeFollowing() }, for: .touchUpInside)
            newest = button
            view.addSubview(button)
        }
        newest?.isHidden = !visible || isPTY
        if let newest { view.bringSubviewToFront(newest) }
        updateAccessibilityOrder()
        view.setNeedsLayout()
    }

    private func updateAccessibilityOrder() {
        view.accessibilityElements = (header.map { [$0] } ?? []) + [scroll] + (footer.map { [$0] } ?? [])
            + (stopArea.map { [$0] } ?? []) + (newest.map { [$0] } ?? [])
    }

    private func scrollTail(animated: Bool) {
        let fitting = scroll.contentSize.height <= scroll.bounds.height
        let y = ShellOutputLayout.anchor(for: .lines, fitting: fitting) == .bottom
            ? max(0, scroll.contentSize.height - scroll.bounds.height) : 0
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: animated)
    }
}

private extension ShellScreenView {
    var stopExplanation: String {
        String(localized: .Shells.shellStopEnds(computer: computerName)) + " " + String(localized: .Shells.shellStopSeen(name: fonsoName))
    }

    private func stopControls(for row: ShellRow) -> StopControls {
        let status = stop.status(for: row.taskId)
        if status == .missing { return StopControls(notices: [String(localized: .Shells.shellNotListed)]) }
        if status == .alreadyFinished { return StopControls(notices: [String(localized: .Shells.shellHadEnded)]) }
        guard row.canStop, stop.offered != false else { return StopControls() }
        if status == .stopping || status == .pending { return StopControls(notices: [String(localized: .Shells.shellStopping)]) }
        if stop.isReadOnly {
            return StopControls(notices: [String(localized: .Shells.shellReadOnly(computer: computerName))])
        }
        var notices: [String] = []
        if status == .unconfirmed { notices.append(String(localized: .Shells.shellStopUnconfirmed(computer: computerName))) }
        if status == .noAnswer { notices.append(String(localized: .Shells.shellStopUnanswered(computer: computerName))) }
        if !usesOriginalComputer || stop.disconnected || (list.lastReadFailed && !list.watchOpen && !output.isConnected) {
            notices.append(String(localized: .Shells.shellStopUnreachable(computer: computerName)))
            return StopControls(notices: notices)
        }
        return StopControls(notices: notices, showsHold: stop.offered == true)
    }

    private func updateStopArea(_ controls: StopControls, width: CGFloat, category: UIContentSizeCategory) {
        if stopLayout?.controls != controls || stopLayout?.width != width || stopLayout?.category != category {
            stopLayout = (controls, width, category)
            stopArea?.removeFromSuperview()
            stopArea = nil
            var boxes = controls.notices.map { MenuBox.text($0, FlowRow.meta, PaperPalette.inkSoft, width: width) }
            if controls.showsHold {
                let size = CGSize(width: width, height: PaperHoldButton.height(width: width, category: category))
                boxes.append(MenuBox(size: size) { [weak self] in
                    let button = PaperHoldButton(String(localized: .Shells.shellHoldToStop), symbol: "stop.fill",
                                                 hint: String(localized: .Shells.shellHoldHint),
                                                 duration: HoldToConfirm.stopDuration) { [weak self] in self?.stopShell() }
                    button.accessibilityConfirmation = { [weak self] in self?.confirmStop() ?? false }
                    button.accessibilityCustomActions = [UIAccessibilityCustomAction(name: String(localized: .Shells.shellStop)) { [weak self] _ in
                        self?.confirmStop() ?? false
                    }]
                    return button
                })
                boxes.append(.text(stopExplanation, FlowRow.meta, PaperPalette.inkSoft, width: width))
            }
            if !boxes.isEmpty {
                let box = MenuBox.column(boxes, gap: 6)
                let area = box.make()
                area.frame.size = box.size
                view.addSubview(area)
                stopArea = area
            }
            if following { needsTail = true }
        }
        if let stopArea { endingHeight += stopArea.bounds.height + 16 }
    }

    func stopShell() {
        let row = currentRow
        guard stopControls(for: row).showsHold else { return }
        stop.start(row)
        refresh()
    }

    func confirmStop() -> Bool {
        guard stopControls(for: currentRow).showsHold, presentedViewController == nil else { return false }
        let sheet = PaperConfirmationController(.init(title: String(localized: .Shells.shellStopQuestion), message: stopExplanation,
                                                       confirmTitle: String(localized: .Shells.shellStop))) { [weak self] in self?.stopShell() }
        sheet.present(from: self)
        return true
    }

    private func updateHeader(_ input: FrameInput, width: CGFloat) {
        let next = HeaderInput(title: ShellsWording.title(input.row), command: ShellsWording.commandLine(input.row), width: width)
        if headerInput != next {
            self.header?.removeFromSuperview()
            let box = heading(next)
            let header = box.make()
            header.frame.size = box.size
            view.addSubview(header)
            self.header = header
            headerInput = next
            headingHeight = 12 + box.size.height + 14
        }
        // Lay the mark out again too: the width or the text size may differ.
        shownMark = nil
    }

    private func updateHeaderMark() {
        guard let header, let width = headerInput?.width else { return }
        let next = ShellsWording.mark(frameInput.row, now: now)
        guard shownMark != next else { return }
        shownMark = next
        headerMark?.removeFromSuperview()
        let mark = ShellStateMark.box(next, tint: tint, width: width - 57)
        let state = mark.make()
        state.frame = CGRect(x: width - mark.size.width, y: (44 - mark.size.height) / 2,
                             width: mark.size.width, height: mark.size.height)
        var elements = header.subviews
        elements.insert(state, at: 1)
        header.addSubview(state)
        header.accessibilityElements = elements
        headerMark = state
    }

    private func heading(_ input: HeaderInput) -> MenuBox {
        let close = MenuBox(size: CGSize(width: 44, height: 44)) { [weak self] in
            var configuration = UIButton.Configuration.glass()
            configuration.cornerStyle = .capsule
            configuration.baseForegroundColor = PaperPalette.ink
            configuration.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(
                pointSize: 16, weight: .semibold, scale: .medium))
            let button = UIButton(configuration: configuration)
            button.accessibilityLabel = String(localized: .Shells.pkgClose)
            button.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
            return button
        }
        let width = input.width
        let upper = MenuBox.positioned([(close, CGPoint(x: 5, y: 0))], width: width, height: 48)
        return .column([upper,
            .text(input.title, PaperText.font(22, design: .serif), PaperPalette.ink, width: width, lines: 3),
            selectableText(input.command, font: PaperText.font(13, design: .monospaced),
                           color: PaperPalette.inkSoft, width: width, lines: 3),
            .text("\(who) · \(place)", FlowRow.meta, PaperPalette.inkFaint, width: width, lines: 1)], gap: 8)
    }

    private func lines(_ input: FrameInput, width: CGFloat) -> [MenuBox] {
        let shown = input.output
        func quiet(_ text: String) -> MenuBox { .text(text, FlowRow.meta, PaperPalette.inkFaint, width: width) }
        var lines: [MenuBox] = []
        switch shown.olderOutput {
        case .none: break
        case .notSent: lines.append(quiet(String(localized: .Shells.shellEarlierOutput)).inset(bottom: 8))
        case .dropped: lines.append(quiet(String(localized: .Shells.shellOutputDropped)).inset(bottom: 8))
        }
        if shown.lines.isEmpty {
            if input.liveUnavailable { lines.append(quiet(String(localized: .Shells.shellOutputNotLive))) }
            else if shown.hasStarted || input.row.hasEnded { lines.append(quiet(String(localized: .Shells.shellsNothingPrinted))) }
            else { lines.append(quiet(String(localized: .Shells.shellsNoOutputYet))) }
        }
        let mono = PaperText.font(12.5, design: .monospaced)
        let cellWidth = ("0" as NSString).size(withAttributes: [.font: mono]).width
        let scale = max(1, traitCollection.displayScale)
        let lineHeight = (mono.lineHeight * scale).rounded(.up) / scale
        measuredLines.prepare(for: .init(width: width, font: mono, scale: scale), firstLine: shown.lines.first?.id)
        var run: [(line: TextRunKey.Line, size: CGSize)] = []
        func flushRun() {
            guard !run.isEmpty else { return }
            lines.append(selectableRun(run, font: mono, width: width))
            run.removeAll(keepingCapacity: true)
        }
        for line in shown.lines {
            if line.withheld {
                flushRun()
                let label = String(localized: .Shells.textWithheld)
                lines.append(MenuBox.line([.icon("eye.slash", size: 12, weight: .medium), quiet(label)], gap: 6.33)
                    .combined(label).inset(x: 1.33, top: 3, bottom: 3))
            } else {
                let text = line.text.isEmpty ? " " : line.text
                let identity = TextRunKey.Line(id: line.id, text: text)
                // The printable ASCII glyphs all occupy one cell. Measure
                // other characters, tabs, and wrapped output as shaped text.
                let natural = cellWidth * CGFloat(text.utf8.count)
                if natural <= width, text.utf8.allSatisfy({ (32...126).contains($0) }) {
                    run.append((identity, CGSize(width: PaperText.drawingWidth(natural, scale: scale), height: lineHeight)))
                    if run.count == 16 { flushRun() }
                    continue
                }
                let box = measuredLines.box(for: line.id, text: text) {
                    MenuBox.text(text, mono, PaperPalette.ink, width: width)
                }
                if box.size.height <= ceil(mono.lineHeight) {
                    run.append((identity, box.size))
                    if run.count == 16 { flushRun() }
                } else {
                    flushRun()
                    lines.append(selectableText(text, font: mono, color: PaperPalette.ink, width: width, measured: box)
                        .retainingView(for: TextRunKey(lines: [identity], width: width)))
                }
            }
        }
        flushRun()
        if input.row.hasEnded { lines.append(ending(input.row, width: width).inset(top: 12)) }
        return lines
    }

    func selectableText(_ text: String, font: UIFont, color: UIColor, width: CGFloat,
                        lines: Int = 0, measured: MenuBox? = nil) -> MenuBox {
        let box = measured ?? MenuBox.text(text, font, color, width: width, lines: lines)
        return MenuBox(size: box.size) {
            let container = ShellSelectionSurface(lines: lines) {
                NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
            }
            container.accessibilityLabel = text
            container.accessibilityTraits = .staticText
            container.isAccessibilityElement = true
            container.addLabel(box.make(), frame: CGRect(origin: .zero, size: box.size))
            return container
        }
    }

    /// Bound each native selection surface while keeping every line in the reading order.
    private func selectableRun(_ lines: [(line: TextRunKey.Line, size: CGSize)], font: UIFont, width: CGFloat) -> MenuBox {
        let pitch = lines[0].size.height
        let size = CGSize(width: width, height: pitch * CGFloat(lines.count) + CGFloat(lines.count - 1))
        return MenuBox(size: size) {
            let container = ShellSelectionSurface {
                let paragraph = NSMutableParagraphStyle()
                paragraph.minimumLineHeight = pitch
                paragraph.maximumLineHeight = pitch
                paragraph.paragraphSpacing = 1
                return NSAttributedString(string: lines.map(\.line.text).joined(separator: "\n"),
                    attributes: [.font: font, .foregroundColor: PaperPalette.ink, .paragraphStyle: paragraph])
            }
            let paint = ShellPaintedLines(lines.map { $0.line.text }, font: font, pitch: pitch + 1)
            container.addLabel(paint, frame: CGRect(origin: .zero, size: size))
            container.makeLineElements = { [weak container] in
                guard let container else { return [] }
                return lines.enumerated().map { index, line in
                    let frame = CGRect(origin: CGPoint(x: 0, y: CGFloat(index) * (pitch + 1)), size: line.size)
                    let element = UIAccessibilityElement(accessibilityContainer: container)
                    element.isAccessibilityElement = true
                    element.accessibilityLabel = line.line.text
                    element.accessibilityTraits = .staticText
                    element.accessibilityFrameInContainerSpace = frame
                    return element
                }
            }
            return container
        }.retainingView(for: TextRunKey(lines: lines.map(\.line), width: width))
    }

    func ending(_ row: ShellRow, width: CGFloat) -> MenuBox {
        let tone = ShellsWording.endTone(row)
        let tint = tone == .failed ? PaperPalette.brick : tone == .succeeded ? PaperPalette.moss : PaperPalette.inkFaint
        return .line([.dot(7, color: tint),
            .text(ShellsWording.ending(row), PaperText.font(13, weight: .semibold, design: .rounded),
                  PaperPalette.inkSoft, width: width - 13)], gap: 6)
    }

    func pty(_ screen: ShellScreen) -> MenuBox {
        let font = PaperText.font(12.5, design: .monospaced)
        let rows = (0..<max(screen.rows, screen.lines.count)).map { index in
            let original = screen.lines.indices.contains(index) ? screen.lines[index] : ""
            let padded = original + String(repeating: " ", count: max(0, screen.cols - original.count))
            let width = PaperText.drawingWidth((padded as NSString).size(withAttributes: [.font: font]).width)
            return MenuBox(size: CGSize(width: width, height: PaperText.lineHeight(font))) {
                let label = UILabel()
                label.font = font
                label.textColor = PaperPalette.ink
                let line = NSMutableAttributedString(string: padded, attributes: [.font: font, .foregroundColor: PaperPalette.ink])
                if let cursor = screen.cursor, cursor.row == index, cursor.col >= 0, cursor.col < padded.count {
                    let start = padded.index(padded.startIndex, offsetBy: cursor.col)
                    line.addAttributes([.foregroundColor: PaperPalette.paper, .backgroundColor: PaperPalette.ink],
                                       range: NSRange(start..<padded.index(after: start), in: padded))
                }
                label.attributedText = line
                return label
            }
        }
        return .column(rows, gap: 1).combined(screen.lines.joined(separator: "\n"), traits: [])
    }
}

/// Keeps each log line's measured box while its text, the page width and the
/// text size stay the same, so new output measures only the lines it changed.
@MainActor
private struct ShellLineMeasurements {
    struct Metrics: Equatable {
        let width: CGFloat
        let font: UIFont
        let scale: CGFloat
    }

    /// The page holds 2 MiB of output, and at the standard text size on a phone
    /// a plain line needs measuring only past about 45 characters. So a full
    /// log of such lines fits.
    private static let limit = 50_000

    private var metrics: Metrics?
    private var held: [Int: (text: String, box: MenuBox)] = [:]
    /// No held line has a lower id. Ids only grow, in the order of the log.
    private var oldest = 0

    /// Forgets everything when the metrics change, and otherwise only the lines
    /// the log has dropped from its start.
    mutating func prepare(for metrics: Metrics, firstLine: Int?) {
        if self.metrics != metrics {
            self.metrics = metrics
            held.removeAll()
        }
        guard let firstLine else { return }
        while oldest < firstLine {
            held[oldest] = nil
            oldest += 1
        }
    }

    mutating func box(for id: Int, text: String, measure: () -> MenuBox) -> MenuBox {
        if let line = held[id], line.text == text { return line.box }
        let box = measure()
        if held[id] == nil, held.count >= Self.limit {
            // Keep the newest lines. Letting an older line push out a newer one
            // would leave nothing to reuse when the next redraw starts again
            // from the top.
            while held[oldest] == nil { oldest += 1 }
            guard id > oldest else { return box }
            held[oldest] = nil
        }
        held[id] = (text, box)
        return box
    }
}

/// The log is already measured line by line. Draw each group on one canvas
/// instead of adding another set of live label layers to the scroll view.
private final class ShellPaintedLines: UIView {
    private let lines: [String]
    private let font: UIFont
    private let pitch: CGFloat

    init(_ lines: [String], font: UIFont, pitch: CGFloat) {
        self.lines = lines
        self.font = font
        self.pitch = pitch
        super.init(frame: .zero)
        isOpaque = false
        isUserInteractionEnabled = false
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.setNeedsDisplay() }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: PaperPalette.ink]
        for (index, line) in lines.enumerated() {
            let top = CGFloat(index) * pitch
            guard top < rect.maxY, top + pitch > rect.minY else { continue }
            (line as NSString).draw(at: CGPoint(x: 0, y: top), withAttributes: attributes)
        }
    }
}

/// Reading is cheap and selection still uses UIKit. Install the native text
/// interaction on the first touch, before UIKit chooses the gesture's target.
private final class ShellSelectionSurface: UIView {
    private let lineLimit: Int
    private let makeText: () -> NSAttributedString
    private var selectionView: UITextView?
    var makeLineElements: (() -> [UIAccessibilityElement])?

    override var accessibilityElements: [Any]? {
        get {
            // Draw the log immediately and build accessibility elements for
            // its lines only when the accessibility system asks.
            if let makeLineElements {
                self.makeLineElements = nil
                super.accessibilityElements = makeLineElements()
            }
            return super.accessibilityElements
        }
        set { super.accessibilityElements = newValue }
    }

    init(lines: Int = 0, makeText: @escaping () -> NSAttributedString) {
        lineLimit = lines
        self.makeText = makeText
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    func addLabel(_ view: UIView, frame: CGRect) {
        view.frame = frame
        view.isAccessibilityElement = false
        addSubview(view)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let original = super.hitTest(point, with: event) else { return nil }
        guard selectionView == nil, event?.type == .touches else { return original }
        let text = UITextView(usingTextLayoutManager: false)
        text.frame = bounds
        text.backgroundColor = .clear
        text.textContainerInset = .zero
        text.textContainer.lineFragmentPadding = 0
        text.textContainer.maximumNumberOfLines = lineLimit
        text.textContainer.lineBreakMode = lineLimit == 0 ? .byWordWrapping : .byTruncatingTail
        text.isScrollEnabled = false
        text.isEditable = false
        text.isAccessibilityElement = false
        text.attributedText = makeText()
        subviews.forEach { $0.isHidden = true }
        addSubview(text)
        selectionView = text
        return super.hitTest(point, with: event)
    }
}
