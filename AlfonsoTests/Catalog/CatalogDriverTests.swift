import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

@MainActor struct CatalogDriverTests {
    private typealias Peer = PretendCatalog
    private typealias Rules = CatalogRules
    private let skill = Peer.skill
    private let studio = Peer.Computer()

    private func skillHands(prepare: (@Sendable (ObjectIdentifier) async -> Rules.ReadEnd)? = nil,
                            status: Rules.ReadEnd = .noAnswer) throws -> Peer {
        let reply = try Peer.recording("phone-prepare-skill")
        let listing = Peer.listing(skill)
        return try Peer(fetch: { _ in .answer(status: 200, body: listing) }, read: { ask, client in
            switch ask.operation {
            case .installed: .answer(body: Peer.emptyInstalled)
            case .reviewPrepare, .reviewGet: await prepare?(client) ?? .answer(body: reply)
            case .reviewStatus: status
            default: .noAnswer
            }
        })
    }

    private func open(_ key: Rules.PackageKey, on driver: CatalogDriver) async throws -> Rules.Tap {
        driver.appears()
        driver.opens(key)
        try await readTestProgress("The package did not offer a review") { tap(for: key, on: driver) != nil }
        let tap = try #require(tap(for: key, on: driver))
        driver.review(key, tap)
        return tap
    }

    private func tap(for key: Rules.PackageKey, on driver: CatalogDriver) -> Rules.Tap? {
        guard case let .page(page) = driver.package(key), case let .review(_, tap) = page.button else { return nil }
        return tap
    }

    private func ready(_ driver: CatalogDriver, hands: Peer) async throws -> Rules.Sheet {
        try await readTestProgress("The review did not arrive") { driver.sheet?.reviewID != nil && driver.review != nil }
        let sheet = try #require(driver.sheet)
        hands.clock.turn(by: max(0, sheet.yesReadyAt - driver.clockNow))
        return try #require(driver.sheet)
    }

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func registryAndInstalledListsAreDrawnBeforeEitherAnswersOnRestart() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let lists = KeptLists(folder: folder)
        let fixture = try CatalogFixtures.object("catalog-browse-category-v1", "browse.json")
        let publicList = try CatalogFixtures.body(fixture, key: "complete")
        let installedList = try Peer.installed(4)
        let publicKey = Rules.PackageKey(kind: "plugin", name: "@cortexkit/plugin-sample")
        let installedKey = Rules.PackageKey(kind: "flow", name: "@cortexkit/flow")
        let first = try Peer(fetch: { _ in .answer(status: 200, body: publicList) }, read: { ask, _ in
            ask.operation == .installed ? .answer(body: installedList) : .noAnswer
        })
        let driver = first.driver(computers: [Peer.place(studio)], lists: lists)
        defer { driver.stop() }
        func seesBoth(_ driver: CatalogDriver) -> Bool {
            Set(driver.list?.rows.map(\.key) ?? []).isSuperset(of: [publicKey, installedKey])
        }
        driver.appears()
        try await readTestProgress("The registry and installed lists did not arrive") { seesBoth(driver) }
        #expect(Set(await lists.found(["public", "computer-studio"]).map(\.name)) == ["public", "computer-studio"])
        driver.stop()

        let publicGate = CatalogKeyGate<Rules.FetchEnd>(), installedGate = CatalogKeyGate<Rules.ReadEnd>()
        let silent = try Peer(fetch: { _ in await publicGate.wait() }, read: { _, _ in await installedGate.wait() })
        let restart = silent.driver(computers: [Peer.place(studio)], lists: lists)
        restart.appears()
        defer {
            restart.stop()
            Task { await publicGate.finish(.noAnswer); await installedGate.finish(.noAnswer) }
        }
        try await readTestProgress("The new driver did not draw both kept lists") { restart.hasBegun && seesBoth(restart) }
    }

    @Test func oneYesSendsTheRulesBytesOnlyAfterTheRequestIsKept() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let requests = CatalogRequestStore(folder: folder)
        let answer = CatalogKeyGate<Rules.CallEnd>()
        let hands = try skillHands()
        let recorded = try #require(Peer.turns("installations").flatMap(\.calls).first)
        hands.arrange {
            $0.beforeDispatch = { call in
                let saved = await requests.found()
                #expect(saved.count == 1, "The request must be readable from disk before dispatch")
                if let key = saved.first?.key {
                    #expect(call.params == recorded.params.replacingOccurrences(of: "skill-apply", with: key))
                }
            }
            $0.callAnswer = { _ in await answer.wait() }
        }
        let driver = hands.driver(computers: [Peer.place(studio)], requests: requests)
        defer { driver.stop(); Task { await answer.finish(.notKnown) } }
        _ = try await open(skill, on: driver)
        let page = try await ready(driver, hands: hands)
        try #require(page.canSayYes)
        driver.yes(page)
        driver.yes(page)
        try await readTestProgress("The apply was not sent") { hands.did.calls.count == 1 }
        #expect(hands.did.calls.map(\.operation.wireName) == ["catalog.review_apply_checked"])
        #expect(driver.sheet?.computers.isEmpty == true)
        #expect(driver.sheet?.state.contains { CauseText().string($0).localizedCaseInsensitiveContains("installed") } == false)
        #expect(driver.underWay(skill).first?.isSaved == false)
        await answer.finish(.answer(body: try Peer.recording("phone-apply")))
        try await readTestProgress("The applied reply was not drawn") { driver.sheet?.computers.count == 1 }
        #expect(driver.underWay(skill).first?.isSaved == true)
        #expect(hands.did.calls.count == 1)
    }

    @Test func aStoreThatRefusesTheRequestLeavesAnExplanationAndSendsNothing() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("not-a-directory")
        try Data([0]).write(to: file)
        let hands = try skillHands()
        let driver = hands.driver(computers: [Peer.place(studio)], requests: CatalogRequestStore(folder: file))
        defer { driver.stop() }
        _ = try await open(skill, on: driver)
        let before = try await ready(driver, hands: hands)
        try #require(before.canSayYes)
        driver.yes(before)
        try await readTestProgress("The sheet did not explain that the request was not kept") {
            guard let page = driver.sheet, !page.isBusy, let news = page.news else { return false }
            return CauseText(steady: driver.clockNow).string(news).hasSuffix("couldn’t write it down first. Nothing has been installed.")
        }
        #expect(hands.did.calls.isEmpty && hands.did.declined.isEmpty)
    }

    @Test func reopeningAndRestartingLookUpALostReplyWithoutResendingTheRequest() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let requests = CatalogRequestStore(folder: folder)
        let answer = CatalogKeyGate<Rules.CallEnd>()
        let hands = try skillHands()
        hands.arrange { $0.callAnswer = { _ in await answer.wait() } }
        let driver = hands.driver(computers: [Peer.place(studio)], requests: requests)
        defer { driver.stop(); Task { await answer.finish(.notKnown) } }
        _ = try await open(skill, on: driver)
        let page = try await ready(driver, hands: hands)
        driver.yes(page)
        try await readTestProgress("The apply did not leave") { hands.did.calls.count == 1 }
        driver.closeReview()
        #expect(driver.sheet == nil)
        await answer.finish(.notKnown)
        try await readTestProgress("The lost request was not looked up") {
            hands.did.reads.contains { $0.ask.operation == .reviewStatus }
        }
        let pending = try #require(driver.underWay(skill).first)
        driver.review(skill, pending.tap)
        try #require(driver.sheet != nil)
        #expect(hands.did.calls.count == 1)
        let saved = try #require(requests.found().first)
        driver.stop()

        let other = try skillHands(status: .answer(body: Peer.recording("phone-status-by-review")))
        let restart = other.driver(computers: [Peer.place(studio)], requests: requests)
        defer { restart.stop() }
        restart.appears()
        try await readTestProgress("The new driver did not look up the request from disk") {
            other.did.reads.contains { $0.ask.operation == .reviewStatus }
        }
        let lookup = try #require(other.did.reads.first { $0.ask.operation == .reviewStatus })
        #expect(try Peer.object(Data(lookup.ask.params.utf8))["request_key"] as? String == saved.key)
        #expect(other.did.calls.isEmpty)
    }

    @Test func unpairingBetweenSavingAndDispatchVetoesTheApply() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let lease = RevocableLease()
        let gate = CatalogKeyGate<Void>()
        let hands = try skillHands()
        hands.arrange { $0.beforeDispatch = { _ in await gate.wait() } }
        let driver = hands.driver(computers: [Peer.place(studio, isLive: { lease.isLive })], requests: CatalogRequestStore(folder: folder))
        defer { driver.stop(); Task { await gate.finish(()) } }
        _ = try await open(skill, on: driver)
        driver.yes(try await ready(driver, hands: hands))
        try await readTestProgress("The apply did not reach the dispatch boundary") { await gate.didStart }
        lease.revoke()
        await gate.finish(())
        try await readTestProgress("The apply was not vetoed") { hands.did.declined.count == 1 }
        #expect(hands.did.calls.isEmpty)
    }

    @Test func aReplacementConnectionGetsTheReviewAndTheOldAnswerCannotReplaceIt() async throws {
        let held = CatalogKeyGate<Rules.ReadEnd>()
        let replacement = Peer.Computer(session: 2)
        let oldConnection = ObjectIdentifier(studio)
        let reply = try Peer.result("phone-prepare-skill") { $0["review_id"] = "from-the-replacement" }
        let oldReply = try Peer.recording("phone-prepare-skill")
        let hands = try skillHands(prepare: { client in
            client == oldConnection ? await held.wait() : .answer(body: reply)
        })
        let driver = hands.driver(computers: [Peer.place(studio)])
        defer { driver.stop(); Task { await held.finish(.noAnswer) } }
        _ = try await open(skill, on: driver)
        try await readTestProgress("The original read was not held") { await held.didStart }
        driver.know([Peer.place(replacement)])
        try await readTestProgress("The new session did not receive and draw the review") {
            hands.did.reads.contains { $0.ask.operation == .reviewPrepare && $0.connection == ObjectIdentifier(replacement) } &&
                driver.sheet?.reviewID == "from-the-replacement"
        }
        let drawn = driver.review, version = driver.sheet?.version
        await held.finish(.answer(body: oldReply))
        try await readTestProgress("The original read did not return after replacement") {
            hands.did.returnedReads.contains { $0.ask.operation == .reviewPrepare && $0.connection == oldConnection }
        }
        await withCheckedContinuation { wait in DispatchQueue.main.async { wait.resume() } }
        #expect(driver.review == drawn && driver.sheet?.version == version)
        #expect(driver.sheet?.reviewID == "from-the-replacement")
    }

    @Test func aCatalogChangeOnTheSameConnectionMakesAReviewAvailableWithoutDialingAgain() async throws {
        let hands = try skillHands()
        let peer = Peer.Computer(reviews: false)
        let driver = hands.driver(computers: [Peer.place(peer)])
        defer { driver.stop() }
        driver.appears()
        driver.opens(skill)
        try await readTestProgress("The package and its installed list did not arrive") {
            driver.list?.rows.contains { $0.key == skill } == true && hands.did.returnedReads.contains { $0.ask.operation == .installed }
        }
        #expect(tap(for: skill, on: driver) == nil)
        let reaches = await peer.reaches
        await peer.connect(1, reviews: true)
        try await readTestProgress("The updated offers did not reach the package") { tap(for: skill, on: driver) != nil }
        driver.review(skill, try #require(tap(for: skill, on: driver)))
        _ = try await ready(driver, hands: hands)
        #expect(await peer.reaches == reaches)
        let prepare = try #require(hands.did.reads.first { $0.ask.operation == .reviewPrepare })
        #expect(prepare.connection == ObjectIdentifier(peer))
    }

    @Test func aSilentComputersInventoryDoesNotHoldUpTheOtherComputersReview() async throws {
        let noInventory = CatalogKeyGate<Rules.ReadEnd>()
        let first = Peer.Computer("first"), second = Peer.Computer("second")
        let firstID = ObjectIdentifier(first)
        let reply = try Peer.recording("phone-prepare-skill"), listing = Peer.listing(skill)
        let hands = try Peer(fetch: { _ in .answer(status: 200, body: listing) }, read: { ask, id in
            switch ask.operation {
            case .installed: id == firstID ? await noInventory.wait() : .answer(body: Peer.emptyInstalled)
            case .reviewPrepare: .answer(body: reply)
            default: .noAnswer
            }
        })
        let driver = hands.driver(computers: [Peer.place(first, name: "Attic"), Peer.place(second)])
        defer { driver.stop(); Task { await noInventory.finish(.noAnswer) } }
        _ = try await open(skill, on: driver)
        let page = try await ready(driver, hands: hands)
        #expect(await noInventory.didStart)
        #expect(page.computer == "second")
        #expect(hands.did.reads.first { $0.ask.operation == .reviewPrepare }?.connection == ObjectIdentifier(second))
    }

    private func tickedMail(requests: CatalogRequestStore? = nil, noScreenLock: Bool = false,
                            answer: CatalogKeyGate<ApprovalMachine.SignEnd>) async throws -> (Peer, CatalogDriver) {
        let body = try Peer.mailReview(), listing = Peer.listing(Peer.mail, title: "Mail")
        let hands = try Peer(fetch: { _ in .answer(status: 200, body: listing) }, read: { ask, _ in
            switch ask.operation {
            case .installed: .answer(body: Peer.emptyInstalled)
            case .reviewPrepare: .answer(body: body)
            case .reviewPickedGrants: if let reply = try? Peer.mailGrants(ask) { .answer(body: reply) } else { .noAnswer }
            default: .noAnswer
            }
        })
        hands.arrange {
            $0.signingHere = noScreenLock ? .not(why: .noScreenLock) : .ready(signer: .init(
                key: hands.key.publicKey.x963Representation, pairing: nil, session: nil))
            $0.signAnswer = { await answer.wait() }
        }
        let driver = hands.driver(computers: [Peer.place(studio, name: "Private Studio")], requests: requests)
        driver.know(.init(fonsos: [Peer.ada: "Private Ada"]))
        _ = try await open(Peer.mail, on: driver)
        _ = try await ready(driver, hands: hands)
        let option = try #require(driver.review?.choices.first?.options.first { $0.id == Peer.ada })
        driver.choose(option.id, in: option.list, on: true, version: option.version)
        try await readTestProgress("The rules did not schedule the question about ticks") { hands.clock.isWaitedFor(within: 1_000) }
        hands.clock.turn(by: 1_000)
        try await readTestProgress("The computer was not asked about the selected Fonso") {
            hands.did.reads.contains { $0.ask.operation == .reviewPickedGrants }
        }
        return (hands, driver)
    }

    @Test func doubleYesAsksForOneSignatureWithTheRulesBytesAndCancellationKeepsTheTicks() async throws {
        let answer = CatalogKeyGate<ApprovalMachine.SignEnd>()
        let (hands, driver) = try await tickedMail(answer: answer)
        defer { driver.stop(); Task { await answer.finish(.cancelled) } }
        try await readTestProgress("The ticked permissions did not arrive") { driver.sheet?.rows != nil }
        let rows = try #require(driver.sheet?.rows)
        driver.rowsWereRead(rows.id)
        let page = try await ready(driver, hands: hands)
        try #require(page.canSayYes)
        driver.yes(page)
        driver.yes(page)
        try await readTestProgress("The phone did not ask for a signature") { await answer.didStart }
        let expected = try #require(Peer.turns("signed_installation").compactMap(\.sign).first)
        #expect(hands.did.signatures.count == 1)
        #expect(hands.did.signatures.first?.bytes == expected.bytes)
        #expect(hands.did.signatures.first?.computer == page.computer)
        #expect(hands.did.calls.isEmpty)
        await answer.finish(.cancelled)
        try await readTestProgress("The cancelled signature did not return to the review") { driver.sheet?.yes?.isVerifying == false }
        #expect(driver.sheet?.choosing.first?.chosen == [Peer.ada])
        #expect(hands.did.calls.isEmpty)
    }

    @Test func aSignatureThatReturnsAfterTheSheetClosesCannotLeaveThePhone() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let answer = CatalogKeyGate<ApprovalMachine.SignEnd>()
        let requests = CatalogRequestStore(folder: folder)
        let (hands, driver) = try await tickedMail(requests: requests, answer: answer)
        defer { driver.stop(); Task { await answer.finish(.cancelled) } }
        try await readTestProgress("The ticked permissions did not arrive") { driver.sheet?.rows != nil }
        driver.rowsWereRead(try #require(driver.sheet?.rows).id)
        driver.yes(try await ready(driver, hands: hands))
        try await readTestProgress("The signature prompt was not held") { await answer.didStart }
        let signed = try hands.key.signature(for: #require(hands.did.signatures.first?.bytes)).derRepresentation
        driver.closeReview()
        await answer.finish(.signature(bytes: signed))
        try await readTestProgress("The late signature did not return") { hands.did.returnedSignatures == 1 }
        #expect(driver.sheet == nil)
        #expect(requests.found().isEmpty)
        #expect(hands.did.calls.isEmpty)
    }

    @Test func theScreenLockExplanationReplacesYesForTickedPermissions() async throws {
        let answer = CatalogKeyGate<ApprovalMachine.SignEnd>()
        let (hands, driver) = try await tickedMail(noScreenLock: true, answer: answer)
        defer { driver.stop(); Task { await answer.finish(.cancelled) } }
        try await readTestProgress("The review did not explain the missing screen lock") {
            guard let page = driver.sheet, let why = page.yes?.whyNot else { return false }
            return CauseText().string(why).localizedCaseInsensitiveContains("set up a passcode")
        }
        let page = try #require(driver.sheet)
        #expect(!page.canSayYes)
        driver.yes(page)
        #expect(hands.did.signatures.isEmpty && hands.did.calls.isEmpty)
    }

    @Test func stoppingTheAccountDropsDrawnPagesAndPreventsADelayedDispatch() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = CatalogKeyGate<Void>()
        let hands = try skillHands()
        hands.arrange { $0.beforeDispatch = { _ in await gate.wait() } }
        let driver = hands.driver(computers: [Peer.place(studio)], requests: CatalogRequestStore(folder: folder))
        defer { driver.stop(); Task { await gate.finish(()) } }
        _ = try await open(skill, on: driver)
        let page = try await ready(driver, hands: hands)
        try #require(driver.list?.rows.contains { $0.key == skill } == true && driver.review != nil)
        driver.yes(page)
        try await readTestProgress("The apply did not reach the dispatch boundary") { await gate.didStart }
        driver.stop()
        await gate.finish(())
        try await readTestProgress("The old dispatch did not finish") {
            !hands.did.declined.isEmpty || !hands.did.calls.isEmpty
        }
        driver.yes(page)
        #expect(driver.list == nil)
        #expect(driver.review == nil)
        #expect(driver.sheet == nil && driver.package(skill) == nil)
        #expect(hands.did.calls.isEmpty)
    }

    @Test func anUnreadableListIsNotedWithoutAnyOfItsBody() async throws {
        let privateBody = "private-unreadable-catalog-answer", listing = Peer.listing(skill)
        let hands = try Peer(fetch: { _ in .answer(status: 200, body: listing) }, read: { ask, _ in
            ask.operation == .installed ? .answer(body: Data(privateBody.utf8)) : .noAnswer
        })
        let driver = hands.driver(computers: [Peer.place(studio)])
        defer { driver.stop() }
        driver.appears()
        try await readTestProgress("The unreadable list was not noted") { !hands.did.notes.isEmpty }
        let note = try #require(hands.did.notes.first)
        #expect(note.code == .unexpected)
        #expect(!note.part.isEmpty && !note.part.contains(privateBody))
        #expect(driver.review == nil && hands.did.calls.isEmpty)
    }

    /// The rules forget everything about a computer that goes, so one that has no connection yet must not look like that.
    @Test func aComputerWithoutAConnectionKeepsItsRequestAndIsAskedOnceItHasOne() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let requests = CatalogRequestStore(folder: folder)
        let hands = try skillHands()
        let driver = hands.driver(computers: [Peer.place(studio)], requests: requests)
        _ = try await open(skill, on: driver)
        driver.yes(try await ready(driver, hands: hands))
        try await readTestProgress("The apply did not leave") { hands.did.calls.count == 1 }
        driver.stop()
        #expect(requests.found().count == 1)

        let other = try skillHands(status: .answer(body: Peer.recording("phone-status-by-review")))
        let waiting = CatalogDriver.Computer(id: "studio", name: "Studio", machine: Peer.machine, client: nil, isLive: { false })
        let restart = other.driver(computers: [waiting], requests: requests)
        defer { restart.stop() }
        #expect(requests.found().count == 1 && other.did.reads.isEmpty)
        let connected = Peer.Computer(session: 2)
        restart.know([Peer.place(connected)])
        // Nobody has opened the Catalog. The installation alone is reason enough.
        try await readTestProgress("The computer was not called") { await connected.reaches > 0 }
        try await readTestProgress("The computer was not asked what became of it") {
            other.did.reads.contains { $0.ask.operation == .reviewStatus }
        }
        #expect(other.did.calls.isEmpty)
    }

    @Test func aLostConnectionIsMadeAgainWhileTheCatalogIsOpen() async throws {
        let driver = try skillHands().driver(computers: [Peer.place(studio)])
        defer { driver.stop() }
        driver.appears()
        try await readTestProgress("The computer was not called") { await studio.reaches == 1 }
        // The first connection has to be known before it can be lost.
        try await readTestProgress("The installed list was not read") { driver.list?.notes.contains(where: \.isChecking) == false }
        await studio.connect(nil)
        try await readTestProgress("The computer was not called again") { await studio.reaches == 2 }
        driver.leaves()
        await studio.connect(3)
        await studio.connect(nil)
        await withCheckedContinuation { wait in DispatchQueue.main.async { wait.resume() } }
        #expect(await studio.reaches == 2)
    }

    @Test func oneBrokenFileHidesNoOtherRequestAndASignatureStandsWithItsRequest() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let requests = CatalogRequestStore(folder: folder)
        let records = try ["first", "second"].map {
            try JSONDecoder().decode(Rules.Record.self, from: Data(#"{"key":"\#($0)","record":"r-\#($0)","sealed":"s-\#($0)"}"#.utf8))
        }
        for record in records { #expect(requests.write(record)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
        try Data("broken".utf8).write(to: folder.appendingPathComponent("broken.request"))
        #expect(requests.found().map(\.key) == ["first", "second"])
        #expect(requests.signed("first") == Data("s-first".utf8))
        requests.delete("first")
        #expect(requests.found().map(\.key) == ["second"] && requests.signed("first") == nil)
    }

    @Test func anotherAccountFindsNothingAndLeavesNothingOfTheLastOne() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let all = CatalogRequestStore(folder: folder)
        let record = try JSONDecoder().decode(Rules.Record.self, from: Data(#"{"key":"one","record":"r","sealed":null}"#.utf8))
        #expect(all.of(account: "first").write(record))
        // The account's id can be missing for a moment while the app signs in again.
        #expect(!all.of(account: "").holdsAny)
        #expect(all.of(account: "first").holdsAny)
        #expect(!all.of(account: "second").holdsAny)
        #expect(!all.of(account: "first").holdsAny)
    }
}
