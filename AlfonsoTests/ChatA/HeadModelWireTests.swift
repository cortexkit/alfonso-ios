import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The creature panel's calls replayed against the producers' published
/// samples (`HeadModelSamples`): every request the phone builds, through the
/// transport's own request builder, against the sample's request, and every
/// reply and refusal through the transport's reply decoding and the panel's
/// decoders.
@MainActor
@Suite struct HeadModelWireTests {
    // MARK: - route.head_choices

    /// The choices pairs, by name. `harness-unavailable` is the one refusal.
    nonisolated static let choicesPairs = [
        "with-tiers", "without-tiers", "policy-excluded", "pin-only", "pin-only-pay-per-token",
        "unknown-runner", "non-starting-runner", "harness-narrowed", "harness-runner-wide", "harness-unavailable",
        "broca-live-catalog",
    ]

    static func choicesPair(_ name: String) throws -> (bytes: Data, object: [String: Any]) {
        let url = HeadModelSamples.choicesFolder.appendingPathComponent("\(name).json")
        let bytes = try Data(contentsOf: url)
        return (bytes, try HeadModelSamples.object(url))
    }

    /// The request the transport frames for `params`, as the samples spell a
    /// request: `{"method": …, "params": …}` with sorted keys.
    static func framed(_ method: FedOperation, _ params: [String: any Sendable]) throws -> Data {
        let wire = try FedManagementClient.wireParams(
            params, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method.rawValue)
        return Data("{\"method\":\"\(method.rawValue)\",\"params\":".utf8) + (try wire.jsonData()) + Data("}".utf8)
    }

    /// Every choices request equals the sample's request bytes: routing's
    /// pairs are compact, with the request last, so its bytes can be cut out
    /// exactly. No ambient identity is added to the closed body.
    @Test(arguments: choicesPairs)
    func theChoicesRequestEqualsTheSampleBytes(_ name: String) throws {
        let (bytes, object) = try Self.choicesPair(name)
        let marker = Data(",\"request\":".utf8)
        let start = try #require(bytes.range(of: marker)).upperBound
        let sample = bytes.subdata(in: start..<bytes.index(before: bytes.endIndex))
        let request = try #require(object["request"] as? [String: Any])
        let params = try #require(request["params"] as? [String: Any])
        let built = HeadModelWire.choicesParams(
            runnerModule: try #require(params["runner_module"] as? String), harness: params["harness"] as? String)
        #expect(try Self.framed(.routeHeadChoices, built) == sample, "\(name)")
        #expect(FedManagementClient.identityFreeOperations.contains(FedOperation.routeHeadChoices.rawValue))
        #expect(FedManagementClient.moduleOverrides[FedOperation.routeHeadChoices.rawValue] == VoiceWire.routingModule)
        #expect(VoiceWire.routingModule == "striatum")
    }

    /// Every reply decodes as served through the transport, and the refusal
    /// arrives as a coded refusal, which the panel words plainly.
    @Test(arguments: choicesPairs)
    func theChoicesReplyDecodesAsServed(_ name: String) throws {
        let (_, object) = try Self.choicesPair(name)
        if let reply = object["reply"] {
            let data = try FedManagementClient.decodeReply(
                body: JSONSerialization.data(withJSONObject: reply), method: FedOperation.routeHeadChoices.rawValue)
            let decoded = try HeadChoicesReply.decode(data)
            let served = try #require((reply as? [String: Any])?["result"] as? [String: Any])
            #expect(decoded.catalogVersion == served["catalog_version"] as? String,
                    "\(name): snake_case keys survived the transport")
            #expect(decoded.models.count == (served["models"] as? [Any])?.count)
        } else {
            let refusal = try #require(object["refusal"])
            #expect(throws: (any Error).self) {
                _ = try FedManagementClient.decodeReply(
                    body: JSONSerialization.data(withJSONObject: refusal), method: FedOperation.routeHeadChoices.rawValue)
            }
            do {
                _ = try FedManagementClient.decodeReply(
                    body: JSONSerialization.data(withJSONObject: refusal), method: FedOperation.routeHeadChoices.rawValue)
            } catch {
                #expect(error.managementCode == "no_route")
            }
        }
        #expect(FedManagementClient.verbatimReplyOperations.contains(FedOperation.routeHeadChoices.rawValue))
    }

    // MARK: - runner_head.set_model

    nonisolated static let setModelSamples = [
        "changed", "unchanged", "refused-bad-tier", "refused-blank-field", "refused-head-selection-unadvertised",
        "refused-invalid-shape", "refused-not-runner-head", "refused-operator-required", "refused-scope-mismatch",
        "refused-session-change-unadvertised", "refused-unsupported-model", "refused-unsupported-tier",
    ]

    /// The paths at which two JSON values differ, so a structural mismatch
    /// names exactly what differs.
    static func differences(_ lhs: Any?, _ rhs: Any?, at path: String = "") -> [String] {
        switch (lhs, rhs) {
        case let (left as [String: Any], right as [String: Any]):
            return Set(left.keys).union(right.keys).sorted().flatMap {
                differences(left[$0], right[$0], at: path + "." + $0)
            }
        case let (left as [Any], right as [Any]):
            guard left.count == right.count else { return [path] }
            return zip(left, right).enumerated().flatMap { differences($1.0, $1.1, at: "\(path)[\($0)]") }
        case let (left as NSObject, right as NSObject):
            return left == right ? [] : [path]
        case (nil, nil):
            return []
        default:
            return [path]
        }
    }

    /// The set_model samples are pretty-printed, so their bytes can't be cut
    /// out of the file: the built request is compared structurally instead,
    /// and any difference is named by its path. `refused-invalid-shape`
    /// carries an extra model member the builder can't produce, which is the
    /// one difference it is expected to show.
    @Test(arguments: setModelSamples)
    func theSetModelRequestMatchesTheSample(_ name: String) throws {
        let sample = try HeadModelWireTestsHelpers.setModelSample(name)
        let request = try #require(sample["request"] as? [String: Any])
        let params = try #require(request["params"] as? [String: Any])
        let model = try #require(params["model"] as? [String: Any])
        let pick = HeadModelPick(
            provider: try #require(model["provider"] as? String), model: try #require(model["model"] as? String),
            variant: model["variant"] as? String, serviceTier: model["service_tier"] as? String)
        let built = try JSONSerialization.jsonObject(with: Self.framed(
            .runnerHeadSetModel,
            HeadModelWire.setModelParams(agentID: try #require(params["agent_id"] as? String), change: .init(pick: pick))))
        let differing = Self.differences(built, request)
        #expect(differing == (name == "refused-invalid-shape" ? [".params.model.extra"] : []), "\(name): \(differing)")
        #expect(FedManagementClient.identityFreeOperations.contains(FedOperation.runnerHeadSetModel.rawValue))
        #expect(FedManagementClient.moduleOverrides[FedOperation.runnerHeadSetModel.rawValue] == nil, "served by core")
    }

    /// Replies decode as served; refusals arrive coded and are worded
    /// plainly, never with the code or the computer's own text.
    @Test(arguments: setModelSamples)
    func theSetModelReplyDecodesAsServed(_ name: String) throws {
        let sample = try HeadModelWireTestsHelpers.setModelSample(name)
        let reply = try #require(sample["reply"] as? [String: Any])
        let method = FedOperation.runnerHeadSetModel.rawValue
        if reply["code"] == nil {
            let data = try FedManagementClient.decodeReply(
                body: JSONSerialization.data(withJSONObject: ["result": reply]), method: method)
            let decoded = try HeadModelWire.setModelReply(data)
            #expect(decoded.agentID == "agent_00000011")
            #expect(decoded.model == RunnerHeadModel(
                provider: "anthropic", model: "claude-opus-5-5", variant: "medium", serviceTier: "fast"))
            #expect(decoded.changed == (name == "changed"))
            #expect((decoded.refresh?.appliesFromNextRun ?? false) == (name == "changed"))
            return
        }
        var refusal: (any Error)?
        do {
            _ = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: reply), method: method)
        } catch {
            refusal = error
        }
        let error = try #require(refusal, "\(name) decoded as a reply")
        let code = try #require(reply["code"] as? String)
        #expect(error.managementCode == code)
        // The transport hands a module refusal over with its detail.
        let sentence = HeadModelFailure.sentence(for: try Self.moduleRefusal(reply))
        #expect(!sentence.contains(code), "\(name): the raw code is shown")
        #expect(!sentence.contains(try #require(reply["message"] as? String)), "\(name): the computer's text is shown")
        #expect(!sentence.contains("_"))
    }

@Test func refusalsAreWordedByCode() {
        #expect(HeadModelFailure.refusalSentence(code: "operator_required")
            == "Only the person who runs the computer can change a Fonso's model.")
        #expect(HeadModelFailure.refusalSentence(code: "invalid_params", reason: "unsupported_model")
            == "This Fonso can't run that model, so it keeps its current one.")
        #expect(HeadModelFailure.refusalSentence(code: "invalid_params", reason: "unsupported_tier")
            == "That speed isn't available for this model, so the Fonso keeps its current one.")
        #expect(HeadModelFailure.refusalSentence(code: "something_new") == "The computer didn't change the model.")
        #expect(HeadModelFailure.refusalSentence(code: "invalid_params") == "The computer didn't change the model.")
    }

    // MARK: - agent.details

    @Test(arguments: ["details-runner-head", "details-plugin-head", "details-pending-model", "details-pending-non-model"])
    func theDetailsReadMatchesTheSample(_ name: String) throws {
        let sample = try HeadModelWireTestsHelpers.setModelSample(name)
        let request = try #require(sample["request"] as? [String: Any])
        let params = try #require(request["params"] as? [String: Any])
        let built = try JSONSerialization.jsonObject(with: Self.framed(
            .agentDetails, HeadModelWire.detailsParams(agentID: try #require(params["agentId"] as? String))))
        #expect(Self.differences(built, request).isEmpty)
        let data = try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": try #require(sample["reply"])]),
            method: FedOperation.agentDetails.rawValue)
        let details = try RunnerHeadDetails.decode(data)
        #expect(details.canSwitchModel == (name != "details-plugin-head"))
    }

    // MARK: - The panel's model

    /// A pick is read back from `agent.details` and shown as prefrontal reports
    /// it, not as the phone guessed. The fake reports a different speed than
    /// the pick to prove which one the panel shows.
    @Test func aChangeIsShownAsCoreReadsItBack() async throws {
        let client = HeadModelFakeClient()
        client.details = try HeadModelWireTestsHelpers.detailsBody("details-runner-head")
        let model = HeadModelWireTestsHelpers.model(client)
        await model.panelOpened()
        #expect(model.content.topRow == .switchable(HeadModelPick(
            provider: "anthropic", model: "claude-opus-5-5", variant: "medium", serviceTier: "fast")))

        client.setModel = .reply(try HeadModelWireTestsHelpers.setModelBody("changed"))
        client.details = try HeadModelWireTestsHelpers.detailsThatWait(tier: "standard")
        let before = client.detailsReads
        await model.choose(HeadModelPick(provider: "anthropic", model: "claude-opus-5-5", variant: "medium", serviceTier: "fast"))
        #expect(client.detailsReads == before + 1, "read back after the change")
        #expect(model.status == .idle)
        #expect(model.content.topRow == .switchable(HeadModelPick(
            provider: "anthropic", model: "claude-opus-5-5", variant: "medium", serviceTier: "standard")),
                "what core reported, not the pick")
        #expect(model.content.pendingChange, "core still runs Sonnet 4.6")
        #expect(client.setModelCalls == 1)
    }

    /// The line shows when prefrontal reports the model the head actually runs
    /// and it differs from the one it is set to, whichever device picked it.
    @Test(arguments: [
        (nil, 1, true),
        // Prefrontal's workspace guidance update waits; the model doesn't change.
        ("details-pending-non-model", 1, false),
        // Since 0.1.6 a waiting model isn't among what waits: the chat says where the next one begins.
        ("details-pending-model", 0, false),
        ("details-runner-head", 0, false),
    ])
    func theLineShowsOnlyForAModelThatWaits(_ name: String?, waiting: Int, shows: Bool) async throws {
        let client = HeadModelFakeClient()
        client.details = try name.map { try HeadModelWireTestsHelpers.detailsBody($0) } ?? HeadModelWireTestsHelpers.detailsThatWait()
        let model = HeadModelWireTestsHelpers.model(client)
        await model.panelOpened()
        #expect(model.details?.pendingPlanChanges == waiting)
        #expect(model.content.pendingChange == shows)
        let panel = CreaturePanelView()
        panel.configure(model.content)
        #expect(panel.pendingLabel.isHidden == !shows)
        if shows { #expect(panel.pendingLabel.text == HeadModelPresentation.pendingLine) }
    }

@Test func theAppliedModelDecodesAsServed() throws {
        let waiting = try RunnerHeadDetails.decode(HeadModelWireTestsHelpers.detailsThatWait())
        #expect(waiting.appliedRunnerHeadModel == RunnerHeadModel(
            provider: "anthropic", model: "claude-sonnet-4-6", variant: nil, serviceTier: "standard"))
        #expect(waiting.runnerHeadModel == RunnerHeadModel(
            provider: "anthropic", model: "claude-opus-5-5", variant: "medium", serviceTier: "fast"))
        #expect(waiting.modelChangeWaits)
        let same = try RunnerHeadDetails.decode(HeadModelWireTestsHelpers.detailsBody("details-pending-non-model"))
        #expect(same.appliedRunnerHeadModel == same.runnerHeadModel)
        #expect(same.hasPendingChange && !same.modelChangeWaits)
        let unnamed = try RunnerHeadDetails.decode(HeadModelWireTestsHelpers.detailsBody("details-runner-head", pending: 1))
        #expect(unnamed.appliedRunnerHeadModel == nil)
        #expect(unnamed.hasPendingChange && !unnamed.modelChangeWaits)
        // Any one difference is a change: level, speed, model or provider.
        let picked = try #require(waiting.runnerHeadModel)
        for applied in [
            RunnerHeadModel(provider: "anthropic", model: "claude-opus-5-5", variant: "high", serviceTier: "fast"),
            RunnerHeadModel(provider: "anthropic", model: "claude-opus-5-5", variant: "medium", serviceTier: "standard"),
            RunnerHeadModel(provider: "opencode", model: "claude-opus-5-5", variant: "medium", serviceTier: "fast"),
        ] {
            var details = waiting
            details.appliedRunnerHeadModel = applied
            #expect(details.modelChangeWaits, "\(applied)")
        }
        var details = waiting
        details.appliedRunnerHeadModel = picked
        #expect(!details.modelChangeWaits)
    }

@Test func anUnchangedReplyNeedsNothing() async throws {
        let client = HeadModelFakeClient()
        client.details = try HeadModelWireTestsHelpers.detailsBody("details-runner-head")
        let model = HeadModelWireTestsHelpers.model(client)
        await model.panelOpened()
        client.setModel = .reply(try HeadModelWireTestsHelpers.setModelBody("unchanged"))
        let before = client.detailsReads
        await model.choose(HeadModelPick(provider: "anthropic", model: "claude-opus-5-5", variant: "medium", serviceTier: "fast"))
        #expect(client.detailsReads == before, "nothing changed, so nothing is read back")
        #expect(model.status == .idle)
        #expect(!model.content.pendingChange, "nothing changed, so nothing waits")
    }

    /// A reply lost on the way back is settled by the outcome the transport
    /// recorded for the change's effect id, and the change is never sent again.
    @Test func aLostReplySettlesByItsRecordedOutcome() async throws {
        let client = HeadModelFakeClient()
        client.details = try HeadModelWireTestsHelpers.detailsBody("details-runner-head")
        let model = HeadModelWireTestsHelpers.model(client)
        await model.panelOpened()
        client.setModel = .lost(effect: "effect-1")
        client.settled = .success(try HeadModelWireTestsHelpers.setModelBody("changed"))
        var seen: [CreaturePanelModel.PickStatus] = []
        model.onChange = { seen.append(model.status) }
        await model.choose(HeadModelPick(provider: "anthropic", model: "claude-opus-5-5", variant: "medium", serviceTier: "fast"))
        #expect(client.setModelCalls == 1, "never resent")
        #expect(client.settledEffects == ["effect-1"])
        #expect(seen.contains(.checking))
        #expect(model.status == .idle)
        #expect(model.note == nil)
    }

@Test func aLostReplyRecordedAsRefusedIsWorded() async throws {
        let client = HeadModelFakeClient()
        client.details = try HeadModelWireTestsHelpers.detailsBody("details-runner-head")
        let model = HeadModelWireTestsHelpers.model(client, computerName: "Studio")
        await model.panelOpened()
        client.setModel = .lost(effect: "effect-2")
        client.settled = .failure(ManagementCallError(message: "x", code: "operator_required"))
        await model.choose(HeadModelPick(provider: "anthropic", model: "claude-opus-5-5", variant: "medium", serviceTier: "fast"))
        #expect(client.setModelCalls == 1)
        #expect(model.status == .failed("Only the person who runs Studio can change a Fonso's model."))
    }

@Test func aLostReplyThatNeverSettlesReadsTheHeadBack() async throws {
        let client = HeadModelFakeClient()
        client.details = try HeadModelWireTestsHelpers.detailsBody("details-runner-head")
        let model = HeadModelWireTestsHelpers.model(client)
        await model.panelOpened()
        client.setModel = .lost(effect: "effect-3")
        client.settled = .failure(FedSettledOutcomeError.timedOut)
        let before = client.detailsReads
        await model.choose(HeadModelPick(provider: "openai", model: "gpt-6.1-sol", variant: "high", serviceTier: "fast"))
        #expect(client.setModelCalls == 1, "never resent blind")
        #expect(client.detailsReads == before + 1)
        #expect(model.status == .failed(HeadModelFailure.notKnownYet))
    }

@Test func aRefusalIsWordedAndTheHeadKeepsItsModel() async throws {
        let client = HeadModelFakeClient()
        client.details = try HeadModelWireTestsHelpers.detailsBody("details-runner-head")
        let model = HeadModelWireTestsHelpers.model(client)
        await model.panelOpened()
        let refusal = try #require(try HeadModelWireTestsHelpers.setModelSample("refused-unsupported-model")["reply"] as? [String: Any])
        client.setModel = .refused(try Self.moduleRefusal(refusal))
        await model.choose(HeadModelPick(provider: "anthropic", model: "missing-model", variant: "medium", serviceTier: "fast"))
        #expect(model.status == .failed("This Fonso can't run that model, so it keeps its current one."))
        #expect(client.settledEffects.isEmpty, "a refusal is the answer, not a lost reply")
    }

@Test(arguments: [
        ("agent_move_frozen", "Lark is moving to another computer. Try again once the move is done."),
        ("agent_move_released", "Lark has moved to another computer."),
    ], [false, true])
    func aFonsoOnTheMoveIsWorded(_ refusal: (code: String, words: String), replyLost: Bool) async throws {
        let client = HeadModelFakeClient()
        client.details = try HeadModelWireTestsHelpers.detailsBody("details-runner-head")
        let model = CreaturePanelModel(
            client: client, agentID: "agent_11111111", harness: "opencode2", session: "s", runner: { nil }, modelNames: nil,
            fonsoName: { $0 == "agent_11111111" ? "Lark" : nil })
        await model.panelOpened()
        let failure = FedFailure.moduleError(code: refusal.code, message: "text no page may show")
        client.setModel = replyLost ? .lost(effect: "effect-4") : .refused(failure)
        client.settled = .failure(failure)
        await model.choose(HeadModelPick(provider: "anthropic", model: "claude-opus-5-5", variant: "medium", serviceTier: "fast"))
        #expect(model.status == .failed(refusal.words))
        #expect(client.setModelCalls == 1)
    }

    /// The picker reads routing's list for the head's runner and harness,
    /// and keeps it for the panel's life.
    @Test func thePickerReadsChoicesForTheHeadsRunnerAndHarness() async throws {
        let client = HeadModelFakeClient()
        client.details = try HeadModelWireTestsHelpers.detailsBody("details-runner-head")
        let pair = try HeadModelSamples.object(HeadModelSamples.choicesFolder.appendingPathComponent("harness-runner-wide.json"))
        let reply = try #require(pair["reply"] as? [String: Any])
        client.choices = try JSONSerialization.data(withJSONObject: try #require(reply["result"]))
        let model = HeadModelWireTestsHelpers.model(client)
        #expect(model.content.modelCaption == .pending, "the caption's room is kept before anything is read")
        await model.panelOpened()
        #expect(client.choicesReads == 1, "the panel reads the list as it opens, for a head that can switch")
        #expect(model.content.modelCaption == .none, "the current model is unique and on a subscription")
        await model.pickerOpened()
        #expect(client.choicesReads == 1, "the picker reuses the answer of this opening")
        #expect(client.choicesParams?["runner_module"] as? String == "thalamus-harness")
        #expect(client.choicesParams?["harness"] as? String == "opencode2")
        #expect(model.choices.count == 3)
        #expect(model.choicesStatus == .read)
        client.choices = nil
        await model.panelOpened()
        #expect(client.choicesReads == 2, "the next opening reads again")
        #expect(model.choices.count == 3, "a failed read keeps the last list")
    }

    // MARK: - Helpers

    /// A sample refusal as the transport throws it for a module's error
    /// frame: its code, message and detail.
    static func moduleRefusal(_ reply: [String: Any]) throws -> FedFailure {
        let detail = try (reply["detail"] as? [String: String]).map {
            FedJSONValue.object(try FedJSONObject.snapshot($0))
        }
        return FedFailure.moduleError(
            code: reply["code"] as? String ?? "", message: reply["message"] as? String ?? "", detail: detail)
    }
}
