import Observation
import SignedKit
import UIKit

/// Opens one consent request by id and keeps reading until its last possible
/// change, including the execution report after an approval.
final class ElicitationScreen: UIViewController, GuardedPageDismissal {
    let elicitationID: String
    let store: ElicitationStore
    let verifiedComputerID: String?
    private let fixtureComputerNames: [String]
    private var computerNames: [String] { store.displayComputerNames(fixtureNames: fixtureComputerNames) }
    private let directory: AgentCreatureDirectory
    private let clock: (() -> Date)?
    private let sandboxOwnerCheck: DeviceOwnerCheck?
    private let factsExpanded: Bool
    private let sealedText: SealedTextEntry?
    private let navigator: ScreenNavigator?
    private let sleep: @MainActor (Duration) async -> Void
    private var sceneState: UIScene.ActivationState

    private let paper = AskPagePaper()
    private let header: AskPageHeader
    private weak var content: UIView?
    private var approvalPage: ApprovalPageView? { content as? ApprovalPageView }
    private var fieldEntry: SealedTextEntry?
    private var showings: Task<Void, Never>?
    private weak var rowsSheet: ApprovalRowsSheet?
    private var recoveryPasskeyBody: RecoveryPasskeyPhoneCardView? { content as? RecoveryPasskeyPhoneCardView }
    private var problem: RecordOpenProblem.Problem?
    private var renderedProblem: RecordOpenProblem.Problem?
    // A bare id can exist on two computers; keep reading the first exact card
    // found instead of switching to another if that card settles.
    private var loadedKey: String?
    private var cardKey: String { verifiedComputerID == nil ? loadedKey ?? elicitationID : elicitationID }
    private var appeared = false
    /// How much of the page the keyboard covers.
    private var keyboardHeight: CGFloat = 0
    private var readTask: Task<Void, Never>?
    private var clockTask: Task<Void, Never>?
    private var observationRevision = 0
    private(set) var screenReconfigurations = 0

    init(elicitationID: String, store: ElicitationStore, verifiedComputerID: String? = nil, computerNames: [String] = [],
         directory: AgentCreatureDirectory = .shared, clock: (() -> Date)? = nil, factsExpanded: Bool = false,
         sealedText: SealedTextEntry? = nil,
         sceneState: UIScene.ActivationState = .foregroundActive, navigator: ScreenNavigator? = nil,
         underSheetHandle: Bool = false, sandboxOwnerCheck: DeviceOwnerCheck? = nil,
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.elicitationID = elicitationID
        self.store = store
        self.verifiedComputerID = verifiedComputerID
        fixtureComputerNames = computerNames
        self.directory = directory
        self.clock = clock
        self.sandboxOwnerCheck = sandboxOwnerCheck
        self.factsExpanded = factsExpanded
        self.sealedText = sealedText
        self.sceneState = sceneState
        self.navigator = navigator
        self.sleep = sleep
        let close = CloseTarget()
        header = AskPageHeader(underSheetHandle: underSheetHandle) { close.screen?.close() }
        super.init(nibName: nil, bundle: nil)
        close.screen = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        paper.clipsToBounds = true
        view.addSubview(paper)
        view.addSubview(header)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        refreshContent()
    }

    @objc private func keyboardMoved(_ notification: Notification) {
        guard let screenFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, let window = view.window else { return }
        let frame = window.screen.coordinateSpace.convert(screenFrame, to: view)
        keyboardHeight = frame.maxY >= view.bounds.maxY ? max(0, view.bounds.maxY - frame.minY) : 0
        view.setNeedsLayout()
        UIView.animate(withDuration: notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25) {
            self.view.layoutIfNeeded()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        appeared = true
        refreshContent()
        openPage()
        recoveryPasskeyBody?.beginPresentation()
        restartReads()
        startClock()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        appeared = false
        observationRevision += 1
        readTask?.cancel()
        readTask = nil
        clockTask?.cancel()
        clockTask = nil
        recoveryPasskeyBody?.endPresentation()
        closeOpenPage()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        let top = safe.top + header.contentHeight
        if let indicator = content as? ApprovalLoadingIndicator {
            // Centre the loading indicator together with its top inset,
            // leaving the system surface above and below.
            let height = header.contentHeight + 20
            let y = (safe.top + view.bounds.height - safe.bottom - height) / 2
            paper.frame = CGRect(x: 0, y: y, width: view.bounds.width, height: height)
            header.safeTop = 0
            header.frame = CGRect(x: 0, y: y, width: view.bounds.width, height: header.contentHeight)
            header.setNeedsLayout()
            indicator.frame = CGRect(x: view.bounds.midX - 10, y: y + header.contentHeight, width: 20, height: 20)
            return
        }
        paper.frame = view.bounds
        header.safeTop = safe.top
        header.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: top)
        header.setNeedsLayout()
        if let scrolling: UIScrollView = (recoveryPasskeyBody as UIScrollView?) ?? approvalPage {
            scrolling.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: max(0, view.bounds.height - top))
            // The keyboard would cover the buttons, and the page couldn't be scrolled far enough to reach them.
            let inset = UIEdgeInsets(top: 0, left: 0, bottom: max(safe.bottom, keyboardHeight), right: 0)
            if scrolling.contentInset != inset {
                scrolling.contentInset = inset
                approvalPage?.revealField()
            }
        } else {
            content?.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: max(0, view.bounds.height - top - safe.bottom))
        }
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        guard sceneState != state else { return }
        sceneState = state
        restartReads()
    }

    private func restartReads() {
        readTask?.cancel()
        readTask = nil
        guard appeared, sceneState == .foregroundActive, approvalPage == nil else { return }
        readTask = Task { [weak self, store, sleep, verifiedComputerID] in
            while !Task.isCancelled, let key = self?.cardKey {
                let result = await store.openRecord(id: key, verifiedComputerID: verifiedComputerID)
                if Task.isCancelled { return }
                guard let delay = self?.didRead(result) else { return }
                await sleep(delay)
            }
        }
    }

    private func didRead(_ result: ElicitationStore.OpenOutcome) -> Duration? {
        switch result {
        case let .found(record):
            loadedKey = record.id
            problem = nil
            refreshContent()
            if approvalPage != nil || Self.isFinal(record) { return nil }
            return .seconds(record.isPending ? 5 : 3)
        case let .gone(computer):
            problem = .gone(computerName: RecordOpenProblem.name(computer, in: computerNames))
        case let .unreachable(computer):
            problem = .unreachable(computerName: RecordOpenProblem.name(computer, in: computerNames))
        case let .unconfirmed(computer):
            problem = .unconfirmed(computerName: RecordOpenProblem.name(computer, in: computerNames))
        }
        refreshContent()
        return .seconds(5)
    }

    private func startClock() {
        clockTask?.cancel()
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.recoveryPasskeyBody?.secondDidChange()
            }
        }
    }

    func refreshContent() {
        // The rules read an ordinary request themselves, and `draw` shows what they say.
        if approvalPage != nil { return }
        observationRevision += 1
        let revision = observationRevision
        let input = withObservationTracking {
            let record = store.record(id: cardKey, verifiedComputerID: verifiedComputerID)
            // The recovery-passkey page resolves its computer with the current pairing when it redraws.
            if record?.isRecoveryPasskeyPhone == true { _ = computerNames }
            return record
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.appeared, self.observationRevision == revision else { return }
                self.refreshContent()
            }
        }
        if input == nil, recoveryPasskeyBody?.preservesOutcome == true { return }
        // The request to make a recovery passkey file has its own page. The shared rules draw every other header.
        header.show(input?.isRecoveryPasskeyPhone == true
            ? AskAsker(title: String(localized: .Elicitations.approvalNeeded), creature: nil, tint: .neutral) : nil)
        if paper.tint != .neutral { paper.tint = .neutral }
        if let record = input {
            // Preserve the generic card's navigation title without adding titles to other cards.
            let hasTitle = !record.isGrantCard && !record.isSandboxEscape && !record.isVaultAccess && !record.isRecoveryPasskeyPhone
                && (record.inputsUnreadable || (!record.isConfigPlan && !record.isSecretUse && !record.isFlowInstallSecrets))
            navigationItem.title = hasTitle ? (record.title ?? String(localized: .Elicitations.consentTitle)) : nil
            if let recoveryPasskeyBody, record.isRecoveryPasskeyPhone, recoveryPasskeyBody.record.id == record.id {
                recoveryPasskeyBody.update(record)
            } else {
                renderedProblem = nil
                install(makeBody(record))
            }
        } else if content == nil || recoveryPasskeyBody != nil || renderedProblem != problem {
            navigationItem.title = nil
            renderedProblem = problem
            if let problem {
                install(AskRecordProblem(problem: problem, record: .approval) { [weak self] in self?.restartReads() })
            } else {
                let spinner = ApprovalLoadingIndicator(style: .medium)
                spinner.sizeToFit()
                spinner.startAnimating()
                spinner.isAccessibilityElement = true
                spinner.accessibilityTraits = .updatesFrequently
                spinner.accessibilityValue = "1"
                install(spinner)
            }
        }
    }

    private func install(_ content: UIView) {
        self.content?.removeFromSuperview()
        self.content = content
        view.insertSubview(content, belowSubview: header)
        openPage()
        view.accessibilityElements = [header, content]
        screenReconfigurations += 1
        view.setNeedsLayout()
    }

    private func makeBody(_ record: ElicitationRecord) -> UIView {
        guard record.isRecoveryPasskeyPhone else {
            return makePage(for: store.deskRequest(for: record), card: record.served)
        }
        // The card's deadlines were written by the clock of the computer that
        // holds it, so every countdown and every "expired" on the page uses
        // that computer's time.
        let clock = clock ?? { [store, computer = record.computer] in store.time(on: computer) }
        return RecoveryPasskeyPhoneCardView(record: record, computerName: { [store, fixtureComputerNames] current in
            RecoveryPasskeyPhoneCard.computer(current.recoveryPasskeyPhone, members: store.secretVaultMembers,
                names: store.displayComputerNames(fixtureNames: fixtureComputerNames))
        }, attempts: store.recoveryPasskeyAttempts,
            clock: clock, authorize: store.canApproveRecoveryPasskey, canDecline: store.canDeclineRecoveryPasskey,
            flow: store.recoveryPasskeyFlow,
            presenter: { [weak self] in self }, close: { [weak self] in self?.closePage() })
    }

    // MARK: A request that the shared rules answer

    private var request: (id: ApprovalDesk.Request, card: ServedCard?)?

    private func makePage(for request: ApprovalDesk.Request, card: ServedCard?) -> UIView {
        self.request = (request, card)
        let entry = sealedText ?? SealedTextEntry()
        fieldEntry = entry
        let page = ApprovalPageView(actions: pageActions, now: store.desk.now, directory: directory, fieldEntry: entry,
                                    ownerCheck: sandboxOwnerCheck ?? .current(), factsExpanded: factsExpanded)
        page.isInSight = { [weak self] in
            guard let self else { return false }
            return appeared && sceneState == .foregroundActive && presentedViewController == nil
        }
        return page
    }

    private var pageActions: ApprovalPageView.Actions {
        .init(tell: { [store] in store.desk.tell($0) },
              openRequest: { [weak self] in self?.openRequest($0) },
              openPermissions: { [navigator] in navigator?.open(.permissions(.holders)) },
              openComputer: { [weak self] in
                  guard let self, let computer = store.desk.showing.needsStanding else { return }
                  navigator?.open(.computer(.computer(computerKey: computer)))
              },
              close: { [weak self] in self?.close() },
              showRows: { [weak self] in self?.showRows(for: $0) })
    }

    /// Opens the request while its page is on the screen, and draws what the rules say about it from then on.
    private func openPage() {
        guard appeared, showings == nil, approvalPage != nil, let request, let fieldEntry else { return }
        store.fixtureComputerNames = fixtureComputerNames
        store.creatures = directory
        store.desk.show(request.id, card: request.card, entry: fieldEntry)
        showings = Task { [weak self, desk = store.desk] in
            for await showing in Observations({ desk.showing }) { self?.draw(showing) }
        }
    }

    private func closeOpenPage() {
        showings?.cancel()
        showings = nil
        if let fieldEntry { store.desk.close(fieldEntry) }
    }

    private func openRequest(_ id: String) {
        guard let computer = request?.id.computer else { return }
        closeOpenPage()
        request = (.init(computer: computer, id: id), nil)
        openPage()
    }

    private func draw(_ showing: ApprovalDriver.Showing) {
        guard let fieldEntry, let request else { return }
        guard store.desk.isHeld(by: fieldEntry) else {
            // The page that stood over this one is gone. This one never left the screen, so nothing else opens its request again.
            if store.desk.isFree { store.desk.show(request.id, card: request.card, entry: fieldEntry) }
            return
        }
        if showing.isBroken {
            let name = store.desk.name(of: request.id.computer)
            // The answer below the list on the sheet could reach the rules that start for the next request, so the sheet goes, too.
            rowsSheet?.show(showing)
            closeOpenPage()
            self.request = nil
            renderedProblem = .notShown(computerName: name)
            return install(AskRecordProblem(problem: .notShown(computerName: name), record: .approval) {})
        }
        guard let page = showing.page, let words = showing.words else { return }
        // When a newer request has taken the place of this one, the page shown again later is the newer one's.
        if let open = store.desk.open, open != request.id { self.request = (open, nil) }
        header.show(asker(page, words))
        approvalPage?.show(showing)
        rowsSheet?.show(showing)
    }

    private func asker(_ page: ApprovalMachine.Page, _ words: ApprovalWords.Page) -> AskAsker {
        let entry = Self.creatureEntry(page.who, directory: directory)
        let asker = AskAsker(title: ApprovalText(now: store.desk.now()).plain(words.head.title), creature: entry?.creature, tint: entry?.tint ?? .neutral)
        if paper.tint != asker.tint { paper.tint = asker.tint }
        return asker
    }

    private func showRows(for option: String) {
        guard presentedViewController == nil else { return }
        let sheet = ApprovalRowsSheet(option: option, actions: pageActions, now: store.desk.now, directory: directory, ownerCheck: sandboxOwnerCheck ?? .current())
        sheet.show(store.desk.showing)
        rowsSheet = sheet
        present(sheet, animated: true)
    }

    private func close() {
        if let recoveryPasskeyBody {
            recoveryPasskeyBody.requestClose()
        } else {
            closePage()
        }
    }

    func attemptedGuardedDismissal() { recoveryPasskeyBody?.requestClose() }

    private func closePage() {
        ScreenNavigator.performClose(navigator) { [weak self] in
            guard let self else { return }
            if let navigationController, navigationController.topViewController === self, navigationController.viewControllers.count > 1 {
                navigationController.popViewController(animated: true)
            } else {
                dismiss(animated: true)
            }
        }
    }

    static func attentionSummary(_ glance: ApprovalGlance, outerExpiry: Int64?, showsComputer: Bool, now: ApprovalMachine.Now)
        -> (asker: String, title: String, question: ApprovalQuestion?, expiresAtMs: Int64?) {
        let words = ApprovalText(now: now)
        let above = words.plain(glance.above)
        // A change that a computer itself reports already begins with the computer's name.
        let isFromComputer = if case .computer = glance.asker { true } else { false }
        let asker = showsComputer && !isFromComputer ? "\(above) · \(words.plain(glance.askedOn ?? glance.place))" : above
        let deadline = glance.expiresAtMs ?? outerExpiry
        switch glance.line {
        case .app(let text): return (asker, words.plain(text), nil, deadline)
        case .card(let text):
            let question: String
            if case let .card(path) = text.at, let paragraphs = glance.card?[path] {
                question = paragraphs.map { $0.map(words.plain).joined(separator: "\n") }.joined(separator: "\n\n")
            } else {
                question = text.text
            }
            return (asker, question, ApprovalQuestion(prompt: question, title: nil, isStructured: false, isSealed: false), deadline)
        }
    }

    static func attentionCreature(_ glance: ApprovalGlance, directory: AgentCreatureDirectory) -> UIImage? {
        guard case let .person(who) = glance.asker else { return nil }
        return creatureEntry(who, directory: directory)?.creature
    }

    private static func creatureEntry(_ who: ApprovalMachine.Who?, directory: AgentCreatureDirectory) -> AgentCreatureDirectory.Entry? {
        switch who {
        case let .fonso(fonso), let .worker(fonso, _): directory.entry(agentID: fonso.id)
        case .quickSession, .program, .notNamed, nil: nil
        }
    }

    static func isFinal(_ record: ElicitationRecord) -> Bool {
        !record.isPending && !ElicitationCardPresentation.awaitsExecution(record)
    }

    private final class CloseTarget { weak var screen: ElicitationScreen? }

    private final class ApprovalLoadingIndicator: UIActivityIndicatorView {
        override var accessibilityLabel: String? {
            get { nil }
            set { super.accessibilityLabel = newValue }
        }
    }

}
