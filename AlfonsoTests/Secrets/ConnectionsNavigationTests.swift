import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized) struct ConnectionsNavigationTests {
    @Test func drawerWalkKeepsTheSelectedComputerThroughWritesAndHistory() async throws {
        try await walk()
    }

    /// Home is built anew when a computer comes or goes. The person who does that is on Computers.
    @Test func thePageStaysWhenAComputerComesOrGoes() throws {
        var account = "signed-in"
        let (_, router) = makeRouter([], account: { account })
        let host = try ConnectionsPageHost(router.navigation)
        defer { router.stop(); host.close() }
        let before = try #require(router.home?.shell)
        before.show(.computers)
        router.replaceHome()
        let after = try #require(router.home?.shell)
        #expect(after !== before && after.section == .computers)
        #expect(after.children.contains { $0 is ComputersController })
        // Another account begins with its Fonsos.
        account = "another-account"
        router.replaceHome()
        host.window.layoutIfNeeded()
        #expect(router.home?.shell?.section == .alfonsos)
    }

    @Test func aServiceWithNoSignInOpensItsOwnRulesAndHistory() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.connectorsList, .body(ConnectionsFixture.data(["rows": []])))
        var noKey: [String: Any] = ConnectionsFixture.row(id: "local-mcp", name: "Local files")
        noKey["credential"] = NSNull()
        let uncertain = ConnectionsFixture.row(id: "unconfirmed", name: "Unconfirmed service")
        await client.respond(.connectionsOverview, .body(ConnectionsFixture.data(["connections": [noKey, uncertain]])))
        let (environment, router) = makeRouter([client.source])
        let host = try ConnectionsPageHost(router.navigation)
        defer { router.stop(); host.close() }

        UIView.performWithoutAnimation { router.open(.signIns(.overview())) }
        try await readTestProgress { host.view(label: "Local files") != nil }
        let texts = host.texts()
        let noSignIn = try #require(texts.firstIndex(of: "Services that don’t need a sign-in"))
        let localFiles = try #require(texts.firstIndex(of: "Local files"))
        let other = try #require(texts.firstIndex(of: "Other services"))
        let unconfirmed = try #require(texts.firstIndex(of: "Unconfirmed service"))
        #expect(noSignIn < localFiles && localFiles < other && other < unconfirmed)
        try host.tap(label: "Local files")
        try await readTestProgress { environment.connections.policies.value != nil && environment.connections.recent.hasReadPage }
        #expect(environment.connections.selectedKey == .init(computerID: client.id, connectionID: "local-mcp"))
        try host.tap("connection-see-all")
        try await readTestProgress { environment.connections.history.hasReadPage }
        let calls = await client.calls.filter { [FedOperation.policiesList.rawValue, FedOperation.auditList.rawValue].contains($0.method) }
        #expect(calls.count == 3 && calls.allSatisfy { $0.params["connection_id"] as? String == "local-mcp" })
        #expect(await client.writes.isEmpty)
    }

    /// Until the new rows are drawn, the page still has the size of the short one before them, and any place in it looks like the end.
    @Test func theNextPageOfTheHistoryIsReadOnlyAtTheEndOfTheDrawnOne() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.connectorsList, .body(ConnectionsFixture.data(["rows": []])))
        var noKey: [String: Any] = ConnectionsFixture.row(id: "local-mcp", name: "Local files")
        noKey["credential"] = NSNull()
        await client.respond(.connectionsOverview, .body(ConnectionsFixture.data(["connections": [noKey]])))
        let (environment, router) = makeRouter([client.source])
        let host = try ConnectionsPageHost(router.navigation)
        defer { router.stop(); host.close() }
        let model = environment.connections
        UIView.performWithoutAnimation { router.open(.signIns(.overview())) }
        try await readTestProgress { host.view(label: "Local files") != nil }
        try host.tap(label: "Local files")
        try await readTestProgress { model.recent.hasReadPage }
        try host.tap("connection-see-all")
        try await readTestProgress { model.history.hasReadPage }
        let page = try #require(router.navigation.topViewController as? ConnectionHistoryPage)
        try await settle(router.navigation)

        let fifty = try JSONDecoder().decode(ConnectionWire.AuditPage.self, from: audit(1...50, cursor: 50))
        var history = ConnectionHistory()
        history.apply(.loaded(fifty), requested: nil)
        model.history = history
        page.scrollViewDidScroll(page.scroll)
        #expect(!model.history.isLoading)

        try await readTestProgress { page.view.layoutIfNeeded(); return page.scroll.contentSize.height > page.scroll.bounds.height }
        #expect(!model.history.isLoading)
        page.scroll.setContentOffset(CGPoint(x: 0, y: page.scroll.contentSize.height - page.scroll.bounds.height), animated: false)
        try await readTestProgress { model.history.finished }
        let cursors = await client.calls.filter { $0.method == FedOperation.auditList.rawValue }.compactMap { $0.params["cursor"] as? UInt64 }
        #expect(cursors == [50])
    }

    @Test func aRetainedBindingRejectsRowPairingAndAccountReplacement() async throws {
        let client = ConnectionsFixtureClient()
        let other = ConnectionsFixtureClient("studio")
        let (environment, router) = makeRouter([client.source, other.source])
        defer { router.stop() }
        await client.respond(.connectorsList, .body(keyList(incarnation: "old")))
        await other.respond(.connectorsList, .body(ConnectionsFixture.data(["rows": []])))
        let scope = UnifiedSignInsModel.Scope(account: "signed-in", accountVisit: ObjectIdentifier(environment.connections.accountVisit),
            sources: [.init(computer: .init(key: client.id, name: "Home"), client: client),
                      .init(computer: .init(key: other.id, name: "Studio"), client: other)])
        var current = scope
        let model = UnifiedSignInsModel { current }
        await model.reload()
        let before = try #require(model.projection.entries.first)
        let id = try #require(model.entryID(before))
        let revision = model.revision
        let oldRoute = try #require(model.openEntry(id, revision: revision))
        guard case let .signIn(_, rowID, binding?) = oldRoute else {
            Issue.record("Expected the source page directly when the key had no linked services")
            return
        }

        current = .init(account: scope.account, accountVisit: scope.accountVisit, sources: Array(scope.sources.dropFirst()))
        #expect(model.openEntry(id, revision: revision) == nil)
        current = .init(account: "different-account", accountVisit: scope.accountVisit, sources: scope.sources)
        #expect(model.openEntry(id, revision: revision) == nil)

        current = scope
        await client.respond(.connectorsList, .body(keyList(incarnation: "replacement")))
        let manager = SignInsModel(computer: scope.sources[0].computer, paired: [], client: client, binding: binding)
        await manager.load()
        #expect(manager.list?.rows.first?.incarnation == "replacement")
        #expect(manager.row(rowID) == nil)
        await model.reload()
        #expect(model.openEntry(id, revision: revision) == nil)
        let after = try #require(model.projection.entries.first)
        let replacement = try #require(model.entryID(after))
        #expect(replacement != id && model.openEntry(replacement, revision: model.revision) != nil)
        #expect(await client.writes.isEmpty)
    }

    @Test func aListedServiceCannotOpenRulesForAReplacementWithTheSameID() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.connectorsList, .body(ConnectionsFixture.data(["rows": []])))
        await client.enqueue(.connectionsOverview, .body(ConnectionsFixture.overview([ConnectionsFixture.row(name: "Listed mail")])))
        await client.respond(.connectionsOverview, .body(ConnectionsFixture.overview([ConnectionsFixture.row(name: "Replacement")])))
        let (environment, router) = makeRouter([client.source])
        let host = try ConnectionsPageHost(router.navigation)
        defer { router.stop(); host.close() }

        UIView.performWithoutAnimation { router.open(.signIns(.overview())) }
        try await readTestProgress { host.view(label: "Listed mail") != nil }
        try host.tap(label: "Listed mail")
        try await readTestProgress { environment.connections.detailState == .missing }
        #expect(!host.texts().contains { $0.contains("Replacement") })
        #expect(await client.calls.map(\.method).allSatisfy {
            [FedOperation.connectionsOverview, .connectorsList, .harnessStatus].map(\.rawValue).contains($0)
        })
        #expect(await client.writes.isEmpty)
    }

    @Test func openDetailKeepsItsOriginalWhenADelayedCopyAnswers() async throws {
        let home = ConnectionsFixtureClient(String(repeating: "11", count: 32))
        let work = ConnectionsFixtureClient(String(repeating: "22", count: 32))
        let homeComputer = SignInsComputer(key: home.id, name: "Home")
        let workComputer = SignInsComputer(key: work.id, name: "Work")
        let member = try #require(homeComputer.memberID)
        let delayed = ConnectionLatch()
        let scope = UnifiedSignInsModel.Scope(account: "signed-in", accountVisit: ObjectIdentifier(home),
            sources: [.init(computer: homeComputer, client: home), .init(computer: workComputer, client: work)])
        let model = UnifiedSignInsModel { scope }
        func account(_ incarnation: String, home: String? = nil) -> [String: Any] {
            var row: [String: Any] = ["id": "account", "incarnation": incarnation, "kind": "account",
                                      "name": "Shared account", "status": ["state": "ok"]]
            row["home_computer"] = home
            return row
        }
        let original = account("original")
        let copy = ConnectionsFixture.data(["rows": [account("copy", home: member)]])
        await home.respond(.connectorsList, .body(ConnectionsFixture.data(["rows": [original]])))
        await work.respond(.connectorsList, .body(copy))
        await work.enqueue(.connectorsList, .body(copy), gate: delayed)
        var service = ConnectionsFixture.row()
        service["credential"] = "account"
        await home.respond(.connectionsOverview, .body(ConnectionsFixture.overview([service])))
        await work.respond(.connectionsOverview, .body(ConnectionsFixture.overview([service])))

        let read = Task { await model.reload() }
        defer { read.cancel(); Task { await delayed.release() } }
        try await readTestProgress { model.projection.entries.first?.services.count == 1 }
        let initial = try #require(model.projection.entries.first)
        #expect(initial.sources.map(\.computer) == [homeComputer])
        #expect(model.isLoading)
        let entryID = try #require(model.entryID(initial))
        let route = try #require(model.openEntry(entryID, revision: model.revision))
        guard case let .entry(visit, openedID) = route else {
            Issue.record("Expected the linked sign-in to open an aggregate detail")
            return
        }
        #expect(visit === model)

        await delayed.release()
        await read.value
        let current = try #require(visit.entry(openedID))
        #expect(current.sources.map(\.computer) == [homeComputer, workComputer])
        #expect(current.services.map(\.source.computer) == [homeComputer, workComputer])

        let replacement = account("replacement")
        await home.respond(.connectorsList, .body(ConnectionsFixture.data(["rows": [original, replacement]])))
        await model.reload()
        #expect(visit.entry(openedID) == nil)
        await home.respond(.connectorsList, .body(ConnectionsFixture.data(["rows": [replacement]])))
        await model.reload()
        #expect(visit.entry(openedID) == nil)
    }

    @Test func canonicallyEquivalentCredentialDoesNotValidateAnOldServiceRow() async throws {
        let home = ConnectionsFixtureClient()
        let scope = UnifiedSignInsModel.Scope(account: "signed-in", accountVisit: ObjectIdentifier(home),
            sources: [.init(computer: .init(key: home.id, name: "Home"), client: home)])
        let model = UnifiedSignInsModel { scope }
        await home.respond(.connectorsList, .body(ConnectionsFixture.data(["rows": []])))
        var service = ConnectionsFixture.row()
        let composed = "credential-caf\u{e9}"
        let decomposed = "credential-cafe\u{301}"
        #expect(composed == decomposed && !composed.utf8.elementsEqual(decomposed.utf8))
        service["credential"] = composed
        await home.respond(.connectionsOverview, .body(ConnectionsFixture.overview([service])))
        await model.reload()
        let drawn = try #require(model.projection.standaloneServices.first?.source)
        #expect(model.openService(drawn, revision: model.revision) != nil)

        service["credential"] = decomposed
        await home.respond(.connectionsOverview, .body(ConnectionsFixture.overview([service])))
        await model.reload()
        let current = try #require(model.projection.standaloneServices.first?.source)
        #expect(model.openService(drawn, revision: model.revision) == nil)
        #expect(model.openService(current, revision: model.revision) != nil)
    }

    @Test(arguments: ["unchanged", "changed bytes", "disconnected", "ambiguous", "unreadable", "explicit"])
    func aListedServiceChecksItsSearchProofAgainBeforeReadingRulesOrHistory(change: String) async throws {
        let home = ConnectionsFixtureClient()
        let away = ConnectionsFixtureClient("away")
        let fixture = ConnectionsFixture.self
        let first = "credential-caf\u{e9}"
        let second = "credential-cafe\u{301}"
        #expect(first == second && !first.utf8.elementsEqual(second.utf8))
        let original = fixture.searchOverview([fixture.searchLink(first)])
        let current: Data
        switch change {
        case "unchanged":
            current = fixture.searchOverview([fixture.searchLink(first), fixture.searchLink(second, connected: false)])
        case "changed bytes": current = fixture.searchOverview([fixture.searchLink(second)])
        case "disconnected": current = fixture.searchOverview([fixture.searchLink(first, connected: false)])
        case "ambiguous": current = fixture.searchOverview([fixture.searchLink(first), fixture.searchLink(second)])
        case "unreadable": current = fixture.searchOverview([fixture.searchLink(first), ["connected": "yes"]])
        default:
            var row = fixture.row()
            row["credential"] = first
            current = fixture.overview([row])
        }
        let scope = UnifiedSignInsModel.Scope(account: "signed-in", accountVisit: ObjectIdentifier(home),
            sources: [.init(computer: .init(key: home.id, name: "Home"), client: home)])
        let signIns = UnifiedSignInsModel { scope }
        let credentialRow: [String: Any] = ["id": first, "incarnation": "original", "kind": "account",
                                            "name": "Account", "status": ["state": "ok"]]
        await home.respond(.connectorsList, .body(fixture.data(["rows": [credentialRow]])))
        await home.respond(.connectionsOverview, .body(original))
        await signIns.reload()
        let drawn = try #require(signIns.projection.entries.first?.services.first?.source)
        let route = try #require(signIns.openService(drawn, revision: signIns.revision))
        guard case .listedConnection(let listing) = route else {
            Issue.record("Expected the service route to carry the listing that was opened")
            return
        }

        let connections = ConnectionsModel()
        defer { connections.close() }
        connections.updateComputers([home.source, away.source], accountID: "signed-in")
        connections.open()
        try await readTestProgress { connections.rows.count == 2 }

        await home.respond(.connectionsOverview, .body(current))
        await signIns.reload()
        let unchanged = change == "unchanged"
        #expect(signIns.canOpenService(drawn) == unchanged)
        #expect((signIns.openService(drawn, revision: signIns.revision) != nil) == unchanged)

        connections.show(listing.key, listedAs: listing)
        if unchanged {
            try await readTestProgress { connections.policies.value != nil && connections.recent.hasReadPage }
            let page = try #require(connections.presentation)
            connections.showHistory(page)
            try await readTestProgress { connections.history.hasReadPage }
        } else {
            try await readTestProgress { connections.detailState == .missing }
            #expect(connections.presentation == nil)
        }
        let calls = await home.calls
        #expect(calls.filter { $0.method == FedOperation.connectionsOverview.rawValue }.count == 4)
        #expect(calls.filter { $0.method == FedOperation.policiesList.rawValue }.count == (unchanged ? 1 : 0))
        #expect(calls.filter { $0.method == FedOperation.auditList.rawValue }.count == (unchanged ? 2 : 0))
        #expect(await away.calls.map(\.method) == [FedOperation.connectionsOverview.rawValue])
        #expect(await home.writes.isEmpty)
    }

    @Test func partialAndOfflineListingsAreNotAnEmptyFleet() async {
        let home = ConnectionsFixtureClient()
        let studio = ConnectionsFixtureClient("studio")
        let accountVisit = ObjectIdentifier(home)
        let model = UnifiedSignInsModel {
            .init(account: "signed-in", accountVisit: accountVisit, sources: [
                .init(computer: .init(key: home.id, name: "Home"), client: home),
                .init(computer: .init(key: studio.id, name: "Studio"), client: studio),
            ])
        }
        await home.respond(.connectorsList, .offline)
        await home.respond(.connectionsOverview, .offline)
        await studio.respond(.connectorsList, .body(ConnectionsFixture.data(["rows": [["unreadable": true]]])))
        await studio.respond(.connectionsOverview, .body(ConnectionsFixture.overview([])))
        await model.reload()
        #expect(!model.isEmpty)
        #expect(model.issues.map(\.text) == ["Home isn’t answering.", "Some sign-ins, keys or services couldn’t be read on Studio."])

        for client in [home, studio] {
            await client.respond(.connectorsList, .body(ConnectionsFixture.data(["rows": []])))
            await client.respond(.connectionsOverview, .body(ConnectionsFixture.overview([])))
        }
        await model.reload()
        #expect(model.isEmpty && model.issues.isEmpty)
    }

    @Test func replacingHomeKeepsTheOpenHistoryOnTheSameConnection() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.auditList, .body(audit((1...2), cursor: nil)))
        let (environment, router) = makeRouter([client.source])
        let host = try ConnectionsPageHost(router.navigation)
        defer { router.stop(); host.close() }
        let model = environment.connections
        UIView.performWithoutAnimation { router.open(.connections(.connection(ConnectionsFixture.key))) }
        try await readTestProgress { model.recent.entries.count == 2 && router.navigation.transitionCoordinator == nil }
        let page = try #require(model.presentation)
        try host.tap("connection-see-all")
        try await readTestProgress { model.history.entries.count == 2 && router.navigation.transitionCoordinator == nil }
        let history = try #require(router.navigation.topViewController as? ConnectionHistoryPage)
        router.replaceHome()
        host.window.layoutIfNeeded()
        #expect(router.navigation.topViewController === history)
        #expect(model.accepts(page))
        #expect(host.view("connection-history-1") != nil)
        try host.tap(label: "Back")
        try await readTestProgress { router.navigation.transitionCoordinator == nil }
        #expect(model.history.entries.isEmpty)
        #expect(model.accepts(page))
        #expect(await client.writes.isEmpty)
    }

    @Test func changingAccountsDropsTheConnectionVisitInsteadOfRestoringIt() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.auditList, .body(audit((1...2), cursor: nil)))
        var account = "signed-in"
        let (environment, router) = makeRouter([client.source], account: { account })
        let host = try ConnectionsPageHost(router.navigation)
        defer { router.stop(); host.close() }
        let model = environment.connections
        UIView.performWithoutAnimation { router.open(.connections(.connection(ConnectionsFixture.key))) }
        try await readTestProgress { model.recent.entries.count == 2 && router.navigation.transitionCoordinator == nil }
        let visit = try #require(model.presentation)
        account = "different-account"
        router.replaceHome()
        host.window.layoutIfNeeded()
        #expect(router.navigation.viewControllers.count == 1 && router.navigation.topViewController === router.home)
        #expect(!model.accepts(visit))
        #expect(model.recent.entries.isEmpty)
        #expect(await client.writes.isEmpty)
    }

    @Test func unpairedRouteCannotReadTheRemainingComputer() async throws {
        let client = ConnectionsFixtureClient("studio")
        let (environment, router) = makeRouter([client.source])
        let host = try ConnectionsPageHost(router.navigation)
        defer { router.stop(); host.close() }

        UIView.performWithoutAnimation { router.open(.connections(.connection(ConnectionsFixture.key))) }
        try await readTestProgress { host.texts().contains("Unnamed computer is no longer paired.") }
        #expect(environment.connections.detailState == .unpaired)
        #expect(await client.calls.isEmpty)
        #expect(await client.writes.isEmpty)
        try host.tap(label: "Back")
        #expect(router.navigation.topViewController === router.home)
        try await readTestProgress { router.navigation.transitionCoordinator == nil }
    }

    @Test func unchangedRuleIgnoresRetainedAddUntilAnEdit() async throws {
        let client = ConnectionsFixtureClient("studio")
        let key = ConnectionKey(computerID: client.id, connectionID: "connection")
        await client.respond(.connectionsOverview, .body(ConnectionsFixture.overview([
            ConnectionsFixture.row(name: "Gmail", account: "work"),
        ])))
        let model = try await ConnectionsFixture.open(client)
        let page = ConnectionPage(model: model, key: key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try ConnectionsPageHost(page)
        defer { host.close(); model.close() }
        let refresh = ConnectionLatch()
        defer { Task { await refresh.release() } }
        await client.respond(.rulesAdd, .body(ConnectionsFixture.data(["outcome": "unchanged", "rule_id": "rule"])))
        await client.enqueue(.policiesList, .body(ConnectionsFixture.policies(rules: [ConnectionsFixture.rule(target: nil)])), gate: refresh)

        let original = try await preparedAddButton(on: page, host: host)
        original.sendActions(for: .touchUpInside)
        original.sendActions(for: .touchUpInside)
        try await readTestProgress { model.pending[key]?.readbackID != nil }
        let reading = host.texts()
        #expect(reading.contains("Saving…"))
        #expect(reading.contains("Gmail · work"))
        #expect(reading.contains("On Studio"))
        #expect(host.view(label: "Close") != nil)
        #expect(host.view(label: "Cancel") == nil)
        original.sendActions(for: .touchUpInside)
        #expect(await client.writes.count == 1)

        await refresh.release()
        try await readTestProgress { model.feedback == .unchanged }
        #expect(page.presentedViewController is ConnectionRuleSheet)
        #expect(host.texts().contains("That rule is already there."))
        #expect(!(try host.control("connection-rule-submit", as: PaperButton.self)).isEnabled)
        try host.choose("Any Fonso", on: "connection-rule-who")
        #expect(!(try host.control("connection-rule-submit", as: PaperButton.self)).isEnabled)
        original.sendActions(for: .touchUpInside)
        #expect(await client.writes.count == 1)
        try #require(model.pending[key] == nil)
        try host.tap("connection-rule-allow")
        #expect(try host.control("connection-rule-submit", as: PaperButton.self).isEnabled)
    }

    @Test func closingRuleSheetDuringCheckDoesNotCancelTheRequest() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await ConnectionsFixture.open(client)
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try ConnectionsPageHost(page)
        defer { host.close(); model.close() }
        let original = try await preparedAddButton(on: page, host: host)
        let lookup = ConnectionLatch()
        defer { Task { await lookup.release() } }
        await client.respond(.rulesAdd, .lost("effect"))
        await client.enqueueLookup(.body(ConnectionsFixture.data(["outcome": "added", "rule_id": "rule"])), gate: lookup)
        await client.respond(.policiesList, .body(ConnectionsFixture.policies(rules: [ConnectionsFixture.rule(target: nil)])))

        original.sendActions(for: .touchUpInside)
        try await readTestProgress { await client.lookups == 1 }
        #expect(host.texts().contains("Checking whether the change was saved…"))
        #expect(host.view(label: "Cancel") == nil)
        try host.tap(label: "Close")
        try await readTestProgress { page.presentedViewController == nil && model.draft == nil }
        #expect(model.feedback == .checking)
        await lookup.release()
        try await readTestProgress { model.feedback == .saved }
        original.sendActions(for: .touchUpInside)
        #expect(await client.writes.count == 1)
    }

    @Test func dismissingRuleSheetIgnoresRetainedAdd() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await ConnectionsFixture.open(client)
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try ConnectionsPageHost(page)
        defer { host.close(); model.close() }
        let original = try await preparedAddButton(on: page, host: host)

        try await host.cancelAndDiscard(from: page)
        // The question goes first, and the form right after it.
        try await readTestProgress { page.presentedViewController?.isBeingDismissed != false }
        original.sendActions(for: .touchUpInside)
        #expect(model.pending[ConnectionsFixture.key] == nil)
        try await readTestProgress { page.presentedViewController == nil && model.draft == nil }
        #expect(await client.writes.isEmpty)
    }

    @Test func addRuleCanRetryAfterRefusal() async throws {
        try await verifyRuleRetry(unconfirmed: false)
    }

    @Test func addRuleCanRetryAfterCheckingUnconfirmed() async throws {
        try await verifyRuleRetry(unconfirmed: true)
    }

    private func verifyRuleRetry(unconfirmed: Bool) async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.rulesAdd, unconfirmed ? .lost(nil) : .refused("invalid_request"))
        let model = try await ConnectionsFixture.open(client)
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try ConnectionsPageHost(page)
        defer { host.close(); model.close() }
        let original = try await preparedAddButton(on: page, host: host)
        original.sendActions(for: .touchUpInside)

        let expected: ConnectionMutationFeedback = unconfirmed ? .unconfirmed : .failed(code: "invalid_request", field: nil)
        try await readTestProgress { model.feedback == expected }
        if unconfirmed {
            #expect(!(try host.control("connection-rule-submit", as: PaperButton.self)).isEnabled)
            try host.tap("connection-rule-feedback-refresh")
            try await readTestProgress { model.feedback == nil && !model.isCheckingEditOperations }
        }
        #expect(try host.control("connection-rule-submit", as: PaperButton.self).isEnabled)
        await client.respond(.rulesAdd, .body(ConnectionsFixture.data(["outcome": "declined"])))
        try host.tap("connection-rule-submit")
        try await readTestProgress { model.feedback == .declined }
        #expect(await client.writes.count == 2)
    }

    private func preparedAddButton(on page: ConnectionPage, host: ConnectionsPageHost) async throws -> PaperButton {
        try host.tap("connection-add-rule")
        try await readTestProgress { self.isPresented(page.presentedViewController) }
        try host.choose("Any Fonso", on: "connection-rule-who")
        try host.tap("connection-rule-deny")
        let button = try host.control("connection-rule-submit", as: PaperButton.self)
        try host.hit(button)
        try #require(button.isEnabled)
        return button
    }

    private func walk() async throws {
        let other = ConnectionsFixtureClient("home")
        let selected = ConnectionsFixtureClient("studio")
        try await configure(selected)
        await other.respond(.connectorsList, .body(keyList(incarnation: "home")))
        await selected.respond(.connectorsList, .body(keyList(incarnation: "studio")))
        var mail = ConnectionsFixture.row(name: "Mail", state: "disabled")
        mail["credential"] = "fixture-key"
        await other.respond(.connectionsOverview, .body(ConnectionsFixture.overview([mail])))
        await other.agents([("colliding-id", "Foreign Alfonso")])
        let (environment, router) = makeRouter([other.source, selected.source])
        let driver = ConnectionsFixture.permissionDriver(selected)
        router.usePermissionsForTesting(driver)
        let model = environment.connections
        let navigation = router.navigation
        let host = try ConnectionsPageHost(navigation)
        defer { router.stop(); host.close() }

        try host.tap(label: "Menu")
        let home = try #require(router.home)
        let drawer = try #require(drawer(in: home))
        try await selectSignIns(from: drawer, host: host)
        let signIns = try #require(navigation.topViewController as? SignInsHome)
        let list = signIns.signIns
        try await readTestProgress { list.model.projection.entries.first?.services.count == 2 }
        try await settle(navigation)
        #expect(list.model.projection.entries.count == 1)
        try await readTestProgress { host.view(label: "Shared key") != nil }
        try host.tap(label: "Shared key")
        let detail = try #require(navigation.topViewController as? UnifiedSignInsPage)
        try await readTestProgress { host.view(label: "Gmail") != nil && host.view(label: "Mail") != nil }
        try await settle(navigation)
        #expect(host.texts().contains("Studio · work · Connected"))
        #expect(host.texts().contains("Home · account · Switched off"))
        try await readTestProgress { host.view(label: "Manage on Studio") != nil && host.view(label: "Manage on Home") != nil }
        #expect(!host.texts().contains { $0.contains("PRIVATE-") })

        try host.tap(label: "Manage on Studio")
        let manager = try #require(navigation.topViewController as? SignInPage)
        try await readTestProgress { manager.model.row(manager.rowID)?.incarnation == "studio" }
        try await settle(navigation)
        #expect(manager.model.computer.key == selected.id)
        #expect(host.texts().contains("Studio access"))
        try host.tap(label: "Back")
        try await readTestProgress { host.view(label: "Gmail") != nil }
        try await settle(navigation)

        try host.tap(label: "Gmail")
        let page = try #require(navigation.topViewController as? ConnectionPage)
        try await readTestProgress {
            model.policies.value != nil && driver.page()?.checked != nil && model.roster.value != nil &&
                model.recent.hasReadPage && !model.isCheckingEditOperations
        }
        try await settle(navigation)
        #expect(model.selectedKey == .init(computerID: "studio", connectionID: "connection"))
        #expect(host.texts().contains("On Studio"))
        let menu = try host.control("connection-setting-0", as: UIButton.self)
        try host.hit(menu)
        #expect(menu.showsMenuAsPrimaryAction && menu.menu?.children.map(\.title) == ["Ask first", "Allow", "Block"])
        try host.choose("Ask first", on: "connection-setting-0")
        try await readTestProgress { model.feedback == .saved }
        let setting = try #require(await selected.writes.first)
        #expect(setting.method == FedOperation.policiesSet.rawValue)
        #expect(setting.params["connection_id"] as? String == "connection")
        #expect(setting.params["effect"] as? String == "ask_first")

        try host.tap("connection-add-rule")
        try await readTestProgress { self.isPresented(page.presentedViewController) }
        let who = try host.control("connection-rule-who", as: UIButton.self)
        #expect(who.menu?.children.map(\.title) == ["Any Fonso", "Cedar"])
        #expect(!((try host.control("connection-rule-submit", as: PaperButton.self)).isEnabled))
        try host.tap("connection-rule-deny")
        try host.choose("Any Fonso", on: "connection-rule-who")
        try host.tap("connection-rule-submit")
        try await readTestProgress {
            guard case .offered? = model.removals["rule"] else { return false }
            return page.presentedViewController == nil && model.feedback == .saved
        }
        let add = try #require(await selected.writes.last)
        #expect(add.method == FedOperation.rulesAdd.rawValue)
        #expect(add.params["connection_id"] as? String == "connection")
        #expect(add.params["holder"] as? [String: String] == ["kind": "any_local"])
        #expect(add.params["effect"] as? String == "deny" && add.params["target"] == nil)

        page.revealedRule = "rule"
        try host.tap("connection-rule-remove-0")
        try await readTestProgress {
            guard case .question? = driver.asking() else { return false }
            return self.isPresented(page.presentedViewController)
        }
        #expect(host.texts().contains("Allow this again?"))
        let held = ConnectionLatch()
        defer { Task { await held.release() } }
        await selected.holdReply(held)
        guard case let .question(question) = driver.asking() else {
            Issue.record("Expected the shared revoke question")
            return
        }
        let choice = try #require(question.choices.first)
        try host.tap(label: PermissionSays(now: .now)(choice.button).text)
        try await readTestProgress { await selected.writes.count == 3 }
        await selected.respond(.permissionsListAll, .body(try permissionInventory(pending: true)))
        await held.release()
        try await readTestProgress("the selected computer did not receive the confirmed removal") {
            model.removals["rule"] == .pending && page.presentedViewController == nil &&
                host.texts().contains("Removal pending. The refusal may still apply.")
        }
        #expect(await selected.writes.map(\.method) == [FedOperation.policiesSet.rawValue, FedOperation.rulesAdd.rawValue,
                                                        FedOperation.permissionsRevoke.rawValue])

        #expect(host.texts().contains("Send mail · 2 targets"))
        #expect(!host.texts().contains { $0.contains("PRIVATE-") || $0 == "target_denied" })
        try host.tap("connection-see-all")
        let history = try #require(navigation.topViewController as? ConnectionHistoryPage)
        let audits = await selected.calls.filter { $0.method == FedOperation.auditList.rawValue }.count
        try await readTestProgress(describing: {
            let scene = host.window.windowScene.map { "\($0.activationState.rawValue)" } ?? "none"
            return """
                the history wasn't read: selected \(model.selectedKey.map { "\($0)" } ?? "nothing"), details \(model.detailState), \
                \(model.history.entries.count) entries, loading \(model.history.isLoading), problem \(model.history.problem.map { "\($0)" } ?? "none"), \
                current visit \(model.presentation.map(model.isCurrentVisit) ?? false), accepted \(model.presentation.map(model.accepts) ?? false), \
                open \(model.showsHistory), the page's visit current \(model.isCurrentVisit(history.presentation)), \
                \(audits) audit reads before, scene \(scene), on top \(navigation.topViewController === history), \
                on screen \(history.viewIfLoaded?.window != nil), page's parent \(page.parent != nil)
                """
        }) { model.history.entries.count == 50 }
        try await settle(navigation)
        #expect(!host.texts().contains { $0.contains("PRIVATE-") || $0 == "target_denied" })
        try host.tap("connection-history-0")
        #expect(navigation.topViewController is ConnectionEntryPage)
        let details = host.texts()
        #expect(details.contains("Send mail") && details.contains("person@example.test · by a rule"))
        #expect(details.contains("example.test") && details.contains("Refusal code") && details.contains("target_denied"))
        #expect(!details.contains { $0.contains("PRIVATE-") })
        try await settle(navigation)
        try host.tap(label: "Back")
        #expect(navigation.topViewController === history)
        try await settle(navigation)
        history.refresh()
        history.view.layoutIfNeeded()
        history.scroll.setContentOffset(CGPoint(x: 0, y: max(0, history.scroll.contentSize.height - history.scroll.bounds.height)), animated: false)
        try await readTestProgress { model.history.finished && model.history.entries.count == 51 }
        try host.tap("connection-history-50")
        #expect(host.texts().contains("Read mail"))
        let audit = await selected.calls.filter { $0.method == FedOperation.auditList.rawValue }
        #expect(audit.compactMap { $0.params["limit"] as? UInt64 } == [5, 50, 50])
        #expect(audit.compactMap { $0.params["cursor"] as? UInt64 } == [143])
        #expect(Set(await other.calls.map(\.method))
            == Set([FedOperation.connectionsOverview, .connectorsList, .harnessStatus].map(\.rawValue)))
        #expect(await other.writes.isEmpty)

        let pages: [UIViewController] = [history, page, detail, signIns, home]
        for previous in pages {
            try await settle(navigation)
            try host.tap(label: "Back")
            #expect(navigation.topViewController === previous)
            #expect(previous !== detail || model.selectedKey == nil)
        }
        try await settle(navigation)
        try host.tap("menu.close")
        try await readTestProgress { navigation.transitionCoordinator == nil && host.view("menu.close") == nil }
    }

    /// A page that is still sliding isn't where a tap on it would land.
    private func settle(_ navigation: UINavigationController) async throws {
        try await readTestProgress("the page is still sliding") { navigation.transitionCoordinator == nil }
    }

    private func makeRouter(_ sources: [PermissionsComputer], account: @escaping () -> String = { "signed-in" }) -> (AppEnvironment, RootRouter) {
        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true), pairingAccount: { "signed-in" })
        let router = RootRouter(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive,
            pushReport: PushRegistrationReport(), pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(),
            projectsPollSleep: nil, catalogAccountID: account, onAddComputer: {}, onUncoverHome: {}, onRevealCallHome: {},
            onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
        environment.connections.updateComputers(sources, accountID: "signed-in")
        router.startHome()
        return (environment, router)
    }

    private func drawer(in controller: UIViewController) -> MenuDrawerViewController? {
        (controller as? MenuDrawerViewController) ?? controller.children.lazy.compactMap { self.drawer(in: $0) }.first
    }

    private func selectSignIns(from drawer: MenuDrawerViewController, host: ConnectionsPageHost) async throws {
        let table = drawer.tableView
        let rows = 0..<drawer.tableView(table, numberOfRowsInSection: 0)
        let row = try #require(rows.first { index in
            let cell = drawer.tableView(table, cellForRowAt: IndexPath(row: index, section: 0))
            return (cell.contentConfiguration as? UIListContentConfiguration)?.text == "Sign-ins & keys"
        })
        let path = IndexPath(row: row, section: 0)
        table.scrollToRow(at: path, at: .middle, animated: false)
        try await readTestProgress("the Sign-ins & keys drawer row is not tappable") {
            guard let cell = table.cellForRow(at: path) else { return false }
            let point = cell.convert(CGPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: host.window)
            guard let hit = host.window.hitTest(point, with: nil) else { return false }
            return hit === cell || hit.isDescendant(of: cell)
        }
        let cell = try #require(table.cellForRow(at: path))
        #expect((cell.contentConfiguration as? UIListContentConfiguration)?.text == "Sign-ins & keys")
        UIView.performWithoutAnimation { drawer.tableView(table, didSelectRowAt: path) }
    }

    private func isPresented(_ controller: UIViewController?) -> Bool {
        controller?.viewIfLoaded?.window != nil && controller?.transitionCoordinator == nil
    }

    private func permissionInventory(pending: Bool) throws -> Data {
        var grant = ConnectionsFixture.permissionRow()
        grant["effect"] = "deny"
        grant["card_ref"] = "from-card"
        grant["scope_label"] = "To x@example.test"
        if pending { grant["revoke_pending"] = ["requested_at_ms": 1_000_100] }
        return ConnectionsFixture.permissionList([grant], version: pending ? "pending" : "standing")
    }

    private func configure(_ client: ConnectionsFixtureClient) async throws {
        var mail = ConnectionsFixture.row(name: "Gmail", account: "work")
        mail["credential"] = "fixture-key"
        mail["credential_id"] = "PRIVATE-OVERVIEW-CREDENTIAL"
        mail["url"] = "https://example.test/?token=PRIVATE-OVERVIEW-URL"
        await client.respond(.connectionsOverview, .body(ConnectionsFixture.overview([mail])))
        await client.agents([("colliding-id", "Cedar")])

        var deny = ConnectionsFixture.rule(target: "x@example.test")
        deny["card_ref"] = "from-card"
        await client.respond(.permissionsListAll, .body(try permissionInventory(pending: false)))
        var added = ConnectionsFixture.rule(target: nil)
        added["id"] = "new-rule"
        await client.enqueue(.policiesList, .body(ConnectionsFixture.policies(rules: [deny])))
        let policies = [ConnectionsFixture.policy(setting: "ask_first"), ConnectionsFixture.policy(action: "*", targets: [])]
        await client.enqueue(.policiesList, .body(ConnectionsFixture.policies(policies, rules: [deny])))
        await client.respond(.policiesList, .body(ConnectionsFixture.policies(policies, rules: [deny, added])))
        await client.respond(.rulesAdd, .body(ConnectionsFixture.data(["outcome": "added", "rule_id": "new-rule"])))
        await client.respond(.permissionsRevoke, .body(ConnectionsFixture.data(["outcome": "pending"])))

        await client.enqueue(.auditList, .body(audit((1...5), cursor: nil)))
        await client.enqueue(.auditList, .body(audit((1...50), cursor: 143)))
        await client.enqueue(.auditList, .body(audit((51...51), cursor: nil)))
    }

    private func keyList(incarnation: String) -> Data {
        ConnectionsFixture.data(["rows": [["id": "fixture-key", "incarnation": incarnation, "kind": "api_key",
            "name": "Shared key", "status": ["state": "ok"], "sync": ["items": [["item_id": "shared-item", "version": 1]]],
            "permissions": ["source-grant"], "permission_labels": [["id": "source-grant", "label": "\(incarnation.capitalized) access"]]]]])
    }

    private func audit(_ ids: ClosedRange<Int>, cursor: Int?) -> Data {
        let entries: [[String: Any]] = ids.map { id in
            ["journal_id": id, "ts": 1_800_000_000_000, "title": id == 51 ? "Read mail" : "Send mail",
             "verdict_code": "refused", "reason_code": "target_denied", "reason": "PRIVATE-RAW-REASON",
             "message": "PRIVATE-MESSAGE", "preview": "PRIVATE-PREVIEW", "holder_name": "PRIVATE-HOLDER-NAME",
             "holder": ["kind": "agent", "agent_id": "colliding-id"],
             "targets": [["kind": "email", "value": "person@example.test", "rule_id": "opaque-rule"],
                         ["kind": "web.host", "value": "example.test"]]]
        }
        return ConnectionsFixture.data(["entries": entries, "next_cursor": cursor as Any? ?? NSNull()])
    }
}
