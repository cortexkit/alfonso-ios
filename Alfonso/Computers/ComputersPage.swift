import Observation
import SubcFed
import UIKit

/// The sheet keeps its stack when a save replaces the client's home stack.
final class AddComputerSheet: UINavigationController, UINavigationControllerDelegate {
    private let page: AddComputerSheetPage
    private let removeComputer: OpenComputerRemoval?
    private let openComputer: (String) -> Void
    private var wantsScanner = false

    init(environment: AppEnvironment, fixtureComputers: PairingComputerList.Fixture? = nil, close: (() -> Void)? = nil,
         removeComputer: OpenComputerRemoval? = nil, openComputer: @escaping (String) -> Void = { _ in }) {
        self.removeComputer = removeComputer
        self.openComputer = openComputer
        page = AddComputerSheetPage(environment: environment, fixtureComputers: fixtureComputers, close: close)
        super.init(navigationBarClass: nil, toolbarClass: nil)
        page.open = { [weak self] in self?.open($0) }
        delegate = self
        setViewControllers([page], animated: false)
    }

    required init?(coder: NSCoder) { nil }

    var snapshotsApplied: Int { page.snapshotsApplied }
    var viewsConfigured: Int { page.viewsConfigured }

    #if DEBUG
    func refreshForTesting() { page.refresh() }
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = EdgeSwipeBackDelegate.shared
        interactiveContentPopGestureRecognizer?.delegate = EdgeSwipeBackDelegate.shared
    }

    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) {
        setNavigationBarHidden(viewController !== page, animated: animated)
    }

    /// Opens the scanner now, or as soon as the sheet stands.
    func openScanner() {
        wantsScanner = true
        openWantedScanner()
    }

    func openWantedScanner() {
        guard wantsScanner, viewIfLoaded?.window != nil else { return }
        guard !(presentedViewController is QRPairingController) else {
            wantsScanner = false
            return
        }
        if topViewController !== page { popToViewController(page, animated: false) }
        if canOpenPairingRoute(from: page) {
            wantsScanner = false
            open(.scan)
        } else if transitionCoordinator != nil {
            // The sheet or a page in it is still moving.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                self?.openWantedScanner()
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        openWantedScanner()
    }

    private func openPairingScanner(_ scanned: String? = nil) {
        guard let model = page.makeQRPairing() else { return }
        #if DEBUG
        let scanner = QRPairingController(model: model, fixtureCamera: page.isFixture ? .allowed : nil)
        #else
        let scanner = QRPairingController(model: model)
        #endif
        scanner.modalPresentationStyle = .fullScreen
        scanner.given = scanned
        present(scanner, animated: true)
    }

    private func open(_ route: AddComputerRoute) {
        guard canOpenPairingRoute(from: page) else { return }
        switch route {
        case .scan:
            #if DEBUG
            guard !page.isFixture else { return openPairingScanner() }
            #endif
            AddComputerOpening(environment: page.environment, openComputer: openComputer, olderScanner: { [weak self] in
                self?.openPairingScanner($0)
            }).open(over: self)
        case let .account(computer):
            guard let model = page.remotePairing, let target = page.remoteTarget(for: computer) else { return }
            let next = RemotePairingInstructions(target: target, model: model, computerList: page,
                canRemove: { [weak page] in page?.canRemoveFromAccount == true }, removeComputer: removeComputer)
            pushViewController(next, animated: true)
        case .unfinished:
            guard let model = page.remotePairing, model.openUnfinished() != nil else { return }
            let next = RemotePairingScreen(model: model, onGranted: { [weak self] in
                guard let self, viewControllers.contains(where: { $0 === page }) else { return }
                popToViewController(page, animated: true)
            })
            pushViewController(next, animated: true)
        case let .batchReceipt(receipt):
            page.checkBatchReceipt(receipt, from: self)
        }
    }
}

private final class AddComputerSheetPage: UITableViewController {
    private enum Row: Equatable {
        case scan(title: String)
        case account(AccountComputer)
        case failure
        case receipt(String)
        case check
        case batchCheck(PairingBatchReceipt)
    }

    private struct Section: Equatable {
        var title: String?
        let rows: [Row]
        var footnote: String?
    }

    let environment: AppEnvironment
    private let fixtureComputers: PairingComputerList.Fixture?
    private let close: (() -> Void)?
    private lazy var list = PairingComputerList(environment: environment, fixtureComputers: fixtureComputers) { [weak self] in
        await self?.add($0)
    }
    private var loadTask: Task<Void, Never>?
    private var previous: [Section]?
    private var tracking = false
    private(set) var snapshotsApplied = 0
    private(set) var viewsConfigured = 0
    private var sections: [Section] { previous ?? [] }
    private var inset: CGFloat { traitCollection.userInterfaceIdiom == .pad ? 20 : 16 }
    private var category: UIContentSizeCategory { traitCollection.preferredContentSizeCategory }
    var open: ((AddComputerRoute) -> Void)?
    #if DEBUG
    var isFixture: Bool { fixtureComputers != nil }
    #endif
    var phoneKeyHex: String? {
        #if DEBUG
        if isFixture { return PairingLaunchFixture.phoneKey }
        #endif
        return list.phoneKeyHex
    }
    var remotePairing: RemotePairingModel? { list.remotePairing }
    var canRemoveFromAccount: Bool { RemoveComputerOffer.allowed(in: environment) }

    init(environment: AppEnvironment, fixtureComputers: PairingComputerList.Fixture?, close: (() -> Void)?) {
        self.environment = environment
        self.close = close
        #if DEBUG
        self.fixtureComputers = fixtureComputers
        #else
        self.fixtureComputers = nil
        #endif
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = String(localized: .Computers.addComputer)
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: .Computers.doneCommand), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            if let close { close() } else { dismiss(animated: true) }
        })
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 50
        tableView.estimatedSectionHeaderHeight = 0
        tableView.estimatedSectionFooterHeight = 0
        tableView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset)
        view.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: UITableView, _) in view.reloadData() }
        refresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        orderTableAccessibility()
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) { orderTableAccessibility() }

    private func orderTableAccessibility() {
        guard let paths = tableView.indexPathsForVisibleRows else { return }
        let rows = paths.sorted().compactMap { tableView.cellForRow(at: $0) }
        let supplements = sections.indices.flatMap { section -> [UITableViewHeaderFooterView] in
            let header = tableView.headerView(forSection: section)
            let footer = tableView.footerView(forSection: section)
            header?.accessibilityTraits = [.staticText, .header]
            footer?.accessibilityTraits = .staticText
            return [header, footer].compactMap { $0 }
        }
        tableView.accessibilityElements = rows + supplements
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard loadTask == nil else { return }
        loadTask = Task { [weak self] in
            guard let self else { return }
            let rows: (@Sendable () async throws -> [RdvRegistryRow])?
            if let client = environment.computerClients.first?.client {
                rows = { try await client.accountDevices() }
            } else {
                rows = nil
            }
            await list.load(accountRows: rows)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        loadTask?.cancel()
        loadTask = nil
    }

    func refresh() {
        let next: [Section]
        if tracking { next = readSections() }
        else {
            tracking = true
            next = withObservationTracking { readSections() } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    tracking = false
                    refresh()
                }
            }
        }
        guard next != previous else { return }
        previous = next
        snapshotsApplied += 1
        tableView.reloadData()
    }

    private func readSections() -> [Section] {
        var sections: [Section] = []
        if let remote = list.remotePairing, remote.hasUnfinished {
            sections.append(Section(rows: [.receipt(remote.unfinishedText), .check]))
        }
        sections += environment.pairingBatches.receipts.map { receipt in
            Section(rows: [.receipt(String(localized: .Computers.answerLost(computer: VisibleCodes.display(receipt.name)))), .batchCheck(receipt)])
        }
        #if DEBUG
        let canPair = isFixture || !environment.computerClients.isEmpty
        #else
        let canPair = !environment.computerClients.isEmpty
        #endif
        guard canPair else { return sections }
        let words = environment.newComputerWords
        sections.append(Section(rows: [.scan(title: words?.button ?? String(localized: .Computers.scanRow))],
                                footnote: words?.text ?? PairingCommand.instructions))
        if let accountComputers = list.accountComputers {
            let ended = EndedPairings.computers()
            let paired = environment.computerClients.map(\.computer).filter { !ended.contains($0.id) }
            let offered = accountComputers.offered(paired: paired, phoneKeyHex: phoneKeyHex)
            var rows = offered.map(Row.account)
            if accountComputers.readState == .failed { rows.append(.failure) }
            if !rows.isEmpty {
                sections.append(Section(title: String(localized: .Computers.onYourAccount), rows: rows, footnote: String(localized: .Computers.onYourAccountNote)))
            }
        }
        return sections
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        let row = sections[indexPath.section].rows[indexPath.row]
        let width = max(1, tableView.bounds.width - 2 * (inset + 16))
        let body = PaperText.font(.body, category: category)
        let caption = PaperText.font(.footnote, category: category)
        let height: CGFloat
        switch row {
        case let .scan(title):
            let symbol = "\u{2003}\u{2003}"
            let copy = legacyTrustText((category.isAccessibilityCategory ? symbol : "") + title,
                                       font: body, color: .label, width: width)
            height = copy.size.height + 32 - (category.isAccessibilityCategory ? 1.5 : 0)
        case let .account(computer):
            let name = legacyTrustText(computer.listName, font: body, color: .label, width: max(1, width - 22))
            let status = legacyTrustText(computer.online ? String(localized: .Computers.accountOnline) : String(localized: .Computers.accountOffline), font: caption,
                                         color: .secondaryLabel, width: max(1, width - 22))
            height = name.size.height + status.size.height + 32
        case .failure:
            let warning = legacyTrustText(String(localized: .Computers.accountNotRead), font: caption,
                                           color: .secondaryLabel, width: width)
            // The grouped list's single-line warning has less vertical padding at large accessibility sizes.
            let singleLine = warning.size.height <= caption.lineHeight + 1
            height = warning.size.height + (category.isAccessibilityCategory && singleLine ? 30 : 32)
        case let .receipt(text):
            height = legacyTrustText(text, font: body, color: .label, width: width).size.height + 32
        case .check:
            height = body.lineHeight + 32
        case .batchCheck:
            height = body.lineHeight + 32
        }
        return max(52, height)
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        if let title = sections[section].title { return supplement(title, heading: true).size.height + 20 }
        return section == 0 ? 35 : 0
    }

    override func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        guard let title = sections[section].footnote else { return 0 }
        let text = supplement(title, heading: false)
        let font = PaperText.font(.footnote, category: category)
        let lines = max(1, (text.size.height / font.lineHeight).rounded())
        // Grouped-list footers use less interline space at accessibility sizes.
        // Keep the label's full drawing height inside the footer's bottom padding.
        let compactLeading = category.isAccessibilityCategory ? min(5, (lines - 1) * 1.3) : 0
        return text.size.height + 14 - compactLeading
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        sections[section].title.map { supplementView($0, heading: true) }
    }

    override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        sections[section].footnote.map { supplementView($0, heading: false) }
    }

    private func supplement(_ text: String, heading: Bool) -> MenuBox {
        let width = max(1, tableView.bounds.width - 2 * (inset + 16))
        let font = PaperText.font(heading ? .body : .footnote, category: category, weight: heading ? .semibold : .regular)
        let shown = text.replacingOccurrences(of: PairingCommand.text, with: PairingCommand.shown(font: font, width: width))
        return legacyTrustText(shown, font: font, color: .secondaryLabel, width: width, header: heading,
                               lineSpacing: heading ? nil : 0)
    }

    private func supplementView(_ text: String, heading: Bool) -> UITableViewHeaderFooterView {
        let box = supplement(text, heading: heading)
        let header = UITableViewHeaderFooterView(reuseIdentifier: nil)
        let label = box.make()
        label.isAccessibilityElement = false
        label.frame = CGRect(origin: CGPoint(x: 16, y: heading ? 12 : 8), size: box.size)
        header.contentView.addSubview(label)
        header.isAccessibilityElement = true
        header.accessibilityLabel = text
        header.accessibilityTraits = heading ? [.staticText, .header] : .staticText
        return header
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        viewsConfigured += 1
        let cell = PairingListCell(style: .default, reuseIdentifier: nil)
        let row = sections[indexPath.section].rows[indexPath.row]
        var config = UIListContentConfiguration.cell()
        switch row {
        case let .scan(title):
            config.text = title
            config.image = UIImage(systemName: "qrcode.viewfinder")
            config.textProperties.color = .tintColor
            config.imageProperties.tintColor = .tintColor
        case let .account(computer):
            let name = computer.listName
            config.text = name
            let status = computer.online ? String(localized: .Computers.accountOnline) : String(localized: .Computers.accountOffline)
            config.secondaryText = status
            config.secondaryTextProperties.font = .preferredFont(forTextStyle: .footnote)
            config.secondaryTextProperties.color = .secondaryLabel
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityLabel = "\(name), \(status)"
        case .failure:
            config.text = String(localized: .Computers.accountNotRead)
            config.textProperties.font = .preferredFont(forTextStyle: .footnote)
            config.textProperties.color = .secondaryLabel
        case let .receipt(text): config.text = text
        case .check:
            config.text = String(localized: .Computers.deviceCheckAgain)
            config.textProperties.color = .tintColor
        case let .batchCheck(receipt):
            config.text = String(localized: .Computers.deviceCheckAgain)
            config.textProperties.color = .tintColor
            cell.accessibilityLabel = String(localized: .Computers.checkAgainFor(computer: VisibleCodes.display(receipt.name)))
        }
        config.textProperties.numberOfLines = 0
        config.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = config
        cell.isAccessibilityElement = true
        switch row {
        case .scan, .account, .check, .batchCheck: cell.accessibilityTraits = .button
        case .failure, .receipt:
            cell.accessibilityTraits = .staticText
            cell.selectionStyle = .none
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section].rows[indexPath.row] {
        case .scan: open?(.scan)
        case let .account(computer): open?(.account(computer))
        case .check: open?(.unfinished)
        case let .batchCheck(receipt): open?(.batchReceipt(receipt))
        case .failure, .receipt: break
        }
    }

    func remoteTarget(for computer: AccountComputer) -> RemotePairingTarget? {
        list.accountComputers?.remoteTarget(for: computer)
    }

    func checkBatchReceipt(_ receipt: PairingBatchReceipt, from presenter: UIViewController) {
        PairingBatchRecovery(receipt: receipt, batches: environment.pairingBatches).present(from: presenter)
    }

    func makeQRPairing() -> QRPairingModel? {
        #if DEBUG
        if isFixture { return PairingLaunchFixture.qr(.scan) }
        #endif
        guard let client = environment.computerClients.first?.client else { return nil }
        return QRPairingModel(dialer: environment.qrPairingDialer(), accountRows: { try await client.accountDevices() },
             paired: { PairedComputerList.load() }, save: { [weak self, environment] computer in
                 await environment.addPairedComputer(computer)
                 await self?.list.accountComputers?.refresh()
             }, reconnectAfterProof: { [environment] computerID in
                 await environment.reconnectAfterProof(computerID: computerID)
             })
    }

    /// Reconnects, then reads the account again to remove the newly paired computer from the offers.
    func add(_ computer: PairedComputer) async {
        #if DEBUG
        guard !isFixture else { return }
        #endif
        // A pairing over the account proves nothing about the app. The proof
        // that a computer took under an earlier pairing went with that one.
        if PairedComputerList.load().contains(where: { $0.id == computer.id }), let key = HexEncoding.decode(computer.id) {
            try? PhoneAppAttestKeys.current.delete(computerKey: key)
        }
        await environment.addPairedComputer(computer)
        await list.accountComputers?.refresh()
    }
}

private final class PairingListCell: UITableViewCell {
    override var accessibilityValue: String? {
        get { nil }
        set { }
    }
}
