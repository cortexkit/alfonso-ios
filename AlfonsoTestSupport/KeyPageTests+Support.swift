import Darwin
import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// A Back swipe that a test starts, moves and cancels.
@MainActor final class CatalogKeyInteractiveBack: UIPercentDrivenInteractiveTransition,
    UINavigationControllerDelegate, UIViewControllerAnimatedTransitioning {
    private(set) var interactionInFlight = false

    override func startInteractiveTransition(_ transitionContext: any UIViewControllerContextTransitioning) {
        super.startInteractiveTransition(transitionContext)
        interactionInFlight = true
    }

    override func cancel() {
        super.cancel()
        interactionInFlight = false
    }

    func navigationController(_ navigationController: UINavigationController, animationControllerFor operation: UINavigationController.Operation,
                              from fromVC: UIViewController, to toVC: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        operation == .pop ? self : nil
    }

    func navigationController(_ navigationController: UINavigationController,
                              interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning) -> (any UIViewControllerInteractiveTransitioning)? {
        self
    }

    func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval { 0.3 }

    func animateTransition(using transitionContext: any UIViewControllerContextTransitioning) {
        guard let from = transitionContext.view(forKey: .from), let to = transitionContext.view(forKey: .to),
              let destination = transitionContext.viewController(forKey: .to) else {
            transitionContext.completeTransition(false)
            return
        }
        to.frame = transitionContext.finalFrame(for: destination)
        transitionContext.containerView.insertSubview(to, belowSubview: from)
        UIView.animate(withDuration: transitionDuration(using: transitionContext)) {
            from.transform = CGAffineTransform(translationX: from.bounds.width, y: 0)
        } completion: { _ in
            from.transform = .identity
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        }
    }
}

actor CatalogKeyGate<Value: Sendable> {
    private var pending: [CheckedContinuation<Value, Never>] = []
    private var resolved: Value?
    private(set) var didStart = false

    func wait() async -> Value {
        didStart = true
        if let resolved { return resolved }
        return await withCheckedContinuation { pending.append($0) }
    }

    func finish(_ value: Value) {
        guard resolved == nil else { return }
        resolved = .some(value)
        pending.forEach { $0.resume(returning: value) }
        pending.removeAll()
    }
}

@MainActor final class CatalogKeyUIKitFixture {
    enum Event { case target, get, deposit, lookup, install }

    actor Computer: CatalogConnection {
        nonisolated let computerID: String?
        let body: Data
        let vaultKeys: Data
        let describe: Data
        let beforeTarget: @Sendable () async -> Void
        private var events: [Event] = []
        private var descriptionAvailable = true
        private var loseReply = false
        private var existingKey = false
        private var beforeDeposit: CatalogKeyGate<Void>?
        private var keyFormWithdrawn = false
        private var vaultKeysUnreachable = false
        private var descriptionHold: CatalogKeyGate<Void>?
        private(set) var depositedReferences: [String] = []

        init(computerID: String, body: Data, describe: Data, beforeTarget: @escaping @Sendable () async -> Void) throws {
            self.computerID = computerID
            self.body = body
            self.describe = describe
            self.beforeTarget = beforeTarget
            let member = try #require(ComputerFingerprint.vaultMember(computerID: computerID))
            let key = ["state": "current", "key_id": "0123456789abcdef", "pub": String(repeating: "03", count: 32)]
            vaultKeys = try JSONSerialization.data(withJSONObject: ["member_id": member, "keys": [key]])
        }

        func count(_ event: Event) -> Int { events.filter { $0 == event }.count }
        func loseDepositReply() { loseReply = true }
        func refuseExistingKey() { existingKey = true }
        func hideDescription() { descriptionAvailable = false }
        func pauseBeforeDeposit() { beforeDeposit = CatalogKeyGate<Void>() }
        func depositIsPaused() async -> Bool { await beforeDeposit?.didStart == true }
        func resumeDeposit() async {
            let gate = beforeDeposit
            beforeDeposit = nil
            await gate?.finish(())
        }
        /// Later descriptions still name the provider but no longer offer its form.
        func withdrawKeyForm() { keyFormWithdrawn = true }
        func restoreKeyForm() { keyFormWithdrawn = false }
        func dropVaultKeyReads() { vaultKeysUnreachable = true }
        /// Parks the next description reads until `releaseDescriptions`.
        func holdDescriptions() { descriptionHold = CatalogKeyGate<Void>() }
        func descriptionIsHeld() async -> Bool { await descriptionHold?.didStart == true }
        func releaseDescriptions() async {
            let gate = descriptionHold
            descriptionHold = nil
            await gate?.finish(())
        }

        func isOperationAvailable(_ method: String) async -> Bool {
            method != "connect.describe" || descriptionAvailable
        }

        func catalogOffers() async -> CatalogOffers? { .init(session: 1, reviews: true) }
        func reach() async {}
        func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
            AsyncStream { stream in stream.yield(()); stream.finish() }
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            switch method {
            case "catalog.review_prepare": return body
            case "catalog.review_get":
                events.append(.get)
                return body
            case "connect.describe":
                guard descriptionAvailable else { throw ManagementCallError(message: "Description unavailable") }
                await descriptionHold?.wait()
                guard keyFormWithdrawn else { return describe }
                let reply = try #require(JSONSerialization.jsonObject(with: describe) as? [String: Any])
                let providers = try #require(reply["providers"] as? [String: [String: Any]])
                let withdrawn = providers.mapValues { $0.merging(["fields": NSNull()]) { _, null in null } }
                return try JSONSerialization.data(withJSONObject: ["providers": withdrawn])
            case "secret.deposit_keys":
                events.append(.target)
                await beforeTarget()
                if vaultKeysUnreachable { throw FedFailure.disconnected }
                return vaultKeys
            default: throw ManagementCallError(message: "Unscripted read")
            }
        }

        func callTracked(method: String, params: [String: any Sendable],
                         dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
            if method == "catalog.review_apply_checked" { events.append(.install) }
            guard method == "key.deposit" else { throw UndispatchedCallError(ManagementDispatchVeto()) }
            await beforeDeposit?.wait()
            guard dispatchAllowed?() == true else { throw UndispatchedCallError(ManagementDispatchVeto()) }
            events.append(.deposit)
            if let reference = params["connect_ref"] as? String { depositedReferences.append(reference) }
            if loseReply { throw ManagementTrackedCallError(effect: "invented-effect", underlying: FedFailure.disconnected) }
            if existingKey { throw ManagementCallError(message: "Invented refusal", code: "exists") }
            return .init(body: Self.receipt, effect: nil)
        }

        func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
            events.append(.lookup)
            #expect(effect == "invented-effect" && method == "key.deposit")
            return Self.receipt
        }

        private static let receipt = Data(#"{"id":"invented-receipt","incarnation":"0123456789abcdef0123456789abcdef"}"#.utf8)
    }

    private final class DeviceCheck: OperatorAuthenticating, Sendable {
        private let count = LockedValue(0)
        private let proceed: @Sendable () async -> Void
        init(proceed: @escaping @Sendable () async -> Void) { self.proceed = proceed }
        var total: Int { count.withLock { $0 } }
        func authenticate(action: OperatorAction) async throws {
            count.withLock { $0 += 1 }
            await proceed()
        }
    }

    let client: Computer
    let driver: CatalogDriver
    private let hands: PretendCatalog
    private let signIns: CatalogReviewSignIns
    private let dependencies: KeySave.Dependencies
    private let checks: DeviceCheck
    var deviceChecks: Int { checks.total }

    private init(client: Computer, driver: CatalogDriver, hands: PretendCatalog,
                 authenticate: @escaping @Sendable () async -> Void) throws {
        self.client = client
        self.driver = driver
        self.hands = hands
        signIns = CatalogReviewSignIns(driver: driver)
        let checks = DeviceCheck(proceed: authenticate)
        self.checks = checks
        let key = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 0x13, count: 32))
        dependencies = .init(authenticator: checks, loadKey: { key })
    }

    isolated deinit { driver.stop() }

    func expireReview() async throws {
        let expiry = try #require(driver.sheet?.endsAt)
        hands.clock.turn(by: expiry - driver.clockNow)
        try await readTestProgress("The review did not reach its deadline") {
            if driver.needs() == nil { return true }
            if hands.clock.isWaitedFor(within: 1_000) { hands.clock.turn(by: 1_000) }
            return false
        }
    }

    static func open(fileForm: Bool = false, twoFlows: Bool = false, collidingTitles: Bool = false,
                      withSelection: Bool = false, sameComputerName: Bool = false, describe: Data? = nil,
                     beforeTarget: @escaping @Sendable () async -> Void = {},
                     authenticate: @escaping @Sendable () async -> Void = {}) async throws -> CatalogKeyUIKitFixture {
        let body = try reviewBody(fileForm: fileForm, twoFlows: twoFlows, collidingTitles: collidingTitles,
                                  withSelection: withSelection, connectRef: defaultConnectRef)
        let computerID = String(repeating: "07", count: 32)
        let account = "ui-fixture"
        let description = describe ?? (fileForm ? Data(#"{"providers":{"appstoreconnect":{"display_name":"App Store Connect","mode":"key","connected":false,"fields":[{"name":"issuer_id","kind":"text","label":"Issuer ID","max_bytes":36},{"name":"key_id","kind":"text","label":"Key ID","max_bytes":10},{"name":"private_key","kind":"file","label":"Private key (.p8)","max_bytes":4096}]}}}"#.utf8)
            : Data(#"{"providers":{"openai":{"display_name":"OpenAI (API Key)","mode":"key","connected":false}}}"#.utf8))
        let client = try Computer(computerID: computerID, body: body, describe: description, beforeTarget: beforeTarget)
        let leases = PairingLeases()
        leases.set(accountID: account, computers: [.init(publicKey: computerID, client: client)])
        let lease = try #require(leases.lease(accountID: account, computerKey: computerID))
        let review = try #require(PretendCatalog.object(body)["result"] as? [String: Any])
        let subject = try #require(review["subject"] as? [String: Any])
        let key = try CatalogRules.PackageKey(kind: #require(subject["kind"] as? String), name: #require(subject["name"] as? String))
        let browse = PretendCatalog.listing(key, title: subject["title"] as? String ?? key.name)
        let hands = try PretendCatalog(fetch: { _ in .answer(status: 200, body: browse) }, read: { ask, _ in
            if ask.operation == .installed { return .answer(body: PretendCatalog.emptyInstalled) }
            return await AppCatalogHands(registry: nil, keys: nil).read(ask, at: client)
        })
        let places: [CatalogDriver.Computer] = [
            .init(id: computerID, name: "Studio (paired)", client: client, lease: lease, isLive: { lease.isLive }),
            PretendCatalog.place(.init(String(repeating: "08", count: 32), online: false), name: sameComputerName ? " Studio (paired) " : "Office"),
        ]
        let driver = hands.driver(computers: places)
        driver.appears()
        driver.opens(key)
        func tap() -> CatalogRules.Tap? {
            guard case let .page(page) = driver.package(key), case let .review(_, tap) = page.button else { return nil }
            return tap
        }
        try await readTestProgress("The package did not offer a review") { tap() != nil }
        driver.review(key, try #require(tap()))
        try await readTestProgress("The key review did not arrive") { driver.needs() != nil && driver.review != nil }
        hands.clock.turn(by: max(0, try #require(driver.sheet).readyAt - driver.clockNow))
        return try CatalogKeyUIKitFixture(client: client, driver: driver, hands: hands, authenticate: authenticate)
    }

    private static let defaultConnectRef = "catalog:key-ui-fixture"

    private static func reviewBody(fileForm: Bool, twoFlows: Bool, collidingTitles: Bool, withSelection: Bool,
                                   connectRef: String) throws -> Data {
        let capture = twoFlows ? "phone-prepare-persona-keyed-flows" : "phone-prepare-flow-watch"
        return try PretendCatalog.result(capture, file: "catalog-review-v2/phone-key-provider.json") { review in
            let needs = try #require(review["needs"] as? [[String: Any]])
            review["needs"] = needs.map { need in
                var need = need
                need["connect_ref"] = connectRef
                if fileForm { need["provider"] = "appstoreconnect" }
                return need
            }
            if withSelection {
                let package = try #require(needs.first?["package"] as? String)
                review["picks"] = ["sections": [["key": "target", "label": "Fixture choice", "package": package,
                    "version": "1.0.0", "kind": "destination", "min": 1, "max": 1,
                    "options": [["id": "one", "label": "First option"], ["id": "two", "label": "Second option"]]]]]
            }
            if collidingTitles, var sections = review["sections"] as? [[String: Any]] {
                for index in sections.indices {
                    guard var facts = sections[index]["facts"] as? [[String: Any]] else { continue }
                    for fact in facts.indices {
                        guard var flow = facts[fact]["flow"] as? [String: Any] else { continue }
                        flow["title"] = "The same long title that must wrap instead of losing the version"
                        facts[fact]["flow"] = flow
                    }
                    sections[index]["facts"] = facts
                }
                review["sections"] = sections
            }
        }
    }

    func host(category: UIContentSizeCategory = .large, style: UIUserInterfaceStyle = .light,
              ownerCheck: DeviceOwnerCheck = .faceID,
              run: @MainActor (UIWindow, CatalogReviewSheet, CatalogReviewPage) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, style: style, category: category, make: { UIViewController() }) { window, presenter in
            let sheet = CatalogReviewSheet(driver: driver, ownerCheck: { ownerCheck }, keys: dependencies)
            await withCheckedContinuation { continuation in presenter.present(sheet, animated: false) { continuation.resume() } }
            let parent = try #require(sheet.topViewController as? CatalogReviewPage)
            try await readTestProgress("The catalog review did not mount") {
                parent.viewIfLoaded?.window === window && sheet.transitionCoordinator == nil
            }
            try await run(window, sheet, parent)
        }
    }

    func showFileForm(in sheet: CatalogReviewSheet, ownerCheck: DeviceOwnerCheck = .faceID,
                      read: @escaping @Sendable (URL) async -> String?) async throws -> KeyPage {
        signIns.ask()
        try await readTestProgress("The file-key need was not described") { signIns.key(0) == .add }
        let text = CatalogText(layout: .init(width: 350, category: .large, scale: 3))
        let origins = signIns.origins(0, in: driver.review, text: text)
        let save = try #require(signIns.save(0, origins: origins, dependencies: dependencies, changed: {}))
        sheet.show(KeyPage(save: save, ownerCheck: { ownerCheck }, readFile: read) { [weak sheet] in sheet?.back() })
        return try await Self.child(in: sheet)
    }

    static func child(in sheet: CatalogReviewSheet) async throws -> KeyPage {
        try await readTestProgress("The key page did not mount in the review stack") {
            sheet.topViewController is KeyPage && sheet.topViewController?.viewIfLoaded?.window != nil && sheet.transitionCoordinator == nil
        }
        return try #require(sheet.topViewController as? KeyPage)
    }

    static func openChild(in sheet: CatalogReviewSheet, from parent: CatalogReviewPage) async throws -> KeyPage {
        try await readTestProgress("The Add key action did not mount") { mountedControl("Add key", in: parent) != nil }
        try control("Add key", in: parent).sendActions(for: .touchUpInside)
        return try await child(in: sheet)
    }

    static func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    static func text(in page: UIViewController) -> [String] {
        page.view.layoutIfNeeded()
        return descendants(page.view).compactMap { ($0 as? UILabel)?.text }
    }

    static func mountedControl(_ title: String, in page: UIViewController) -> UIControl? {
        page.view.layoutIfNeeded()
        return descendants(page.view).compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == title }
    }

    static func control(_ title: String, in page: UIViewController) throws -> UIControl {
        try #require(mountedControl(title, in: page), "Missing catalog control: \(title)")
    }

    static func field(_ title: String, in page: UIViewController) throws -> KeyTextField {
        try #require(try control(title, in: page) as? KeyTextField)
    }
}
