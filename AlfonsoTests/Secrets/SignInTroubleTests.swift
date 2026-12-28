import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Reasons on the pages of sign-ins and keys: the vault's, and those of Model Catalog when it refuses the plans.
@MainActor @Suite(.serialized)
struct SignInTroubleTests {
    private static let unreadable = #"{"code":"store_unreadable","group":"disk"}"#
    private static let said = "The vault can’t read its data."
    private static let rowID = "apikey:openai:manage-fixture"
    private static let studio = SignInsComputer(key: String(repeating: "11", count: 32), name: "Studio")

    /// The vault puts a refusal inside its result.
    private static func refused(_ code: String, _ causes: String...) throws -> Data {
        var error: [String: Any] = ["code": code, "message": "not for the page"]
        if let first = causes.first { error["detail"] = try RefusedReasons.detail(first) }
        return try ReasonsComputer.result(["error": error])
    }

    private static func listed() throws -> Data {
        try ReasonsComputer.result(JSONSerialization.jsonObject(with: ManageSamples.listBody()))
    }

    private static func model(_ answers: [FedOperation: Data]) -> SignInsModel {
        SignInsModel(computer: studio, paired: [studio], client: ReasonsComputer(answers), kept: KeptOnOneComputer())
    }

    @Test func aListThatCouldNotBeReadSaysWhy() async throws {
        func problem(_ body: Data) async throws -> TroubleNote {
            let model = Self.model([.connectorsList: body])
            await model.load()
            #expect(model.list == nil && !model.canManage)
            return try #require(model.problem)
        }
        let now = try await problem(Self.refused("store_error", Self.unreadable)), before = try await problem(Self.refused("store_error"))
        #expect(now.short == Self.said && now.text == before.text)
        #expect(before == "The vault couldn’t do this. Try again.")
        let unknown = try await problem(Self.refused("store_error", RefusedReasons.unknown))
        #expect(unknown.trouble(languages: ["en"])?.unknownCode == "moon_too_close")
    }

    private static func note(_ code: String, _ causes: String...) async throws -> SignInNote {
        let answer = try causes.isEmpty ? refused(code) : refused(code, causes[0])
        let model = model([.connectorsList: try listed(), .manageRemove: answer])
        await model.load()
        let row = try #require(model.row(rowID))
        await model.perform(row.remove, rowID: row.id, place: .actions, reviewed: row)
        return try #require(model.note)
    }

    @Test func aRefusedChangeKeepsItsOutcomeBeforeTheReason() async throws {
        let now = try await Self.note("store_error", Self.unreadable), before = try await Self.note("store_error")
        #expect(now.words.short == "Not changed. \(Self.said)")
        #expect(before.reason == nil && now.line == before.line && now.openOn == before.openOn && now.offersChooser == before.offersChooser)
    }

    /// These sentences know what the reason doesn't: which key it is, and that the page already shows the latest.
    @Test(arguments: ["row_changed", "not_found", "approval_declined", "phone_access_off"])
    func theAppsOwnSentenceStaysWhereItSaysMore(_ code: String) async throws {
        let now = try await Self.note(code, Self.unreadable), before = try await Self.note(code)
        #expect(now == before && now.words.trouble() == nil)
    }

    /// The list of all computers says which one is missing something, and the reason follows.
    @Test func theListOfAllComputersSaysWhyOneIsMissing() async throws {
        func issue(_ body: Data) async throws -> TroubleNote {
            let client = ReasonsComputer([.connectorsList: body, .connectionsOverview: Data(#"{"connections":[]}"#.utf8)]), visit = ObjectIdentifier(client)
            let model = UnifiedSignInsModel {
                .init(account: "signed-in", accountVisit: visit, sources: [.init(computer: Self.studio, client: client)])
            }
            await model.reload()
            #expect(model.issues.count == 1)
            return try #require(model.issues.first)
        }
        let now = try await issue(Self.refused("store_error", Self.unreadable)), before = try await issue(Self.refused("store_error"))
        #expect(before == "Some sign-ins, keys or services couldn’t be read on Studio.")
        #expect(now.short == "\(before.text) \(Self.said)")
    }

    // MARK: Plans

    private static func savedPlan(_ refusal: Any) async throws -> (SignInsModel, SignInRow) {
        let prices = try ReasonsComputer.result(JSONSerialization.jsonObject(with: PlanPriceTrustTestsHelpers.reply(trust: PlanPriceTrustTestsHelpers.first)))
        let client = ReasonsComputer([.connectorsList: try listed(), .planPrices: prices, .manageSetPlan: try refused("store_error")])
        let model = SignInsModel(computer: studio, paired: [studio], client: client, kept: KeptOnOneComputer())
        await model.load()
        let row = try #require(model.row(rowID))
        await model.loadPlans(for: row)
        let draft = try #require(model.planDraft(for: row))
        await client.answer(.planPrices, try ReasonsComputer.refusal(refusal))
        await model.perform(row.setPlan(tier: "pro"), rowID: row.id, place: .facts, reviewed: row, draft: draft)
        #expect(await !client.calls.contains(FedOperation.manageSetPlan.rawValue))
        return (model, row)
    }

    @Test func plansThatCouldNotBeCheckedSayWhyNothingWasSaved() async throws {
        let refusal = try CausesBesideTestsHelpers.object("catalog-causes-v1/refusal-first-catalog.json")
        let own = "Couldn’t check the plan prices. Nothing changed. Try again."
        let now = try #require(try await Self.savedPlan(refusal).0.actionWarning)
        let before = try #require(try await Self.savedPlan(CausesBesideTestsHelpers.withoutCauses(refusal)).0.actionWarning)
        #expect(before.words == TroubleNote(own))
        #expect(now.line == own && now.words.reasonSaid?.hasSuffix("is loading its first catalog. The models are usually there within a minute.") == true)
        #expect(now.words.short.hasPrefix(own + " "))
    }

    /// The page has a sentence about a withdrawn list that says what it means for the plan.
    @Test func aWithdrawnListKeepsThePagesOwnSentence() async throws {
        let refusal = try CausesBesideTestsHelpers.object("catalog-causes-v1/refusal-withdrawn.json")
        for answer in [refusal, CausesBesideTestsHelpers.withoutCauses(refusal)] as [Any] {
            let (model, row) = try await Self.savedPlan(answer)
            #expect(model.actionWarning == nil && model.pricesWithdrawn(for: row))
        }
    }

    // MARK: Pictures

    enum State: String, CaseIterable { case list, change, unknownCode = "unknown-code" }

    @Test(arguments: State.allCases, TroubleDrawing.sizes)
    func everyReasonIsDrawnInFull(_ state: State, _ category: UIContentSizeCategory) async throws {
        let sentences = switch state {
        case .list: [Self.said, "Check that the disk isn’t full"]
        case .change: ["Not changed. \(Self.said)", "Check that the disk isn’t full"]
        case .unknownCode: ["The disk may be full.", "moon_too_close", "Copy details"]
        }
        try await TroubleDrawing.check("sign-ins-\(state.rawValue)", category, shows: sentences) {
            guard state == .change else {
                let body = try Self.refused("store_error", state == .list ? Self.unreadable : RefusedReasons.unknown)
                return SignInsListPage(model: Self.model([.connectorsList: body]), openRow: { _ in }, close: {})
            }
            let model = Self.model([.connectorsList: try Self.listed(), .manageRemove: try Self.refused("store_error", Self.unreadable)])
            await model.load()
            let row = try #require(model.row(Self.rowID))
            await model.perform(row.remove, rowID: row.id, place: .actions, reviewed: row)
            return SignInPage(model: model, rowID: row.id, openAccess: { _ in }, openComputer: { _ in }, close: {})
        }
    }
}
