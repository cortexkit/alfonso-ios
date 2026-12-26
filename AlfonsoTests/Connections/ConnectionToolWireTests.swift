import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Replays what Service Connections recorded about tools that wait for the
/// person through the app's own request builder and decoders.
struct ConnectionToolWireTests {
    private typealias Wire = ConnectionsWire
    private typealias Object = [String: Any]

    private struct Exchange {
        let file: String
        let method: String
        let params: Object
        let reply: Object
    }

    private static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")

    private static func json(_ path: String) throws -> Object {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixtures.appendingPathComponent(path))) as? Object)
    }

    /// Every recorded call of `operation`, wherever it stands in its file.
    private static func recorded(_ operation: FedOperation) throws -> [Exchange] {
        var found: [Exchange] = []
        func walk(_ value: Any, file: String) throws {
            if let object = value as? Object {
                if let request = object["request"] as? Object, request["method"] as? String == operation.rawValue {
                    found.append(.init(file: file, method: operation.rawValue, params: try #require(request["params"] as? Object),
                                       reply: try #require(object["reply"] as? Object)))
                }
                for value in object.values { try walk(value, file: file) }
            } else if let list = value as? [Any] {
                for value in list { try walk(value, file: file) }
            }
        }
        for folder in ["connections-app-v1", "connections-local-mcp-v1"] {
            let files = try FileManager.default.contentsOfDirectory(atPath: fixtures.appendingPathComponent(folder).path)
            for file in files.sorted() where file.hasSuffix(".json") { try walk(json("\(folder)/\(file)"), file: file) }
        }
        return found
    }

    private static func body(_ reply: Object, of operation: FedOperation) throws -> Data {
        try #require(reply["type"] as? String == "Response")
        let source = FedManagementClient.moduleSource(for: operation.rawValue)
        #expect(source.moduleID == "plexus")
        return try FedManagementClient.decodeReply(body: ConnectionsFixture.data(#require(reply["body"])),
                                                   method: operation.rawValue, source: source)
    }

    private static func list(_ body: Any) throws -> Wire.ToolList {
        try JSONDecoder().decode(Wire.ToolList.self, from: ConnectionsFixture.data(body))
    }

    private static func held(_ name: Any, revision: Any = "sha256:1", more: Object = [:]) -> Object {
        ["name": name, "revision": revision, "label": "read", "status": "held", "held_reason": "new_tool_requires_approval"]
            .merging(more) { _, new in new }
    }

    @Test func everyRecordedToolListIsAskedForAndRead() throws {
        let exchanges = try Self.recorded(.connectionsTools)
        #expect(exchanges.count == 10)
        for exchange in exchanges {
            let id = try #require(exchange.params["connection_id"] as? String)
            let request = Wire.Request.tools(connectionID: id)
            #expect(request.method == exchange.method)
            #expect(NSDictionary(dictionary: exchange.params).isEqual(to: try request.checkedParams()), "\(exchange.file)")
            let list = try JSONDecoder().decode(Wire.ToolList.self, from: Self.body(exchange.reply, of: .connectionsTools))
            let body = try #require(exchange.reply["body"] as? Object)
            let rows = try #require(body["tools"] as? [Object])
            let held = rows.filter { $0["status"] as? String == "held" }
            #expect(list.listing.rawValue == body["listing"] as? String, "\(exchange.file)")
            #expect(list.waiting.map(\.name) == held.compactMap { $0["name"] as? String }, "\(exchange.file)")
            #expect(list.waiting.map(\.revision) == held.compactMap { $0["revision"] as? String }, "\(exchange.file)")
            #expect(list.unshown == 0)
        }
    }

    @Test func everyRecordedApprovalIsBuiltAndItsAnswerRead() throws {
        let exchanges = try Self.recorded(.connectionsToolsApprove)
        #expect(exchanges.count == 8)
        var refusals: [String: String] = [:]
        for exchange in exchanges {
            let id = try #require(exchange.params["connection_id"] as? String)
            let sent = try #require(exchange.params["tools"] as? [[String: String]])
            let rows = try sent.map { Self.held(try #require($0["name"]), revision: try #require($0["revision"])) }
            let tools = try Self.list(["listing": "listed", "tools": rows]).waiting
            let request = Wire.Request.approveTools(connectionID: id, tools: tools)
            #expect(request.method == exchange.method)
            #expect(NSDictionary(dictionary: exchange.params).isEqual(to: try request.checkedParams()), "\(exchange.file)")
            if exchange.reply["type"] as? String == "Error" {
                let body = try #require(exchange.reply["body"] as? Object)
                let error = FedManagementClient.moduleSource(for: exchange.method).attributing(
                    FedFailure.moduleError(code: try #require(body["code"] as? String), message: body["message"] as? String, detail: nil))
                refusals[exchange.file] = Wire.Refusal(error)?.code
            } else {
                let outcome = try JSONDecoder().decode(Wire.ToolApprovalOutcome.self,
                                                       from: Self.body(exchange.reply, of: .connectionsToolsApprove))
                #expect(outcome == .approved(Set(tools.map { Data($0.name.utf8) })), "\(exchange.file)")
            }
        }
        #expect(refusals == ["tools-stale-revision.json": "tool_revision_changed", "phone-tools-stale-revision.json": "tool_revision_changed",
                             "rehold.json": "tool_revision_changed", "development-phone-tools-approve.json": "caller_not_allowed"])
        #expect(exchanges.contains { ($0.params["tools"] as? [Any])?.count == 135 })
    }

    @Test func aWaitingToolSaysWhatTheComputerAndTheServerSayAboutIt() throws {
        func waiting(_ path: String) throws -> [Wire.WaitingTool] {
            let reply = try #require(try Self.json(path)["reply"] as? Object)
            return try JSONDecoder().decode(Wire.ToolList.self, from: Self.body(reply, of: .connectionsTools)).waiting
        }
        let new = try #require(try waiting("connections-app-v1/tools.json").first)
        #expect(!new.hasChanged && !new.onlyReads && new.serverWords == "Remove an item in the demo service")
        let changed = try #require(try waiting("connections-app-v1/phone-tools-held.json").first)
        #expect(changed.hasChanged && changed.name == new.name && changed != new)
        #expect(try waiting("connections-app-v1/phone-tools-pinned.json").isEmpty)
        let changedProgram = try Self.list(try #require(try Self.json("connections-local-mcp-v1/rehold.json")["tools_after"]))
        #expect(changedProgram.waiting.map(\.name) == ["read_note", "write_note"])
        #expect(changedProgram.waiting.map(\.onlyReads) == [true, false])
        #expect(changedProgram.waiting.map(\.serverWords) == ["Read note", "Write note"])
        // The computer makes this title from the name, so it isn't the server's text.
        let untitled = try Self.list(["listing": "listed", "tools": [Self.held("read_my-note", more: ["title": "read my note", "description": NSNull()])]])
        #expect(untitled.waiting.map(\.serverWords) == [nil])
    }

    @Test func connectionsCarryTheNumberOfToolsThatWait() throws {
        func rows(_ connections: [Any]) throws -> [Wire.Connection] {
            let overview = try JSONDecoder().decode(Wire.Overview.self, from: ConnectionsFixture.data(["connections": connections]))
            #expect(!overview.hasUnreadableRows)
            return overview.connections
        }
        for (file, count) in [("overview-tools-held", 135), ("overview-tools-none-held", 0), ("overview-tools-changed", 0)] {
            let overview = try Self.json("connections-app-v1/\(file).json")
            #expect(try rows(#require(overview["connections"] as? [Any])).map(\.waitingTools) == [count], "\(file)")
        }
        let notOffered = try Self.json("connections-app-v1/tools-not-offered.json")
        #expect(try rows([#require(notOffered["overview_row"])]).map(\.waitingTools) == [0])
        #expect(try rows([Self.json("connections-app-v1/mcp-overview-row.json")]).map(\.waitingTools) == [0])
        let local = try Self.json("connections-local-mcp-v1/rehold.json")
        let afterChange = try #require(local["row_after"] as? Object)
        let changed = try #require(try rows([afterChange]).first)
        #expect(changed.waitingTools == 2 && changed.programChanged)
        // Before the computer has tried to start the other program, only `change` says that it's another one.
        var notYetStarted = afterChange
        notYetStarted["start_error"] = nil
        for (change, isChanged) in [([:] as Object, true), (["differs": ["env"]], true), (nil, false)] {
            notYetStarted["change"] = change
            #expect(try rows([notYetStarted]).map(\.programChanged) == [isChanged], "\(String(describing: change))")
        }
        let afterApproval = try #require(local["row_after_approval"] as? Object)
        let accepted = try #require(try rows([afterApproval]).first)
        #expect(accepted.waitingTools == 1 && !accepted.programChanged)

        // A plugin from the catalog has nothing to answer, and a count that can't be read hides no connection.
        var catalog = try #require(notOffered["overview_row"] as? Object)
        catalog["tools"] = ["held": 3, "usable": 1]
        #expect(try rows([catalog]).map(\.waitingTools) == [0])
        var unreadable = afterChange
        unreadable["tools"] = "two"
        #expect(try rows([unreadable]).map(\.waitingTools) == [0])
    }

    @Test func aToolThatCannotBeShownWholeIsCountedButNotListed() throws {
        let long = String(repeating: "a", count: Wire.WaitingTool.wordsLimit + 1)
        let list = try Self.list(["listing": "listed", "tools": [
            Self.held("good", more: ["description": String(long.dropLast())]),
            Self.held("long", more: ["description": long]),
            Self.held(String(repeating: "n", count: Wire.WaitingTool.nameLimit + 1)),
            Self.held("  "), Self.held("no revision", revision: NSNull()), Self.held("number", more: ["description": 4]),
            Self.held("twice", revision: "sha256:a"), Self.held("twice", revision: "sha256:b"), "text",
            Self.held("secret", more: ["held_reason": "credential_returning_tool"]),
            Self.held("recipients", more: ["held_reason": "recipient_schema_requires_review"]),
            Self.held("off", more: ["status": "off"]),
        ]])
        #expect(list.waiting.map(\.name) == ["good"])
        #expect(list.unshown == 8)
    }

    @Test func anApprovalNamesEachToolOnceAndAtMostAThousandAndTwentyFour() throws {
        let tools = try Self.list(["listing": "listed", "tools": (0..<1_025).map { Self.held("tool_\($0)") }]).waiting
        func params(_ tools: [Wire.WaitingTool]) throws -> [String: any Sendable] {
            try Wire.Request.approveTools(connectionID: "server", tools: tools).checkedParams()
        }
        #expect((try params(Array(tools.prefix(1_024)))["tools"] as? [[String: String]])?.count == 1_024)
        #expect(throws: Wire.InvalidRequest.tools) { try params(tools) }
        #expect(throws: Wire.InvalidRequest.tools) { try params([]) }
        #expect(throws: Wire.InvalidRequest.tools) { try params([tools[0], tools[0]]) }
    }

    @Test func aServersTextKeepsItsLinesAndHidesNoCharacter() {
        #expect(ConnectionToolText.shown(words: "Reads.\r\nThen\u{202E}\u{200B} \u{E0041}👩‍💻") == "Reads.\nThen\\u{202E}\\u{200B} \\u{E0041}👩‍💻")
        #expect(ConnectionToolText.shown(name: "read\u{200D}\npage\u{AD}") == "read\\u{200D}\\u{000A}page\\u{00AD}")
    }
}
