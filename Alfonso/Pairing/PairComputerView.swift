import Observation
import SubcFed
import UIKit

/// Keeps the account list and the model for checking an unfinished pairing across pushes.
@MainActor
@Observable
final class PairingComputerList {
    struct Fixture {
        let account: AddComputerModel
        let remotePairing: RemotePairingModel?
    }

    private var accountModel: AddComputerModel?
    private(set) var phoneKeyHex: String?
    private(set) var remotePairing: RemotePairingModel?
    private let environment: AppEnvironment
    #if DEBUG
    private let fixtureComputers: Fixture?
    #endif
    private let save: (PairedComputer) async -> Void

    init(environment: AppEnvironment, fixtureComputers: Fixture? = nil, save: @escaping (PairedComputer) async -> Void) {
        self.environment = environment
        #if DEBUG
        self.fixtureComputers = fixtureComputers
        #endif
        self.save = save
    }

    #if DEBUG
    var isFixture: Bool { fixtureComputers != nil }
    #endif

    // A row can only be offered when it can start a remote pairing.
    var accountComputers: AddComputerModel? { remotePairing == nil ? nil : accountModel }

    func load(accountRows: (@Sendable () async throws -> [RdvRegistryRow])?) async {
        #if DEBUG
        if let fixtureComputers {
            accountModel = fixtureComputers.account
            remotePairing = fixtureComputers.remotePairing
            await fixtureComputers.account.refresh()
            return
        }
        #endif
        if accountModel == nil, let accountRows { accountModel = AddComputerModel(load: accountRows) }
        if remotePairing == nil {
            let key = try? await DeviceIdentity.staticPublicKeyHex()
            let account = FedSettings.load()
            if !Task.isCancelled, remotePairing == nil {
                phoneKeyHex = key
                if let owner = environment.remotePairingOwner(account: account, phoneKey: key) {
                    remotePairing = RemotePairingModel(owner: owner, hints: .local(account: account, phoneKey: key), save: save)
                }
            }
        }
        guard let remotePairing else { return }
        async let receipt = remotePairing.inspectReceipt()
        await accountModel?.refresh()
        // The same signed list carries the names paired computers gave
        // themselves since they were paired.
        if let accountModel, accountModel.readState == .read {
            environment.adoptAccountNames(from: accountModel.rows)
        }
        _ = await receipt
    }
}

final class PairComputerController: PairingPaperPage {
    private struct State: Equatable {
        let computers: [AccountComputer]
        /// With one computer alone, there's none that could confirm it.
        let canConfirm: Bool
        /// A person can take a computer out of the account that this phone never paired. That stands on the computer's own page.
        let offersRemoval: Bool
        let failed: Bool
        let unfinished: String?
        let deletion: AccountDeletionPresentation?
        /// The button and the text below it.
        let scanWords: [String], namesInThem: [String]
    }

    private let environment: AppEnvironment
    private let flow: PairingFlowModel
    private let removeComputer: OpenComputerRemoval?
    private let canRemove: () -> Bool
    private let list: PairingComputerList
    private var loadTask: Task<Void, Never>?
    private(set) weak var pairingScanner: QRPairingController?
    private var wantsScanner = false

    init(model: PairingFlowModel, environment: AppEnvironment, fixtureComputers: PairingComputerList.Fixture? = nil,
         removeComputer: OpenComputerRemoval? = nil, canRemove: (() -> Bool)? = nil) {
        self.environment = environment
        self.removeComputer = removeComputer
        self.canRemove = canRemove ?? { RemoveComputerOffer.allowed(in: environment) }
        flow = model
        list = PairingComputerList(environment: environment, fixtureComputers: fixtureComputers) { computer in
            await Self.save(computer, environment: environment, flow: model)
        }
        super.init(title: String(localized: .Pairing.pairTitle))
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard loadTask == nil else { return }
        loadTask = Task { [weak self] in
            guard let self else { return }
            #if DEBUG
            let rows = list.isFixture ? nil : accountRows()
            #else
            let rows = accountRows()
            #endif
            await list.load(accountRows: rows)
            #if DEBUG
            guard !list.isFixture else { return }
            #endif
            // The person may be setting up the computer while this page waits. The
            // account service sends each change to the open connection, so reading
            // the list again asks nobody.
            while (try? await Task.sleep(for: .seconds(3))) != nil { await list.accountComputers?.refresh() }
        }
        readDeletion()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        openWantedScanner()
    }

    /// Opens the scanner now, or as soon as the page stands.
    func openScanner() {
        wantsScanner = true
        openWantedScanner()
    }

    private func openWantedScanner() {
        guard wantsScanner, let navigationController else { return }
        if pairingScanner?.presentingViewController != nil {
            wantsScanner = false
        } else if navigationController.canOpenPairingRoute(from: self) {
            wantsScanner = false
            open(.scan)
        }
    }

    /// A phone without a computer has no bell, so this page is where it says
    /// that the account is waiting to be deleted.
    private func readDeletion() {
        #if DEBUG
        guard !list.isFixture else { return }
        #endif
        Task { [environment] in await environment.accountDeletion?.refresh() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    @objc private func becameActive() {
        if viewIfLoaded?.window != nil { readDeletion() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        loadTask?.cancel()
        loadTask = nil
    }

    private func accountRows() -> @Sendable () async throws -> [RdvRegistryRow] {
        let link = environment.linkForPairing()
        return { try await FedManagementClient.accountDevices(account: FedSettings.load(), link: link) }
    }

    private var state: State {
        #if DEBUG
        let paired = list.isFixture ? [] : PairedComputerList.load()
        #else
        let paired = PairedComputerList.load()
        #endif
        let computers = list.accountComputers?.offered(paired: paired, phoneKeyHex: list.phoneKeyHex) ?? []
        let words = environment.newComputerWords ?? (String(localized: .Pairing.pairScanRow), PairingCommand.instructions, [])
        return State(computers: computers,
              canConfirm: computers.first.map { list.accountComputers?.hasConfirmer(for: $0, phoneKeyHex: list.phoneKeyHex) == true } ?? false,
              offersRemoval: removeComputer != nil && canRemove(),
              failed: list.accountComputers?.readState == .failed,
              unfinished: list.remotePairing.flatMap { $0.hasUnfinished ? $0.unfinishedText : nil },
              deletion: environment.accountDeletion?.presentation,
              scanWords: [words.button, words.text], namesInThem: words.names)
    }

    override func renderToken() -> MenuRenderToken { MenuRenderToken(state) }

    override func readingGroup(for element: UIView) -> Int {
        guard let label = firstPairingLabel(in: element) else { return 0 }
        return [String(localized: .Pairing.accountConfirm), String(localized: .Pairing.onYourAccount)].contains(label) ? 1 : 0
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let state = state
        let menu = PairingPaperMenu(width: width, category: category)
        if let deletion = state.deletion {
            // The account takes no new pairing until the deletion is cancelled.
            return [deletion.approvalCard(width: width) { [environment] in
                Task { await environment.accountDeletion?.cancel() }
            }, menu.meta(String(localized: .Pairing.pairAfterDeletion)).inset(x: PairingPaperMenu.inset, width: width)]
        }
        let scan = state.scanWords[0]
        let qr = MenuBox.icon("qrcode.viewfinder", size: 20, color: PaperPalette.ink)
        let arrow = menu.chevron()
        let label = menu.body(scan, width: menu.inner - qr.size.width - arrow.size.width - 2 * PairingPaperMenu.iconGap)
        var boxes: [MenuBox] = []
        if let unfinished = state.unfinished {
            boxes.append(menu.card([menu.row(menu.body(unfinished)), menu.row(menu.button(String(localized: .Pairing.deviceCheckAgain), .quiet, width: menu.inner) { [weak self] in
                self?.open(.unfinished)
            })]))
        }
        let scanRow = menu.row(menu.trailing(.line([qr, label], gap: PairingPaperMenu.iconGap), arrow))
            .action(scan) { [weak self] in self?.open(.scan) }
        boxes += [menu.card([scanRow]), menu.instructions(state.scanWords[1], names: state.namesInThem)
            .inset(x: PairingPaperMenu.inset, width: width)]
        if !state.computers.isEmpty || state.failed {
            var rows = state.computers.map { computer -> MenuBox in
                let opens = state.canConfirm || state.offersRemoval
                let space = opens ? menu.inner - arrow.size.width - PairingPaperMenu.iconGap : menu.inner
                let dot = MenuBox.dot(7, color: computer.online ? PaperPalette.moss : PaperPalette.inkFaint)
                let status = (computer.online ? String(localized: .Pairing.accountOnline) : String(localized: .Pairing.accountOffline))
                    + (state.canConfirm ? "" : " · " + String(localized: .Pairing.accountNotPaired))
                let name = computer.listName
                let copy = MenuBox.column([menu.body(name, width: space),
                    .line([dot, menu.meta(status, width: space - dot.size.width - PairingPaperMenu.detailGap)], gap: PairingPaperMenu.detailGap)],
                    gap: PairingPaperMenu.detailGap)
                guard opens else { return menu.row(copy).combined("\(name), \(status)") }
                return menu.row(menu.trailing(copy, arrow)).action("\(name), \(status)") { [weak self] in
                    self?.open(.remote(computer))
                }
            }
            if state.failed {
                rows.append(menu.status(String(localized: .Pairing.pairAccountUnread), symbol: "exclamationmark.triangle", color: PaperPalette.brick))
            }
            let title = state.canConfirm || state.computers.isEmpty ? String(localized: .Pairing.accountConfirm) : String(localized: .Pairing.onYourAccount)
            boxes += [menu.section(title, afterFootnote: true), menu.card(rows, retainRows: true)]
        }
        return boxes
    }

    private func open(_ route: PairingRoute) {
        guard let navigationController, navigationController.canOpenPairingRoute(from: self) else { return }
        let environment = environment
        let model = flow
        switch route {
        case .scan:
            #if DEBUG
            guard !list.isFixture else { return openPairingScanner() }
            #endif
            environment.addComputers.takenIn = { [weak model] in await model?.computerPaired(name: $0) }
            AddComputerOpening(environment: environment, olderScanner: { [weak self] in self?.openPairingScanner($0) }).open(over: self)
        case let .remote(computer):
            guard let remote = list.remotePairing, let target = list.accountComputers?.remoteTarget(for: computer) else { return }
            let screen = RemotePairingInstructions(target: target, model: remote, canConfirm: state.canConfirm, computerList: self,
                canRemove: canRemove, removeComputer: removeComputer)
            navigationController.pushViewController(screen, animated: true)
        case .unfinished:
            guard let remote = list.remotePairing, remote.openUnfinished() != nil else { return }
            let page = RemotePairingScreen(model: remote, onGranted: { [weak navigationController, weak self] in
                guard let self, let navigationController,
                      navigationController.viewControllers.contains(where: { $0 === self }) else { return }
                navigationController.popToViewController(self, animated: true)
            })
            navigationController.pushViewController(page, animated: true)
        }
    }

    private func openPairingScanner(_ scanned: String? = nil) {
        let environment = environment, model = flow
        let livePairing = { [self] in
            QRPairingModel(dialer: environment.qrPairingDialer(), accountRows: accountRows(),
                paired: { PairedComputerList.load() }, save: { await Self.save($0, environment: environment, flow: model) },
                reconnectAfterProof: { await environment.reconnectAfterProof(computerID: $0) })
        }
        #if DEBUG
        let scanner = list.isFixture
            ? QRPairingController(model: PairingLaunchFixture.qr(.scan), fixtureCamera: .allowed)
            : QRPairingController(model: livePairing())
        #else
        let scanner = QRPairingController(model: livePairing())
        #endif
        scanner.given = scanned
        presentPairingScanner(scanner)
    }

    func presentPairingScanner(_ scanner: QRPairingController) {
        pairingScanner = scanner
        scanner.modalPresentationStyle = .fullScreen
        present(scanner, animated: true)
    }

    private static func save(_ computer: PairedComputer, environment: AppEnvironment, flow: PairingFlowModel) async {
        await environment.addPairedComputer(computer)
        await flow.computerPaired(name: computer.name)
    }
}
