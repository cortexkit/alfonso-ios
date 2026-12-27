import Foundation
import SubcFed
import Testing
import UserNotifications
@testable import Alfonso

/// Approval cards from several paired computers. Each computer numbers its
/// cards from 1, so a card is known by its computer and its id: both
/// computers' `el_1` are listed, and each is answered on its own computer.
@Suite @MainActor struct ElicitationSeveralComputersTests {
    @Test func mismatchedReplyIsUnreadableAndNotStoredOnEitherRoute() async throws {
        let requested = "el_requested"
        let wrong = "el_other"
        let computer = "paired-computer"
        for (key, verifiedID) in [(requested, nil), (ElicitationRecord.key(requested, computer: 0), nil), (requested, computer)] {
            let client = CardComputer(cards: [requested], computerID: computer, returnedID: wrong)
            let store = ElicitationStore(clients: [client])
            switch await store.openRecord(id: key, verifiedComputerID: verifiedID) {
            case .unreachable(computer: 0): break
            default: Issue.record("A differently named card must be unreadable")
            }
            #expect(store.record(id: key, verifiedComputerID: verifiedID) == nil)
            #expect(store.record(id: wrong) == nil)
            await client.returnRequestedID()
            let loaded = try #require(await store.loadRecord(id: key, verifiedComputerID: verifiedID))
            #expect(loaded.elicitationID == requested)
            #expect(await client.gets == [requested, requested])
        }
    }

    @Test func cardSampleTapsLoadOnlyTheCardOnTheSealedMachine() async throws {
        let harness = AuthenticatedPushHarness()
        for (sample, expectedID) in [("card-consent-delivery", "el_consent"), ("card-secret-use-delivery", "el_secret")] {
            let plaintext = try PushPlaintextVectorCorpus.bytes("\(sample).jcs")
            #expect(PushPayloadReader.machineID(inPlaintext: plaintext) == "machine-from-hello")
            let content = UNMutableNotificationContent()
            content.userInfo = [PushPayloadKeys.sealedBlob: try harness.seal(plaintext).base64EncodedString()]
            // iOS names the alert by its APNs collapse id, which the computer sets
            // to the card's sealed per-computer notification id.
            let requestID = try #require(PushPlaintextVectorCorpus.notificationID(in: plaintext))
            var delivered: UNNotificationContent?
            harness.service().didReceive(
                UNNotificationRequest(identifier: requestID, content: content, trigger: nil)
            ) { delivered = $0 }
            let opened = try #require(delivered)
            guard case let .elicitation(id) = NotificationTapClaim(userInfo: opened.userInfo) else {
                Issue.record("the card sample did not claim an elicitation tap")
                return
            }
            #expect(id == expectedID)
            let computer = try #require(PushOrigin.computer(
                verifiedComputerID: opened.userInfo[PushPayloadKeys.verifiedComputer] as? String,
                computerIDs: ["another-computer", harness.computerID]))
            #expect(computer == 1)
            let other = CardComputer(cards: [], unlisted: [id])
            let sender = CardComputer(cards: [], unlisted: [id], computerID: harness.computerID)
            let store = ElicitationStore(clients: [other, sender])
            let record = await store.loadRecord(id: id, verifiedComputerID: harness.computerID)
            #expect(record?.elicitationID == expectedID)
            #expect(record?.computer == 1)
            #expect(await sender.gets == [expectedID])
            #expect(await other.gets.isEmpty)
        }
    }

    /// The same card id on two computers names two cards, and both are listed,
    /// each under a key that names its computer.
    @Test func cardsWithOneIdOnTwoComputersAreBothListed() async {
        let studio = CardComputer(cards: ["el_1"])
        let vm = CardComputer(cards: ["el_1", "el_2"])
        let store = ElicitationStore(clients: [studio, vm])
        await store.refresh()
        #expect(store.pending.map(\.elicitationID) == ["el_1", "el_1", "el_2"])
        #expect(store.pending.map(\.computer) == [0, 1, 1])
        #expect(store.pending.map(\.id) == [
            ElicitationRecord.key("el_1", computer: 0),
            ElicitationRecord.key("el_1", computer: 1),
            ElicitationRecord.key("el_2", computer: 1),
        ])
        #expect(Set(store.pending.map(\.id)).count == 3, "two computers' cards share a key")
    }

    /// A card is answered on the computer that listed it, by its own id, and the
    /// other computer's card with that id stays pending.
    @Test func aCardIsAnsweredOnItsOwnComputer() async throws {
        let studio = CardComputer(cards: ["el_1"])
        let vm = CardComputer(cards: ["el_1"])
        let store = ElicitationStore(clients: [studio, vm], now: { Date(timeIntervalSince1970: 1_700_000_001) })
        await store.refresh()

        let card = try #require(store.pending.first { $0.computer == 1 })
        let decline = try #require(card.options.first { $0.effect.isDecline })
        let approval = OpenApprovalForTest(card, in: store)
        defer { approval.close() }
        approval.tap(decline.id, on: try await approval.ready())
        try #require(await WatchTestSupport.eventually { store.pending.map(\.computer) == [0] })
        #expect(await vm.answered == ["el_1"])
        #expect(await studio.answered.isEmpty)
        #expect(store.pending.map(\.computer) == [0])
    }

    /// A computer that can't be read keeps its last cards listed.
    @Test func aComputerThatCantBeReadKeepsItsLastCards() async {
        let studio = CardComputer(cards: ["el_1"])
        let vm = CardComputer(cards: ["el_7"])
        let store = ElicitationStore(clients: [studio, vm])
        await store.refresh()

        await vm.stopAnswering()
        await store.refresh()
        #expect(store.pending.map(\.elicitationID) == ["el_1", "el_7"])
    }

    /// A notification names only a card's id. When exactly one computer has a
    /// pending card with that id, the card is read from that computer, and the
    /// id the notification named finds it from then on.
    @Test func aNotificationOpensThePendingCardWithItsId() async {
        let studio = CardComputer(cards: ["el_1"])
        let vm = CardComputer(cards: ["el_2"])
        let store = ElicitationStore(clients: [studio, vm])
        await store.refresh()

        let record = await store.loadRecord(id: "el_2")
        #expect(record?.computer == 1)
        #expect(await vm.gets == ["el_2"])
        #expect(await studio.gets.isEmpty)
        #expect(store.record(id: "el_2")?.computer == 1)
    }

    /// A card no list has shown yet, as from a notification on a cold launch,
    /// is looked for on every computer.
    @Test func anUnlistedCardIsLookedForOnEveryComputer() async {
        let studio = CardComputer(cards: [])
        let vm = CardComputer(cards: [], unlisted: ["el_9"])
        let store = ElicitationStore(clients: [studio, vm])

        let record = await store.loadRecord(id: "el_9")
        #expect(record?.computer == 1)
        #expect(await studio.gets == ["el_9"])
        #expect(store.record(id: "el_9")?.elicitationID == "el_9")
    }

    /// A card id two computers both use, as a notification names it, opens the
    /// newer card while both are pending, and the pending one once the other
    /// has settled.
    @Test func aSharedCardIdOpensTheNewestPendingCard() async throws {
        let studio = CardComputer(cards: ["el_1"], createdAtMs: 1_000)
        let vm = CardComputer(cards: ["el_1"], createdAtMs: 2_000)
        let store = ElicitationStore(clients: [studio, vm], now: { Date(timeIntervalSince1970: 3) })
        await store.refresh()
        #expect(store.record(id: "el_1")?.computer == 1)

        let newer = try #require(store.pending.first { $0.computer == 1 })
        let decline = try #require(newer.options.first { $0.effect.isDecline })
        let approval = OpenApprovalForTest(newer, in: store)
        defer { approval.close() }
        approval.tap(decline.id, on: try await approval.ready())
        try #require(await WatchTestSupport.eventually { store.record(id: "el_1")?.computer == 0 })
        #expect(store.record(id: "el_1")?.computer == 0)
    }

    /// A tapped notification names the computer that sent it, so a card id
    /// two computers both hold opens that computer's card, not the newest.
    @Test func aNotifiedCardIdOpensTheCardOfTheComputerThatSentIt() async {
        let studio = CardComputer(cards: ["el_1"], createdAtMs: 2_000)
        let vm = CardComputer(cards: ["el_1"], createdAtMs: 1_000, computerID: "computer-b")
        let store = ElicitationStore(clients: [studio, vm])
        await store.refresh()
        #expect(store.record(id: "el_1")?.computer == 0, "setup: the newer card wins without a notification")

        #expect(store.record(id: "el_1", verifiedComputerID: "computer-b")?.computer == 1)
        #expect(await store.loadRecord(id: "el_1", verifiedComputerID: "computer-b")?.computer == 1)
        let local = ElicitationRecord.key("el_1", computer: 0)
        #expect(await store.loadRecord(id: local, verifiedComputerID: "computer-b") == nil)
        #expect(await vm.gets == ["el_1"])
        #expect(await studio.gets.isEmpty)
    }

    /// Another computer's card with the notified id is a different card: the
    /// store doesn't open it, and reads the notifying computer instead.
    @Test func aNotifiedCardIdDoesntOpenAnotherComputersCardWithThatId() async {
        let studio = CardComputer(cards: ["el_1"])
        let vm = CardComputer(cards: [], unlisted: ["el_1"], computerID: "computer-b")
        let store = ElicitationStore(clients: [studio, vm])
        await store.refresh()

        #expect(store.record(id: "el_1", verifiedComputerID: "computer-b") == nil,
                "another computer's card was taken for the notified one")
        let record = await store.loadRecord(id: "el_1", verifiedComputerID: "computer-b")
        #expect(record?.computer == 1)
        #expect(await vm.gets == ["el_1"])
        #expect(await studio.gets.isEmpty)
    }

    @Test func aVerifiedCardLookupNeverMatchesAnotherComputersLiteralLocalKey() async {
        let alias = ElicitationRecord.key("el_1", computer: 1)
        let a = CardComputer(cards: [alias], computerID: "computer-a")
        let b = CardComputer(cards: [], unlisted: ["el_1"], computerID: "computer-b")
        let store = ElicitationStore(clients: [a, b])
        await store.refresh()
        #expect(store.record(id: "el_1", verifiedComputerID: "computer-b") == nil)
        #expect(await store.loadRecord(id: "el_1", verifiedComputerID: "computer-b")?.computer == 1)
        #expect(await a.gets.isEmpty)
        #expect(await b.gets == ["el_1"])
    }

    /// A card no list has shown yet is read from the computer that sent its
    /// notification first.
    @Test func anUnlistedNotifiedCardIsReadFromTheComputerThatSentIt() async {
        let studio = CardComputer(cards: [], unlisted: ["el_9"])
        let vm = CardComputer(cards: [], unlisted: ["el_9"], computerID: "computer-b")
        let store = ElicitationStore(clients: [studio, vm])

        let record = await store.loadRecord(id: "el_9", verifiedComputerID: "computer-b")
        #expect(record?.computer == 1)
        #expect(await vm.gets == ["el_9"])
        #expect(await studio.gets.isEmpty)
    }

    /// A card the notifying computer no longer has is unavailable: another
    /// computer's card with that id is a different card, so it isn't asked.
    @Test func aNotifiedCardTheSenderNoLongerHasIsUnavailable() async {
        let studio = CardComputer(cards: [], unlisted: ["el_9"])
        let vm = CardComputer(cards: [], computerID: "computer-b")
        let store = ElicitationStore(clients: [studio, vm])

        let record = await store.loadRecord(id: "el_9", verifiedComputerID: "computer-b")
        #expect(record == nil, "another computer's card was opened for the notified one")
        #expect(await vm.gets == ["el_9"])
        #expect(await studio.gets.isEmpty)
    }

    /// Opening a notified card tells its computer being offline apart from
    /// the card being gone, and names the computer that sent the
    /// notification. The page used to call the card answered, withdrawn or
    /// expired while its computer was only offline.
    @Test func openingANotifiedCardTellsAnOfflineComputerFromAGoneCard() async {
        let studio = CardComputer(cards: [])
        let vm = CardComputer(cards: [], computerID: "computer-b")
        let store = ElicitationStore(clients: [studio, vm])

        await vm.stopAnswering()
        guard case .unreachable(computer: 1) = await store.openRecord(id: "el_9", verifiedComputerID: "computer-b") else {
            Issue.record("an offline computer's card wasn't reported as unreachable on that computer")
            return
        }
        await vm.startAnswering()
        guard case .gone(computer: 1) = await store.openRecord(id: "el_9", verifiedComputerID: "computer-b") else {
            Issue.record("a card its computer doesn't have wasn't reported gone from that computer")
            return
        }
    }

    /// A key names its computer, so a card the store no longer holds is read
    /// from that computer only.
    @Test func aKeyIsReadFromTheComputerItNames() async {
        let studio = CardComputer(cards: ["el_4"])
        let vm = CardComputer(cards: ["el_4"])
        let store = ElicitationStore(clients: [studio, vm])

        let key = ElicitationRecord.key("el_4", computer: 1)
        #expect(ElicitationRecord.split(key: key)?.computer == 1)
        #expect(ElicitationRecord.split(key: "el_4") == nil)
        let record = await store.loadRecord(id: key)
        #expect(record?.id == key)
        #expect(await vm.gets == ["el_4"])
        #expect(await studio.gets.isEmpty)
    }

    /// The card screen reads by the key of the card it first loaded, so a
    /// screen opened by a shared card id doesn't switch cards when one settles.
    /// The screen's re-read loop runs only in a live view, so this test checks
    /// the screen's source text instead. It first runs the check on two
    /// samples: one that re-reads by the loaded key, which must pass, and one
    /// that re-reads by the opening id, which must fail.
    @Test func theCardScreenKeepsTheCardItOpened() throws {
        func keepsItsCard(_ source: String) -> Bool {
            let text = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return text.contains("let key = self?.cardKey")
                && text.contains("store.openRecord(id: key, verifiedComputerID: verifiedComputerID)")
                && text.contains("case let .found(record): loadedKey = record.id")
                && text.contains("store.record(id: cardKey, verifiedComputerID: verifiedComputerID)")
        }
        #expect(keepsItsCard("""
             let key = self?.cardKey
             let read = await store.openRecord(id: key, verifiedComputerID: verifiedComputerID)
             case let .found(record): loadedKey = record.id
             let record = store.record(id: cardKey, verifiedComputerID: verifiedComputerID)
            """))
        #expect(!keepsItsCard("""
            if let record = store.record(id: elicitationID) {
            switch await store.openRecord(id: elicitationID) {
            """))
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                 .appendingPathComponent("Alfonso/Elicitations/ElicitationScreen.swift"),
            encoding: .utf8)
        #expect(keepsItsCard(source), "the card screen re-reads by the id it was opened with")
    }

    /// The lock-screen reconcile compares the ids notifications carry, which
    /// are the computers' card ids, not the phone's keys. Comparing keys would
    /// clear the notification of a second computer's card that is still
    /// pending. The reconcile acts only on the live notification centre, so
    /// this test checks the fleet model's source text instead. It first runs
    /// the check on two samples: one comparing card ids, which must pass, and
    /// one comparing keys, which must fail.
    @Test func theNotificationReconcileComparesCardIDs() throws {
        func comparesCardIDs(_ source: String) -> Bool {
            source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .contains(".known(Set(elicitations.pending.map(\\.elicitationID)))")
        }
        #expect(comparesCardIDs("? .known(Set(elicitations.pending.map(\\.elicitationID))) : .unavailable"))
        #expect(!comparesCardIDs("? .known(Set(elicitations.pending.map(\\.id))) : .unavailable"))
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Projects/ProjectsViewModel.swift"),
            encoding: .utf8)
        #expect(comparesCardIDs(source), "the reconcile compares the phone's card keys")
    }
}

/// One paired computer's consent module as the card store sees it: its
/// pending cards, further cards only `consent.get` finds, and every read and
/// answer it receives. Replies pass through `FedManagementClient.decodeReply`,
/// as live replies do. Only the consent module's operations are offered, as on
/// a computer whose prefrontal service no longer serves cards.
private actor CardComputer: ManagementClient {
    nonisolated let computerID: String?
    private var cards: [String]
    private let unlisted: Set<String>
    /// The creation time, in milliseconds since 1970, of every card this
    /// computer serves, so a test can make one computer's cards newer.
    private let createdAtMs: Int64
    private var answering = true
    private var returnedID: String?
    private(set) var answered: [String] = []
    private(set) var gets: [String] = []

    init(cards: [String], unlisted: Set<String> = [], createdAtMs: Int64 = 1_700_000_000_000, computerID: String? = nil,
         returnedID: String? = nil) {
        self.computerID = computerID
        self.cards = cards
        self.unlisted = unlisted
        self.createdAtMs = createdAtMs
        self.returnedID = returnedID
    }

    private func card(_ id: String, state: String? = ElicitationWireKeys.statePending,
                      answeredChoice: String? = nil) -> [String: Any] {
        var record = ConsentFixture.record(id: id, state: state, answeredChoice: answeredChoice)
        record[ElicitationWireKeys.createdAtMs] = createdAtMs
        return record
    }

    func stopAnswering() { answering = false }
    func startAnswering() { answering = true }
    func returnRequestedID() { returnedID = nil }

    func isOperationAvailable(_ method: String) async -> Bool {
        method.hasPrefix("consent.")
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard answering else { throw URLError(.networkConnectionLost) }
        typealias K = ElicitationWireKeys
        let id = params[K.paramElicitationID] as? String ?? ""
        let result: Any
        switch method {
        case FedOperation.consentListPending.rawValue:
            result = [K.listRows: cards.map { card($0) }, "revision": "r\(cards.count)"]
        case FedOperation.consentGet.rawValue:
            gets.append(id)
            guard cards.contains(id) || unlisted.contains(id) else {
                throw FedFailure.moduleError(code: "elicitation_not_found", message: "no such card")
            }
            result = card(returnedID ?? id)
        case FedOperation.consentAnswer.rawValue:
            answered.append(id)
            cards.removeAll { $0 == id }
            result = [
                K.replyOK: true, K.replyAlreadyAnswered: false,
                K.replyRecord: card(id, state: K.stateAnswered, answeredChoice: params[K.paramChoiceID] as? String),
            ]
        default:
            throw FedFailure.moduleError(code: "unexpected", message: method)
        }
        return try FedManagementClient.decodeReply(body: ConsentFixture.data(["result": result]), method: method)
    }
}
