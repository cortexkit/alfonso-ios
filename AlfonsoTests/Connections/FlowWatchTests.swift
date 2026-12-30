import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The rule by which the frames of a flow watch become the list, on the
/// recorded frames as the connection hands them over.
struct FlowWatchStateTests {
    private static func frame(_ name: String, _ change: ((inout [String: Any]) -> Void)? = nil) throws -> Data {
        var data = try FlowSamples.data(name, in: FlowSamples.watch)
        if let change {
            var root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            change(&root)
            data = try JSONSerialization.data(withJSONObject: root)
        }
        return handedOver(data)
    }

    private static func handedOver(_ data: Data) -> Data {
        FedManagementWatch.normalised(data, verbatim: FedManagementClient.verbatimReplyOperations
            .contains(FedOperation.flowOverviewWatch.rawValue))
    }

    private static func shown(_ step: FlowWatchState.Step) throws -> (list: FlowOverview, named: [String]) {
        guard case let .show(list, named) = step else {
            Issue.record("expected a list, got \(step)")
            throw CancellationError()
        }
        return (list, named.map(\.flowId))
    }

    @Test func theRecordedFramesOfOneWatchBecomeItsLists() throws {
        var state = FlowWatchState()
        let opened = try Self.shown(state.receive(try Self.frame("snapshot.json")))
        let first = ["flow-a", "flow-b", "flow-c", "flow-watch-synthetic", "flow-x", "flow-y", "flow-z"]
        #expect(opened.list.flows.map(\.flowId) == first && opened.named == first)
        #expect(opened.list.removedCount == 0 && opened.list.asOfMs == 1_777_593_600_000)
        #expect(opened.list.flows.allSatisfy { $0.allowedActions == [.pause, .uninstall] })

        let changed = try Self.shown(state.receive(try Self.frame("changes.json")))
        #expect(changed.list.flows.map(\.flowId)
                == ["flow-a", "flow-c", "flow-new", "flow-watch-synthetic", "flow-x", "flow-y", "flow-z"])
        #expect(changed.named == ["flow-new", "flow-watch-synthetic"])
        #expect(changed.list.flows.first { $0.flowId == "flow-watch-synthetic" }?.lastRun
                == FlowLastRun(atMs: 1_777_593_601_000, outcome: "succeeded"))
        #expect(changed.list.flows.first == opened.list.flows.first, "a row that no frame named changed")
        #expect(changed.list.removedCount == 1 && changed.list.asOfMs == 1_777_593_603_000)

        let whole = try Self.shown(state.receive(try Self.frame("fallback-snapshot.json")))
        #expect(whole.list.flows.count == 7 && whole.list.flows.first?.title == "Renamed synthetic flow")
    }

    @Test func changesOnAnotherBaseAreNeverApplied() throws {
        var fresh = FlowWatchState()
        #expect(try fresh.receive(try Self.frame("changes.json")) == .openAnew)

        var state = FlowWatchState()
        _ = try state.receive(try Self.frame("snapshot.json"))
        #expect(try state.receive(try Self.frame("changes.json") { $0["base"] = "another" }) == .openAnew)
        #expect(try state.receive(try Self.frame("changes.json")) == .openAnew, "a frame was applied after one that was missing")
        #expect(try Self.shown(state.receive(try Self.frame("snapshot.json"))).list.flows.count == 7)
    }

    @Test func aHintAsksForTheListAndNothingBuildsOnIt() throws {
        var state = FlowWatchState()
        _ = try state.receive(try Self.frame("snapshot.json"))
        let hint = Self.handedOver(Data(#"{"frame":"hint","digest":"h"}"#.utf8))
        #expect(try state.receive(hint) == .readList)
        #expect(try state.receive(try Self.frame("changes.json") { $0["base"] = "h" }) == .openAnew)
    }

    @Test func aFrameThatCantBeReadIsRefusedWhole() throws {
        var state = FlowWatchState()
        for text in [#"{"frame":"later","digest":"d"}"#, #"{"frame":"snapshot","digest":"d"}"#, "nonsense"] {
            #expect(throws: (any Error).self) { try state.receive(Data(text.utf8)) }
        }
    }

    /// A watch opened without `changes` sends whole lists.
    @Test func theOlderFormsFramesReadTheSameWay() throws {
        let root = try #require(try JSONSerialization.jsonObject(
            with: FlowSamples.data("overview-watch.json", in: FlowSamples.folder)) as? [String: Any])
        var state = FlowWatchState()
        for (frame, icon) in [("snapshot", "bell"), ("changed", "eye")] {
            let body = try JSONSerialization.data(withJSONObject: #require(root[frame]))
            let list = try Self.shown(state.receive(Self.handedOver(body))).list
            #expect(list.flows.first { $0.template != nil }?.icon == icon)
        }
    }

    @Test func aRowThatCantBeReadIsCountedUntilItIsReadableOrGone() throws {
        var state = FlowWatchState()
        _ = try state.receive(try Self.frame("snapshot.json"))
        func changes(base: String, digest: String, flows: [[String: Any]], gone: [String] = []) throws -> Data {
            try Self.frame("changes.json") { $0.merge(["base": base, "digest": digest, "flows": flows, "gone": gone]) { $1 } }
        }
        let first = "170d25315febeb58b640ad2cab8dc3f47e6fb8b6fd75dfa74292eab0901de97a"
        let odd = try Self.shown(state.receive(try changes(base: first, digest: "2", flows: [
            ["flow_id": "flow-a", "state": 1], ["flow_id": "flow-b", "state": ["odd": true]]])))
        #expect(odd.list.unreadable == 2 && odd.list.flows.count == 5, "a row was shown as it was before it changed")
        let better = try Self.shown(state.receive(try changes(base: "2", digest: "3", flows: [
            ["flow_id": "flow-a", "state": "enabled"]], gone: ["flow-b"])))
        #expect(better.list.unreadable == 0 && better.list.flows.count == 6)
    }

    @Test func oneUnreadableRowDoesntCostTheList() throws {
        let body = FlowComputer.overview([FlowComputer.flow("a"), ["flow_id": "b", "state": 1], ["title": "no id"], FlowComputer.flow("c")])
        let reply = try JSONSerialization.data(withJSONObject: ["result": JSONSerialization.jsonObject(with: body)])
        let list = try JSONDecoder().decode(FlowOverview.self, from: FedManagementClient.decodeReply(
            body: reply, method: FedOperation.flowOverview.rawValue))
        #expect(list.flows.map(\.flowId) == ["a", "c"] && list.unreadable == 2)
        #expect(FlowPresentation.unreadable(1, computerName: "studio") == "1 on studio can't be read.")
    }

    @Test func theRecordedRefusalsKeepTheirCodes() throws {
        for (file, code) in [("refusal-changes-not-boolean", "invalid_params"), ("refusal-changes-with-include-removed", "invalid_params"),
                             ("refusal-only-removed", "invalid_params"), ("refusal-watch-limit-reached", "watch_limit_reached")] {
            let error = try FlowSamples.refusal(file + ".json", method: .flowOverviewWatch, in: FlowSamples.watch)
            #expect(error.managementCode == code, "\(file)")
            #expect(FlowRefusal.isUnknownParameter(error) == (code == "invalid_params"))
        }
    }
}

/// When the model watches, reads, and falls back.
@MainActor
struct FlowWatchModelTests {
    private func sample(_ name: String) throws -> ManagementWatchEvent {
        .notice(try FlowSamples.data(name, in: FlowSamples.watch))
    }

    private func model(_ computer: FlowComputer) -> FlowsModel {
        let model = FlowsModel(computers: [.init(id: "studio", name: "studio", client: computer)])
        // No regular read comes while a test looks.
        model.sleep = { _ in try? await Task.sleep(for: .seconds(600)) }
        return model
    }

    private func ids(_ model: FlowsModel) -> [String] { model.served["studio"]?.overview?.flows.map(\.flowId) ?? [] }

    private func isTrue(_ value: (any Sendable)?) -> Bool { value as? Bool == true }

    @Test func theWatchBringsTheListAndItsChangesWithoutAnyRead() async throws {
        let computer = FlowComputer()
        let watch = ScriptedWatch([try sample("snapshot.json")])
        await computer.open(.success(watch))
        let model = model(computer)
        model.setInView(true)
        #expect(await WatchTestSupport.eventually { ids(model).count == 7 })
        #expect(model.watched == ["studio"])
        watch.send(try sample("changes.json"))
        #expect(await WatchTestSupport.eventually { ids(model).contains("flow-new") })
        #expect(!ids(model).contains("flow-b") && model.unfilteredOverviews["studio"]?.removedCount == 1)
        #expect(model.offersUninstall(try #require(model.lists.first?.flows.first), computerID: "studio"))
        await WatchTestSupport.settle()
        #expect(await computer.overviewCalls.isEmpty, "a watched list was read as well")
        let params = try #require(await computer.watchCalls.first)
        #expect(params.count == 1 && isTrue(params["changes"]))

        // A page over the list takes over, then nothing of the flows shows.
        let child = NSObject()
        model.setInView(true, page: ObjectIdentifier(child))
        model.setInView(false)
        await WatchTestSupport.settle()
        #expect(!watch.readerStopped && !watch.cancelCalled, "the watch ended while a page of the flows still showed")
        model.setInView(false, page: ObjectIdentifier(child))
        #expect(await WatchTestSupport.eventually { watch.readerStopped || watch.cancelCalled })
        #expect(model.watched.isEmpty && ids(model).count == 7, "what was read stays for the next visit")
    }

    @Test func aFilterGoesAlongAndAgentsOfOtherComputersArentWatched() async throws {
        let computer = FlowComputer()
        await computer.open(.success(ScriptedWatch([try sample("snapshot.json")])))
        let model = model(computer)
        model.setFilter(.agent(id: "agent_a", computerID: "studio"))
        model.setInView(true)
        #expect(await WatchTestSupport.eventually { ids(model).count == 7 })
        let params = try #require(await computer.watchCalls.first)
        #expect(params.count == 2 && isTrue(params["changes"]) && params["agent_id"] as? String == "agent_a")
        #expect(model.unfilteredOverviews.isEmpty, "a filtered list was kept as the whole one")
        model.setInView(false)
    }

    @Test func anOlderComputerIsAskedInItsFormAndThatIsRemembered() async throws {
        let computer = FlowComputer()
        let refused = ScriptedWatch([WatchTestSupport.ended("module_error", code: "invalid_params")])
        let whole = ScriptedWatch([try sample("snapshot.json")])
        await computer.open(.success(refused), .success(whole), .success(ScriptedWatch([try sample("fallback-snapshot.json")])))
        let model = model(computer)
        model.setInView(true)
        #expect(await WatchTestSupport.eventually { ids(model).count == 7 })
        #expect(await computer.watchCalls.map(\.count) == [1, 0])
        model.setInView(false)
        model.setInView(true)
        #expect(await WatchTestSupport.eventually { ids(model).contains("flow-new") })
        #expect(await computer.watchCalls.map(\.count) == [1, 0, 0], "the computer was asked again for what it doesn't know")
        #expect(await computer.overviewCalls.isEmpty)
        model.setInView(false)
    }

    @Test(arguments: ["watch_limit_reached", "not_permitted"])
    func aRefusedWatchLeavesTheListToBeRead(code: String) async throws {
        let computer = FlowComputer()
        await computer.serve(FlowComputer.overview([FlowComputer.flow("read")]))
        await computer.open(.success(ScriptedWatch([WatchTestSupport.ended("module_error", code: code)])),
                            .success(ScriptedWatch()))
        let model = model(computer)
        model.setInView(true)
        #expect(await WatchTestSupport.eventually { ids(model) == ["read"] })
        await WatchTestSupport.settle()
        #expect(await computer.watchCalls.count == 1, "a refused watch was tried again by itself")
        #expect(await computer.overviewCalls.count == 1)
        #expect(model.watched.isEmpty)
        model.setInView(false)
    }

    @Test func aMissingFrameOpensTheWatchAnewAndKeepsTheList() async throws {
        let computer = FlowComputer()
        let first = ScriptedWatch([try sample("snapshot.json")])
        let second = ScriptedWatch()
        await computer.open(.success(first), .success(second))
        let model = model(computer)
        model.setInView(true)
        #expect(await WatchTestSupport.eventually { ids(model).count == 7 })
        first.send(.notice(Data(#"{"frame":"changes","base":"x","digest":"y","as_of_ms":1,"flows":[],"gone":["flow-a"]}"#.utf8)))
        #expect(await WatchTestSupport.eventually { await computer.watchCalls.count == 2 })
        #expect(first.cancelCalled && ids(model).contains("flow-a"))
        second.send(try sample("fallback-snapshot.json"))
        #expect(await WatchTestSupport.eventually { ids(model).contains("flow-new") })
        #expect(await computer.overviewCalls.isEmpty)
        model.setInView(false)
    }

    @Test func hintsReadTheListButNotOneAfterTheOther() async throws {
        let computer = FlowComputer()
        await computer.serve(FlowComputer.overview([FlowComputer.flow("read")]))
        let hint = WatchTestSupport.notice(["frame": "hint", "digest": "h"])
        let watch = ScriptedWatch([hint])
        await computer.open(.success(watch))
        let model = model(computer)
        model.setInView(true)
        #expect(await WatchTestSupport.eventually { ids(model) == ["read"] })
        for _ in 0..<3 { watch.send(hint) }
        await WatchTestSupport.settle()
        #expect(await computer.overviewCalls.count == 1, "hints in a row each read the list")
        #expect(FlowWatches.hintGap == .seconds(10))
        model.setInView(false)
    }

    @Test func aPausedRowStandsUntilAFrameNamesIt() async throws {
        let computer = FlowComputer()
        let watch = ScriptedWatch([try sample("snapshot.json")])
        await computer.open(.success(watch))
        await computer.answer(.flowDisable, with: .success(Data(#"{"flow_id":"flow-x","state":"disabled","changed":true}"#.utf8)))
        let model = model(computer)
        model.setInView(true)
        #expect(await WatchTestSupport.eventually { ids(model).count == 7 })
        let controls = model.controls(flowID: "flow-x", computerID: "studio")
        let tap = Task { await controls.change(.pause) }
        #expect(await WatchTestSupport.eventually { controls.row()?.state == "disabled" })
        #expect(controls.underway == nil)

        // This frame names other rows, and holds the paused one as it was before.
        watch.send(try sample("changes.json"))
        #expect(await WatchTestSupport.eventually { ids(model).contains("flow-new") })
        #expect(controls.row()?.state == "disabled", "a frame about other flows turned the page back")

        watch.send(try sample("fallback-snapshot.json"))
        #expect(await WatchTestSupport.eventually { controls.row()?.state == "enabled" })
        #expect(await computer.overviewCalls.isEmpty)
        tap.cancel()
        await tap.value
        model.setInView(false)
    }

    @Test func aWatchThatStaysSilentAfterAPauseIsCheckedByARead() async throws {
        let computer = FlowComputer()
        await computer.serve(FlowComputer.overview([FlowComputer.flow("flow-x")]))
        await computer.open(.success(ScriptedWatch([try sample("snapshot.json")])))
        await computer.answer(.flowDisable, with: .success(Data(#"{"flow_id":"flow-x","state":"disabled","changed":true}"#.utf8)))
        let model = model(computer)
        model.changePatience = .milliseconds(1)
        model.setInView(true)
        #expect(await WatchTestSupport.eventually { ids(model).count == 7 })
        await model.change(.pause, flowID: "flow-x", computerID: "studio")
        #expect(model.lists.first?.flows.map(\.state) == ["enabled"])
        #expect(await computer.overviewCalls.count == 1)
        model.setInView(false)
    }

    @Test func removedFlowsAreReadAloneWhereTheComputerKnowsThat() async throws {
        let newer = FlowComputer()
        await newer.serve(try FlowSamples.served("overview-only-removed.json", method: .flowOverview, in: FlowSamples.watch))
        let older = FlowComputer()
        await older.refuseKeys(["only_removed"])
        await older.serve(try FlowSamples.served("overview-copies-and-removed.json", method: .flowOverview, in: FlowSamples.folder))
        let forms = FlowOlderForms()
        let removed = RemovedFlowsModel(computers: [.init(id: "newer", name: "newer", client: newer), .init(id: "older", name: "older", client: older)],
                                        counts: ["newer": 2, "older": 2], older: forms)
        await removed.loadFirstPages()
        #expect(removed.sections.map { $0.rows.map(\.flow.flowId) } == [["flow-c"], ["phone-removed-newer"]])
        #expect(removed.sections.allSatisfy { $0.cursor != nil && !$0.failed })
        await removed.loadPage("older")
        #expect(await older.overviewCalls.map { Set($0.keys) } == [
            ["only_removed", "removed_limit"], ["include_removed", "removed_limit"],
            ["include_removed", "removed_limit", "removed_cursor"]])
        let request = try #require(await newer.overviewCalls.first)
        #expect(request.count == 2 && isTrue(request["only_removed"]) && request["removed_limit"] as? Int == 50)

        #expect(!forms.readsOnlyRemoved("older") && forms.readsOnlyRemoved("newer"))
        forms.sessionEnded("older")
        #expect(forms.readsOnlyRemoved("older"), "a new session may come from a newer version")
    }
}
