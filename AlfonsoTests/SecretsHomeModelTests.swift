import Foundation
import Observation
import Testing
import XCTest
@testable import Alfonso

/// Two vaults, one of which keeps the account's agent secrets.
///
/// Every vault here states its own member id (`SecretFakeVault.vaultMemberID`),
/// because the vault's samples name made-up ids that no real key hashes to.
/// `secret.home` answers whatever each vault was told to say, and `secret.list`
/// counts its calls, so a test can prove nothing was sent to a vault a refusal
/// had turned the page away from.
@MainActor
enum SecretHomes {
    static func member(_ digit: Character) -> String {
        "fed-computer:\(String(repeating: String(digit), count: 32))"
    }

    /// A `secret.home` reply naming `memberID`, or none.
    static func homeBody(home: Bool, memberID: String?) -> String {
        let id = memberID.map { "\"\($0)\"" } ?? "null"
        return "{\"home\":\(home),\"home_member_id\":\(id)}"
    }
}

/// A home computer keeping the secrets, and a studio that doesn't.
@MainActor
struct SecretHomePair {
    let homeKey = String(repeating: "a", count: 64)
    let studioKey = String(repeating: "b", count: 64)
    let home = SecretFakeVault(memberID: SecretHomes.member("3"))
    let studio = SecretFakeVault(memberID: SecretHomes.member("1"))
    let fixture = SecretSessionFixture()

    var computers: [SecretHomeComputer] {
        [
            SecretHomeComputer(key: studioKey, name: "studio", client: studio),
            SecretHomeComputer(key: homeKey, name: "home-mac", client: home),
        ]
    }

    /// The page's home model, whose home's sessions all go through one fake
    /// vault's answers: the pair gives both vaults the same script when a test
    /// wants a session over the one it names.
    func page() -> SecretsViewModel {
        SecretsViewModel(home: homeModel())
    }

    func homeModel() -> SecretsHomeModel {
        let fixture = fixture
        return SecretsHomeModel(computers: computers, makeSession: { client in
            fixture.session(over: client as? SecretFakeVault)
        })
    }

    /// studio is the home, and home-mac points at it: what the phone resolves
    /// before a list read turns out to be refused.
    func studioClaimsHome() async {
        await studio.always(.secretHome, .body(SecretHomes.homeBody(home: true, memberID: studio.vaultMemberID)))
        await home.always(.secretHome, .body(SecretHomes.homeBody(home: false, memberID: studio.vaultMemberID)))
    }

    /// home-mac is the home, and studio points at it.
    func homeClaimsHome() async {
        await home.always(.secretHome, .body(SecretHomes.homeBody(home: true, memberID: home.vaultMemberID)))
        await studio.always(.secretHome, .body(SecretHomes.homeBody(home: false, memberID: home.vaultMemberID)))
    }
}

/// The page's asking of every paired computer, and the home it resolves.
@MainActor
@Suite struct SecretHomeProbeTests {
    private func computer(
        _ key: String, _ name: String?, _ vault: SecretFakeVault
    ) -> SecretHomeComputer {
        SecretHomeComputer(key: key, name: name, client: vault)
    }

    @Test func theProbeAsksEveryComputerThatOffersTheQuery() async {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        let silent = SecretFakeVault(memberID: SecretHomes.member("2"))
        await silent.setOffered(false)

        let (resolution, reading) = await SecretHomeProbe.resolve(
            pair.computers + [computer("cccc", "mini", silent)], remembered: nil)
        #expect(resolution == .found(SecretHome.Home(
            computerKey: pair.homeKey, computerName: "home-mac", memberID: SecretHomes.member("3"))))
        #expect(reading.unoffered.map(\.computerKey) == ["cccc"])
        #expect(await silent.calls(.secretHome).isEmpty, "a computer that doesn't offer the query was asked")
        #expect(await pair.home.calls(.secretHome).count == 1)
        #expect(await pair.studio.calls(.secretHome).count == 1)
    }

    /// An unanswered computer doesn't hide the home that answered.
    @Test func aComputerThatDoesNotAnswerIsCarriedWithTheFoundHome() async {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        await pair.studio.always(.secretHome, .lost)

        let (resolution, _) = await SecretHomeProbe.resolve(pair.computers, remembered: nil)
        #expect(resolution == .found(SecretHome.Home(
            computerKey: pair.homeKey, computerName: "home-mac", memberID: SecretHomes.member("3")),
            unasked: [SecretHome.Dropout(computerKey: pair.studioKey, computerName: "studio")]))
    }

    /// `remote_setup_incomplete` from one computer is reported as such, and the
    /// other computer's answer doesn't make it the home.
    @Test func aRefusedQueryIsReported() async {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        await pair.studio.always(.secretHome, .refusal("remote_setup_incomplete", "permanent"))

        let (resolution, _) = await SecretHomeProbe.resolve(pair.computers, remembered: nil)
        #expect(resolution == .disagreement([
            SecretHome.Line(computerName: "studio", sentence: "can't tell which computer keeps the secrets."),
        ]))
    }
}

/// The page's model over two vaults: a home found, its list read, and a
/// wrong-vault refusal that sends nothing and asks the computers again.
@MainActor
@Suite struct SecretsHomeModelTests {
    @Test(arguments: [true, false])
    func aPendingComputerDoesNotDelayTheHomesList(holdsCatalog: Bool) async {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        let gate = SecretTestGate()
        if holdsCatalog {
            await pair.studio.holdCatalog(on: gate)
        } else {
            await pair.studio.hold(.secretHome, on: gate)
        }
        let deadlines = SecretHomeDeadlines()
        let home = SecretsHomeModel(
            computers: [SecretHomeComputer(key: "vm", name: "Test VM", client: pair.studio), pair.computers[1]],
            deadline: { await deadlines.wait($0) },
            makeSession: { pair.fixture.session(over: $0 as? SecretFakeVault) })
        let page = SecretsViewModel(home: home)
        let ready = SecretHomeObserver { page.canChange }
        let reload = Task { await page.reload() }
        await gate.waitUntilEntered()

        // The timeout only bounds a broken test; the invariant is that the list
        // opens while the other computer's operation is still held by the gate.
        let result = await XCTWaiter.fulfillment(of: [ready.expectation], timeout: 5)
        #expect(result == .completed)
        #expect(page.home.home?.computerName == "home-mac")
        #expect(page.canChange)
        #expect(home.unaskedLine == "Still asking Test VM…")
        #expect(await pair.home.calls(.secretList).count == 1)
        #expect(await pair.studio.calls(.secretList).isEmpty)

        let session = home.session
        await deadlines.expire(pair.homeKey)
        await deadlines.expire("vm")
        await reload.value
        #expect(home.unaskedLine == "Test VM couldn't be asked just now.")
        #expect(home.session === session)
        #expect(page.canChange)
        #expect(await pair.home.calls(.secretHome).count == 1)

        await gate.release()
        await deadlines.releaseAll()
    }

    @Test func aLateDeclinedLookupKeepsTheAnsweredHomeAndItsList() async {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        let gate = SecretTestGate()
        await pair.studio.always(.secretHome, .refusal("not_found", "permanent"))
        await pair.studio.hold(.secretHome, on: gate)
        let page = pair.page()
        let ready = SecretHomeObserver { page.canChange }
        let reload = Task { await page.reload() }
        await gate.waitUntilEntered()
        #expect(await XCTWaiter.fulfillment(of: [ready.expectation], timeout: 5) == .completed)
        #expect(page.home.unaskedLine == "Still asking studio…")
        let session = page.home.session
        await gate.release()
        await reload.value
        #expect(page.home.unaskedLine == "studio couldn't be asked just now.")
        #expect(page.canChange && page.home.session === session)
        #expect(await pair.home.calls(.secretList).count == 1)
        #expect(await pair.studio.calls.map(\.method) == [FedOperation.secretHome.rawValue])
    }

    @Test func aLateSecondHomeDropsTheSessionAndDisablesChanges() async throws {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        await pair.studio.always(.secretHome, .body(SecretHomes.homeBody(
            home: true, memberID: pair.studio.vaultMemberID)))
        await pair.home.always(.secretList, .body(Self.listWithOneGrant))
        let gate = SecretTestGate()
        await pair.studio.hold(.secretHome, on: gate)
        let page = pair.page()
        let ready = SecretHomeObserver { page.canChange }
        let reload = Task { await page.reload() }
        await gate.waitUntilEntered()
        #expect(await XCTWaiter.fulfillment(of: [ready.expectation], timeout: 5) == .completed)
        #expect(page.home.session != nil)

        await gate.release()
        await reload.value
        guard case .disagreement = page.home.phase else {
            Issue.record("the late second home did not produce disagreement")
            return
        }
        #expect(page.home.session == nil)
        #expect(page.home.remembered == nil)
        #expect(!page.canChange)
        let grant = try #require(page.entries.first?.grants.first)
        await page.revoke(grant, on: page.session)
        #expect(await pair.home.calls(.secretRevokeGrant).isEmpty)
        #expect(await pair.studio.calls(.secretList).isEmpty)
        #expect(await pair.home.calls(.secretList).count == 1)
    }

    @Test func aLateContradictionDuringRegistrationPreventsTheListRead() async {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        await pair.studio.always(.secretHome, .body(SecretHomes.homeBody(
            home: true, memberID: pair.studio.vaultMemberID)))
        let lateHome = SecretTestGate()
        let registration = SecretTestGate()
        await pair.studio.hold(.secretHome, on: lateHome)
        await pair.home.hold(.secretPhoneKeysRegister, on: registration)
        let page = pair.page()
        let disagreement = SecretHomeObserver {
            if case .disagreement = page.home.phase { return true }
            return false
        }
        let reload = Task { await page.reload() }
        await registration.waitUntilEntered()
        await lateHome.release()
        #expect(await XCTWaiter.fulfillment(of: [disagreement.expectation], timeout: 5) == .completed)
        #expect(page.home.session == nil)
        await registration.release()
        await reload.value
        #expect(await pair.home.calls(.secretList).isEmpty)
        #expect(await pair.studio.calls(.secretList).isEmpty)
    }

    @Test func withoutAnAnsweringHomeTheSearchWaitsForThePendingComputersDeadline() async {
        let pair = SecretHomePair()
        await pair.studio.always(.secretHome, .lost)
        let catalog = SecretTestGate()
        await pair.home.holdCatalog(on: catalog)
        let deadlines = SecretHomeDeadlines()
        let model = SecretsHomeModel(
            computers: pair.computers, deadline: { await deadlines.wait($0) },
            makeSession: { pair.fixture.session(over: $0 as? SecretFakeVault) })
        var finished = false
        let check = Task {
            let result = await model.check()
            finished = true
            return result
        }
        await catalog.waitUntilEntered()
        await deadlines.waitUntilStarted(pair.homeKey)
        #expect(model.phase == .checking)
        #expect(!finished)
        await deadlines.expire(pair.homeKey)
        #expect(await check.value == nil)
        guard case .incomplete = model.phase else {
            Issue.record("a pending home did not settle as incomplete")
            await catalog.release()
            await deadlines.releaseAll()
            return
        }
        #expect(model.session == nil)
        await catalog.release()
        await deadlines.releaseAll()
    }

    @Test func wrongVaultRecoveryWaitsForTheFinalAnswerEvenAfterAHomeIsFound() async {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        let catalog = SecretTestGate()
        await pair.studio.holdCatalog(on: catalog)
        let deadlines = SecretHomeDeadlines()
        let model = SecretsHomeModel(
            computers: pair.computers, deadline: { await deadlines.wait($0) },
            makeSession: { pair.fixture.session(over: $0 as? SecretFakeVault) })
        let found = SecretHomeObserver { model.home != nil }
        var finished = false
        let recovery = Task {
            await model.recoverFromWrongVault()
            finished = true
        }
        #expect(await XCTWaiter.fulfillment(of: [found.expectation], timeout: 5) == .completed)
        #expect(!finished)
        #expect(model.notice == nil)
        await deadlines.expire(pair.studioKey)
        await recovery.value
        #expect(finished)
        #expect(model.notice == "Nothing was sent: the secrets are kept on home-mac. Try again there.")
        #expect(await pair.home.calls(.secretList).isEmpty)
        await catalog.release()
        await deadlines.releaseAll()
    }

    @Test func checksAreSerializedAndEachCallerGetsItsOwnFinalHome() async {
        let pair = SecretHomePair()
        await pair.home.script(
            .secretHome,
            .body(SecretHomes.homeBody(home: true, memberID: pair.home.vaultMemberID)),
            .body(SecretHomes.homeBody(home: false, memberID: pair.studio.vaultMemberID)))
        await pair.studio.script(
            .secretHome,
            .body(SecretHomes.homeBody(home: false, memberID: pair.home.vaultMemberID)),
            .body(SecretHomes.homeBody(home: true, memberID: pair.studio.vaultMemberID)))
        let gate = SecretTestGate()
        await pair.home.hold(.secretHome, on: gate)
        let model = pair.homeModel()
        let first = Task { await model.check() }
        await gate.waitUntilEntered()
        let queued = XCTestExpectation(description: "a second check was requested")
        let second = Task {
            queued.fulfill()
            return await model.check()
        }
        #expect(await XCTWaiter.fulfillment(of: [queued], timeout: 5) == .completed)
        #expect(await pair.home.calls(.secretHome).count == 1)
        await gate.release()
        #expect(await first.value?.computerKey == pair.homeKey)
        #expect(await second.value?.computerKey == pair.studioKey)
        #expect(model.home?.computerKey == pair.studioKey)
        #expect(await pair.home.calls(.secretHome).count == 2)
        #expect(await pair.studio.calls(.secretHome).count == 2)
    }

    @Test(arguments: [SecretFakeVault.Reply.lost, .refusal("not_found", "permanent"), .errorFrame("not_found")])
    func anAnsweredHomeSuppliesTheSessionAndListWhenAnotherComputerDrops(_ reply: SecretFakeVault.Reply) async {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        await pair.studio.always(.secretHome, reply)
        let model = pair.page()
        let home = SecretHome.Home(
            computerKey: pair.homeKey, computerName: "home-mac", memberID: SecretHomes.member("3"))

        await model.reload()
        #expect(model.home.phase == .found(home, unasked: [
            SecretHome.Dropout(computerKey: pair.studioKey, computerName: "studio"),
        ]))
        #expect(model.home.remembered == home)
        #expect(model.home.session != nil)
        #expect(model.home.unaskedLine == "studio couldn't be asked just now.")
        #expect(model.canChange)
        #expect(await pair.home.calls(.secretList).count == 1)
        #expect(await pair.studio.calls(.secretList).isEmpty)
        #expect(await pair.studio.calls(.secretPhoneKeysRegister).isEmpty)

        let session = model.home.session
        await pair.homeClaimsHome()
        await model.reload()
        #expect(model.home.phase == .found(home))
        #expect(model.home.unaskedLine == nil)
        #expect(model.home.session === session)
    }

    @Test func aRefusingPreviousHomeIsClearedWhileAnotherComputerIsStillPending() async throws {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        let model = pair.page()
        await model.reload()
        try #require(model.canChange && model.home.remembered != nil)
        await pair.home.always(.secretHome, .refusal("not_found", "permanent"))
        let gate = SecretTestGate()
        await pair.studio.hold(.secretHome, on: gate)
        let cleared = SecretHomeObserver { model.home.remembered == nil && model.home.session == nil }
        let reload = Task { await model.reload() }
        await gate.waitUntilEntered()
        #expect(await XCTWaiter.fulfillment(of: [cleared.expectation], timeout: 5) == .completed)
        #expect(model.home.phase == .checking)
        #expect(!model.canChange)
        await gate.release()
        await reload.value
        #expect(model.home.phase == .incomplete([SecretHome.Line(computerName: "home-mac", sentence: "couldn't be asked.")]))
        #expect(model.home.session == nil && model.home.remembered == nil)
        #expect(await pair.home.calls(.secretList).count == 1, "only the first check had a home")
        #expect(await pair.studio.calls(.secretList).isEmpty)
    }

    @Test(arguments: [false, true])
    func multipleUnaskedComputersShareOneQuietLine(firstDeclines: Bool) async {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        await pair.studio.always(.secretHome, .lost)
        let vm = SecretFakeVault(memberID: SecretHomes.member("2"))
        await vm.always(.secretHome, firstDeclines ? .refusal("not_found", "permanent") : .lost)
        let model = SecretsHomeModel(
            computers: [SecretHomeComputer(key: "vm", name: "Test VM", client: vm)] + pair.computers,
            makeSession: { _ in pair.fixture.session(over: pair.home) })

        await model.check()
        #expect(model.unaskedLine == "Test VM and studio couldn't be asked just now.")
    }

    @Test func homeUnreachableMeansTheRememberedHomeItselfDidNotAnswer() async throws {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        let model = pair.homeModel()
        let home = try #require(await model.check())
        await pair.home.always(.secretHome, .lost)

        await model.check()
        #expect(model.phase == .homeUnreachable(home, [
            SecretHome.Line(computerName: "home-mac", sentence: "couldn't be asked."),
        ]))
        #expect(model.session == nil)
        #expect(model.remembered == nil)
    }

    @Test func anAnsweringRememberedHomeIsNotCalledUnreachableWhenNoHomeIsFound() async {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        let model = pair.homeModel()
        let home = await model.check()
        await pair.home.always(.secretHome, .body(SecretHomes.homeBody(home: false, memberID: pair.studio.vaultMemberID)))
        await pair.studio.always(.secretHome, .lost)

        await model.check()
        #expect(model.phase == .incomplete([
            SecretHome.Line(computerName: "studio", sentence: "couldn't be asked."),
        ]))
        #expect(model.remembered == home)
        #expect(model.session == nil)
    }

    @Test(arguments: [false, true])
    func anOpenConfirmationCannotFollowTheVaultToAnotherComputer(listFails: Bool) async throws {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        await pair.home.always(.secretList, .body(Self.listWithOneGrant))
        let page = pair.page()
        await page.reload()
        let reviewed = try #require(page.session)
        let entry = try #require(page.entries.first)
        let grant = try #require(entry.grants.first)
        try #require(page.canChange)

        // The resolver is shared with Budgets. It can change before this page
        // starts its own read, even when both lists have identical row IDs.
        await pair.studioClaimsHome()
        await pair.studio.always(.secretList, listFails ? .lost : .body(Self.listWithOneGrant))
        _ = await page.home.check()
        let current = try #require(page.session)
        try #require(current !== reviewed && page.home.home?.computerKey == pair.studioKey)
        #expect(!page.canChange && page.entries.isEmpty)
        await page.refresh()
        #expect(page.canChange == !listFails)
        if listFails, case .loading = page.phase { Issue.record("The new vault never left Reading after a failed list") }
        #expect(!page.isShowingStale)
        #expect(page.entries == (listFails ? [] : [entry]))
        await page.delete(entry, on: reviewed)
        await page.revoke(grant, on: reviewed)
        for vault in [pair.home, pair.studio] {
            #expect(await vault.calls(.secretDelete).isEmpty)
            #expect(await vault.calls(.secretRevokeGrant).isEmpty)
            #expect(await vault.calls(.secretList).count == 1)
        }
        if !listFails {
            await page.revoke(grant, on: current)
            #expect(await pair.studio.calls(.secretRevokeGrant).count == 1)
            #expect(await pair.home.calls(.secretRevokeGrant).isEmpty)
        }
    }

    /// A fleet vault's list, its fleet rows and a delete reviewed from it all
    /// belong to that vault. When another fleet vault becomes current and
    /// reading its list fails, the page shows none of the first vault's rows,
    /// and confirming the earlier review, or revoking a row the first list
    /// showed, signs nothing and sends nothing to either vault.
    @Test func aReviewedFleetDeleteCannotFollowTheVaultToAnotherComputer() async throws {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        await pair.home.always(.secretList, .body(Self.fleetListWithOneCopy))
        await pair.home.always(.secretDelete, .body(SecretGolden.deleteStatementResult))
        let page = pair.page()
        await page.reload()
        let reviewed = try #require(page.session)
        let entry = try #require(page.entries.first)
        try #require(page.canChange && page.fleet?.catchUpComplete == true)
        let own = try #require(entry.fleetGrants.first?.agentSummary)
        let copy = try #require(page.fleetPage?.groups(for: entry.name).first?.copies.grants.first?.agentSummary)
        let review = try #require(await page.reviewDelete(entry, on: reviewed))
        #expect(await pair.home.calls(.secretDelete).count == 1)

        // From here on, any signed delete either vault received would be
        // answered as done, so nothing but the calls themselves hides a leak.
        await pair.home.always(.secretDelete, .body(SecretGolden.deleteResult))
        await pair.studioClaimsHome()
        await pair.studio.always(.secretList, .lost)
        await pair.studio.always(.secretDelete, .body(SecretGolden.deleteResult))
        _ = await page.home.check()
        let current = try #require(page.session)
        try #require(current !== reviewed && page.home.home?.computerKey == pair.studioKey)
        #expect(page.fleet == nil && page.fleetPage == nil && page.entries.isEmpty)
        await page.refresh()
        #expect(await pair.studio.calls(.secretList).count == 1)
        if case .failed = page.phase {} else { Issue.record("The new vault's failed list left \(page.phase)") }
        #expect(!page.canChange && !page.isShowingStale)
        #expect(page.fleet == nil && page.fleetPage == nil && page.entries.isEmpty)

        await page.confirmDelete(review)
        await page.revoke(own, on: reviewed)
        await page.revoke(copy, on: reviewed)
        #expect(pair.fixture.maker.signatures == 0, "the reviewed statement was signed")
        #expect(page.deleting == nil && page.revoking.isEmpty)
        #expect(await pair.home.calls(.secretDelete).count == 1, "a signed delete went to the reviewed vault")
        #expect(await pair.studio.calls(.secretDelete).isEmpty, "a delete went to the new vault")
        for vault in [pair.home, pair.studio] {
            #expect(await vault.calls(.secretRevokeGrant).isEmpty)
            #expect(await vault.calls(.secretList).count == 1)
        }
    }

    @Test func aGrantUseDoesNotCancelAReviewedRevoke() async throws {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        let page = pair.page()
        await pair.home.always(.secretList, .body(SecretGolden.listResult))
        await page.reload()
        let reviewed = try #require(page.entries.first?.grants.first)
        let owner = try #require(page.session)
        let used = SecretGolden.listResult.replacingOccurrences(of: "1700000001000", with: "1700000001234")
        await pair.home.always(.secretList, .body(used))
        await page.refresh()
        let current = try #require(page.entries.first?.grants.first)
        try #require(current.grantID == reviewed.grantID && current.lastUsedMillis != reviewed.lastUsedMillis)
        await pair.home.always(.secretRevokeGrant, .body(#"{"outcome":"revoked"}"#))
        await page.revoke(reviewed, on: owner)
        #expect(await pair.home.calls(.secretRevokeGrant).map(\.params) == [["grant_id": reviewed.grantID]])
        #expect(await pair.studio.calls(.secretRevokeGrant).isEmpty)
    }

    @Test(arguments: [false, true])
    func deletionChecksTheReviewedIncarnationAfterARefresh(replaced: Bool) async throws {
        let fixture = SecretSessionFixture()
        let session = fixture.session()
        let page = SecretsViewModel(home: .fixed(session: session, memberID: SecretFakeVault.memberID, computerName: "Studio"))
        let key = SecretGolden.deletableEntry
        let original = SecretGolden.listResult.replacingOccurrences(of: "0123456789abcdef0123456789abcdef", with: key.incarnation)
        await fixture.vault.always(.secretList, .body(original))
        await page.reload()
        let reviewed = try #require(page.entries.first)
        try #require(reviewed.incarnation == key.incarnation)
        let gate = SecretTestGate()
        await fixture.vault.hold(.secretDelete, on: gate)
        await fixture.vault.script(.secretDelete, .body(SecretGolden.deleteStatementResult), .body(SecretGolden.deleteResult))
        let deletion = Task { await page.delete(reviewed, on: session) }
        await gate.waitUntilEntered()
        let latest = (replaced ? SecretGolden.listResult : original).replacingOccurrences(of: "1700000001000", with: "1700000001234")
        await fixture.vault.always(.secretList, .body(latest))
        await page.refresh()
        await gate.release()
        await deletion.value
        let fresh = try #require(page.entries.first)
        #expect(fresh.grants.first?.lastUsedMillis != reviewed.grants.first?.lastUsedMillis)
        #expect((fresh.incarnation != reviewed.incarnation) == replaced)
        #expect(fixture.maker.signatures == (replaced ? 0 : 1))
        #expect(await fixture.vault.calls(.secretDelete).count == (replaced ? 1 : 2))
    }

    @Test func thePageReadsOnlyTheHomesList() async {
        let pair = SecretHomePair()
        await pair.homeClaimsHome()
        let model = pair.page()

        await model.reload()
        #expect(model.home.home?.displayName == "home-mac")
        #expect(model.home.keptLine == "Kept on home-mac")
        #expect(model.canChange)
        #expect(await pair.studio.calls(.secretList).isEmpty, "the list was read from a vault that keeps no secrets")
        #expect(await pair.home.calls(.secretList).count == 1)
    }

    @Test func thePageReadsNothingWhenTheComputersDisagree() async {
        let pair = SecretHomePair()
        await pair.home.always(.secretHome, .body(SecretHomes.homeBody(home: true, memberID: pair.home.vaultMemberID)))
        await pair.studio.always(.secretHome, .body(SecretHomes.homeBody(home: true, memberID: pair.studio.vaultMemberID)))
        let registration = SecretTestGate()
        await pair.home.hold(.secretPhoneKeysRegister, on: registration)
        await pair.studio.hold(.secretPhoneKeysRegister, on: registration)
        let model = pair.page()
        let disagreement = SecretHomeObserver {
            if case .disagreement = model.home.phase { return true }
            return false
        }

        let reload = Task { await model.reload() }
        #expect(await XCTWaiter.fulfillment(of: [disagreement.expectation], timeout: 5) == .completed)
        await registration.release()
        await reload.value
        guard case let .disagreement(lines) = model.home.phase else {
            Issue.record("two homes resolved to \(model.home.phase)")
            return
        }
        #expect(lines.count == 2)
        #expect(!model.canChange)
        #expect(await pair.home.calls(.secretList).isEmpty)
        #expect(await pair.studio.calls(.secretList).isEmpty)
    }

    /// The phone resolved studio as the home, and studio's vault refused the
    /// list because the secrets live elsewhere: nothing is sent again, the
    /// computers are asked again, and the page says in one sentence where the
    /// secrets are.
    @Test func aWrongVaultRefusalSendsNothingAndResolvesAgain() async {
        let pair = SecretHomePair()
        await pair.studioClaimsHome()
        await pair.studio.always(
            .secretList,
            .refusal("secret_home_elsewhere", "permanent"))
        let model = pair.page()

        await model.reload()
        let refusedCalls = await pair.studio.calls(.secretList).count
        #expect(refusedCalls == 1, "the refused list read was not sent exactly once")

        // The home now answers as the home, as it does once the setting is
        // corrected: the page can say where the secrets are.
        await pair.homeClaimsHome()
        await model.home.recoverFromWrongVault()

        #expect(model.home.home?.displayName == "home-mac")
        #expect(model.home.notice == "Nothing was sent: the secrets are kept on home-mac. Try again there.")
        #expect(await pair.studio.calls(.secretList).count == refusedCalls,
                "the refused vault was asked again by itself")
        #expect(await pair.home.calls(.secretList).isEmpty, "a list was read without the person tapping")
        #expect(!model.canChange, "the page claims a list it never read")

        // The person's tap reads the home.
        await model.refresh()
        #expect(await pair.home.calls(.secretList).count == 1)
        #expect(model.canChange)
    }

    /// A revoke refused because the secrets live elsewhere is never sent
    /// again, and turns the page back to asking where the secrets are: here
    /// the other computer now says it is the home.
    @Test func aWrongVaultRefusalOnARevokeSendsNothingAgain() async {
        let pair = SecretHomePair()
        await pair.studioClaimsHome()
        await pair.studio.always(.secretList, .body(Self.listWithOneGrant))
        let model = pair.page()
        await model.reload()
        #expect(model.home.home?.displayName == "studio", "setup: studio was not resolved as the home")

        // A grant to revoke, read from studio's vault as its list has it.
        let read = pair.fixture.session(over: pair.studio)
        let entries = try? await read.list()
        let grant = entries?.first?.grants.first
        guard let grant else {
            Issue.record("setup: the list carried no grant")
            return
        }
        await pair.studio.always(.secretRevokeGrant, .refusal("secret_home_elsewhere", "permanent"))
        await pair.homeClaimsHome()
        await model.revoke(grant, on: model.session)

        #expect(await pair.studio.calls(.secretRevokeGrant).count == 1, "the refused revoke was sent again")
        #expect(await pair.home.calls(.secretRevokeGrant).isEmpty, "the revoke was sent elsewhere by itself")
        #expect(model.home.home?.displayName == "home-mac", "the home was not resolved again")
        #expect(model.home.notice == "Nothing was sent: the secrets are kept on home-mac. Try again there.")
    }

    /// A fleet vault's list: the secret the golden delete statement names,
    /// with one permission of its own, and one copy served on studio.
    static let fleetListWithOneCopy = #"{"mode":"fleet","catch_up":{"complete":true},"secrets":[{"name":"key","kind":"agent_api_key","incarnation":"00000000000000000000000000000149","state":"active","host":"x.test","path_prefix":"/repos/a","location":"header:X-Api-Key","grants":[],"fleet_grants":[{"grant_id":"0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b","holder":{"kind":"agent","agent_id":"H","workers":false},"duration":"permanent","state":"live"}]}],"other_computers":[{"computer":"fed-computer:11111111111111111111111111111111","secrets":[{"name":"key","local":true,"fleet_grants":[{"grant_id":"0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c","holder":{"kind":"agent","agent_id":"H","workers":true},"duration":"permanent","state":"live"}]}]}]}"#

    static let listWithOneGrant = #"{"secrets":[{"name":"github","kind":"agent_api_key","incarnation":"0123456789abcdef0123456789abcdef","state":"active","host":"api.github.com","location":"authorization_bearer","grants":[{"grant_id":"01HF7YB0000000000000000001","scope":{"owner":"reserved:prefrontal","kind":"head","ref":"H"},"coverage":"scope","duration":"permanent"}]}]}"#
}

@MainActor
private final class SecretHomeObserver {
    let expectation = XCTestExpectation(description: "the expected home state is published")
    private let predicate: @MainActor () -> Bool
    private var fulfilled = false

    init(_ predicate: @escaping @MainActor () -> Bool) {
        self.predicate = predicate
        observe()
    }

    private func observe() {
        withObservationTracking {
            if predicate(), !fulfilled {
                fulfilled = true
                expectation.fulfill()
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }
}

private actor SecretHomeDeadlines {
    private var gates: [String: SecretTestGate] = [:]

    private func gate(_ key: String) -> SecretTestGate {
        if let gate = gates[key] { return gate }
        let gate = SecretTestGate()
        gates[key] = gate
        return gate
    }

    func wait(_ key: String) async { await gate(key).wait() }
    func waitUntilStarted(_ key: String) async { await gate(key).waitUntilEntered() }
    func expire(_ key: String) async { await gate(key).release() }
    func releaseAll() async {
        for gate in gates.values { await gate.release() }
    }
}
