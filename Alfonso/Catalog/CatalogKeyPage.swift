import Observation
import UIKit
import UniformTypeIdentifiers

/// A separate choice from approving a package or a flow.
final class CatalogKeyPage: UIViewController, UIDocumentPickerDelegate {
    private enum Display: Equatable {
        case editing, sealing, checkingDevice, rechecking, sending, unavailable
        case failed(CatalogKeySave.Failure)
        case outcome(CatalogKeyClient.Outcome, checking: Bool, canCheck: Bool, canTryAgain: Bool)

        var canCancel: Bool {
            switch self {
            case .editing, .sealing, .checkingDevice, .rechecking: true
            default: false
            }
        }
    }

    private struct Measurement {
        let width: CGFloat
        let content: UIView
        let contentHeight: CGFloat
        let footer: UIView
        let footerHeight: CGFloat
    }

    @MainActor private enum Save {
        case catalog(CatalogKeySave)
        case flow(FlowKeySave)

        var state: CatalogKeySave.State {
            switch self {
            case .catalog(let save): save.state
            case .flow(let save): save.state
            }
        }

        func submit(_ material: CatalogKeyDeposit.Material, label: String?) {
            switch self {
            case .catalog(let save): save.save(material, label: label)
            case .flow(let save): save.save(material, label: label)
            }
        }
    }

    private let save: Save?
    private let retained: CatalogKeyOutcome?
    private let providerName: String
    private let providerID: String?
    private let computerName: String?
    private let origins: [String]
    private let ownerCheck: () -> DeviceOwnerCheck
    private let closeKeySave: () -> Void
    private let backgroundKeySave: () -> Void
    private let readFile: @Sendable (URL) async -> String?
    private let fields: CatalogKeyFields?
    private let scroll = UIScrollView()
    private let keyboardEdge = UIView()
    private let privacyCover = UIView()
    private weak var scene: UIScene?
    private weak var saveButton: UIControl?
    private weak var picker: UIDocumentPickerViewController?
    private var fileRead: Task<Void, Never>?
    private var fileGeneration = UUID()
    private var measurement: Measurement?
    private var actions = UUID()
    private var observing = false
    private var open = true
    private var covered = false
    /// The name last sent, put back in the field if the computer refuses it.
    private var submittedName: String?
    /// A refused name's line, read aloud once the form is laid out and uncovered.
    private var pendingAnnouncement: String?
    /// Tests replace this to see which page a tap opens.
    var openURL: (URL) -> Void = { UIApplication.shared.open($0) }
    /// Tests replace this to see what VoiceOver is asked to read.
    var announce: (String) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) }

    static func tryAgainSentence(computerName: String?) -> String {
        String(localized: .Catalog.keyMayBeSavedAgain(computer: computerName))
    }

    /// `showsProviderID` is for a provider whose name matches another
    /// provider's in the same review.
    init(save: CatalogKeySave, ownerCheck: @escaping () -> DeviceOwnerCheck,
         close: @escaping () -> Void, background: @escaping () -> Void,
         readFile: @escaping @Sendable (URL) async -> String? = CatalogKeyFile.read, showsProviderID: Bool = false) {
        self.save = .catalog(save)
        retained = nil
        providerName = save.binding.provider.name
        providerID = showsProviderID ? save.binding.group.provider : nil
        computerName = save.binding.computerName
        origins = save.binding.originNames
        self.ownerCheck = ownerCheck
        closeKeySave = close
        backgroundKeySave = background
        self.readFile = readFile
        fields = CatalogKeyFields(form: save.binding.form, provider: save.binding.provider)
        super.init(nibName: nil, bundle: nil)
    }

    init(flow save: FlowKeySave, ownerCheck: @escaping () -> DeviceOwnerCheck = DeviceOwnerCheck.current,
         readFile: @escaping @Sendable (URL) async -> String? = CatalogKeyFile.read) {
        self.save = .flow(save)
        retained = nil
        providerName = save.title
        providerID = nil
        computerName = save.route.displayName
        origins = [save.originName]
        self.ownerCheck = ownerCheck
        closeKeySave = { save.close() }
        backgroundKeySave = { save.background() }
        self.readFile = readFile
        fields = save.provider.flatMap { provider in
            provider.keyForm.map { CatalogKeyFields(form: $0, provider: provider) }
        }
        submittedName = save.sentName
        super.init(nibName: nil, bundle: nil)
    }

    init(outcome: CatalogKeyOutcome, close: @escaping () -> Void,
         background: @escaping () -> Void, showsProviderID: Bool = false) {
        save = nil
        retained = outcome
        providerName = outcome.binding.entry.providerName
        providerID = showsProviderID ? outcome.binding.entry.group.provider : nil
        computerName = outcome.binding.computerName
        origins = outcome.binding.entry.originNames
        ownerCheck = DeviceOwnerCheck.current
        closeKeySave = close
        backgroundKeySave = background
        readFile = CatalogKeyFile.read
        fields = nil
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        keyboardEdge.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboardEdge)
        NSLayoutConstraint.activate([
            keyboardEdge.topAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            keyboardEdge.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardEdge.widthAnchor.constraint(equalToConstant: 0),
            keyboardEdge.heightAnchor.constraint(equalToConstant: 0),
        ])
        privacyCover.backgroundColor = PaperPalette.paper
        privacyCover.isHidden = true
        privacyCover.isAccessibilityElement = false
        view.addSubview(privacyCover)
        for field in fields?.editors ?? [] {
            field.addAction(UIAction { [weak self] _ in self?.updateSaveButton() }, for: .editingChanged)
            field.addAction(UIAction { [weak self, weak field] _ in self?.reveal(field) }, for: .editingDidBegin)
            // When focus moves to another editor, that editor becomes first
            // responder only after this one ends editing. Wait a turn so the
            // label check can see it and leave the layout alone.
            field.addAction(UIAction { [weak self] _ in
                Task { @MainActor [weak self] in self?.settleLabelRequirement() }
            }, for: .editingDidEnd)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(background(_:)), name: UIScene.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(background(_:)), name: UIScene.didDisconnectNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(activate(_:)), name: UIScene.didActivateNotification, object: nil)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: CatalogKeyPage, _) in page.redraw() }
        observe()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let windowScene = view.window?.windowScene { scene = windowScene }
        updateSaveButton()
        flowSave?.startWatching()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true else { return }
        if let coordinator = transitionCoordinator, coordinator.isInteractive {
            // A cancelled swipe returns to the same form, not a closed save.
            coordinator.notifyWhenInteractionChanges { [weak self] transition in
                if !transition.isCancelled { self?.hide() }
            }
        } else {
            hide()
        }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { hide() }
    }

    func hide() {
        guard open else { return }
        open = false
        submittedName = nil
        clearInput()
        closeKeySave()
    }

    @objc private func background(_ notification: Notification) {
        guard open, let scene = scene ?? viewIfLoaded?.window?.windowScene, notification.object as? UIScene === scene else { return }
        self.scene = scene
        covered = true
        privacyCover.frame = view.bounds
        privacyCover.isHidden = false
        view.bringSubviewToFront(privacyCover)
        scroll.accessibilityElementsHidden = true
        measurement?.footer.accessibilityElementsHidden = true
        submittedName = nil
        clearInput()
        backgroundKeySave()
        redraw()
    }

    @objc private func activate(_ notification: Notification) {
        guard notification.object as? UIScene === scene, covered else { return }
        covered = false
        privacyCover.isHidden = true
        scroll.accessibilityElementsHidden = false
        measurement?.footer.accessibilityElementsHidden = false
        redraw()
        flowSave?.startWatching()
    }

    private var flowSave: FlowKeySave? {
        guard case .flow(let save) = save else { return nil }
        return save
    }

    private var catalogSave: CatalogKeySave? {
        guard case .catalog(let save) = save else { return nil }
        return save
    }

    private var outcome: CatalogKeyOutcome? { retained ?? catalogSave?.retainedOutcome }
    private var status: CatalogReviewStore.KeySaveStatus? { outcome?.status ?? flowSave?.status }
    private var canCheck: Bool { outcome?.canCheck ?? flowSave?.canCheck ?? false }

    private var display: Display {
        let state = save?.state
        if flowSave?.route.bindingIsLive == false { return .unavailable }
        switch state {
        case .editing: return catalogSave?.lease.isLive == false ? .unavailable : .editing
        case .sealing: return .sealing
        case .checkingDevice: return .checkingDevice
        case .rechecking: return .rechecking
        case .failed(let failure): return .failed(failure)
        case .closed: return .unavailable
        case .sending, .outcome, nil:
            switch status {
            case .sending: return .sending
            case .outcome(let result, let checking):
                return .outcome(result, checking: checking, canCheck: canCheck, canTryAgain: flowSave?.canTryAgain == true)
            case nil: return .unavailable
            }
        }
    }

    private func observe() {
        guard open, !observing else { return }
        observing = true
        withObservationTracking {
            _ = display
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, open else { return }
                observing = false
                if display == .editing { showRefusedName() } else { clearInput() }
                redraw()
                observe()
            }
        }
    }

    /// A flow's save returns to editing only when its name was refused.
    private func showRefusedName() {
        guard let flowSave, let fields, fields.refusedNames != flowSave.refusedNames else { return }
        fields.requireName(besides: flowSave.refusedNames, providerName: providerName, typed: submittedName)
        submittedName = nil
        pendingAnnouncement = fields.shownLabelProblem
        // While the scene is in the background, returning to it restarts the watch.
        if !covered { flowSave.startWatching() }
    }

    private func clearInput() {
        fileGeneration = UUID()
        fileRead?.cancel()
        fileRead = nil
        if let picker {
            self.picker = nil
            picker.delegate = nil
            picker.dismiss(animated: false)
        }
        fields?.clear()
    }

    private var hasOpenForm: Bool { open && !covered && display == .editing }

    private var canEdit: Bool {
        hasOpenForm && navigationController?.topViewController === self
    }

    #if DEBUG
    var flowSaveForTesting: FlowKeySave? { flowSave }
    var pendingFileReadForTesting: Task<Void, Never>? { fileRead }
    var hasSelectedFileForTesting: Bool { fields?.file != nil }
    #endif

    private func updateSaveButton() {
        saveButton?.isEnabled = canEdit && picker == nil && fileRead == nil && fields?.canSubmit == true
    }

    private func submit() {
        guard canEdit, picker == nil, fileRead == nil, let fields, let save else { return }
        guard fields.labelProblem == nil else {
            settleLabelRequirement()
            return
        }
        guard let material = fields.material() else { return }
        let label = fields.label.text
        clearInput()
        submittedName = label
        save.submit(material, label: label)
        redraw()
    }

    /// Shows or removes the label requirement. A redraw rebuilds the content
    /// and takes the editors out of the window, so it waits while any editor
    /// is focused; that editor's end of editing runs this again.
    private func settleLabelRequirement() {
        guard hasOpenForm, let fields, !fields.editors.contains(where: \.isFirstResponder) else { return }
        if fields.settleLabelProblem() { redraw() }
    }

    private func chooseFile() {
        guard canEdit, picker == nil else { return }
        view.endEditing(true)
        fileGeneration = UUID()
        fileRead?.cancel()
        fileRead = nil
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = self
        self.picker = picker
        updateSaveButton()
        present(picker, animated: true)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard picker === controller else { return }
        picker = nil
        updateSaveButton()
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard picker === controller else { return }
        picker = nil
        guard canEdit, let fields else {
            updateSaveButton()
            return
        }
        guard urls.count == 1, let url = urls.first else {
            // A selection that can't be read replaces the earlier file.
            fields.file = nil
            fields.fileUnreadable = true
            redraw()
            return
        }
        fields.file = nil
        let generation = fileGeneration
        fileRead = Task { [weak self, readFile] in
            guard !Task.isCancelled else { return }
            let contents = await readFile(url)
            guard !Task.isCancelled, let self, fileGeneration == generation else { return }
            fileRead = nil
            // A swipe may temporarily put the review on top and then cancel.
            guard hasOpenForm, let fields = self.fields else { return }
            fields.file = contents
            fields.fileUnreadable = contents == nil
            redraw()
        }
        redraw()
    }

    private func goBack() {
        if flowSave != nil {
            guard open, !covered, let navigationController, navigationController.topViewController === self else { return }
            hide()
            navigationController.dismiss(animated: true)
            return
        }
        guard open, !covered, let sheet = navigationController as? CatalogReviewSheet, sheet.topViewController === self else { return }
        hide()
        sheet.back(from: self, animated: true)
    }

    private func redraw() {
        actions = UUID()
        measurement?.content.removeFromSuperview()
        measurement?.footer.removeFromSuperview()
        measurement = nil
        viewIfLoaded?.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let width = min(safe.width - 40, 540)
        guard width > 0 else { return }
        let left = safe.midX - width / 2
        let top = max(safe.minY, 20)
        let keyboardY = view.keyboardLayoutGuide.layoutFrame.minY
        let bottom = max(top, min(safe.maxY, keyboardY) - 12)
        let layout = measure(width: width)
        let field = fields?.editors.first(where: \.isFirstResponder)
        let footerTop = bottom - layout.footerHeight
        // If a docked keyboard leaves too little room for both the footer and
        // an editor, keep the footer reachable at the end of the scroll view.
        let editorHeight = fields?.editors.map(\.bounds.height).max() ?? 0
        let pinned = footerTop - top - 12 >= max(44, editorHeight + 24)
        let footerY = layout.contentHeight + 12
        if pinned {
            if layout.footer.superview !== view { view.insertSubview(layout.footer, belowSubview: privacyCover) }
            layout.footer.frame = CGRect(x: left, y: footerTop, width: width, height: layout.footerHeight)
        } else {
            if layout.footer.superview !== scroll { scroll.addSubview(layout.footer) }
            layout.footer.frame = CGRect(x: 0, y: footerY, width: width, height: layout.footerHeight)
        }
        let scrollFrame = CGRect(x: left, y: top, width: width, height: max(0, (pinned ? footerTop - 12 : bottom) - top))
        let shrank = scrollFrame.height < scroll.bounds.height
        let size = CGSize(width: width, height: pinned ? layout.contentHeight : footerY + layout.footerHeight)
        scroll.setFrameKeepingBounce(scrollFrame)
        if scroll.contentSize != size { scroll.contentSize = size }
        layout.content.frame = CGRect(x: 0, y: 0, width: width, height: layout.contentHeight)
        privacyCover.frame = view.bounds
        if shrank { reveal(field, animated: false) }
        if let line = pendingAnnouncement, !covered, display == .editing {
            pendingAnnouncement = nil
            announce(line)
        }
    }

    private func reveal(_ field: UIView?, animated: Bool = true) {
        guard let field, field.isDescendant(of: scroll) else { return }
        scroll.scrollRectToVisible(field.convert(field.bounds, to: scroll).insetBy(dx: 0, dy: -12), animated: animated)
    }

    private func measure(width: CGFloat) -> Measurement {
        if let measurement, measurement.width == width { return measurement }
        redraw()
        let layout = HiringLayout(width: width, category: traitCollection.preferredContentSizeCategory,
                                  scale: max(1, traitCollection.displayScale))
        let content = CatalogReviewContent(layout: layout, names: .init())
        let display = self.display
        let actions = self.actions
        let title = display.canCancel ? String(localized: .Catalog.keyAdd) : String(localized: .Catalog.keySave)
        let header = MenuBox.text(title, PaperSheetStyle.titleFont(layout.category), PaperPalette.ink, width: width, header: true)
        var heading = [header, layout.words(providerName, width: width, style: .headline)]
        if let providerID { heading.append(layout.note(CatalogReviewContent.providerIDLine(providerID), width: width)) }
        var rows: [MenuBox] = [.column(heading, gap: 5, width: width)]
        if display != .unavailable { rows.append(destination(content)) }

        if display == .editing, let fields, let computerName {
            rows += fields.rows(layout, computerName: computerName, openKeyPage: { [weak self] page in
                guard let self, self.actions == actions else { return }
                openURL(page)
            }, choose: { [weak self] in
                guard let self, self.actions == actions else { return }
                chooseFile()
            })
            if flowSave != nil {
                rows.append(layout.note(String(localized: .Catalog.keyEncrypted(computer: computerName))))
            } else {
                rows += [layout.note(String(localized: .Catalog.keyEncryptedNoInstall(computer: computerName))),
                         layout.note(String(localized: .Catalog.keyFlowsCanUse))]
            }
        } else {
            rows += resultRows(display, content: content)
        }

        var footer: [MenuBox] = []
        if display == .editing {
            let check = ownerCheck()
            let saveButton = PaperButton(VerificationWords.save, symbol: check.symbol, style: .init(kind: .primary)) { [weak self] in
                guard let self, self.actions == actions else { return }
                submit()
            }
            self.saveButton = saveButton
            updateSaveButton()
            footer.append(layout.box(saveButton, width: width, height: max(44, saveButton.measuredSize(width: width, category: layout.category).height)))
        } else if case .outcome(.checkable, let checking, let canCheck, _) = display {
            footer.append(content.capsule(checking ? String(localized: .Catalog.pkgCheckingStatus) : String(localized: .Catalog.pkgCheckStatus), primary: true, enabled: canCheck) { [weak self] in
                guard let self, self.actions == actions, open, !covered, navigationController?.topViewController === self,
                       canCheck else { return }
                if let outcome { outcome.checkStatus() } else { flowSave?.checkStatus() }
            })
        } else if case .outcome(_, _, _, true) = display {
            footer.append(content.capsule(String(localized: .Catalog.tryAgain), primary: true) { [weak self] in
                guard let self, self.actions == actions, open, !covered, navigationController?.topViewController === self else { return }
                flowSave?.tryAgain()
            })
        }
        let back = flowSave == nil ? String(localized: .Catalog.keyBackToReview) : String(localized: .Catalog.keyBackToFlow)
        footer.append(content.capsule(display.canCancel ? String(localized: .Catalog.pkgCancel) : back) { [weak self] in
            guard let self, self.actions == actions else { return }
            goBack()
        })
        let body = MenuBox.column(rows, gap: 12, width: width).inset(x: 0, top: 0, bottom: 4, width: width)
        let controls = MenuBox.column(footer, gap: 8, width: width)
        let measured = Measurement(width: width, content: body.make(), contentHeight: body.size.height,
                                   footer: controls.make(), footerHeight: controls.size.height)
        measured.footer.accessibilityIdentifier = "Pinned actions"
        measured.footer.accessibilityElementsHidden = covered
        scroll.addSubview(measured.content)
        view.insertSubview(measured.footer, belowSubview: privacyCover)
        measurement = measured
        return measured
    }

    private func destination(_ content: CatalogReviewContent) -> MenuBox {
        let layout = content.layout
        let width = layout.inside
        func row(_ symbol: String, _ label: String, _ value: String) -> MenuBox {
            content.leading(symbol, width: width, color: PaperPalette.inkSoft) { available in
                if layout.category.isAccessibilityCategory {
                    return .column([layout.note(label, width: available), layout.words(value, width: available)], gap: 4, width: available)
                }
                let left = available * 0.39
                let title = layout.note(label, width: left)
                let details = MenuBox.text(value, PaperText.font(.subheadline, category: layout.category),
                                           PaperPalette.ink, width: available - left - 8, alignment: .right)
                return .positioned([(title, .zero), (details, CGPoint(x: available - details.size.width, y: 0))],
                                   width: available, height: max(title.size.height, details.size.height))
            }.combined("\(label): \(value)")
        }
        var rows: [MenuBox] = []
        if let computerName {
            rows.append(row("desktopcomputer", String(localized: .Catalog.keySaveOn), computerName))
            rows.append(MenuFurnitureLayout.rule(width))
        }
        rows.append(row("square.stack", String(localized: .Catalog.keyRequestedBy), origins.joined(separator: ", ")))
        return CatalogKeyFields.card(.column(rows, gap: 12, width: width)
            .inset(x: layout.cardInset, top: 12, bottom: 12, width: layout.width))
    }

    private func resultRows(_ display: Display, content: CatalogReviewContent) -> [MenuBox] {
        let layout = content.layout
        func message(_ head: String, _ text: String, success: Bool = false) -> MenuBox {
            let color = success ? PaperPalette.moss : PaperPalette.amber
            return CatalogKeyFields.card(content.leading(success ? "checkmark.circle" : "exclamationmark.triangle",
                width: layout.inside, color: color) { width in
                    .column([layout.words(head, width: width, style: .headline), layout.note(text, width: width)], gap: 5, width: width)
                }.inset(x: layout.cardInset, top: 14, bottom: 20, width: layout.width))
        }
        switch display {
        case .editing: return []
        case .sealing: return [layout.note(String(localized: .Catalog.keyPreparing))]
        case .checkingDevice: return [layout.note(VerificationWords.waiting)]
        case .rechecking: return [layout.note(flowSave == nil ? String(localized: .Catalog.keyCheckingReview) : String(localized: .Catalog.keyCheckingFlow))]
        case .sending: return [layout.note(String(localized: .Catalog.keySaving))]
        case .unavailable:
            let unbound = flowSave?.route.bindingIsLive == false
            return [layout.note(outcome == nil && !unbound ? String(localized: .Catalog.keyFormClosed) : String(localized: .Catalog.keySaveGone))]
        case .failed(let failure):
            switch failure {
            case .reviewChanged:
                return [message(String(localized: .Catalog.keyReviewChanged), String(localized: .Catalog.keyReviewChangedNote))]
            case .requestAlreadyStarted:
                return [message(String(localized: .Catalog.keyNotSaved), String(localized: .Catalog.keyOtherSave))]
            case .setupRequired, .changedForm:
                return [message(String(localized: .Catalog.keyNotSaved), String(localized: .Catalog.keyFinishSetup(computer: computerName)))]
            case .connectionUnavailable:
                return [message(String(localized: .Catalog.keyNotSaved), String(localized: .Catalog.keyNotReached(computer: computerName)))]
            case .invalidInput:
                return [message(String(localized: .Catalog.keyNotSaved), String(localized: .Catalog.keyCheckDetails))]
            case .authentication:
                return [message(String(localized: .Catalog.keyNotSaved), String(localized: .Catalog.verifyIncomplete))]
            case .reviewUnavailable:
                return [message(String(localized: .Catalog.keyReviewUnchecked), String(localized: .Catalog.keyReviewUncheckedNote))]
            }
        case .outcome(let outcome, _, _, let canTryAgain):
            switch outcome {
            case .saved(let id):
                let saved = String(localized: .Catalog.keySavedBy(computer: computerName))
                let text = flowSave == nil ? "\(saved) \(String(localized: .Catalog.keySavedReturn))" : saved
                return [message(String(localized: .Catalog.keySaved), text, success: true),
                        layout.note(String(localized: .Catalog.keySavedAs)), CatalogKeyFields.card(layout.words(id, width: layout.inside)
                            .inset(x: layout.cardInset, top: 12, bottom: 12, width: layout.width))]
            case .checkable:
                return [message(String(localized: .Catalog.keySaveUnconfirmed), String(localized: .Catalog.keyMayBeSaved(computer: computerName)))]
            case .unconfirmed where canTryAgain:
                return [message(String(localized: .Catalog.keySaveUnconfirmed), Self.tryAgainSentence(computerName: computerName))]
            case .unconfirmed:
                return [message(String(localized: .Catalog.keySaveUnconfirmed), self.outcome?.unconfirmedMessage ?? String(localized: .Catalog.keyCheckThere))]
            case .notSent:
                return [message(String(localized: .Catalog.keyNotSent), flowSave == nil
                    ? String(localized: .Catalog.keyNotSentReview) : String(localized: .Catalog.keyNotSentFlow))]
            case .refused(let refusal):
                let title = refusal == .exists ? String(localized: .Catalog.keyAlreadySaved) : String(localized: .Catalog.keyNotSaved)
                return [message(title, refusal.sentence(computerName: computerName))]
            }
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        guard open, !covered else { return false }
        goBack()
        return true
    }
}
