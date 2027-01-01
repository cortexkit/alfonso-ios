import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

private let projectComputerIDs = ["studio-key": String(repeating: "a", count: 32), "atlas-key": String(repeating: "b", count: 32)]

private func projectComputerReply(_ vector: String) throws -> Data {
    let rows = try #require(JSONSerialization.jsonObject(with: hiringData("project-computers-v1", "\(vector).json")) as? [[String: Any]])
    let sample = try #require(rows.first)
    #expect(sample["op"] as? String == "project.computers")
    #expect((sample["request"] as? [String: Any])?.isEmpty == true)
    return try JSONSerialization.data(withJSONObject: #require(sample["reply"]))
}

private func projectComputers(_ vector: String) throws -> HiringWire.ProjectComputers {
    try JSONDecoder().decode(HiringWire.ProjectComputers.self, from:
        FedManagementClient.decodeReply(body: projectComputerReply(vector), method: FedOperation.projectComputers.rawValue))
}

/// Says whether it lets this phone hire, and answers nothing else.
private actor HiringProbe: ManagementClient {
    let offersHiring: Bool

    init(offersHiring: Bool) { self.offersHiring = offersHiring }

    func isOperationAvailable(_ method: String) async -> Bool { method == "agent.hire" && offersHiring }
    func call(method: String, params: [String: any Sendable]) async throws -> Data { throw URLError(.networkConnectionLost) }
}

private actor ProjectComputerReadProbe: ManagementClient {
    let reply: Data?
    let granted: Bool
    private(set) var reads = 0

    init(reply: Data?, granted: Bool = true) {
        self.reply = reply
        self.granted = granted
    }

    func isOperationAvailable(_ method: String) async -> Bool { method == "project.computers" && granted }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        reads += 1
        #expect(method == "project.computers")
        #expect(FedManagementClient.moduleSource(for: method).moduleID == "entorhinal")
        #expect(FedOperation(rawValue: method)?.isMutation == false)
        let body = try FedManagementClient.wireParams(params, harness: "ignored", sessionID: "ignored",
                                                     callerDirectory: "ignored", method: method).jsonData()
        #expect((try JSONSerialization.jsonObject(with: body) as? [String: Any])?.isEmpty == true)
        guard let reply else { throw ManagementCallError(message: "No reply") }
        return try FedManagementClient.decodeReply(body: reply, method: method)
    }
}

private actor RegisterOfferProbe: ManagementClient {
    let hasRegister: Bool
    init(hasRegister: Bool) { self.hasRegister = hasRegister }
    func isOperationAvailable(_ method: String) async -> Bool {
        method == FedOperation.agentHire.rawValue || (hasRegister && method == FedOperation.projectRegister.rawValue)
    }
    func call(method: String, params: [String: any Sendable]) async throws -> Data { throw URLError(.networkConnectionLost) }
}

struct HiringFormTests {
    @Test func hireSamplesDecodeWithLiveCamelization() throws {
        let samples = try hiringSamples()
        for key in samples.keys where key.hasPrefix("hire-") || key.hasPrefix("recheck-") {
            let reply = try #require(samples[key]?["reply"])
            let result = try JSONDecoder().decode(HiringWire.Reply.self, from: hiringResult(reply, method: .agentHire))
            #expect(["started", "failed", "refused", "abandoned"].contains(result.state), "\(key)")
            if result.state == "started" { #expect(result.agentId?.hasPrefix("agent_") == true, "\(key)") }
            if result.state == "failed" { #expect(HiringWords.failedRow(result.step) != nil, "\(key)") }
        }
        let reply = try #require(samples["hire-start-failed"]?["reply"])
        let result = try JSONDecoder().decode(HiringWire.Reply.self, from: hiringResult(reply, method: .agentHire))
        #expect(result.agentId == "agent_00000006")
        #expect(result.step == "d")
        #expect(result.code == "start_failed")
        let future = try JSONDecoder().decode(HiringWire.Reply.self, from: Data(#"{"state":"new_state","step":"g"}"#.utf8))
        #expect(HiringProgress.State(reply: future) == .unknown(future))
    }

    @Test func choiceReplyKeepsTheProducerTitleAndOpenSourceKind() throws {
        let reply = try #require(hiringSamples()["persona-choices-before-hire"]?["reply"])
        let values = try JSONDecoder().decode(HiringWire.Personas.self, from: hiringResult(reply, method: .agentPersonaChoices))
        let one = try #require(values.ordered.first)
        #expect(one.title == "SWE head")
        #expect(one.id == HiringWire.StandardPersona.package)
        #expect(one.selectable && one.isDefault == true)
        #expect(one.sourceLine == nil)
        let future = try JSONDecoder().decode(HiringWire.Personas.self, from: Data(#"{"choices":[{"id":"other","selectable":true,"title":"Other","source":{"kind":"future"}},{"id":"first","title":"First","selectable":false,"source":{"kind":"builtin"}}]}"#.utf8))
        #expect(future.ordered.map(\.id) == ["first", "other"])
        #expect(future.ordered.last?.source?.kind == "future")
        #expect(future.ordered.last?.sourceLine == nil)
    }

    @Test func catalogPublisherNoteUsesTheRecordedSourceAndKeepsTheTitle() throws {
        func choices(_ file: String) throws -> [HiringWire.Personas.Choice] {
            let sample = try #require(JSONSerialization.jsonObject(with: hiringData("agent-persona-v1", file)) as? [String: Any])
            let reply = try #require(sample["reply"])
            return try JSONDecoder().decode(HiringWire.Personas.self, from: hiringResult(reply, method: .agentPersonaChoices)).ordered
        }

        let titled = try choices("choices-catalog-titles.json")
        #expect(titled.map(\.title) == ["SWE head", "Catalog choice", "@cortexkit/persona-without-title", "Outside choice"])
        #expect(titled.map(\.sourceLine) == ["Built in.", nil, nil, "From @example."])
        let packageAsTitle = try #require(try choices("choices-catalog.json").last)
        #expect(packageAsTitle.title == "@example/persona")
        #expect(packageAsTitle.sourceLine == nil)

        let noPublisher = try JSONDecoder().decode(HiringWire.Personas.Choice.self, from:
            Data(#"{"id":"choice","title":"@example/persona","selectable":true,"source":{"kind":"catalog"}}"#.utf8))
        #expect(noPublisher.sourceLine == nil)
        let differentPublisher = try JSONDecoder().decode(HiringWire.Personas.Choice.self, from:
            Data(#"{"id":"@example/persona","title":"@example/persona","selectable":true,"source":{"kind":"catalog","package":"@other/persona"}}"#.utf8))
        #expect(differentPublisher.sourceLine == "From @other.")
    }

    @Test(arguments: ["hire-nonlocal-start-folder", "hire-project-without-local-folders"])
    func folderRefusalNamesOnlyTheChosenComputer(_ key: String) throws {
        let reply = try #require(hiringSamples()[key]?["reply"])
        let result = try JSONDecoder().decode(HiringWire.Reply.self, from: hiringResult(reply, method: .agentHire))
        #expect(result.state == "refused")
        #expect(result.code == "folder_not_on_this_computer")
        var words = HiringWords.Context(name: "Alfonso", harness: "OpenCode", model: "Example", head: nil, computerName: "Studio")
        #expect(HiringWords.refusal(result.code, in: words) == "The project folder isn’t on Studio. Choose a computer that has the folder.")
        for unknown in [nil, "", "Unnamed computer"] {
            words.computerName = unknown
            #expect(HiringWords.refusal(result.code, in: words) == "The project folder isn’t on Unnamed computer. Choose a computer that has the folder.")
        }
    }

    @Test func hireRefusalsNameTheSelectedComputer() {
        let context = HiringWords.Context(name: "Lark", harness: "OpenCode", model: "Example", head: nil, computerName: "Studio")
        #expect(HiringWords.refusal("caller_not_admitted", in: context) == "This app isn't allowed to hire on Studio.")
        #expect(HiringWords.refusal("hire_catalog_activation_pending", in: context) == "Its persona isn't active on Studio yet. Try again in a moment.")
        #expect(HiringWords.refusal("folder_missing", in: context) == "The project's folder can't be found on Studio.")
        #expect(HiringWords.refusal("rootless_workspace_unavailable", in: context) == "Its own working folder couldn't be made on Studio, so its first chat didn't start. Try again.")
        #expect(HiringWords.refusal("unknown_op", in: context) == "Who it reports to can't be set on Studio yet.")
    }

    @Test func recordedCatalogWorkspaceHeadHireRepliesDecode() throws {
        let samples = try hiringSamples("hire-persona-v1")
        let installed = try #require(samples["catalog-workspace-head-installed"]?["reply"])
        let started = try JSONDecoder().decode(HiringWire.Reply.self, from: hiringResult(installed, method: .agentHire))
        #expect(started.state == "started")
        #expect(started.agentId == "agent_00000003")
        let hires = try hiringSamples()
        for key in ["catalog-app-review", "catalog-workspace-head-install-pending", "catalog-workspace-head-install-started"] {
            let reply = try #require(hires[key]?["reply"])
            let receipt = try JSONDecoder().decode(HiringWire.Reply.self, from: hiringResult(reply, method: .agentHire))
            #expect(receipt.agentId == "agent_5f00000000000001" && receipt.code == nil)
            #expect(HiringProgress.State(reply: receipt) == .started)
        }
        // An older computer can still refuse a direct hire before the persona is installed.
        let legacy = ["result": ["state": "refused", "code": "workspace_head_persona_not_installed"]]
        let refused = try JSONDecoder().decode(HiringWire.Reply.self, from: hiringResult(legacy, method: .agentHire))
        #expect(refused.state == "refused" && refused.code == "workspace_head_persona_not_installed")
        #expect(HiringProgress.State(reply: refused) == .refused(code: "workspace_head_persona_not_installed", detail: nil, recorded: true))
    }

    /// Some refusals have causes that only the computer can tell apart. Its
    /// sentence is shown then, and never a bare code.
    @MainActor @Test func aHireSaysTheCauseThatTheComputerNames() {
        let words = HiringWords.Context(name: "Cedar", harness: "OpenCode 2", model: "Claude Opus", head: nil)
        let taken = "The project already has its first Fonso, head. Hire this one as a Fonso that reports to head."
        #expect(HiringWords.refusal("placement_taken", detail: taken, in: words) == taken)
        #expect(HiringWords.refusal("placement_taken", in: words) == "That place already has a Fonso in it.")
        #expect(HiringWords.refusal("start_failed", detail: "capability_unserved", in: words) == "Its first chat didn't start.")
        #expect(HiringWords.refusal("store_error", detail: taken, in: words) == "The hire couldn't be saved. Try again in a moment.")
        #expect(HiringWords.refusal("identity_refused", detail: "name_taken", in: words) == "Another Fonso in this workspace already has that name.")
        let failed = HiringWire.Reply(state: "failed", agentId: "agent_2", step: "d", code: "start_failed", detail: .string("Team rules doesn't answer right now."))
        let marks = HiringProgressSheet.marks(.failed(failed), words: words)
        #expect(marks.contains(.failed("Team rules doesn't answer right now.")))
    }

    @Test func pinnedInventoryDistinguishesApprovalAndAnUnsetFolder() throws {
        func inventory(_ folder: String, _ file: String, at index: Int) throws -> HiringWire.Inventory {
            let rows = try #require(JSONSerialization.jsonObject(with: hiringData(folder, file)) as? [[String: Any]])
            let reply = try #require(rows[index]["reply"])
            return try JSONDecoder().decode(HiringWire.Inventory.self, from: hiringResult(reply, method: .userScopeInventory))
        }
        let approved = try inventory("project-resolve-v1", "enumerate-workspace-approval.json", at: 0)
        #expect(approved.workspaces.map(\.usable) == [true, false, false])
        #expect(approved.workspaces[1].root == "/fixture/replaced")
        let created = try inventory("projects-place-v1", "create-workspace.json", at: 2)
        #expect(created.workspaces.first?.name == "Garden")
        #expect(created.workspaces.first?.root == nil)
        #expect(created.workspaces.first?.usable == false)
    }

    @Test func placeListUsesProjectHeadsButNotTheirHirees() throws {
        let body = try hiringData("fleet-status-v1", "response.reporting-tree.json")
        let reply = try FedManagementClient.decodeReply(body: Data("{\"result\":\(String(decoding: body, as: UTF8.self))}".utf8),
                                                         method: FedOperation.fleetStatus.rawValue)
        let fleet = try JSONDecoder().decode(HiringWire.Fleet.self, from: reply)
        let inventory = try JSONDecoder().decode(HiringWire.Inventory.self, from:
            Data(#"{"workspaces":[{"workspaceId":"workspace-ocean","name":"Ocean Lab","root":"/sea","approval":{"state":"approved"}}],"projects":[{"projectId":"project-reef","name":"Reef"}]}"#.utf8))
        let people = Dictionary(uniqueKeysWithValues: fleet.agents.map { ($0.agentId, HiringPerson(id: $0.agentId, name: "\($0.agentId.suffix(2))")) })
        let list = HiringPlace.assemble(fleet: fleet, inventory: inventory, people: people, projectNames: [:])
        #expect(list.map(\.name) == ["Reef", "Ocean Lab"])
        #expect(list.first?.head?.name == "05")
        guard case .workspace(_, let heads) = list.last?.kind else { Issue.record("Expected the workspace"); return }
        #expect(heads.map(\.name) == ["02", "03", "04"])
    }

    @Test func placesKeepTheHeadHolderAndEveryApprovedWorkspaceComputer() {
        let project = HiringPlace(kind: .project(id: "p", head: .init(id: "head", name: "MO")), name: "Project", folders: [])
        var off = HiringPlace(kind: .workspace(id: "w", heads: []), name: "Workspace", folders: [], enabled: false)
        let unapproved = [HiringPlaceList.Offer(place: off, computer: 0), .init(place: off, computer: 1)]
        off.enabled = true
        let names = ["Studio", "Office", "Desk"]
        let projects = [HiringPlaceList.Offer(place: project, computer: 0), .init(place: project, computer: 2)]
        let onlyOne = HiringPlaceList.listed(unapproved + projects + [.init(place: off, computer: 2)], holders: ["head": 2]) { names[$0] }
        #expect(onlyOne.map(\.computer) == [2, 2])
        #expect(onlyOne.map(\.place.name) == ["Project", "Workspace"])
        let unavailable = HiringPlaceList.listed(unapproved, holders: [:]) { names[$0] }
        #expect(unavailable.map(\.place.enabled) == [false])
        let multiple = HiringPlaceList.listed([unapproved[0], .init(place: off, computer: 1), .init(place: off, computer: 2)],
                                               holders: [:]) { names[$0] }
        #expect(multiple.map(\.computer) == [2, 1])
        #expect(multiple.map(\.place.isWorkspace) == [true, true])
    }

    // The added thisComputer field must not change which folders are listed. The picker
    // reads once per opening and doesn't subscribe to the separate watch operation.
    @Test(arguments: ["fleet", "old-member", "sharing-disabled"], ["", "-v1.1"])
    func projectComputerVectorsUseTheProductionReadRoute(_ vector: String, _ suffix: String) async throws {
        let client = ProjectComputerReadProbe(reply: try projectComputerReply(vector + suffix))
        let result = try #require(await HiringConnection(client: client).projectComputers())
        #expect(await client.reads == 1)
        switch vector {
        case "fleet":
            #expect(result.generation == 31)
            #expect(result.projects.map(\.projectId) == ["pj-field", "pj-plain"])
            #expect(result.projects.first?.computers.map(\.name) == ["Studio Mac", nil])
            #expect(result.projects.last?.computers.count == 1)
            #expect(result.workspaces.map(\.workspaceId) == ["wk-solo", "wk-studio"])
            #expect(result.workspaces.map { $0.computers.count } == [1, 2])
        case "old-member":
            #expect(result.generation == 24)
            #expect(result.projects.isEmpty && result.workspaces.isEmpty)
        default:
            #expect(result.generation == 3)
            #expect(result.projects.map(\.projectId) == ["pj-local"])
            #expect(result.projects.first?.computers.first?.name == nil)
            #expect(result.workspaces.isEmpty)
        }
    }

    @Test func missingOrUngrantableFactsAreOptional() async throws {
        let refused = ProjectComputerReadProbe(reply: try projectComputerReply("fleet"), granted: false)
        #expect(await HiringConnection(client: refused).projectComputers() == nil)
        #expect(await refused.reads == 0)
        let missing = ProjectComputerReadProbe(reply: nil)
        #expect(await HiringConnection(client: missing).projectComputers() == nil)
        #expect(await missing.reads == 1)
    }

    /// A computer that is off must not keep the others' places from the page.
    @MainActor @Test func placesStandThereWhileAnotherComputerIsStillAsked() async throws {
        let names = ["Desk", "Attic", "Workshop"]
        let connections = [true, true, false].map { HiringConnection(client: HiringProbe(offersHiring: $0)) }
        let place = HiringPlace(kind: .project(id: "garden", head: .init(id: "maple", name: "Maple")), name: "Garden", folders: [])
        let (attic, answersNow) = AsyncStream.makeStream(of: Void.self)
        let reading = HiringPlacesReading(connections: connections, places: { connection in
            if connection.client as AnyObject === connections[0].client as AnyObject { return [place] }
            for await _ in attic { break }
            return nil
        }, onChange: { _ in })
        try #require(await WatchTestSupport.eventually { reading.answers.count == 2 })
        #expect(reading.offers.map(\.place.name) == ["Garden"])
        let refused = "You can't hire a Fonso on Workshop from this phone. CortexKit may need an update there."
        #expect(reading.notes { names[$0] } == ["Asking Attic…", refused])
        answersNow.yield()
        try #require(await WatchTestSupport.eventually { reading.answers.count == 3 })
        #expect(reading.notes { names[$0] } == ["Attic didn't answer. Its projects are missing here.", refused])
    }

    @Test func aComputerWithoutANameIsCalledAsTheOthersKnowIt() throws {
        let reply = try projectComputers("fleet")
        let workspace = HiringPlace(kind: .workspace(id: "wk-studio", heads: []), name: "Studio", folders: [])
        func labels(_ names: [String?], ids: [String: String] = projectComputerIDs, facts: [Int: HiringWire.ProjectComputers]? = nil) -> HiringPlaceList.Locations {
            .init(paired: zip(["studio-key", "atlas-key"], names).map { .init(id: $0, name: $1) }, machineIDs: ids, replies: facts ?? [0: reply])
        }
        #expect(labels([nil, nil]).name(of: 0, at: workspace) == "Studio Mac")
        #expect(labels(["Lab", nil]).name(of: 0, at: workspace) == "Lab")
        let unknown = labels([nil, nil], facts: [:])
        #expect(unknown.name(of: 0, at: workspace) == "Unnamed computer")
        // Two pairings with one machine: nobody can say which of them is meant.
        let atlas = try #require(projectComputerIDs["atlas-key"])
        let twice = labels([nil, nil], ids: ["studio-key": atlas, "atlas-key": atlas])
        #expect(twice.name(of: 1, at: workspace) == "Unnamed computer")
    }

    @MainActor @Test func registrationNeverOffersAComputerWithoutThatWorkspace() async throws {
        let clients = [true, true, true, true, false].map(RegisterOfferProbe.init(hasRegister:))
        let connections = clients.map { HiringConnection(client: $0) }
        let names = ["Studio", "Attic", "Den", "Basement", "Office"]
        let reading = HiringPlacesReading(connections: connections, places: { connection in
            guard let index = clients.firstIndex(where: { $0 === connection.client as? RegisterOfferProbe }) else { return nil }
            let id = index == 1 ? "annex" : "home"
            return [.init(kind: .workspace(id: id, heads: []), name: id.capitalized, folders: [], enabled: false)]
        }, onChange: { _ in })
        try #require(await WatchTestSupport.eventually { !reading.isReading && reading.registering.count == 4 })
        #expect(reading.registrationComputers(for: .there("home"), preferred: 0, name: { names[$0] }) == [0, 3, 2])
        #expect(reading.registrationComputers(for: .there("home"), preferred: 1, name: { names[$0] }) == [3, 2, 0])
        #expect(reading.registrationComputers(for: .named("New room"), preferred: 0, name: { names[$0] }) == [0, 1, 3, 2])
        #expect(reading.registrationComputers(for: .unassigned, preferred: 0, name: { names[$0] }).isEmpty)
    }

    @Test func composedProposalRetainsItsWireShapeWhenEdited() throws {
        let row = try #require(hiringSamples("hire-persona-v1")["phone-pending-compose"]?["reply"])
        let result = try hiringResult(row, method: .askListPendingForUser)
        let asks = try #require(JSONSerialization.jsonObject(with: result) as? [[String: Any]])
        let ask = try #require(asks.first)
        let body = try #require(ask["hireDecision"])
        let read = try JSONDecoder().decode(HireDecisionRead.self, from: JSONSerialization.data(withJSONObject: ask))
        let decision = try #require(read.decision)
        let model = try #require(decision.model)
        let request = HiringWire.Request(requestKey: "same-key", name: "Edited", tag: try #require(decision.tag),
            placement: .init(try #require(decision.placement)), persona: try #require(decision.rawPersona),
            harness: try #require(decision.harness), model: .init(provider: model.provider, model: model.model), purpose: "Edited purpose",
            configuration: decision.rawConfiguration, proposal: read.ask.requestID, startFolder: decision.startFolder)
        let asSent = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? NSDictionary)
        let proposed = try #require(body as? NSDictionary)
        for key in ["tag", "placement", "persona", "harness", "model", "configuration", "start_folder"] {
            let actual = try #require(asSent[key] as? NSObject)
            #expect(actual == proposed[key] as? NSObject, "\(key)")
        }
        #expect(asSent["request_key"] as? String == "same-key")
        #expect(asSent["proposal"] as? String == "ask-persona-sample")
    }

    @MainActor @Test func eligibilityAndSuggestions() {
        let project = HiringPlace(kind: .project(id: "project", head: .init(id: "head", name: "MO")), name: "Project", folders: [])
        let workspace = HiringPlace(kind: .workspace(id: "workspace", heads: []), name: "Workspace", folders: [])
        #expect(HiringForm.suggestedName(for: project, knownNames: ["mo-2", "MO-3"]) == "MO-4")
        #expect(HiringForm.suggestedName(for: workspace, knownNames: []) == "")
        #expect(project.needsPurpose && !workspace.needsPurpose)
        #expect(!HiringForm.valid(name: "   ", purpose: "purpose", needsPurpose: false))
        #expect(!HiringForm.valid(name: "MO", purpose: "  ", needsPurpose: true))
        #expect(HiringForm.valid(name: "MO", purpose: "  ", needsPurpose: false))
        #expect(!HiringForm.valid(name: String(repeating: "a", count: 25), purpose: "purpose", needsPurpose: true))
        #expect(HiringForm.valid(name: "MO", purpose: String(repeating: "é", count: 500), needsPurpose: true))
        #expect(!HiringForm.valid(name: "MO", purpose: String(repeating: "e\u{301}", count: 251), needsPurpose: true))
    }

    /// The recorded list has a project that nobody leads, whose folder isn't approved, and the recorded ones without folders. The computer
    /// takes a project's first Fonso without `hire`, which is for a further one.
    @Test func aProjectThatNobodyLeadsCanGetItsFirstFonso() throws {
        func inventory(_ file: String) throws -> HiringWire.Inventory {
            let rows = try #require(JSONSerialization.jsonObject(with: hiringData("projects-place-v1.17", file)) as? [[String: Any]])
            let row = try #require(rows.last { ($0["request"] as? [String: Any])?["method"] as? String == "enumerate" })
            return try JSONDecoder().decode(HiringWire.Inventory.self, from: hiringResult(#require(row["reply"]), method: .userScopeInventory))
        }
        let listed = HiringPlace.assemble(fleet: nil, inventory: try inventory("list.json"), people: [:], projectNames: [:])
        let notes = try #require(listed.first { $0.name == "Field Notes" })
        #expect(notes.head == nil && !notes.enabled && notes.folders == ["/fixture/notes"] && notes.workspaceID == nil)
        let atlas = try #require(listed.first { $0.name == "Atlas" })
        #expect(atlas.enabled && atlas.workspaceID == "wk-studio" && !atlas.needsPurpose)
        #expect(try JSONSerialization.jsonObject(with: JSONEncoder().encode(atlas.placement(reportsTo: nil))) as? [String: String] == ["project_id": "pj-atlas"])

        let rootless = HiringPlace.assemble(fleet: nil, inventory: try inventory("rootless-projects.json"), people: [:], projectNames: [:])
        let garden = try #require(rootless.first { $0.name == "Garden Notes" })
        #expect(garden.enabled && garden.folders.isEmpty && garden.workspaceID == "wk-garden")
    }

    /// Two computers have the project's folder. One of them hasn't heard of the Fonso that leads it on the other.
    @Test func aProjectIsLedAsSoonAsOneComputerSaysSo() {
        let led = HiringPlace(kind: .project(id: "p", head: .init(id: "maple", name: "Maple")), name: "Garden", folders: ["/garden"], workspaceID: "home")
        let unled = HiringPlace(kind: .project(id: "p", head: nil), name: "Garden", folders: ["/garden"], workspaceID: "home")
        let choices = HiringChoices([.init(place: unled, computer: 0), .init(place: led, computer: 1)], holders: ["maple": 1])
        #expect(choices.projects.map(\.head?.name) == ["Maple"] && choices.projects.first?.seats.map(\.computer) == [1])
        let free = HiringChoices([.init(place: unled, computer: 0), .init(place: unled, computer: 1)])
        #expect(free.projects.first?.head == nil && free.projects.first?.seats.map(\.computer) == [0, 1])
    }

    @Test func explicitNullConfigurationIsNotAnUndisplayedChange() throws {
        let body = try HireDecisionFixture.pending("phone-pending-compose", folder: "hire-persona-v1")
        let withNull = try HireDecisionFixture.rewrite(body) { record in
            var decision = record["hireDecision"] as? [String: Any]
            decision?["configuration"] = NSNull()
            record["hireDecision"] = decision
        }
        let decoded = try JSONDecoder().decode(HireDecisionRead.self, from: withNull)
        let proposal = try #require(decoded.decision)
        #expect(proposal.rawConfiguration == .null)
        #expect(proposal.configuration == nil)
        #expect(proposal.canApprove)
    }

    /// Only a recorded no with nothing uncertain before it frees the choices for a new request.
    @MainActor @Test func onlyAClearRefusalAsksForANewKey() async throws {
        let refused = HiringProgress.State.refused(code: "model_not_offered", detail: nil, recorded: true)
        let unanswered = HiringProgress.State.refused(code: "store_busy", detail: nil, recorded: false)
        let half = HiringProgress.State(reply: try JSONDecoder().decode(HiringWire.Reply.self, from: Data(#"{"state":"failed"}"#.utf8)))
        let cases: [(answers: [HiringProgress.State], needsNewKey: Bool)] = [
            ([refused], true), ([unanswered], false), ([unanswered, refused], true),
            ([.lostReply, refused], false), ([half, refused], false), ([.started], false),
            ([.notSent], false), ([.notSent, refused], true), ([.lostReply, .notSent, refused], false),
        ]
        for (index, sample) in cases.enumerated() {
            var answers = sample.answers
            let request = HiringWire.Request(requestKey: "press-key", name: "MO-2", tag: "MO-2", placement: .init(projectID: "p", hire: true),
                persona: .string("swe-head"), harness: "broca", model: .init(provider: "a", model: "b"), purpose: "read issues")
            let progress = HiringProgress(request: request, send: { _ in answers.removeFirst() }, refreshFleet: {})
            for _ in sample.answers {
                await withCheckedContinuation { continuation in
                    progress.onChange = { if progress.state != .pending { continuation.resume() } }
                    progress.attempt()
                }
                progress.onChange = nil
            }
            #expect(progress.needsNewKey == sample.needsNewKey, "Case \(index)")
        }
    }

    /// The computer's own codes don't say whether the hire ran, so they're no refusal. Otherwise a changed form could hire a second Fonso.
    @MainActor @Test func onlyARefusalOfTheHireItselfCountsAsOne() {
        func state(_ error: any Error) -> HiringProgress.State { .init(CallEnd(error)) }
        func refusal(_ code: String) -> FedFailure { .moduleError(code: code) }
        #expect(state(refusal("store_busy")) == .refused(code: "store_busy", detail: nil, recorded: false))
        #expect(state(refusal("fed_internal")) == .lostReply)
        #expect(state(FedFailure.mutationNotSent(code: "fed_session_closed", message: "", detail: nil)) == .notSent)
        #expect(state(FedFailure.mutationNotSent(code: "fed_not_exposed", message: "", detail: nil))
            == .refused(code: "caller_not_admitted", detail: nil, recorded: false))
        #expect(state(UndispatchedCallError(FedFailure.disconnected)) == .notSent)
        #expect(state(FedFailure.disconnected) == .lostReply)
    }

    @MainActor @Test func aHireThatNeverLeftStaysOpenAfterALostAnswer() async throws {
        var ends: [HiringProgress.State] = [.lostReply, .notSent]
        let request = HiringWire.Request(requestKey: "press-key", name: "MO-2", tag: "MO-2", placement: .init(projectID: "p", hire: true),
            persona: .string("swe-head"), harness: "broca", model: .init(provider: "a", model: "b"), purpose: "read issues")
        let progress = HiringProgress(request: request, send: { _ in ends.removeFirst() }, refreshFleet: {})
        for left in [1, 0] {
            progress.attempt()
            try #require(await WatchTestSupport.eventually { ends.count == left && progress.state != .pending })
            #expect(progress.state == .lostReply)
        }
    }

    @MainActor @Test func retryUsesTheOriginalRequestAndRefreshesTheFleet() async throws {
        let request = HiringWire.Request(requestKey: "press-key", name: "MO-2", tag: "MO-2", placement: .init(projectID: "p", hire: true),
            persona: .string("swe-head"), harness: "broca", model: .init(provider: "a", model: "b"), purpose: "read issues")
        var sent: [Data?] = []
        var refreshes = 0
        let progress = HiringProgress(request: request, send: { request in
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            sent.append(try? encoder.encode(request))
            return sent.count == 1 ? .lostReply : .started
        }, refreshFleet: { refreshes += 1 })
        await withCheckedContinuation { continuation in
            progress.onChange = { if progress.state == .lostReply { continuation.resume() } }
            progress.attempt()
            progress.attempt()
        }
        #expect(sent.count == 1)
        #expect(refreshes == 0)
        await withCheckedContinuation { continuation in
            progress.onChange = { if progress.state == .started { continuation.resume() } }
            progress.attempt()
        }
        progress.onChange = nil
        #expect(sent.count == 2 && sent.allSatisfy { $0 != nil } && sent.first == sent.last)
        #expect(refreshes == 1)
    }
}
