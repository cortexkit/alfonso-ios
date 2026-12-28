import SignedKit
import UIKit

/// What the creature panel shows: the head's model, the chat's context and
/// the ways to attach something.
struct CreaturePanelContent {
    /// The head's model line and whether it opens the picker.
    var topRow: HeadModelPresentation.TopRow
    /// Whether a picked model waits for the next message.
    var pendingChange: Bool
    /// A change that a running turn doesn't follow yet, or couldn't. It takes the place of the line for `pendingChange`.
    var waiting: Waiting? = nil
    /// What fills the chat's context, from Magic Context. The panel shows it
    /// only for a breakdown Magic Context measured; otherwise the section is
    /// left out and the panel is shorter.
    var context: SessionContextReads.Breakdown
    /// The model catalog's names, by model id, as `display.model_names`
    /// answered them.
    var names: [String: ModelNameAnswer] = [:]
    /// A quiet line under the model, in place of the pending-change line: a
    /// model change on its way, a lost reply being checked, or why a change
    /// didn't go through.
    var note: String? = nil
    /// The tiles offered, in order.
    var tiles: [CreaturePanelTile] = CreaturePanelTile.allCases
    /// The quiet line under the model that tells it apart from a namesake
    /// or says it's billed by the token (`HeadModelPresentation.topCaption`).
    var modelCaption: HeadModelPresentation.TopCaption = .none
    /// Display only; the picker reads its selection from `topRow`.
    var defaultVariant: String? = nil
    var fallbackLine: String? = nil
    /// The New plan row's status, or nil to leave the row out.
    /// Separate from the model line and its pending-model note.
    var nextPlan: String? = nil
    /// Why the picker has no models to list, if the computer refused to list them.
    var refusedModels: RefusedModelList? = nil

    struct Waiting: Equatable {
        /// The model that still answers, which the model line names meanwhile.
        let running: HeadModelPick
        let row: ModelChoosing.Row
    }
}

/// One of the panel's ways to add something to the message.
enum CreaturePanelTile: CaseIterable, Equatable {
    case photo, camera, file, draw

    var title: String {
        switch self {
        case .photo: String(localized: .Composer.writingPhoto)
        case .camera: String(localized: .Composer.panelCamera)
        case .file: String(localized: .Composer.panelFile)
        case .draw: String(localized: .Composer.panelDraw)
        }
    }

    var symbol: String {
        switch self {
        case .photo: "photo.on.rectangle"
        case .camera: "camera"
        case .file: "doc"
        case .draw: "pencil.tip"
        }
    }
}

/// The panel's content, laid out in the card that opens from the creature:
/// the creature and the model line on top, the compact context below them,
/// then the tiles across the card's full width. The panel has no send
/// button: sending stays on the message bar, which returns when the panel
/// closes.
///
/// The creature slot is left empty here: the panel's presenter flies the
/// composer's own creature into it, so the same picture travels and grows
/// rather than two pictures cross-fading.
final class CreaturePanelView: UIView {
    /// The creature's side in the panel.
    static let creatureSide: CGFloat = 56
    /// Inset of the content from the card's edge.
    static let padding: CGFloat = 16
    /// Inset of the tiles from the card's sides and bottom: the message
    /// bar's own inset around its send button.
    static let cornerInset: CGFloat = ComposerMetrics.sendControlTrailingInset
    /// The card's corner radius: the bar's send-button radius plus the
    /// inset, so the tiles' corners, at the send button's radius, are
    /// concentric with the card's.
    static var cornerRadius: CGFloat { ComposerMetrics.sendControlCornerRadius + cornerInset }

    let creatureSlot = UIView()
    let modelButton = UIControl()
    let logoView = ProviderLogoView(side: 16)
    let modelLabel = UILabel()
    let chevron = UIImageView(image: UIImage(
        systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
    let pendingLabel = UILabel()
    /// Over the pending line while a change waits, and larger than it, so that a thumb finds it.
    let waitingButton = UIControl()
    let contextHeader = CompactContextHeaderView()
    /// The 44-point New plan row between the model and the context, shown
    /// only while a plan waits.
    let nextPlanRow = CreaturePanelPlanRow()
    private(set) var tileButtons: [CreaturePanelTile: UIControl] = [:]

    var onCreatureTap: (() -> Void)?
    var onOpenPicker: (() -> Void)?
    var onTile: ((CreaturePanelTile) -> Void)?
    var onNextPlan: (() -> Void)?
    /// A tap on the line of a change that waits.
    var onWaiting: (() -> Void)?
    /// VoiceOver's own way to take that change back.
    var onKeepModel: (() -> Void)?
    /// A tap on the context section; nil leaves the section a plain picture.
    var onContext: (() -> Void)? {
        get { contextHeader.onTap }
        set { contextHeader.onTap = newValue }
    }

    private(set) var content: CreaturePanelContent?

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "creature-panel"
        tintColor = AgentPagePalette.UIColors.ink
        buildTopRow()
        buildPendingLine()
        buildTiles()
        layoutContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func buildTopRow() {
        creatureSlot.translatesAutoresizingMaskIntoConstraints = false
        creatureSlot.accessibilityIdentifier = "creature-panel-creature"
        creatureSlot.isAccessibilityElement = true
        creatureSlot.accessibilityLabel = String(localized: .Composer.panelClose)
        creatureSlot.accessibilityTraits = .button
        creatureSlot.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(creatureTapped)))
        addSubview(creatureSlot)

        modelButton.translatesAutoresizingMaskIntoConstraints = false
        modelButton.accessibilityIdentifier = "creature-panel-model"
        modelButton.isAccessibilityElement = true
        modelButton.addTarget(self, action: #selector(modelTapped), for: .touchUpInside)
        addSubview(modelButton)

        modelLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        modelLabel.textColor = AgentPagePalette.UIColors.ink
        modelLabel.lineBreakMode = .byTruncatingTail
        modelLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        chevron.tintColor = AgentPagePalette.UIColors.inkSoft
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        logoView.tintColor = AgentPagePalette.UIColors.ink

        let line = UIStackView(arrangedSubviews: [logoView, modelLabel, chevron])
        line.axis = .horizontal
        line.alignment = .center
        line.spacing = 6
        line.setCustomSpacing(4, after: modelLabel)
        // One line at a fixed height, so a catalog name arriving later never
        // changes the row's height.
        modelLabel.heightAnchor.constraint(equalToConstant: ceil(modelLabel.font.lineHeight)).isActive = true

        captionLabel.font = .systemFont(ofSize: 12)
        captionLabel.textColor = AgentPagePalette.UIColors.inkSoft
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.accessibilityIdentifier = "creature-panel-model-caption"
        captionLabel.heightAnchor.constraint(equalToConstant: Self.captionHeight).isActive = true

        // The caption starts under the model's name, past the logo.
        captionRow.addArrangedSubview(captionSpacer)
        captionRow.addArrangedSubview(captionLabel)
        captionRow.axis = .horizontal
        captionRow.spacing = 6
        captionRow.isHidden = true

        fallbackLabel.font = .systemFont(ofSize: 12, weight: .medium)
        fallbackLabel.textColor = PaperPalette.warning
        fallbackLabel.numberOfLines = 0
        fallbackLabel.accessibilityIdentifier = "creature-panel-fallback"
        let lines = UIStackView(arrangedSubviews: [line, captionRow, fallbackLabel])
        lines.axis = .vertical
        lines.alignment = .leading
        lines.spacing = 1
        lines.isUserInteractionEnabled = false
        lines.translatesAutoresizingMaskIntoConstraints = false
        modelButton.addSubview(lines)
        NSLayoutConstraint.activate([
            // Made once the spacer and the logo share a parent.
            captionSpacer.widthAnchor.constraint(equalTo: logoView.widthAnchor),
            lines.leadingAnchor.constraint(equalTo: modelButton.leadingAnchor),
            lines.trailingAnchor.constraint(lessThanOrEqualTo: modelButton.trailingAnchor),
            lines.topAnchor.constraint(equalTo: modelButton.topAnchor, constant: 8),
            lines.bottomAnchor.constraint(equalTo: modelButton.bottomAnchor, constant: -8),
        ])
    }

    /// How far below the creature's top the model button starts: a lone
    /// model line sits level with the creature's middle.
    static let modelLineTop: CGFloat = 10

    /// The caption line's fixed height.
    static let captionHeight = ceil(UIFont.systemFont(ofSize: 12).lineHeight)
    let captionLabel = UILabel()
    let fallbackLabel = UILabel()
    private let captionRow = UIStackView()
    private let captionSpacer = UIView()

    private func buildPendingLine() {
        pendingLabel.text = HeadModelPresentation.pendingLine
        pendingLabel.font = .systemFont(ofSize: 12)
        pendingLabel.textColor = AgentPagePalette.UIColors.inkFaint
        // A refusal's sentence can run to a second line; it is never cut.
        pendingLabel.numberOfLines = 0
        pendingLabel.accessibilityIdentifier = "creature-panel-pending"
        pendingLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pendingLabel)
        waitingButton.translatesAutoresizingMaskIntoConstraints = false
        waitingButton.accessibilityIdentifier = "creature-panel-waiting"
        waitingButton.isAccessibilityElement = true
        waitingButton.accessibilityTraits = .button
        waitingButton.addAction(UIAction { [weak self] _ in self?.onWaiting?() }, for: .touchUpInside)
        addSubview(waitingButton)
    }

    private let tilesRow = UIStackView()

    private func buildTiles() {
        tilesRow.axis = .horizontal
        tilesRow.distribution = .fillEqually
        tilesRow.spacing = 8
        tilesRow.translatesAutoresizingMaskIntoConstraints = false
        for tile in CreaturePanelTile.allCases {
            let control = CreaturePanelTileControl(tile: tile)
            control.addAction(UIAction { [weak self] _ in self?.onTile?(tile) }, for: .touchUpInside)
            tileButtons[tile] = control
            tilesRow.addArrangedSubview(control)
        }
        addSubview(tilesRow)
    }

    /// The vertical chain below the top row, which depends on whether the
    /// pending note, plan and context are shown.
    private var flow: [NSLayoutConstraint] = []

    private func layoutContent() {
        contextHeader.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contextHeader)
        nextPlanRow.translatesAutoresizingMaskIntoConstraints = false
        nextPlanRow.isHidden = true
        nextPlanRow.addAction(UIAction { [weak self] _ in self?.onNextPlan?() }, for: .touchUpInside)
        addSubview(nextPlanRow)
        let padding = Self.padding
        let inset = Self.cornerInset
        NSLayoutConstraint.activate([
            creatureSlot.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            creatureSlot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            creatureSlot.widthAnchor.constraint(equalToConstant: Self.creatureSide),
            creatureSlot.heightAnchor.constraint(equalToConstant: Self.creatureSide),

            modelButton.leadingAnchor.constraint(equalTo: creatureSlot.trailingAnchor, constant: 8),
            modelButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
            // A fixed top rather than centred on the creature: a caption
            // line below the name never moves the name.
            modelButton.topAnchor.constraint(equalTo: creatureSlot.topAnchor, constant: Self.modelLineTop),

            pendingLabel.leadingAnchor.constraint(equalTo: modelButton.leadingAnchor),
            pendingLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -padding),
            // Under the creature, or under a model line that a caption made
            // taller than the creature's middle.
            pendingLabel.topAnchor.constraint(greaterThanOrEqualTo: creatureSlot.bottomAnchor, constant: -6),
            pendingLabel.topAnchor.constraint(greaterThanOrEqualTo: modelButton.bottomAnchor, constant: -6),
            {
                let snug = pendingLabel.topAnchor.constraint(equalTo: creatureSlot.bottomAnchor, constant: -6)
                snug.priority = .defaultLow
                return snug
            }(),

            waitingButton.leadingAnchor.constraint(equalTo: modelButton.leadingAnchor),
            waitingButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
            waitingButton.topAnchor.constraint(equalTo: pendingLabel.topAnchor, constant: -8),
            waitingButton.bottomAnchor.constraint(equalTo: pendingLabel.bottomAnchor, constant: 12),

            contextHeader.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
            contextHeader.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),

            nextPlanRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
            nextPlanRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
            nextPlanRow.heightAnchor.constraint(equalToConstant: CreaturePanelPlanRow.height),

            tilesRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            tilesRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            tilesRow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
            tilesRow.heightAnchor.constraint(equalToConstant: 58),
        ])
        setFlow(noteShown: false, planShown: false, contextShown: true)
    }

    private func setFlow(noteShown: Bool, planShown: Bool, contextShown: Bool) {
        NSLayoutConstraint.deactivate(flow)
        let modelBottom = fallbackLabel.isHidden ? creatureSlot.bottomAnchor : modelButton.bottomAnchor
        var above = noteShown ? pendingLabel.bottomAnchor : modelBottom
        flow = []
        if planShown {
            flow.append(nextPlanRow.topAnchor.constraint(equalTo: above, constant: 8))
            above = nextPlanRow.bottomAnchor
        }
        if contextShown {
            flow += [
                contextHeader.topAnchor.constraint(equalTo: above, constant: planShown ? 8 : 12),
                tilesRow.topAnchor.constraint(equalTo: contextHeader.bottomAnchor, constant: 16),
            ]
        } else {
            flow.append(tilesRow.topAnchor.constraint(equalTo: above, constant: planShown ? 8 : 14))
        }
        NSLayoutConstraint.activate(flow)
    }

    /// Shows `content`. A head that can't switch shows its model without the
    /// chevron, and its model line opens nothing.
    func configure(_ content: CreaturePanelContent) {
        self.content = content
        let pick: HeadModelPick?
        let switchable: Bool
        switch content.topRow {
        case let .switchable(current):
            pick = current
            switchable = true
        case let .readOnly(current):
            pick = current
            switchable = false
        }
        if let pick {
            // A model the usage history names without its provider has no
            // logo to show.
            let answering = content.waiting?.running ?? pick
            logoView.isHidden = answering.provider.isEmpty
            logoView.show(provider: answering.provider)
            modelLabel.text = HeadModelPresentation.modelLine(
                answering, answer: content.names[answering.modelID], defaultVariant: content.waiting == nil ? content.defaultVariant : nil)
        } else {
            logoView.isHidden = true
            modelLabel.text = nil
        }
        switch content.modelCaption {
        case .none:
            captionRow.isHidden = true
            captionLabel.text = nil
        case let .text(text):
            captionRow.isHidden = false
            captionLabel.text = text
        case .pending:
            // The room is kept while routing's list is read.
            captionRow.isHidden = false
            captionLabel.text = " "
        }
        chevron.isHidden = !switchable
        modelButton.isEnabled = switchable
        fallbackLabel.text = content.fallbackLine
        fallbackLabel.isHidden = content.fallbackLine == nil
        modelButton.accessibilityLabel = [modelLabel.text, captionLabel.text, content.fallbackLine]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
        modelButton.accessibilityTraits = switchable ? .button : .staticText
        modelButton.accessibilityHint = switchable ? String(localized: .Composer.panelOpensModels) : nil

        // While a change is on its way, its own line says so.
        let waiting = content.note == nil ? content.waiting?.row : nil
        let note = content.note ?? waiting.map { CauseText().string($0.text) }
            ?? (content.pendingChange ? HeadModelPresentation.pendingLine : nil)
        pendingLabel.text = note
        pendingLabel.textColor = waiting?.problem == true ? PaperPalette.warning : waiting == nil
            ? AgentPagePalette.UIColors.inkFaint : AgentPagePalette.UIColors.inkSoft
        pendingLabel.isAccessibilityElement = waiting == nil
        waitingButton.isHidden = waiting == nil
        waitingButton.accessibilityAttributedLabel = waiting.map { CauseText().attributed($0.text) }
        waitingButton.accessibilityCustomActions = waiting.map { row in
            [UIAccessibilityCustomAction(attributedName: CauseText().attributed(row.keep)) { [weak self] _ in
                self?.onKeepModel?()
                return true
            }]
        }
        pendingLabel.isHidden = note == nil

        var measured = false
        if case .managed = content.context { measured = true }
        contextHeader.isHidden = !measured
        if measured { contextHeader.configure(content.context) }
        nextPlanRow.isHidden = content.nextPlan == nil
        if let value = content.nextPlan { nextPlanRow.configure(value: value) }
        setFlow(noteShown: note != nil, planShown: content.nextPlan != nil, contextShown: measured)

        // A tile the chat can't use leaves the view entirely, not just the
        // screen: a hidden or zero-width control still reaches VoiceOver.
        let wanted = content.tiles.compactMap { tileButtons[$0] }
        if tilesRow.arrangedSubviews != wanted {
            tilesRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
            wanted.forEach { tilesRow.addArrangedSubview($0) }
        }
    }

    @objc private func creatureTapped() { onCreatureTap?() }

    @objc private func modelTapped() {
        guard modelButton.isEnabled else { return }
        onOpenPicker?()
    }

    /// The model line, as the reader sees it; for tests.
    var shownModelLine: String? { modelLabel.text }
    /// Whether the model line opens the picker; for tests.
    var opensPicker: Bool { modelButton.isEnabled && !chevron.isHidden }
}

/// One of the panel's tiles: an icon over its name, on a faint rounded
/// fill concentric with the card's corner.
final class CreaturePanelTileControl: UIControl {
    let tile: CreaturePanelTile

    init(tile: CreaturePanelTile) {
        self.tile = tile
        super.init(frame: .zero)
        accessibilityIdentifier = "creature-panel-tile-\(tile.title.lowercased())"
        isAccessibilityElement = true
        accessibilityLabel = tile.title
        accessibilityTraits = .button
        backgroundColor = AgentPagePalette.UIColors.ink.withAlphaComponent(0.06)
        cornerConfiguration = .uniformCorners(radius: .fixed(CreaturePanelView.cornerRadius - CreaturePanelView.cornerInset))
        clipsToBounds = true

        let icon = UIImageView(image: UIImage(
            systemName: tile.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)))
        icon.tintColor = AgentPagePalette.UIColors.ink
        icon.contentMode = .center
        let label = UILabel()
        label.text = tile.title
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = AgentPagePalette.UIColors.inkSoft
        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 5
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.55 : 1 }
    }
}

/// The creature panel's New plan row: a small clock, "New plan" and how many
/// changes wait on one 44-point line, and a chevron. It is its own button,
/// apart from the model line and the pending-model note, and opens the plan's
/// sheet.
final class CreaturePanelPlanRow: UIControl {
    static let height: CGFloat = 44

    private let valueLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "creature-panel-next-plan"
        isAccessibilityElement = true
        accessibilityLabel = NextPlanWords.rowTitle
        accessibilityTraits = .button

        let clock = UIImageView(image: UIImage(systemName: "clock", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 14, weight: .regular)))
        clock.tintColor = AgentPagePalette.UIColors.inkSoft
        clock.contentMode = .center
        let title = UILabel()
        title.text = NextPlanWords.rowTitle
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = AgentPagePalette.UIColors.ink
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        valueLabel.font = .systemFont(ofSize: 13)
        valueLabel.textColor = AgentPagePalette.UIColors.inkSoft
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.textAlignment = .right
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let chevron = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)))
        chevron.tintColor = AgentPagePalette.UIColors.inkFaint
        chevron.contentMode = .center
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let stack = UIStackView(arrangedSubviews: [clock, title, spacer, valueLabel, chevron])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            clock.widthAnchor.constraint(equalToConstant: 20),
            chevron.widthAnchor.constraint(equalToConstant: 12),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func configure(value: String) {
        valueLabel.text = value
        accessibilityValue = value
    }

    /// The value as the reader sees it; for tests.
    var shownValue: String? { valueLabel.text }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.55 : 1 }
    }
}
