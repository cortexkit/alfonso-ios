import SignedKit
import UIKit

/// One paired computer's status, alert preferences and removal action.
final class ComputerScreen: ComputerVersionPage {
    private struct Copy: Equatable {
        /// Nil for a computer without a name.
        let name: String?
        let title: String
        let state: ComputerStatus.State?
        let line: String
        let holdsFonsos: Bool
        let connection: String?
        let version: AllComputers.CortexKitRow?
        /// The computer answers, and over which connection is still being asked.
        let awaitsConnection: Bool
        let hasNewIdentity: Bool
        let alertsOn: Bool
        let canRemove: Bool
        let canRemoveFromAccount: Bool
        let operationsSummary: String?
        let proofState: String?
        let phoneFingerprint: String?
        let showsProofCommand: Bool
        let comingBack: ComputerReturn?
        let devices: DeviceRules.Section?
        let askAgain: ApprovalStanding.AskAgain?
        let devicePending: ComputerDevicesVisit.Row?
        let deviceOutcome: ComputerDevicesVisit.Banner?
        let deviceQuestion: ComputerDevicesVisit.Confirmation?
        let isRemoving: Bool
    }

    private let computerKey: String
    private let model: ComputersModel
    private let attention: AttentionModel
    private let readSnapshot: (() async -> ComputerConnectionSnapshot)?
    private let savedRemovalAvailable: () -> Bool
    private let removeFromPairings: () async -> Void
    private let currentPairing: () -> PushPairingLifetime?
    private let pairAgain: () -> Void
    private var snapshot: ComputerConnectionSnapshot
    private var snapshotIsRead: Bool
    private var snapshotTask: Task<Void, Never>?
    private let operations: PhoneOperationsVisit?
    private let openOperations: (PhoneOperationsRoute) -> Void
    private let openFolders: ((FolderApprovalsRoute) -> Void)?
    private let openComputerParts: () -> Void
    private let proof: OwnProofVisit?
    private let appAttestSupported: Bool
    private let loadPhoneFingerprint: () async -> String?
    private let makeQRPairing: () -> QRPairingModel?
    private let hasNewIdentity: () -> Bool
    private let copyText: (String) -> Void
    private var phoneFingerprint: String?
    /// The command stands behind a question of its own: only a computer
    /// without the Alfonso app, such as a server, needs it.
    private var showsProofCommand = false
    private var fingerprintTask: Task<Void, Never>?
    private(set) weak var pairingScanner: QRPairingController?
    private let comingBack: ComputerReturnVisit?
    private let openPlace: (TroublePlace) -> Void
    private weak var partsSheet: ComputerPartsSheet?
    private let showsAlerts: Bool
    private let canRemoveFromAccount: () -> Bool
    private let openRemoval: OpenComputerRemoval?
    /// Takes back the approval of a computer that hasn't joined the account yet. False for every other one.
    private let takesBack: (_ over: UIViewController, _ hasJoined: @escaping () -> Void) -> Bool
    private let devices: ComputerDevicesVisit?
    private let standings: ApprovalStandings?
    private let standingPage = UUID()
    private let removalMessage: (String) -> Void
    private var removingFromPhone = false
    private var leftPage = false
    private weak var deviceQuestionSheet: PaperConfirmationController?
    private var shownQuestion: DeviceRules.Ticket?
    private var announcedOutcome: DeviceRules.Ticket?

    convenience init(computerKey: String, model: ComputersModel, attention: AttentionModel,
                     environment: AppEnvironment, navigator: ScreenNavigator, pairAgain: @escaping () -> Void,
                     openPlace: @escaping (TroublePlace) -> Void = { _ in }, openRemoval: OpenComputerRemoval? = nil,
                     openComputerParts: @escaping () -> Void = {}) {
        let source = environment.computerClients.first { $0.computer.id == computerKey }
        let name = environment.computerDisplayNames.label(for: computerKey)
            ?? model.computers.first { $0.key == computerKey }?.name
        let pages = environment.pages
        let operations = pages.phoneOperations ? PhoneOperationsVisit(computerName: name, client: source?.client) : nil
        self.init(computerKey: computerKey, model: model, attention: attention,
                  readSnapshot: { await environment.computerClients.first {
                      $0.computer.id == computerKey
                  }?.client.connectionSnapshot() ?? .disconnected },
                  canRemove: { pages.account && Self.canRemove(computerKey: computerKey, saved: PairedComputerList.load()) },
                  remove: { await environment.removePairedComputer(key: computerKey) },
                  currentPairing: { PushSenderKeyStore.current.pairingLifetime(forComputer: computerKey) }, pairAgain: pairAgain, close: navigator.close,
                  operations: operations, openOperations: { navigator.open(.phoneOperations($0)) },
                  openFolders: pages.account ? { navigator.open(.folderApprovals($0)) } : nil,
                  proof: pages.account ? OwnProofVisit(computerName: name ?? String(localized: .Computers.theComputerFirst), client: source?.client) : nil,
                  versions: environment.computerVersions(for: model), openComputerParts: openComputerParts,
                  appAttestSupported: pages.account && AppleAppAttestService().isSupported,
                  makeQRPairing: { [environment] in
                      guard pages.account, let client = environment.computerClients.first?.client else { return nil }
                      return QRPairingModel(dialer: environment.qrPairingDialer(),
                          accountRows: { try await client.accountDevices() },
                          paired: { PairedComputerList.load() },
                          save: { computer in await environment.addPairedComputer(computer) },
                          reconnectAfterProof: { computerID in
                              await environment.reconnectAfterProof(computerID: computerID)
                          })
                  },
                  comingBack: ComputerReturnVisit(computer: name ?? HiringWords.unnamedComputer, connection: source?.client as? any RestoreConnection),
                  openPlace: openPlace, showsAlerts: pages.phone,
                  canRemoveFromAccount: { RemoveComputerOffer.allowed(in: environment) }, openRemoval: openRemoval,
                  takesBack: { environment.takesBack(computerKey, over: $0, hasJoined: $1, close: navigator.close) },
                  devices: environment.devicesVisit(for: computerKey, name: name ?? HiringWords.unnamedComputer),
                  standings: ConfigConsentKeyRegistry.shared.approvalStandings,
                  removalMessage: { environment.toasts.show($0) })
    }

    init(computerKey: String, model: ComputersModel, attention: AttentionModel,
         snapshot: ComputerConnectionSnapshot = .disconnected,
         readSnapshot: (() async -> ComputerConnectionSnapshot)? = nil, canRemove: @escaping () -> Bool,
         remove: @escaping () async -> Void = {}, currentPairing: @escaping () -> PushPairingLifetime? = { nil },
         pairAgain: @escaping () -> Void = {},
         close: @escaping () -> Void = {}, clock: MenuPageClock = MenuPageClock(),
         operations: PhoneOperationsVisit? = nil, openOperations: @escaping (PhoneOperationsRoute) -> Void = { _ in },
         openFolders: ((FolderApprovalsRoute) -> Void)? = nil, proof: OwnProofVisit? = nil,
         versions: ComputerVersions? = nil, openComputerParts: @escaping () -> Void = {},
         appAttestSupported: Bool = AppleAppAttestService().isSupported,
         phoneFingerprint: String? = nil,
         loadPhoneFingerprint: @escaping () async -> String? = { await QRPairingModel.phoneFingerprint() },
         makeQRPairing: @escaping () -> QRPairingModel? = { nil },
         comingBack: ComputerReturnVisit? = nil, openPlace: @escaping (TroublePlace) -> Void = { _ in },
         hasNewIdentity: (() -> Bool)? = nil,
         copyText: @escaping (String) -> Void = { TextCopyDestination().copy($0) }, showsAlerts: Bool = true,
         canRemoveFromAccount: @escaping () -> Bool = { false }, openRemoval: OpenComputerRemoval? = nil,
         takesBack: @escaping (UIViewController, @escaping () -> Void) -> Bool = { _, _ in false }, devices: ComputerDevicesVisit? = nil, standings: ApprovalStandings? = nil,
         removalMessage: @escaping (String) -> Void = { _ in }) {
        self.computerKey = computerKey
        self.model = model
        self.attention = attention
        self.snapshot = snapshot
        self.readSnapshot = readSnapshot
        snapshotIsRead = readSnapshot == nil
        savedRemovalAvailable = canRemove
        removeFromPairings = remove
        self.currentPairing = currentPairing
        self.pairAgain = pairAgain
        self.operations = operations
        self.openOperations = openOperations
        self.openFolders = openFolders
        self.openComputerParts = openComputerParts
        self.proof = proof
        self.appAttestSupported = appAttestSupported
        self.phoneFingerprint = phoneFingerprint
        self.loadPhoneFingerprint = loadPhoneFingerprint
        self.makeQRPairing = makeQRPairing
        self.comingBack = comingBack
        self.openPlace = openPlace
        self.hasNewIdentity = hasNewIdentity ?? { ComputerMachineIDs.changed().contains(computerKey) }
        self.copyText = copyText
        self.showsAlerts = showsAlerts
        self.canRemoveFromAccount = canRemoveFromAccount
        self.openRemoval = openRemoval
        self.takesBack = takesBack
        self.devices = devices
        self.standings = standings
        self.removalMessage = removalMessage
        super.init(versions: versions, clock: clock)
        self.close = close
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 16 }
    override var bottomPadding: CGFloat { 16 }
    override var sides: CGFloat { 16 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 16
        setBar(copy.title)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        leftPage = false
        operations?.appear(self)
        proof?.appear(self)
        comingBack?.appear(self)
        devices?.appear(self)
        standings?.front(standingPage, computer: computerKey, page: .computer)
        loadFingerprintIfNeeded()
        followConnection()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateDeviceQuestion()
    }

    private func followConnection() {
        guard let readSnapshot, snapshotTask == nil else { return }
        snapshotTask = Task { [weak self] in
            while !Task.isCancelled {
                let current = await readSnapshot()
                guard !Task.isCancelled else { break }
                self?.snapshot = current
                self?.snapshotIsRead = true
                self?.refresh()
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        standings?.front(standingPage)
        if presentedViewController == nil || isMovingFromParent {
            leftPage = true
            devices?.disappear(self)
        }
        operations?.disappear(self)
        proof?.disappear(self)
        comingBack?.disappear(self)
        fingerprintTask?.cancel()
        fingerprintTask = nil
        snapshotTask?.cancel()
        snapshotTask = nil
        // It may be another connection at the next visit. Until it's read again, only its line is kept free.
        if readSnapshot != nil {
            snapshot = .disconnected
            snapshotIsRead = false
        }
    }

    private var copy: Copy {
        let status = model.computers.first { $0.key == computerKey }
        return Copy(name: status?.name, title: status?.title ?? String(localized: .Computers.theComputerFirst), state: status?.state,
            line: status?.line(alertsOff: false, now: now) ?? String(localized: .Computers.foldersChecking),
            holdsFonsos: (status?.agentCount ?? 0) > 0, connection: ComputerConnectionPresentation.line(snapshot),
            version: versions?.pages?.computers[computerKey]?.cortexkit,
            awaitsConnection: !snapshotIsRead && status?.state == .answering,
            hasNewIdentity: hasNewIdentity(),
            alertsOn: !attention.muted.contains(computerKey), canRemove: savedRemovalAvailable(),
            canRemoveFromAccount: openRemoval != nil && canRemoveFromAccount(),
            operationsSummary: PhoneOperationsCopy.summary(operations?.answer),
            proofState: proof?.answer?.state, phoneFingerprint: phoneFingerprint,
            showsProofCommand: showsProofCommand, comingBack: comingBack?.page, devices: devices?.section,
            askAgain: standings?.owners[computerKey]?.askAgain,
            devicePending: devices?.pendingRow, deviceOutcome: devices?.outcome, deviceQuestion: devices?.confirmation,
            isRemoving: removingFromPhone)
    }

    override func renderToken() -> MenuRenderToken { MenuRenderToken(copy) }

    override func refresh() {
        super.refresh()
        updateDeviceQuestion()
        if let outcome = devices?.outcome, announcedOutcome != outcome.ticket, viewIfLoaded?.window != nil, !leftPage {
            announcedOutcome = outcome.ticket
            UIAccessibility.post(notification: .announcement, argument: CauseText(now: now).attributed(outcome.line))
        }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let copy = copy
        setBar(copy.title)
        followParts(copy.comingBack?.run)
        let inside = width - 32
        let headline = PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded)
        let detail = PaperText.font(.footnote, category: category)
        func text(_ content: String) -> MenuBox { .text(content, detail, PaperPalette.inkSoft, width: inside, bodyLeading: true) }
        let style = PaperSurface.Style.warm(radius: 18)
        func card(_ boxes: [MenuBox]) -> MenuBox {
            MenuBox.column(boxes, gap: 12).inset(x: 16, top: 16, bottom: 16, width: width).card(style)
        }
        var status = [MenuBox.text(copy.line, headline, PaperPalette.ink, width: inside)]
        if let connection = copy.connection {
            status.append(text(connection))
        } else if copy.awaitsConnection {
            // Its line is kept free, so nothing below it moves when the answer comes.
            status.append(MenuBox(size: text(String(localized: .Settings.viaLocalNetwork)).size) { UIView() })
        }
        // Pairing again takes the computer's identity anew, without removing it first.
        if copy.hasNewIdentity, copy.state != .unpaired {
            status.append(.text(String(localized: .Computers.identityChanged(computer: copy.name)),
                detail, PaperPalette.brick, width: inside, bodyLeading: true))
        }
        // A new computer that waits for “Continue” has nothing older to show, and trying again wouldn't help.
        if case let .notAnswering(_, absence) = copy.state, absence != .awaitsContinue {
            if let why = ComputerAbsenceWords.explanation(absence, computer: copy.title) { status.append(text(why)) }
            status.append(text(String(localized: .Computers.bellComputerShowsLast)))
            status.append(.capsule(String(localized: .Computers.tryAgain), font: PaperText.font(.footnote, category: category, weight: .semibold, design: .rounded),
                                   width: inside, compact: true) { [weak self] in self?.attention.onRetry?() })
            if absence == .closesUnanswered {
                status.append(.capsule(String(localized: .Computers.pairAgain), font: PaperText.font(.footnote, category: category, weight: .semibold, design: .rounded),
                                       width: inside, compact: true) { [weak self] in self?.pairAgain() })
            }
        }
        // Its computer answers, so there is nothing to try again.
        if copy.state == .unconfirmed || copy.state == .comingBack, copy.holdsFonsos {
            status.append(text(String(localized: .Computers.bellComputerShowsLast)))
        }
        // Nor is there anything to try again with one that doesn't know this
        // phone any more: it closes every connection until they are paired.
        if copy.state == .unpaired {
            status.append(text(EndedPairingWords.wayBack(copy.name)))
            if copy.holdsFonsos { status.append(text(String(localized: .Computers.bellComputerShowsLast))) }
            status.append(.capsule(String(localized: .Computers.pairAgain), font: PaperText.font(.footnote, category: category, weight: .semibold, design: .rounded),
                                   width: inside, compact: true) { [weak self] in self?.pairAgain() })
        }
        let alerts = alertToggle(isOn: copy.alertsOn, font: headline, width: inside)
        let explanation = text(String(localized: .Computers.computerAlertsText(name: copy.name)))
        let statusCard = card(status)
        let statusBlock = status.count == (copy.awaitsConnection ? 2 : 1) ? statusCard.combined(copy.line) : statusCard
        var result = [statusBlock]
        if let one = copy.version {
            let layout = ComputerVersionLayout(width: width, category: category, words: .init(now: now))
            result.append(layout.disclosure(one.title, below: one.below?.says, tone: one.below?.tone,
                                            version: one.version, open: openComputerParts))
        }
        if let asks = copy.askAgain, let words = try? ApprovalStanding.onItsPage(asks, words: .onThisDevice(computer: copy.name ?? "")) {
            result.append(Self.approvalStandingCard(asks, words: words, width: width, category: category) { [weak self] in
                guard let self, !leftPage else { return }
                standings?.owners[computerKey]?.pressAskAgain()
            })
        }
        if let page = copy.comingBack {
            let layout = ComputerReturnLayout(width: width, category: category)
            if let run = page.run { result.append(layout.card(run) { [weak self] in self?.openParts() }) }
            result += layout.tasks(page, tick: { [comingBack] in comingBack?.tick($0, $1) }, open: openPlace)
        }
        let offersNothing = copy.state == .unconfirmed
        if appAttestSupported, offersNothing || copy.proofState == "none", copy.state != .unpaired {
            result.append(proofCard(name: copy.name, offersNothing: offersNothing, category: category, font: headline, detailFont: detail, width: width))
        }
        if showsAlerts { result.append(card([alerts, explanation])) }
        if let openFolders {
            result.append(FolderApprovalLayout.disclosure(width: width, category: category) { [computerKey] in
                openFolders(FolderApprovalsRoute(computerKey: computerKey))
            }.card(style))
        }
        if let operations {
            let copy = PhoneOperationsCopy.Row(title: .init(PhoneOperationsCopy.row), status: copy.operationsSummary)
            let entry = PhoneOperationsListLayout.Entry(row: copy) { [openOperations] in
                openOperations(PhoneOperationsRoute(visit: operations))
            }
            result.append(PhoneOperationsListLayout.row(entry, width: width, category: category).card(style))
        }
        if let section = copy.devices {
            let layout = ComputerDevicesLayout(width: width, category: category, now: now)
            result += layout.boxes(section, pending: copy.devicePending, outcome: copy.deviceOutcome?.line) { [weak self] key, row in
                self?.pressDevice(key, row: row, rename: section.rename)
            }
        }
        if copy.canRemove {
            let label = String(localized: .Computers.removeFromPhone)
            if copy.canRemoveFromAccount, let words = RemoveComputerOffer.word(.text), let button = RemoveComputerOffer.word(.button) {
                let remove = MenuBox.capsule(label, font: headline, width: inside, destructive: true, fullWidth: true, enabled: !copy.isRemoving) { [weak self] in
                    self?.confirmRemoval()
                }.waiting(copy.isRemoving)
                let removeFromAccount = MenuBox.capsule(button.text, font: headline, width: inside, destructive: true, fullWidth: true) { [weak self] in
                    self?.confirmAccountRemoval()
                }.speaking(button.language)
                result.append(card([remove, text(words.text).speaking(words.language), removeFromAccount]))
            } else {
                let remove = MenuBox.capsule(label, font: headline, width: inside, destructive: true, fullWidth: true) {}.waiting(copy.isRemoving)
                result.append(card([remove]).action(label, enabled: !copy.isRemoving) { [weak self] in
                    self?.confirmRemoval()
                })
            }
        }
        return result
    }

    static func approvalStandingCard(_ asks: ApprovalStanding.AskAgain, words: ApprovalStanding.AskAgainWords,
                                    width: CGFloat, category: UIContentSizeCategory, press: @escaping () -> Void) -> MenuBox {
        let inside = max(1, width - 32)
        let headline = PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded)
        let detail = PaperText.font(.footnote, category: category)
        let sentence = CauseText(now: .now)
        func text(_ line: SharedSentence) -> MenuBox {
            .text(sentence.string(line), detail, PaperPalette.inkSoft, width: inside, bodyLeading: true).speaking(line.language)
        }
        let heading = MenuBox.text(sentence.string(words.note.title), headline, PaperPalette.ink, width: inside, header: true)
            .speaking(words.note.title.language)
        var rows = [heading]
        if let line = words.note.line { rows.append(text(line)) }
        let button = sentence.string(words.askAgain)
        let label = MenuBox.text(button, headline, PaperPalette.paper, width: inside - 28, alignment: .center)
            .inset(x: 14, top: 10, bottom: 10)
        rows.append(label.card(.init(radius: label.size.height / 2, fill: PaperPalette.ink, border: .init(width: 0, color: .clear)))
            .action(button, enabled: asks.canPress, perform: press)
            .waiting(asks.isUnderWay).speaking(words.askAgain.language))
        if let failure = words.failed { rows.append(text(failure)) }
        return MenuBox.column(rows, gap: 12).inset(x: 16, top: 16, bottom: 16, width: width).card(.warm(radius: 18))
    }

    private func pressDevice(_ key: UInt64, row: ComputerDevicesVisit.Row, rename: DeviceRules.Rename?) {
        guard let devices, presentedViewController == nil else { return }
        if row == .rename, let rename {
            let sheet = ComputerRenameSheet(rename) { [weak devices] name in devices?.press(key, row: row, name: name) }
            present(sheet, animated: true)
        } else {
            devices.press(key, row: row)
            updateDeviceQuestion()
        }
    }

    private func updateDeviceQuestion() {
        guard let devices else { return }
        guard let question = devices.confirmation else {
            if let sheet = deviceQuestionSheet, !sheet.isBeingDismissed { sheet.dismiss(animated: true) }
            shownQuestion = nil
            return
        }
        guard question.ticket != shownQuestion, presentedViewController == nil, !leftPage,
              viewIfLoaded?.window != nil else { return }
        shownQuestion = question.ticket
        let sheet = PaperConfirmationController(ComputerDevicesLayout.prompt(question.words), regularForm: Self.confirmationForm) { [weak devices] in
            devices?.confirm(question.ticket, yes: true)
        }
        sheet.onCancel = { [weak devices] in devices?.confirm(question.ticket, yes: false) }
        deviceQuestionSheet = sheet
        sheet.present(from: self)
    }

    private func openParts() {
        guard presentedViewController == nil, let run = comingBack?.page?.run else { return }
        let sheet = ComputerPartsSheet(run)
        partsSheet = sheet
        present(sheet, animated: true)
    }

    /// The open sheet goes on with the restore, and closes when the computer has nothing more to say about it.
    private func followParts(_ run: ComputerReturn.Run?) {
        guard let partsSheet, !partsSheet.isBeingDismissed else { return }
        if let run { partsSheet.show(run) } else { partsSheet.dismiss(animated: true) }
    }

    private func loadFingerprintIfNeeded() {
        guard appAttestSupported, phoneFingerprint == nil, fingerprintTask == nil else { return }
        fingerprintTask = Task { [weak self, loadPhoneFingerprint] in
            let value = await loadPhoneFingerprint()
            guard let self, !Task.isCancelled else { return }
            self.phoneFingerprint = value
            self.fingerprintTask = nil
            self.refresh()
        }
    }

    /// When `offersNothing` is true, the computer withholds everything from the
    /// phone until it has confirmed the app. When it's false, the phone was
    /// granted some operations by hand and lacks only the approvals that need
    /// the proof.
    private func proofCard(name: String?, offersNothing: Bool, category: UIContentSizeCategory, font: UIFont,
                           detailFont: UIFont, width: CGFloat) -> MenuBox {
        let inside = width - 32
        let style = PaperSurface.Style.warm(radius: 18)
        let headline = UnconfirmedAppWords.title(name)
        let missing = offersNothing
            ? String(localized: .Computers.proofMissingAll)
            : String(localized: .Computers.proofMissingSome)
        let body = missing + " " + String(localized: .Computers.proofHow(computer: name))
        let command = QRPairingModel.attestCommand(phoneFingerprint)
        let mono = PaperText.font(.footnote, category: category, design: .monospaced)
        let shown = PairingCommand.shown(command, font: mono, width: inside)
        let attributed = NSAttributedString(string: shown, attributes: [.font: mono, .foregroundColor: PaperPalette.ink])
        let height = ceil(attributed.boundingRect(with: CGSize(width: inside, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
        let commandBox = MenuBox(size: CGSize(width: inside, height: height)) { [copyText] in
            ProofCommandButton(command: command, text: attributed, font: mono, copyText: copyText)
        }
        let scan = MenuBox.capsule(String(localized: .Computers.scanCodeButton), font: font, width: inside, fullWidth: true) { [weak self] in
            self?.openProofScanner()
        }
        var rows = [
            MenuBox.text(headline, font, PaperPalette.ink, width: inside),
            MenuBox.text(body, detailFont, PaperPalette.inkSoft, width: inside, bodyLeading: true),
            scan,
        ]
        if showsProofCommand {
            rows.append(MenuBox.text(String(localized: .Computers.proofWithoutApp(computer: name)),
                                     detailFont, PaperPalette.inkSoft, width: inside, bodyLeading: true))
            rows.append(commandBox)
        } else {
            let question = String(localized: .Computers.noAppQuestion(computer: name))
            rows.append(MenuBox.text(question, detailFont, PaperPalette.inkSoft, width: inside)
                .inset(x: 0, top: 10, bottom: 6, width: inside).action(question) { [weak self] in
                self?.showsProofCommand = true
                self?.refresh()
            })
        }
        return MenuBox.column(rows, gap: 12).inset(x: 16, top: 16, bottom: 16, width: width).card(style)
    }

    private func openProofScanner() {
        guard let model = makeQRPairing(), presentedViewController == nil else { return }
        let scanner = QRPairingController(model: model)
        pairingScanner = scanner
        scanner.modalPresentationStyle = .fullScreen
        present(scanner, animated: true)
    }

    private func alertToggle(isOn: Bool, font: UIFont, width: CGFloat) -> MenuBox {
        let name = String(localized: .Computers.computerAlerts)
        let title = MenuBox.text(name, font, PaperPalette.ink, width: width - 62)
        let height = max(28, title.size.height)
        return MenuBox(size: CGSize(width: width, height: height)) { [weak self] in
            let control = ComputerAlertControl(isOn: isOn)
            let words = title.make()
            words.isAccessibilityElement = false
            words.frame = CGRect(x: 0, y: (height - title.size.height) / 2, width: title.size.width, height: title.size.height)
            control.insertSubview(words, at: 0)
            control.accessibilityLabel = name
            control.onChange = { isOn in
                guard let self else { return }
                self.attention.setMuted(!isOn, computerKey: self.computerKey)
            }
            return control
        }
    }

    func confirmRemoval(animated: Bool = true) {
        guard presentedViewController == nil, savedRemovalAvailable(), !removingFromPhone,
              !takesBack(self, { [weak self] in self?.confirmRemoval() }) else { return }
        let status = model.computers.first { $0.key == computerKey }
        let leave = status?.state == .unpaired ? nil : devices?.currentLeave
        let pairing = currentPairing()
        var message = String(localized: .Computers.removalLoses)
        // A computer that ended the pairing itself has nothing left to forget.
        let stillKnows = status?.state == .unpaired ? nil : (status?.name.map { String(localized: .Computers.stillKnowsPhone(computer: $0, again: $0)) }
            ?? String(localized: .Computers.stillKnowsPhoneTheComputer))
        if leave == nil, let stillKnows { message += " " + stillKnows }
        let prompt = PaperConfirmationContent.Prompt(title: String(localized: .Computers.removeComputerTitle(computer: status?.name)),
            message: message, confirmTitle: String(localized: .Computers.memberRemove), multilineTextSpacing: 1.8)
        let confirmation = PaperConfirmationController(prompt, regularForm: Self.confirmationForm) { [weak self] in
            self?.remove(pairing, leave: leave, stillKnows: stillKnows)
        }
        confirmation.present(from: self, animated: animated)
    }

    private func confirmAccountRemoval() {
        guard presentedViewController == nil, savedRemovalAvailable(), canRemoveFromAccount(),
              !takesBack(self, { [weak self] in self?.confirmAccountRemoval() }) else { return }
        openRemoval?(.init(id: computerKey, name: copy.title)) { [weak self] in
            guard let self else { return }
            attention.setMuted(false, computerKey: computerKey)
            close?()
        }
    }

    /// Removing a pairing replaces the app's connection to the computers and rebuilds the home screen under
    /// this page, so the page closes before the removal starts.
    private func remove(_ pairing: PushPairingLifetime?, leave: ComputerDevicesVisit.Leave?, stillKnows: String?) {
        guard !removingFromPhone else { return }
        removingFromPhone = true
        refresh()
        if let leave, let devices {
            Task {
                let confirmed = await devices.tellComputerWeAreLeaving(leave)
                finishRemoval(of: pairing, message: confirmed ? nil : stillKnows)
            }
        } else {
            finishRemoval(of: pairing, message: nil)
        }
    }

    /// Telling the computer can take seconds. Somebody who has paired it anew meanwhile keeps that pairing: the question
    /// was about the one before.
    private func finishRemoval(of pairing: PushPairingLifetime?, message: String?) {
        if !leftPage { close?() }
        Task { [removalMessage, removeFromPairings, attention, computerKey] in
            guard pairing?.isCurrent != false else { return }
            attention.setMuted(false, computerKey: computerKey)
            await removeFromPairings()
            if let message { removalMessage(message) }
        }
    }

    static func canRemove(computerKey: String, saved: [PairedComputer]) -> Bool {
        saved.contains { $0.id == computerKey }
    }

    /// A key's first eight and last four characters distinguish it at a glance.
    static func keyLabel(_ key: String) -> String {
        guard key.count > 12 else { return key }
        return "\(key.prefix(8))\u{2026}\(key.suffix(4))"
    }
}

private extension MenuBox {
    /// The same button with a spinner in place of its words, so that nothing on the page moves.
    func waiting(_ isWaiting: Bool) -> MenuBox {
        guard isWaiting else { return self }
        let spinner = MenuBox.spinner(PaperPalette.brick)
        return MenuBox(size: size) {
            let button = make()
            func hideWords(_ view: UIView) {
                if view is UILabel { view.alpha = 0 }
                view.subviews.forEach(hideWords)
            }
            hideWords(button)
            let indicator = spinner.make()
            indicator.isUserInteractionEnabled = false
            indicator.accessibilityElementsHidden = true
            indicator.frame = CGRect(x: (size.width - spinner.size.width) / 2, y: (size.height - spinner.size.height) / 2,
                                     width: spinner.size.width, height: spinner.size.height)
            button.addSubview(indicator)
            return button
        }
    }
}

private final class ProofCommandButton: UIControl {
    let command: String
    let label = UILabel()

    init(command: String, text: NSAttributedString, font: UIFont, copyText: @escaping (String) -> Void) {
        self.command = command
        super.init(frame: .zero)
        label.font = font
        label.textColor = PaperPalette.ink
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.attributedText = text
        label.isAccessibilityElement = false
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = [.button]
        accessibilityLabel = command
        accessibilityHint = String(localized: .Computers.copiesCommandHint)
        addAction(UIAction { _ in
            copyText(command)
            Haptics.play(.light)
        }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
    }
}

private final class ComputerAlertControl: UIControl {
    private let toggle = UISwitch()
    var onChange: ((Bool) -> Void)?

    init(isOn: Bool) {
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = [.toggleButton, .button]
        toggle.accessibilityElementsHidden = true
        toggle.onTintColor = PaperPalette.ink
        toggle.isOn = isOn
        accessibilityValue = isOn ? "1" : "0"
        toggle.addAction(UIAction { [weak self] _ in self?.changed() }, for: .valueChanged)
        addAction(UIAction { [weak self] _ in _ = self?.accessibilityActivate() }, for: .touchUpInside)
        addSubview(toggle)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = toggle.intrinsicContentSize
        toggle.frame = CGRect(x: bounds.maxX - size.width, y: bounds.midY - size.height / 2,
                              width: size.width, height: size.height)
    }

    override func accessibilityActivate() -> Bool {
        toggle.setOn(!toggle.isOn, animated: true)
        changed()
        return true
    }

    private func changed() {
        accessibilityValue = toggle.isOn ? "1" : "0"
        onChange?(toggle.isOn)
    }
}
