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
    private var bodyView: ApprovalCardBody? { content as? ApprovalCardBody }
    private var grantBody: GrantCardBody? { content as? GrantCardBody }
    /// The page of a request that no vault has to allow first. The shared rules read and answer it, and this screen only draws it.
    private var approvalPage: ApprovalPageView? { content as? ApprovalPageView }
    private var fieldEntry: SealedTextEntry?
    private var showings: Task<Void, Never>?
    private weak var rowsSheet: ApprovalRowsSheet?
    private var recoveryPasskeyBody: RecoveryPasskeyPhoneCardView? { content as? RecoveryPasskeyPhoneCardView }
    private var renderKind: Kind?
    private var problem: RecordOpenProblem.Problem?
    private var renderedProblem: RecordOpenProblem.Problem?
    // A bare id can exist on two computers; keep reading the first exact card
    // found instead of switching to another if that card settles.
    private var loadedKey: String?
    private var cardKey: String { verifiedComputerID == nil ? loadedKey ?? elicitationID : elicitationID }
    private var appeared = false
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
        refreshContent()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        appeared = true
        refreshContent()
        openPage()
        bodyView?.beginPresentation()
        grantBody?.present(in: sceneState)
        restartReads()
        startClock()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if let grantBody {
            // A scene activation during dismissal must not rearm the page.
            // A cancelled swipe gets a new appearance and new controls.
            appeared = false
            grantBody.retire()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        appeared = false
        observationRevision += 1
        readTask?.cancel()
        readTask = nil
        clockTask?.cancel()
        clockTask = nil
        bodyView?.endPresentation()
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
        if let scrolling: UIScrollView = bodyView ?? approvalPage {
            scrolling.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: max(0, view.bounds.height - top))
            let inset = UIEdgeInsets(top: 0, left: 0, bottom: safe.bottom, right: 0)
            if scrolling.contentInset != inset { scrolling.contentInset = inset }
        } else {
            content?.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: max(0, view.bounds.height - top - safe.bottom))
        }
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        guard sceneState != state else { return }
        sceneState = state
        if appeared { grantBody?.present(in: state) }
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
                self?.bodyView?.secondDidChange()
                self?.grantBody?.refreshTime()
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
            let kind = record.map { Kind($0, keepsSpecializedAnswer: store.hasOpenSpecializedAnswer($0)) }
            return (record, record.map(asker), kind)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.appeared, self.observationRevision == revision else { return }
                self.refreshContent()
            }
        }
        if input.0 == nil, recoveryPasskeyBody?.preservesOutcome == true { return }
        header.show(input.1)
        let tint = input.1?.tint ?? .neutral
        if paper.tint != tint { paper.tint = tint }
        if let record = input.0, let kind = input.2 {
            // Preserve the generic card's navigation title without adding titles to other cards.
            navigationItem.title = kind == .generic ? (record.title ?? String(localized: .Elicitations.consentTitle)) : nil
            if let bodyView, renderKind == kind, bodyView.record.id == record.id {
                bodyView.update(record)
            } else if let grantBody, kind == .grant, grantBody.record.id == record.id {
                grantBody.update(record)
            } else {
                renderKind = kind
                renderedProblem = nil
                install(makeBody(record, kind: kind))
            }
        } else if content == nil || renderKind != nil || renderedProblem != problem {
            navigationItem.title = nil
            renderKind = nil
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
        grantBody?.retire()
        self.content?.removeFromSuperview()
        self.content = content
        view.insertSubview(content, belowSubview: header)
        if appeared { grantBody?.present(in: sceneState) }
        openPage()
        view.accessibilityElements = [header, content]
        screenReconfigurations += 1
        view.setNeedsLayout()
    }

    private func makeBody(_ record: ElicitationRecord, kind: Kind) -> UIView {
        let fixtureName = Self.computerName(record, in: fixtureComputerNames)
        // The card's deadlines were written by the clock of the computer that
        // holds it, so every countdown and every "expired" on the page uses
        // that computer's time.
        let clock = clock ?? { [store, computer = record.computer] in store.time(on: computer) }
        return switch kind {
        case .grant:
            GrantCardBody(record: record, store: store, computerName: fixtureName, clock: clock)
        case .secretGrant:
            SecretGrantCardView(store: store, record: record, computerName: fixtureName, directory: directory, clock: clock)
        case .sandbox, .generic:
            makePage(for: store.deskRequest(for: record), card: record.served)
        case .settings:
            ConfigPlanCardView(store: store, record: record, computerName: fixtureName, directory: directory, clock: clock)
        case .secret:
            SecretUseCardView(store: store, record: record, computerName: fixtureName, computerNames: fixtureComputerNames,
                              directory: directory, clock: clock,
                              showVault: { [weak self] in self?.showVault(for: $0) })
        case .flow:
            FlowSecretsCardView(store: store, record: record, computerName: fixtureName, computerNames: fixtureComputerNames,
                                showVault: { [weak self] in self?.showVault(for: $0) },
                                openPermissions: navigator.map { navigator -> () -> Void in { navigator.open(.permissions(.holders)) } },
                                clock: clock)
        case .vaultAccess:
            VaultAccessCardView(store: store, record: record, computerNames: fixtureComputerNames, clock: clock,
                                close: { [weak self] in self?.close() })
        case .recoveryPasskey:
            RecoveryPasskeyPhoneCardView(record: record, computerName: { [store, fixtureComputerNames] current in
                RecoveryPasskeyPhoneCard.computer(current.recoveryPasskeyPhone, members: store.secretVaultMembers,
                    names: store.displayComputerNames(fixtureNames: fixtureComputerNames))
            }, attempts: store.recoveryPasskeyAttempts,
                clock: clock, authorize: store.canApproveRecoveryPasskey, canDecline: store.canDeclineRecoveryPasskey,
                flow: store.recoveryPasskeyFlow,
                presenter: { [weak self] in self }, close: { [weak self] in self?.closePage() })
        }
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
        let fonso: String? = switch page.who {
        case let .fonso(fonso), let .worker(fonso, _): fonso.id
        case .quickSession, .program, .notNamed, nil: nil
        }
        let entry = directory.entry(agentID: fonso)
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

    private func showVault(for model: SecretsViewModel) {
        guard presentedViewController == nil else { return }
        present(SecretsScreen.vaultSheet(model: model, sceneState: sceneState), animated: true)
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
        grantBody?.retire()
        ScreenNavigator.performClose(navigator) { [weak self] in
            guard let self else { return }
            if let navigationController, navigationController.topViewController === self, navigationController.viewControllers.count > 1 {
                navigationController.popViewController(animated: true)
            } else {
                dismiss(animated: true)
            }
        }
    }

    private func asker(_ record: ElicitationRecord) -> AskAsker {
        Self.asker(record, directory: directory, members: store.secretVaultMembers,
                   computerNames: computerNames, forHeader: true)
    }

    private static func asker(_ record: ElicitationRecord, directory: AgentCreatureDirectory,
                              members: SecretVaultMembers, computerNames: [String], forHeader: Bool = false) -> AskAsker {
        if let card = record.permissionCard, card.offersLengths { return card.secretAsker { directory.entry(agentID: $0) } }
        if record.isGrantCard {
            // The grant may apply to several computers. The issuer, not the
            // computer serving this copy, is the one named above the list.
            let issuer = record.permissionCard?.says.first.flatMap { ModuleNames.knownName(for: $0.issuer) }
            return AskAsker(title: issuer.map { String(localized: .Elicitations.whoAsks(name: $0)) } ?? String(localized: .Elicitations.approvalNeeded), creature: nil, tint: .neutral)
        }
        if record.isVaultAccess || record.isRecoveryPasskeyPhone {
            return AskAsker(title: String(localized: .Elicitations.approvalNeeded), creature: nil, tint: .neutral)
        }
        if record.isConfigPlan {
            return AskAsker(title: ConfigPlanCard.fromLine(computer: computerName(record, in: computerNames)), creature: nil, tint: .neutral)
        }
        if record.isSecretUse {
            return SecretUseCard.asker(record, members: members) { directory.entry(agentID: $0) }
        }
        // Plain cards show the computer on its own wrapping line in the body.
        let separateLine = forHeader && Kind(record) == .generic && !record.hasStructuredSections
        let asker = AskAsker.resolve(record, in: directory, computerNames: separateLine ? [] : computerNames)
        if forHeader && record.isSandboxEscape {
            return AskAsker(title: record.askingSession ?? SandboxEscapeCard.headerAgentLine(record.subject, name: record.subject.shownName(in: directory)),
                            creature: asker.creature, tint: asker.tint)
        }
        return asker
    }

    private static func computerName(_ record: ElicitationRecord, in names: [String]) -> String? {
        RecordOpenProblem.name(record.computer, in: names)
    }

    static func attentionSummary(_ record: ElicitationRecord, directory: AgentCreatureDirectory,
                                 members: SecretVaultMembers, computerNames: [String])
        -> (asker: String, title: String, question: ApprovalQuestion?, expiresAtMs: Int64?) {
        let computer = computerName(record, in: computerNames)
        let asker = Self.asker(record, directory: directory, members: members, computerNames: computerNames).title
        let deadline = record.expiresAtMs
        switch Kind(record) {
        case .grant:
            return (asker, record.permissionCard?.attentionLine ?? String(localized: .Elicitations.requestUnreadable), nil, deadline)
        case .secretGrant:
            return (asker, record.permissionCard?.secretsHeading ?? SecretUseCard.heading(itemCount: 1), nil, deadline)
        case .generic:
            let target = computerNames.count > 1
                ? ElicitationCardPresentation.targetComputer(record, names: computerNames, includesModuleByline: true) : nil
            let byline = target.map { "\(asker) · \($0)" } ?? asker
            // A readable media card's bell row shows the card's own typed
            // title and cost, never the served prompt or title.
            if let media = record.spendingMedia {
                let words = SpendingMediaCardWords(card: media, names: BudgetNames(), directory: directory)
                return (byline, words.attentionHeadline, nil, deadline)
            }
            return (byline, record.prompt, ApprovalQuestion(record), deadline)
        case .sandbox:
            return (asker, SandboxEscapeCard.title, nil, deadline)
        case .settings:
            return (asker, ConfigPlanCard.heading(computer: computer), nil, deadline)
        case .secret:
            let items = SecretUseCard.items(record, members: members)
            return (asker, SecretUseCard.heading(record, items: items, computer: computer), nil, SecretUseCard.earliestExpiry(items) ?? deadline)
        case .flow:
            let body = FlowSecretsCard.body(record, members: members)
            return (asker, FlowSecretsCard.heading(body?.flow), nil, body.flatMap(FlowSecretsCard.earliestExpiry) ?? deadline)
        case .vaultAccess:
            let statement = VaultAccessCardPresentation.statement(record)
            let title = statement.map { VaultAccessCardPresentation.title($0).text } ?? VaultAccessCardPresentation.unreadable
            return (asker, title, nil, statement?.expiresAtMillis ?? deadline)
        case .recoveryPasskey:
            let statement = record.recoveryPasskeyPhone
            let name = RecoveryPasskeyPhoneCard.computer(statement, members: members, names: computerNames)
            return (RecoveryPasskeyPhoneCard.sender(name), RecoveryPasskeyPhoneCard.title, nil, statement?.expiresAtMillis ?? deadline)
        }
    }

    /// The picture of who asks, for the bell's one line about a card (`attentionSummary`), which names the same one.
    static func attentionCreature(_ record: ElicitationRecord, directory: AgentCreatureDirectory,
                                  members: SecretVaultMembers) -> UIImage? {
        asker(record, directory: directory, members: members, computerNames: []).creature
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

    private enum Kind {
        case sandbox, generic, settings, secret, flow, vaultAccess, recoveryPasskey, grant, secretGrant

        init(_ record: ElicitationRecord, keepsSpecializedAnswer: Bool = false) {
            if record.permissionCard?.offersLengths == true { self = .secretGrant }
            else if record.isGrantCard { self = .grant }
            else if record.isSandboxEscape { self = .sandbox }
            else if record.isVaultAccess { self = .vaultAccess }
            else if record.isRecoveryPasskeyPhone { self = .recoveryPasskey }
            else if record.inputsUnreadable && !keepsSpecializedAnswer { self = .generic }
            else if record.isConfigPlan { self = .settings }
            else if record.isSecretUse { self = .secret }
            else if record.isFlowInstallSecrets || (keepsSpecializedAnswer && record.kind == ElicitationWireKeys.kindFlowInstall) { self = .flow }
            else { self = .generic }
        }
    }
}
