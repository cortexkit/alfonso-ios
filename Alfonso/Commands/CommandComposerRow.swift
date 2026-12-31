import UIKit

/// What the message bar holds while a command is picked: the command as a
/// chip, with a × to take it out, and the Run control in place of Send.
///
/// Run reads "Run" and the command's title. How it confirms follows the
/// command's effects (`CommandConfirmation`): a tap, or the hold
/// the bar's Stop uses (`HoldToConfirm`), filling the control from its leading
/// edge while the finger stays down. A read command has no Run: its preview is
/// the answer.
@MainActor
final class CommandComposerRow: UIView {
    /// Taps or completed holds on Run. `held` is true only when the hold
    /// finished.
    var onRun: ((_ held: Bool, _ snapshot: CommandPalette.RunSnapshot) -> Void)?
    var onRemove: (() -> Void)?
    /// A quick tap on a Run that needs the hold.
    var onHoldHint: (() -> Void)?

    private let chip = UIView()
    private let chipSlash = UILabel()
    private let chipTitle = UILabel()
    private let removeButton = UIButton(type: .system)
    private let runButton = UIButton(type: .custom)
    private let holdFill = CALayer()
    private lazy var holdRecognizer: ComposerStopHoldRecognizer = {
        let gesture = ComposerStopHoldRecognizer(target: self, action: #selector(holdChanged))
        gesture.minimumPressDuration = HoldToConfirm.duration
        gesture.allowableMovement = HoldToConfirm.allowedMovement
        gesture.onPressingChanged = { [weak self] pressing in
            if pressing { self?.beginHold() } else { self?.resetHold() }
        }
        return gesture
    }()

    private(set) var confirmation: CommandConfirmation = .previewOnly
    private(set) var runEnabled = false
    private var holding = false
    private var runSnapshot: CommandPalette.RunSnapshot?
    private var heldSnapshot: CommandPalette.RunSnapshot?
    private var titleToRemove: NSLayoutConstraint?
    private var slashToRemove: NSLayoutConstraint?
    private var runGap: NSLayoutConstraint?

    /// Whether the chip shows the command's title. Where the bar is too
    /// narrow for the chip's title and Run's together, as when the bar rests
    /// beside the agent's face, the chip keeps only its slash and ×: Run
    /// already names the command.
    private(set) var chipShowsTitle = true

    private func fitChip() {
        guard bounds.width > 0 else { return }
        let titleWidth = ceil(chipTitle.intrinsicContentSize.width)
        let chipWidth = 10 + ceil(chipSlash.intrinsicContentSize.width) + 4 + titleWidth + 2 + 26 + 2
        let runWidth = runButton.isHidden ? 0 : ceil(runButton.intrinsicContentSize.width) + 8
        let showsTitle = chipWidth + runWidth <= bounds.width
        guard showsTitle != chipShowsTitle else { return }
        chipShowsTitle = showsTitle
        chipTitle.isHidden = !showsTitle
        titleToRemove?.isActive = showsTitle
        slashToRemove?.isActive = !showsTitle
        setNeedsLayout()
    }

    static let controlHeight = ComposerMetrics.controlWidth
    static let font = UIFont.systemFont(ofSize: 14, weight: .semibold)

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "command-composer-row"

        chip.backgroundColor = AgentPagePalette.UIColors.bubble
        chip.layer.cornerRadius = Self.controlHeight / 2
        chip.layer.cornerCurve = .continuous
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.isAccessibilityElement = true
        chip.accessibilityTraits = .staticText
        addSubview(chip)

        chipSlash.text = "/"
        chipSlash.font = .monospacedSystemFont(ofSize: 14, weight: .semibold)
        chipSlash.textColor = AgentPagePalette.UIColors.inkFaint
        chipTitle.font = Self.font
        chipTitle.textColor = AgentPagePalette.UIColors.ink
        chipTitle.lineBreakMode = .byTruncatingTail
        chipTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for label in [chipSlash, chipTitle] {
            label.translatesAutoresizingMaskIntoConstraints = false
            chip.addSubview(label)
        }
        chipSlash.setContentHuggingPriority(.required, for: .horizontal)
        chipSlash.setContentCompressionResistancePriority(.required, for: .horizontal)

        var remove = UIButton.Configuration.plain()
        remove.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(
            pointSize: 11, weight: .bold))
        remove.baseForegroundColor = AgentPagePalette.UIColors.inkSoft
        remove.contentInsets = .zero
        removeButton.configuration = remove
        removeButton.accessibilityLabel = String(localized: .Commands.commandRemove)
        removeButton.accessibilityIdentifier = "command-remove"
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        removeButton.addTarget(self, action: #selector(removeTapped), for: .touchUpInside)
        chip.addSubview(removeButton)

        var run = UIButton.Configuration.plain()
        run.baseForegroundColor = AgentPagePalette.UIColors.paper
        run.background.backgroundColor = AgentPagePalette.UIColors.ink
        run.background.cornerRadius = ComposerMetrics.sendControlCornerRadius
        run.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
        run.titleLineBreakMode = .byTruncatingTail
        let runFont = UIFont.systemFont(ofSize: 14, weight: .semibold)
        run.imagePadding = 6
        run.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: runFont)
        run.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = runFont
            return attributes
        }
        runButton.configuration = run
        // The configuration would dim a disabled Run by itself; the row sets
        // the alpha it wants instead.
        // A Run that can't be pressed now reads quietly, ink-faint on the
        // bubble colour, rather than as a dimmed ink control whose words get
        // lost in its own fill.
        runButton.configurationUpdateHandler = { button in
            let quiet = !button.isEnabled
            button.configuration?.baseForegroundColor = quiet
                ? AgentPagePalette.UIColors.inkFaint : AgentPagePalette.UIColors.paper
            button.configuration?.background.backgroundColor = quiet
                ? AgentPagePalette.UIColors.bubble : AgentPagePalette.UIColors.ink
        }
        runButton.layer.cornerRadius = ComposerMetrics.sendControlCornerRadius
        runButton.layer.cornerCurve = .continuous
        runButton.clipsToBounds = true
        runButton.accessibilityIdentifier = "command-run"
        runButton.translatesAutoresizingMaskIntoConstraints = false
        runButton.addTarget(self, action: #selector(runTapped), for: .touchUpInside)
        runButton.addGestureRecognizer(holdRecognizer)
        runButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        holdFill.backgroundColor = AgentPagePalette.UIColors.paper.withAlphaComponent(0.3).cgColor
        holdFill.anchorPoint = CGPoint(x: 0, y: 0.5)
        runButton.layer.addSublayer(holdFill)
        addSubview(runButton)

        let titleToRemove = removeButton.leadingAnchor.constraint(equalTo: chipTitle.trailingAnchor, constant: 2)
        self.titleToRemove = titleToRemove
        slashToRemove = removeButton.leadingAnchor.constraint(equalTo: chipSlash.trailingAnchor, constant: 2)
        // Run keeps its distance from the chip only while it shows: a hidden
        // control still takes part in layout and would squeeze the chip.
        let runGap = runButton.leadingAnchor.constraint(greaterThanOrEqualTo: chip.trailingAnchor, constant: 8)
        self.runGap = runGap
        NSLayoutConstraint.activate([
            chip.leadingAnchor.constraint(equalTo: leadingAnchor),
            chip.centerYAnchor.constraint(equalTo: centerYAnchor),
            chip.heightAnchor.constraint(equalToConstant: Self.controlHeight),
            chipSlash.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 10),
            chipSlash.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            chipTitle.leadingAnchor.constraint(equalTo: chipSlash.trailingAnchor, constant: 4),
            chipTitle.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            titleToRemove,
            removeButton.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -2),
            removeButton.widthAnchor.constraint(equalToConstant: 26),
            removeButton.heightAnchor.constraint(equalTo: chip.heightAnchor),
            removeButton.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            runButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            runButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            runButton.heightAnchor.constraint(equalToConstant: Self.controlHeight),
            runGap,
            chip.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Shows `command` with Run for its confirmation. `runEnabled` is false
    /// while its preview says it can't run or a run is out; `running` words
    /// Run for a run that's out.
    func configure(command: UserCommand, snapshot: CommandPalette.RunSnapshot?, running: Bool, hidesRun: Bool = false) {
        if runSnapshot != snapshot {
            holdRecognizer.isEnabled = false
            resetHold()
        }
        runSnapshot = snapshot
        confirmation = command.confirmation
        let showsRun = confirmation.offersRun && !hidesRun
        runEnabled = snapshot != nil && showsRun && !running
        chipTitle.text = command.title
        chip.accessibilityLabel = String(localized: .Commands.commandChosen(title: command.title))
        chip.accessibilityHint = command.summary
        removeButton.isEnabled = !running
        runButton.isHidden = !showsRun
        runGap?.isActive = showsRun
        let title = String(localized: .Commands.commandRun(title: command.title))
        let symbol = confirmation.needsBiometric && !running ? DeviceOwnerCheck.current().symbol : nil
        let spoken = VerificationWords.accessibilityLabel(for: title, symbol: symbol)
        runButton.configuration?.title = running ? String(localized: .Commands.commandRunning) : title
        runButton.configuration?.image = symbol.flatMap { UIImage(systemName: $0) }
        // While its run is out, Run stays drawn in ink and reads "Running…";
        // taps and holds do nothing then, since `runEnabled` is false.
        runButton.isEnabled = self.runEnabled || running
        runButton.setNeedsUpdateConfiguration()
        runButton.accessibilityLabel = spoken
        runButton.accessibilityHint = confirmation.needsHold ? String(localized: .Commands.commandHoldHint) : nil
        runButton.accessibilityCustomActions = confirmation.needsHold && self.runEnabled
            ? [UIAccessibilityCustomAction(name: spoken, target: self, selector: #selector(accessibleRun))]
            : nil
        holdRecognizer.isEnabled = confirmation.needsHold && self.runEnabled
        if !self.runEnabled { resetHold() }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fitChip()
        if !holding, holdFill.animation(forKey: "hold") == nil {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            holdFill.bounds = CGRect(x: 0, y: 0, width: holdFill.bounds.width, height: runButton.bounds.height)
            holdFill.position = CGPoint(x: 0, y: runButton.bounds.midY)
            CATransaction.commit()
        }
    }

    // MARK: Run

    @objc private func runTapped() {
        // A tap runs only a command that confirms by tap or by the owner
        // check alone; a held command runs from its hold.
        guard runEnabled else { return }
        guard !confirmation.needsHold else {
            onHoldHint?()
            return
        }
        if let runSnapshot { onRun?(false, runSnapshot) }
    }

    @objc private func removeTapped() { onRemove?() }

    @objc private func accessibleRun() -> Bool {
        guard runEnabled, let runSnapshot else { return false }
        onRun?(true, runSnapshot)
        return true
    }

    private let holdRamp = Haptics.HoldRamp(duration: HoldToConfirm.duration)

    private func beginHold() {
        guard runEnabled, confirmation.needsHold, let runSnapshot else { return }
        holding = true
        heldSnapshot = runSnapshot
        holdRamp.begin()
        let fill = CABasicAnimation(keyPath: "bounds.size.width")
        fill.preferredFrameRateRange = AppFrameRate.standard
        fill.fromValue = 0
        fill.toValue = runButton.bounds.width
        fill.duration = HoldToConfirm.duration
        fill.timingFunction = CAMediaTimingFunction(name: .linear)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holdFill.position = CGPoint(x: 0, y: runButton.bounds.midY)
        holdFill.bounds = CGRect(x: 0, y: 0, width: runButton.bounds.width, height: runButton.bounds.height)
        CATransaction.commit()
        holdFill.add(fill, forKey: "hold")
    }

    private func resetHold() {
        holdRamp.cancel()
        holding = false
        heldSnapshot = nil
        holdFill.removeAnimation(forKey: "hold")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holdFill.bounds = CGRect(x: 0, y: 0, width: 0, height: runButton.bounds.height)
        CATransaction.commit()
    }

    @objc private func holdChanged(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard holding, let heldSnapshot, heldSnapshot == runSnapshot else { return }
            holdRamp.complete()
            resetHold()
            onRun?(true, heldSnapshot)
        case .ended, .cancelled, .failed:
            resetHold()
        default: break
        }
    }

    /// Snapshots read model layers, not a running animation: freezes the
    /// hold's fill at `progress` for render tests.
    func setHoldProgressForTesting(_ progress: CGFloat) {
        layoutIfNeeded()
        holding = true
        holdFill.removeAnimation(forKey: "hold")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holdFill.position = CGPoint(x: 0, y: runButton.bounds.midY)
        holdFill.bounds = CGRect(
            x: 0, y: 0, width: runButton.bounds.width * min(1, max(0, progress)), height: runButton.bounds.height)
        CATransaction.commit()
    }

    var runTitleForTesting: String? { runButton.isHidden ? nil : runButton.configuration?.title }
}
