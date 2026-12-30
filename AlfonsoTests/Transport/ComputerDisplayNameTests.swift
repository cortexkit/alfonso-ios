import Foundation
import Observation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ComputerDisplayNameTests {
    private let first = "aabbccdd" + String(repeating: "0", count: 56)
    private let second = "eeff0011" + String(repeating: "0", count: 56)

    @Test func computersKeepSameNamedTargetsDistinctEvenWhenOneIsOffline() {
        let rows = ComputerStatus.statuses(
            computers: [(first, "Studio"), (second, "Studio")], polled: true, unreachable: [1],
            lastAnswered: [:], holders: ["agent": 0])

        #expect(rows.map(\.title) == ["Studio · Key aabbccdd", "Studio · Key eeff0011"])
        #expect(rows.map(\.key) == [first, second])
        #expect(rows.map(\.state) == [.answering, .notAnswering(lastAnswered: nil)])
        #expect(rows.map(\.agentCount) == [1, 0])
    }

    @Test func theTwoMachineIDsResolveToTheirDisambiguatedComputerLabels() {
        let names = ComputerDisplayNames(names: [first: "Studio", second: "Studio"],
                                    machineIDs: [first: "01020304aaaa", second: "05060708bbbb"])

        #expect(pairedKey(names.match(machineID: "01020304aaaa")) == first)
        #expect(pairedKey(names.match(machineID: "05060708bbbb")) == second)
        #expect(names.label(for: first) == "Studio · 01020304")
        #expect(names.label(for: second) == "Studio · 05060708")
    }

    @Test func literalNamesStayUnchangedWhenGeneratedNamesWouldCollide() {
        let literal = String(repeating: "3", count: 64)
        let unnamed = String(repeating: "4", count: 64)
        let computer = String(repeating: "5", count: 64)
        let locale = Locale(identifier: "en_US_POSIX")
        let labels = ComputerDisplayNames(
            names: [first: " Studio\t", second: "Studio", literal: "studio · AABBCCDD", unnamed: " \n", computer: "Computer"],
            machineIDs: [first: "aabbccdd1abc", second: "eeff0011abcd", unnamed: "01020304abcd"],
            compare: { $0.compare($1, options: .caseInsensitive, locale: locale) })

        #expect(labels.label(for: first) == "Studio · aabbccdd1")
        #expect(labels.label(for: second) == "Studio · eeff0011")
        #expect(labels.label(for: literal) == "studio · AABBCCDD")
        #expect(labels.label(for: unnamed) == "Computer · 01020304")
        #expect(labels.label(for: computer) == "Computer")
    }

    @Test func commonPrefixesExtendAndInvalidMachineIDsUseKeysForTheWholeGroup() {
        let similar = "aabbccdd1" + String(repeating: "0", count: 55)
        let names = [first: "Studio", similar: " studio\n", second: " Workbench "]
        func labels(_ ids: [String: String]) -> ComputerDisplayNames { .init(names: names, machineIDs: ids) }
        let valid = labels([first: "deadbeefa123", similar: "deadbeefb456"])
        #expect(valid.label(for: first) == "Studio · deadbeefa")
        #expect(valid.label(for: similar) == "studio · deadbeefb")
        #expect(valid.label(for: second) == "Workbench")

        for id in [nil, " \n", "deadbeefa123"] {
            var ids = [first: "deadbeefa123"]
            ids[similar] = id
            let fallback = labels(ids)
            #expect(fallback.label(for: first) == "Studio · Key aabbccdd0")
            #expect(fallback.label(for: similar) == "studio · Key aabbccdd1")
            #expect(fallback.label(for: second) == "Workbench")
        }
    }

    @Test func fullIDCollisionSwitchesTheGroupToKeysAndFullKeyCollisionAddsADot() {
        var names = [first: "Studio", second: "Studio", String(repeating: "f", count: 64): "Studio · 01020304"]
        for length in 8...first.count {
            let key = String(format: "%064x", length)
            names[key] = "Studio · Key \(first.prefix(length))"
        }
        let labels = ComputerDisplayNames(names: names, machineIDs: [first: "01020304", second: "05060708"])
        #expect(labels.label(for: first) == "Studio ·· Key \(first)")
        #expect(labels.label(for: second) == "Studio · Key eeff0011")
        #expect(labels.label(for: String(repeating: "f", count: 64)) == "Studio · 01020304")
        #expect(labels.label(for: String(format: "%064x", first.count)) == "Studio · Key \(first)")
    }

    @Test func generatedLabelsAcrossDifferentNameGroupsAreAlsoDistinct() {
        let other = String(repeating: "3", count: 64)
        let labels = ComputerDisplayNames(names: [first: "", second: "Computer", other: "Computer"],
            machineIDs: [first: "aabbccdd1abc", second: "aabbccdd2abc", other: "ffeeddcc3abc"])
        #expect(labels.label(for: first) == "Computer · aabbccdd1")
        #expect(labels.label(for: second) == "Computer · aabbccdd2")
        #expect(labels.label(for: other) == "Computer · ffeeddcc")
    }

    @Test func aMachineIDMatchIgnoresUnpairedComputersAndDoesNotGuessBetweenPairedOnes() {
        let machine = "0123456789abcdef"
        let IDs = [first: machine, second: machine]
        let one = ComputerDisplayNames(names: [first: ""], machineIDs: IDs)
        #expect(pairedKey(one.match(machineID: machine)) == first)
        #expect(one.label(for: first) == "Computer · 01234567")
        let both = ComputerDisplayNames(names: [first: "", second: "Other Studio"], machineIDs: IDs)
        if case .ambiguous = both.match(machineID: machine) {} else { Issue.record("Neither paired computer wins an ambiguous match") }
    }

    private func pairedKey(_ match: ComputerDisplayNames.MachineMatch) -> String? {
        if case let .paired(key) = match { return key }
        return nil
    }

    @MainActor @Test func theTwoComputerButtonsStillOpenTheirOwnStaticKeys() throws {
        let model = ComputersModel()
        model.update(ComputerStatus.statuses(
            computers: [(first, "Studio"), (second, "Studio")], polled: true, unreachable: [],
            lastAnswered: [:], holders: [:], displayNames: .init(names: [first: "Studio", second: "Studio"], machineIDs: [:])))
        var opened: [ComputerRoute] = []
        let controller = ComputersController(model: model, attention: AttentionModel(), open: { opened.append($0) })
        let cards = controller.render(width: 350, category: .large).dropFirst().dropLast()
        let buttons = try cards.map { try #require($0.make() as? UIButton) }
        #expect(buttons.map(\.accessibilityLabel) == ["Studio · Key aabbccdd, Connected · 0 Fonsos", "Studio · Key eeff0011, Connected · 0 Fonsos"])
        for button in buttons { button.sendActions(for: .touchUpInside) }
        #expect(opened == [.computer(computerKey: first), .computer(computerKey: second)])
    }

    @MainActor @Test func groupedApprovalChangesItsDisplayedLabelsWithoutChangingTheReview() throws {
        typealias Object = [String: Any]
        let fixtures = TestFolders.fixtures
        let data = try Data(contentsOf: fixtures.appendingPathComponent("grant-card-v2.3/cases.json"))
        let cases = try #require((JSONSerialization.jsonObject(with: data) as? Object)?["cases"] as? [Object])
        let example = try #require(cases.first { $0["case"] as? String == "keep-existing-37-rows" })
        let reply = try #require((example["get"] as? Object)?["reply"] as? Object)
        let served = try #require(reply["result"] as? Object)
        let review = try #require(PermissionCard(wire: served, vault: nil))
        let issuedAtMs = review.permissions[0].record.issuedAtMs
        let ids = [first: "10000000000000000000000000000000", second: "20000000000000000000000000000000"]
        let view = GrantReviewView(clock: { issuedAtMs })
        view.frame = CGRect(x: 0, y: 0, width: 360, height: 640)
        view.show(review, reviewExpiresAtMs: nil, state: .pending, onApprove: {}, onDecline: {})
        @MainActor func texts(in view: UIView) -> [String] {
            ((view as? UILabel)?.text).map { [$0] } ?? view.subviews.flatMap { texts(in: $0) }
        }

        view.setComputerDisplayNames(.init(names: [first: "Studio", second: "Studio"], machineIDs: ids))
        view.layoutIfNeeded()
        #expect(texts(in: view).contains("Studio · 10000000"))
        #expect(texts(in: view).contains("Studio · 20000000"))

        let duplicated = try #require(ids[first])
        let duplicateIDs = [first: duplicated, second: duplicated]
        view.setComputerDisplayNames(.init(names: [first: "Workbench", second: "Studio"], machineIDs: duplicateIDs))
        view.layoutIfNeeded()
        #expect(texts(in: view).contains("Computer"))
        #expect(!texts(in: view).contains("Workbench"))
    }

    @MainActor @Test func ordinaryApprovalNamesFollowTheirOriginalSourceKeys() {
        let store = ElicitationStore(clients: [LabelOnlyClient(computerID: first), LabelOnlyClient(computerID: second)])
        var paired = [first: "Studio", second: "Studio"]
        store.pairedDisplayNames = { .init(names: paired, machineIDs: [:]) }
        #expect(store.displayComputerNames(fixtureNames: []) == ["Studio · Key aabbccdd", "Studio · Key eeff0011"])

        paired[second] = "Workbench"
        #expect(store.displayComputerNames(fixtureNames: []) == ["Studio", "Workbench"])

        paired.removeValue(forKey: first)
        #expect(store.displayComputerNames(fixtureNames: []) == ["", "Workbench"])
    }

    @MainActor @Test func anOpenApprovalFollowsTheSecondComputersFirstConnectionAndRename() async throws {
        // Keep the request and its countdown fixed. Only a change to the
        // paired names can update this already visible card.
        let wire = ConsentFixture.record()
        let store = ElicitationStore(clients: [LabelOnlyClient(computerID: first), LabelOnlyClient(computerID: second, card: ConsentFixture.data(wire))])
        let source = ApprovalLabels()
        source.names = [first: "Studio", second: "Studio"]
        source.ids = [first: "01020304aaaa"]
        store.pairedDisplayNames = { .init(names: source.names, machineIDs: source.ids) }
        var record = try ElicitationRecord(wire: wire)
        record.computer = 1
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let page = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio", "Studio"],
            clock: { Date(timeIntervalSince1970: 1_700_000_001) }, sceneState: .foregroundInactive)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, make: { page }) { window, _ in
            let body = try #require(page.view.subviews.compactMap { $0 as? ApprovalPageView }.first)
            @MainActor func targets() -> [String] {
                SecretUseSamples.accessibilityLabels(in: body).filter { $0.hasPrefix("On ") }
            }
            try await readTestProgress { targets() == ["On Studio · Key eeff0011"] }
            source.ids[second] = "05060708bbbb"
            try await readTestProgress { targets() == ["On Studio · 05060708"] }
            source.names[second] = "Workbench"
            try await readTestProgress { targets() == ["On Workbench"] }
            #expect(body.window === window)
            #expect(store.desk.open == store.deskRequest(for: record))
            #expect(store.record(id: record.id) == record)
            #expect(page.screenReconfigurations == 1)
        }
    }
}

@MainActor @Observable private final class ApprovalLabels {
    var names: [String: String] = [:]
    var ids: [String: String] = [:]
}

private actor LabelOnlyClient: ManagementClient {
    nonisolated let computerID: String?
    /// The request that an open page reads again. Without one, nothing is read.
    private let card: Data?

    init(computerID: String, card: Data? = nil) { (self.computerID, self.card) = (computerID, card) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.consentGet.rawValue, let card { return card }
        Issue.record("Resolving a display label must not call a computer")
        throw CancellationError()
    }
}
