import Observation
import SignedKit
import UIKit
import UniformTypeIdentifiers

@MainActor
final class BotLinksPageController: UIViewController {
    let route: BotLinksRoute
    private let visits: BotLinkVisits
    private var visit: BotLinksVisit
    private let open: (RootRoute) -> Void
    private let scroll = UIScrollView()
    private let keyboard = KeyboardEdge()
    private var bar: PaperPageTopBar?
    private var titleShown: String?
    private var canvas = UIView()
    private var fields: [KeyTextField] = []
    private weak var tokenButton: UIButton?
    private weak var question: PaperConfirmationController?
    private var drawing: BotLinks.Drawn?
    private var name: SharedSentence?
    private var showIgnored = false
    private var touching = false
    private var touchChange: UInt64 = 0
    private var owesRefresh = false
    private var peopleTouch = BotLinksPeopleTouchGate()
    private var wantsDraw = true
    private var shown = false
    private var returnedFromApproval = false
    private var observation = UUID()
    private var revision: UInt64?
    private var cleared: UInt64 = 0
    private var drawnWidth: CGFloat = 0
    private var drawnSize: UIContentSizeCategory?
    private var pasteGeneration = UUID()
    private var ended = false
    private weak var revealedField: KeyTextField?
    private var revealedHeight: CGFloat?
    private var readout: Readout?

    private struct Readout: Equatable {
        let drawing: BotLinks.Drawn?
        let title: SharedSentence?
        let busy: Bool
        let spinning: UInt64?
        let feedback: BotLinksDriver.Feedback
        let tokenLeft: SharedSentence?
    }

    init(_ route: BotLinksRoute, visits: BotLinkVisits, visit: BotLinksVisit, open: @escaping (RootRoute) -> Void) {
        self.route = route
        self.visits = visits
        self.visit = visit
        self.open = open
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .interactive
        scroll.delaysContentTouches = false
        view.addSubview(scroll)
        scroll.addSubview(canvas)
        keyboard.follow(in: view)
        view.addGestureRecognizer(BotLinksTouch { [weak self] in self?.touch($0) })
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: Self, _) in page.invalidate() }
        observe()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !ended else { return }
        shown = true
        visit.driver.show(visit.token, true)
        if returnedFromApproval { returnedFromApproval = false; visit.driver.returnedFromCard() }
        refresh()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        shown = false
        visit.driver.show(visit.token, false)
        if hasLeftNavigation { leave() }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { leave() }
    }

    private func leave() {
        guard !ended else { return }
        ended = true
        observation = UUID()
        clearFields()
        if route.step == .list { visit.driver.clearTokenWarning() }
        visit.end()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let width = min(max(1, safe.width - 32), 540)
        let category = traitCollection.preferredContentSizeCategory
        let barHeight = bar?.sizeThatFits(CGSize(width: safe.width, height: .greatestFiniteMagnitude)).height ?? 58
        bar?.frame = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: barHeight)
        let keyboardY = keyboard.top
        let bottom = keyboardY > safe.minY + barHeight ? min(keyboardY, safe.maxY) : safe.maxY
        scroll.setFrameKeepingBounce(CGRect(x: safe.minX, y: safe.minY + barHeight, width: safe.width,
                                           height: max(0, bottom - safe.minY - barHeight)))
        if !touching, !fields.contains(where: \.isFirstResponder), wantsDraw || drawnWidth != width || drawnSize != category {
            wantsDraw = false
            drawnWidth = width
            drawnSize = category
            render(width: width, category: category)
        }
        canvas.frame.origin.x = (scroll.bounds.width - canvas.bounds.width) / 2
        revealEditingField(keyboardIsUp: bottom < safe.maxY)
    }

    override func accessibilityPerformEscape() -> Bool { back(); return true }

    private func observe() {
        let id = UUID()
        observation = id
        withObservationTracking {
            _ = visits.homes[route.fonso]
            _ = visit.driver.revision
            _ = visit.driver.available
            _ = visit.driver.progress
            _ = visit.driver.isBusy
            _ = visit.driver.fieldsCleared
            _ = visit.driver.feedback[visit.token]
            _ = visit.driver.tokenLeft
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.observation == id else { return }
                self.observe()
                self.refresh()
            }
        }
    }

    private func refresh() {
        guard !ended else { return }
        if cleared != visit.driver.fieldsCleared {
            cleared = visit.driver.fieldsCleared
            clearFields()
        }
        if touching { owesRefresh = true; return }
        if let computer = visits.homes[route.fonso], visit.driver.fonso.computer.id != computer {
            guard route.step == .list else { closeToList(); return }
            if let next = BotLinksVisit(visits, fonso: route.fonso, name: visit.driver.fonso.name, computer: computer) {
                closeAboveList()
                visit.end()
                visit = next
                if shown { visit.driver.show(visit.token, true) }
                drawing = nil
                revision = nil
                name = nil
                readout = nil
                if scroll.contentOffset != .zero { scroll.setContentOffset(.zero, animated: false) }
                observe()
            } else {
                drawing = nil
                invalidate()
                return
            }
        }
        guard shown || question != nil || route.step == .list else { return }
        let driver = visit.driver
        if revision != driver.revision || drawing == nil {
            let next = driver.draw(route.step.drawing)
            if next == nil, drawing != nil, route.step != .list { closeToList(); return }
            drawing = next
            revision = driver.revision
            if case .page(let list) = next { name = list.title }
            if case .setup(let setup) = next { name = setup.title }
            if name == nil, route.step != .list, case .page(let list) = driver.draw(.page) {
                name = list.rows.first { matches($0.key) }?.name ?? list.title
            }
        }
        let next = Readout(drawing: drawing, title: name, busy: driver.isBusy,
                           spinning: driver.progress?.visit == visit.token ? driver.progress?.number : nil,
                           feedback: driver.feedback[visit.token] ?? .init(), tokenLeft: route.step == .list ? driver.tokenLeft : nil)
        guard next != readout else { return }
        readout = next
        invalidate()
    }

    private func matches(_ key: BotLinks.Key) -> Bool {
        switch (route.step, key) {
        case (.github, .github): true
        case (.chat(let left), .chat(let right)): left == right
        default: false
        }
    }

    func touch(_ held: Bool) {
        touchChange &+= 1
        if held { touching = true; return }
        let change = touchChange
        // UIKit still needs to deliver the button's touch-up to the old drawing.
        Task { @MainActor [weak self] in
            guard let self, touchChange == change else { return }
            touching = false
            if owesRefresh { owesRefresh = false; refresh() }
            if wantsDraw || drawnSize != traitCollection.preferredContentSizeCategory { viewIfLoaded?.setNeedsLayout() }
        }
    }

    private func invalidate() {
        wantsDraw = true
        viewIfLoaded?.setNeedsLayout()
    }

    private func render(width: CGFloat, category: UIContentSizeCategory) {
        let clock = SendingClock()
        let words = CauseText(now: clock.real(), steady: clock.steady())
        let title = name.map(words.string) ?? ""
        if titleShown != title {
            bar?.removeFromSuperview()
            let next = PaperPageTopBar(title: title) { [weak self] in self?.back() }
            bar = next
            view.addSubview(next)
            titleShown = title
            view.setNeedsLayout()
        }
        let driver = visit.driver
        let feedback = driver.feedback[visit.token] ?? .init()
        let layout = BotLinksLayout(width: width, category: category, words: words, busy: driver.isBusy,
                                    spinning: driver.progress?.visit == visit.token ? driver.progress?.number : nil,
                                    feedback: feedback, allowsPersonPress: { [weak self] time in
            self?.peopleTouch.allows(touchBegan: time) == true
        }) { [weak self] button, kind in self?.press(button, kind: kind) }
        var boxes = layout.topNotes()
        if route.step == .list, let left = driver.tokenLeft {
            boxes.append(layout.inline(left))
            boxes.append(layout.plain(String(localized: .SignIns.signInsTitle)) { [weak self] in
                guard let self else { return }
                open(.signIns(.list(computerKey: visit.driver.fonso.computer.id)))
            })
        }
        if let problem = feedback.tokenProblem, feedback.invalidFieldIndex == nil {
            boxes.append(layout.note(problemWords(problem)))
        }
        if let drawing, let code = driver.shownCode(for: visit.token, in: drawing) {
            boxes.append(layout.code(code) { [weak self] in self?.copyCode(code) })
        }
        switch drawing {
        case .page(let list):
            boxes += layout.list(list) { [weak self] step in self?.go(step) }
        case .chat(let chat):
            peopleTouch.drew(chat.people.map(\.key) + (showIgnored ? chat.ignoredPeople.map(\.key) : []))
            boxes += layout.chat(chat, showIgnored: showIgnored) { [weak self] in
                guard let self else { return }
                showIgnored.toggle()
                invalidate()
            }
        case .github(let github): boxes += layout.github(github)
        case .setup(let setup):
            let count = setup.steps.reduce(0) { $0 + $1.fields.count }
            if count == 0 { clearFields(); fields.removeAll() }
            boxes += layout.setup(setup) { field, index, available in
                tokenField(field, index: index, width: available, words: words, feedback: feedback)
            }
        default: boxes.append(layout.reading())
        }
        let oldOffset = scroll.contentOffset.y
        let body = MenuBox.column(boxes, gap: 12, width: width).inset(top: 6, bottom: 24)
        canvas.removeFromSuperview()
        canvas = body.make()
        canvas.frame = CGRect(origin: .zero, size: body.size)
        scroll.addSubview(canvas)
        scroll.contentSize = CGSize(width: scroll.bounds.width, height: body.size.height)
        let offset = min(oldOffset, max(0, body.size.height - scroll.bounds.height))
        if scroll.contentOffset.y != offset { scroll.contentOffset.y = offset }
        tokenButton = submitButton(in: canvas)
        updateTokenButton()
    }

    private func tokenField(_ descriptor: BotLinks.Setup.Step.Field, index: Int, width: CGFloat, words: CauseText,
                            feedback: BotLinksDriver.Feedback) -> MenuBox {
        let category = traitCollection.preferredContentSizeCategory
        let label = words.string(descriptor.name)
        if index == fields.count {
            let field = KeyTextField(label, secure: true)
            field.returnKeyType = .done
            field.addTarget(self, action: #selector(startedEditing), for: .editingDidBegin)
            field.addTarget(self, action: #selector(updateTokenButton), for: .editingChanged)
            field.addTarget(self, action: #selector(endedEditing), for: [.editingDidEnd, .editingDidEndOnExit])
            fields.append(field)
        }
        let field = fields[index]
        field.isEnabled = true
        field.accessibilityLabel = label
        field.accessibilityLanguage = descriptor.name.language
        field.placeholder = words.string(descriptor.place)
        let bodyFont = PaperText.font(.subheadline, category: category)
        let font = PaperText.font(.footnote, category: category, weight: .semibold)
        field.font = bodyFont
        let paste = String(localized: .Pairing.pasteCode)
        let pasteWidth = min(width / 2, ceil(PaperText.size(paste, font: font, width: width / 2).width) + 22)
        let height = max(44, ceil(bodyFont.lineHeight) + 16)
        let fieldBox = MenuBox(size: CGSize(width: width, height: height)) { [weak self, weak field] in
            let view = UIView()
            if let field {
                view.addSubview(field)
                field.frame = CGRect(x: 12, y: 0, width: max(1, width - pasteWidth - 14), height: height)
            }
            let button = BotLinksPasteControl { [weak self, weak field] in
                guard let self, let field, shown, !ended, !visit.driver.isBusy else { return nil }
                let generation = pasteGeneration
                return { [weak self, weak field] value in
                    guard let self, let field, shown, !ended, pasteGeneration == generation, !visit.driver.isBusy,
                          fields.contains(where: { $0 === field }), field.window != nil else { return }
                    field.text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    updateTokenButton()
                }
            }
            button.frame = CGRect(x: width - pasteWidth, y: 3, width: max(1, pasteWidth - 3), height: height - 6)
            view.addSubview(button)
            return view
        }.card(.init(radius: 12, fill: PaperPalette.paper, border: .init(width: 1, color: PaperPalette.hairline)))
        var parts = [MenuBox.text(label, font, PaperPalette.inkSoft, width: width), fieldBox]
        if feedback.invalidFieldIndex == index, let problem = feedback.tokenProblem {
            parts.append(MenuBox.text(problemWords(problem), font, PaperPalette.warning, width: width))
        }
        return .column(parts, gap: 5, width: width)
    }

    private func problemWords(_ problem: BotTokenDeposit) -> String {
        switch problem {
        case .refused(let cause): cause.sentence(computerName: visit.driver.fonso.computer.name)
        case .setupRequired: String(localized: .Catalog.keyFinishSetup(computer: visit.driver.fonso.computer.name))
        case .notSent: String(localized: .Catalog.keyNotReached(computer: visit.driver.fonso.computer.name))
        case .unconfirmed: String(localized: .Catalog.keyMayBeSaved(computer: visit.driver.fonso.computer.name))
        case .invalidInput, .invalidField: String(localized: .Catalog.keyCheckDetails)
        case .saved: ""
        }
    }

    private func submitButton(in view: UIView) -> UIButton? {
        if view.accessibilityIdentifier == "bot-links-token-submit" { return view as? UIButton }
        return view.subviews.lazy.compactMap { self.submitButton(in: $0) }.first
    }

    private var canSave: Bool {
        !visit.driver.isBusy && !fields.isEmpty && fields.allSatisfy {
            $0.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
    }

    @objc private func updateTokenButton() {
        tokenButton?.isEnabled = canSave
        tokenButton?.alpha = canSave || visit.driver.progress?.visit == visit.token ? 1 : 0.35
    }

    @objc private func startedEditing() { view.setNeedsLayout() }

    @objc private func endedEditing() {
        if wantsDraw { view.setNeedsLayout() }
    }

    private func revealEditingField(keyboardIsUp: Bool) {
        guard keyboardIsUp, let field = fields.first(where: \.isFirstResponder), let line = field.superview,
              scroll.bounds.height > 0 else { revealedField = nil; revealedHeight = nil; return }
        guard revealedField !== field || revealedHeight != scroll.bounds.height else { return }
        revealedField = field
        revealedHeight = scroll.bounds.height
        var target = line.convert(line.bounds, to: scroll).insetBy(dx: 0, dy: -10)
        if let tokenButton {
            let both = target.union(tokenButton.convert(tokenButton.bounds, to: scroll).insetBy(dx: 0, dy: -10))
            if both.height <= scroll.bounds.height { target = both }
        }
        scroll.scrollRectToVisible(target, animated: false)
    }

    private func clearFields() {
        pasteGeneration = UUID()
        for field in fields { field.text = nil; field.resignFirstResponder() }
        updateTokenButton()
    }

    private func copyCode(_ code: BotLinks.Code) {
        guard let drawing, code == visit.driver.shownCode(for: visit.token, in: drawing) else { return }
        let left = Double(code.until - SendingClock().steady()) / 1_000
        guard left > 0 else { return }
        UIPasteboard.general.setItems([[UTType.plainText.identifier: code.code]],
                                     options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(left)])
    }

    private func press(_ button: BotLinks.Button, kind: BotLinksLayout.PressKind) {
        guard shown, navigationController?.topViewController === self else { return }
        let origin = BotLinksDriver.Origin(visit: visit.token, drawing: route.step.drawing, number: button.number)
        if kind == .token, case .connect(let service) = route.step {
            guard canSave else { return }
            view.endEditing(true)
            visit.driver.pressToken(origin, service: service, values: fields.map { $0.text ?? "" })
            return
        }
        switch visit.driver.press(origin, browsing: kind == .browse) {
        case .ask(let prompt): ask(prompt)
        case .setup(let service): go(.connect(service))
        case .card(let id):
            returnedFromApproval = true
            open(.elicitation(.init(elicitationID: id, verifiedComputerID: visit.driver.fonso.computer.id)))
        case nil: break
        }
    }

    private func ask(_ prompt: BotLinks.Question) {
        guard presentedViewController == nil else { return }
        let words = CauseText()
        let action = PaperConfirmationContent.Prompt(title: words.string(prompt.title), message: words.string(prompt.text),
             confirmTitle: words.string(prompt.yes.label), confirmSymbol: prompt.yes.checks ? DeviceOwnerCheck.current().symbol : nil,
             cancelTitle: words.string(prompt.no), kind: prompt.yes.look == .danger ? .danger : .primary)
        let visitToken = visit.token
        let sheet = PaperConfirmationController(action) { [weak self] in
            guard let self, visit.token == visitToken, navigationController?.topViewController === self else { return }
            _ = visit.driver.press(.init(visit: visitToken, drawing: route.step.drawing, number: prompt.yes.number))
        }
        question = sheet
        sheet.present(from: self)
    }

    private func go(_ step: BotLinksRoute.Step) { open(.botLinks(.init(fonso: route.fonso, step: step))) }

    private func closeToList() {
        guard let nav = navigationController else { return }
        question?.dismiss(animated: false)
        if let list = nav.viewControllers.reversed().compactMap({ $0 as? BotLinksPageController }).first(where: {
            $0.route.fonso == route.fonso && $0.route.step == .list
        }) {
            if nav.topViewController !== list { nav.popToViewController(list, animated: true) }
        } else if nav.topViewController === self {
            nav.popViewController(animated: true)
        }
    }

    private func closeAboveList() {
        guard let nav = navigationController, nav.topViewController !== self else { return }
        for case let page as BotLinksPageController in nav.viewControllers where page.route.fonso == route.fonso {
            page.question?.dismiss(animated: false)
        }
        nav.popToViewController(self, animated: false)
    }

    private func back() { navigationController?.popViewController(animated: true) }
}

/// UIKit supplies the pasted value only for the field whose Paste control was used.
@MainActor
private final class BotLinksPasteControl: UIView {
    typealias Paste = @MainActor @Sendable (String) -> Void

    private let startPaste: () -> Paste?

    init(startPaste: @escaping () -> Paste?) {
        self.startPaste = startPaste
        super.init(frame: .zero)
        pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
        let config = UIPasteControl.Configuration()
        config.baseForegroundColor = PaperPalette.info
        config.baseBackgroundColor = PaperPalette.paper
        config.cornerStyle = .capsule
        config.displayMode = .labelOnly
        let paste = UIPasteControl(configuration: config)
        paste.target = self
        addSubview(paste)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        subviews.first?.frame = bounds
    }

    override func paste(itemProviders: [NSItemProvider]) {
        guard let finish = startPaste(), let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return }
        _ = provider.loadObject(ofClass: NSString.self) { value, _ in
            guard let text = value as? String else { return }
            Task { @MainActor in finish(text) }
        }
    }
}
