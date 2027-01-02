import UIKit

/// A single presentation keeps the destination, model, and confirmation on the
/// details page. Choosing a model is not a write; only Move starts the request.
@MainActor final class HarnessMoveSheet: UIViewController {
    private let model: HarnessMoveModel
    private let name: String
    private let computer: String
    private let from: HarnessMoveWords.Harness
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private var picker: HeadModelPickerView?
    private var load: Task<Void, Never>?
    private var targetsRead: Task<Void, Never>?
    /// The list the first page shows; nil shows the harnesses this build knows.
    private var options: [HarnessMoveOption]?
    private var listing = false
    private var contentHeight: CGFloat = 240
    private var starting = false

    init(model: HarnessMoveModel, name: String, from: HarnessMoveWords.Harness, computer: String) {
        self.model = model
        self.name = name
        self.from = from
        self.computer = computer
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        sheetPresentationController?.prefersGrabberVisible = true
        sheetPresentationController?.preferredCornerRadius = 34
        sheetPresentationController?.detents = [.custom(identifier: .init("harness-move")) { [weak self] context in
            min(self?.contentHeight ?? 240, context.maximumDetentValue)
        }, .large()]
        sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        view.accessibilityIdentifier = "harness-move-sheet"
        stack.axis = .vertical
        stack.spacing = 12
        scroll.alwaysBounceVertical = false
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 25),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -18),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36),
        ])
        options = model.moveOptions
        chooseHarness()
        targetsRead = Task { [weak self] in
            guard let model = self?.model else { return }
            let latest = await model.refreshMoveOptions()
            guard !Task.isCancelled, let self, latest != self.options else { return }
            self.options = latest
            if self.listing { self.chooseHarness() }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateDetent()
    }

    private func updateDetent() {
        guard view.bounds.width > 40 else { return }
        let next: CGFloat
        if picker != nil { next = 330 }
        else {
            let size = stack.systemLayoutSizeFitting(CGSize(width: view.bounds.width - 36, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            next = max(180, ceil(size.height) + 52)
        }
        guard next != contentHeight else { return }
        contentHeight = next
        sheetPresentationController?.invalidateDetents()
    }

    private func clear() {
        load?.cancel()
        load = nil
        listing = false
        picker?.removeFromSuperview()
        picker = nil
        scroll.isHidden = false
        for child in stack.arrangedSubviews { child.removeFromSuperview() }
        scroll.setContentOffset(.zero, animated: false)
    }

    private func chooseHarness() {
        clear()
        listing = true
        stack.addArrangedSubview(label(HarnessMoveWords.open, style: .title3, strong: true))
        if let why = HarnessMoveWords.chatStays(options, name: name) {
            let note = label(why, style: .subheadline)
            note.textColor = AgentPagePalette.UIColors.inkSoft
            note.accessibilityIdentifier = "harness-move-chat-stays"
            stack.addArrangedSubview(note)
        }
        for row in HarnessMoveWords.targetRows(options, from: from, name: name, computer: computer) {
            let destination = row.destination
            let control = button(destination.title, id: "harness-move-target-\(destination.harness)") { [weak self] in
                self?.chooseModel(for: destination)
            }
            var configuration = control.configuration
            configuration?.titleAlignment = .leading
            configuration?.subtitle = row.note
            if row.offered {
                configuration?.image = UIImage(systemName: "chevron.forward")
            } else {
                configuration?.baseForegroundColor = AgentPagePalette.UIColors.inkSoft
                if row.current { configuration?.image = UIImage(systemName: "checkmark") }
            }
            configuration?.imagePlacement = .trailing
            configuration?.imagePadding = 12
            configuration?.preferredSymbolConfigurationForImage = .init(textStyle: .footnote, scale: .medium)
                .applying(UIImage.SymbolConfiguration(weight: .semibold))
            configuration?.imageColorTransformer = .init { _ in AgentPagePalette.UIColors.inkSoft }
            control.configuration = configuration
            // The mark stands at the far edge. Without one, filling the width would center the title.
            control.contentHorizontalAlignment = row.offered || row.current ? .fill : .leading
            // A harness the computer would refuse shows greyed with its reason and can't be chosen.
            control.isEnabled = row.offered
            if row.current { control.accessibilityTraits.insert(.selected) }
            stack.addArrangedSubview(control)
        }
        stack.addArrangedSubview(button(String(localized: .Home.pkgCancel), id: "harness-move-cancel") { [weak self] in self?.close() })
        updateDetent()
    }

    private func chooseModel(for harness: HarnessMoveWords.Destination) {
        clear()
        scroll.isHidden = true
        let picker = HeadModelPickerView(frame: .zero)
        self.picker = picker
        picker.placeholder = String(localized: .Home.setupModelsReading)
        var back = picker.backButton.configuration
        back?.attributedTitle = AttributedString(harness.title)
        back?.titleLineBreakMode = .byWordWrapping
        picker.backButton.configuration = back
        picker.backButton.titleLabel?.numberOfLines = 0
        picker.onBack = { [weak self] in self?.chooseHarness() }
        picker.onPick = { [weak self, weak picker] pick, done in
            guard done, let self, let picker else { return }
            let name = HeadModelPresentation.modelName(provider: pick.provider, model: pick.model,
                                                        answer: picker.names[pick.modelID])
            let caption = picker.choices.first(where: { pick.isModel(of: $0) }).flatMap {
                HeadModelPresentation.caption(for: $0, among: picker.choices, answers: picker.names)
            }
            self.confirm(harness, modelName: name, caption: caption, pick: pick)
        }
        picker.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(picker)
        let close = button(String(localized: .Home.pkgClose), id: "harness-move-models-close") { [weak self] in self?.close() }
        var closeIcon = close.configuration
        closeIcon?.title = nil
        closeIcon?.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
        closeIcon?.contentInsets = .zero
        close.configuration = closeIcon
        close.accessibilityLabel = String(localized: .Home.pkgClose)
        close.translatesAutoresizingMaskIntoConstraints = false
        picker.addSubview(close)
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            picker.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            picker.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            close.topAnchor.constraint(equalTo: picker.topAnchor, constant: 2),
            close.trailingAnchor.constraint(equalTo: picker.trailingAnchor, constant: -14),
            close.widthAnchor.constraint(equalToConstant: 44),
            picker.backButton.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -8),
        ])
        updateDetent()
        load = Task { [weak self, weak picker] in
            guard let model = self?.model, let computer = self?.computer else { return }
            do {
                var choices: [HeadModelChoice] = []
                repeat {
                    choices = try await model.choices(for: harness).map { choice in
                        // This request picks a model, not a service tier or reasoning setting.
                        HeadModelChoice(provider: choice.provider, model: choice.model,
                                        pinOnly: choice.pinOnly, billing: choice.billing)
                    }
                    guard !Task.isCancelled else { return }
                    picker?.refused = nil
                    picker?.placeholder = model.noChoices(for: harness, computer: computer)
                    picker?.configure(choices: choices, current: nil, names: [:])
                } while await model.waitsForStart(of: harness, while: { picker != nil })
                guard !Task.isCancelled, let picker else { return }
                await model.names.load(choices.map(\.modelID))
                guard !Task.isCancelled else { return }
                let names = Dictionary(choices.compactMap { choice in
                    model.names.answer(for: choice.modelID).map { (choice.modelID, $0) }
                }, uniquingKeysWith: { first, _ in first })
                picker.configure(choices: choices, current: nil, names: names)
            } catch {
                guard !Task.isCancelled else { return }
                picker?.placeholder = String(localized: .Home.setupModelsFailed)
                picker?.refused = RefusedModelList(error, computer: computer)
            }
        }
    }

    private func confirm(_ harness: HarnessMoveWords.Destination, modelName: String, caption: String?, pick: HeadModelPick) {
        view.endEditing(true)
        clear()
        let modelLabel = caption.map { modelName + HeadModelPresentation.separator + $0 } ?? modelName
        let words = HarnessMoveWords.confirmation(name: name, harness: harness, model: modelLabel)
        let title = label(words.title, style: .title3, strong: true)
        let body = label(words.body, style: .body)
        let refusal = label("", style: .body)
        refusal.textColor = AgentPagePalette.UIColors.brick
        refusal.accessibilityIdentifier = "harness-move-refusal"
        refusal.isHidden = true
        let cancel = button(String(localized: .Home.pkgCancel), id: "harness-move-confirm-cancel") { [weak self] in self?.close() }
        let move = button(words.move, id: "harness-move-confirm-move", primary: true) { [weak self] in
            guard let self, !self.starting else { return }
            self.starting = true
            self.isModalInPresentation = true
            self.stack.arrangedSubviews.compactMap { $0 as? UIButton }.forEach { $0.isEnabled = false }
            let target = HarnessMoveTarget(harness: harness.harness,
                model: .init(provider: pick.provider, model: pick.model, variant: pick.variant))
            Task { [weak self, weak refusal] in
                guard let self else { return }
                do {
                    try await self.model.start(target, noticeShown: harness.notice != nil)
                    self.dismiss(animated: true)
                } catch {
                    self.starting = false
                    self.isModalInPresentation = false
                    refusal?.text = HarnessMoveWords.refusal(code: error.managementCode, name: self.name,
                                                              harness: harness, model: modelName, computer: self.computer,
                                                              causes: RefusalReason(error, from: "prefrontal")?.causes)
                    refusal?.isHidden = false
                    self.stack.arrangedSubviews.compactMap { $0 as? UIButton }.forEach { $0.isEnabled = true }
                    self.view.setNeedsLayout()
                    UIAccessibility.post(notification: .layoutChanged, argument: refusal)
                }
            }
        }
        for child in [title, body, refusal, move, cancel] as [UIView] { stack.addArrangedSubview(child) }
        stack.setCustomSpacing(20, after: body)
        updateDetent()
        UIAccessibility.post(notification: .screenChanged, argument: title)
    }

    private func close() {
        guard !starting else { return }
        load?.cancel()
        targetsRead?.cancel()
        dismiss(animated: true)
    }

    private func label(_ text: String, style: UIFont.TextStyle, strong: Bool = false) -> UILabel {
        let label = UILabel()
        label.text = text
        let base = UIFont.preferredFont(forTextStyle: style)
        let descriptor = strong ? base.fontDescriptor.withSymbolicTraits(.traitBold) : nil
        label.font = UIFont(descriptor: descriptor ?? base.fontDescriptor, size: 0)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = AgentPagePalette.UIColors.ink
        if strong { label.accessibilityTraits.insert(.header) }
        return label
    }

    private func button(_ title: String, id: String, primary: Bool = false, action: @escaping () -> Void) -> UIButton {
        var appearance = UIButton.Configuration.filled()
        appearance.title = title
        appearance.titleLineBreakMode = .byWordWrapping
        appearance.contentInsets = .init(top: 10, leading: 14, bottom: 10, trailing: 14)
        appearance.baseForegroundColor = primary ? AgentPagePalette.UIColors.paper : AgentPagePalette.UIColors.ink
        appearance.baseBackgroundColor = primary ? AgentPagePalette.UIColors.ink : AgentPagePalette.UIColors.card
        appearance.cornerStyle = .capsule
        if !primary { appearance.background.strokeColor = AgentPagePalette.UIColors.hairline; appearance.background.strokeWidth = 1 }
        let button = UIButton(configuration: appearance)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        button.accessibilityIdentifier = id
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }
}
