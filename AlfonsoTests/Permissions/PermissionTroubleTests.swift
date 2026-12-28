import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Reasons on the pages of permissions, from the recorded answers of Approvals (`causes-cingulate-v1`).
@MainActor @Suite(.serialized)
struct PermissionTroubleTests {
    private static let folder = "causes-cingulate-v1"
    private static let unreadable = "Your saved permissions can’t be read, so your Fonsos ask again for what you had allowed."

    /// The recordings are about a made-up module, for which there are no words. `known` puts a real one in its place.
    private static func recorded(_ file: String, known: Bool = false) throws -> Any {
        let data = try Data(contentsOf: SignedSample.fixtures.appendingPathComponent("\(folder)/\(file).json"))
        let text = String(decoding: data, as: UTF8.self)
        return try JSONSerialization.jsonObject(with: Data((known ? text.replacingOccurrences(of: "example-module", with: "cerebellum") : text).utf8))
    }

    private static func unreadList(known: Bool = true) throws -> Any {
        let sample = try #require(try recorded("module-list-unread", known: known) as? [String: Any])
        return try #require((sample["reply"] as? [String: Any])?["result"])
    }

    private static func page(_ list: Data, on names: [String] = ["Studio"]) -> PermissionsFleetViewModel {
        PermissionsFleetViewModel(computers: names.map { .init(id: $0, name: $0, client: ReasonsComputer([.permissionsListAll: list])) },
                                  resolveAgentNames: { _ in [:] }, cache: nil)
    }

    /// What the page says about the services that it couldn't check.
    private static func moduleNotes(_ list: Data, on names: [String] = ["Studio"]) async -> [TroubleNote] {
        let page = page(list, on: names)
        await page.reload()
        return page.unreadableModules
    }

    /// What the page says about a computer that refused its whole list.
    private static func computerNotes(_ refusal: Data) async -> [TroubleNote] {
        let page = page(refusal)
        await page.reload()
        return page.computerNotices
    }

    @Test func aListThatCouldNotBeReadSaysWhy() async throws {
        let list = try Self.unreadList()
        let now = await Self.moduleNotes(try ReasonsComputer.result(list))
        let before = await Self.moduleNotes(try ReasonsComputer.result(CausesBesideTestsHelpers.withoutCauses(list)))
        #expect(before == ["Couldn't reach Browser and Computer Use."])
        #expect(now.map(\.text) == before.map(\.text))
        #expect(now.map(\.short) == [Self.unreadable])
    }

    /// Many sentences name no computer, so its name leads where the page is about several.
    @Test func theComputersNameLeadsWhereThereAreSeveral() async throws {
        let now = await Self.moduleNotes(try ReasonsComputer.result(Self.unreadList()), on: ["Studio", "Attic"])
        #expect(Set(now.map(\.short)) == ["Studio · \(Self.unreadable)", "Attic · \(Self.unreadable)"])
    }

    @Test func aCodeWithoutWordsGetsTheGeneralSentence() async throws {
        let note = try #require(await Self.moduleNotes(try ReasonsComputer.result(Self.unreadList(known: false))).first)
        let trouble = try #require(note.trouble(languages: ["en"]))
        #expect(trouble.unknownCode == "permissions_unreadable")
        #expect(note.reasonSaid?.hasSuffix("can’t read or save something. The disk may be full.") == true)
    }

    /// The computer sends no reasons again for a list that hasn't changed, so they are kept with it.
    @Test func theReasonIsSavedWithTheList() throws {
        let body = try JSONSerialization.data(withJSONObject: Self.unreadList())
        guard case let .inventory(_, modules, _) = try PermissionsReplyParser.listReply(from: body) else { Issue.record("Expected a list"); return }
        let kept = try JSONDecoder().decode([PermissionModuleReading].self, from: JSONEncoder().encode(modules))
        #expect(kept == modules && kept.first?.causes != nil)
    }

    @Test(arguments: ["database_damaged", "database_in_use", "database_newer", "disk_full"])
    func aRefusedListSaysWhy(_ file: String) async throws {
        let refusal = try Self.recorded(file)
        let now = await Self.computerNotes(try ReasonsComputer.refusal(refusal))
        let before = await Self.computerNotes(try ReasonsComputer.refusal(CausesBesideTestsHelpers.withoutCauses(refusal)))
        #expect(before.count == 1 && before.allSatisfy { $0.reason == nil })
        #expect(now.map(\.text) == before.map(\.text))
        #expect(now.map(\.reasonSaid) == ["Nothing can be approved on Studio at the moment. Your permissions stay as they are."])
    }

    // MARK: Removals

    private static func removal(_ name: String, known: Bool = true, causes: Bool = true, named: String? = "Studio") throws -> TroubleNote? {
        let cases = try #require(try recorded("module-removals", known: known) as? [[String: Any]])
        let recorded = try #require(cases.first { $0["case"] as? String == name }), reply = try #require(recorded["reply"])
        let body = try FedManagementClient.decodeReply(body: CausesBesideTestsHelpers.data(causes ? reply : CausesBesideTestsHelpers.withoutCauses(reply)),
                                                       method: FedOperation.permissionsRevoke.rawValue)
        return PermissionNotes.removal(try PermissionsReplyParser.revokeOutcome(from: body), PermissionsReplyParser.revokeCauses(from: body),
                                       module: "cerebellum", named: named, on: "Studio")
    }

    /// What became of the removal stays on the page, and the reason follows it.
    @Test(arguments: [("refused", "Couldn't revoke on Studio."), ("refused_and_stored", "Revoke pending on Studio.")])
    func aRemovalKeepsItsOutcomeBeforeTheReason(_ name: String, _ outcome: String) throws {
        let now = try #require(try Self.removal(name)), before = try #require(try Self.removal(name, causes: false))
        #expect(now.short == "\(outcome) \(Self.unreadable)")
        #expect(now.text == before.text && before.reason == nil)
        #expect(try Self.removal(name, named: nil)?.short.contains("Studio") == false)
    }

    @Test func aRemovalThatWaitsForAnEmailKeepsTheServicesWordsWithoutCauses() throws {
        let now = try #require(try Self.removal("save_unconfirmed")), before = try #require(try Self.removal("save_unconfirmed", causes: false))
        #expect(before.text.contains("An email is already with Apple Mail.") && before.reason == nil)
        #expect(now.short.hasPrefix("Revoke pending on Studio. ") && now.reasonSaid != nil)
    }

    /// A removal that worked needs no words, unless a reason says what else it has changed.
    @Test func aRemovalThatWorkedOnlySpeaksWithAReason() throws {
        #expect(try Self.removal("revoked", causes: false) == nil)
        #expect(try Self.removal("revoked")?.short.hasPrefix("Studio · ") == true)
        #expect(PermissionNotes.removal(.revoked, Trouble.Causes(object: Data(#"{"causes":"no list"}"#.utf8)), module: nil, named: nil, on: nil) == nil)
    }

    // MARK: The history of answers

    private static func history(_ computers: [(String, ReasonsComputer)]) -> AnswerHistoryModel {
        AnswerHistoryModel(computers: computers.map { .init(id: $0.0, name: $0.0, client: $0.1) }, fleet: PermissionsFleetContext(),
                           ownKind: "iPhone", sleep: { _ in try await Task.sleep(for: .seconds(60)) }, readFingerprint: { nil })
    }

    private static func served() throws -> Data {
        try ReasonsComputer.result(["entries": [AnswerHistoryComputer.entry("a1", at: 10)], "names": [String: String](), "servedAtMs": 1] as [String: Any])
    }

    @Test func aHistoryThatCouldNotBeReadSaysWhy() async throws {
        let refusal = try Self.recorded("database_damaged"), refused = try ReasonsComputer.refusal(refusal)
        let older = try ReasonsComputer.refusal(CausesBesideTestsHelpers.withoutCauses(refusal))
        func alone(_ body: Data) async throws -> TroubleNote {
            let model = Self.history([("Studio", ReasonsComputer([.consentHistory: body]))])
            await model.refresh()
            return try #require(model.unreachable)
        }
        let now = try await alone(refused), before = try await alone(older)
        #expect(before.reason == nil && now.text == before.text)
        #expect(now.short == "\(before.text) Nothing can be approved on Studio at the moment. Your permissions stay as they are.")

        let both = Self.history([("Home", ReasonsComputer([.consentHistory: try Self.served()])), ("Studio", ReasonsComputer([.consentHistory: refused]))])
        await both.refresh()
        #expect(both.answers.count == 1 && both.absences.map(\.reasonSaid) == [now.reasonSaid])
    }

    @Test func aRefusedDeletionOfTheHistoryKeepsItsReason() async throws {
        let refusal = try Self.recorded("not_verified")
        for (body, hasReason) in [(refusal, true), (CausesBesideTestsHelpers.withoutCauses(refusal), false)] {
            let computer = ReasonsComputer([.consentHistory: try Self.served(), .consentHistoryDelete: try ReasonsComputer.refusal(body)])
            let model = Self.history([("Studio", computer)])
            await model.refresh()
            #expect(await model.delete(on: model.computers[0]) == .refused)
            #expect((model.deletionCauses != nil) == hasReason)
        }
    }

    // MARK: Pictures

    enum State: String, CaseIterable { case module, unknownCode = "unknown-code", refused }

    @Test(arguments: State.allCases, TroubleDrawing.sizes)
    func everyReasonIsDrawnInFull(_ state: State, _ category: UIContentSizeCategory) async throws {
        let (body, sentences): (Data, [String]) = switch state {
        case .module: (try ReasonsComputer.result(Self.unreadList()), [Self.unreadable, "It says what to do.", "ck doctor"])
        case .unknownCode: (try ReasonsComputer.result(Self.unreadList(known: false)), ["The disk may be full.", "permissions_unreadable", "Copy details"])
        case .refused: (try ReasonsComputer.refusal(Self.recorded("database_damaged")), ["Nothing can be approved on Studio at the moment."])
        }
        try await TroubleDrawing.check("permissions-\(state.rawValue)", category, shows: sentences) {
            let page = Self.page(body)
            await page.reload()
            return PermissionsScreen(model: page, sceneState: .foregroundInactive)
        }
    }
}
