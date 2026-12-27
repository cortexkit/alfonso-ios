import Foundation
import Testing
import UIKit
@testable import Alfonso
import SubcFed

/// A computer's vault that answers from the recorded samples and records
/// every call it is sent.
actor RecordedVault: ManagementClient {
    struct Sent: Equatable, Sendable {
        let method: String
        /// The request body as the transport would send it.
        let body: Data

        var params: NSDictionary { ((try? JSONSerialization.jsonObject(with: body)) as? NSDictionary) ?? [:] }
    }

    private(set) var sent: [Sent] = []
    private let list: Data
    private var replies: [String: Data]
    private let offered: Bool

    init(list: Data, replies: [String: Data] = [:], offered: Bool = true) {
        self.list = list
        self.replies = replies
        self.offered = offered
    }

    func answer(_ method: String, with body: Data) { replies[method] = body }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let body = try FedManagementClient.wireParams(params, harness: "h", sessionID: "s", callerDirectory: "/",
                                                      method: method).jsonData()
        sent.append(Sent(method: method, body: body))
        if method == FedOperation.connectorsList.rawValue { return list }
        guard let reply = replies[method] else { throw ManagementCallError(message: "no recorded reply for \(method)") }
        return reply
    }

    nonisolated func isOperationAvailable(_ method: String) async -> Bool {
        method == FedOperation.connectorsList.rawValue || offered
    }
}

private actor SignInActionVault: ManagementClient {
    enum Answer: Sendable { case body(Data), offline }

    private var listing: Answer
    private let change: Answer
    private var firstDispatch: ConnectionLatch?
    private var retryDispatch: ConnectionLatch?
    private var reply: ConnectionLatch?
    private var firstOffer: ConnectionLatch?
    private(set) var listReads = 0
    private(set) var offerReads = 0
    private(set) var admissions = 0
    private(set) var writes: [String] = []

    private let overview: Data

    init(listing: Answer, change: Answer = .offline, overview: Data = Data(#"{"connections":[]}"#.utf8)) {
        self.listing = listing
        self.overview = overview
        self.change = change
    }

    func answerList(_ answer: Answer) { listing = answer }
    func holdFirstDispatch(_ gate: ConnectionLatch) { firstDispatch = gate }
    func holdRetryDispatch(_ gate: ConnectionLatch) { retryDispatch = gate }
    func holdReply(_ gate: ConnectionLatch) { reply = gate }
    func holdFirstOffer(_ gate: ConnectionLatch) { firstOffer = gate }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.connectionsOverview.rawValue { return overview }
        guard method == FedOperation.connectorsList.rawValue else { throw FedFailure.disconnected }
        listReads += 1
        switch listing {
        case let .body(data): return data
        case .offline: throw FedFailure.disconnected
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        offerReads += 1
        if let gate = firstOffer {
            firstOffer = nil
            await gate.wait()
        }
        return method != FedOperation.planPrices.rawValue
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        admissions += 1
        await firstDispatch?.wait()
        guard dispatchAllowed?() == true else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        // Model the transport losing the first prepared session before sending.
        if let retryDispatch {
            admissions += 1
            await retryDispatch.wait()
            guard dispatchAllowed?() == true else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        }
        writes.append(method)
        await reply?.wait()
        switch change {
        case let .body(data): return .init(body: data, effect: "fixture-effect")
        case .offline: throw ManagementTrackedCallError(effect: "fixture-effect", underlying: FedFailure.disconnected)
        }
    }
}

@MainActor
@Suite struct SignInsPagesTests {
    static let work = SignInsComputer(key: String(repeating: "11", count: 32), name: "Work MacBook")
    static let home = SignInsComputer(key: String(repeating: "22", count: 32), name: "Home iMac",
                                      memberID: "fed-computer:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    static let laptop = SignInsComputer(key: String(repeating: "33", count: 32), name: "Laptop",
                                        memberID: "fed-computer:0123456789abcdef0123456789abcdef")
    static let everything = Set(SignInsWire.changes)

    private func reply(_ operation: FedOperation, _ group: String, _ name: String) throws -> Data {
        try ManageSamples.body(ManageSamples.recorded(operation, group, name).reply, method: operation.rawValue)
    }

    // MARK: The list

    @Test func theListGroupsRowsInDesktopsOrder() throws {
        let groups = SignInsPresentation.groups(try ManageSamples.list().rows)
        #expect(groups.map(\.group) == [.aiModels, .other])
        #expect(groups[0].rows.map(\.id) == ["antigravity:google:manage-condition", "apikey:anthropic:manage-unpriced",
                                             "apikey:openai:manage-fixture", "oauth:anthropic:manage-copy",
                                             "oauth:anthropic:manage-imac"])
        #expect(groups.map { SignInsWords.heading($0.group) } == ["AI models", "Other"])
    }

    @Test func listRowsSayWhatEachRowIs() throws {
        let fixture = SignInsPresentation.row(try ManageSamples.row("apikey:openai:manage-fixture"),
                                              computer: "Work MacBook", home: nil)
        #expect(fixture.name == "OpenAI" && fixture.trailing == "Plus" && fixture.state == nil && fixture.elsewhere == nil)
        #expect(fixture.identity?.hasPrefix("API key · manage-fixture · added ") == true)

        let dead = SignInsPresentation.row(try ManageSamples.row("apikey:dead"), computer: "Work MacBook", home: nil)
        #expect(dead.state == "The provider refused this key" && dead.stateIsProblem)
        #expect(dead.elsewhere == "Replace the key on Work MacBook" && dead.trailing == nil)

        let imac = SignInsPresentation.row(try ManageSamples.row("oauth:anthropic:manage-imac"),
                                           computer: "Work MacBook", home: "Home iMac")
        #expect(imac.identity == "A copy. The original is on Home iMac." && imac.state == nil && imac.trailing == nil)
        let unknown = SignInsPresentation.row(try ManageSamples.row("oauth:anthropic:manage-copy"),
                                              computer: "Work MacBook", home: nil)
        #expect(unknown.identity == "A copy. The original is on another computer.")

        let held = SignInsPresentation.row(try ManageSamples.row("antigravity:google:manage-condition"),
                                           computer: "Work MacBook", home: nil)
        // With no provider name from Model Catalog the line names the row, as
        // words.md says.
        #expect(held.state == "Antigravity wants you to confirm this account" && held.stateIsProblem)
        #expect(held.identity == "manage-condition")
        // A row nothing names shows its id, as Desktop does.
        #expect(dead.name == "apikey:dead")
    }

    @Test func stateLinesUseDesktopsWords() {
        #expect(SignInsWords.stateLine(.needsSignIn) == "Needs a new sign-in")
        #expect(SignInsWords.elsewhere(.needsSignIn, computer: "Work MacBook") == "Sign in again on Work MacBook")
        #expect(SignInsWords.stateLine(.signedOut) == "Signed out")
        #expect(SignInsWords.elsewhere(.signedOut, computer: "Work MacBook") == nil)
        #expect(SignInsWords.stateLine(.other("resting")) == "Not working")
        let british = Locale(identifier: "en_GB")
        #expect(SignInsDates.day(SignInsDates.date(ms: 1_704_067_200_000), timeZone: .gmt, locale: british) == "1\u{00A0}Jan")
        #expect(SignInsDates.moment(SignInsDates.date(ms: 1_700_000_000_000), timeZone: .gmt, locale: british)
            == "14 Nov 2023 at 22:13")
    }

    // MARK: A sign-in's page

    @Test func anOpenedKeyShowsItsPlanCostAndActions() throws {
        let page = SignInsPresentation.page(try ManageSamples.row("apikey:openai:manage-fixture"), computer: "Work MacBook",
                                            home: nil, offered: Self.everything)
        #expect(page.state == nil && page.versions == nil && page.closing == nil)
        #expect(page.facts == [.init(label: "Plan", value: "Plus"),
                               .init(label: "Cost", value: "Covered by a plan · Default", opens: .cost)])
        #expect(page.access == [.init(grantID: "cg_41176634aed4ee97c861899d4b0aa0f75ac4b54512f3ea80510b0afd9f24a259",
                                      label: "plexus")])
        #expect(page.actions == [.signOut, .delete("OpenAI")])
        #expect(page.actions.map(\.title) == ["Sign out", "Delete OpenAI…"])
    }

    @Test(arguments: [
        ("apikey:openai:manage-fixture", Optional("plan"), "Covered by a plan · Default"),
        ("apikey:openai:manage-synced", Optional("method"), "Pay per use · Default"),
        ("apikey:anthropic:manage-unpriced", nil, "Unknown"),
    ])
    func theCostFactDistinguishesTheVaultsDefaultsFromAnOverride(_ id: String, _ source: String?, _ cost: String) throws {
        let row = try ManageSamples.row(id)
        #expect(row.chargeBasisSource == source)
        #expect(!row.chargeBasisIsChosen)
        #expect(SignInCostChoice.current(row) == .useTheDefault)
        let page = SignInsPresentation.page(row, computer: "Work MacBook", home: nil, offered: Self.everything)
        #expect(page.facts.last == .init(label: "Cost", value: cost, opens: .cost))
        if source == "method" { #expect(page.versions == nil) }
    }

    @Test func anAccountShowsWhoItIsSignedInAs() throws {
        let page = SignInsPresentation.page(try ManageSamples.row("antigravity:google:manage-condition"),
                                            computer: "Work MacBook", home: nil, offered: Self.everything)
        #expect(page.facts.first == .init(label: "Signed in as", value: "manage-condition"))
    }

    @Test func aSignInOnHoldLeadsWithItsStateAndItsFix() throws {
        let page = SignInsPresentation.page(try ManageSamples.row("antigravity:google:manage-condition"),
                                            computer: "Work MacBook", home: nil, offered: Self.everything)
        let state = try #require(page.state)
        #expect(state.line == "Antigravity wants you to confirm this account" && state.isProblem)
        #expect(state.note == "Nothing uses this sign-in until you confirm the account on Antigravity’s page.")
        // The recorded row carries no page to open, so no link row shows.
        #expect(state.link == nil && state.linkURL == nil)
        #expect(page.actions == [.fixCondition("I’ve confirmed it"), .signOut, .delete("Antigravity")])
    }

    @Test func aSignedOutKeyOffersTurnBackOnFirst() throws {
        let bytes = Data(#"{"rows":[{"id":"apikey:openai:w","incarnation":"i","kind":"api_key","name":"OpenAI","label":"work","status":{"state":"signed_out"}}]}"#.utf8)
        let row = try #require(try SignInList.decode(bytes).rows.first)
        let page = SignInsPresentation.page(row, computer: "Work MacBook", home: nil, offered: Self.everything)
        #expect(page.state?.line == "Signed out" && page.state?.isProblem == false)
        #expect(page.state?.note == "Signed out here. Nothing can use it until you turn it back on.")
        #expect(page.actions == [.turnBackOn, .delete("OpenAI")])
    }

    @Test func aKeyThatNeedsReplacingSaysWhereButOffersNoButton() throws {
        let page = SignInsPresentation.page(try ManageSamples.row("apikey:dead"), computer: "Work MacBook", home: nil,
                                            offered: Self.everything)
        #expect(page.state?.elsewhere == "Replace the key on Work MacBook")
        #expect(page.actions == [.signOut, .delete("apikey:dead")])
    }

    @Test func aCopyShowsFactsOnlyAndWhereChangesHappen() throws {
        let page = SignInsPresentation.page(try ManageSamples.row("oauth:anthropic:manage-imac"), computer: "Work MacBook",
                                            home: "Home iMac", offered: Self.everything)
        #expect(page.subtitle == "A copy. The original is on Home iMac.")
        #expect(page.facts == [.init(label: "Kept on", value: "Home iMac", detail: "Not checked with that computer yet")])
        #expect(page.actions.isEmpty && page.access.isEmpty && page.versions == nil)
        #expect(page.closing == "Changes happen on Home iMac.")
        let unknown = SignInsPresentation.page(try ManageSamples.row("oauth:anthropic:manage-copy"),
                                               computer: "Work MacBook", home: nil, offered: Self.everything)
        #expect(unknown.facts.first?.value == "Another computer")
        #expect(unknown.closing == "Changes happen on the computer that keeps it.")
    }

    @Test func twoVersionsOpenTheChooser() async throws {
        let row = try ManageSamples.row("apikey:sync-listing")
        let page = SignInsPresentation.page(row, computer: "Work MacBook", home: nil, offered: Self.everything)
        #expect(page.versions == "2 versions")
        let model = SignInsModel(computer: Self.work, paired: [Self.work, Self.home],
                                 client: RecordedVault(list: try ManageSamples.listBody()))
        await model.load()
        let owners = try #require(row.conflict).map { model.versionComputer(owner: $0.owner) ?? SignInsWords.anotherComputer }
        #expect(owners == ["Home iMac", "Another computer"])
        #expect(SignInChoiceSheet.displayName(row) == "apikey:sync-listing")
    }

    @Test func theCostRowOpensTheSheetWhereTheComputerTakesTheChange() throws {
        let row = try ManageSamples.row("apikey:openai:manage-fixture")
        let page = SignInsPresentation.page(row, computer: "Work MacBook", home: nil, offered: Self.everything)
        #expect(page.facts.last?.opens == .cost)
        let readOnly = SignInsPresentation.page(row, computer: "Work MacBook", home: nil, offered: [])
        #expect(readOnly.facts.allSatisfy { $0.opens == nil })
        // The vault worked this key's basis out from its plan, so the sheet
        // opens on "Use the default".
        #expect(SignInCostChoice.current(row) == .useTheDefault)
        #expect(SignInCostChoice.allCases.map(\.title) == ["Use the default", "Pay per use", "Covered by a plan"])
        #expect(SignInsWords.cost(.payPerUse, chosen: true) == "Pay per use")
        #expect(SignInsWords.cost(.payPerUse, chosen: false) == "Pay per use · Default")
        #expect(SignInsWords.cost(.other("barter"), chosen: false) == "Unknown")
    }

    @Test func aComputerThatOffersNoChangesIsReadOnly() async throws {
        let vault = RecordedVault(list: try ManageSamples.listBody(), offered: false)
        let model = SignInsModel(computer: Self.work, paired: [Self.work], client: vault)
        await model.load()
        #expect(model.isReadOnly && model.list?.rows.count == 9)
        let page = SignInsPresentation.page(try ManageSamples.row("apikey:openai:manage-fixture"), computer: "Work MacBook",
                                            home: nil, offered: model.offered)
        #expect(page.actions.isEmpty)
        #expect(SignInsWords.readOnly(computer: "Work MacBook") == "Changes to these are made on Work MacBook for now.")
        // Nothing is sent to a computer that doesn't offer the change.
        let fixture = try ManageSamples.row("apikey:openai:manage-fixture")
        await model.perform(fixture.signOut, rowID: fixture.id, place: .actions)
        #expect(model.note == nil)
        #expect(await vault.sent.map(\.method) == ["connectors.list"])
    }

    // MARK: Changes

    private func change(_ operation: FedOperation, on row: SignInRow) throws -> SignInChange {
        switch operation {
        case .manageLogout: row.signOut
        case .manageRemove: row.remove
        case .manageReactivate: row.turnBackOn
        case .manageSetPlan: row.setPlan(tier: "pro")
        case .manageSetChargeBasis: row.setChargeBasis(.coveredByPlan)
        case .manageClearCondition: row.clearCondition
        case .manageRevokeGrant: .removeAccess(grantID: try #require(row.permissions.first).id)
        case .manageSyncResolve: try #require(row.keepVersion("11111111111111111111111111111111"))
        default: throw ManagementCallError(message: "No Sign-ins & keys change for \(operation.rawValue)")
        }
    }

    @Test(arguments: SignInsWire.changes)
    func everyChangeReplaysOnTheComputerThatListedTheRow(_ operation: FedOperation) async throws {
        let recorded = try ManageSamples.recorded(operation, "success", "success")
        let source = RecordedVault(list: try ManageSamples.listBody(), replies: [recorded.operation:
            try ManageSamples.body(recorded.reply, method: recorded.operation)])
        let other = RecordedVault(list: Data(#"{"rows":[]}"#.utf8))
        let paired = [Self.work, Self.home]
        let otherPage = SignInsModel(computer: Self.work, paired: paired, client: other)
        let sourcePage = SignInsModel(computer: Self.home, paired: paired, client: source)
        await otherPage.load()
        await sourcePage.load()
        let id = operation == .manageSyncResolve ? "apikey:sync-listing" : "apikey:openai:manage-fixture"
        #expect(otherPage.row(id) == nil)
        let row = try #require(sourcePage.row(id))
        let change = try change(operation, on: row)
        await sourcePage.perform(change, rowID: row.id, place: .actions)

        let sent = await source.sent
        #expect(sent.map(\.method) == ["connectors.list", recorded.operation, "connectors.list"])
        #expect(try #require(sent.dropFirst().first).params == recorded.params as NSDictionary)
        #expect(await other.sent.map(\.method) == ["connectors.list"])
        #expect(sourcePage.note == nil && sourcePage.sending == nil)
    }

    @Test(arguments: [FedOperation.manageClearCondition, .manageLogout, .manageReactivate, .manageRemove,
                      .manageSetChargeBasis, .manageSetPlan])
    func everyRecordedCopyRefusalNamesItsHomeWithoutForwarding(_ operation: FedOperation) async throws {
        let recorded = try ManageSamples.recorded(operation, "refusals", "manage_home_elsewhere")
        let list = try ManageSamples.listBody()
        let source = RecordedVault(list: list, replies: [recorded.operation:
            try ManageSamples.body(recorded.reply, method: recorded.operation)])
        let home = RecordedVault(list: list)
        let paired = [Self.work, Self.laptop]
        let homePage = SignInsModel(computer: Self.laptop, paired: paired, client: home)
        let sourcePage = SignInsModel(computer: Self.work, paired: paired, client: source)
        await homePage.load()
        await sourcePage.load()
        let row = try #require(sourcePage.row("oauth:anthropic:manage-copy"))
        #expect(row.homeComputer == "fed-computer:0123456789abcdef0123456789abcdef")
        let change = try change(operation, on: row)
        await sourcePage.perform(change, rowID: row.id, place: .actions)

        let sent = await source.sent
        #expect(sent.map(\.method) == ["connectors.list", recorded.operation, "connectors.list"])
        #expect(try #require(sent.dropFirst().first).params == recorded.params as NSDictionary)
        #expect(await home.sent.map(\.method) == ["connectors.list"])
        #expect(sourcePage.note == .init(rowID: row.id, place: .actions, line: "This is managed on Laptop.",
                                        openOn: Self.laptop))
    }

    @Test func aChangeGoesOnlyToTheComputerBeingLookedAtAndTheListIsReadAgain() async throws {
        let list = try ManageSamples.listBody()
        let work = RecordedVault(list: list, replies: [FedOperation.manageLogout.rawValue:
            try reply(.manageLogout, "success", "success")])
        let home = RecordedVault(list: list)
        let model = SignInsModel(computer: Self.work, paired: [Self.work, Self.home], client: work)
        await model.load()
        let row = try #require(model.row("apikey:openai:manage-fixture"))
        await model.perform(row.signOut, rowID: row.id, place: .actions)
        let sent = await work.sent
        #expect(sent.map(\.method) == ["connectors.list", "manage.logout", "connectors.list"])
        #expect(sent[1].params == ["id": "apikey:openai:manage-fixture", "incarnation": "<incarnation>"])
        #expect(await home.sent.isEmpty)
        #expect(model.note == nil && model.sending == nil)
    }

    @Test func aCopysHomeComputerIsOfferedButNeverSentTheChange() async throws {
        let list = try ManageSamples.listBody()
        let refusal = try reply(.manageLogout, "refusals", "manage_home_elsewhere")
        let work = RecordedVault(list: list, replies: [FedOperation.manageLogout.rawValue: refusal])
        let laptop = RecordedVault(list: list)
        let model = SignInsModel(computer: Self.work, paired: [Self.work, Self.laptop], client: work)
        await model.load()
        let row = try #require(model.row("oauth:anthropic:manage-copy"))
        await model.perform(row.signOut, rowID: row.id, place: .actions)
        let note = try #require(model.note)
        #expect(note.line == "This is managed on Laptop." && note.openOn == Self.laptop)
        #expect(await laptop.sent.isEmpty)
        #expect(await work.sent.map(\.method) == ["connectors.list", "manage.logout", "connectors.list"])

        // A computer this phone isn't paired with is named only in general.
        let alone = SignInsModel(computer: Self.work, paired: [Self.work], client: work)
        await alone.load()
        await alone.perform(row.signOut, rowID: row.id, place: .actions)
        #expect(alone.note?.line == "This is managed on the computer that keeps it." && alone.note?.openOn == nil)
    }

    @Test func aRefusedChangeShowsOneSentenceAndReadsTheListAgain() async throws {
        let list = try ManageSamples.listBody()
        let work = RecordedVault(list: list, replies: [FedOperation.manageRemove.rawValue:
            try reply(.manageRemove, "refusals", "row_changed")])
        let model = SignInsModel(computer: Self.work, paired: [Self.work], client: work)
        await model.load()
        let row = try #require(model.row("apikey:openai:manage-fixture"))
        await model.perform(row.remove, rowID: row.id, place: .actions)
        #expect(model.note == SignInNote(rowID: row.id, place: .actions, line:
            "OpenAI changed somewhere else before your change arrived, so nothing was changed. This page now shows the latest. Try again."))
        #expect(await work.sent.last?.method == FedOperation.connectorsList.rawValue)
    }

    @Test func aStaleSetOfVersionsReadsAsAChangedKey() async throws {
        let list = try ManageSamples.listBody()
        let work = RecordedVault(list: list, replies: [FedOperation.manageSetPlan.rawValue:
            try reply(.manageSetPlan, "refusals", "reviewed_set.stale")])
        let model = SignInsModel(computer: Self.work, paired: [Self.work], client: work)
        await model.load()
        let row = try #require(model.row("apikey:sync-listing"))
        await model.perform(row.setPlan(tier: "pro"), rowID: row.id, place: .facts)
        #expect(model.note?.line.hasPrefix("apikey:sync-listing changed somewhere else") == true)
    }

    @Test func anUnresolvedConflictOffersTheChooser() async throws {
        let list = try ManageSamples.listBody()
        let work = RecordedVault(list: list, replies: [FedOperation.manageRemove.rawValue:
            try reply(.manageRemove, "refusals", "reviewed_set.conflict")])
        let model = SignInsModel(computer: Self.work, paired: [Self.work], client: work)
        await model.load()
        let row = try #require(model.row("apikey:sync-listing"))
        await model.perform(row.remove, rowID: row.id, place: .actions)
        #expect(model.note?.line == "Two computers saved different keys under this name. Choose one first.")
        #expect(model.note?.offersChooser == true)
    }

    @Test(arguments: [
        ("approval_declined", "You declined. Nothing was changed."),
        ("approval_unavailable", "The confirmation timed out. Nothing was changed. Try again."),
        ("sync_not_ready", "Sharing saved keys is turned off on Work MacBook. Turn it on there, then try again."),
        ("pairing_unavailable", "Work MacBook couldn’t check this phone in time. Try again."),
        ("phone_not_registered", "Work MacBook doesn’t list this phone. Pair it again from its page."),
        ("phone_not_attested", "Only Alfonso from TestFlight or the App Store can make this change."),
        ("not_found.target", "This is no longer in the vault."),
        ("not_found.caller", "This is no longer in the vault."),
        ("invalid_params", "The vault didn’t accept this request."),
        ("store_error", "The vault couldn’t do this. Try again."),
    ])
    func everyRecordedRefusalHasItsOneSentence(_ name: String, _ line: String) throws {
        let recorded = try ManageSamples.recorded(.manageRemove, "refusals", name)
        let body = try ManageSamples.body(recorded.reply, method: recorded.operation)
        let refusal = try #require(SignInRefusal(reply: body))
        let shown = SignInsWords.refusal(refusal, name: "OpenAI", computer: "Work MacBook", home: nil, reviewedSet: false)
        #expect(shown == line)
        #expect(!shown.contains(name.split(separator: ".").first.map(String.init) ?? name))
    }

    @Test func codesTheRouteDoesntRecordStillGetASentence() {
        #expect(SignInsWords.refusal(.init(code: "needs_reauth", detail: nil), name: "X", computer: "C", home: nil,
                                     reviewedSet: false) == "Sign in again first.")
        #expect(SignInsWords.refusal(.init(code: "something_new", detail: nil), name: "X", computer: "C", home: nil,
                                     reviewedSet: false) == "The vault refused this.")
    }

    @Test(arguments: [FedOperation.manageRemove, .manageRevokeGrant])
    func aFailedReadbackShowsTheReceiptAndRefreshesWithoutAnotherWrite(_ operation: FedOperation) async throws {
        let client = try SignInActionVault(listing: .body(lifecycleList()), change: .body(reply(operation, "success", "success")))
        let model = try boundModel(client)
        var pops = 0
        let page = sourcePage(model, access: operation == .manageRevokeGrant) { pops += 1 }
        page.loadViewIfNeeded()
        page.viewWillAppear(false)
        defer { page.viewWillDisappear(false) }
        try await readTestProgress { model.offers(operation) }
        let row = try #require(model.row("row"))
        let change = operation == .manageRemove ? row.remove : SignInChange.removeAccess(grantID: "grant")
        let place: SignInNote.Place = operation == .manageRemove ? .actions : .access("grant")
        await client.answerList(.offline)

        await model.perform(change, rowID: row.id, place: place, reviewed: row)
        #expect(texts(on: page).contains("The change was saved."))
        #expect(pops == 0)
        #expect(await client.writes == [operation.rawValue])

        let gone = try (operation == .manageRemove ? ManageSamples.json(["rows": []]) : lifecycleList(grant: false))
        await client.answerList(.body(gone))
        let refresh = try #require(views(on: page).compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == "Refresh" })
        refresh.sendActions(for: .touchUpInside)
        try await readTestProgress {
            _ = page.render(width: 350, category: .large)
            return pops == 1
        }
        #expect(await client.listReads == 3)
        #expect(await client.writes == [operation.rawValue])
    }

    @Test(arguments: [FedOperation.manageRemove, .manageRevokeGrant])
    func aFailedReadbackKeepsTheRefusalVisible(_ operation: FedOperation) async throws {
        let declined = try ManageSamples.json(["error": ["code": "approval_declined"]])
        let client = try SignInActionVault(listing: .body(lifecycleList()), change: .body(declined))
        let model = try boundModel(client)
        var pops = 0
        let page = sourcePage(model, access: operation == .manageRevokeGrant) { pops += 1 }
        page.loadViewIfNeeded()
        page.viewWillAppear(false)
        defer { page.viewWillDisappear(false) }
        try await readTestProgress { model.offers(operation) }
        let row = try #require(model.row("row"))
        let change = operation == .manageRemove ? row.remove : SignInChange.removeAccess(grantID: "grant")
        let place: SignInNote.Place = operation == .manageRemove ? .actions : .access("grant")
        await client.answerList(.offline)

        await model.perform(change, rowID: row.id, place: place, reviewed: row)
        let visible = texts(on: page)
        #expect(visible.contains("You declined. Nothing was changed."))
        #expect(visible.contains("Refresh"))
        #expect(!visible.contains("The change was saved.") && pops == 0)
        #expect(await client.writes == [operation.rawValue])
    }

    @Test func returningFromACancelledBackRestartsIncompleteOffers() async throws {
        let first = ConnectionLatch()
        let client = try SignInActionVault(listing: .body(lifecycleList()))
        await client.holdFirstOffer(first)
        defer { Task { await first.release() } }
        let model = try boundModel(client)
        let page = sourcePage(model, access: false) {}
        page.loadViewIfNeeded()
        page.viewWillAppear(false)
        try await readTestProgress { model.list != nil && !model.offersChecked }
        try await readTestProgress { await client.offerReads == 1 }
        page.viewWillDisappear(true)
        page.viewWillAppear(true)
        defer { page.viewWillDisappear(false) }
        try await readTestProgress { model.offers(.manageRemove) }
        #expect(await client.listReads == 2)
        await first.release()
        #expect(model.offers(.manageRemove))
    }

    @Test func confirmingAReplacedRowReportsWhyNothingWasSent() async throws {
        let client = try SignInActionVault(listing: .body(lifecycleList()))
        let model = try boundModel(client)
        await model.load()
        let reviewed = try #require(model.row("row"))
        await client.answerList(.body(try lifecycleList(incarnation: "replacement")))
        await model.load()

        await model.perform(reviewed.setPlan(tier: "pro"), rowID: reviewed.id, place: .facts, reviewed: reviewed)
        let page = sourcePage(model, access: false) {}
        #expect(texts(on: page).contains { $0.contains("changed somewhere else before your change arrived") })
        #expect(await client.admissions == 0)
    }

    @Test(arguments: SignInsWire.changes)
    func everyManageRequestChecksTheReviewedReadAtAdmission(_ operation: FedOperation) async throws {
        let held = ConnectionLatch()
        let client = try SignInActionVault(listing: .body(lifecycleList()))
        await client.holdFirstDispatch(held)
        defer { Task { await held.release() } }
        let model = try boundModel(client)
        await model.load()
        let row = try #require(model.row("row"))
        let change: SignInChange
        if operation == .manageSyncResolve {
            change = .keepVersion(id: row.id, keep: "fixture-version", candidates: [.init(itemID: "fixture-version", version: 1)])
        } else {
            change = try self.change(operation, on: row)
        }
        let write = Task { await model.perform(change, rowID: row.id, place: .actions, reviewed: row) }
        try await readTestProgress { await client.admissions == 1 }
        await client.answerList(.body(try lifecycleList(incarnation: "replacement")))
        await model.load()
        await held.release()
        await write.value
        #expect(await client.writes.isEmpty)
        #expect(model.note?.line.contains("changed somewhere else") == true)
    }

    @Test(arguments: ["account", "pairing", "client", "unrelated"])
    func aRetryRechecksTheExactPeerLifetime(_ retirement: String) async throws {
        let retry = ConnectionLatch()
        let client = try SignInActionVault(listing: .body(lifecycleList()), change: .body(reply(.manageRemove, "success", "success")))
        let other = try SignInActionVault(listing: .body(lifecycleList()))
        await client.holdRetryDispatch(retry)
        defer { Task { await retry.release() } }
        let own = CatalogInstalledStore.Computer(publicKey: Self.work.key, client: client)
        let neighbor = CatalogInstalledStore.Computer(publicKey: Self.home.key, client: other)
        let store = CatalogReviewStore()
        store.setLiveBindings(accountID: "fixture-account", computers: [own, neighbor])
        let peer = try #require(store.binding(accountID: "fixture-account", computerKey: Self.work.key))
        let model = try boundModel(client, dispatchAllowed: { peer.isLive })
        await model.load()
        let row = try #require(model.row("row"))
        let write = Task { await model.perform(row.remove, rowID: row.id, place: .actions, reviewed: row) }
        try await readTestProgress { await client.admissions == 2 }

        switch retirement {
        case "account": store.revokeObsoleteBindings(accountID: "new-account", computers: [own, neighbor])
        case "pairing": store.revokeObsoleteBindings(accountID: "fixture-account", computers: [neighbor])
        case "client": store.revokeObsoleteBindings(accountID: "fixture-account", computers: [
            .init(publicKey: Self.work.key, client: other), neighbor,
        ])
        default: store.revokeObsoleteBindings(accountID: "fixture-account", computers: [own])
        }
        await retry.release()
        await write.value
        let writes = await client.writes
        #expect(writes == (retirement == "unrelated" ? [FedOperation.manageRemove.rawValue] : []))
        #expect((model.note == nil) == (retirement == "unrelated"))
    }

    @Test func retiringTheSourceDoesNotDiscardAnAmbiguousOutcome() async throws {
        let held = ConnectionLatch()
        let client = try SignInActionVault(listing: .body(lifecycleList()))
        await client.holdReply(held)
        defer { Task { await held.release() } }
        let lifetime = CatalogReviewLifetime()
        let model = try boundModel(client, isCurrent: { lifetime.isLive }, dispatchAllowed: { lifetime.isLive })
        await model.load()
        let row = try #require(model.row("row"))
        let write = Task { await model.perform(row.remove, rowID: row.id, place: .actions, reviewed: row) }
        try await readTestProgress { await client.writes.count == 1 }
        lifetime.revoke()
        await held.release()
        await write.value

        let page = sourcePage(model, access: false) {}
        #expect(texts(on: page).contains("Couldn’t confirm the change."))
        #expect(await client.listReads == 1)
        #expect(await client.writes == [FedOperation.manageRemove.rawValue])
    }

    /// The shared page of all computers, with the provider logos and the search the desktop's page has.
    /// ALFONSO_SIGN_INS_REVIEW=1 also writes pictures of it.
    @Test func theSharedPageShowsLogosAndFindsRowsByAnyOfTheirWords() async throws {
        func row(_ id: String, _ name: String, _ provider: String, _ more: [String: Any] = [:]) -> [String: Any] {
            ["id": id, "incarnation": "one", "kind": "api_key", "name": name, "category": "ai_models",
             "fusiform_provider_id": provider, "added_at_ms": 1_797_000_000_000, "status": ["state": "ok"]].merging(more) { $1 }
        }
        let list = try ManageSamples.json(["rows": [
            row("ag-1", "Antigravity", "antigravity", ["kind": "account", "status": ["state": "needs_sign_in"]]),
            row("ag-2", "Antigravity", "antigravity", ["kind": "account", "label": "ada", "plan": ["name": "AI Ultra"]]),
            row("an-1", "Anthropic", "anthropic"),
            row("an-2", "Anthropic", "anthropic", ["label": "personal-account"]),
            row("ce-1", "Cerebras", "cerebras"),
            row("ex-1", "Exa", "exa", ["category": "search"]),
        ]])
        let client = try SignInActionVault(listing: .body(list))
        let scope = UnifiedSignInsModel.Scope(account: "fixture-account", accountVisit: ObjectIdentifier(client),
                                              sources: [.init(computer: Self.home, client: client)])
        let model = UnifiedSignInsModel { scope }
        let page = UnifiedSignInsPage(model: model, navigator: ScreenNavigator(open: { _ in }, close: {}))
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        func tree(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(tree) }
        func labels() -> [String] {
            page.view.layoutIfNeeded()
            return tree(page.view).compactMap { ($0 as? UILabel)?.text }
        }
        func rowNames() -> [String] { labels().filter { ["Antigravity", "Anthropic", "Cerebras", "Exa"].contains($0) } }
        let everything = ["Antigravity", "Antigravity", "Anthropic", "Anthropic", "Cerebras", "Exa"]
        try await readTestProgress("the page did not show its rows") { rowNames() == everything }

        let anthropic = try #require(UIImage(named: ProviderLogo.assetName(for: "anthropic")))
        #expect(tree(page.view).filter { ($0 as? UIImageView)?.image?.pngData() == anthropic.pngData() }.count == 2)
        #expect(labels().contains("AI Ultra"))
        #expect(labels().contains { $0.replacingOccurrences(of: "\u{A0}", with: " ").hasPrefix("Needs a new sign-in · ") })
        if ProcessInfo.processInfo.environment["ALFONSO_SIGN_INS_REVIEW"] == "1" { try write(window, "list") }

        let field = try #require(tree(page.view).compactMap { $0 as? UITextField }.first)
        #expect(field.placeholder == "Search sign-ins and keys")
        try #require(field.becomeFirstResponder())
        func search(_ words: String) -> [String] {
            field.text = words
            field.sendActions(for: .editingChanged)
            return rowNames()
        }
        #expect(search("PERSONAL") == ["Anthropic"], "a key's label")
        #expect(search(" ultra ") == ["Antigravity"], "a plan")
        #expect(search("needs a new") == ["Antigravity"], "a state")
        #expect(search("cerebr") == ["Cerebras"])
        #expect(search("ai mod") == Array(everything.dropLast()), "a heading keeps its whole section")
        #expect(search(Self.home.name) == everything, "a computer")
        #expect(search("nowhere").isEmpty)
        #expect(labels().contains("Nothing matches “nowhere”."))
        #expect(field.isFirstResponder && field.window === window, "the field was replaced while typing")
        if ProcessInfo.processInfo.environment["ALFONSO_SIGN_INS_REVIEW"] == "1" {
            _ = search("anth")
            try write(window, "search")
        }
        #expect(search("") == everything)
    }

    /// A computer's own answers from 23 December 2026: its vault answered no
    /// phone, and four of its eleven services.
    @Test func servicesShowTheirPluginsNamesAndLogosAndTheVaultSaysWhatIsOff() async throws {
        let refusal = Data(#"{"error":{"code":"phone_access_off","class":"permanent"}}"#.utf8)
        let services = Data("""
        {"connections":[
        {"connection_id":"conn-github","app_key":"github","name":"GitHub","owner":"direct","credential":"apikey:github","state":"active"},
        {"connection_id":"plugin-cortexkit__google_calendar","app_key":"cortexkit__google_calendar","name":"Google Calendar",
         "owner":"direct","plugin":"@cortexkit/plugin-google-calendar","url":"https://calendarmcp.googleapis.com/mcp/v1self",
         "credential":"oauth:google-workspace","account":"ada@example.com","state":"active","enabled_for":0},
        {"connection_id":"plugin-cortexkit__linear","app_key":"cortexkit__linear","name":"linear","owner":"direct",
         "plugin":"@cortexkit/plugin-linear","url":"https://mcp.linear.app/mcp","credential":"oauth:mcp:mcp.linear.app-fb39103c",
         "account":"mcp.linear.app-fb39103c","state":"active","enabled_for":0},
        {"connection_id":"plugin-added__teamdocs","app_key":"added__teamdocs","name":"Team docs","owner":"direct","origin":"added",
         "plugin":"@local/plugin-teamdocs","url":"https://mcp.docs.example.com/mcp","credential":null,"state":"active"}
        ],"bots":[],"search":[]}
        """.utf8)
        let client = SignInActionVault(listing: .body(refusal), overview: services)
        let faces = try Self.faces(["@cortexkit/plugin-linear": .init(title: "Linear", logo: String(repeating: "a", count: 64))])
        let (page, window) = try Self.unified(client, faces: faces)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await readTestProgress("the page did not show its services") { Self.words(page).contains("Linear") }
        let words = Self.words(page)
        #expect(words.contains("GitHub") && words.contains("Google Calendar") && words.contains("Team docs"))
        #expect(words.contains("\(Self.home.name) · ada@example.com · Connected"))
        #expect(!words.contains { $0.contains("fb39103c") || $0.contains("plugin-") }, "no coded address and no package name")
        #expect(words.contains("Phone access is off for the vault on \(Self.home.name)."))
        #expect(!words.contains("Try again"), "reading again changes nothing while phone access is off")
        let logos = Self.tree(page.view).compactMap { $0 as? CatalogLogoView }
        #expect(logos.count == 1, "only a plugin with a logo in the Catalog asks for one")
        let connections = try JSONDecoder().decode(ConnectionsWire.Overview.self, from: services).connections
        #expect(connections.map(\.addedSite) == [nil, nil, nil, "docs.example.com"])
        if ProcessInfo.processInfo.environment["ALFONSO_SIGN_INS_REVIEW"] == "1" { try write(window, "services") }
    }

    /// The vault calls a plugin's sign-in "MCP server". The plugin that uses it has the name people know.
    @Test func aPluginsOwnSignInCarriesThePluginsName() async throws {
        func account(_ id: String, _ name: String) -> [String: Any] {
            ["id": id, "incarnation": "one", "kind": "account", "name": name, "category": "other",
             "added_at_ms": 1_797_000_000_000, "status": ["state": "ok"]]
        }
        let list = try ManageSamples.json(["rows": [
            account("oauth:mcp:mcp.linear.app-fb39103c", "MCP server"), account("oauth:google-workspace", "Google"),
        ]])
        let services = Data("""
        {"connections":[
        {"connection_id":"linear","app_key":"linear","name":"linear","owner":"direct","plugin":"@cortexkit/plugin-linear",
         "credential":"oauth:mcp:mcp.linear.app-fb39103c","state":"active"},
        {"connection_id":"gmail","app_key":"gmail","name":"Gmail","owner":"direct","plugin":"@cortexkit/plugin-gmail",
         "credential":"oauth:google-workspace","state":"active"}
        ]}
        """.utf8)
        let client = SignInActionVault(listing: .body(list), overview: services)
        let faces = try Self.faces(["@cortexkit/plugin-linear": .init(title: "Linear", logo: nil)])
        let (page, window) = try Self.unified(client, faces: faces)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await readTestProgress("the page did not show its rows") { Self.words(page).contains("Linear") }
        #expect(Self.words(page).contains("Google"), "a sign-in the vault can name keeps its own name")
        #expect(!Self.words(page).contains("MCP server") && !Self.words(page).contains("Gmail"))
    }

    /// GitHub has several connections of one name behind one key. Each says
    /// what it's for, and the key's row says which of them has a problem.
    @Test func connectionsOfOneNameSayWhatTheyAreFor() async throws {
        func service(_ id: String, _ purpose: String?, _ state: String, credential: Any = "apikey:github") -> [String: Any] {
            var row: [String: Any] = ["connection_id": id, "app_key": "github", "name": "GitHub", "owner": "direct",
                                      "credential": credential, "state": state]
            row["purpose"] = purpose
            return row
        }
        let list = try ManageSamples.json(["rows": [
            ["id": "apikey:github", "incarnation": "one", "kind": "account", "name": "GitHub", "category": "other",
             "added_at_ms": 1_797_000_000_000, "status": ["state": "ok"]] as [String: Any],
        ]])
        let services = try ManageSamples.json(["connections": [
            service("issues", "Issues", "active"), service("pulls", "Pull requests", "degraded"),
            service("releases", "Releases", "disabled"),
            service("alone", "Issue comments", "active", credential: NSNull()),
        ]])
        let (page, window) = try Self.unified(SignInActionVault(listing: .body(list), overview: services), faces: try Self.faces([:]))
        defer { window.isHidden = true; window.rootViewController = nil }
        try await readTestProgress("the page did not show its rows") { Self.words(page).contains("GitHub · Issue comments") }
        #expect(Self.words(page).contains("GitHub · Pull requests: Not working right now"))
        #expect(!Self.words(page).contains { $0.contains("Releases") }, "a switched-off service is no problem")

        let entry = try #require(page.model.projection.entries.first)
        let single = UnifiedSignInsPage(model: page.model, entryID: try #require(page.model.entryID(entry)), faces: try Self.faces([:]),
                                        navigator: ScreenNavigator(open: { _ in }, close: {}))
        window.rootViewController = single
        try await readTestProgress("the key's page did not show its services") { Self.words(single).contains("GitHub · Issues") }
        #expect(Self.words(single).contains("GitHub · Pull requests") && Self.words(single).contains("GitHub · Releases"))
    }

    private static func faces(_ faces: [String: CatalogPluginFaces.Face]) throws -> CatalogPluginFaces {
        let file = FileManager.default.temporaryDirectory.appending(path: "faces-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try JSONEncoder().encode(faces).write(to: file)
        return CatalogPluginFaces(read: nil, file: file, now: { ContinuousClock.now })
    }

    private static func unified(_ client: SignInActionVault, faces: CatalogPluginFaces) throws -> (UnifiedSignInsPage, UIWindow) {
        let scope = UnifiedSignInsModel.Scope(account: "fixture-account", accountVisit: ObjectIdentifier(client),
                                              sources: [.init(computer: home, client: client)])
        let page = UnifiedSignInsPage(model: UnifiedSignInsModel { scope }, faces: faces,
                                      navigator: ScreenNavigator(open: { _ in }, close: {}))
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = page
        window.makeKeyAndVisible()
        return (page, window)
    }

    private static func tree(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(tree) }

    private static func words(_ page: UIViewController) -> [String] {
        page.view.layoutIfNeeded()
        return tree(page.view).compactMap { ($0 as? UILabel)?.text?.replacingOccurrences(of: "\u{A0}", with: " ") }
    }

    private func write(_ window: UIWindow, _ name: String) throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../.cortexkit/internal-docs/sign-ins-review").standardizedFileURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png"))
        }
        window.overrideUserInterfaceStyle = .unspecified
    }

    @Test func anUnrelatedPairingChangeKeepsTheEntryAndItsSourceBinding() async throws {
        let home = try SignInActionVault(listing: .body(lifecycleList()))
        let work = try SignInActionVault(listing: .body(ManageSamples.json(["rows": []])))
        let source = UnifiedSignInsModel.Source(computer: Self.home, client: home)
        let neighbor = UnifiedSignInsModel.Source(computer: Self.work, client: work)
        var scope = UnifiedSignInsModel.Scope(account: "fixture-account", accountVisit: ObjectIdentifier(home), sources: [source, neighbor])
        let visit = UnifiedSignInsModel { scope }
        await visit.reload()
        let entry = try #require(visit.projection.entries.first)
        let id = try #require(visit.entryID(entry))
        let row = try #require(entry.sources.first)
        let route = try #require(visit.manage(row, revision: visit.revision))
        let binding = try #require(route.binding)
        #expect(binding.scope.sources == [source.identity])

        scope = .init(account: scope.account, accountVisit: scope.accountVisit, sources: [source])
        #expect(visit.entry(id)?.sources.first?.computer == Self.home)
        #expect(scope.identity.includes(binding.scope))
        await visit.reload()
        #expect(visit.entry(id)?.sources.first?.computer == Self.home)
        #expect(await home.listReads == 1)
    }

    @Test func accessCanReloadAfterReplacingHomeClearsTheCachedSourceModel() async throws {
        let client = try SignInActionVault(listing: .body(lifecycleList()))
        let account = "fixture-account"
        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true), pairingAccount: { account })
        let router = RootRouter(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive,
            pushReport: PushRegistrationReport(), pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(),
            projectsPollSleep: nil, catalogAccountID: { account }, onAddComputer: {}, onUncoverHome: {}, onRevealCallHome: {},
            onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
        let source = UnifiedSignInsModel.Source(computer: Self.work, client: client)
        environment.connections.updateComputers([.init(id: Self.work.key, name: Self.work.name, client: client)], accountID: account)
        let row = try #require(try SignInList.decode(lifecycleList()).rows.first)
        let scope = UnifiedSignInsModel.Scope.Identity(account: account, accountVisit: ObjectIdentifier(environment.connections.removals),
                                                      sources: [source.identity])
        let binding = UnifiedSignInsModel.RowBinding(scope: scope, row: .init(computerKey: Self.work.key, row: row))
        router.startHome()
        defer { router.stop() }
        UIView.performWithoutAnimation { router.open(.signIns(.signIn(computerKey: Self.work.key, rowID: row.id, binding: binding))) }
        let original = try #require(router.navigation.topViewController as? SignInPage)
        await original.model.load()
        router.replaceHome()
        UIView.performWithoutAnimation {
            router.open(.signIns(.access(computerKey: Self.work.key, rowID: row.id, grantID: "grant", binding: binding)))
        }
        let access = try #require(router.navigation.topViewController as? SignInAccessPage)
        #expect(access.model !== original.model)
        await client.answerList(.offline)
        access.loadViewIfNeeded()
        access.viewWillAppear(false)
        defer { access.viewWillDisappear(false) }
        #expect(views(on: access).contains { $0 is UIActivityIndicatorView })
        try await readTestProgress { access.model.problem != nil }
        #expect(texts(on: access).contains("Refresh"))

        await client.answerList(.body(try lifecycleList()))
        let refresh = try #require(views(on: access).compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == "Refresh" })
        refresh.sendActions(for: .touchUpInside)
        try await readTestProgress { texts(on: access).contains("Fixture access") }
        #expect(await client.writes.isEmpty)
    }

    /// Budgets opens a key nobody has said the payment of: the page asks once by itself.
    @Test func theCostRouteAsksOnceHowTheKeyIsPaid() async throws {
        let model = try boundModel(SignInActionVault(listing: .body(lifecycleList())))
        let page = SignInPage(model: model, rowID: "row", asksCost: true, openAccess: { _ in }, openComputer: { _ in }, close: {})
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await readTestProgress { page.presentedViewController is SignInChoiceSheet }
        await withCheckedContinuation { done in page.dismiss(animated: false) { done.resume() } }
        await page.loadDetails()
        #expect(page.presentedViewController == nil)
    }

    private func lifecycleList(incarnation: String = "original", grant: Bool = true) throws -> Data {
        var row: [String: Any] = ["id": "row", "incarnation": incarnation, "kind": "api_key",
                                  "name": "Fixture key", "status": ["state": "ok"]]
        if grant {
            row["permissions"] = ["grant"]
            row["permission_labels"] = [["id": "grant", "label": "Fixture access"]]
        }
        return try ManageSamples.json(["rows": [row]])
    }

    private func boundModel(_ client: SignInActionVault, isCurrent: @escaping () -> Bool = { true },
                            dispatchAllowed: @escaping @Sendable () -> Bool = { true }) throws -> SignInsModel {
        let row = try #require(try SignInList.decode(lifecycleList()).rows.first)
        let identity = UnifiedSignInsModel.Source(computer: Self.work, client: client).identity
        let scope = UnifiedSignInsModel.Scope.Identity(account: "fixture-account", accountVisit: ObjectIdentifier(client), sources: [identity])
        let binding = UnifiedSignInsModel.RowBinding(scope: scope, row: .init(computerKey: Self.work.key, row: row))
        return SignInsModel(computer: Self.work, paired: [Self.work], client: client,
                            binding: binding, isCurrent: isCurrent, dispatchAllowed: dispatchAllowed)
    }

    private func sourcePage(_ model: SignInsModel, access: Bool, close: @escaping () -> Void) -> SignInSourcePage {
        if access { return SignInAccessPage(model: model, rowID: "row", grantID: "grant", close: close) }
        return SignInPage(model: model, rowID: "row", openAccess: { _ in }, openComputer: { _ in }, close: close)
    }

    private func views(on page: SignInSourcePage) -> [UIView] {
        func tree(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(tree) }
        return page.render(width: 350, category: .large).flatMap { tree($0.make()) }
    }

    private func texts(on page: SignInSourcePage) -> [String] {
        views(on: page).flatMap { [(($0 as? UILabel)?.text), $0.accessibilityLabel].compactMap { $0 } }
    }
}
