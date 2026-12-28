import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The list of models of a Fonso, when the computer refuses it.
@MainActor @Suite(.serialized)
struct ModelListTroubleTests {
    private static let loading = "is loading its first catalog. The models are usually there within a minute."
    private static let own = "Couldn't read the models this Fonso can use. Open the list again to retry."

    /// Routing passes on what Model Catalog has said, so the cause names that module itself.
    private static func recorded() throws -> Any {
        var refusal = try CausesBesideTestsHelpers.object("catalog-causes-v1/refusal-first-catalog.json")
        let causes = try #require((refusal["detail"] as? [String: Any])?["causes"] as? [[String: Any]])
        refusal["detail"] = ["causes": causes.map { $0.merging(["module": "fusiform"]) { $1 } }]
        return refusal
    }

    private static func error(_ refusal: Any) throws -> any Error {
        do {
            _ = try FedManagementClient.decodeReply(body: ReasonsComputer.refusal(refusal), method: FedOperation.routeHeadChoices.rawValue)
        } catch { return error }
        throw ManagementCallError(message: "the refusal was read as an answer")
    }

    private static func unknown() throws -> Any { ["code": "unavailable", "message": "m", "detail": try RefusedReasons.detail(RefusedReasons.unknown)] }

    @Test func aRefusedListSaysWhy() throws {
        let refused = try #require(RefusedModelList(try Self.error(Self.recorded()), computer: "Studio"))
        #expect(refused.sentence(insteadOf: Self.own, languages: ["en"]).hasSuffix(Self.loading))
        #expect(!refused.sentence(insteadOf: Self.own, languages: ["en"]).contains(Self.own))
        #expect(RefusedModelList(try Self.error(CausesBesideTestsHelpers.withoutCauses(Self.recorded())), computer: "Studio") == nil)
    }

    /// General words say less than the page does, so they only follow it.
    @Test func aCodeWithoutWordsLeavesThePagesOwnSentence() throws {
        let said = try #require(RefusedModelList(try Self.error(Self.unknown()), computer: "Studio")).sentence(insteadOf: Self.own, languages: ["en"])
        #expect(said.hasPrefix(Self.own + "\n") && said.hasSuffix("can’t read or save something. The disk may be full."))
    }

    private static func model(_ refusal: any Error) async throws -> (CreaturePanelModel, PickerCacheClient) {
        let client = PickerCacheClient()
        let store = HeadModelChoicesStore(client: client)
        store.remember(try CreaturePanelMock.details(.detailsRunnerHead), agent: "agent_22222222")
        await client.refuseChoicesOnce(refusal)
        let model = CreaturePanelModel(client: client, agentID: "agent_22222222", harness: "broca", session: "s", runner: { nil },
                                       modelNames: nil, choicesStore: store, computerName: "Studio")
        await model.panelOpened()
        return (model, client)
    }

    /// The panel stands in the same state with the reason and without it, and a list that comes later takes its place.
    @Test func theReasonLeavesWithTheNextList() async throws {
        let (model, client) = try await Self.model(Self.error(Self.recorded()))
        let (before, _) = try await Self.model(Self.error(CausesBesideTestsHelpers.withoutCauses(Self.recorded())))
        #expect(model.choicesStatus == .failed && before.choicesStatus == .failed)
        #expect(model.content.refusedModels != nil && before.content.refusedModels == nil)
        await client.answerChoices(try JSONEncoder().encode(CreaturePanelMock.choices()))
        await model.panelOpened()
        #expect(model.choicesStatus == .read && model.content.refusedModels == nil)
    }

    @Test func aSearchThatFindsNothingStillSaysSo() throws {
        let picker = HeadModelPickerView(frame: CGRect(x: 0, y: 0, width: 380, height: 500))
        picker.placeholder = Self.own
        picker.applyFilter()
        #expect(picker.emptyLabel.text == Self.own)
        picker.refused = RefusedModelList(try Self.error(Self.recorded()), computer: "Studio")
        #expect(picker.emptyLabel.text?.contains(Self.loading) == true)
        picker.searchField.text = "zzz"
        picker.applyFilter()
        #expect(picker.emptyLabel.text?.contains("zzz") == true)
        picker.searchField.text = ""
        picker.refused = nil
        #expect(picker.emptyLabel.text == Self.own)
    }

    @Test(arguments: [true, false], TroubleDrawing.sizes)
    func everyReasonIsDrawnInFull(_ isKnown: Bool, _ category: UIContentSizeCategory) async throws {
        let refused = RefusedModelList(try Self.error(isKnown ? Self.recorded() : Self.unknown()), computer: "Studio")
        try await TroubleDrawing.check(isKnown ? "models-refused" : "models-unknown-code", category,
                                       shows: isKnown ? [Self.loading] : [Self.own, "The disk may be full."]) {
            let page = UIViewController(), picker = HeadModelPickerView()
            page.view.backgroundColor = PaperPalette.paper
            picker.placeholder = Self.own
            picker.refused = refused
            picker.configure(choices: [], current: nil, names: [:])
            picker.applyFilter()
            picker.translatesAutoresizingMaskIntoConstraints = false
            page.view.addSubview(picker)
            // The room that the card has while it lists no model.
            NSLayoutConstraint.activate([
                picker.leadingAnchor.constraint(equalTo: page.view.leadingAnchor, constant: 12),
                picker.trailingAnchor.constraint(equalTo: page.view.trailingAnchor, constant: -12),
                picker.centerYAnchor.constraint(equalTo: page.view.centerYAnchor),
                picker.heightAnchor.constraint(equalToConstant: 374),
            ])
            return page
        }
    }
}
