import SignedKit
import UIKit

/// Asks which of the person's computers a Fonso moves to. Picking one sends nothing; only the button starts the move,
/// and the computer then asks the person to verify it's them.
@MainActor
final class ComputerMoveSheet: MenuScrollPage {
    private let model: ComputerMoveModel
    private let creature: UIImage?
    private let homeName: String
    private var picked: String?
    private var reading: Task<Void, Never>?
    private var readingBots: Task<Void, Never>?
    private var botTimeout: Task<Void, Never>?
    private var waitingForBots = false
    private var bots: BotLinksMoveNotice?
    private var fingerIsDown = false
    private var moveWasPressed = false
    private var closing = false
    private var measuredHeight: CGFloat = 380
    /// How the phone will verify the person, as the sign on the button.
    private let check: DeviceOwnerCheck

    init(model: ComputerMoveModel, creature: UIImage?, now: @escaping () -> Date = { .now }, check: DeviceOwnerCheck = .current()) {
        self.model = model
        self.creature = creature
        self.check = check
        homeName = model.homeName
        super.init(clock: MenuPageClock(now: now, sleep: { deadline in
            try await Task.sleep(for: .seconds(max(1, deadline.timeIntervalSince(now()))))
        }), cadence: .minuteBoundary)
        // A form in a regular width, where a sheet's own height doesn't count. The style has no effect once the presentation
        // controller has been asked for, and `PaperSheetStyle.apply` sets another one, so the sheet is set up here.
        modalPresentationStyle = .formSheet
        sheetPresentationController?.detents = [PaperSheetStyle.fittedDetent { [weak self] in self?.measuredHeight ?? 380 }]
        sheetPresentationController?.prefersGrabberVisible = true
        preferredContentSize = CGSize(width: Self.confirmationForm.width, height: measuredHeight)
    }

    required init?(coder: NSCoder) { nil }

    deinit { reading?.cancel(); readingBots?.cancel(); botTimeout?.cancel() }

    override var sides: CGFloat { 22 }
    override var topPadding: CGFloat { 30 }
    override var bottomPadding: CGFloat { 16 }
    override var scrollsUnderBottomSafeArea: Bool { false }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "computer-move-sheet"
        scroll.alwaysBounceVertical = false
        view.addGestureRecognizer(BotLinksTouch { [weak self] held in
            guard let self else { return }
            fingerIsDown = held
            if !held { Task { @MainActor [weak self] in self?.refresh() } }
        })
        model.forgetStartNotice()
        read()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // A dismissal asked for while the sheet was still opening is ignored.
        if closing { dismiss(animated: true) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { reading?.cancel(); readingBots?.cancel(); botTimeout?.cancel() }
    }

    private func read() {
        reading?.cancel()
        reading = Task { [model] in await model.readTargets() }
        readBots()
    }

    private func readBots() {
        readingBots?.cancel()
        botTimeout?.cancel()
        bots = nil
        waitingForBots = false
        guard !moveWasPressed, let source = model.botLinksSource, source.client.presenceSessionSerial() != nil else { return }
        waitingForBots = true
        readingBots = Task { [weak self, model] in
            let notice = await BotLinksMoveNotice.read(fonso: model.agentID, name: model.shownName,
                                                      computerName: source.name, on: source.client)
            guard !Task.isCancelled, let self else { return }
            botTimeout?.cancel()
            waitingForBots = false
            if !moveWasPressed { bots = notice }
            refresh()
        }
        botTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard let self else { return }
            waitingForBots = false
            refresh()
        }
    }

    override func refresh() {
        guard !fingerIsDown else { return }
        super.refresh()
        let height = scroll.contentSize.height
        guard height > 0, abs(height - measuredHeight) > 0.5 else { return }
        measuredHeight = height
        preferredContentSize.height = height
        sheetPresentationController?.invalidateDetents()
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        closeOnceMoving()
        let isStarting = model.isStarting
        if isModalInPresentation != isStarting { isModalInPresentation = isStarting }
        let body = PaperText.font(.subheadline, category: category)
        func words(_ text: String, _ color: UIColor = PaperPalette.inkSoft) -> MenuBox { .text(text, body, color, width: width) }

        var boxes = [title(width: width, category: category)]
        let tiles = model.tiles(now: now)
        let tile = pick(in: tiles)
        switch model.listing {
        case .reading:
            boxes.append(words(ComputerMoveWords.reading).inset(top: 16))
        case .failed(let code):
            boxes.append(words(code == "claim_unavailable" ? ComputerMoveWords.notConfirmed(model.shownName) : ComputerMoveWords.unread)
                .inset(top: 16))
            boxes.append(button(ComputerMoveWords.tryAgain, width: width, category: category) { [weak self] in self?.read() }.inset(top: 14))
        case .read where tiles.isEmpty:
            boxes.append(words(ComputerMoveWords.noneElse).inset(top: 16))
        case .read:
            let rows = tiles.enumerated().map { index, row in
                option(row, isPicked: row.member == tile?.member, isEnabled: row.canTake && !isStarting, isLast: index == tiles.count - 1,
                       width: width, category: category)
            }
            boxes.append(MenuBox.column(rows, gap: 0, width: width).card(.paper).inset(top: 14))
            if let tile {
                boxes.append(words(ComputerMoveWords.sentence(model.shownName, from: homeName, to: tile.name)).inset(top: 14))
                for warning in tile.warnings { boxes.append(words(warning, PaperPalette.warning).inset(top: 10)) }
                if let bots, let source = model.botLinksSource,
                   let notice = bots.sentence(to: .init(id: tile.member, name: tile.name), on: source.client) {
                    boxes.append(words(CauseText().string(notice), PaperPalette.warning).inset(top: 10))
                }
            }
            if let notice = model.startNotice { boxes.append(words(notice, PaperPalette.brick).inset(top: 10)) }
            if isStarting { boxes.append(words(VerificationWords.waiting).inset(top: 10)) }
            boxes.append(button(ComputerMoveWords.button(tile?.name), symbol: check.symbol, kind: .primary, width: width, category: category,
                                enabled: tile != nil && model.canChoose && !isStarting && !waitingForBots) { [weak self] in self?.start() }.inset(top: 20))
        }
        boxes.append(button(ComputerMoveWords.cancel, width: width, category: category, enabled: !isStarting) { [weak self] in
            self?.dismiss(animated: true)
        }.inset(top: 10))
        return boxes
    }

    /// The one the person picked while it can take the Fonso, else the one to start with.
    private func pick(in tiles: [ComputerMoveModel.Tile]) -> ComputerMoveModel.Tile? {
        if let tile = tiles.first(where: { $0.member == picked && $0.canTake }) { return tile }
        let first = model.firstPick(tiles)
        return tiles.first { $0.member == first }
    }

    private func start() {
        guard !closing, !waitingForBots, let tile = pick(in: model.tiles(now: now)) else { return }
        moveWasPressed = true
        readingBots?.cancel()
        picked = tile.member
        // The request is followed to its end by the model, whatever becomes of the sheet.
        Task { [model, weak self] in
            if await !model.start(to: tile), let self, let notice = model.startNotice, viewIfLoaded?.window != nil {
                UIAccessibility.post(notification: .announcement, argument: notice)
            }
        }
    }

    /// The page behind shows a move under way, also one that another device started meanwhile.
    private func closeOnceMoving() {
        guard !closing, model.isMoving else { return }
        closing = true
        // Closing changes the page behind, so it can't happen during a render. The app's own "Verify it's you" can still
        // stand over this sheet, and a dismissal would then take that one away and leave this one.
        Task { @MainActor [weak self] in
            while self?.presentedViewController != nil {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            self?.dismiss(animated: true)
        }
    }

    // MARK: Rows

    private func title(width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let line = ComputerMoveWords.line(ComputerMoveWords.title(ComputerMoveWords.nameMark), name: model.shownName)
        let box = MenuBox.text(line, PaperSheetStyle.titleFont(category), PaperPalette.ink, width: width,
                               side: InlineCreature.scaled(24, .title2, category)) { [creature] _ in creature }
        return MenuBox(size: box.size) {
            let view = box.make()
            view.accessibilityTraits.insert(.header)
            return view
        }
    }

    private func option(_ tile: ComputerMoveModel.Tile, isPicked: Bool, isEnabled: Bool, isLast: Bool, width: CGFloat,
                        category: UIContentSizeCategory) -> MenuBox {
        let edge: CGFloat = 16
        let mark = MenuBox.icon(isPicked ? "circle.inset.filled" : "circle", size: 20, color: isPicked ? PaperPalette.ink : PaperPalette.inkFaint)
        let x = edge + mark.size.width + 12
        let room = max(1, width - x - edge)
        let words = MenuBox.column([
            .text(tile.name, PaperText.font(.subheadline, category: category, weight: .semibold), PaperPalette.ink, width: room),
            .text(tile.line, PaperText.font(.caption1, category: category), PaperPalette.inkSoft, width: room),
        ], gap: 3, width: room)
        let height = max(44, max(words.size.height, mark.size.height) + 24)
        let content = MenuBox.positioned([(mark, CGPoint(x: edge, y: (height - mark.size.height) / 2)),
                                          (words, CGPoint(x: x, y: (height - words.size.height) / 2))], width: width, height: height)
        let hairline = 1 / max(1, traitCollection.displayScale)
        return MenuBox(size: content.size) { [weak self] in
            let view = content.make()
            view.frame = CGRect(origin: .zero, size: content.size)
            view.isUserInteractionEnabled = false
            view.alpha = tile.canTake ? 1 : 0.4
            let button = UIButton(type: .custom)
            button.addSubview(view)
            if !isLast {
                let line = UIView(frame: CGRect(x: edge, y: height - hairline, width: width - 2 * edge, height: hairline))
                line.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.55)
                button.addSubview(line)
            }
            button.accessibilityIdentifier = "computer-move-target-\(tile.member)"
            button.accessibilityLabel = "\(tile.name), \(tile.line)"
            button.accessibilityTraits = isPicked ? [.button, .selected] : .button
            button.isEnabled = isEnabled
            if !isEnabled { button.accessibilityTraits.insert(.notEnabled) }
            button.addAction(UIAction { _ in self?.choose(tile.member) }, for: .touchUpInside)
            return button
        }
    }

    private func choose(_ member: String) {
        guard !model.isStarting, picked != member else { return }
        Haptics.play(.selection)
        picked = member
        model.forgetStartNotice()
        refresh()
    }

    private func button(_ title: String, symbol: String? = nil, kind: PaperButton.Kind = .quiet, width: CGFloat,
                        category: UIContentSizeCategory, enabled: Bool = true, action: @escaping () -> Void) -> MenuBox {
        let style = PaperButton.Style(kind: kind)
        let height = max(44, PaperButton.height(for: title, width: width, category: category, style: style, symbol: symbol))
        return MenuBox(size: CGSize(width: width, height: height)) {
            let button = PaperButton(title, symbol: symbol, style: style, action: action)
            button.isEnabled = enabled
            return button
        }
    }
}
