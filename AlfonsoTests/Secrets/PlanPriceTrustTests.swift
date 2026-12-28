import Foundation
import Testing
import UIKit
@testable import Alfonso
import SubcFed
@testable import AlfonsoTestSupport

/// A computer that answers each `plan.prices` read as told and records every
/// call, with gates to hold an answer or a change back.
private actor PriceVault: ManagementClient {
    enum Answer: Sendable { case body(Data), refused(String), offline }

    private let list: Data
    private let changes: [String: Data]
    private var current: Answer
    private var nextRead: ConnectionLatch?
    private var dispatch: ConnectionLatch?
    private(set) var sent: [String] = []
    private(set) var admissions = 0

    init(_ answer: Answer) throws {
        current = answer
        list = try ManageSamples.listBody()
        var changes: [String: Data] = [:]
        for operation in [FedOperation.manageSetPlan, .manageSetChargeBasis] {
            let recorded = try ManageSamples.recorded(operation, "success", "success")
            changes[operation.rawValue] = try ManageSamples.body(recorded.reply, method: operation.rawValue)
        }
        self.changes = changes
    }

    func answer(_ answer: Answer) { current = answer }
    /// Holds the answer to the next price read, fixed when the read arrives.
    func holdNextRead(_ gate: ConnectionLatch) { nextRead = gate }
    func holdDispatch(_ gate: ConnectionLatch) { dispatch = gate }
    var writes: [String] { sent.filter { $0.hasPrefix("manage.") } }
    var priceReads: Int { sent.filter { $0 == FedOperation.planPrices.rawValue }.count }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        sent.append(method)
        if method == FedOperation.connectorsList.rawValue { return list }
        guard method == FedOperation.planPrices.rawValue else {
            guard let reply = changes[method] else { throw FedFailure.disconnected }
            return reply
        }
        let answer = current
        if let gate = nextRead {
            nextRead = nil
            await gate.wait()
        }
        switch answer {
        case let .body(data): return data
        case let .refused(code): throw ManagementCallError(message: "refused", code: code)
        case .offline: throw FedFailure.disconnected
        }
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        admissions += 1
        await dispatch?.wait()
        guard dispatchAllowed?() == true else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        return .init(body: try await call(method: method, params: params), effect: nil)
    }
}

/// One computer's plan prices belong to one verified model list. These
/// replies are made up here: Model Catalog hasn't published its recorded ones
/// under a release tag yet, so they stay out of `Fixtures` and are read only from a folder named by `PLAN_PRICES_PRIVATE_SAMPLES`.
@MainActor
@Suite struct PlanPriceTrustTests {
    nonisolated static let samples = ProcessInfo.processInfo.environment["PLAN_PRICES_PRIVATE_SAMPLES"].map { URL(fileURLWithPath: $0) }

    static let second = String(repeating: "b", count: 32)

    private static let withdrawn = PriceVault.Answer.refused("catalog_withdrawn")

    static let rowID = "apikey:openai:manage-fixture"

private func prices(_ trust: String?, provider: String = "openai", minorUnits: Int = 2000) throws -> PlanPrices {
        try PlanPrices.decode(PlanPriceTrustTestsHelpers.reply(trust: trust, provider: provider, minorUnits: minorUnits))
    }

    // MARK: Reading a reply

    @Test(.enabled(if: PlanPriceTrustTests.samples != nil)) func theRecordedRepliesRead() throws {
        let folder = try #require(Self.samples)
        func body(_ name: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent("\(name).json")) }
        let verified = try PlanPrices.decode(body("verified"))
        let recovered = try PlanPrices.decode(body("recovered"))
        #expect(verified.trustID?.count == 32 && recovered.trustID?.count == 32 && verified.trustID != recovered.trustID)
        for reply in [verified, recovered] {
            let choices = reply.choices(for: "openai")
            #expect(reply.plans.count == 5)
            #expect(choices.map(\.tier) == ["plus", "pro_100", "pro_200", "pro_500"])
            #expect(choices.compactMap { $0.price?.minorUnits } == [2000, 10000, 20000, 50000])
        }
        let refusal = #expect(throws: ManagementCallError.self) { try PlanPrices.decode(body("withdrawn")) }
        #expect(refusal?.code == "catalog_withdrawn")
    }

@Test func aReplySaysWhichListItCameFromOrThatItWasWithdrawn() throws {
        #expect(try prices(PlanPriceTrustTestsHelpers.first).trustID == PlanPriceTrustTestsHelpers.first)
        let old = try prices(nil)
        #expect(old.trustID == nil && old.plans.map(\.tier) == ["pro"])
        for body in [#"{"code":"catalog_withdrawn","message":"m","detail":{}}"#, #"{"error":{"code":"catalog_withdrawn"}}"#] {
            let refusal = #expect(throws: ManagementCallError.self) { try PlanPrices.decode(Data(body.utf8)) }
            #expect(refusal?.code == "catalog_withdrawn")
        }
        // As Model Catalog answers while it can't read a list: no detail and no trust id.
        let unavailable = #expect(throws: ManagementCallError.self) {
            try PlanPrices.decode(Data(#"{"code":"unavailable","message":"m"}"#.utf8))
        }
        #expect(unavailable?.code == "unavailable" && unavailable?.malformedReply != true)
        for trust in ["7", "null", #""""#] {
            let refusal = #expect(throws: ManagementCallError.self) {
                try PlanPrices.decode(Data("{\"prices\":[],\"trust_id\":\(trust)}".utf8))
            }
            #expect(refusal?.code == nil && refusal?.malformedReply == true)
        }
    }

    // MARK: One set per trust id

    @Test func aNewTrustIDReplacesEveryProvidersPlans() throws {
        let book = PlanPriceBook()
        try book.accept(prices(PlanPriceTrustTestsHelpers.first), for: "openai", read: book.begin())
        try book.accept(prices(PlanPriceTrustTestsHelpers.first, provider: "anthropic"), for: "anthropic", read: book.begin())
        #expect(Set(book.plans.keys) == ["openai", "anthropic"])
        let draft = try #require(book.draft(for: "openai"))
        try book.accept(prices(PlanPriceTrustTestsHelpers.first), for: "openai", read: book.begin())
        #expect(book.holds(draft) && draft.lease.isLive)

        // The rates are the same; only the list they came from changed.
        try book.accept(prices(Self.second), for: "openai", read: book.begin())
        #expect(book.trustID == Self.second && Set(book.plans.keys) == ["openai"])
        #expect(!book.holds(draft) && !draft.lease.isLive)
        #expect(book.draft(for: "openai")?.plans == draft.plans)
    }

@Test func repliesWithoutATrustIDReadOnlyUntilOneIsSeen() throws {
        let book = PlanPriceBook()
        try book.accept(prices(nil), for: "openai", read: book.begin())
        #expect(book.plans["openai"]?.count == 1 && book.trustID == nil)
        try book.accept(prices(PlanPriceTrustTestsHelpers.first), for: "openai", read: book.begin())
        try book.accept(prices(nil, minorUnits: 9900), for: "openai", read: book.begin())
        #expect(book.trustID == PlanPriceTrustTestsHelpers.first)
        #expect(book.plans["openai"]?.first?.price?.minorUnits == 2000)
        #expect(!book.wasRead("openai", after: book.started - 1))
    }

@Test func aWithdrawalOutlivesLateAndUnverifiedReplies() throws {
        let book = PlanPriceBook()
        try book.accept(prices(PlanPriceTrustTestsHelpers.first), for: "openai", read: book.begin())
        let draft = try #require(book.draft(for: "openai"))
        let refused = book.begin()
        let late = book.begin()
        book.withdraw(read: refused)
        #expect(book.isWithdrawn && book.plans.isEmpty && book.providerNames.isEmpty && !draft.lease.isLive)
        // Sent before the withdrawal was known, so it may predate it.
        try book.accept(prices(PlanPriceTrustTestsHelpers.first), for: "openai", read: late)
        #expect(book.isWithdrawn && book.plans.isEmpty)
        // A reply that names no list can't end a withdrawal.
        try book.accept(prices(nil), for: "openai", read: book.begin())
        #expect(book.isWithdrawn && book.plans.isEmpty)

        try book.accept(prices(PlanPriceTrustTestsHelpers.first), for: "openai", read: book.begin())
        #expect(!book.isWithdrawn && book.plans["openai"]?.count == 1)
        #expect(!book.holds(draft))
    }

@Test func aWithdrawalWithNoEarlierPricesStillNeedsATrustID() throws {
        let book = PlanPriceBook()
        book.withdraw(read: book.begin())
        try book.accept(prices(nil), for: "openai", read: book.begin())
        #expect(book.isWithdrawn && book.plans.isEmpty)
    }

@Test func anOlderOverlappingReplyChangesNothing() throws {
        let book = PlanPriceBook()
        let older = book.begin()
        let refused = book.begin()
        try book.accept(prices(Self.second), for: "openai", read: book.begin())
        try book.accept(prices(PlanPriceTrustTestsHelpers.first), for: "openai", read: older)
        book.withdraw(read: refused)
        #expect(!book.isWithdrawn && book.trustID == Self.second)
        // Another provider's older reply under the same trust id still counts.
        let slow = book.begin()
        try book.accept(prices(Self.second), for: "openai", read: book.begin())
        try book.accept(prices(Self.second, provider: "anthropic"), for: "anthropic", read: slow)
        #expect(Set(book.plans.keys) == ["openai", "anthropic"])
    }

    // MARK: Saving a plan

    private func opened(_ vault: PriceVault, computer: SignInsComputer = SignInsPagesTestsHelpers.work,
                       isCurrent: @escaping () -> Bool = { true }) async throws -> (SignInsModel, SignInRow) {
        let model = SignInsModel(computer: computer, paired: [], client: vault, isCurrent: isCurrent)
        await model.load()
        let row = try #require(model.row(Self.rowID))
        await model.loadPlans(for: row)
        return (model, row)
    }

private func save(_ model: SignInsModel, _ row: SignInRow, _ draft: PlanPriceDraft) async {
        await model.perform(row.setPlan(tier: "pro"), rowID: row.id, place: .facts, reviewed: row, draft: draft)
    }

@Test func aPlanIsSavedOnceAfterAFreshCheckReturnsTheSamePrices() async throws {
        let vault = try PriceVault(.body(PlanPriceTrustTestsHelpers.reply(trust: PlanPriceTrustTestsHelpers.first)))
        let (model, row) = try await opened(vault)
        await save(model, row, try #require(model.planDraft(for: row)))
        #expect(await vault.sent == ["connectors.list", "plan.prices", "plan.prices", "manage.set_plan", "connectors.list"])
        #expect(model.actionWarning == nil)
    }

enum Refusal: CaseIterable, Sendable { case withdrawn, trustID, price, outage, unavailable, noTrustID }

@Test(arguments: Refusal.allCases)
    func nothingIsSentWhenTheFreshCheckDiffers(_ refusal: Refusal) async throws {
        let vault = try PriceVault(.body(PlanPriceTrustTestsHelpers.reply(trust: PlanPriceTrustTestsHelpers.first)))
        let (model, row) = try await opened(vault)
        let draft = try #require(model.planDraft(for: row))
        let line: String?
        switch refusal {
        case .withdrawn:
            await vault.answer(Self.withdrawn)
            line = nil
        case .trustID:
            await vault.answer(.body(try PlanPriceTrustTestsHelpers.reply(trust: Self.second)))
            line = "The plan list changed. Review the current prices before saving."
        case .price:
            await vault.answer(.body(try PlanPriceTrustTestsHelpers.reply(trust: PlanPriceTrustTestsHelpers.first, minorUnits: 2500)))
            line = "The plan list changed. Review the current prices before saving."
        case .outage:
            await vault.answer(.offline)
            line = "Couldn’t check the plan prices. Nothing changed. Try again."
        case .unavailable:
            // Model Catalog can't answer now, which says nothing about its list.
            await vault.answer(.refused("unavailable"))
            line = "Couldn’t check the plan prices. Nothing changed. Try again."
        case .noTrustID:
            await vault.answer(.body(try PlanPriceTrustTestsHelpers.reply(trust: nil)))
            line = "Couldn’t check the plan prices. Nothing changed. Try again."
        }
        await save(model, row, draft)
        #expect(await vault.admissions == 0)
        #expect(await vault.priceReads == 2)
        #expect(model.actionWarning?.line == line && model.sending == nil)
        #expect(model.pricesWithdrawn(for: row) == (refusal == .withdrawn))
        // An outage keeps the prices the person was shown.
        #expect(model.planChoices(for: row).isEmpty == (refusal == .withdrawn))
        #expect(model.prices.holds(draft) == [.outage, .unavailable, .noTrustID].contains(refusal))
    }

    /// Which refusals pass by themselves is told by their code, not their text.
    @Test(arguments: [("unavailable", true), ("no_coverage", false), ("bad_request", false), ("later_code", true)])
    func onlyARefusalThatCanPassIsAskedAboutAgain(_ code: String, _ canPass: Bool) async throws {
        let vault = try PriceVault(.body(PlanPriceTrustTestsHelpers.reply(trust: PlanPriceTrustTestsHelpers.first)))
        let (model, row) = try await opened(vault)
        let shown = model.planChoices(for: row)
        await vault.answer(.refused(code))
        await model.loadPlans(for: row)
        #expect(await vault.priceReads == 2)
        #expect(model.planChoices(for: row) == shown && shown.count == 1 && !model.pricesWithdrawn(for: row))

        // The page's next check, a minute later.
        await vault.answer(.body(try PlanPriceTrustTestsHelpers.reply(trust: PlanPriceTrustTestsHelpers.first, minorUnits: 2500)))
        await model.loadPlans(for: row)
        #expect(await vault.priceReads == (canPass ? 3 : 2))
        #expect(model.planChoices(for: row).first?.price?.minorUnits == (canPass ? 2500 : 2000))

        // A page opened later asks once more.
        let (later, laterRow) = try await opened(vault)
        #expect(later.planChoices(for: laterRow).first?.price?.minorUnits == 2500)
    }

@Test func aWithdrawalWhileTheSaveWaitsStopsIt() async throws {
        let vault = try PriceVault(.body(PlanPriceTrustTestsHelpers.reply(trust: PlanPriceTrustTestsHelpers.first)))
        let (model, row) = try await opened(vault)
        let draft = try #require(model.planDraft(for: row))
        let gate = ConnectionLatch()
        await vault.holdDispatch(gate)
        defer { Task { await gate.release() } }
        let write = Task { await save(model, row, draft) }
        try await readTestProgress { await vault.admissions == 1 }
        await vault.answer(Self.withdrawn)
        await model.loadPlans(for: row)
        #expect(model.pricesWithdrawn(for: row))
        await gate.release()
        await write.value
        #expect(await vault.writes.isEmpty)
        #expect(await vault.admissions == 1)
        #expect(model.note == nil && model.actionWarning == nil)
    }

@Test func aReplacedAccountsLateCheckSendsNothing() async throws {
        let vault = try PriceVault(.body(PlanPriceTrustTestsHelpers.reply(trust: PlanPriceTrustTestsHelpers.first)))
        let account = CatalogReviewLifetime()
        let (model, row) = try await opened(vault, isCurrent: { account.isLive })
        let draft = try #require(model.planDraft(for: row))
        let gate = ConnectionLatch()
        await vault.holdNextRead(gate)
        defer { Task { await gate.release() } }
        let write = Task { await save(model, row, draft) }
        try await readTestProgress { await vault.priceReads == 2 }
        account.revoke()
        await gate.release()
        await write.value
        #expect(await vault.admissions == 0)
        #expect(model.actionWarning?.line == "This sign-in or key is no longer available.")
    }

@Test func aWithdrawalStaysWithItsComputerAcrossItsPages() async throws {
        let vault = try PriceVault(.body(PlanPriceTrustTestsHelpers.reply(trust: PlanPriceTrustTestsHelpers.first)))
        let other = try PriceVault(.body(PlanPriceTrustTestsHelpers.reply(trust: PlanPriceTrustTestsHelpers.first)))
        let (model, row) = try await opened(vault)
        let (neighbor, neighborRow) = try await opened(other, computer: SignInsPagesTestsHelpers.home)
        let neighborDraft = try #require(neighbor.planDraft(for: neighborRow))
        await vault.answer(Self.withdrawn)
        await model.loadPlans(for: row)
        #expect(model.planChoices(for: row).isEmpty)
        #expect(neighbor.planChoices(for: neighborRow).count == 1 && !neighbor.pricesWithdrawn(for: neighborRow))
        await save(neighbor, neighborRow, neighborDraft)
        #expect(await other.writes == ["manage.set_plan"])

        // A page opened later on the same computer still needs a trust id.
        await vault.answer(.body(try PlanPriceTrustTestsHelpers.reply(trust: nil)))
        let (reopened, reopenedRow) = try await opened(vault)
        #expect(reopened.pricesWithdrawn(for: reopenedRow))
        await vault.answer(.body(try PlanPriceTrustTestsHelpers.reply(trust: Self.second)))
        await reopened.loadPlans(for: reopenedRow)
        #expect(!model.pricesWithdrawn(for: row) && model.planChoices(for: row).count == 1)
    }

    // MARK: Cost

    @Test func aCostThePersonSetsIsStillSentDuringAWithdrawal() async throws {
        let vault = try PriceVault(Self.withdrawn)
        let (model, row) = try await opened(vault)
        #expect(model.pricesWithdrawn(for: row))
        await model.perform(row.setChargeBasis(.payPerUse), rowID: row.id, place: .facts, reviewed: row)
        #expect(await vault.writes == ["manage.set_charge_basis"])

        // No default is shown as the row's cost, but the row still opens.
        let page = SignInsPresentation.page(row, computer: "Work MacBook", home: nil, offered: model.offered,
                                            planChoices: model.planChoices(for: row), pricesWithdrawn: true)
        #expect(page.facts == [.init(label: "Plan", value: "Plus"), .init(label: "Cost", value: "Unknown", opens: .cost)])
    }

@Test func removingACostSettingDuringAWithdrawalSaysWhatIsLost() throws {
        let bytes = Data(#"{"rows":[{"id":"k","incarnation":"i","kind":"api_key","name":"OpenAI","fusiform_provider_id":"openai","charge_basis":"metered_api","charge_basis_source":"override","status":{"state":"ok"}}]}"#.utf8)
        let row = try #require(try SignInList.decode(bytes).rows.first)
        #expect(SignInCostChoice.useTheDefault.warning(on: row, pricesWithdrawn: true)
            == "If you remove this setting, the cost will be unknown until CortexKit has a verified model list.")
        #expect(SignInCostChoice.useTheDefault.warning(on: row) == nil)
        #expect(SignInCostChoice.coveredByPlan.warning(on: row, pricesWithdrawn: true) == nil)
        let page = SignInsPresentation.page(row, computer: "Work MacBook", home: nil, offered: Set(SignInsWire.changes),
                                            pricesWithdrawn: true)
        #expect(page.facts.last == .init(label: "Cost", value: "Pay per use", opens: .cost))
    }

    // MARK: Pages and sheets

    private func texts(_ boxes: [MenuBox]) -> [String] {
        func tree(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(tree) }
        return boxes.flatMap { tree($0.make()) }.flatMap { [($0 as? UILabel)?.text, $0.accessibilityLabel].compactMap { $0 } }
    }

@Test func thePageSaysTheListWasWithdrawn() async throws {
        let vault = try PriceVault(.body(PlanPriceTrustTestsHelpers.reply(trust: PlanPriceTrustTestsHelpers.first)))
        let (model, row) = try await opened(vault)
        let page = SignInPage(model: model, rowID: row.id, openAccess: { _ in }, openComputer: { _ in }, close: {})
        let line = "CortexKit no longer trusts its list of AI models and prices. You can choose a plan when it has a verified list again."
        #expect(!texts(page.render(width: 350, category: .large)).contains(line))
        await vault.answer(Self.withdrawn)
        await model.loadPlans(for: row)
        #expect(texts(page.render(width: 350, category: .large)).contains(line))
    }

@Test func aStaleSheetCannotSaveAndReportsItself() async throws {
        let seen = SheetLog()
        let sheet = SignInChoiceSheet(title: "Plan", intro: nil, choices: [.init(id: "pro", title: "Pro", detail: nil, badge: nil)],
                                      selected: nil, footer: [], confirm: "Set", isLive: { seen.live }, onStale: { seen.stale += 1 }) {
            seen.saved.append($0)
        }
        sheet.choose("pro")
        #expect(sheet.canConfirm)
        seen.live = false
        #expect(!sheet.canConfirm)
        _ = sheet.render(width: 350, category: .large)
        _ = sheet.render(width: 350, category: .large)
        try await readTestProgress { seen.stale > 0 }
        seen.live = true
        sheet.confirm()
        #expect(seen.stale == 1 && seen.saved.isEmpty && !sheet.canConfirm)
    }

@Test func aDefaultThatNeedsTheListCannotBeChosen() {
        let choices = SignInCostChoice.allCases.map {
            SignInChoiceSheet.Choice(id: $0.title, title: $0.title, detail: nil, badge: nil)
        }
        let sheet = SignInChoiceSheet(title: "Cost", intro: nil, choices: choices, selected: nil, footer: [], confirm: "Save",
                                      available: { $0 != "Use the default" }, unavailableLine: "Why") { _ in }
        sheet.choose("Use the default")
        #expect(sheet.selected == nil)
        #expect(texts(sheet.render(width: 350, category: .large)).contains("Why"))
        sheet.choose("Pay per use")
        #expect(sheet.canConfirm)
    }

    // MARK: When prices are read again

    @Test func pricesAreReadAgainEachMinuteOnlyOnScreen() async throws {
        let (minutes, tick) = AsyncStream.makeStream(of: Void.self)
        let slept = SleepLog()
        let checks = CheckLog()
        let lifetime = PriceCheckLifetime(sleep: { duration in
            await slept.note(duration)
            for await _ in minutes { return }
            throw CancellationError()
        }, check: { checks.causes.append($0) })
        lifetime.start(in: nil)
        try await readTestProgress { await slept.count == 1 }
        #expect(await slept.last == .seconds(60) && checks.causes.isEmpty)
        tick.yield()
        try await readTestProgress { await slept.count == 2 }
        #expect(checks.causes == [.minute])

        lifetime.setForeground(false)
        lifetime.setForeground(true)
        #expect(checks.causes == [.minute, .foreground])
        lifetime.stop()
        lifetime.setForeground(false)
        lifetime.setForeground(true)
        #expect(checks.causes == [.minute, .foreground])
    }
}

@MainActor private final class SheetLog {
    var live = true
    var stale = 0
    var saved: [String] = []
}

@MainActor private final class CheckLog {
    var causes: [PriceCheckLifetime.Cause] = []
}

private actor SleepLog {
    private(set) var count = 0
    private(set) var last: Duration?
    func note(_ duration: Duration) {
        count += 1
        last = duration
    }
}
