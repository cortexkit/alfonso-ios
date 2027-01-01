import SignedKit
import UIKit

extension AppEnvironment {
    /// Whether this account can take in a computer with one code. Every other one scans a pairing code as before.
    var addsComputersByCode: Bool {
        pages.account && AppStores.current.accountRemovalOffers.canAddComputers(in: AccountClient().removalScope) == true
    }

    /// The same for a person who waits for the scanner, such as after the camera read a new computer's code. The account's computers are read
    /// for it if no page has done that yet.
    func findsOutWhetherItAddsByCode() async -> Bool {
        let offers = AppStores.current.accountRemovalOffers
        guard pages.account, let scope = AccountClient().removalScope else { return false }
        if offers.canAddComputers(in: scope) == nil {
            let link = linkForPairing()
            let reading = Task { try await FedManagementClient.accountDevices(account: .load(), link: link) }
            let limit = Task {
                try await Task.sleep(for: .seconds(6))
                reading.cancel()
            }
            if let devices = try? await reading.value { offers.read(devices, in: scope) }
            limit.cancel()
        }
        return addsComputersByCode
    }

    /// What a page says that leads to a new computer's code, for an account that can take one in that way. `names` stand on the other
    /// computer's screen.
    var newComputerWords: (button: String, text: String, names: [String])? {
        guard addsComputersByCode, let before = AddPage.before(languages: Bundle.main.preferredLocalizations) else { return nil }
        let text = CauseText()
        return (text.string(before.button), text.string(before.text), before.names.map(text.string))
    }

    /// Whether the computer has an open connection.
    func answersNow(_ computer: String) -> Bool {
        client(of: computer)?.reachabilitySnapshot.state == .ready
    }

    func client(of computer: String) -> (any PairedComputerClient)? { computerClients.first { $0.computer.id == computer }?.client }

    /// A new computer that hasn't joined the account yet can't be removed from it, and removing it only here would let it join all the same. So
    /// its approval is taken back. False for every other computer. `hasJoined`: now it can be removed like every other one.
    func takesBack(_ computer: String, over page: UIViewController, hasJoined: @escaping () -> Void, close: @escaping () -> Void) -> Bool {
        guard pages.account, addComputers.isOpen(computer) else { return false }
        Task { [weak self, weak page] in
            guard let self else { return }
            let driver = await addComputers.open(takingBack: computer)
            guard let page, page.viewIfLoaded?.window != nil, page.presentedViewController == nil else { return }
            guard let driver else {
                return addComputers.isOpen(computer) ? _ = toasts.show(String(localized: .DeviceApproval.removalChanged)) : hasJoined()
            }
            var joined = false
            AddComputerOpening(environment: self, openRemoval: { _ in joined = true }, olderScanner: { _ in }).present(driver, over: page) { [weak self] in
                guard PairedComputerList.load().contains(where: { $0.id == computer }) else { return close() }
                guard joined, let self else { return }
                Task {
                    await self.addComputers.followUp()
                    if !self.addComputers.isOpen(computer) { hasJoined() }
                }
            }
        }
        return true
    }
}

/// Opens the page for a new computer's code over the page that offers it.
@MainActor struct AddComputerOpening {
    let environment: AppEnvironment
    /// Without these two, the app opens its page of the computers, or the computer's own page.
    var openComputers: (() -> Void)?
    var openComputer: ((_ key: String) -> Void)?
    /// Opens the page that removes a computer from the account, also one that this phone isn't paired with. Nil where that computer's own page
    /// leads there.
    var openRemoval: ((RemoveComputerTarget) -> Void)?
    var signIn: () -> Void = {}
    /// The scanner for a pairing code. It gets the text if the camera has read such a code already.
    let olderScanner: (_ scanned: String?) -> Void

    func open(over presenter: UIViewController) {
        Task {
            guard await environment.findsOutWhetherItAddsByCode(), let driver = await environment.addComputers.begin() else { return olderScanner(nil) }
            guard presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else { return driver.hear(.closed) }
            present(driver, over: presenter)
        }
    }

    func present(_ driver: AddComputerDriver, over presenter: UIViewController, ended: @escaping () -> Void = {}) {
        driver.opens()
        let openComputers = openComputers ?? environment.addComputers.openComputers, openComputer = openComputer ?? environment.addComputers.openComputer
        weak var page: AddComputerPage?
        func leave(then: @escaping () -> Void = {}) {
            let after = {
                then()
                ended()
            }
            if let page { page.dismiss(animated: true, completion: after) } else { after() }
        }
        let made = AddComputerPage(driver: driver) { exit in
            switch exit {
            case .close, .openSettings: leave()
            case .openComputers: leave(then: openComputers)
            case .signIn: leave(then: signIn)
            case let .openComputer(request):
                let computer = driver.computer(of: request)
                leave { computer.map { openComputer($0.id) } ?? openComputers() }
            case let .openRemoval(request):
                let computer = driver.computer(of: request)
                leave { computer.map { openRemoval?($0) ?? openComputer($0.id) } ?? openComputers() }
            case let .olderCode(text): leave { olderScanner(text) }
            }
        }
        page = made
        presenter.present(made, animated: true)
    }
}
