import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor struct ToolViewReadTests {
    private func sample(_ file: String) throws -> Data {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-view-read-v2")
        return try Data(contentsOf: folder.appendingPathComponent(file + ".json"))
    }

    @Test func recordedMessagesIdentifyBothCommands() throws {
        let page = try FedManagementClient.decodeReply(body: sample("01-page"),
                                                       method: FedOperation.sessionTranscriptPage.rawValue)
        let commands = AgentTranscriptDecoder.decode(try ToolDisplayWire.object(page)).messages.filter { !$0.toolCalls.isEmpty }
        #expect(commands.map(\.messageID) == ["m2", "m4"])
        #expect(commands.flatMap(\.toolCalls).map(\.callKey) == ["ck_tests", "ck_build"])
    }

    @Test func recordedDeclarationAsksForFiveNamesAndNeverRunsAProviderOperation() async throws {
        let client = ToolDisplayFake()
        let page = try FedManagementClient.decodeReply(body: sample("01-page"), method: FedOperation.sessionTranscriptPage.rawValue)
        let messages = AgentTranscriptDecoder.decode(try ToolDisplayWire.object(page)).messages
        let message = try #require(messages.first { $0.messageID == "m2" })
        let call = try #require(message.toolCalls.first)
        let pin = try #require(call.schemaPin)
        await client.enqueueBody(String(decoding: try sample("10-views"), as: UTF8.self), for: .displayViews)
        let body = try await client.toolDisplayViews([pin])
        try await checkRequest(client, "10-views")
        var cache = ToolDisplayCache()
        _ = try cache.mergeViews(body, requested: [pin])
        let view = try #require(cache.views[pin])
        #expect(view.pageReadNames == ["output", "files", "summary", "slow", "audit"])
        let row = try #require(view.row)
        let pageDigest = try #require(view.page)
        for (file, digest) in [("11-template-row", row), ("12-template-page", pageDigest)] {
            await client.enqueueBody(String(decoding: try sample(file), as: UTF8.self), for: .displayTemplate)
            try cache.insertTemplate(await client.toolDisplayTemplate(digest), digest: digest)
            let request = try #require(await client.requests.last)
            #expect(request.bytes == (try sample(file + ".request")))
        }
        let store = ToolDisplayStore(client: client, harness: "broca", session: "alfonso:head")
        store.restore(cache)
        let rowTemplate = try #require(store.admittedTemplate(for: row))
        #expect(store.pageReads(for: call, template: rowTemplate) == nil)
        let template = try #require(store.admittedTemplate(for: pageDigest, profile: .page))
        let reads = try #require(store.pageReads(for: call, template: template))
        #expect(await client.count(.sessionViewRead) == 0)
        reads.show(message.messageID)
        defer { reads.show(nil) }
        try #require(await WatchTestSupport.eventually {
            reads.values.count == 5 && reads.values.values.allSatisfy { $0 == .ready(Data("{}".utf8)) }
        })
        let sent = await client.requests.dropFirst(3).map(\.bytes)
        let expected = try ["02-read-record-ids", "03-read-input-ids", "05-ids-absent", "07-provider-unavailable",
                            "08-provider-refused"].map { try sample($0 + ".request") }
        #expect(sent.count == 5 && Set(sent) == Set(expected))
    }

    private func view(_ names: [String]) throws -> ToolDisplayView {
        var entries = names.map { ["name": $0, "op": "output.list"] }
        entries.append(["op": "command.output"])
        return try #require(ToolDisplayView.decode(["reads": entries]))
    }

    @Test func everyNamedReadHasItsOwnLifetime() async throws {
        var counts: [String: Int] = [:]
        let declaration = try view(["output", "files", "missing", "output", ""])
        #expect(declaration.pageReadNames == ["output", "files", "missing"])
        let reads = try #require(ToolPageReads(view: declaration, callKey: "ck_tests") { _, name in
            counts[name, default: 0] += 1
            if name == "missing" { throw ManagementCallError(message: "", code: "read_refused") }
            if name == "files", counts[name] == 1 { throw ManagementCallError(message: "", code: "read_ids_absent") }
            return Data(String(counts[name, default: 0]).utf8)
        })
        reads.show("")
        reads.refresh()
        await WatchTestSupport.settle()
        #expect(counts.isEmpty)
        reads.show("m2")
        try #require(await WatchTestSupport.eventually { counts.count == 3 })
        #expect(reads.values == ["output": .ready(Data("1".utf8)), "files": .failed("read_ids_absent"),
                                 "missing": .failed("read_refused")])
        reads.show("m2")
        reads.refresh()
        try #require(await WatchTestSupport.eventually {
            reads.values == ["output": .ready(Data("2".utf8)), "files": .ready(Data("2".utf8)),
                             "missing": .failed("read_refused")]
        })
        #expect(counts == ["output": 2, "files": 2, "missing": 1])
        reads.show(nil)
        #expect(reads.values.isEmpty)
        reads.show("m2")
        try #require(await WatchTestSupport.eventually { counts["missing"] == 2 })
    }

    @Test func unavailableAloneRetriesWithBoundedDelay() async throws {
        var delays: [Duration] = []
        var attempts = 0
        let declaration = try view(["output"])
        let reads = try #require(ToolPageReads(view: declaration, callKey: "ck_tests", sleep: { delays.append($0) }) { _, _ in
            attempts += 1
            if attempts <= 6 {
                throw ManagementCallError(message: "", code: "read_unavailable", detail: .object(["retryable": .bool(true)]))
            }
            return Data("true".utf8)
        })
        reads.show("m2")
        try #require(await WatchTestSupport.eventually { reads.values["output"] == .ready(Data("true".utf8)) })
        #expect(attempts == 7)
        #expect(delays == [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30), .seconds(30)])
    }

    @Test func returningDuringACancelledReadWaitsAndDiscardsItsAnswer() async throws {
        var held: CheckedContinuation<Data, Never>?
        var messages: [String] = []
        let declaration = try view(["files"])
        let reads = try #require(ToolPageReads(view: declaration, callKey: "ck_tests") { message, _ in
            messages.append(message)
            if messages.count == 1 { return await withCheckedContinuation { held = $0 } }
            return Data("2".utf8)
        })
        var drawn: [Data] = []
        reads.changed = { [weak reads] in
            if case .ready(let data) = reads?.values["files"] { drawn.append(data) }
        }
        defer { held?.resume(returning: Data()) }
        reads.show("m2")
        try #require(await WatchTestSupport.eventually { held != nil })
        reads.show(nil)
        reads.show("new-id")
        reads.refresh()
        reads.refresh()
        await WatchTestSupport.settle()
        #expect(messages == ["m2"])
        held?.resume(returning: Data("1".utf8))
        held = nil
        try #require(await WatchTestSupport.eventually { reads.values["files"] == .ready(Data("2".utf8)) })
        #expect(messages == ["m2", "new-id"])
        #expect(drawn == [Data("2".utf8)])
    }

    @Test(arguments: [
        ("02-read-record-ids", "m2", "ck_tests", "output", nil as String?),
        ("03-read-input-ids", "m2", "ck_tests", "files", nil),
        ("04-not-declared", "m2", "ck_tests", "diff", "read_not_declared"),
        ("05-ids-absent", "m2", "ck_tests", "summary", "read_ids_absent"),
        ("06-not-in-message", "m1", "ck_tests", "output", "not_found"),
        ("07-provider-unavailable", "m2", "ck_tests", "slow", "read_unavailable"),
        ("08-provider-refused", "m2", "ck_tests", "audit", "read_refused"),
        ("09-call-running", "m4", "ck_build", "output", "read_unavailable"),
    ])
    func onlyChatViewsResolvesTheRead(_ file: String, _ message: String, _ key: String, _ read: String,
                                      _ code: String?) async throws {
        let client = ToolDisplayFake()
        let body = try sample(file)
        await client.enqueueBody(String(decoding: body, as: UTF8.self), for: .sessionViewRead)
        let reply: Data
        do {
            reply = try await client.toolViewRead(read, messageID: message, callKey: key,
                                                  harness: "broca", session: "alfonso:head")
        } catch {
            try #require(code != nil)
            #expect(error.managementCode == code)
            #expect(ToolDisplayWire.canRetryViewRead(error) == (code == "read_unavailable"))
            if code == "read_refused" {
                #expect(error.managementDetail == .object(["providerCode": .string("display_read_denied")]))
            }
            try await checkRequest(client, file)
            return
        }
        try #require(code == nil)
        let expected = try #require(ToolDisplayWire.object(body)["result"] as? NSDictionary)
        #expect(try ToolDisplayWire.object(reply) as NSDictionary == expected)
        try await checkRequest(client, file)
    }

    private func checkRequest(_ client: ToolDisplayFake, _ file: String) async throws {
        let requests = await client.requests
        try #require(requests.count == 1)
        #expect(requests[0].bytes == (try sample(file + ".request")))
    }

    @Test func onlyThePageGetsReadStatesAndAReadyNullIsNotPending() throws {
        let body = try FedManagementClient.decodeReply(body: sample("01-page"), method: FedOperation.sessionTranscriptPage.rawValue)
        let messages = AgentTranscriptDecoder.decode(try ToolDisplayWire.object(body)).messages
        let call = try #require(messages.flatMap(\.toolCalls).first)
        let reads: [String: ToolPageReads.Value] = [
            "waiting": .waiting, "empty": .ready(Data("null".utf8)), "audit": .failed("read_refused"),
            "files": .ready(Data(#"{"item_id":[false,42]}"#.utf8)),
        ]
        let input = try #require(ToolCallTemplateInput.page(for: call, wholeCall: call, reads: reads))
        let page = try #require(ToolCallJSON.decode(input.view) as? [String: Any])
        let expected = try #require(ToolCallJSON.decode(#"""
        {"waiting":null,"empty":{"status":"ready","value":null},"audit":{"status":"failed","code":"read_refused"},
         "files":{"status":"ready","value":{"item_id":[false,42]}}}
        """#) as? NSDictionary)
        #expect(page["reads"] as? NSDictionary == expected)
        let rowInput = try #require(ToolCallTemplateInput.row(for: call))
        let row = try #require(ToolCallJSON.decode(rowInput.view) as? [String: Any])
        #expect(row["reads"] == nil)
    }

    @Test func retryNeedsBothTheRefusalAndTheBoolean() {
        for detail in [nil, ["retryable": false], ["retryable": 1], ["retryable": "true"]] as [[String: Any]?] {
            let error = ManagementCallError(message: "retryable", code: "read_unavailable",
                                            detail: ManagementCallError.decodeDetail(detail))
            #expect(!ToolDisplayWire.canRetryViewRead(error))
        }
        let error = ManagementCallError(message: "read_unavailable", code: "read_refused",
                                        detail: .object(["retryable": .bool(true)]))
        #expect(!ToolDisplayWire.canRetryViewRead(error))
    }

    @Test(arguments: [#"{"item_id":[null,"ok"]}"#, #""detail""#, "[true]", "0", "false", "null"])
    func providerKeysAndJSONFragmentsSurviveTheEnvelope(_ value: String) async throws {
        let client = ToolDisplayFake()
        await client.enqueueBody("{\"result\":\(value)}", for: .sessionViewRead)
        let bytes = try await client.toolViewRead("items", messageID: "m2", callKey: "ck_tests",
                                                  harness: "broca", session: "alfonso:head")
        #expect(String(decoding: bytes, as: UTF8.self) == value)
    }
}
