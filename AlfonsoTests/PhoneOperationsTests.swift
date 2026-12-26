import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor
struct PhoneOperationsTests {
    private static let fixtureFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/device-access-v1")

    @Test(arguments: ["app-refusals", "computer-refusals", "fingerprint-refusals", "release-phone", "simulator", "unproven-phone", "watch"])
    func producerVectorsThroughTheLiveDecoders(_ name: String) throws {
        let fixture = try Data(contentsOf: Self.fixtureFolder.appendingPathComponent("own-\(name).json"))
        let document = try #require(JSONSerialization.jsonObject(with: fixture) as? [String: Any])
        let cases = try #require(document["cases"] as? [[String: Any]])
        let refused = name.hasSuffix("refusals")
        let errorCode = name == "fingerprint-refusals" ? "fed_bad_request" : "fed_not_exposed"
        let read = FedOperation.ownDeclaredOperationsRead.rawValue
        let watch = FedOperation.ownDeclaredOperationsWatch.rawValue
        var answers: [PhoneOperations] = []
        var errors = 0
        var watchOpens = 0
        for item in cases {
            if let request = item["request"] as? [String: Any] {
                #expect(request["method"] as? String == read || request["op"] as? String == watch)
                let params = try #require(request["params"] as? [String: Any])
                #expect(params.count == (name == "fingerprint-refusals" ? 1 : 0))
            }
            if let reply = item["reply"] as? [String: String] {
                #expect(reply["type"] == (refused ? "subscription_refused" : "open"))
                if refused { #expect(reply["code"] == errorCode) }
                watchOpens += 1
            } else if let notice = item["notice"] as? String {
                #expect(notice == watch)
                let raw = try JSONSerialization.data(withJSONObject: try #require(item["body"]))
                let body = FedManagementWatch.normalised(raw, verbatim: FedManagementClient.verbatimReplyOperations.contains(watch))
                answers.append(try PhoneOperationsVisit.decode(body))
            } else if item["kind"] as? String == "error" {
                // A refusal comes as an error frame, which SubcFed throws as a
                // module error before any body; the phone reads it by its code.
                let body = try #require(item["body"] as? [String: Any])
                let code = try #require(body["code"] as? String)
                #expect((FedFailure.moduleError(code: code) as any Error).managementCode == errorCode)
                errors += 1
            } else {
                // Connected Devices serves this read itself and answers with the
                // bare object, so the reply decoder takes it as it comes.
                #expect(item["kind"] as? String == "response")
                let raw = try JSONSerialization.data(withJSONObject: try #require(item["body"]))
                answers.append(try PhoneOperationsVisit.decode(FedManagementClient.decodeReply(body: raw, method: read)))
            }
        }
        switch name {
        case "release-phone", "watch":
            let states = name == "release-phone" ? ["on", "off", "mixed", "on"] : ["on", "on", "off", "off", "mixed", "on"]
            #expect(answers.map { $0.modules.map(\.state) } == states.map { [$0] })
            let notes = try #require(answers.first?.modules.first)
            #expect(notes.id == "remote" && notes.displayName == "Notes" && !notes.viewOnly)
            #expect(notes.groups.map(\.id) == ["writing"])
            let write = try #require(notes.groups.first?.operations.first)
            #expect(write.title == nil && write.description == nil && write.kind == "change")
            #expect(write.requires == [.init(module: "remote", surface: "tool", name: "search")])
            #expect(notes.operations.first?.title == "Search notes")
            #expect(answers.flatMap(\.modules).first { $0.state == "mixed" }?.viewOnly == true)
        case "simulator", "unproven-phone":
            #expect(answers == [.init(modules: []), .init(modules: [])])
        default:
            #expect(answers.isEmpty)
        }
        #expect(errors == (refused ? 1 : 0))
        #expect(watchOpens == (name == "release-phone" ? 0 : 1))
    }

    @Test func catalogMetadataVectorsThroughTheLiveReader() throws {
        let answers = try PhoneOperationsCatalogFixture.read()
        #expect(Set(answers.keys) == [PhoneOperationsCatalogFixture.withoutMetadata, PhoneOperationsCatalogFixture.withMetadata])

        let bare = try #require(answers[PhoneOperationsCatalogFixture.withoutMetadata])
        #expect(bare.modules.map(\.displayName) == ["Media", "Notes"])
        let bareNotes = try #require(bare.modules.first { $0.id == "remote" })
        #expect(bareNotes.groups.isEmpty)
        #expect(bareNotes.operations.map(\.name) == ["ambiguous", "draft.open", "missing", "shadow", "write", "read", "write"])
        #expect(bareNotes.operations.allSatisfy { $0.title == nil && $0.requires.isEmpty && $0.state == "on" })

        let decorated = try #require(answers[PhoneOperationsCatalogFixture.withMetadata])
        #expect(decorated.modules.map(\.displayName) == ["Media", "Notes"])
        let notes = try #require(decorated.modules.first { $0.id == "remote" })
        #expect(notes.groups.map(\.id) == ["editing"])
        let editing = try #require(notes.groups.first)
        #expect(editing.title == "Edit notes" && editing.description == "Make changes to notes on this computer.")
        #expect(editing.state == "on")
        #expect(editing.operations.map(\.name) == ["write", "write"])
        #expect(editing.operations.map(\.surface) == ["management", "tool"])
        let resolved: [PhoneOperations.Requirement] = [
            .init(module: "remote", surface: "tool", name: "read"),
            .init(module: "media", surface: "management", name: "upload.begin"),
        ]
        #expect(editing.operations.allSatisfy { $0.title == "Write notes" && $0.state == "on" && $0.requires == resolved })
        #expect(notes.operations.map(\.name) == ["ambiguous", "draft.open", "missing", "shadow", "read"])
        for (name, requirement) in [("ambiguous", "shadow"), ("missing", "unknown")] {
            let operation = try #require(notes.operations.first { $0.name == name })
            #expect(operation.state == "unavailable" && operation.reason == "requires_unavailable")
            #expect(operation.requires == [.init(module: "remote", surface: nil, name: requirement)])
        }
    }

    @Test func bothOperationsRouteToCallosumAndHaveEmptyBodies() throws {
        for operation in [FedOperation.ownDeclaredOperationsRead, .ownDeclaredOperationsWatch] {
            let method = operation.rawValue
            #expect(FedManagementClient.moduleSource(for: method).moduleID == "callosum")
            #expect(!operation.isMutation)
            let params = try FedManagementClient.wireParams([:], harness: "ck-app", sessionID: "ambient",
                                                           callerDirectory: "/ambient", method: method)
            #expect(try params.jsonData() == Data("{}".utf8))
        }
    }

    @Test func unknownWireValuesAreKeptAndRenderNeutrally() throws {
        let body = Data("""
        {"modules":[{"module":"notes","display_name":"Notes","state":"future-module","view_only":true,
          "groups":[{"id":"g","title":"Group","state":"future-group","operations":[]}],"operations":[
          {"name":"draft","surface":"future-surface","kind":"future-kind","description":"A draft",
           "state":"future-operation","reason":"future-reason","requires":[{"module":"missing","surface":null,"name":"read"}]}]}]}
        """.utf8)
        let answer = try PhoneOperationsVisit.decode(body)
        let module = try #require(answer.modules.first)
        let group = try #require(module.groups.first)
        let operation = try #require(module.operations.first)
        #expect(module.state == "future-module" && group.state == "future-group")
        #expect(operation.kind == "future-kind" && operation.state == "future-operation")
        #expect(operation.surface == "future-surface" && operation.reason == "future-reason")
        #expect(operation.requires == [.init(module: "missing", surface: nil, name: "read")])
        #expect(PhoneOperationsCopy.module(module).status == nil)
        #expect(PhoneOperationsCopy.group(group).status == nil)
        #expect(PhoneOperationsCopy.Operations(answer).row(operation, in: module)
            == .init(title: .init(code: "draft"), detail: .init("A draft")))
    }

    @Test func moduleGroupAndOperationStatesUseTheirOwnCopy() {
        for (state, expected) in [("on", "All on"), ("off", "Off"), ("mixed", "Some on")] {
            let group = PhoneOperations.Group(id: "g", title: "Group", description: "Details", state: state, operations: [])
            #expect(PhoneOperationsCopy.module(Self.module(state: state)).status == expected)
            #expect(PhoneOperationsCopy.group(group) == .init(title: .init("Group"), detail: .init("Details"), status: expected))
        }
        for state in ["on", "mixed"] {
            #expect(PhoneOperationsCopy.module(Self.module(state: state, viewOnly: true)).status == "View only")
        }
        let module = Self.module()
        let copy = PhoneOperationsCopy.Operations(.init(modules: [module]))
        #expect(copy.row(Self.operation("on", title: "Read"), in: module).status == "On")
        #expect(copy.row(Self.operation("off"), in: module).status == "Off")
        #expect(PhoneOperationsCopy.summary(nil) == nil)
        #expect(PhoneOperationsCopy.summary(.init(modules: [])) == "0 modules")
        #expect(PhoneOperationsCopy.summary(.init(modules: [module])) == "1 module")
        #expect(PhoneOperationsCopy.summary(.init(modules: [module, module])) == "2 modules")
    }

    @Test func unavailableReasonsUseApprovedCopyInsteadOfTheOrdinaryDescription() {
        let module = Self.module()
        let copy = PhoneOperationsCopy.Operations(.init(modules: [module]))
        let reasons: [(String?, String)] = [
            ("module_not_running", "Not available: Notes isn't running"),
            ("release_build_required", "Only in the release version of the app"),
            ("future-reason", "Not available"), (nil, "Not available"),
            ("requires_unavailable", "Not available"),
        ]
        for (reason, sentence) in reasons {
            let row = copy.row(Self.operation("unavailable", reason: reason), in: module)
            #expect(row == .init(title: .init(code: "read"), detail: .init(sentence)))
        }
    }

    @Test func requirementsNameDistinctUnmetModulesAndSameModuleOperations() {
        let local = Self.module(operations: [Self.operation("off", name: "write", title: "Write notes"),
                                            Self.operation("off", name: "export")])
        let uploads = PhoneOperations.Group(id: "uploads", title: "Uploads", description: nil,
            state: "on", operations: [Self.operation("on", name: "upload")])
        let voice = Self.module(id: "voice", displayName: "Voice and Media", groups: [uploads])
        let copy = PhoneOperationsCopy.Operations(.init(modules: [local, voice]))
        let on = PhoneOperations.Requirement(module: "voice", surface: "tool", name: "upload")
        let wrongSurface = PhoneOperations.Requirement(module: "voice", surface: "method", name: "upload")
        let unresolved = PhoneOperations.Requirement(module: "voice", surface: nil, name: "upload")
        let titled = PhoneOperations.Requirement(module: "notes", surface: "tool", name: "write")
        let untitled = PhoneOperations.Requirement(module: "notes", surface: "tool", name: "export")
        let missing = PhoneOperations.Requirement(module: "missing", surface: nil, name: "read")
        let named = PhoneOperationsCopy.Text("Not available: needs Voice and Media")
        func detail(_ requires: [PhoneOperations.Requirement]) -> PhoneOperationsCopy.Text? {
            copy.row(Self.operation("unavailable", reason: "requires_unavailable", requires: requires), in: local).detail
        }
        #expect(detail([on]) == .init("Not available"))
        #expect(detail([on, wrongSurface]) == named)
        #expect(detail([unresolved, wrongSurface, on]) == named)
        #expect(detail([titled]) == .init("Not available: needs Write notes"))
        #expect(detail([untitled]) == .init(code: "export", prefix: "Not available: needs "))
        #expect(detail([missing]) == .init(code: "missing", prefix: "Not available: needs "))
        #expect(detail([on, unresolved, wrongSurface, untitled, missing]) == .init("Not available: needs Voice and Media and 2 more"))
        #expect(detail([untitled, missing]) == .init(code: "export", prefix: "Not available: needs ", suffix: " and 1 more"))
    }

    @Test func watchPayloadOnlyQueuesAReadAndVisitKeepsTheLastAnswer() async throws {
        let client = OperationsClient()
        let checked = Date(timeIntervalSince1970: 12345)
        let visit = PhoneOperationsVisit(computerName: "home-mac", client: client, now: { checked })
        let computerPage = NSObject()
        let modulesPage = NSObject()
        defer { visit.disappear(computerPage); visit.disappear(modulesPage) }
        #expect(visit.answer == nil)
        visit.appear(computerPage)
        try #require(await WatchTestSupport.eventually { visit.answer?.modules.first?.displayName == "From read" })
        #expect(visit.checkedAt == checked)
        try #require(await WatchTestSupport.eventually { await client.opened == 1 })
        visit.appear(modulesPage)
        visit.disappear(computerPage)
        #expect(await client.reads == 1)

        await client.setAnswer(Data(#"{"modules":[]}"#.utf8))
        client.feed.send(.notice(Data("not even a list".utf8)))
        try #require(await WatchTestSupport.eventually { visit.answer?.modules.isEmpty == true })
        #expect(await client.reads == 2)

        await client.setAnswer(nil)
        client.feed.send(.notice(Data()))
        try #require(await WatchTestSupport.eventually { visit.failed })
        #expect(visit.answer?.modules.isEmpty == true)
        #expect(visit.checkedAt == checked)
        #expect(PhoneOperationsCopy.answerStatus(failed: visit.failed, checkedAt: visit.checkedAt, computer: visit.computerName)
            == "Not checked since \(checked.formatted(date: .omitted, time: .shortened))")
        #expect(PhoneOperationsCopy.answerStatus(failed: true, checkedAt: nil, computer: "home-mac") == "home-mac isn't answering")
        visit.disappear(modulesPage)
        try #require(await WatchTestSupport.eventually { client.feed.readerStopped })
        client.feed.send(.notice(Data()))
        await WatchTestSupport.settle()
        #expect(await client.reads == 3)
        #expect(await client.requestsMatch)
    }

    /// A reply that came back but can't be read leaves a row in the
    /// connection log saying where decoding stopped, and nothing from the
    /// reply itself, so a shared log can tell it from a reply that never came.
    @Test func anUnreadableReplyLogsWhereDecodingStopped() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConnectionLog(process: .app, container: { root })
        let client = OperationsClient()
        await client.setAnswer(Data("""
        {"modules":[{"module":"secret-plan","state":"on","view_only":false,"groups":[],"operations":[]}]}
        """.utf8))
        let visit = PhoneOperationsVisit(computerName: "home-mac", client: client, log: log)
        let page = NSObject()
        defer { visit.disappear(page) }
        visit.appear(page)
        try #require(await WatchTestSupport.eventually { visit.failed })

        let text = String(decoding: try await log.rawRowsForTesting(), as: UTF8.self)
        #expect(!text.contains("secret-plan"))
        let rows = try text.split(separator: "\n").map {
            try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
        let row = try #require(rows.first { $0["event"] as? String == "unreadable" })
        let fields = try #require(row["fields"] as? [String: Any])
        #expect(fields["operation"] as? String == FedOperation.ownDeclaredOperationsRead.rawValue)
        #expect(fields["failure"] as? String == "missing modules.0.display_name")
    }

    private static func module(id: String = "notes", displayName: String = "Notes", state: String = "on",
                               viewOnly: Bool = false, groups: [PhoneOperations.Group] = [],
                               operations: [PhoneOperations.Operation] = []) -> PhoneOperations.Module {
        .init(id: id, displayName: displayName, state: state, viewOnly: viewOnly, groups: groups, operations: operations)
    }

    private static func operation(_ state: String, name: String = "read", title: String? = nil, reason: String? = nil,
                                  requires: [PhoneOperations.Requirement] = []) -> PhoneOperations.Operation {
        .init(name: name, surface: "tool", title: title, description: "Ordinary description", kind: nil,
              state: state, reason: reason, requires: requires)
    }
}

@MainActor
enum PhoneOperationsCatalogFixture {
    static let withoutMetadata = "catalog_without_operation_metadata"
    static let withMetadata = "catalog_with_operation_metadata"

    static func read() throws -> [String: PhoneOperations] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/device-access-v1.1/catalog-metadata.json")
        let document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let cases = try #require(document["cases"] as? [[String: Any]])
        var answers: [String: PhoneOperations] = [:]
        for item in cases {
            let name = try #require(item["case"] as? String)
            let reply = try #require(item["reply"] as? [String: Any])
            // The producer fixture captures device_access_read. The phone's own read
            // uses a different method but decodes the same modules from the reply body.
            let body = try JSONSerialization.data(withJSONObject: try #require(reply["body"]))
            let answer = try PhoneOperationsVisit.decode(body)
            try #require(answers.updateValue(answer, forKey: name) == nil)
        }
        return answers
    }
}

private actor OperationsClient: ManagementClient {
    let feed = ScriptedWatch()
    var reads = 0
    var opened = 0
    var requestsMatch = true
    private var answer: Data? = Data("""
    {"modules":[{"module":"one","display_name":"From read","state":"on","view_only":false,"groups":[],"operations":[]}]}
    """.utf8)

    func setAnswer(_ answer: Data?) { self.answer = answer }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        requestsMatch = requestsMatch && method == FedOperation.ownDeclaredOperationsRead.rawValue && params.isEmpty
        reads += 1
        guard let answer else { throw ManagementCallError(message: "computer unavailable") }
        return answer
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        requestsMatch = requestsMatch && method == FedOperation.ownDeclaredOperationsWatch.rawValue && params.isEmpty
        opened += 1
        return feed
    }
}
