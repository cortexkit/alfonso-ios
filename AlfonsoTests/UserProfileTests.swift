import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor
struct UserProfileTests: AsyncPredicateTestWaits {
    private static let producerTag = "user-profile-v1.2"
    private static let producerCommit = "06bf7f10fe934cd78798e938f77c4b3dafee642e"

    @Test func pinnedRepliesUseTheFedEnvelopeAndProfileDecoder() throws {
        #expect(Self.producerTag == "user-profile-v1.2")
        #expect(Self.producerCommit.count == 40)
        let files = try FileManager.default.contentsOfDirectory(at: ProfileVectors.folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        #expect(files.count == 22)
        var refusals: [String: ProfileRefusal] = [:]
        var snapshots: [String: UserProfile] = [:]
        for file in files {
            let name = file.deletingPathExtension().lastPathComponent
            let vector = try ProfileVectors.load(name)
            let method = try #require(FedOperation(rawValue: vector.op))
            #expect(FedManagementClient.moduleOverrides[vector.op] == "entorhinal")
            if let bytes = vector.reply.replyBytes {
                let result = try UserProfileReply.decode(FedManagementClient.decodeReply(body: Data(bytes.utf8), method: vector.op))
                if name == "get-unchanged" {
                    #expect(result == .unchanged(token: try #require(vector.request.token)))
                    #expect(throws: (any Error).self) { try result.profile(keeping: nil) }
                } else {
                    snapshots[name] = try result.profile(keeping: nil)
                }
            } else {
                let refusal = try #require(vector.reply.refusal)
                let errorBody = try JSONSerialization.data(withJSONObject: ["error": ["code": refusal.code, "message": refusal.message]])
                do {
                    _ = try FedManagementClient.decodeReply(body: errorBody, method: vector.op)
                    Issue.record("Expected refusal for \(name)")
                } catch {
                    #expect(error.managementCode == refusal.code)
                    refusals[name] = ProfileRefusal(code: error.managementCode,
                        edit: try vector.request.edit(), value: vector.request.value)
                }
            }
            if method == .userSet {
                let edit = try vector.request.edit()
                let request = edit.params(value: vector.request.value, requestKey: try #require(vector.request.requestKey))
                let wire = try FedManagementClient.wireParams(request, harness: "ignored", sessionID: "ignored",
                                                             callerDirectory: "ignored", method: vector.op)
                let held = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
                #expect(NSDictionary(dictionary: try #require(held?["request"] as? [String: Any]))
                        == NSDictionary(dictionary: try #require(JSONSerialization.jsonObject(with: wire.jsonData()) as? [String: Any])))
            }
        }
        #expect(snapshots["get-empty"]?.expertise == [])
        #expect(snapshots["set-name"]?.user.name == "Mira Example")
        #expect(snapshots["set-address-as"]?.user.addressAs == "Mira")
        #expect(snapshots["set-pronouns"]?.user.pronouns == "they/them")
        #expect(snapshots["set-computer-savviness"]?.user.computerSavviness == 3)
        #expect(snapshots["set-verbosity"]?.user.verbosity == "concise")
        #expect(snapshots["get-project-override"]?.effectiveExpertise?.from.kind == .project)
        #expect(snapshots["get-workspace-fallback"]?.effectiveExpertise?.from.kind == .workspace)
        #expect(snapshots["get-workspace-fallback"]?.value(for: .init(field: .expertise,
            scope: .init(kind: .project, id: "pj-example-two"))) == nil)
        #expect(snapshots["get-time-zone"]?.user.timeZone == "US/Pacific")
        #expect(try #require(snapshots["clear-time-zone"]).user.timeZone == nil)
        #expect(try #require(snapshots["clear-name"]).user.name == nil)
        #expect(refusals["refuse-invalid-value"] == .notSaved)
        #expect(refusals["refuse-newline"] == .lineBreak)
        #expect(refusals["refuse-implicit-project"] == .unknownScope)
        #expect(refusals["refuse-unknown-scope"] == .unknownScope)
        #expect(refusals["refuse-global-scope"] == .notSaved)
        #expect(refusals["refuse-request-key-reused"] == .notSaved)
        #expect(refusals["refuse-unknown-time-zone"] == .unknownTimeZone)
    }

    @Test func validationUsesTheSubmittedValueAndNeverTheRefusalSentence() {
        let edit = ProfileEdit(field: .pronouns)
        #expect(edit.textValue("  ") == nil)
        #expect(edit.textValue("\n") == .text("\n"))
        #expect(ProfileRefusal(code: "invalid_value", edit: edit, value: .text(String(repeating: "a", count: 33))) == .tooLong(32))
        #expect(ProfileRefusal(code: "invalid_value", edit: edit, value: .text("\nthey/them")).line == "Use one line.")
    }

    @Test func onlyTheCataloguedWriterReceivesTheTrackedRequestAndLostReplyReadsItBack() async throws {
        let empty = try ProfileVectors.reply("get-empty")
        let nameSet = try ProfileVectors.reply("set-name")
        let other = ProfileComputer(read: empty, operations: [.userGet, .userScopeInventory])
        let home = ProfileComputer(read: empty, operations: [.userGet, .userSet], write: .loseReplyThenRead(nameSet))
        let store = UserProfileStore(computers: { [.init(id: "other", client: other), .init(id: "home", client: home)] }, permitsWrites: true)
        store.refresh()
        try #require(await eventually { store.canEdit })
        #expect(store.writer?.id == "home")
        let edit = ProfileEdit(field: .name)
        let task = Task { await store.save(edit, value: .text("Mira Example")) }
        try #require(await eventually { await home.writes.count == 1 })
        #expect(store.pending?.edit == edit)
        #expect(store.value(for: edit) == .text("Mira Example"))
        #expect(store.profile?.user.name == nil)
        await home.loseReply()
        #expect(await task.value == .finished)
        #expect(store.profile?.user.name == "Mira Example")
        #expect(store.pending == nil)
        #expect(await other.writes.isEmpty)
        let writes = await home.writes
        #expect(writes.count == 1)
        #expect(UUID(uuidString: writes.first?.key ?? "") != nil)
        #expect(await home.reads == [nil, nil])
    }

    @Test func aReadBackConfirmsTextTheComputerTrimmed() async throws {
        let home = ProfileComputer(read: try ProfileVectors.reply("get-empty"), operations: [.userGet, .userSet],
                                   write: .loseReplyThenRead(try ProfileVectors.reply("set-name")))
        let store = UserProfileStore(computers: { [.init(id: "home", client: home)] }, permitsWrites: true)
        store.refresh()
        try #require(await eventually { store.canEdit })
        let task = Task { await store.save(.init(field: .name), value: .text(" Mira Example ")) }
        try #require(await eventually { await home.writes.count == 1 })
        await home.loseReply()
        #expect(await task.value == .finished)
    }

    @Test func unchangedAndOfflineReadsRetainTheLastProfileAndDoNotEnableAnEditor() async throws {
        let snapshot = try ProfileVectors.reply("get-workspace-fallback")
        let unchanged = try ProfileVectors.reply("get-unchanged")
        let client = ProfileComputer(read: snapshot, operations: [.userGet])
        let store = UserProfileStore(computers: { [.init(id: "other", client: client)] }, permitsWrites: true)
        store.refresh()
        try #require(await eventually { store.hasRead && !store.refreshing })
        let cached = try #require(store.profile)
        #expect(!store.canEdit && store.showsUnavailable && !store.offline)
        await client.setRead(unchanged)
        store.refresh()
        try #require(await eventually { !store.refreshing })
        #expect(store.profile == cached)
        #expect(await client.reads == [nil, cached.token])
        await client.setRead(nil)
        store.refresh()
        try #require(await eventually { !store.refreshing })
        #expect(store.offline && !store.canEdit)
        #expect(store.profile == cached)
    }

    @Test func expertiseInventoryIsOnlyReadFromAnOfferingComputerAndFallbackIncludesSavedAndKnownScopes() async throws {
        let bytes = Data(#"{"workspaces":[{"workspaceId":"studio","name":"Studio"}],"projects":[{"projectId":"registered","name":"Registered","implicit":false},{"projectId":"implicit","name":"Implicit","implicit":true}]}"#.utf8)
        let first = ProfileComputer(read: Data(), operations: [.userGet])
        let second = ProfileComputer(read: Data(), operations: [.userScopeInventory], inventory: bytes)
        let store = UserProfileStore(computers: { [.init(id: "first", client: first), .init(id: "second", client: second)] })
        let fallback = ProfileScope(kind: .project, id: "known", name: "Known")
        let saved = ProfileExpertise(scope: .init(kind: .workspace, id: "held"), text: "Design")
        #expect(ProfileCopy.scopes(saved: [saved], inventory: nil, knownProjects: [fallback]).map(\.id) == ["held", "known"])
        store.refreshInventory()
        try #require(await eventually { store.inventory != nil })
        #expect(await first.inventoryReads == 0)
        #expect(await second.inventoryReads == 1)
        #expect(ProfileCopy.scopes(saved: [saved], inventory: store.inventory, knownProjects: [fallback])
            .map(\.id) == ["held", "studio", "registered"])
    }
}

actor ProfileComputer: ManagementClient {
    enum Failure: Error { case noReply }
    enum Write: Sendable { case answer(Data), loseReplyThenRead(Data) }
    struct Sent: Sendable { let key: String?; let field: String? }

    private let operations: Set<FedOperation>
    private let write: Write?
    private var read: Data?
    private let inventory: Data?
    private var replyGate: CheckedContinuation<Void, Never>?
    private(set) var reads: [String?] = []
    private(set) var writes: [Sent] = []
    private(set) var inventoryReads = 0

    init(read: Data?, operations: Set<FedOperation>, write: Write? = nil, inventory: Data? = nil) {
        self.read = read
        self.operations = operations
        self.write = write
        self.inventory = inventory
    }

    func setRead(_ data: Data?) { read = data }
    func loseReply() { replyGate?.resume(); replyGate = nil }
    func isOperationAvailable(_ method: String) async -> Bool { FedOperation(rawValue: method).map(operations.contains) ?? false }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.userGet.rawValue:
            reads.append(params["token"] as? String)
            guard let read else { throw Failure.noReply }
            return read
        case FedOperation.userScopeInventory.rawValue:
            inventoryReads += 1
            guard let inventory else { throw Failure.noReply }
            return inventory
        default: throw Failure.noReply
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        guard method == FedOperation.userSet.rawValue, let write else { throw Failure.noReply }
        writes.append(Sent(key: params["request_key"] as? String, field: params["field"] as? String))
        switch write {
        case let .answer(body): return ManagementTrackedReply(body: body, effect: "tracked")
        case let .loseReplyThenRead(body):
            await withCheckedContinuation { replyGate = $0 }
            read = body
            throw ManagementTrackedCallError(effect: "tracked", underlying: Failure.noReply)
        }
    }
}

enum ProfileVectors {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/user-profile-v1")

    struct Vector: Decodable {
        let op: String
        let request: Request
        let reply: Reply
    }

    struct Request: Decodable {
        let field: ProfileField?
        let requestKey: String?
        let scope: ProfileScope?
        let token: String?
        let value: ProfileValue?

        enum CodingKeys: String, CodingKey { case field, requestKey, scope, token, value }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            field = try values.decodeIfPresent(ProfileField.self, forKey: .field)
            requestKey = try values.decodeIfPresent(String.self, forKey: .requestKey)
            scope = try values.decodeIfPresent(ProfileScope.self, forKey: .scope)
            token = try values.decodeIfPresent(String.self, forKey: .token)
            if let integer = try? values.decode(Int.self, forKey: .value) { value = .number(integer) }
            else { value = try values.decodeIfPresent(String.self, forKey: .value).map(ProfileValue.text) }
        }

        func edit() throws -> ProfileEdit { ProfileEdit(field: try #require(field), scope: scope) }
    }

    struct Reply: Decodable {
        struct Refusal: Decodable { let code: String; let message: String }
        let replyBytes: String?
        let refusal: Refusal?
    }

    static func load(_ name: String) throws -> Vector {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Vector.self, from: Data(contentsOf: folder.appendingPathComponent(name + ".json")))
    }

    static func reply(_ name: String) throws -> Data {
        let vector = try load(name)
        return try FedManagementClient.decodeReply(body: Data(try #require(vector.reply.replyBytes).utf8), method: vector.op)
    }
}
