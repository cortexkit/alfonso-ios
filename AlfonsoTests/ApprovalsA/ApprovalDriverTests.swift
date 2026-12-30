import CryptoKit
import Foundation
import SignedKit
import Synchronization
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What the driver does around the shared rules: it carries out each thing once, in order, and an answer never leaves twice or too late. What a
/// request means is tested in `alfonso-rules`.
@MainActor
struct ApprovalDriverTests {
    private typealias Rules = ApprovalMachine

    /// A phone and a computer that answer when the test says so. Its clock stands still until the test moves it.
    private final class Hands: ApprovalHands {
        struct State {
            var steady: Int64 = 1_000
            var reads = 0, checks = 0, answers = 0, sent: [String] = [], held = 0, openChecks = 0, followed = 0, ended = 0
            var sleepers: [UUID: (until: Int64, CheckedContinuation<Void, Never>)] = [:]
            var answerGates: [CheckedContinuation<Rules.Answered, Never>] = []
            var checkGates: [UUID: CheckedContinuation<Rules.Checked, Never>] = [:]
            var failures: [Rules.Failure] = []
            var seals = 0
            var signing: AsyncStream<Rules.Signing>.Continuation?, about: Rules.SignsFor?
            var lockedAt: Int64?, isReadable = true
            /// The yes to recovery keys, as they stand on the disk, and what the disk does. `wasKept` says what stood there when an answer left.
            var log: [Rules.TransferAttempt] = [], logIsReadable = true, logTakesMore = true, logLetsGo = true, wasKept: [Bool] = []
            var key: P256.Signing.PrivateKey?
        }

        private struct DiskFailure: Error {}

        func unsettledRecoveryKeys() throws -> [Rules.TransferAttempt] {
            try state.withLock { if $0.logIsReadable { $0.log } else { throw DiskFailure() } }
        }
        func keep(_ entry: Rules.TransferAttempt) throws {
            try state.withLock { if $0.logTakesMore { $0.log.append(entry) } else { throw DiskFailure() } }
        }
        func forget(_ entry: Rules.TransferAttempt) throws {
            try state.withLock { state in if state.logLetsGo { state.log.removeAll { $0 == entry } } else { throw DiskFailure() } }
        }

        let state = Synchronization.Mutex(State())
        /// What the computer has for the request at the moment.
        let card: Synchronization.Mutex<Data>
        /// False while the computer can't be reached, so an answer waits for the connection.
        let isConnected = Synchronization.Mutex(true)
        let sealed = Synchronization.Mutex<Rules.Sealed?>(nil)

        private let created: Int64

        init(card: Data, created: Int64) {
            self.card = Synchronization.Mutex(card)
            self.created = created
        }

        func now() -> Rules.Now {
            let steady = state.withLock { $0.steady }
            return .init(steady: steady, real: created + steady)
        }

        func advance(_ milliseconds: Int64) {
            let awake = state.withLock { state in
                state.steady += milliseconds
                let due = state.sleepers.filter { $0.value.until <= state.steady }
                for id in due.keys { state.sleepers[id] = nil }
                return due.values.map(\.1)
            }
            awake.forEach { $0.resume() }
        }

        func sleep(_ duration: Duration) async throws {
            let id = UUID(), wait = Int64(duration / .milliseconds(1))
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let isOver = state.withLock { state in
                        if Task.isCancelled { return true }
                        state.sleepers[id] = (state.steady + wait, continuation)
                        return false
                    }
                    if isOver { continuation.resume() }
                }
            } onCancel: {
                state.withLock { $0.sleepers.removeValue(forKey: id)?.1 }?.resume()
            }
        }

        private var age: Rules.Age { .init(asked: state.withLock { $0.steady }, clockAhead: 0) }

        func read(_ call: Rules.Call) async -> Rules.Reading {
            let isReadable = state.withLock { state in
                state.reads += 1
                return state.isReadable
            }
            return isReadable ? .answered(body: card.withLock { $0 }, age: age) : .failed
        }

        func openText(_ call: Rules.Call) async -> Rules.TextEnd { .failed }

        func answer(_ call: Rules.Call, mayLeave: @escaping @Sendable () -> Bool) async -> Rules.Answered {
            state.withLock { $0.answers += 1 }
            while !isConnected.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(1)) }
            guard mayLeave() else { return .notSent }
            state.withLock {
                $0.sent.append(call.params)
                $0.wasKept.append(!$0.log.isEmpty)
            }
            return await withCheckedContinuation { gate in state.withLock { $0.answerGates.append(gate) } }
        }

        func check(saying words: ApprovalWords.Prompt) async -> (checked: Rules.Checked, at: Int64) {
            let id = UUID()
            state.withLock { ($0.checks, $0.openChecks) = ($0.checks + 1, $0.openChecks + 1) }
            let said = await withTaskCancellationHandler {
                await withCheckedContinuation { gate in
                    let isOver = state.withLock { state in
                        if Task.isCancelled { return true }
                        state.checkGates[id] = gate
                        return false
                    }
                    if isOver { gate.resume(returning: Rules.Checked.cancelled) }
                }
            } onCancel: {
                state.withLock { $0.checkGates.removeValue(forKey: id) }?.resume(returning: .cancelled)
            }
            return state.withLock { state in
                state.openChecks -= 1
                return (said, state.steady)
            }
        }

        func say(_ checked: Rules.Checked) {
            let gates = state.withLock { state in
                defer { state.checkGates = [:] }
                return Array(state.checkGates.values)
            }
            gates.forEach { $0.resume(returning: checked) }
        }

        func endAnswer(_ end: Rules.Answered) {
            state.withLock { $0.answerGates.isEmpty ? nil : $0.answerGates.removeFirst() }?.resume(returning: end)
        }

        func sign(_ bytes: Data, saying words: ApprovalWords.Prompt, for about: Rules.SignsFor) async -> (end: Rules.SignEnd, at: Int64) {
            let signature = try? state.withLock { $0.key }?.signature(for: bytes).derRepresentation
            return (signature.map { .signature(bytes: $0) } ?? .cancelled, now().steady)
        }
        func bringToAVault(_ yes: SignedYes, handed: @escaping @Sendable (Rules.Handed) -> Void) { handed(.notSent) }
        func signByTap(_ bytes: Data, with key: Data) async -> Rules.SignEnd { .cancelled }
        func introduce(_ key: Data, statement: Data, signature: Data, to computer: String?) async -> Bool { false }
        func seal(to publicKey: Data, info: Data, maxBytes: Int) async -> Rules.Sealed? {
            state.withLock { $0.seals += 1 }
            return sealed.withLock { $0 }
        }
        func wasLocked(since moment: Int64) -> Bool { state.withLock { $0.lockedAt.map { $0 >= moment } ?? false } }
        func note(_ failure: Rules.Failure) { state.withLock { $0.failures.append(failure) } }
        func note(_ note: Rules.Note) {}

        func signing(for about: Rules.SignsFor, couldTakeATap: Bool) -> AsyncStream<Rules.Signing> {
            let (news, more) = AsyncStream<Rules.Signing>.makeStream()
            state.withLock { ($0.followed, $0.signing, $0.about) = ($0.followed + 1, more, about) }
            more.onTermination = { [weak self] _ in self?.state.withLock { $0.ended += 1 } }
            return news
        }
    }

    /// The newest page, as the screen would have it.
    private actor Screen {
        private(set) var showing: ApprovalDriver.Showing?
        func follow(_ showings: AsyncStream<ApprovalDriver.Showing>) async { for await one in showings { showing = one } }
    }

    @MainActor private final class Desk {
        let hands: Hands, driver: ApprovalDriver, screen = Screen()
        private let work: Task<Void, Never>, drawing: Task<Void, Never>

        init(card: Data, created: Int64 = 1_800_000_000_000) {
            let hands = Hands(card: card, created: created), driver = ApprovalDriver(hands: hands), screen = screen
            (self.hands, self.driver) = (hands, driver)
            work = Task { await driver.run() }
            drawing = Task { await screen.follow(driver.showings) }
        }

        deinit {
            work.cancel()
            drawing.cancel()
        }

        func open(_ id: String = "el_1", vault: String? = nil, ownDevice: String? = nil) {
            let names = Rules.Names(computer: "Studio", vaults: [], computers: .init(thisComputer: .notKnown, thisVault: vault, ownNames: [], ownFonsos: []))
            driver.tell(.appProof(computer: "studio", proof: .proven))
            driver.tell(.open(.init(computer: "studio", id: id, card: nil, names: names, ownDevice: ownDevice)))
        }

        func page(_ fits: @escaping (Rules.Page) -> Bool) async throws -> Rules.Page {
            var found: Rules.Page?
            let came = await WatchTestSupport.eventually {
                found = await self.screen.showing?.page.flatMap { fits($0) ? $0 : nil }
                return found != nil
            }
            guard came, let found else { throw NoPage() }
            return found
        }

        /// The page, once its yes can be tapped.
        func openPage() async throws -> Rules.Page {
            _ = try await page { if case .open = $0.state { true } else { false } }
            hands.advance(1_000)
            return try await page { $0.options.contains { $0.id == "allow_once" && $0.isReady } }
        }

        func tap(_ option: String, on page: Rules.Page) { driver.tell(.tap(.init(version: page.version, choices: page.choices, option: option))) }

        func eventually(_ fits: @escaping (Hands.State) -> Bool) async -> Bool {
            await WatchTestSupport.eventually { self.hands.state.withLock { fits($0) } }
        }
    }

    private struct NoPage: Error {}

    private static func card(id: String = "el_1", _ more: [String: Any] = [:]) throws -> Data {
        var card: [String: Any] = [
            "elicitationId": id, "kind": "consent", "state": "pending", "createdAtMs": 1_800_000_000_000, "expiresAtMs": 1_800_000_060_000,
            "expiresInMs": 60_000, "default": "deny", "onExpiry": "deny", "lateExecution": "execute", "materialDamage": false, "urgency": "normal",
            "title": "Open the orchard notes in Cedar Browser?", "prompt": "Let Cedar open the orchard notes page in Cedar Browser?",
            "requesterLabel": "reserved:cerebellum", "requesterName": "Browser and Computer Use", "scope": ["site": "orchard.example"],
            "facts": [["label": "Site", "value": "orchard.example"]],
            "subject": ["agentId": "agent-cedar", "headAgentId": "agent-cedar", "label": "Cedar"],
            "options": [["effect": "grant", "id": "allow_once", "label": "Allow once"], ["effect": "decline", "id": "deny", "label": "Don't allow"]],
        ]
        card.merge(more) { $1 }
        return try JSONSerialization.data(withJSONObject: card, options: [.sortedKeys])
    }

    private static func choice(in params: String) throws -> String? {
        (try JSONSerialization.jsonObject(with: Data(params.utf8)) as? [String: Any])?["choiceId"] as? String
    }

    private static func isSending(_ page: ApprovalMachine.Page) -> Bool { if case .sending = page.state { true } else { false } }

    // MARK: A recovery key

    /// The vault's recorded request to give a computer's recovery key to another one, on a phone that may sign for it.
    @MainActor private struct RecoveryKey {
        static let device = String(repeating: "1", count: 32), vault = "fed-computer:9a1b770246dc582398a10d395abc782d"
        let desk: Desk
        let key = P256.Signing.PrivateKey()

        static func recorded(_ name: String) throws -> [String: Any] {
            let file = TestFolders.fixtures.appendingPathComponent("vault-recovery-transfer-served-v1/phone-wins.json")
            let cases = try #require((JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["cases"] as? [[String: Any]])
            return try #require((cases.first { $0["case"] as? String == name }?["reply"] as? [String: Any])?["result"] as? [String: Any])
        }

        init(log: [ApprovalMachine.TransferAttempt] = []) throws {
            desk = Desk(card: try ConsentFixture.data(Self.recorded("phone-get")), created: 1_700_000_000_000)
            desk.hands.state.withLock { [key] in ($0.key, $0.log) = (key, log) }
        }

        func open() { desk.open(vault: Self.vault, ownDevice: Self.device) }

        /// Opens the request and says who signs as often as the rules ask, until the page offers its yes.
        func offered() async throws -> ApprovalMachine.Page {
            open()
            var said: AsyncStream<ApprovalMachine.Signing>.Continuation?
            let signer = ApprovalMachine.Signer(key: key.publicKey.x963Representation, pairing: Self.device, session: nil)
            try #require(await WatchTestSupport.eventually {
                let (news, about, followed) = desk.hands.state.withLock { ($0.signing, $0.about, $0.followed) }
                if let news, let about, said == nil, followed > 0 {
                    news.yield(.init(about: about, here: .ready(signer: signer), clock: 0, second: .not))
                    said = news
                }
                return await desk.screen.showing?.page?.signed?.yes != nil
            })
            desk.hands.advance(1_000)
            return try await desk.page { $0.signed?.yes != nil }
        }

        func allow(_ page: ApprovalMachine.Page) throws {
            let yes = try #require(page.signed?.yes)
            desk.driver.tell(.allow(version: page.version, length: yes.choice.id, things: yes.things))
        }

        /// The vault's recorded end, for the yes that this phone has signed.
        static func end(of entry: ApprovalMachine.TransferAttempt) throws -> (reply: Data, card: Data) {
            var reply = try recorded("phone-allow-wins")
            var card = try #require(reply["elicitation"] as? [String: Any]), transfer = try #require(card["vaultRecoveryTransfer"] as? [String: Any])
            transfer["envelope_sha256"] = entry.envelopeSha256
            (card["vaultRecoveryTransfer"], card["answeredDevice"]) = (transfer, entry.pairing)
            reply["elicitation"] = card
            return (try ConsentFixture.data(["result": reply]), try ConsentFixture.data(card))
        }
    }

    private static func isRecorded(_ page: ApprovalMachine.Page) -> Bool {
        if case let .settled(settled) = page.state, case .approvalRecorded = settled.how { true } else { false }
    }

    @Test(arguments: [true, false])
    func aYesToARecoveryKeyStandsOnTheDiskBeforeItLeavesAndUntilItsEnd(_ diskLetsGo: Bool) async throws {
        let recovery = try RecoveryKey(), desk = recovery.desk
        try recovery.allow(try await recovery.offered())
        try #require(await desk.eventually { $0.answerGates.count == 1 })
        #expect(desk.hands.state.withLock { $0.wasKept } == [true])
        let entry = try #require(desk.hands.state.withLock { $0.log }.first)
        #expect(entry.computer == "studio" && entry.id == "el_1" && entry.pairing == RecoveryKey.device)

        desk.hands.state.withLock { $0.logLetsGo = diskLetsGo }
        let end = try RecoveryKey.end(of: entry)
        desk.hands.card.withLock { $0 = end.card }
        desk.hands.endAnswer(.answered(body: end.reply, age: .init(asked: desk.hands.now().steady, clockAhead: 0)))
        _ = try await desk.page(Self.isRecorded)
        if !diskLetsGo {
            #expect(desk.hands.state.withLock { $0.log } == [entry])
            desk.hands.state.withLock { $0.logLetsGo = true }
            desk.driver.tell(.tick)
        }
        #expect(await desk.eventually { $0.log.isEmpty })
        #expect(desk.hands.state.withLock { $0.sent.count == 1 && $0.failures.isEmpty })
    }

    @Test func aRecoveryKeyThatCannotBeWrittenDownIsNotGivenAway() async throws {
        let recovery = try RecoveryKey(), desk = recovery.desk
        let page = try await recovery.offered()
        desk.hands.state.withLock { $0.logTakesMore = false }
        try recovery.allow(page)
        try #require(await desk.eventually { $0.reads >= 3 })
        await desk.driver.finishReadingForTest()
        _ = try await desk.page { !Self.isSending($0) }
        #expect(desk.hands.state.withLock { $0.answers == 0 && $0.sent.isEmpty && $0.log.isEmpty })
    }

    /// The answer was lost and the app has ended. The next start offers neither a yes nor a no, and reads what became of the first one.
    @Test func aLostYesToARecoveryKeyIsFollowedUpAfterARestart() async throws {
        let first = try RecoveryKey()
        try first.allow(try await first.offered())
        try #require(await first.desk.eventually { $0.answerGates.count == 1 })
        let entry = try #require(first.desk.hands.state.withLock { $0.log }.first)

        let later = try RecoveryKey(log: [entry]), desk = later.desk
        later.open()
        let page = try await desk.page { if case .notKnown = $0.state { true } else { false } }
        #expect(page.options.isEmpty && page.signed?.yes == nil)
        #expect(desk.hands.state.withLock { $0.log } == [entry])

        let end = try RecoveryKey.end(of: entry)
        desk.hands.card.withLock { $0 = end.card }
        desk.driver.tell(.lookAgain)
        _ = try await desk.page(Self.isRecorded)
        #expect(await desk.eventually { $0.log.isEmpty })
        #expect(desk.hands.state.withLock { $0.answers == 0 })
        first.desk.hands.endAnswer(.notKnown(card: nil))
    }

    /// No request can be answered then, also an ordinary one. It's open again as soon as the disk can be read.
    @Test func withoutTheLogOfRecoveryKeysNothingIsAnswered() async throws {
        let desk = Desk(card: try Self.card())
        desk.hands.state.withLock { $0.logIsReadable = false }
        desk.open()
        try #require(await WatchTestSupport.eventually { await desk.screen.showing?.isBroken == true })
        await desk.driver.finishReadingForTest()
        #expect(desk.hands.state.withLock { $0.reads == 0 && $0.answers == 0 })

        desk.hands.state.withLock { $0.logIsReadable = true }
        desk.driver.tell(.close)
        desk.open()
        desk.tap("allow_once", on: try await desk.openPage())
        #expect(await desk.eventually { $0.sent.count == 1 })
        desk.hands.endAnswer(.notKnown(card: nil))
    }

    // MARK: An answer

    @Test(arguments: ["same page", "new terms", "deadline"])
    func aSealedAnswerIsRepeatedAtMostOnceWithTheSameBytes(_ afterSend: String) async throws {
        let wire = try SealedTextSamples.card()
        let created = try #require((wire["createdAtMs"] as? NSNumber)?.int64Value)
        let desk = Desk(card: try ConsentFixture.data(wire), created: created)
        let request = try SealedTextSamples.object("approve-request")
        let params = try #require(request["params"] as? [String: Any])
        let input = try #require((params["inputs"] as? [[String: String]])?.first)
        let enc = try #require(input["enc"]), ciphertext = try #require(input["ciphertext"])
        desk.hands.sealed.withLock { $0 = .init(enc: enc, ciphertext: ciphertext) }
        desk.open(try #require(wire["elicitationId"] as? String))
        let fieldPage = try await desk.page { $0.what?.field != nil }
        let field = try #require(fieldPage.what?.field)
        desk.hands.advance(1_000)
        desk.driver.tell(.fieldChanged(version: field.version, bytes: 22))
        let ready = try await desk.page { $0.options.contains { $0.id == "allow_once" && $0.isReady } }
        desk.driver.tell(.send(.init(version: ready.version, choices: ready.choices, option: "allow_once")))
        try #require(await desk.eventually { $0.sent.count == 1 && $0.answerGates.count == 1 })
        let first = try #require(desk.hands.state.withLock { $0.sent.first })
        let outgoing = try #require(JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any])
        #expect(outgoing["inputs"] as? [[String: String]] == [input])

        var newTerms = wire
        if afterSend == "new terms" {
            newTerms["round"] = 1
            newTerms["prompt"] = "A different password was requested"
            let newer = try ConsentFixture.data(newTerms)
            desk.hands.card.withLock { $0 = newer }
            desk.hands.endAnswer(.notKnown(card: .init(computer: "studio", card: newer, age: .init(asked: desk.hands.now().steady, clockAhead: 0))))
        } else {
            if afterSend == "deadline" { desk.hands.advance(300_000) }
            desk.hands.endAnswer(.notKnown(card: nil))
        }
        if afterSend == "same page" {
            try #require(await desk.eventually { $0.sent.count == 2 && $0.answerGates.count == 1 })
            let sent = desk.hands.state.withLock { $0.sent }
            #expect(sent.first == sent.last)
            desk.hands.endAnswer(.notKnown(card: nil))
        }
        _ = try await desk.page { !Self.isSending($0) }
        desk.driver.tell(.close)
        try #require(await WatchTestSupport.eventually { await desk.screen.showing.map { $0.page == nil } == true })
        desk.open(try #require(wire["elicitationId"] as? String))
        _ = try await desk.page { $0.what != nil }
        let count = afterSend == "same page" ? 2 : 1
        #expect(desk.hands.state.withLock { $0.answers == count && $0.sent.count == count && $0.seals == 1 })
    }

    @Test func anAnswerLeavesOnceAndGoesOnWithoutItsPage() async throws {
        let desk = Desk(card: try Self.card())
        desk.open()
        let page = try await desk.openPage()
        desk.tap("allow_once", on: page)
        desk.tap("allow_once", on: page)
        #expect(await desk.eventually { $0.sent.count == 1 })
        #expect(try Self.choice(in: desk.hands.state.withLock { $0.sent[0] }) == "allow_once")

        desk.driver.tell(.close)
        #expect(await WatchTestSupport.eventually { await desk.screen.showing.map { $0.page == nil } == true })
        desk.open()
        _ = try await desk.page(Self.isSending)

        let allowed = try Self.card(["state": "answered", "choiceId": "allow_once", "answeredAtMs": 1_800_000_003_000])
        desk.hands.card.withLock { $0 = allowed }
        desk.hands.endAnswer(.answered(body: allowed, age: .init(asked: desk.hands.now().steady, clockAhead: 0)))
        _ = try await desk.page { if case .settled = $0.state { true } else { false } }
        #expect(desk.hands.state.withLock { $0.answers == 1 && $0.sent.count == 1 })
    }

    @Test func anAnswerThatWaitedTooLongForItsComputerNeverLeaves() async throws {
        let desk = Desk(card: try Self.card())
        desk.open()
        let page = try await desk.openPage()
        desk.hands.isConnected.withLock { $0 = false }
        desk.tap("allow_once", on: page)
        #expect(await desk.eventually { $0.answers == 1 })
        desk.hands.advance(31_000)
        desk.hands.isConnected.withLock { $0 = true }
        // It's back and can be tapped again: this time it wasn't sent for sure.
        _ = try await desk.page { if case .open = $0.state { $0.version != page.version } else { false } }
        #expect(desk.hands.state.withLock { $0.sent.isEmpty })
    }

    /// The computer takes an answer by its option alone, so one that has waited for the connection would allow the new words.
    @Test func anAnswerToWordsThatHaveChangedMeanwhileNeverLeaves() async throws {
        let desk = Desk(card: try Self.card())
        desk.open()
        let page = try await desk.openPage()
        desk.hands.isConnected.withLock { $0 = false }
        desk.tap("allow_once", on: page)
        #expect(await desk.eventually { $0.answers == 1 })
        let changed = try Self.card(["prompt": "Another question"])
        desk.hands.card.withLock { $0 = changed }
        desk.hands.advance(1_000)
        desk.driver.tell(.came(.init(computer: "studio", card: changed, age: .init(asked: desk.hands.now().steady, clockAhead: 0))))
        _ = try await desk.page { Self.isSending($0) && $0.what?.prompt?.text == "Another question" }
        desk.hands.isConnected.withLock { $0 = true }
        _ = try await desk.page { if case .open = $0.state { $0.version != page.version } else { false } }
        #expect(desk.hands.state.withLock { $0.sent.isEmpty })
    }

    @Test func aTapOnAnOlderPageDoesNothing() async throws {
        let desk = Desk(card: try Self.card())
        desk.open()
        let page = try await desk.openPage()
        desk.driver.tell(.tap(.init(version: page.version + 1_000, choices: page.choices, option: "allow_once")))
        #expect(await desk.eventually { $0.failures == [.badRequest(part: "version")] })
        // What this app has said wrongly doesn't end the request.
        desk.tap("deny", on: page)
        #expect(await desk.eventually { $0.sent.count == 1 })
        #expect(try Self.choice(in: desk.hands.state.withLock { $0.sent[0] }) == "deny")
    }

    // MARK: The person's check

    @Test func theSystemsQuestionClosesWithThePage() async throws {
        let desk = Desk(card: try Self.card(["requirePresence": true]))
        desk.open()
        desk.tap("allow_once", on: try await desk.openPage())
        #expect(await desk.eventually { $0.openChecks == 1 })
        #expect(desk.hands.state.withLock { $0.sent.isEmpty })
        desk.driver.tell(.close)
        #expect(await desk.eventually { $0.openChecks == 0 })
        #expect(desk.hands.state.withLock { $0.answers == 0 })
    }

    @Test func aCheckThatWasPassedSendsTheAnswerOnce() async throws {
        let desk = Desk(card: try Self.card(["requirePresence": true]))
        desk.open()
        desk.tap("allow_once", on: try await desk.openPage())
        #expect(await desk.eventually { $0.openChecks == 1 })
        desk.hands.say(.verified)
        #expect(await desk.eventually { $0.sent.count == 1 })
        let sent = desk.hands.state.withLock { $0.sent[0] }
        let params = try #require(try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: Any])
        #expect(params["userPresence"] as? String == "verified")
    }

    /// After a check the phone was locked, so whoever holds it now may not be the one who passed it. Without a check a tap was enough, and that
    /// stays so.
    @Test(arguments: [true, false])
    func anAnswerBehindACheckStaysWhenThePhoneWasLockedMeanwhile(isChecked: Bool) async throws {
        let desk = Desk(card: try Self.card(["requirePresence": isChecked]))
        desk.open()
        let page = try await desk.openPage()
        desk.hands.isConnected.withLock { $0 = false }
        desk.tap("allow_once", on: page)
        if isChecked {
            #expect(await desk.eventually { $0.openChecks == 1 })
            desk.hands.say(.verified)
        }
        #expect(await desk.eventually { $0.answers == 1 })
        desk.hands.advance(1_000)
        desk.hands.state.withLock { $0.lockedAt = $0.steady }
        desk.hands.isConnected.withLock { $0 = true }
        if isChecked {
            _ = try await desk.page { if case .open = $0.state { $0.version != page.version } else { false } }
            #expect(desk.hands.state.withLock { $0.sent.isEmpty })
        } else {
            #expect(await desk.eventually { $0.sent.count == 1 })
        }
    }

    /// The app didn't run between the check and its end, and the phone was locked in that time. The end still says that it was the person.
    @Test func anAnswerStaysWhenThePhoneWasLockedBeforeTheEndOfTheCheckArrived() async throws {
        let desk = Desk(card: try Self.card(["requirePresence": true]))
        desk.open()
        let page = try await desk.openPage()
        desk.tap("allow_once", on: page)
        #expect(await desk.eventually { $0.openChecks == 1 })
        desk.hands.advance(1_000)
        desk.hands.state.withLock { $0.lockedAt = $0.steady }
        desk.hands.advance(1_000)
        desk.hands.say(.verified)
        #expect(await desk.eventually { $0.answers == 1 })
        _ = try await desk.page { if case .open = $0.state { $0.version != page.version } else { false } }
        #expect(desk.hands.state.withLock { $0.sent.isEmpty })
    }

    // MARK: A fault

    /// The page of the broken request is open while the answer to another one ends. Without that end the other request would wait for it as long
    /// as the app runs.
    @Test func anAnswerEndsWhileABrokenRequestIsOpen() async throws {
        let desk = Desk(card: try Self.card()), first = desk.hands.card.withLock { $0 }, second = try Self.card(id: "el_2")
        desk.open()
        _ = try await desk.openPage()
        desk.driver.failForTest()
        #expect(await WatchTestSupport.eventually { await desk.screen.showing?.isBroken == true })

        desk.hands.card.withLock { $0 = second }
        desk.open("el_2")
        let page = try await desk.openPage()
        desk.tap("allow_once", on: page)
        #expect(await desk.eventually { $0.sent.count == 1 })
        desk.driver.tell(.close)
        desk.hands.card.withLock { $0 = first }
        desk.open()
        #expect(await WatchTestSupport.eventually { await desk.screen.showing?.isBroken == true })
        desk.hands.endAnswer(.notSent)
        await desk.driver.finishReadingForTest()
        #expect(await WatchTestSupport.eventually { await desk.screen.showing?.isBroken == true })

        desk.hands.card.withLock { $0 = second }
        desk.open("el_2")
        let again = try await desk.openPage()
        desk.tap("allow_once", on: again)
        #expect(await desk.eventually { $0.sent.count == 2 })
    }

    /// The rules that knew of the answer are gone. It doesn't leave any more, and its request offers no second one, while others open as before.
    @Test func aFaultHoldsBackAnAnswerThatStillWaits() async throws {
        let desk = Desk(card: try Self.card())
        desk.open()
        let page = try await desk.openPage()
        desk.hands.isConnected.withLock { $0 = false }
        desk.tap("allow_once", on: page)
        #expect(await desk.eventually { $0.answers == 1 })
        let first = desk.hands.card.withLock { $0 }, second = try Self.card(id: "el_2")
        desk.hands.card.withLock { $0 = second }
        desk.open("el_2")
        _ = try await desk.page { $0.id == "el_2" && !$0.options.isEmpty }
        desk.driver.failForTest()
        #expect(await WatchTestSupport.eventually { await desk.screen.showing?.isBroken == true })
        desk.hands.isConnected.withLock { $0 = true }

        let third = try Self.card(id: "el_3")
        desk.hands.card.withLock { $0 = third }
        desk.open("el_3")
        _ = try await desk.page { $0.id == "el_3" && !$0.options.isEmpty }
        desk.hands.card.withLock { $0 = first }
        desk.open()
        #expect(await WatchTestSupport.eventually { await desk.screen.showing?.isBroken == true })
        #expect(desk.hands.state.withLock { $0.sent.isEmpty })
    }

    // MARK: Who signs

    /// The first permission card in a folder of recordings.
    private static func signedCard() throws -> [String: Any] {
        func found(in value: Any) -> [String: Any]? {
            if let list = value as? [Any] { return list.lazy.compactMap(found).first }
            guard let object = value as? [String: Any] else { return nil }
            if object["kind"] as? String == "grant", object["elicitationId"] is String, object["state"] as? String == "pending" { return object }
            return object.keys.sorted().lazy.compactMap { object[$0].flatMap(found) }.first
        }
        let folder = TestFolders.fixtures.appendingPathComponent("grant-card-v2.3")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        let cards = files.sorted { $0.lastPathComponent < $1.lastPathComponent }.lazy.compactMap { file in
            (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))).flatMap(found)
        }
        return try #require(cards.first)
    }

    /// The rules forget who signs when the page is opened anew, also for the same request. Then they have to hear it once more.
    @Test func whoSignsIsSaidAgainWhenTheRulesHaveForgottenIt() async throws {
        let card = try Self.signedCard()
        let id = try #require(card["elicitationId"] as? String), created = try #require(card["createdAtMs"] as? Int64)
        let desk = Desk(card: try JSONSerialization.data(withJSONObject: card), created: created)
        desk.open(id)
        #expect(await desk.eventually { $0.followed == 1 })
        let (news, about) = desk.hands.state.withLock { ($0.signing, $0.about) }
        let before = try #require(await desk.screen.showing?.page?.version)
        news?.yield(.init(about: try #require(about), here: .not(why: .noScreenLock), clock: nil, second: .not))
        _ = try await desk.page { $0.version != before }
        #expect(desk.hands.state.withLock { $0.followed == 1 })
        desk.open(id)
        #expect(await desk.eventually { $0.followed == 2 && $0.ended == 1 })
        desk.driver.tell(.close)
        #expect(await desk.eventually { $0.ended == 2 })
        #expect(desk.hands.state.withLock { $0.followed == 2 })
    }

    // MARK: Time

    @Test func theRulesAreWokenWhenTheRequestIsOver() async throws {
        let desk = Desk(card: try Self.card())
        desk.open()
        _ = try await desk.openPage()
        let expired = try Self.card(["state": "expired", "expiresInMs": 0])
        desk.hands.card.withLock { $0 = expired }
        desk.hands.advance(70_000)
        _ = try await desk.page { switch $0.state { case .over, .settled: true; default: false } }
        #expect(desk.hands.state.withLock { $0.answers == 0 })
    }

    // MARK: One after another

    @Test func anotherRequestTakesThePlaceOfTheFirst() async throws {
        let desk = Desk(card: try Self.card())
        desk.open()
        _ = try await desk.openPage()
        let second = try Self.card(id: "el_2", ["title": "Read the harvest calendar?"])
        desk.hands.card.withLock { $0 = second }
        desk.open("el_2")
        let page = try await desk.page { $0.id == "el_2" && !$0.options.isEmpty }
        #expect(page.what?.title?.text == "Read the harvest calendar?")
        #expect(await desk.screen.showing?.isBroken == false)
    }

    private struct NoComputer: ManagementClient {
        func call(method: String, params: [String: any Sendable]) async throws -> Data { throw CancellationError() }
    }

    private static func desk(_ hands: Hands) -> ApprovalDesk {
        ApprovalDesk(computers: [.init(id: "studio", client: NoComputer(), clock: ServedClock())], hands: hands,
                     names: { .init(computers: ["studio": "Studio"]) }, now: { hands.now() }, fingerprint: { nil })
    }

    /// iOS lets the next page appear before the last one is gone, so that one no longer has the field when it closes.
    @Test func whatWasTypedGoesWithItsPageAlsoWhenTheNextOneIsThere() async throws {
        let desk = Self.desk(Hands(card: try Self.card(), created: 1_800_000_000_000))
        let first = SealedTextEntry(), second = SealedTextEntry()
        desk.show(.init(computer: "studio", id: "el_1"), card: nil, entry: first)
        first.text = "a password"
        desk.show(.init(computer: "studio", id: "el_2"), card: nil, entry: second)
        second.text = "another one"
        desk.close(first)
        #expect(first.text.isEmpty)
        #expect(second.text == "another one")
        #expect(desk.open?.id == "el_2")
    }

    /// A sheet with another request stands over the page. The page below never leaves the screen, so nothing else brings its request back.
    @Test func thePageBelowASheetGetsItsRequestBack() async throws {
        let client = ScriptedConsentClient()
        await client.setGet(try Self.card())
        let store = ElicitationStore(clients: [client])
        store.desk.isInFront = { true }
        let screen = ElicitationScreen(elicitationID: "el_1", store: store)
        screen.loadViewIfNeeded()
        screen.beginAppearanceTransition(true, animated: false)
        screen.endAppearanceTransition()
        try #require(await WatchTestSupport.eventually { store.desk.showing.page?.id == "el_1" })
        let own = try #require(store.desk.open), sheet = SealedTextEntry()
        store.desk.show(.init(computer: own.computer, id: "el_2"), card: nil, entry: sheet)
        #expect(await WatchTestSupport.eventually { store.desk.showing.opened?.id == "el_2" })
        store.desk.close(sheet)
        #expect(await WatchTestSupport.eventually { store.desk.open == own && store.desk.showing.page?.id == "el_1" })
        screen.beginAppearanceTransition(false, animated: false)
        screen.endAppearanceTransition()
        #expect(store.desk.isFree)
    }

    @Test func aRequestThatCouldNotBeReadIsReadAgainInTheForeground() async throws {
        let hands = Hands(card: try Self.card(), created: 1_800_000_000_000), desk = Self.desk(hands)
        hands.state.withLock { $0.isReadable = false }
        desk.show(.init(computer: "studio", id: "el_1"), card: nil, entry: SealedTextEntry())
        try #require(await WatchTestSupport.eventually { if case .away? = desk.showing.page?.state { true } else { false } })
        hands.state.withLock { $0.isReadable = true }
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        #expect(await WatchTestSupport.eventually { if case .open? = desk.showing.page?.state { true } else { false } })
    }

    private static func keepTheMainThreadBusy() { Thread.sleep(forTimeInterval: 0.3) }

    /// The main thread is busy while the first request's page changes, and then the person has already gone on to another one.
    @Test func aPageThatWasStillOnItsWayNeverStandsForAnotherRequest() async throws {
        let hands = Hands(card: try Self.card(), created: 1_800_000_000_000), desk = Self.desk(hands)
        let first = SealedTextEntry(), second = SealedTextEntry()
        desk.show(.init(computer: "studio", id: "el_1"), card: nil, entry: first)
        try #require(await WatchTestSupport.eventually { if case .open? = desk.showing.page?.state { true } else { false } })
        hands.advance(1_000)
        Self.keepTheMainThreadBusy()
        desk.close(first)
        hands.card.withLock { [other = try Self.card(id: "el_2")] in $0 = other }
        desk.show(.init(computer: "studio", id: "el_2"), card: nil, entry: second)
        let changes = Synchronization.Mutex(0)
        withObservationTracking { _ = desk.open } onChange: { changes.withLock { $0 += 1 } }
        #expect(await WatchTestSupport.eventually { desk.showing.page?.id == "el_2" })
        #expect(changes.withLock { $0 } == 0, "the first request came back")
    }
}
