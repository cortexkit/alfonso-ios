import UIKit

/// One paired computer's status, alert preferences and removal action.
final class ComputerScreen: MenuScrollPage {
    private struct Copy: Equatable {
        /// Nil for a computer without a name.
        let name: String?
        let title: String
        let state: ComputerStatus.State?
        let line: String
        let holdsFonsos: Bool
        let connection: String?
        let hasNewIdentity: Bool
        let alertsOn: Bool
        let canRemove: Bool
        let operationsSummary: String?
        let proofState: String?
        let phoneFingerprint: String?
        let showsProofCommand: Bool
    }

    private let computerKey: String
    private let model: ComputersModel
    private let attention: AttentionModel
    private let readSnapshot: (() async -> ComputerConnectionSnapshot)?
    private let savedRemovalAvailable: () -> Bool
    private let removeFromPairings: () async -> Void
    private let pairAgain: () -> Void
    private var snapshot: ComputerConnectionSnapshot
    private var snapshotTask: Task<Void, Never>?
    private let operations: PhoneOperationsVisit?
    private let openOperations: (PhoneOperationsRoute) -> Void
    private let openFolders: ((FolderApprovalsRoute) -> Void)?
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
    private let showsAlerts: Bool

    convenience init(computerKey: String, model: ComputersModel, attention: AttentionModel,
                     environment: AppEnvironment, navigator: ScreenNavigator, pairAgain: @escaping () -> Void) {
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
                  remove: { await environment.removePairedComputer(key: computerKey) }, pairAgain: pairAgain, close: navigator.close,
                  operations: operations, openOperations: { navigator.open(.phoneOperations($0)) },
                  openFolders: pages.account ? { navigator.open(.folderApprovals($0)) } : nil,
                  proof: pages.account ? OwnProofVisit(computerName: name ?? String(localized: .Computers.theComputerFirst), client: source?.client) : nil,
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
                  }, showsAlerts: pages.phone)
    }

    init(computerKey: String, model: ComputersModel, attention: AttentionModel,
         snapshot: ComputerConnectionSnapshot = .disconnected,
         readSnapshot: (() async -> ComputerConnectionSnapshot)? = nil, canRemove: @escaping () -> Bool,
         remove: @escaping () async -> Void = {}, pairAgain: @escaping () -> Void = {},
         close: @escaping () -> Void = {}, clock: MenuPageClock = MenuPageClock(),
         operations: PhoneOperationsVisit? = nil, openOperations: @escaping (PhoneOperationsRoute) -> Void = { _ in },
         openFolders: ((FolderApprovalsRoute) -> Void)? = nil, proof: OwnProofVisit? = nil,
         appAttestSupported: Bool = AppleAppAttestService().isSupported,
         phoneFingerprint: String? = nil,
         loadPhoneFingerprint: @escaping () async -> String? = { await QRPairingModel.phoneFingerprint() },
         makeQRPairing: @escaping () -> QRPairingModel? = { nil },
         hasNewIdentity: (() -> Bool)? = nil,
         copyText: @escaping (String) -> Void = { TextCopyDestination().copy($0) }, showsAlerts: Bool = true) {
        self.computerKey = computerKey
        self.model = model
        self.attention = attention
        self.snapshot = snapshot
        self.readSnapshot = readSnapshot
        savedRemovalAvailable = canRemove
        removeFromPairings = remove
        self.pairAgain = pairAgain
        self.operations = operations
        self.openOperations = openOperations
        self.openFolders = openFolders
        self.proof = proof
        self.appAttestSupported = appAttestSupported
        self.phoneFingerprint = phoneFingerprint
        self.loadPhoneFingerprint = loadPhoneFingerprint
        self.makeQRPairing = makeQRPairing
        self.hasNewIdentity = hasNewIdentity ?? { ComputerMachineIDs.changed().contains(computerKey) }
        self.copyText = copyText
        self.showsAlerts = showsAlerts
        super.init(clock: clock, cadence: .periodic(60))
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
        operations?.appear(self)
        proof?.appear(self)
        loadFingerprintIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let readSnapshot, snapshotTask == nil else { return }
        snapshotTask = Task { [weak self] in
            while !Task.isCancelled {
                let current = await readSnapshot()
                guard !Task.isCancelled else { break }
                self?.snapshot = current
                self?.refresh()
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        operations?.disappear(self)
        proof?.disappear(self)
        fingerprintTask?.cancel()
        fingerprintTask = nil
        snapshotTask?.cancel()
        snapshotTask = nil
        if readSnapshot != nil { snapshot = .disconnected }
    }

    private var copy: Copy {
        let status = model.computers.first { $0.key == computerKey }
        return Copy(name: status?.name, title: status?.title ?? String(localized: .Computers.theComputerFirst), state: status?.state,
            line: status?.line(alertsOff: false, now: now) ?? String(localized: .Computers.foldersChecking),
            holdsFonsos: (status?.agentCount ?? 0) > 0, connection: ComputerConnectionPresentation.line(snapshot),
            hasNewIdentity: hasNewIdentity(),
            alertsOn: !attention.muted.contains(computerKey), canRemove: savedRemovalAvailable(),
            operationsSummary: PhoneOperationsCopy.summary(operations?.answer),
            proofState: proof?.answer?.state, phoneFingerprint: phoneFingerprint,
            showsProofCommand: showsProofCommand)
    }

    override func renderToken() -> MenuRenderToken { MenuRenderToken(copy) }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let copy = copy
        setBar(copy.title)
        let inside = width - 32
        let headline = PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded)
        let detail = PaperText.font(.footnote, category: category)
        func text(_ content: String) -> MenuBox { .text(content, detail, PaperPalette.inkSoft, width: inside, bodyLeading: true) }
        let style = PaperSurface.Style.warm(radius: 18)
        func card(_ boxes: [MenuBox]) -> MenuBox {
            MenuBox.column(boxes, gap: 12).inset(x: 16, top: 16, bottom: 16, width: width).card(style)
        }
        var status = [MenuBox.text(copy.line, headline, PaperPalette.ink, width: inside)]
        if let connection = copy.connection { status.append(text(connection)) }
        // Pairing again takes the computer's identity anew, without removing it first.
        if copy.hasNewIdentity, copy.state != .unpaired {
            status.append(.text(String(localized: .Computers.identityChanged(computer: copy.name)),
                detail, PaperPalette.brick, width: inside, bodyLeading: true))
        }
        if case let .notAnswering(_, absence) = copy.state {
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
        if copy.state == .unconfirmed, copy.holdsFonsos {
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
        let statusBlock = status.count == 1 ? statusCard.combined(copy.line) : statusCard
        var result = [statusBlock]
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
        if copy.canRemove {
            let label = String(localized: .Computers.removeFromPhone)
            let remove = MenuBox.capsule(label, font: headline, width: inside, destructive: true, fullWidth: true) {}
            result.append(card([remove]).action(label) { [weak self] in
                self?.confirmRemoval()
            })
        }
        return result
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
        guard presentedViewController == nil, savedRemovalAvailable() else { return }
        let status = model.computers.first { $0.key == computerKey }
        var message = String(localized: .Computers.removalLoses)
        // Removing happens on the phone alone. A computer that ended the
        // pairing itself has nothing left to forget.
        if status?.state != .unpaired {
            message += " " + (status?.name.map { String(localized: .Computers.stillKnowsPhone(computer: $0, again: $0)) }
                ?? String(localized: .Computers.stillKnowsPhoneTheComputer))
        }
        let prompt = PaperConfirmationContent.Prompt(title: String(localized: .Computers.removeComputerTitle(computer: status?.name)),
            message: message, confirmTitle: String(localized: .Computers.memberRemove), multilineTextSpacing: 1.8)
        let confirmation = PaperConfirmationController(prompt, regularForm: Self.confirmationForm) { [weak self] in self?.remove() }
        confirmation.present(from: self, animated: animated)
    }

    /// Removing a pairing replaces the app's connection to the computers and rebuilds the home screen under
    /// this page, so the page closes before the removal starts.
    private func remove() {
        attention.setMuted(false, computerKey: computerKey)
        close?()
        let removeFromPairings = removeFromPairings
        Task { await removeFromPairings() }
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
