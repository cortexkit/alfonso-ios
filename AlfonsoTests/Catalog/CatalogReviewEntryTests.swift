import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized) struct CatalogReviewEntryTests {
    private static let account = "entry-test"
    private static let key = "entry-request"
    private static let install = "Review installation…"
    private static let update = "Review update…"

    enum Appearance: String, CaseIterable {
        case light, dark, narrowLargeText

        var updates: Bool { self == .dark }
        var style: UIUserInterfaceStyle { self == .dark ? .dark : .light }
        var category: UIContentSizeCategory { self == .narrowLargeText ? .accessibilityExtraExtraExtraLarge : .large }
    }

    @Test(arguments: Appearance.allCases)
    func tappingThePackageActionOpensTheCheckedSheet(_ appearance: Appearance) async throws {
        try await withCatalogNetwork { @MainActor in
            let prepareGate = AsyncStream<Void>.makeStream()
            defer { prepareGate.continuation.finish() }
            let fixture = try Fixture(update: appearance.updates, prepareGate: prepareGate.stream)
            fixture.listPackages()
            let visit = try await Visit(fixture, appearance: appearance)
            defer { visit.leave() }
            let page = try await visit.openPackage(fixture.title)
            let title = appearance.updates ? Self.update : Self.install
            _ = try await visit.button(title, in: page)
            #expect(visit.control(appearance.updates ? Self.install : Self.update, in: page) == nil)
            #expect(await fixture.a.reviewEvents.isEmpty, "Browsing or drawing must not prepare anything")
            try visit.capture("package-\(appearance.rawValue)")
            // The page may have drawn the button anew since.
            try visit.tap(try await visit.button(title, in: page))

            let sheet = try await visit.sheet(showing: "Cancel")
            #expect(visit.text(in: sheet).contains("Checking this package and what it needs…"))
            #expect(visit.text(in: sheet).contains("Version \(fixture.version)"))
            try visit.capture("checking-\(appearance.rawValue)")
            prepareGate.continuation.finish()
            let verb = appearance.updates ? "Update" : "Install"
            _ = try await visit.button("\(verb), then verify it’s you", in: sheet)
            #expect(visit.text(in: sheet).contains("Computer A"))
            let change = [appearance.updates ? "update" : "add": ["name": fixture.package.name, "version": fixture.version]]
            #expect(await fixture.a.reviewEvents == [.init(.catalogReviewPrepare, fields: ["review": "v2"], change: change)])
            #expect(await fixture.b.reviewEvents.isEmpty)
            try await visit.close(sheet, with: "Cancel")
            #expect(visit.model.reviewDecision?.state == .closed)
        }
    }

    @Test(arguments: [false, true])
    func aDrawnOfferDoesNotRetargetAfterReorderingOrLosingSupport(_ losesSupport: Bool) async throws {
        try await withCatalogNetwork { @MainActor in
            let fixture = try Fixture()
            fixture.listPackages()
            let visit = try await Visit(fixture)
            defer { visit.leave() }
            let page = try await visit.openPackage(fixture.title)
            let drawnOnA = try await visit.button(Self.install, in: page)
            #expect(visit.model.reviewOffer(for: fixture.package)?.binding.computerKey == "a")
            fixture.bind(bFirst: true)
            visit.model.update(computers: fixture.ordered(bFirst: true), computerNames: Fixture.names, fleet: [])
            try await readTestProgress("B did not become the first eligible reader") {
                visit.model.reviewOffer(for: fixture.package)?.binding.computerKey == "b"
                    && visit.model.content.computerResultsPartial == false
            }
            if losesSupport { await fixture.a.setPrepareAvailable(false) }
            page.refresh()
            let current = try await visit.button(Self.install, in: page)
            #expect(drawnOnA !== current)
            drawnOnA.sendActions(for: .touchUpInside)

            let sheet = try await visit.sheet(showing: losesSupport ? "Close" : "Install, then verify it’s you", prefix: !losesSupport)
            #expect(visit.text(in: sheet).contains("Computer A"))
            #expect(await fixture.a.reviewEvents.map(\.method) == (losesSupport ? [] : [.catalogReviewPrepare]))
            #expect(await fixture.b.reviewEvents.isEmpty)
            try await visit.close(sheet, with: losesSupport ? "Close" : "Cancel")
        }
    }

    @Test func approvalStaysOnTheSecondComputerAfterLosingTheReply() async throws {
        try await withCatalogNetwork { @MainActor in
            let fixture = try Fixture(approval: "prepare-dependency-only")
            fixture.listPackages()
            let visit = try await Visit(fixture)
            defer { visit.leave() }
            let page = try await visit.openPackage(fixture.title)
            _ = try await visit.button("Review on Computer B…", in: page)
            #expect(visit.control("Review on Computer A…", in: page) == nil)
            #expect(visit.control(Self.install, in: page) == nil)
            #expect(visit.control(Self.update, in: page) == nil)
            #expect(await fixture.a.reviewEvents.isEmpty)
            #expect(await fixture.b.reviewEvents.isEmpty)
            try visit.capture("approval-version")
            // The page can redraw while we check the two computers' events.
            // Tap the button on screen, not an earlier copy.
            try visit.tap(try await visit.button("Review on Computer B…", in: page))
            let approval = "Approve for Computer B, then verify it’s you"
            let sheet = try await visit.sheet(showing: approval)
            #expect(visit.text(in: sheet).contains(approval))
            #expect(visit.control("Approve for Computer A", in: sheet, prefix: true) == nil)
            #expect(visit.text(in: sheet).contains("Needs approval on Computer B"))
            #expect(visit.control("Install, then verify it’s you", in: sheet, prefix: true) == nil)
            #expect(visit.control("Update, then verify it’s you", in: sheet, prefix: true) == nil)
            #expect(await fixture.b.reviewEvents == [.init(.catalogReviewPrepare, fields: ["review": "v2"],
                change: ["approve_here": ["name": fixture.package.name, "version": fixture.version]])])
            try visit.capture("approval-dependency")
            try visit.tap(try await visit.button(approval, in: sheet))
            _ = try await visit.button("Check status", in: sheet)
            try await visit.close(sheet)
            try visit.tap(try await visit.button("Check status", in: page))
            let reopened = try await visit.sheet(showing: "Check status")
            #expect(visit.text(in: reopened).contains("Computer B"))
            #expect(visit.text(in: reopened).contains("Version \(fixture.version)"))
            try visit.tap(try await visit.button("Check status", in: reopened))
            try await readTestProgress { visit.text(in: reopened).contains("The approval was saved.") }
            #expect(await fixture.a.reviewEvents.isEmpty)
            #expect(await fixture.b.claims == [Self.key])
            #expect(await fixture.b.reviewEvents.map(\.method) == [.catalogReviewPrepare, .catalogReviewApplyChecked, .catalogReviewStatus])
            #expect(await fixture.b.reviewEvents.last?.fields == ["request_key": Self.key])
            try await visit.close(reopened)
        }
    }

    @Test func theMissingPublicRowStillOpensTheOriginalPendingDecisionAfterLeaving() async throws {
        try await withCatalogNetwork { @MainActor in
            let applyGate = AsyncStream<Void>.makeStream()
            defer { applyGate.continuation.finish() }
            let status = try Self.recordedBody("states.json", "status-after-lost-reply", method: .catalogReviewStatus)
            let fixture = try Fixture(applyGate: applyGate.stream, status: status)
            fixture.listPackages()
            let first = try await Visit(fixture)
            defer { first.leave() }
            let packagePage = try await first.openPackage(fixture.title)
            try first.tap(try await first.button(Self.install, in: packagePage))
            let initial = try await first.sheet(showing: "Install, then verify it’s you", prefix: true)
            try first.tap(try await first.button("Install, then verify it’s you", in: initial, prefix: true))
            try await readTestProgress("The fake computer never accepted the tracked call") {
                await fixture.a.claims == [Self.key]
            }
            try await first.close(initial)
            first.leave()

            fixture.listPackages(showPackage: false)
            let second = try await Visit(fixture, bFirst: true)
            defer { second.leave() }
            let pending = try await second.openPackage(fixture.package.name)
            #expect(second.model.package(fixture.package) == nil)
            #expect(second.control(Self.install, in: pending) == nil)
            try second.tap(try await second.button("Saving the selection…", in: pending))
            let saving = try await second.sheet(showing: "Close")
            #expect(second.text(in: saving).contains("Saving the selection…"))
            #expect(second.control("Check status", in: saving) == nil)
            #expect(await fixture.a.reviewEvents.map(\.method) == [.catalogReviewPrepare, .catalogReviewApplyChecked])
            try await second.close(saving)

            applyGate.continuation.finish()
            try second.tap(try await second.button("Check status", in: pending))
            let ambiguous = try await second.sheet(showing: "Check status")
            #expect(second.text(in: ambiguous).contains("Computer A"))
            #expect(await fixture.a.reviewEvents.map(\.method) == [.catalogReviewPrepare, .catalogReviewApplyChecked])
            try second.tap(try await second.button("Check status", in: ambiguous))
            try await readTestProgress("The original request's status did not settle") {
                second.text(in: ambiguous).contains("Your yes was saved. The computer installs the package by itself.")
            }
            try await second.close(ambiguous)
            try await readTestProgress("The settled request was never forgotten") { fixture.store.links(accountID: Self.account).isEmpty }
            #expect(await fixture.a.reviewEvents.map(\.method) == [.catalogReviewPrepare, .catalogReviewApplyChecked, .catalogReviewStatus])
            #expect(await fixture.a.reviewEvents.last?.fields == ["request_key": Self.key])
            #expect(await fixture.b.installedReads > 0)
            #expect(await fixture.b.reviewEvents.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func aDetachedTerminalNoticeAppearsOnceOnTheMatchingPackage(_ refused: Bool) async throws {
        try await withCatalogNetwork { @MainActor in
            let applyGate = AsyncStream<Void>.makeStream()
            defer { applyGate.continuation.finish() }
            let outcome: Result<Data, any Error> = if refused {
                .failure(try Self.recordedRefusal("refusals.json", "request-key-conflict"))
            } else {
                .success(try Self.recordedBody("plain-skill.json", "phone-apply", method: .catalogReviewApplyChecked))
            }
            let fixture = try Fixture(applyGate: applyGate.stream, applied: outcome)
            fixture.listPackages()
            let first = try await Visit(fixture)
            defer { first.leave() }
            let page = try await first.openPackage(fixture.title)
            try first.tap(try await first.button(Self.install, in: page))
            let sheet = try await first.sheet(showing: "Install, then verify it’s you", prefix: true)
            try first.tap(try await first.button("Install, then verify it’s you", in: sheet, prefix: true))
            try await readTestProgress { await fixture.a.claims == [Self.key] }
            try await first.close(sheet)
            first.leave()
            applyGate.continuation.finish()
            try await readTestProgress { fixture.store.notice(for: fixture.package, accountID: Self.account) != nil }
            #expect(fixture.store.links(accountID: "another-account").isEmpty)

            fixture.listPackages()
            let second = try await Visit(fixture, bFirst: true)
            defer { second.leave() }
            _ = try await second.openPackage("Other skill")
            #expect(second.presented == nil)
            #expect(fixture.store.notice(for: fixture.package, accountID: Self.account) != nil)
            second.backToList()
            _ = try await second.openPackage(fixture.title)
            let notice = try await second.sheet(showing: "Close")
            let text = refused ? "This request was refused." : "Your yes was saved. The computer installs the package by itself."
            try await readTestProgress("The detached notice was not shown and consumed") {
                second.text(in: notice).contains(text) && fixture.store.links(accountID: Self.account).isEmpty
            }
            try await second.close(notice)
            second.backToList()
            let reopened = try await second.openPackage(fixture.title)
            _ = try await second.button(Self.install, in: reopened)
            #expect(second.presented == nil)
            #expect(fixture.store.links(accountID: Self.account).isEmpty)
            #expect(await fixture.a.reviewEvents.map(\.method) == [.catalogReviewPrepare, .catalogReviewApplyChecked])
            #expect(await fixture.b.reviewEvents.isEmpty)
        }
    }

    private struct Recording: Decodable {
        let name: String
        let reply: String

        private enum CodingKeys: String, CodingKey { case name = "case", reply = "reply_bytes" }
    }

    private static func recordedBody(_ file: String, _ name: String, method: FedOperation) throws -> Data {
        let url = CatalogReviewFixtureInventory.reviewDirectory.appendingPathComponent(file)
        let records = try JSONDecoder().decode([Recording].self, from: Data(contentsOf: url))
        let record = try #require(records.first { $0.name == name })
        return try FedManagementClient.decodeReply(body: Data(record.reply.utf8), method: method.rawValue)
    }

    private static func recordedRefusal(_ file: String, _ name: String) throws -> ManagementCallError {
        try #require(throws: ManagementCallError.self) { try recordedBody(file, name, method: .catalogReviewApplyChecked) }
    }

    private enum ReplayError: Error { case unscripted, lostReply }

    private struct Event: Equatable, Sendable {
        let method: FedOperation
        let fields: [String: String]
        let change: [String: [String: String]]?

        init(_ method: FedOperation, fields: [String: String], change: [String: [String: String]]? = nil) {
            self.method = method
            self.fields = fields
            self.change = change
        }
    }

    private actor Computer: ManagementClient {
        private let installed: Data
        private let prepare: Data?
        private let prepareGate: AsyncStream<Void>?
        private let applyGate: AsyncStream<Void>?
        private let applied: Result<Data, any Error>
        private let status: Data?
        private var prepareAvailable = true
        private(set) var reviewEvents: [Event] = []
        private(set) var claims: [String] = []
        private(set) var installedReads = 0

        init(installed: Data, prepare: Data? = nil, prepareGate: AsyncStream<Void>? = nil, applyGate: AsyncStream<Void>? = nil,
             applied: Result<Data, any Error> = .failure(ReplayError.unscripted), status: Data? = nil) {
            self.installed = installed
            self.prepare = prepare
            self.prepareGate = prepareGate
            self.applyGate = applyGate
            self.applied = applied
            self.status = status
        }

        func setPrepareAvailable(_ value: Bool) { prepareAvailable = value }

        func isOperationAvailable(_ method: String) async -> Bool {
            method != FedOperation.catalogReviewPrepare.rawValue || prepareAvailable
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            switch FedOperation(rawValue: method) {
            case .catalogInstalled:
                installedReads += 1
                return installed
            case .catalogReviewPrepare:
                record(.catalogReviewPrepare, params)
                if let prepareGate { for await _ in prepareGate { break } }
                guard let prepare else { throw ReplayError.unscripted }
                return prepare
            case .catalogReviewStatus:
                record(.catalogReviewStatus, params)
                guard let status else { throw ReplayError.unscripted }
                return status
            case let operation? where method.hasPrefix("catalog.review_"):
                record(operation, params)
                throw ReplayError.unscripted
            default: throw ReplayError.unscripted
            }
        }

        func callTracked(method: String, params: [String: any Sendable],
                         dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
            guard let operation = FedOperation(rawValue: method) else { throw ReplayError.unscripted }
            record(operation, params)
            guard operation == .catalogReviewApplyChecked else { throw ReplayError.unscripted }
            guard dispatchAllowed?() == true else { throw UndispatchedCallError(ManagementDispatchVeto()) }
            claims.append(params["request_key"] as? String ?? "")
            if let applyGate { for await _ in applyGate { break } }
            return try .init(body: applied.get(), effect: nil)
        }

        private func record(_ method: FedOperation, _ params: [String: any Sendable]) {
            reviewEvents.append(.init(method, fields: params.compactMapValues { $0 as? String },
                                      change: params["change"] as? [String: [String: String]]))
        }
    }

    @MainActor private final class Fixture {
        static let names = ["a": "Computer A", "b": "Computer B"]
        let store = CatalogReviewStore(nowMilliseconds: { 100 }, makeRequestKey: { key })
        let a: Computer
        let b: Computer
        let package: CatalogPackageID
        let version: String
        let title: String

        init(update: Bool = false, prepareGate: AsyncStream<Void>? = nil, applyGate: AsyncStream<Void>? = nil,
             applied: Result<Data, any Error> = .failure(ReplayError.lostReply), status: Data? = nil) throws {
            let file = update ? "phone.json" : "plain-skill.json"
            let name = update ? "phone-prepare-board-tidy-update" : "phone-prepare-skill"
            let recorded = try CatalogReviewFixtureBody.restoringDigest(in: recordedBody(file, name, method: .catalogReviewPrepare))
            // The button test needs an actionable update. The original recording lacks
            // the access comparison and is tested separately as a blocked update.
            let prepare = update ? try CatalogReviewFixtureBody.withUnchangedFlowAccess(recorded) : recorded
            let subject = try CatalogReview.decode(prepare).subject
            package = .init(kind: subject.kind.rawValue, name: subject.package.name)
            version = subject.package.version
            title = update ? "Board tidy" : "Hello skill"
            let empty = Data(#"{"packages":[]}"#.utf8)
            let installed = if update {
                try CatalogReviewOfferTestsHelpers.addingUpdateOffer(
                    to: recordedBody("phone.json", "phone-installed", method: .catalogInstalled), for: package, version: version)
            } else { empty }
            a = Computer(installed: installed, prepare: prepare, prepareGate: prepareGate, applyGate: applyGate, applied: applied, status: status)
            b = Computer(installed: empty)
        }

        init(approval: String) throws {
            let frames = try CatalogComputerSamples.installed("approval-here")
            try #require(frames.count == 4)
            let prepare = try CatalogReviewFixtureBody.restoringDigest(in:
                recordedBody("approve-here.json", approval, method: .catalogReviewPrepare))
            let subject = try CatalogReview.decode(prepare).subject
            package = .init(kind: subject.kind.rawValue, name: subject.package.name)
            version = subject.package.version
            title = "Board tidy"
            a = try Computer(installed: FedManagementClient.decodeReply(body: frames[2], method: FedOperation.catalogInstalled.rawValue))
            b = try Computer(installed: FedManagementClient.decodeReply(body: frames[1], method: FedOperation.catalogInstalled.rawValue),
                             prepare: prepare, applied: .failure(ReplayError.lostReply),
                             status: recordedBody("states.json", "status-after-lost-reply", method: .catalogReviewStatus))
        }

        func ordered(bFirst: Bool) -> [CatalogInstalledStore.Computer] {
            let a = CatalogInstalledStore.Computer(publicKey: "a", client: a)
            let b = CatalogInstalledStore.Computer(publicKey: "b", client: b)
            return bFirst ? [b, a] : [a, b]
        }

        func bind(bFirst: Bool) {
            store.setLiveBindings(accountID: account, computers: ordered(bFirst: bFirst))
        }

        func listPackages(showPackage: Bool = true) {
            var listing = catalogRow(kind: package.kind, name: package.name, summary: "A recorded package", title: title)
            listing["latest_version"] = version
            let other = catalogRow(kind: "skill", name: "@example/other", title: "Other skill")
            CatalogURLStub.install([.init(url: CatalogURLStub.browseURL(cursor: nil),
                                          body: catalogPage(rows: showPackage ? [listing, other] : [other]))])
        }
    }

    @MainActor private final class Visit {
        let model: CatalogSessionModel
        let window: UIWindow
        private let navigation: UINavigationController
        private let list: CatalogListPage
        private weak var previous: UIWindow?
        private var stopped = false

        init(_ fixture: Fixture, bFirst: Bool = false, appearance: Appearance = .light) async throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previous = scene.keyWindow
            let window = UIWindow(windowScene: scene)
            self.window = window
            let bounds = scene.effectiveGeometry.coordinateSpace.bounds
            window.frame = appearance == .narrowLargeText ? CGRect(x: 0, y: 0, width: 320, height: bounds.height) : bounds
            window.overrideUserInterfaceStyle = appearance.style
            window.traitOverrides.preferredContentSizeCategory = appearance.category
            let profile = UserProfileStore(computers: { [] }, permitsWrites: false)
            let model = CatalogSessionModel(accountID: account, profileStore: profile,
                readers: .init(publicClient: CatalogURLStub.client()), installed: .init(pollInterval: .seconds(60)), machineIDs: { [:] })
            self.model = model
            fixture.bind(bFirst: bFirst)
            model.useReviewStore(fixture.store)
            model.start(computers: fixture.ordered(bFirst: bFirst), computerNames: Fixture.names)
            let nav = UINavigationController()
            navigation = nav
            let list = CatalogListPage(model: model, onBack: {})
            list.onOpen = { [weak nav, weak model] target, _ in
                guard let nav, let model, case .selection(.package(let id)) = target else { return }
                let page = CatalogPackagePage(model: model, packageID: id, onBack: { [weak nav] in
                    nav?.popViewController(animated: false)
                })
                nav.pushViewController(page, animated: false)
            }
            self.list = list
            nav.setNavigationBarHidden(true, animated: false)
            nav.setViewControllers([list], animated: false)
            // An immediate push during the window's first appearance can put
            // a button under the finger before its page has appeared.
            do { try await AppearanceProbe().show(nav, in: window) }
            catch { leave(); throw error }
        }

        var presented: UIViewController? {
            window.rootViewController?.presentedViewController ?? navigation.presentedViewController
                ?? navigation.topViewController?.presentedViewController
        }

        func openPackage(_ title: String) async throws -> CatalogPackagePage {
            try await readTestProgress { self.model.browse?.state == .complete }
            list.refresh()
            try tap(try await button(title, in: list, prefix: true))
            return try #require(navigation.topViewController as? CatalogPackagePage)
        }

        func backToList() {
            navigation.popToRootViewController(animated: false)
        }

        func leave() {
            guard !stopped else { return }
            stopped = true
            model.stop()
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
            previous?.makeKey()
        }

        func sheet(showing label: String, prefix: Bool = false) async throws -> CatalogReviewSheet {
            try await readTestProgress("The package control did not present a review sheet") {
                self.presented is CatalogReviewSheet
            }
            let sheet = try #require(presented as? CatalogReviewSheet)
            _ = try await button(label, in: sheet, prefix: prefix)
            return sheet
        }

        func close(_ sheet: CatalogReviewSheet, with label: String = "Close") async throws {
            try tap(try await button(label, in: sheet))
            try await readTestProgress("The review sheet did not close") {
                self.presented == nil && sheet.presentingViewController == nil && sheet.transitionCoordinator == nil
            }
        }

        func button(_ label: String, in controller: UIViewController, prefix: Bool = false) async throws -> UIControl {
            try await readTestProgress("Missing visible control: \(label)") {
                self.window.layoutIfNeeded()
                if let control = self.control(label, in: controller, prefix: prefix), self.hittable(control) { return true }
                if let page = controller as? MenuScrollPage, let control = self.control(label, in: page, prefix: prefix) {
                    page.scroll.scrollRectToVisible(control.convert(control.bounds, to: page.scroll), animated: false)
                }
                return false
            }
            return try #require(control(label, in: controller, prefix: prefix))
        }

        func control(_ label: String, in controller: UIViewController, prefix: Bool = false) -> UIControl? {
            guard let view = controller.viewIfLoaded, view.window === window else { return nil }
            return Self.descendants(view).compactMap { $0 as? UIControl }.first { control in
                if prefix { return control.accessibilityLabel?.hasPrefix(label) == true }
                return control.accessibilityLabel == label
            }
        }

        func text(in controller: UIViewController) -> [String] {
            guard let view = controller.viewIfLoaded else { return [] }
            return Self.descendants(view).compactMap { ($0 as? UILabel)?.text }
        }

        private static func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

        private func hittable(_ control: UIControl) -> Bool {
            let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            guard let hit = window.hitTest(center, with: nil) else { return false }
            return hit === control || hit.isDescendant(of: control)
        }

        func tap(_ control: UIControl) throws {
            try #require(control.isEnabled && hittable(control))
            control.sendActions(for: .touchUpInside)
        }

        func capture(_ name: String) throws {
            let device = window.traitCollection.userInterfaceIdiom == .pad ? "ipad" : "phone"
            guard let folder = try TestRenders.folder(device) else { return }
            let capture = try UIKitComparison.capture(window)
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: "entry-\(name)")
            try capture.writeAccessibility(to: folder, named: "entry-\(name)")
        }
    }
}
