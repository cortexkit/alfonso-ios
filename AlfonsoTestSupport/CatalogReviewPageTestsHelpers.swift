import AvatarKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum CatalogReviewPageTestsHelpers {
    static func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    static func views(_ boxes: [MenuBox]) -> [UIView] { boxes.flatMap { descendants($0.make()) } }

    static func buttons(_ boxes: [MenuBox]) -> [UIControl] { views(boxes).compactMap { $0 as? UIControl } }

    static func content(width: CGFloat = 350, category: UIContentSizeCategory = .large,
                                names: CatalogUseNames = .init()) -> CatalogReviewContent {
        .init(layout: .init(width: width, category: category, scale: 2), names: names)
    }

    static func checkDecisionControl(for body: Data, title: String, installedVersion: String? = nil) async throws {
        let fixture = try Fixture(reference: body, prepare: .success(body), installedVersion: installedVersion)
        try #require(await fixture.computer.isOperationAvailable(FedOperation.catalogReviewApplyChecked.rawValue))
        try await fixture.open()
        defer { fixture.model.close() }

        #expect(fixture.model.canApprove)
        let sheet = fixture.sheet()
        let page = try #require(sheet.topViewController as? CatalogReviewPage)
        let footer = page.boxes(content().layout).footer
        let control = try #require(buttons([footer]).first { $0.accessibilityLabel == title })
        #expect(control.isEnabled)
    }

    static func mountedControl(_ title: String, in page: UIViewController) -> UIControl? {
        guard let view = page.viewIfLoaded, view.window != nil else { return nil }
        return descendants(view).compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == title }
    }

    static func control(_ title: String, in page: UIViewController) throws -> UIControl {
        // Back schedules a rebuild of the review. Finish it before keeping a
        // button, or reveal() can replace that button while laying out the page.
        page.viewIfLoaded?.layoutIfNeeded()
        return try #require(mountedControl(title, in: page), "Missing hosted control: \(title)")
    }

    final class Clock: Sendable {
        private let milliseconds = LockedValue(100)
        var now: Int { milliseconds.withLock { $0 } }
        func set(_ value: Int) { milliseconds.withLock { $0 = value } }
    }

    @MainActor final class Fixture {
        let clock: Clock
        let computer: Replay
        let model: CatalogReviewDecisionModel
        let offer: CatalogReviewOffer
        let store: CatalogReviewStore
        let makeVisit: @MainActor () -> CatalogReviewDecisionModel

        init(reference: Data, prepare: Result<Data, any Error>, apply: ManagementCallError? = nil, applyReceipt: Data? = nil,
             source: [Result<Data, any Error>] = [], status: Data? = nil, computerNames: [String: String] = [:],
             installedVersion: String? = nil) throws {
            let review = try CatalogReview.decode(reference)
            let subject = review.subject
            let package = CatalogPackageID(kind: subject.kind.rawValue, name: subject.package.name)
            let account = "test"
            let clock = Clock()
            self.clock = clock
            let client = Replay(prepare: prepare, apply: apply, applyReceipt: applyReceipt, source: source, status: status)
            computer = client
            let computer = CatalogInstalledStore.Computer(publicKey: "studio", client: client)
            let store = CatalogReviewStore(nowMilliseconds: { clock.now })
            self.store = store
            store.setLiveBindings(accountID: account, computers: [computer])
            let json = try JSONSerialization.data(withJSONObject: ["schema": "ck-catalog-browse/v1", "packages": [
                ["kind": package.kind, "name": package.name, "latest_version": subject.package.version],
            ]])
            let browse = try CatalogBrowseResult(packages: CatalogBrowseDecoder.decode(json).packages, state: .complete, isStale: false)
            let installed: [[String: Any]] = installedVersion.map {
                [["kind": package.kind, "name": package.name, "pinned": true, "version": $0,
                  "update": ["version": subject.package.version]]]
            } ?? []
            let inventory = try CatalogInstalledAnswer.decode(JSONSerialization.data(withJSONObject: [
                "packages": installed, "updates": ["complete": true, "checkedAtMs": 700],
            ]))
            let current = CatalogInstalledSnapshot(answer: inventory, freshness: .current)
            let support = CatalogReviewOffer.Support(canReview: true, canReadSource: true, canCompare: true)
            let reader = CatalogReviewOffer.Reader(binding: computer.installedBinding(accountID: account), snapshot: current, support: support)
            offer = try #require(CatalogReviewOffer.select(package: package, browse: browse, readers: [reader]))
            let makeVisit: @MainActor () -> CatalogReviewDecisionModel = {
                CatalogReviewDecisionModel(accountID: account, link: .init(package: package, title: subject.title ?? package.name),
                    store: store, browse: { browse }, computerNames: { computerNames }, reader: { binding, support in
                        .init(binding: binding.installed, snapshot: current, support: support)
                    })
            }
            self.makeVisit = makeVisit
            model = makeVisit()
        }

        func open() async throws {
            let task = try #require(model.open(offer))
            await task.value
        }

        func sheet(for visit: CatalogReviewDecisionModel? = nil, names: [String: String] = ["studio": "Studio"]) -> CatalogReviewSheet {
            CatalogReviewSheet(model: visit ?? model, names: { .init(computers: names) }, ownerCheck: { .faceID })
        }
    }

    actor Replay: ManagementClient {
        private var prepare: Result<Data, any Error>
        private let apply: ManagementCallError?
        private let applyReceipt: Data?
        private let status: Data?
        private var source: [Result<Data, any Error>]
        private(set) var methods: [String] = []
        private(set) var sourceOffsets: [Int] = []
        private(set) var connectionParams: [String: any Sendable]?
        private(set) var sentSelections: [String: [String]]?
        private var connectionReply: Data?
        private var getReply: Result<Data, any Error>?

        func setConnectionReply(_ data: Data) { connectionReply = data }
        func setPreparedReply(_ data: Data) { prepare = .success(data) }
        func setGetReply(_ data: Data) { getReply = .success(data) }
        func setGetFailure(_ error: ManagementCallError) { getReply = .failure(error) }

        func isOperationAvailable(_ method: String) async -> Bool {
            method != FedOperation.connectDescribe.rawValue || connectionReply != nil
        }

        init(prepare: Result<Data, any Error>, apply: ManagementCallError?, applyReceipt: Data?,
             source: [Result<Data, any Error>], status: Data?) {
            self.prepare = prepare
            self.apply = apply
            self.applyReceipt = applyReceipt
            self.source = source
            self.status = status
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            methods.append(method)
            if method == FedOperation.connectDescribe.rawValue, let connectionReply {
                connectionParams = params
                return connectionReply
            }
            if method == "catalog.review_prepare" { return try prepare.get() }
            if method == "catalog.review_get", let getReply { return try getReply.get() }
            if method == "catalog.review_status", let status { return status }
            if method == "catalog.review_source", let offset = params["offset"] as? Int {
                sourceOffsets.append(offset)
                if !source.isEmpty { return try source.removeFirst().get() }
            }
            throw ManagementCallError(message: "Unscripted read")
        }

        func callTracked(method: String, params: [String: any Sendable],
                         dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
            methods.append(method)
            guard dispatchAllowed?() == true else { throw UndispatchedCallError(ManagementDispatchVeto()) }
            sentSelections = params["selections"] as? [String: [String]]
            if let apply { throw apply }
            if let applyReceipt { return .init(body: applyReceipt, effect: nil) }
            throw ManagementCallError(message: "Unexpected apply")
        }
    }
}
