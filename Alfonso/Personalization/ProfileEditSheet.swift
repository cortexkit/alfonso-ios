import UIKit

@MainActor
final class ProfileEditSheet: UIViewController, UITextFieldDelegate, GuardedPageDismissal {
    private let edit: ProfileEdit
    private let heading: String
    private let commit: (ProfileValue?) async -> UserProfileStore.SaveResult
    private let initial: ProfileValue?
    private var selected: ProfileValue?
    private var saving = false
    private lazy var unsaved = UnsavedForm(self) { [weak self] in self?.hasChanged == true }
    private var refusal: ProfileRefusal?
    private var fittedHeight: CGFloat = 300
    private let scroll = UIScrollView()
    private let headingLabel = ProfileStyle.label()
    private let closeButton = UIButton(type: .system)
    private let headerLine = UIView()
    private let input = UITextField()
    private let keyboardEdge = KeyboardEdge()
    private let fieldSurface = ProfileStyle.surface(radius: 14)
    private let choiceSurface = ProfileStyle.surface(radius: 18)
    private let saveButton = UIButton(type: .system)
    private let errorLabel = ProfileStyle.label(color: PaperPalette.brick)
    private var options: [ProfileChoiceButton] = []
    private var separators: [UIView] = []
    private var zonePicker: ProfileZonePicker?

    init(edit: ProfileEdit, title: String, initial: ProfileValue?, commit: @escaping (ProfileValue?) async -> UserProfileStore.SaveResult) {
        self.edit = edit
        heading = title
        self.initial = initial
        selected = initial
        self.commit = commit
        super.init(nibName: nil, bundle: nil)
        PaperSheetStyle.apply(to: self, detents: edit.field == .timeZone ? [.large()] : [
            PaperSheetStyle.fittedDetent { [weak self] in self?.fittedHeight ?? 300 },
        ])
        sheetPresentationController?.preferredCornerRadius = 36
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        keyboardEdge.follow(in: view)
        [closeButton, headingLabel, headerLine, errorLabel, saveButton].forEach(scroll.addSubview)

        closeButton.accessibilityLabel = String(localized: .Personalization.verifyClose)
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)), for: .normal)
        closeButton.tintColor = PaperPalette.ink
        closeButton.backgroundColor = PaperPalette.card
        closeButton.layer.cornerRadius = 21
        closeButton.layer.borderWidth = 0.75
        closeButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        headingLabel.accessibilityTraits.insert(.header)
        headerLine.backgroundColor = PaperPalette.hairline

        saveButton.backgroundColor = PaperPalette.ink
        saveButton.setTitleColor(PaperPalette.paper, for: .normal)
        saveButton.setTitleColor(PaperPalette.paper.withAlphaComponent(0.65), for: .disabled)
        saveButton.layer.cornerCurve = .continuous
        saveButton.addAction(UIAction { [weak self] _ in self?.save() }, for: .touchUpInside)
        configureEditor()
        updateSelection()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (sheet: Self, _) in sheet.view.setNeedsLayout() }
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (sheet: Self, _) in sheet.refreshBorder() }
        refreshBorder()
    }

    private func refreshBorder() {
        closeButton.layer.borderColor = PaperPalette.inkFaint.resolvedColor(with: traitCollection).withAlphaComponent(0.65).cgColor
    }

    private func configureEditor() {
        if edit.field.textLimit != nil {
            scroll.addSubview(fieldSurface)
            fieldSurface.addSubview(input)
            if case let .text(text) = selected { input.text = text }
            input.accessibilityLabel = heading
            input.textColor = PaperPalette.ink
            input.tintColor = PaperPalette.ink
            input.returnKeyType = .done
            input.delegate = self
            input.clearButtonMode = .whileEditing
            input.autocorrectionType = .no
            input.addAction(UIAction { [weak self] _ in
                self?.clearRefusal()
                self?.unsaved.update()
            }, for: .editingChanged)
        } else if edit.field == .timeZone {
            let picker = ProfileZonePicker(initial: selected) { [weak self] value in self?.select(value) }
            zonePicker = picker
            scroll.addSubview(picker)
        } else {
            scroll.addSubview(choiceSurface)
            for (name, value) in ProfileCopy.choices(edit.field) {
                if !options.isEmpty {
                    let line = UIView()
                    line.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.65)
                    choiceSurface.addSubview(line)
                    separators.append(line)
                }
                let button = ProfileChoiceButton(title: name, value: value) { [weak self] in self?.select(value) }
                choiceSurface.addSubview(button)
                options.append(button)
            }
        }
    }

    private var hasChanged: Bool {
        guard edit.field.textLimit != nil else { return selected != initial }
        guard case let .text(text) = initial else { return input.text?.isEmpty == false }
        return input.text != text
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        unsaved.update(busy: saving)
        if edit.field.textLimit != nil { input.becomeFirstResponder() }
    }

    private func select(_ value: ProfileValue) {
        selected = value
        clearRefusal()
        updateSelection()
    }

    private func updateSelection() {
        for option in options { option.isSelected = option.value == selected; option.isEnabled = !saving }
        saveButton.setTitle(saving ? ProfileCopy.saving : String(localized: .Personalization.signInSave), for: .normal)
        saveButton.isEnabled = !saving && (edit.field.textLimit != nil || selected != nil)
        input.isEnabled = !saving
        zonePicker?.isUserInteractionEnabled = !saving
        closeButton.isEnabled = !saving
        unsaved.update(busy: saving)
    }

    private func showRefusal(_ reason: ProfileRefusal) {
        refusal = reason
        view.setNeedsLayout()
        UIAccessibility.post(notification: .announcement, argument: reason.line)
    }

    private func clearRefusal() {
        guard refusal != nil else { return }
        refusal = nil
        view.setNeedsLayout()
    }

    private func close() { unsaved.close() }

    func attemptedGuardedDismissal() { close() }

    override func accessibilityPerformEscape() -> Bool {
        guard !saving else { return false }
        close()
        return true
    }

    private func save() {
        guard saveButton.isEnabled else { return }
        let value = edit.field.textLimit == nil ? selected : edit.textValue(input.text ?? "")
        clearRefusal()
        saving = true
        updateSelection()
        Task {
            let result = await commit(value)
            saving = false
            updateSelection()
            switch result {
            case .finished: dismiss(animated: true)
            case let .refused(reason):
                showRefusal(reason)
                if edit.field.textLimit != nil { input.becomeFirstResponder() }
            }
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        save()
        return false
    }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        guard string.rangeOfCharacter(from: .newlines) == nil else {
            showRefusal(.lineBreak)
            return false
        }
        return true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        scroll.setFrameKeepingBounce(CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: max(0, min(safe.maxY, keyboardEdge.top) - safe.minY)))
        let width = scroll.bounds.width
        guard width > 40 else { return }
        let category = traitCollection.preferredContentSizeCategory
        let stacked = category.isAccessibilityCategory
        let side: CGFloat = 20
        let bodyWidth = width - 2 * side
        let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let closeWidth: CGFloat = 54
        let closeHeight: CGFloat = 42
        closeButton.frame = CGRect(x: rtl ? width - side - closeWidth : side, y: 25, width: closeWidth, height: closeHeight)
        let headingFont = PaperText.font(.title2, category: category, weight: .semibold)
        let headingGap: CGFloat = stacked ? 0 : closeWidth + 12
        let headingX = rtl ? side : side + headingGap
        let headingY = stacked ? closeButton.frame.maxY + 8 : closeButton.frame.midY - ceil(headingFont.lineHeight) / 2
        let titleHeight = ProfileStyle.place(headingLabel, text: heading, font: headingFont,
                                             x: headingX, y: headingY, width: bodyWidth - headingGap)
        var y = max(closeButton.frame.maxY, headingY + titleHeight) + 13
        headerLine.frame = CGRect(x: 0, y: y, width: width, height: 1 / max(1, traitCollection.displayScale))
        y += 14

        let bodyFont = PaperText.font(.body, category: category)
        let saveFont = PaperText.font(.subheadline, category: category, weight: .semibold)
        let saveHeight = max(40, ceil(saveFont.lineHeight) + 16)
        if edit.field.textLimit != nil {
            let height = max(46, ceil(bodyFont.lineHeight) + 20)
            fieldSurface.frame = CGRect(x: side, y: y, width: bodyWidth, height: height)
            input.frame = fieldSurface.bounds.insetBy(dx: 14, dy: 2)
            input.font = bodyFont
            y += height
        } else if let zonePicker {
            let remaining = scroll.bounds.height - y - saveHeight - 35 - (refusal == nil ? 0 : 44)
            let height = max(stacked ? 250 : 145, remaining)
            zonePicker.frame = CGRect(x: side, y: y, width: bodyWidth, height: height)
            zonePicker.setNeedsLayout()
            y += height
        } else {
            var rowY: CGFloat = 0
            for (index, option) in options.enumerated() {
                if index > 0 {
                    separators[index - 1].frame = CGRect(x: 15, y: rowY, width: max(1, bodyWidth - 30), height: 1 / max(1, traitCollection.displayScale))
                }
                let height = option.arrange(width: bodyWidth, category: category)
                option.frame = CGRect(x: 0, y: rowY, width: bodyWidth, height: height)
                rowY += height
            }
            choiceSurface.frame = CGRect(x: side, y: y, width: bodyWidth, height: rowY)
            y += rowY
        }
        errorLabel.isHidden = refusal == nil
        if let refusal {
            y += 8
            y += ProfileStyle.place(errorLabel, text: refusal.line, font: PaperText.font(.footnote, category: category),
                                    x: side, y: y, width: bodyWidth)
        }
        y += 14
        saveButton.frame = CGRect(x: side, y: y, width: bodyWidth, height: saveHeight)
        saveButton.layer.cornerRadius = saveHeight / 2
        saveButton.titleLabel?.font = saveFont
        let height = saveButton.frame.maxY + 8
        scroll.contentSize = CGSize(width: width, height: height)
        if zonePicker == nil, abs(fittedHeight - height) > 0.5 {
            fittedHeight = height
            sheetPresentationController?.invalidateDetents()
        }
    }
}
