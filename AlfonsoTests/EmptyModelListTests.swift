import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Routing says why a computer offers no model. The answers are its own recordings, `route-head-choices-empty-v1`.
@MainActor @Suite(.serialized)
struct EmptyModelListTests: AsyncPredicateTestWaits {
    private static let agent = "agent_22222222"
    /// The head's program in the recorded details.
    private static let key = HeadModelChoicesStore.Key(runnerModule: "broca", harness: nil)

    private static func answer(_ name: String) throws -> Data {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/route-head-choices-empty-v1/empty.json")
        let samples = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [String: Any]])
        return try JSONSerialization.data(withJSONObject: #require((samples[name]?["reply"] as? [String: Any])?["result"]))
    }

    private static func texts(in view: UIView) -> [String] {
        [(view as? UILabel)?.text ?? view.accessibilityLabel].compactMap(\.self) + view.subviews.flatMap(texts)
    }

    @Test(arguments: [
        ("list-pending", "Model Runner is still starting. Its models show in a few minutes."),
        ("no-login-fits", "No sign-in or key on Studio works with Model Runner. Add one there, or sign in again."),
        ("switched-off", "The model settings on Studio leave no model for Model Runner. Change them there."),
        ("unknown-runner", nil),
    ])
    func theRecordedReasonIsSaidWithItsComputer(name: String, sentence: String?) async throws {
        let client = PickerCacheClient()
        await client.answerChoices(try Self.answer(name))
        let store = HeadModelChoicesStore(client: client)
        #expect(try await store.refresh(Self.key).isEmpty)
        #expect(store.emptySentence(for: Self.key, computer: "Studio") == sentence)
        // A program without a name for people says nothing new.
        let other = HeadModelChoicesStore.Key(runnerModule: "example-picker", harness: nil)
        _ = try await store.refresh(other)
        #expect(store.emptySentence(for: other, computer: "Studio") == nil)
    }

    /// Routing begins to name causes beside the reason. What the picker reads and says stays the same, and a model whose billing isn't
    /// known is offered like every other.
    @Test func theCausesBesideAnAnswerChangeNothing() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/route-picker-causes-v1-pretag/pairs.json")
        let pairs = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [String: [String: Any]]])
        var withCauses = 0
        for (name, pair) in pairs {
            func read(_ side: String) throws -> HeadChoicesReply {
                try HeadChoicesReply.decode(JSONSerialization.data(withJSONObject: #require(pair[side]?["result"])))
            }
            #expect(try read("after") == read("before"), "\(name)")
            withCauses += (pair["after"]?["result"] as? [String: Any])?["causes"] == nil ? 0 : 1
        }
        #expect(pairs.count == 8 && withCauses == 6)
        let listed = try #require(pairs["nonempty"]?["before"]?["result"])
        let models = try HeadChoicesReply.decode(JSONSerialization.data(withJSONObject: listed)).models
        #expect(models.map(\.modelID) == ["openai/example-chat"] && models.first?.billing == nil)
    }

    @Test func aReasonThatThisBuildDoesNotKnowChangesNothing() async throws {
        let client = PickerCacheClient()
        await client.answerChoices(Data(#"{"catalog_version":"1","runner_module":"broca","models":[],"empty":{"reason":"later"}}"#.utf8))
        let store = HeadModelChoicesStore(client: client)
        #expect(try await store.refresh(Self.key).isEmpty)
        #expect(store.whyEmpty(for: Self.key) == nil)
    }

    /// Two answers without models, then the list: the open picker fills by itself, and reads no more after that.
    @Test func anOpenPickerFillsAsSoonAsTheProgramHasStarted() async throws {
        let client = PickerCacheClient()
        await client.answerChoices(try Self.answer("list-pending"))
        let models = try CreaturePanelMock.choices()
        var pauses = 0
        let store = HeadModelChoicesStore(client: client, pause: {
            pauses += 1
            if pauses == 2 { await client.answerChoices(try JSONEncoder().encode(models)) }
        })
        let model = CreaturePanelModel(client: client, agentID: Self.agent, harness: "broca", session: "s", runner: { nil },
                                       modelNames: nil, choicesStore: store, computerName: "Studio")
        await model.panelOpened()
        #expect(model.emptyChoicesSentence == "OpenCode 2 is still starting. Its models show in a few minutes.")
        await model.pickerOpened { true }
        #expect(model.choices == models.models && model.emptyChoicesSentence == nil)
        #expect(await client.choicesCalls == 3)
        #expect(pauses == 2)
    }

    @Test(arguments: ["list-pending", "no-login-fits"])
    func aClosedPickerAndAReasonThatStaysReadNothing(name: String) async throws {
        let client = PickerCacheClient()
        await client.answerChoices(try Self.answer(name))
        var isOpen = true
        let store = HeadModelChoicesStore(client: client, pause: { isOpen = false })
        let model = CreaturePanelModel(client: client, agentID: Self.agent, harness: "broca", session: "s", runner: { nil },
                                       modelNames: nil, choicesStore: store, computerName: "Studio")
        await model.panelOpened()
        await model.pickerOpened { isOpen }
        #expect(await client.choicesCalls == 1)
        #expect(isOpen == (name == "no-login-fits"), "waited for a reason that doesn't pass by itself")
    }

    @Test func theFormForANewFonsoSaysItInItsModelRow() async throws {
        let client = PickerCacheClient()
        await client.answerChoices(try Self.answer("no-login-fits"))
        let place = HiringPlace(kind: .project(id: "p", head: .init(id: "alf", name: "ALF")), name: "prefrontal", folders: [])
        let form = HiringForm(place: place, computerName: "Studio", connection: .init(client: client), knownNames: [], refreshFleet: {})
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = form
        window.isHidden = false
        defer { window.isHidden = true }
        #expect(await eventually {
            window.layoutIfNeeded()
            return Self.texts(in: window).contains { $0.contains("works with Model Runner") }
        }, "\(Self.texts(in: window))")
    }

    /// Routing also answers that no sign-in fits when the program isn't there at all. A sign-in wouldn't help then, so the
    /// missing program comes first, and the form offers to install it. Once it's there, its models show by themselves.
    @Test func aMissingProgramIsSaidBeforeASignInAndCanBeInstalledFromTheForm() async throws {
        let client = ProgramComputer(computerID: "missing-program-\(UUID().uuidString)")
        await client.serve(.routeHeadChoices, try Self.answer("no-login-fits"))
        let recorded = try HireDecisionFixture.extract("hireDecision", from: HireDecisionFixture.pending("phone-pending-compose", folder: "hire-persona-v1"))
        let decision = try JSONDecoder().decode(HireDecision.self, from: HireDecisionFixture.rewrite(recorded) { object in
            object["harness"] = "opencode2"
            object["model"] = nil
        })
        let stage = try HiringRenderStage()
        defer { stage.close() }
        let form = HiringForm(place: stage.project, computerName: "Studio", connection: .init(client: client), knownNames: [],
                              proposal: .init(askID: "ask-persona-sample", decision: decision), focusesPurpose: false, refreshFleet: {})
        stage.show(form)
        let install = "Model, Install…"
        #expect(await eventually {
            form.view.layoutIfNeeded()
            return stage.control(install, in: form.view)?.accessibilityValue?.contains("Needs OpenCode 2, which isn’t on Studio.") == true
        }, "\(stage.texts(in: form.view))")
        #expect(!stage.texts(in: form.view).contains { $0.contains("sign-in") })
        try stage.press(install, in: form.view)
        try await stage.waitForPresentation(from: form)
        #expect(form.presentedViewController is ProgramInstallSheet)

        // Routing hears of the new program some minutes later. Until then its answer doesn't mean a missing sign-in.
        await client.set(.openCode, ["state": "ready"])
        await stage.dismiss(form)
        // The page asks by itself, but only at its next turn.
        await ComputerPrograms.shared(by: client).read()
        #expect(await eventually {
            form.view.layoutIfNeeded()
            return stage.texts(in: form.view).contains("OpenCode 2 is still starting. Its models show in a few minutes.")
        }, "\(stage.texts(in: form.view))")
        let store = HeadModelChoicesStore.shared(client: client)
        let key = HeadModelChoicesStore.Key(runnerModule: ChatRouting.Runner.thalamus, harness: "opencode2")
        #expect(store.whyEmpty(for: key) == .starting)
        await client.serve(.routeHeadChoices, try JSONEncoder().encode(CreaturePanelMock.choices()))
        #expect(try await !store.refresh(key).isEmpty)
        #expect(store.missingProgram(for: key, on: "Studio") == nil)
    }

    @Test func theSheetForAnotherHarnessKnowsTheReason() async throws {
        let client = PickerCacheClient(computerID: "empty-model-list-\(UUID().uuidString)")
        await client.answerChoices(try Self.answer("switched-off"))
        let row = try JSONDecoder().decode(AgentFleetRow.self, from: Data(#"{"agentId":"\#(Self.agent)"}"#.utf8))
        let model = HarnessMoveModel(row: row, client: client)
        let destination = HarnessMoveWords.Destination(.openCode)
        #expect(try await model.choices(for: destination).isEmpty)
        #expect(model.noChoices(for: destination, computer: "Studio")
            == "The model settings on Studio leave no model for OpenCode 2. Change them there.")
        #expect(await !model.waitsForStart(of: destination) { true })
    }
}
