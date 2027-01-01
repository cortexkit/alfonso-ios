import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Face ID begins by itself for a change that a page of this phone has just sent, and only for that.
@MainActor @Suite(.serialized)
struct CheckedChangeTests {
    private typealias Fixture = PresenceWireFixture

    private struct Asked {
        let service: OperatorPresenceService
        let prompt: OperatorPresencePrompt
        let watch: ScriptedWatch
        let computer: PresenceTestComputer
        let changes: CheckedChanges
    }

    private static let kind = OperatorPresenceRequest.Kind(module: "entorhinal", code: "ask_mail_assign")
    private static let change = CheckedChanges.Change(computer: Fixture.computer, session: 1, module: kind.module, codes: [kind.code, "ask_mail_move"])

    /// The recorded question, with the phrase that CortexKit adds to it. `asker` is the name that the asking part chose for itself.
    private static func question(id: String? = nil, _ kind: OperatorPresenceRequest.Kind? = kind, asker: String = Fixture.asker) throws -> Data {
        var notice = try #require(JSONSerialization.jsonObject(with: Fixture.request(id: id)) as? [String: Any])
        notice["asked_by"] = asker
        if let kind { notice["words"] = ["module": kind.module, "code": kind.code] }
        return try JSONSerialization.data(withJSONObject: notice)
    }

    private static func approvals(_ signer: any SecretApprovalSigner) -> OperatorPresenceService.Approvals {
        let registration = ConfigConsentKeyRegistry.Registration(facts: Fixture.facts, keyFingerprint: "test", session: 1)
        return .init(current: { _ in registration }, facts: { _, _ in Fixture.facts }, signer: { _ in signer }, setUp: { _ in })
    }

    /// A question comes while `change` is under way, after the ones in `before`.
    private func ask(_ change: CheckedChanges.Change?, before: [Data] = [], notice: Data? = nil, signer: any SecretApprovalSigner) async throws -> Asked {
        let computer = PresenceTestComputer(), changes = CheckedChanges()
        let service = OperatorPresenceService(approvals: Self.approvals(signer), changes: changes, toast: { _ in })
        service.setComputers([computer.computer()])
        service.setForeground(true)
        try #require(await WatchTestSupport.eventually { await computer.watches.first != nil })
        let watch = try #require(await computer.watches.first)
        for notice in before { watch.send(.notice(notice)) }
        try #require(await WatchTestSupport.eventually { service.queuedRequestIDsForTesting.count == before.count })
        if let change { _ = changes.begin(change) }
        watch.send(.notice(try notice ?? Self.question()))
        try #require(await WatchTestSupport.eventually { service.queuedRequestIDsForTesting.count == before.count + 1 && service.current?.setup == .ready })
        return Asked(service: service, prompt: try #require(service.current), watch: watch, computer: computer, changes: changes)
    }

    @Test func theCheckOfThePagesOwnChangeBeginsOnceItsSheetStands() async throws {
        let signer = try RecordingPresenceSigner()
        let asked = try await ask(Self.change, signer: signer)
        defer { asked.service.stop() }
        #expect(asked.prompt.startsByItself && asked.prompt.stage == .choosing)
        #expect(await signer.signed.isEmpty, "nobody sees yet what it's for")

        asked.service.stands(asked.prompt)
        try #require(await WatchTestSupport.eventually { asked.service.current == nil })
        #expect(await asked.computer.writes.map(\.text["request_id"]) == [Fixture.id])
        #expect(await signer.signed.count == 1)
    }

    @Test func aSheetThatStandsBeforeTheKeyIsReadyBeginsWithTheKey() async throws {
        let signer = try RecordingPresenceSigner(), key = ConnectionLatch()
        let registration = ConfigConsentKeyRegistry.Registration(facts: Fixture.facts, keyFingerprint: "test", session: 1)
        let approvals = OperatorPresenceService.Approvals(current: { _ in await key.wait(); return registration }, facts: { _, _ in Fixture.facts },
                                                          signer: { _ in signer }, setUp: { _ in })
        let computer = PresenceTestComputer(), changes = CheckedChanges()
        let service = OperatorPresenceService(approvals: approvals, changes: changes, toast: { _ in })
        defer { service.stop() }
        service.setComputers([computer.computer()])
        service.setForeground(true)
        try #require(await WatchTestSupport.eventually { await computer.watches.first != nil })
        _ = changes.begin(Self.change)
        try #require(await computer.watches.first).send(.notice(Self.question()))
        try #require(await WatchTestSupport.eventually { service.current != nil })
        service.stands(try #require(service.current))
        #expect(await signer.signed.isEmpty)
        await key.release()
        try #require(await WatchTestSupport.eventually { service.current == nil })
        #expect(await signer.signed.count == 1)
    }

    enum Other: CaseIterable { case noChange, computer, session, module, code, noPhrase }

    @Test(arguments: Other.allCases)
    func aQuestionThatIsNotAboutTheChangeWaitsForAPress(_ other: Other) async throws {
        let signer = try RecordingPresenceSigner()
        let change: CheckedChanges.Change? = switch other {
        case .noChange: nil
        case .computer: .init(computer: String(repeating: "02", count: 32), session: 1, module: Self.kind.module, codes: Self.change.codes)
        case .session: .init(computer: Fixture.computer, session: 2, module: Self.kind.module, codes: Self.change.codes)
        case .module, .code, .noPhrase: Self.change
        }
        // Any part can call itself like another one. Only the phrase says who really asks.
        let notice = switch other {
        case .module: try Self.question(.init(module: "another-module", code: Self.kind.code), asker: Self.kind.module)
        case .code: try Self.question(.init(module: Self.kind.module, code: "ask_create_project"))
        case .noPhrase: try Self.question(nil, asker: Self.kind.module)
        case .noChange, .computer, .session: try Self.question()
        }
        let asked = try await ask(change, notice: notice, signer: signer)
        defer { asked.service.stop() }
        asked.service.stands(asked.prompt)
        #expect(!asked.prompt.startsByItself && asked.prompt.stage == .choosing && asked.prompt.canAnswer)
        #expect(await signer.signed.isEmpty)
    }

    @Test func aChangeThatIsOverHasNoQuestionAnyMore() {
        let changes = CheckedChanges()
        changes.end(changes.begin(Self.change))
        #expect(!changes.take(computer: Fixture.computer, session: 1, kind: Self.kind))
        _ = changes.begin(Self.change)
        #expect(changes.take(computer: Fixture.computer, session: 1, kind: Self.kind), "the one before has its answer")
    }

    /// The computer can still be at work on a change whose answer never came, and ask about it only now.
    @Test func afterALostAnswerNoQuestionOfItsKindBeginsByItself() {
        let changes = CheckedChanges()
        changes.end(changes.begin(Self.change), isKnown: false)
        _ = changes.begin(Self.change)
        #expect(!changes.take(computer: Fixture.computer, session: 1, kind: Self.kind))
        let project = CheckedChanges.Change(computer: Fixture.computer, session: 1, module: Self.kind.module, codes: ["ask_create_project"])
        _ = changes.begin(project)
        #expect(changes.take(computer: Fixture.computer, session: 1, kind: OperatorPresenceRequest.Kind(module: Self.kind.module, code: "ask_create_project")))
    }

    /// The computer asks the phone and not its connection, and an answer is usually lost because the connection ends.
    @Test(arguments: [false, true]) func aChangeFromAnEarlierConnectionCanStillHaveTheQuestion(isOver: Bool) {
        let changes = CheckedChanges()
        let before = changes.begin(Self.change)
        if isOver { changes.end(before, isKnown: false) }
        _ = changes.begin(.init(computer: Fixture.computer, session: 2, module: Self.kind.module, codes: Self.change.codes))
        #expect(!changes.take(computer: Fixture.computer, session: 2, kind: Self.kind))
        if !isOver {
            changes.end(before)
            #expect(changes.take(computer: Fixture.computer, session: 2, kind: Self.kind), "the one before has its answer")
        }
    }

    /// Such a change waits for a press, and another one beside it does, too, because the question can be about either.
    @Test func aChangeThatThePageDidNotShowWholeWaitsForAPress() {
        let changes = CheckedChanges()
        var hidden = Self.change
        hidden.isShown = false
        let first = changes.begin(hidden)
        #expect(!changes.take(computer: Fixture.computer, session: 1, kind: Self.kind))
        _ = changes.begin(Self.change)
        #expect(!changes.take(computer: Fixture.computer, session: 1, kind: Self.kind))
        changes.end(first)
        #expect(changes.take(computer: Fixture.computer, session: 1, kind: Self.kind))
    }

    @Test func withTwoChangesUnderWayNobodyKnowsWhoseQuestionItIs() {
        let changes = CheckedChanges()
        let first = changes.begin(Self.change)
        _ = changes.begin(Self.change)
        #expect(!changes.take(computer: Fixture.computer, session: 1, kind: Self.kind))
        changes.end(first)
        #expect(changes.take(computer: Fixture.computer, session: 1, kind: Self.kind))
    }

    @Test func aQuestionToAllDevicesWaitsForAPress() async throws {
        let url = TestFolders.fixtures.appendingPathComponent("callosum-presence-any-v1/cases.json")
        let cases = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let notices = try #require((cases["cancel_and_reconnect"] as? [String: Any])?["phone_notices"] as? [[String: Any]])
        var notice = try #require(notices.first)
        notice["words"] = ["module": Self.kind.module, "code": Self.kind.code]
        let signer = try RecordingPresenceSigner()
        let asked = try await ask(Self.change, notice: JSONSerialization.data(withJSONObject: notice), signer: signer)
        defer { asked.service.stop() }
        #expect(asked.prompt.request.isShared)
        asked.service.stands(asked.prompt)
        #expect(!asked.prompt.startsByItself)
        #expect(asked.changes.take(computer: Fixture.computer, session: 1, kind: Self.kind), "it's still there for its own question")
    }

    /// A second question of the same kind can't be about the same change.
    @Test func onlyOneQuestionBelongsToAChange() async throws {
        let signer = try RecordingPresenceSigner(hold: true)
        let asked = try await ask(Self.change, signer: signer)
        defer { asked.service.stop() }
        let second = "00000000000000000000000000000020"
        asked.watch.send(.notice(try Self.question(id: second)))
        try #require(await WatchTestSupport.eventually { asked.service.queuedRequestIDsForTesting == [Fixture.id, second] })
        asked.watch.send(.notice(try Fixture.ended(id: Fixture.id)))
        try #require(await WatchTestSupport.eventually { asked.service.current?.request.id == second && asked.service.current?.setup == .ready })
        let next = try #require(asked.service.current)
        asked.service.stands(next)
        #expect(!next.startsByItself && next.stage == .choosing)
    }

    /// What stands on the screen then is somebody else's question, so neither begins by itself.
    @Test func aQuestionBehindAnotherOneWaitsForAPress() async throws {
        let signer = try RecordingPresenceSigner(), first = "00000000000000000000000000000020"
        let asked = try await ask(Self.change, before: [Self.question(id: first)], signer: signer)
        defer { asked.service.stop() }
        #expect(asked.prompt.request.id == first && !asked.prompt.startsByItself)
        asked.watch.send(.notice(try Fixture.ended(id: first)))
        try #require(await WatchTestSupport.eventually { asked.service.current?.request.id == Fixture.id })
        let own = try #require(asked.service.current)
        asked.service.stands(own)
        #expect(!own.startsByItself && own.stage == .choosing)
    }

    /// After the connection came back, a question from before the change comes once more.
    @Test func aQuestionThatCameBeforeTheChangeWaitsForAPress() async throws {
        let signer = try RecordingPresenceSigner()
        let asked = try await ask(nil, signer: signer)
        defer { asked.service.stop() }
        _ = asked.changes.begin(Self.change)
        asked.watch.send(.ended(.init(reason: ManagementWatchEnd.sessionLost)))
        try #require(await WatchTestSupport.eventually { await asked.computer.watches.count == 2 })
        try #require(await asked.computer.watches.last).send(.notice(Self.question()))
        try #require(await WatchTestSupport.eventually { asked.service.current.map { $0 !== asked.prompt } == true })
        let again = try #require(asked.service.current)
        asked.service.stands(again)
        #expect(!again.startsByItself && again.stage == .choosing)
    }

    @Test func aCancelledCheckLeavesTheSheetWithItsButton() async throws {
        let maker = SoftwareApprovalKeyMaker(), key = try maker.makeKey()
        maker.signingRefusal = .authenticationRefused
        let asked = try await ask(Self.change, signer: maker.signer(keyData: key.keyData, publicKey: key.publicKey))
        defer { asked.service.stop() }
        asked.service.stands(asked.prompt)
        try #require(await WatchTestSupport.eventually { asked.prompt.refusal == .verificationIncomplete && asked.prompt.stage == .choosing })
        asked.service.stands(asked.prompt)
        #expect(asked.prompt.stage == .choosing && asked.prompt.canAnswer, "it doesn't ask a second time by itself")
        #expect(maker.signatures == 0)
        #expect(await asked.computer.attempts == 0)
    }
}
