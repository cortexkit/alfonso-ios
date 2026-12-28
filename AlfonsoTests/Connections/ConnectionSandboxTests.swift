import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ConnectionSandboxTests {
fileprivate typealias Wire = LocalMCPSandboxWire

@Test func adapterRequestsUseTheRecordedMethodAndAnEmptyBody() throws {
        let list = try ConnectionSandboxTestsHelpers.sample("list-request.json")
        let phone = try ConnectionSandboxTestsHelpers.sample("list-request-method.json")
        let watch = try ConnectionSandboxTestsHelpers.sample("watch-request.json")
        let listObject = try ConnectionSandboxTestsHelpers.object(list)
        let phoneObject = try ConnectionSandboxTestsHelpers.object(phone)
        let watchObject = try ConnectionSandboxTestsHelpers.object(watch)
        #expect(listObject["op"] as? String == Wire.list)
        #expect(phoneObject["method"] as? String == Wire.list)
        #expect(watchObject["op"] as? String == Wire.watch)
        let empty = try #require(phoneObject["params"] as? [String: Any])
        #expect(empty.isEmpty)
        for operation in [Wire.list, Wire.watch] {
            let body = try SandboxComputer.wireBody(method: operation, params: [:])
            #expect(body == Data("{}".utf8))
        }
    }

@Test func recordedListsDecodeThroughTheAdapterRoute() async throws {
        let computer = SandboxComputer("home", reply: .body(try ConnectionSandboxTestsHelpers.sample("list.json")))
        let client = try #require(LocalMCPSandboxClient(client: computer))
        let answer = try await client.list()
        let list = try #require(answer)
        #expect(!list.hasUnreadableRows)
        #expect(list.rows.map(\.id) == ["mcp:issue-tracker", "mcp:notes", "mcp:old-calendar", "mcp:scratchpad"])
        #expect(list.rows.map(\.status.state) == ["running", "ready", "disabled", "refused"])
        #expect(list.rows[0].can?.reads == 2 && list.rows[0].can?.writes == 1)
        #expect(list.rows[0].can?.highestRisk == "destructive")
        #expect(list.rows[1].access?.effective == "folders_internet")
        #expect(list.rows[1].access?.folders == ["/Users/sam/Projects/notes", "/Users/sam/Projects/journal"])
        #expect(list.rows[0].access?.workingFolder == nil)
        #expect(list.rows[3].access?.workingFolder == "/Users/sam/Projects/scratch")
        #expect(list.rows[3].status.reason == "cwd_outside_folders")
        #expect(list.accessChoices?.map(\.available) == [true, true, true])
        let notice = try JSONDecoder().decode(Wire.Notice.self, from: ConnectionSandboxTestsHelpers.sample("watch-notice.json"))
        #expect(notice.kind == "changed" && notice.seq == 1)
        #expect(notice.epoch == "cccccccccccccccccccccccccccccccc")
        #expect(list.version == notice.version)

        await computer.setReply(.body(try ConnectionSandboxTestsHelpers.sample("list-no-servers.json")))
        let empty = try await client.list()
        #expect(empty?.rows.isEmpty == true && empty?.hasUnreadableRows == false)
        #expect(empty?.accessChoices?.map(\.available) == [false, false, true])
        #expect(empty?.accessChoices?.first?.reason == "bubblewrap_missing")

        await computer.setReply(.body(try ConnectionSandboxTestsHelpers.sample("list-windows.json")))
        let windows = try await client.list()
        #expect(windows?.rows.first?.access?.workingFolder == #"C:\Users\sam\Projects\tracker"#)
        #expect(windows?.rows.last?.status.reason == "access_unavailable")
        #expect(windows?.accessChoices?.first?.reason == "windows_runs_as_you")

        await computer.setReply(.refusal(try ConnectionSandboxTestsHelpers.sample("caller-refused.json")))
        #expect(try await client.list() == nil)
    }

@Test func unknownWordsAndAnUnreadableRowPreserveReadableNeighbors() async throws {
        let body = Data(#"""
        {"version":"opaque","watch":true,"rows":[
          {"id":"mcp:alpha","status":{"state":"future_state","reason":"future_status_reason"},
           "access":{"effective":"future_access","folders":[]},"can":{"reads":0,"writes":1,"highestRisk":"future_risk"}},
          {"id":"mcp:broken","status":false},
          {"id":"mcp:omega","status":{"state":"ready"}}
        ],"access_choices":[{"access":"future_access","available":false,"reason":"future_choice_reason"}]}
        """#.utf8)
        let computer = SandboxComputer("home", reply: .body(body))
        let client = try #require(LocalMCPSandboxClient(client: computer))
        let answer = try await client.list()
        let list = try #require(answer)
        #expect(list.hasUnreadableRows)
        #expect(list.rows.map(\.id) == ["mcp:alpha", "mcp:omega"])
        let alpha = try #require(list.rows.first)
        #expect(alpha.status.state == "future_state")
        #expect(alpha.status.reason == "future_status_reason")
        #expect(alpha.access?.effective == "future_access")
        #expect(alpha.can?.highestRisk == "future_risk")
        #expect(list.accessChoices?.first?.reason == "future_choice_reason")
        #expect(list.rows.last?.access == nil)
    }

@Test func vaultAndAdapterListsKeepSeparateRoutesAndCatalogAnswers() async throws {
        let computer = SandboxComputer("home", reply: .body(try ConnectionSandboxTestsHelpers.sample("list.json")))
        let vault = SignInsClient(client: computer)
        let adapter = try #require(LocalMCPSandboxClient(client: computer))
        #expect(try await vault.list().rows.map(\.id) == ["apikey:example"])
        #expect(try await adapter.list()?.rows.first?.id == "mcp:issue-tracker")
        #expect(await computer.listModules == ["claustrum", "mcp-stdio-adapter"])

        await computer.setAvailability(vault: true, adapter: false)
        #expect(await computer.isOperationAvailable(Wire.list))
        #expect(try await adapter.list() == nil)
        #expect(await computer.listModules.count == 2)

        await computer.setAvailability(vault: false, adapter: true)
        #expect(await computer.isOperationAvailable(Wire.list) == false)
        #expect(try await adapter.list()?.rows.first?.id == "mcp:issue-tracker")
        #expect(await computer.listModules.last == "mcp-stdio-adapter")
        #expect(await computer.listProbeModules == ["mcp-stdio-adapter", "claustrum", "mcp-stdio-adapter",
                                                    "claustrum", "mcp-stdio-adapter"])
    }
}

@MainActor
extension ConnectionSandboxTests {
    @Test func onlyTheRequestedLocalPageReadsFromItsOwnComputer() async throws {
        let home = SandboxComputer("home", reply: .body(try ConnectionSandboxTestsHelpers.sample("list.json")))
        let office = SandboxComputer("office", reply: .body(try ConnectionSandboxTestsHelpers.sample("list-windows.json")), kind: "local")
        let remote = SandboxComputer("remote", reply: .body(try ConnectionSandboxTestsHelpers.sample("list.json")), kind: "remote")
        let (model, first) = try await Self.open([home, office, remote], selecting: home)
        defer { model.close() }
        #expect(model.sandboxState(for: first) == .notOffered)
        #expect(await home.listModules.isEmpty)
        #expect(await home.watchModules.isEmpty)

        model.openSandbox(for: first)
        try await readTestProgress { Self.facts(model, first)?.status.state == "ready" }
        #expect(Self.facts(model, first)?.access.workingFolder == "/Users/sam/Projects/notes")
        #expect(await office.listModules.isEmpty)

        let second = try await Self.show(office, in: model)
        #expect(model.sandboxState(for: first) == .notOffered)
        model.openSandbox(for: second)
        try await readTestProgress { Self.facts(model, second)?.status.state == "refused" }
        #expect(Self.facts(model, second)?.access.workingFolder == #"C:\Users\sam\Projects\notes"#)
        #expect(await home.listModules == ["mcp-stdio-adapter"])
        #expect(await office.listModules == ["mcp-stdio-adapter"])

        let third = try await Self.show(remote, in: model)
        model.openSandbox(for: third)
        await WatchTestSupport.settle()
        #expect(model.sandboxState(for: third) == .notOffered)
        #expect(await remote.listProbeModules.isEmpty)
    }

    @Test func leavingThePageDropsALateReadAndReopeningReadsAgain() async throws {
        let home = SandboxComputer("home", reply: .body(try ConnectionSandboxTestsHelpers.sample("list.json")))
        let gate = ConnectionLatch()
        await home.holdNextRead(gate)
        defer { Task { await gate.release() } }
        let (model, first) = try await Self.open([home], selecting: home)
        defer { model.close() }
        model.openSandbox(for: first)
        try await readTestProgress { await home.listModules.count == 1 }
        let oldRead = try #require(model.sandboxReadInProgress)
        #expect(model.sandboxState(for: first) == .loading)

        model.leaveDetails()
        #expect(oldRead.isCancelled)
        #expect(model.sandboxState(for: first) == .notOffered)
        await home.setReply(.body(try ConnectionSandboxTestsHelpers.sample("list-windows.json")))
        let reopened = try await Self.show(home, in: model)
        #expect(reopened != first)
        model.openSandbox(for: reopened)
        try await readTestProgress { Self.facts(model, reopened)?.status.state == "refused" }
        await gate.release()
        await oldRead.value
        #expect(await home.listModules.count == 2)
        #expect(Self.facts(model, reopened)?.status.state == "refused")
        #expect(model.sandboxState(for: first) == .notOffered)
    }

    @Test func watchNoticesTriggerReadsAndFailedRefreshClearsTheLastFacts() async throws {
        let notice = try ConnectionSandboxTestsHelpers.sample("watch-notice.json")
        let home = SandboxComputer("home", reply: .body(try ConnectionSandboxTestsHelpers.sample("list.json")), offersWatch: true)
        let (model, page) = try await Self.open([home], selecting: home)
        defer { model.close() }
        model.openSandbox(for: page)
        try await readTestProgress { Self.facts(model, page)?.status.state == "ready" }
        try await readTestProgress { await home.openedWatch != nil }
        #expect(await home.watchModules == ["mcp-stdio-adapter"])
        let oldWatch = await home.openedWatch
        let watch = try #require(oldWatch)

        await home.setReply(.body(try ConnectionSandboxTestsHelpers.sample("list-windows.json")))
        watch.send(.notice(notice))
        try await readTestProgress { Self.facts(model, page)?.status.state == "refused" }
        let current = model.sandboxState(for: page)
        #expect(await home.listModules.count == 2)

        let gate = ConnectionLatch()
        await home.holdNextRead(gate)
        defer { Task { await gate.release() } }
        await home.setReply(.offline)
        model.refreshSandbox(for: page)
        try await readTestProgress { await home.listModules.count == 3 }
        let refresh = try #require(model.sandboxReadInProgress)
        #expect(model.sandboxState(for: page) == current)
        await gate.release()
        await refresh.value
        #expect(model.sandboxReadInProgress == nil)
        #expect(model.sandboxState(for: page) == .failed)

        model.closeSandbox(for: page)
        try await readTestProgress { watch.readerStopped }
        #expect(model.sandboxState(for: page) == .notOffered)
    }

    @Test func initialFailureCanRetryAndMissingAccessIsNotOffered() async throws {
        let home = SandboxComputer("home", reply: .offline)
        let (model, page) = try await Self.open([home], selecting: home)
        defer { model.close() }
        model.openSandbox(for: page)
        try await readTestProgress { model.sandboxState(for: page) == .failed }
        await home.setReply(.body(Data(#"{"version":"1","rows":[{"id":"mcp:notes","status":{"state":"ready"}}]}"#.utf8)))
        model.refreshSandbox(for: page)
        try await readTestProgress { model.sandboxState(for: page) == .notOffered }
        #expect(await home.listModules.count == 2)
    }

    private static func open(_ computers: [SandboxComputer], selecting computer: SandboxComputer) async throws
        -> (ConnectionsModel, ConnectionPresentation) {
        let model = ConnectionsModel()
        model.updateComputers(computers.map(\.source), accountID: "test-account")
        model.open()
        let page = try await show(computer, in: model)
        return (model, page)
    }

    private static func show(_ computer: SandboxComputer, in model: ConnectionsModel) async throws -> ConnectionPresentation {
        let key = ConnectionKey(computerID: computer.id, connectionID: "plugin-added__notes")
        model.show(key)
        try await readTestProgress { model.presentation?.key == key }
        return try #require(model.presentation)
    }

    private static func facts(_ model: ConnectionsModel, _ page: ConnectionPresentation) -> ConnectionSandboxState.Facts? {
        guard case .loaded(let facts) = model.sandboxState(for: page) else { return nil }
        return facts
    }
}
