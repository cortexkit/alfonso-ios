import Observation
import UIKit

#if DEBUG
@MainActor
enum SettingsNavigationTesting {
    static var open: ((ScreenRoute) -> Void)?
    static var close: (() -> Void)?
    static var phoneName: String?
}
#endif

@MainActor
final class SettingsPage: SettingsPermissionsReaderPage {
    override var reusesTextMeasurements: Bool { true }
    static let privacyPolicy = URL(string: "https://cortexkit.io/privacy")!
    static let terms = URL(string: "https://cortexkit.io/terms")!

    struct Content: Equatable {
        var email: String
        var phoneName: String
        var build: String
        var storageTotal: String?
    }

    private struct RenderState: Equatable {
        let content: Content
        let deniedCount: Int
        let removalRevision: Int
        let deletion: AccountDeletionPresentation?
        let showsExperiments: Bool
        let enablesVersionFooter: Bool
    }

    private let navigator: ScreenNavigator?
    private let phoneRemoval: UIViewController
    private let accountDeletion: AccountDeletionCenter?
    private let showsDeletionRequest: Bool
    /// The name that Fonsos use and the vault's recovery are kept on the person's computers, so they wait for the first one.
    private let hasComputer: Bool
    private let followsAccountEmail: Bool
    private let accountEmail = AccountEmailStore()
    private let diagnosticsVisibility: DiagnosticsVisibility
    private let readStorage: (@MainActor () async -> String)?
    private let openWeb: (URL) -> Void
    private let pages: AppPages
    private var content: Content
    private var storageTask: Task<Void, Never>?
    private var removalObservation: NSKeyValueObservation?
    private var removalRevision = 0
    private var removalMounted = false
    #if DEBUG
    private(set) var clientIdentityAtConstruction: ObjectIdentifier?
    #endif

    convenience init(environment: AppEnvironment, sceneState: UIScene.ActivationState, navigator: ScreenNavigator) {
        let content = Content(
            email: AccountEmailStore().email ?? "", phoneName: Self.phoneName,
            build: appBuildPresentation(infoDictionary: Bundle.main.infoDictionary ?? [:]))
        let pages = environment.pages
        let removal: UIViewController = pages.account
            ? RemoveThisPhoneRow(screen: environment.deviceApprovalScreen, style: .settingsCard) : UIViewController()
        let readStorage: @MainActor () async -> String = { await StorageUsage.totalSize() }
        self.init(content: content, phoneRemoval: removal, access: pages.phone ? .live : nil, sceneState: sceneState,
                  followsAccountEmail: pages.account, navigator: navigator, readStorage: pages.phone ? readStorage : nil,
                  accountDeletion: environment.accountDeletion,
                  showsDeletionRequest: environment.accountDeletion != nil && DeviceTokenStore().load() != nil,
                  hasComputer: !environment.computerClients.isEmpty,
                  diagnosticsVisibility: environment.diagnosticsVisibility, pages: pages)
        #if DEBUG
        clientIdentityAtConstruction = ObjectIdentifier(environment.managementClient as AnyObject)
        #endif
    }

    init(content: Content, phoneRemoval: UIViewController, statuses: AppPermissionStatuses = [:],
         access: AppPermissionAccess? = nil, sceneState: UIScene.ActivationState = .foregroundActive,
         clock: MenuPageClock = MenuPageClock(),
         followsAccountEmail: Bool = false, navigator: ScreenNavigator? = nil,
         readStorage: (@MainActor () async -> String)? = nil, accountDeletion: AccountDeletionCenter? = nil,
         showsDeletionRequest: Bool = false, hasComputer: Bool = true, diagnosticsVisibility: DiagnosticsVisibility = .shared,
         pages: AppPages = .all, openWeb: @escaping (URL) -> Void = { UIApplication.shared.open($0) }) {
        self.content = content
        self.openWeb = openWeb
        self.pages = pages
        self.phoneRemoval = phoneRemoval
        self.accountDeletion = accountDeletion
        self.showsDeletionRequest = showsDeletionRequest
        self.hasComputer = hasComputer
        self.followsAccountEmail = followsAccountEmail
        self.diagnosticsVisibility = diagnosticsVisibility
        self.navigator = navigator
        self.readStorage = readStorage
        super.init(title: String(localized: .Settings.menuSettings), statuses: statuses, access: access, sceneState: sceneState, clock: clock, onBack: navigator?.close)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        if pages.account { addChild(phoneRemoval) }
        observeDeletion()
        removalObservation = phoneRemoval.observe(\.preferredContentSize, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                removalRevision += 1
                refresh()
            }
        }
        if followsAccountEmail {
            NotificationCenter.default.addObserver(
                self, selector: #selector(defaultsDidChange), name: UserDefaults.didChangeNotification, object: nil)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        #if DEBUG
        SettingsNavigationTesting.open = { [weak self] in self?.navigator?.open($0) }
        SettingsNavigationTesting.close = { [weak self] in self?.close?() }
        #endif
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let accountDeletion { Task { await accountDeletion.refresh() } }
        guard let readStorage else { return }
        storageTask?.cancel()
        storageTask = Task { [weak self] in
            let total = await readStorage()
            guard !Task.isCancelled, let self else { return }
            content.storageTotal = total
            refresh()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !removalMounted, phoneRemoval.viewIfLoaded?.isDescendant(of: view) == true {
            removalMounted = true
            phoneRemoval.didMove(toParent: self)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        storageTask?.cancel()
        storageTask = nil
        #if DEBUG
        SettingsNavigationTesting.open = nil
        SettingsNavigationTesting.close = nil
        #endif
    }

    private static var phoneName: String {
        #if DEBUG
        if let name = SettingsNavigationTesting.phoneName { return name }
        #endif
        return UIDevice.current.name
    }

    @objc nonisolated private func defaultsDidChange() {
        // Defaults notifications arrive on the writer's thread; page state is touched only after this hop.
        Task { @MainActor [weak self] in
            guard let self, self.parent != nil || self.viewIfLoaded?.window != nil else { return }
            self.content.email = accountEmail.email ?? ""
            self.refresh()
        }
    }

    private var deniedCount: Int { permissionStatuses.values.filter { $0 == .notAllowed }.count }

    private func observeDeletion() {
        guard let accountDeletion else { return }
        let again: @MainActor @Sendable () -> Void = { [weak self] in self?.observeDeletion() }
        withObservationTracking {
            _ = accountDeletion.presentation
            refresh()
        } onChange: {
            Task { @MainActor in again() }
        }
    }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken(RenderState(content: content, deniedCount: deniedCount, removalRevision: removalRevision,
                                    deletion: accountDeletion?.presentation,
                                    showsExperiments: diagnosticsVisibility.canOpenExperiments,
                                    enablesVersionFooter: diagnosticsVisibility.canAttemptReveal))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let permissionValue = deniedCount > 0 ? String(localized: .Settings.permissionsDenied(count: deniedCount)) : nil
        func row(_ title: String, _ symbol: String, value: String? = nil, route: ScreenRoute) -> MenuBox {
            SettingsRows.menuRow(title, icon: symbol, value: value, width: width, category: category)
                .action(title, value: value) { [weak self] in self?.navigator?.open(route) }
        }
        var rows = [row(String(localized: .Settings.setLook), "circle.lefthalf.filled", route: .lookAndFeel)]
        if pages.phone {
            rows.append(row(String(localized: .Settings.appPermissionsTitle), "hand.raised", value: permissionValue, route: .appPermissions))
            rows.append(row(String(localized: .Settings.setStorage), "internaldrive", value: content.storageTotal, route: .storage))
        }
        if hasComputer && pages.account {
            rows.append(row(String(localized: .Settings.vaultRecoveryRow), "key.horizontal.fill", route: .vaultRecovery))
        }
        if pages.phone { rows.append(row(String(localized: .Settings.setDiagnostics), "stethoscope", route: .settings(.diagnostics))) }
        if diagnosticsVisibility.canOpenExperiments {
            rows.append(row(String(localized: .Settings.experimentsTitle), "flask", route: .settings(.experiments)))
        }
        if pages.phone {
            for (title, symbol, page) in [(String(localized: .Settings.legalPrivacy), "lock.doc", Self.privacyPolicy), (String(localized: .Settings.legalTerms), "signature", Self.terms)] {
                rows.append(SettingsRows.menuRow(title, icon: symbol, opensWeb: true, width: width, category: category)
                    .action(title, value: String(localized: .Settings.opensWebsite)) { [weak self] in self?.openWeb(page) })
            }
        }
        rows.append(row(String(localized: .Settings.setLicenses), "doc.text", route: .settings(.licenses)))
        let list = SettingsRows.group(rows, width: width, ruleInset: SettingsRows.inset + SettingsRows.iconColumn)
        var boxes: [MenuBox] = []
        if pages.account { boxes += [accountCard(width: width, category: category), .empty(SettingsRows.cardGap)] }
        if hasComputer && pages.personalization { boxes += [personalizationCard(width: width, category: category), .empty(SettingsRows.cardGap)] }
        boxes.append(list)
        if pages.account { boxes += [.empty(SettingsRows.cardGap), removalCard(width: width, category: category)] }
        return boxes + [version(width: width, category: category)]
    }

    private func personalizationCard(width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let detail = String(localized: .Settings.setPersonalText)
        return SettingsRows.menuRow(String(localized: .Settings.profileTitle), icon: "person.crop.circle", detail: detail, width: width, category: category)
            .card(SettingsRows.cardStyle)
            .action(String(localized: .Settings.profileTitle), value: detail) { [weak self] in self?.navigator?.open(.personalization) }
    }

    private func accountCard(width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let inset = SettingsRows.inset
        let inside = width - 2 * inset
        let email = content.email.isEmpty ? String(localized: .Settings.setSignedIn) : content.email
        // An address can wrap at the domain boundary without splitting either word.
        let wrappingEmail = email.replacingOccurrences(of: "@", with: "@\u{200B}")
        let titleFont = PaperText.font(.title3, category: category, weight: .semibold)
        let title = SettingsRows.text(wrappingEmail, font: titleFont, color: PaperPalette.ink, width: inside)
            .combined(email)
        let phone = SettingsRows.text(content.phoneName, font: SettingsRows.valueFont(category),
                                      color: PaperPalette.inkSoft, width: inside)
        var rows = [title, phone]
        if let deletion = accountDeletion?.presentation {
            let starts = SettingsRows.text(deletion.starts, font: PaperText.font(.subheadline, category: category, weight: .semibold),
                                           color: PaperPalette.ink, width: inside)
            rows.append(starts.inset(top: 4))
            if let failure = deletion.failureSentence {
                rows.append(SettingsRows.text(failure, font: SettingsRows.detailFont(category), color: PaperPalette.brick, width: inside))
            }
            let label = AccountDeletionPresentation.cancelTitle
            let style = PaperButton.Style(kind: .quiet)
            var size = PaperButton.size(for: label, width: inside, category: category, style: style)
            size.height = max(44, size.height)
            rows.append(MenuBox(size: size) { [weak accountDeletion] in
                let button = PaperButton(label, style: style) { Task { await accountDeletion?.cancel() } }
                button.isEnabled = !deletion.isCancelling
                return button
            })
        }
        return MenuBox.column(rows, gap: 12, width: inside)
            .inset(x: inset, top: 16, bottom: 16, width: width).card(SettingsRows.cardStyle)
    }

    private func removalCard(width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        // An account without an email address has it, too: the page lets the person prove it with the way they sign in.
        let offersDeletion = showsDeletionRequest && accountDeletion?.pending == nil
        let height = (phoneRemoval as? RemoveThisPhoneRow)?.measure(width: width, category: category, inGroup: offersDeletion)
            ?? max(51, phoneRemoval.preferredContentSize.height)
        let removal = MenuBox(size: CGSize(width: width, height: height)) { [phoneRemoval] in
            phoneRemoval.view
        }
        guard offersDeletion else { return removal }
        let title = String(localized: .Settings.setDelete)
        let deletion = SettingsRows.menuRow(title, icon: "person.crop.circle.badge.xmark", chevron: false, color: PaperPalette.brick,
                                           width: width, category: category).action(title) { [weak self] in
            self?.navigator?.open(.settings(.deleteAccount))
        }
        return SettingsRows.group([removal, deletion], width: width, ruleInset: SettingsRows.inset + SettingsRows.iconColumn)
    }

    private func version(width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let label = SettingsRows.text(content.build, font: SettingsRows.detailFont(category), color: PaperPalette.inkSoft,
                                      width: width, alignment: .center)
        let footer = label.inset(top: 16, bottom: max(0, 28 - label.size.height), width: width, centered: true)
        guard diagnosticsVisibility.canAttemptReveal else { return footer }
        let build = content.build
        return MenuBox(size: footer.size) { [weak self] in
            let button = SettingsVersionButton(type: .custom)
            let copy = footer.make()
            copy.frame = CGRect(origin: .zero, size: footer.size)
            copy.isUserInteractionEnabled = false
            copy.accessibilityElementsHidden = true
            button.addSubview(copy)
            button.accessibilityLabel = build
            button.addAction(UIAction { [weak self] _ in self?.diagnosticsVisibility.tapAbout() }, for: .touchUpInside)
            return button
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }
}

@MainActor
private final class SettingsVersionButton: UIButton {
    override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        sendActions(for: .touchUpInside)
        return true
    }
}
