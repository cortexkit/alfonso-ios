import UIKit

/// Opens the creature panel over a chat's message bar and closes it again.
///
/// The panel is a card standing in the bar's place: its bottom on the bar's
/// bottom, so it rides the keyboard exactly as the bar does, through the
/// page's keyboard layout guide, and nothing else moves it vertically. It
/// grows out of the joined bar as it opens, while the creature travels into
/// the card's top corner. On close the card lands on the message capsule
/// alone, and the same creature flies back to its own button.
///
/// A tap outside the card, or on the creature in it, closes it. The model
/// line opens the picker in the same card, which grows to hold the list.
@MainActor
final class CreaturePanelPresenter {
    enum State: Equatable { case closed, panel, picker }

    /// How far the open card stands from the page's sides: the bar's own
    /// margin while it is being written in.
    static let sideMargin: CGFloat = ComposerMetrics.editingSideMargin
    /// The open card's nearest approach to the top of the page.
    static let topClearance: CGFloat = 8
    /// The picker's preferred height, as a share of the page, before the
    /// keyboard or the list's own length takes room from it.
    static let pickerShare: CGFloat = 0.62
    static let duration: TimeInterval = 0.42
    /// The close takes as long as the open looks: the open's spring settles
    /// to the eye in about a quarter second.
    static let closeDuration: TimeInterval = 0.25

    private weak var page: UIView?
    private weak var composer: ScreenComposerContainer?

    let catcher = UIControl()
    let shell: UIVisualEffectView = {
        let effect = UIGlassEffect(style: .regular)
        let view = UIVisualEffectView(effect: effect)
        view.cornerConfiguration = .uniformCorners(radius: .fixed(CreaturePanelView.cornerRadius))
        view.clipsToBounds = true
        view.accessibilityIdentifier = "creature-panel-card"
        return view
    }()
    let panel = CreaturePanelView()
    let picker = HeadModelPickerView()
    /// The creature as it sits in the open card.
    let panelCreature = UIImageView()
    /// The creature while it travels between the bar and the card.
    private var flyingCreature: UIImageView?

    private(set) var state = State.closed
    private(set) var content: CreaturePanelContent
    private(set) var choices: [HeadModelChoice]

    var onTile: ((CreaturePanelTile) -> Void)?
    /// Opens the New plan sheet from the panel's New plan row.
    var onNextPlan: (() -> Void)?
    /// A tap on the line of a model change that waits.
    var onWaitingModel: (() -> Void)?
    /// VoiceOver's way to take that change back.
    var onKeepModel: (() -> Void)?
    /// Opens Details from the context section; the page leaves the
    /// section untappable when it has nowhere to open it.
    var onContext: (() -> Void)? {
        didSet { panel.onContext = onContext }
    }
    /// Called with each model the person picks. When set, the pick is the
    /// caller's to make: the panel keeps showing the model it was given
    /// until `update` brings the model the computer reports. When nil, as
    /// in the DEBUG mock, the panel shows the pick straight away.
    var onPick: ((HeadModelPick) -> Void)?
    /// Called as the panel starts to open, so its data can be read.
    var onOpened: (() -> Void)?
    /// Called as the picker starts to open, so the list can be read.
    var onPickerOpened: (() -> Void)?
    /// What the picker says while it has no models to list: reading them,
    /// or why it couldn't. Nil says there are none.
    var pickerPlaceholder: String? {
        didSet { picker.placeholder = pickerPlaceholder }
    }

    private var leading: NSLayoutConstraint?
    private var trailing: NSLayoutConstraint?
    private var collapsedHeight: NSLayoutConstraint?
    private var panelHeight: NSLayoutConstraint?
    private var pickerHeight: NSLayoutConstraint?
    /// The card's placement in the page, kept to be replaced as a whole.
    private var installed: [NSLayoutConstraint] = []

    init(page: UIView, composer: ScreenComposerContainer, content: CreaturePanelContent, choices: [HeadModelChoice]) {
        self.page = page
        self.composer = composer
        self.content = content
        self.choices = choices
        catcher.accessibilityIdentifier = "creature-panel-outside"
        catcher.isAccessibilityElement = false
        catcher.addAction(UIAction { [weak self] _ in self?.close(animated: true) }, for: .touchUpInside)
        panelCreature.contentMode = .scaleAspectFit
        Self.drawLikeTheCreatureButton(panelCreature)
        panelCreature.translatesAutoresizingMaskIntoConstraints = false
        panel.creatureSlot.addSubview(panelCreature)
        NSLayoutConstraint.activate([
            panelCreature.topAnchor.constraint(equalTo: panel.creatureSlot.topAnchor),
            panelCreature.bottomAnchor.constraint(equalTo: panel.creatureSlot.bottomAnchor),
            panelCreature.leadingAnchor.constraint(equalTo: panel.creatureSlot.leadingAnchor),
            panelCreature.trailingAnchor.constraint(equalTo: panel.creatureSlot.trailingAnchor),
        ])
        panel.onCreatureTap = { [weak self] in self?.close(animated: true) }
        panel.onOpenPicker = { [weak self] in self?.openPicker(animated: true) }
        panel.onTile = { [weak self] tile in self?.onTile?(tile) }
        panel.onNextPlan = { [weak self] in self?.onNextPlan?() }
        panel.onWaiting = { [weak self] in self?.onWaitingModel?() }
        panel.onKeepModel = { [weak self] in self?.onKeepModel?() }
        picker.onBack = { [weak self] in self?.closePicker(animated: true) }
        picker.onPick = { [weak self] pick, done in
            guard let self else { return }
            choose(pick)
            if done { closePicker(animated: true) }
        }
        panel.configure(content)
        picker.refused = content.refusedModels
    }

    /// Replaces what the panel shows, for a panel already open or not.
    func update(content: CreaturePanelContent, choices: [HeadModelChoice]) {
        self.content = content
        self.choices = choices
        panel.configure(content)
        if state == .panel { settleGrownPanel() }
        picker.refused = content.refusedModels
        if state == .picker {
            picker.configure(choices: choices, current: currentPick, names: content.names)
            fitPickerHeight()
            UIView.animate(withDuration: 0.25) {
                self.page?.layoutIfNeeded()
                // A list that arrived after the picker opened opens at the
                // current model too, once.
                self.showCurrentModel()
            }
        }
    }

    var currentPick: HeadModelPick? {
        if case let .switchable(pick) = content.topRow { return pick }
        return nil
    }

    /// An open card whose content changed height, such as a context section
    /// that arrived after the card opened, grows or shrinks with the opening's
    /// spring rather than in one frame. The card's bottom stays on the bar, so
    /// the creature's corner moves with its top; a creature still flying is
    /// sent to the corner's new place, so it never lands short and jumps.
    private func settleGrownPanel() {
        guard let page, panel.bounds.width > 0 else { return }
        let fitting = panel.systemLayoutSizeFitting(
            CGSize(width: panel.bounds.width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        guard abs(fitting.height - panel.bounds.height) > 0.5 else { return }
        UIView.animate(
            withDuration: Self.duration, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) { [self] in
            page.layoutIfNeeded()
            flyingCreature?.frame = panel.creatureSlot.convert(panel.creatureSlot.bounds, to: page)
        }
    }

    /// The panel's model line takes the pick when nobody else makes it (the
    /// DEBUG mock). Otherwise `onPick` sends it and the line waits for the
    /// computer's answer.
    private func choose(_ pick: HeadModelPick) {
        guard case .switchable = content.topRow else { return }
        if let onPick {
            onPick(pick)
            return
        }
        content.topRow = .switchable(pick)
        content.modelCaption = HeadModelPresentation.topCaption(for: pick, choices: choices, answers: content.names)
        panel.configure(content)
    }

    var isOpen: Bool { state != .closed }

    func toggle(animated: Bool) {
        state == .closed ? open(animated: animated) : close(animated: animated)
    }

    func replaceCreature(_ image: UIImage?) {
        panelCreature.image = image
        flyingCreature?.image = image
    }

    // MARK: - Opening and closing

    func open(animated: Bool) {
        guard state == .closed, let page, let composer else { return }
        let timing = ModelPickerTiming.begin("panel.presentation")
        defer { ModelPickerTiming.end("panel.presentation", since: timing) }
        page.layoutIfNeeded()
        let creatureFrame = composer.leadingControlFrame(in: page)
        let capsuleFrame = composer.capsuleFrame(in: page)
        install(in: page, composer: composer, from: creatureFrame, capsule: capsuleFrame)
        state = .panel
        onOpened?()
        Haptics.play(.light)
        let image = composer.creatureImage
        panelCreature.image = image
        // Laid out collapsed onto the bar first, so the card grows out of it.
        setCollapsed(true, leadingX: creatureFrame.minX, capsule: capsuleFrame)
        page.layoutIfNeeded()
        // The card's content keeps its open width and its bottom on the
        // bar's, so the creature's place in it is already final.
        let target = panel.creatureSlot.convert(panel.creatureSlot.bounds, to: page)
        composer.alpha = 0
        panel.alpha = 0
        let changes = { [self] in
            setCollapsed(false, leadingX: creatureFrame.minX, capsule: capsuleFrame)
            panel.alpha = 1
            page.layoutIfNeeded()
        }
        guard animated else {
            changes()
            return
        }
        panelCreature.isHidden = true
        let flying = fly(image, from: creatureFrame, in: page)
        UIView.animate(
            withDuration: Self.duration, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            changes()
            flying.frame = target
        } completion: { [weak self] _ in
            flying.removeFromSuperview()
            guard let self, flyingCreature === flying else { return }
            flyingCreature = nil
            panelCreature.isHidden = false
        }
    }

    func close(animated: Bool) {
        guard state != .closed, let page, let composer else { return }
        if picker.searchField.isFirstResponder { picker.searchField.resignFirstResponder() }
        state = .closed
        page.layoutIfNeeded()
        let source = panel.creatureSlot.convert(panel.creatureSlot.bounds, to: page)
        let creatureFrame = composer.leadingControlFrame(in: page)
        let capsuleFrame = composer.capsuleFrame(in: page)
        let finish = { [weak self] in
            // A panel opened again while this one was closing keeps its card.
            guard let self, state == .closed else { return }
            composer.alpha = 1
            catcher.removeFromSuperview()
            shell.removeFromSuperview()
            picker.removeFromSuperview()
            panel.alpha = 1
            picker.alpha = 1
        }
        guard animated else {
            finish()
            return
        }
        panelCreature.isHidden = true
        flyingCreature?.removeFromSuperview()
        let flying = fly(panelCreature.image, from: source, in: page)
        // The bar comes back as the card settles onto its capsule, drawing
        // no creature of its own until the travelling one has landed in it.
        composer.setLeadingControlArrival(1)
        UIView.animate(withDuration: Self.closeDuration * 0.6, delay: Self.closeDuration * 0.4, options: []) {
            composer.alpha = 1
        }
        // A spring can look settled while the card still covers the capsule.
        // Ease out over the same duration so removal tracks the landing.
        UIView.animate(
            withDuration: Self.closeDuration, delay: 0,
            options: [.beginFromCurrentState, .curveEaseOut]
        ) { [self] in
            setPickerShown(false)
            setCollapsed(true, leadingX: capsuleFrame.minX, capsule: capsuleFrame)
            panel.alpha = 0
            picker.alpha = 0
            flying.frame = creatureFrame
            page.layoutIfNeeded()
        } completion: { [weak self] _ in
            flying.removeFromSuperview()
            if self?.flyingCreature === flying { self?.flyingCreature = nil }
            self?.panelCreature.isHidden = false
            composer.setLeadingControlArrival(nil)
            finish()
        }
    }

    // MARK: - Picker

    var isPickerOpen: Bool { state == .picker }

    func openPicker(animated: Bool) {
        guard state == .panel, case .switchable = content.topRow, let page else { return }
        let timing = ModelPickerTiming.begin("model-line.tap")
        picker.beginOpening(at: timing)
        defer { ModelPickerTiming.end("picker.presentation", since: timing) }
        state = .picker
        picker.configure(choices: choices, current: currentPick, names: content.names)
        onPickerOpened?()
        picker.alpha = 0
        picker.removeFromSuperview()
        shell.contentView.addSubview(picker)
        picker.translatesAutoresizingMaskIntoConstraints = false
        let width = page.bounds.width - 2 * Self.sideMargin
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: shell.topAnchor),
            picker.bottomAnchor.constraint(equalTo: shell.bottomAnchor),
            picker.centerXAnchor.constraint(equalTo: shell.centerXAnchor),
            picker.widthAnchor.constraint(equalToConstant: width),
        ])
        fitPickerHeight()
        scrolledToCurrent = false
        let changes = { [self] in
            setPickerShown(true)
            page.layoutIfNeeded()
            showCurrentModel()
        }
        guard animated else { return changes() }
        UIView.animate(
            withDuration: Self.duration, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
    }

    /// Whether the picker has been scrolled to the current model since it
    /// opened, so a later update doesn't take the list from the reader.
    private var scrolledToCurrent = false

    /// Scrolls the picker, without animation, so the current model's row is
    /// in view near the top, once per opening and once its row exists.
    private func showCurrentModel() {
        guard !scrolledToCurrent, picker.currentIndex != nil else { return }
        scrolledToCurrent = true
        UIView.performWithoutAnimation { picker.scrollToCurrentModel() }
    }

    /// As tall as the list wants, up to a share of the page; the keyboard
    /// and the top of the page can take more from it. A list still being
    /// read leaves room for a few rows, so the card doesn't jump twice.
    private func fitPickerHeight() {
        guard let page else { return }
        picker.layoutIfNeeded()
        let list = choices.isEmpty ? 3 * 88 : picker.preferredListHeight
        pickerHeight?.constant = min(list + 110, page.bounds.height * Self.pickerShare)
    }

    func closePicker(animated: Bool) {
        guard state == .picker, let page else { return }
        state = .panel
        if picker.searchField.isFirstResponder { picker.searchField.resignFirstResponder() }
        let changes = { [self] in
            setPickerShown(false)
            page.layoutIfNeeded()
        }
        let done = { [weak self] (_: Bool) in
            guard let self, state == .panel else { return }
            picker.removeFromSuperview()
            picker.searchField.text = nil
        }
        guard animated else {
            changes()
            return done(true)
        }
        UIView.animate(
            withDuration: Self.duration, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction], animations: changes, completion: done)
    }

    // MARK: - Layout

    /// The message bar's creature button is round glass, so it shows the
    /// creature cut to a circle with nothing behind it. The creature in the
    /// card and the one travelling to it are cut the same way, at every size,
    /// so all three read as one object.
    static func drawLikeTheCreatureButton(_ view: UIImageView) {
        view.backgroundColor = .clear
        view.cornerConfiguration = .capsule()
        view.clipsToBounds = true
    }

    private func install(in page: UIView, composer: ScreenComposerContainer, from creature: CGRect, capsule: CGRect) {
        // A card opened again before the last one finished closing is still
        // in the page: its constraints are replaced, not added to.
        NSLayoutConstraint.deactivate(installed + [collapsedHeight, panelHeight, pickerHeight].compactMap(\.self))
        catcher.translatesAutoresizingMaskIntoConstraints = false
        page.insertSubview(catcher, aboveSubview: composer)
        shell.translatesAutoresizingMaskIntoConstraints = false
        page.insertSubview(shell, aboveSubview: catcher)
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.alpha = 1
        shell.contentView.addSubview(panel)

        let width = page.bounds.width - 2 * Self.sideMargin
        let leading = shell.leadingAnchor.constraint(equalTo: page.leadingAnchor)
        let trailing = page.trailingAnchor.constraint(equalTo: shell.trailingAnchor)
        let collapsedHeight = shell.heightAnchor.constraint(equalToConstant: capsule.height)
        let panelHeight = shell.topAnchor.constraint(equalTo: panel.topAnchor)
        panelHeight.priority = .init(999)
        let pickerHeight = shell.heightAnchor.constraint(equalToConstant: 0)
        pickerHeight.priority = .defaultHigh
        self.leading = leading
        self.trailing = trailing
        self.collapsedHeight = collapsedHeight
        self.panelHeight = panelHeight
        self.pickerHeight = pickerHeight
        installed = [
            catcher.topAnchor.constraint(equalTo: page.topAnchor),
            catcher.bottomAnchor.constraint(equalTo: page.bottomAnchor),
            catcher.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            catcher.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            leading, trailing,
            // The bar's capsule bottom: the card stands where the bar does,
            // on the keyboard layout guide through the bar.
            shell.bottomAnchor.constraint(equalTo: composer.bottomAnchor, constant: -ComposerMetrics.bottomGap),
            shell.topAnchor.constraint(
                greaterThanOrEqualTo: page.safeAreaLayoutGuide.topAnchor, constant: Self.topClearance),
            panel.bottomAnchor.constraint(equalTo: shell.bottomAnchor),
            panel.centerXAnchor.constraint(equalTo: shell.centerXAnchor),
            panel.widthAnchor.constraint(equalToConstant: width),
        ]
        NSLayoutConstraint.activate(installed)
    }

    /// Collapsed, the card has the capsule's trailing edge and height, and
    /// starts at `leadingX`: the creature's leading edge when it opens, so it
    /// grows out of the whole bar, and the capsule's own leading edge when it
    /// closes, so it lands on the capsule alone. Open, it spans the page less
    /// its margins, as tall as the panel's content.
    private func setCollapsed(_ collapsed: Bool, leadingX: CGFloat, capsule: CGRect) {
        guard let page else { return }
        if collapsed {
            leading?.constant = leadingX
            trailing?.constant = page.bounds.width - capsule.maxX
            collapsedHeight?.constant = capsule.height
            panelHeight?.isActive = false
            pickerHeight?.isActive = false
            collapsedHeight?.isActive = true
        } else {
            leading?.constant = Self.sideMargin
            trailing?.constant = Self.sideMargin
            collapsedHeight?.isActive = false
            setPickerShown(state == .picker)
        }
    }

    private func setPickerShown(_ shown: Bool) {
        if shown {
            panelHeight?.isActive = false
            pickerHeight?.isActive = true
        } else {
            pickerHeight?.isActive = false
            panelHeight?.isActive = state != .closed
        }
        panel.alpha = shown ? 0 : 1
        picker.alpha = shown ? 1 : 0
    }

    private func fly(_ image: UIImage?, from frame: CGRect, in page: UIView) -> UIImageView {
        flyingCreature?.removeFromSuperview()
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFit
        Self.drawLikeTheCreatureButton(view)
        view.frame = frame
        view.isUserInteractionEnabled = false
        view.accessibilityIdentifier = "creature-panel-flying-creature"
        page.addSubview(view)
        flyingCreature = view
        return view
    }
}
