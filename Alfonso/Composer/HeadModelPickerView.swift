import UIKit

/// The model picker the panel's model line opens: the agent's choices as a
/// list, with the search field below it, at the bottom where a thumb reaches
/// it. The card stands on the message bar's place, which rides the keyboard,
/// so the field rises with the keyboard and the list gives up the room.
///
/// Each row shows the provider's logo and the model's name, then its
/// reasoning levels as chips, with the default marked and the current pick
/// filled, then the speeds the choice lists, and only those.
final class HeadModelPickerView: UIView, UITextFieldDelegate, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    let backButton = UIButton(configuration: .plain())
    let scrollView: UICollectionView
    let searchField = UITextField()
    let emptyLabel = UILabel()

    /// Called with each pick. `done` is true when the pick also closes the
    /// picker, as a tap on a row's name does.
    var onPick: ((HeadModelPick, _ done: Bool) -> Void)?
    var onBack: (() -> Void)?

    private(set) var choices: [HeadModelChoice] = []
    private(set) var current: HeadModelPick?
    private(set) var names: [String: ModelNameAnswer] = [:]
    /// Only visible rows, in the filtered list's order; querying them never builds offscreen views.
    var rows: [HeadModelRowView] {
        scrollView.indexPathsForVisibleItems.sorted().compactMap {
            (scrollView.cellForItem(at: $0) as? HeadModelCell)?.row
        }
    }
    private(set) var shownChoices: [HeadModelChoice] = []
    private(set) var builtRows = 0
    private(set) var updatedNames = 0
    private var openingTime: CFTimeInterval?
    private let modelLayout: HeadModelListLayout
    private(set) var firstDrawElapsedMs: Double?

    func beginOpening(at time: CFTimeInterval) {
        openingTime = time
        modelLayout.isOpening = true
        modelLayout.initialIndex = currentIndex
        firstDrawElapsedMs = nil
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        guard !rows.isEmpty, let time = openingTime else { return }
        openingTime = nil
        firstDrawElapsedMs = (CACurrentMediaTime() - time) * 1_000
        // UIKit has begun drawing the populated list; presentation animation may still be running.
        ModelPickerTiming.end("list.first-draw", since: time)
    }

    /// What the list says while it has no models: that they are being read,
    /// or why they couldn't be. Nil says there are none to choose from.
    var placeholder: String? {
        didSet { if rows.isEmpty { applyFilter() } }
    }

    /// Why the computer refused the list. It stands in the place of ``placeholder``.
    var refused: RefusedModelList? {
        didSet { if refused != oldValue, rows.isEmpty { applyFilter() } }
    }

    override init(frame: CGRect) {
        let layout = HeadModelListLayout()
        modelLayout = layout
        layout.minimumLineSpacing = 4
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = UIEdgeInsets(top: 0, left: CreaturePanelView.cornerInset, bottom: 0,
            right: CreaturePanelView.cornerInset)
        scrollView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)
        accessibilityIdentifier = "head-model-picker"
        tintColor = AgentPagePalette.UIColors.ink

        // The title is part of the back button, so tapping "Model" goes back
        // as the chevron does, like a navigation bar's back button.
        var back = UIButton.Configuration.plain()
        back.image = UIImage(systemName: "chevron.backward",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        back.imagePadding = 10
        back.attributedTitle = AttributedString(String(localized: .Composer.pickerModel), attributes: AttributeContainer([
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
        ]))
        back.baseForegroundColor = AgentPagePalette.UIColors.ink
        back.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 12)
        backButton.configuration = back
        backButton.accessibilityLabel = String(localized: .Composer.pickerBack)
        backButton.accessibilityIdentifier = "head-model-picker-back"
        backButton.addAction(UIAction { [weak self] _ in self?.onBack?() }, for: .touchUpInside)

        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.dataSource = self
        scrollView.delegate = self
        scrollView.register(HeadModelCell.self, forCellWithReuseIdentifier: "model")
        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .interactive
        scrollView.showsVerticalScrollIndicator = false

        emptyLabel.font = .systemFont(ofSize: 14)
        emptyLabel.textColor = AgentPagePalette.UIColors.inkSoft
        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.isHidden = true

        searchField.placeholder = String(localized: .Composer.panelSearch)
        searchField.font = .systemFont(ofSize: 16)
        searchField.textColor = AgentPagePalette.UIColors.ink
        searchField.backgroundColor = AgentPagePalette.UIColors.ink.withAlphaComponent(0.06)
        searchField.cornerConfiguration = .capsule()
        searchField.clipsToBounds = true
        searchField.clearButtonMode = .whileEditing
        searchField.autocorrectionType = .no
        searchField.autocapitalizationType = .none
        searchField.returnKeyType = .done
        searchField.accessibilityIdentifier = "head-model-picker-search"
        searchField.delegate = self
        let glass = UIImageView(image: UIImage(
            systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)))
        glass.tintColor = AgentPagePalette.UIColors.inkSoft
        glass.contentMode = .center
        // The field sizes its left view by layout, so the icon sits in a
        // container of fixed width that keeps the text clear of it.
        let glassSlot = UIView()
        glass.translatesAutoresizingMaskIntoConstraints = false
        glassSlot.addSubview(glass)
        NSLayoutConstraint.activate([
            glassSlot.widthAnchor.constraint(equalToConstant: 36),
            glassSlot.heightAnchor.constraint(equalToConstant: 36),
            glass.centerXAnchor.constraint(equalTo: glassSlot.centerXAnchor, constant: 2),
            glass.centerYAnchor.constraint(equalTo: glassSlot.centerYAnchor),
        ])
        searchField.leftView = glassSlot
        searchField.leftViewMode = .always
        searchField.addAction(UIAction { [weak self] _ in self?.applyFilter() }, for: .editingChanged)

        for view in [backButton, scrollView, emptyLabel, searchField] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let inset = CreaturePanelView.cornerInset
        NSLayoutConstraint.activate([
            backButton.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            backButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),

            scrollView.topAnchor.constraint(equalTo: backButton.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: searchField.topAnchor, constant: -8),

            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),

            searchField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            searchField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            searchField.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
            searchField.heightAnchor.constraint(equalToConstant: ComposerMetrics.controlWidth + 6),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Shows `choices` with `current` selected.
    func configure(choices: [HeadModelChoice], current: HeadModelPick?, names: [String: ModelNameAnswer]) {
        guard self.choices != choices || self.current != current || self.names != names else { return }
        self.choices = choices
        self.current = current
        self.names = names
        applyFilter()
    }

    /// Arithmetic only: every chip group is one horizontal line, not a self-sizing view.
    var preferredListHeight: CGFloat {
        shownChoices.reduce(0) { $0 + HeadModelRowView.height(for: $1, reserveCaption: true, scale: traitCollection.displayScale) }
            + CGFloat(max(0, shownChoices.count - 1)) * 4
    }

    func applyFilter() {
        let timing = ModelPickerTiming.begin("list.build")
        defer { ModelPickerTiming.end("list.build", since: timing) }
        let shown = HeadModelPresentation.filter(choices, query: searchField.text ?? "", answers: names)
        if shown != shownChoices {
            shownChoices = shown
            scrollView.reloadData()
        } else {
            // Names and selection cannot change the reserved row heights.
            for path in scrollView.indexPathsForVisibleItems {
                if let cell = scrollView.cellForItem(at: path) as? HeadModelCell { configure(cell, at: path) }
            }
        }
        if modelLayout.isOpening { modelLayout.initialIndex = currentIndex }
        let query = (searchField.text ?? "").trimmingCharacters(in: .whitespaces)
        let own = placeholder ?? String(localized: .Composer.panelNone)
        emptyLabel.text = query.isEmpty
            ? refused?.sentence(insteadOf: own) ?? own : String(localized: .Composer.panelNotFound(query: query))
        emptyLabel.isHidden = !shown.isEmpty
        setNeedsDisplay()
    }

    /// Scrolls the list so the current model's row sits near the top, or as
    /// near as the list's end allows, without animation.
    func scrollToCurrentModel() {
        layoutIfNeeded()
        guard let index = currentIndex else { return }
        scrollView.scrollToItem(at: IndexPath(item: index, section: 0), at: .top, animated: false)
        scrollView.layoutIfNeeded()
    }

    var currentIndex: Int? { shownChoices.firstIndex { current?.isModel(of: $0) == true } }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { shownChoices.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "model", for: indexPath) as! HeadModelCell
        configure(cell, at: indexPath)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        CGSize(width: max(1, collectionView.bounds.width - 2 * CreaturePanelView.cornerInset),
            height: HeadModelRowView.height(for: shownChoices[indexPath.item], reserveCaption: true,
                scale: collectionView.traitCollection.displayScale))
    }

    private func configure(_ cell: HeadModelCell, at path: IndexPath) {
        let choice = shownChoices[path.item]
        let caption = HeadModelPresentation.caption(for: choice, among: choices, answers: names)
        let result = cell.configure(choice: choice, current: current, answer: names[choice.modelID], caption: caption)
        builtRows += result.built ? 1 : 0
        updatedNames += result.renamed ? 1 : 0
        cell.row?.onPick = { [weak self] variant, tier, done in
            guard let self else { return }
            let pick = HeadModelPresentation.pick(choice, variant: variant, tier: tier, current: current)
            if pick != current { Haptics.play(.selection) }
            current = pick
            if !done { applyFilter() }
            onPick?(pick, done)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}

/// Position the first viewport before UIKit asks for cells, not after building the top rows.
private final class HeadModelListLayout: UICollectionViewFlowLayout {
    var isOpening = false
    var initialIndex: Int?

    override func prepare() {
        super.prepare()
        guard isOpening, let index = initialIndex, let collectionView,
              collectionView.bounds.height > 0, collectionView.bounds.width > 0,
              index < collectionView.numberOfItems(inSection: 0),
              let frame = layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return }
        isOpening = false
        initialIndex = nil
        let furthest = max(0, collectionViewContentSize.height - collectionView.bounds.height)
        collectionView.contentOffset = CGPoint(x: 0, y: min(frame.minY, furthest))
    }
}

private final class HeadModelCell: UICollectionViewCell {
    private(set) var row: HeadModelRowView?
    private var current: HeadModelPick?

    func configure(choice: HeadModelChoice, current: HeadModelPick?, answer: ModelNameAnswer?, caption: String?)
        -> (built: Bool, renamed: Bool) {
        let selectionUnchanged = self.current == current
            || (self.current?.isModel(of: choice) != true && current?.isModel(of: choice) != true)
        self.current = current
        if let row, row.choice == choice, selectionUnchanged {
            let renamed = row.caption != caption || row.nameLabel.text != HeadModelPresentation.modelName(
                provider: choice.provider, model: choice.model, answer: answer)
            if renamed { row.updateName(answer: answer, caption: caption) }
            return (false, renamed)
        }
        row?.removeFromSuperview()
        let row = HeadModelRowView(choice: choice, current: current, answer: answer, caption: caption, reserveCaption: true)
        self.row = row
        row.frame = contentView.bounds
        row.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(row)
        return (true, false)
    }
}

/// One model in the picker.
final class HeadModelRowView: UIControl {
    /// Mirrors the fixed name/caption lines, chip-label padding and vertical stack gaps below.
    static func height(for choice: HeadModelChoice, reserveCaption: Bool,
                       scale: CGFloat = UITraitCollection.current.displayScale) -> CGFloat {
        let scale = max(1, scale)
        let chip = ceil(UIFont.systemFont(ofSize: 12, weight: .semibold).lineHeight * scale) / scale + 10
        var height = 20 + ceil(UIFont.systemFont(ofSize: 15, weight: .semibold).lineHeight)
        if reserveCaption { height += CreaturePanelView.captionHeight + 1 }
        if !choice.variants.isEmpty { height += 8 + chip }
        if !HeadModelPresentation.tierChips(choice).isEmpty { height += 8 + chip }
        return height
    }
    let choice: HeadModelChoice
    let isCurrent: Bool
    let nameLabel = UILabel()
    let logoView = ProviderLogoView(side: 16)
    private(set) var variantChips: [HeadModelChip] = []
    private(set) var tierChips: [HeadModelChip] = []

    /// A tap: the level or speed it named, if any, and whether it closes
    /// the picker.
    var onPick: ((_ variant: String?, _ tier: String?, _ done: Bool) -> Void)?

    /// The quiet line under the name, or nil for none
    /// (`HeadModelPresentation.caption`).
    private(set) var caption: String?
    let captionLabel = UILabel()

    init(choice: HeadModelChoice, current: HeadModelPick?, answer: ModelNameAnswer?, caption: String? = nil,
         reserveCaption: Bool = false) {
        self.choice = choice
        self.caption = caption
        isCurrent = current?.isModel(of: choice) ?? false
        super.init(frame: .zero)
        accessibilityIdentifier = "head-model-row-\(choice.modelID)"
        cornerConfiguration = .uniformCorners(radius: .fixed(CreaturePanelView.cornerRadius - CreaturePanelView.cornerInset))
        clipsToBounds = true
        backgroundColor = isCurrent ? AgentPagePalette.UIColors.ink.withAlphaComponent(0.06) : .clear
        tintColor = AgentPagePalette.UIColors.ink

        nameLabel.text = HeadModelPresentation.modelName(provider: choice.provider, model: choice.model, answer: answer)
        nameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        nameLabel.textColor = AgentPagePalette.UIColors.ink
        logoView.show(provider: choice.provider)
        logoView.tintColor = AgentPagePalette.UIColors.ink
        let check = UIImageView(image: UIImage(
            systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        check.tintColor = AgentPagePalette.UIColors.ink
        check.isHidden = !isCurrent
        check.setContentHuggingPriority(.required, for: .horizontal)
        let spacer = UIView()
        let nameRow = UIStackView(arrangedSubviews: [logoView, nameLabel, spacer, check])
        nameRow.axis = .horizontal
        nameRow.alignment = .center
        nameRow.spacing = 8

        // The name is one line at a fixed height, so a catalog name arriving
        // later never changes the row's height.
        nameLabel.heightAnchor.constraint(equalToConstant: ceil(nameLabel.font.lineHeight)).isActive = true

        let stack = UIStackView(arrangedSubviews: [nameRow])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        nameRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if caption != nil || reserveCaption {
            // Under the name, past the logo, at a fixed height.
            captionLabel.text = caption
            captionLabel.font = .systemFont(ofSize: 12)
            captionLabel.textColor = AgentPagePalette.UIColors.inkSoft
            captionLabel.lineBreakMode = .byTruncatingTail
            captionLabel.accessibilityIdentifier = "head-model-caption"
            captionLabel.heightAnchor.constraint(equalToConstant: CreaturePanelView.captionHeight).isActive = true
            let spacer = UIView()
            spacer.widthAnchor.constraint(equalToConstant: 16).isActive = true
            let captionRow = UIStackView(arrangedSubviews: [spacer, captionLabel])
            captionRow.axis = .horizontal
            captionRow.spacing = 8
            stack.addArrangedSubview(captionRow)
            stack.setCustomSpacing(1, after: nameRow)
        }

        variantChips = HeadModelPresentation.variantChips(choice).map { variant in
            let chip = HeadModelChip(
                title: variant, isDefault: variant == choice.defaultVariant,
                isSelected: isCurrent && current?.variant == variant)
            chip.accessibilityIdentifier = "head-model-variant-\(variant)"
            chip.addAction(UIAction { [weak self] _ in self?.onPick?(variant, nil, false) }, for: .touchUpInside)
            return chip
        }
        if !variantChips.isEmpty { stack.addArrangedSubview(Self.chipRow(variantChips)) }

        tierChips = HeadModelPresentation.tierChips(choice).map { tier in
            let chip = HeadModelChip(
                title: tier.title, isDefault: false,
                isSelected: isCurrent && (current?.serviceTier ?? "standard") == tier.wire)
            chip.accessibilityIdentifier = "head-model-tier-\(tier.wire)"
            chip.addAction(UIAction { [weak self] _ in self?.onPick?(nil, tier.wire, false) }, for: .touchUpInside)
            return chip
        }
        if !tierChips.isEmpty { stack.addArrangedSubview(Self.chipRow(tierChips)) }

        stack.isUserInteractionEnabled = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
        addAction(UIAction { [weak self] _ in self?.onPick?(nil, nil, true) }, for: .touchUpInside)
        isAccessibilityElement = false
        nameLabel.isAccessibilityElement = true
        nameLabel.accessibilityTraits = isCurrent ? [.button, .selected] : .button
        if let caption { nameLabel.accessibilityValue = caption }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Picker rows reserve the caption line before names arrive, so names can change in place.
    func updateName(answer: ModelNameAnswer?, caption: String?) {
        self.caption = caption
        nameLabel.text = HeadModelPresentation.modelName(provider: choice.provider, model: choice.model, answer: answer)
        captionLabel.text = caption
        nameLabel.accessibilityValue = caption
    }

    /// A tap on a chip is the chip's; a tap anywhere else in the row is the
    /// row's own, which picks the model and closes the picker.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        return hit is HeadModelChip ? hit : self
    }

    private static func chipRow(_ chips: [HeadModelChip]) -> UIStackView {
        let row = UIStackView(arrangedSubviews: chips)
        row.axis = .horizontal
        row.spacing = 6
        row.alignment = .center
        return row
    }

    /// The speeds the row offers, as their chips' titles; for tests.
    var shownTiers: [String] { tierChips.map(\.title) }
}

/// A small chip for a reasoning level or a speed: filled in ink when it is
/// the current pick, outlined otherwise. The model's default level carries
/// a quiet "default" after its name.
final class HeadModelChip: UIControl {
    let title: String
    let isDefault: Bool
    let isSelectedChip: Bool
    private let label = UILabel()

    init(title: String, isDefault: Bool, isSelected: Bool) {
        self.title = title
        self.isDefault = isDefault
        isSelectedChip = isSelected
        super.init(frame: .zero)
        let ink = AgentPagePalette.UIColors.ink
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: UIFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: isSelected ? AgentPagePalette.UIColors.paper : ink,
        ])
        if isDefault {
            text.append(NSAttributedString(string: " \(String(localized: .Composer.pickerDefault))", attributes: [
                .font: UIFont.systemFont(ofSize: 10, weight: .medium),
                .foregroundColor: isSelected
                    ? AgentPagePalette.UIColors.paper.withAlphaComponent(0.75) : AgentPagePalette.UIColors.inkFaint,
            ]))
        }
        label.attributedText = text
        label.isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        backgroundColor = isSelected ? ink : .clear
        layer.borderWidth = isSelected ? 0 : 1
        cornerConfiguration = .capsule()
        clipsToBounds = true
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
        isAccessibilityElement = true
        accessibilityLabel = isDefault ? String(localized: .Composer.panelDefaultSaid(effort: title)) : title
        accessibilityTraits = isSelected ? [.button, .selected] : .button
        applyBorder()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.applyBorder()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// The outline is a layer colour, which doesn't follow the light or dark
    /// appearance by itself.
    private func applyBorder() {
        layer.borderColor = AgentPagePalette.UIColors.ink.withAlphaComponent(0.18)
            .resolvedColor(with: traitCollection).cgColor
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.55 : 1 }
    }
}
