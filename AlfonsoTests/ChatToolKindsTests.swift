import Testing
@testable import Alfonso

struct ChatToolKindsTests {
    @Test func localAndGitHubSearchKeepTheirOwnArguments() {
        let query = "pub fn with_capacity"
        let input = ["query": query, "repo": "sample/example"]
        for name in ["github_code_search", "code_search"] {
            let row = ChatToolKinds.rowText(tool: name, input: input)
            #expect(row.title == query && row.subtitle == "sample/example")
            #expect(row.monospaced && row.symbol == "magnifyingglass")
            #expect(ChatToolKinds.tally(tool: name, input: input).key == ChatToolKinds.tally(tool: "grep", input: [:]).key)
        }
        for name in ["search", "aft_search"] {
            let row = ChatToolKinds.rowText(tool: name, input: input)
            #expect(row.title == query && row.subtitle.isEmpty && !row.monospaced)
            #expect(ChatToolKinds.rowText(tool: name, input: ["pattern": "foo"]).title == "foo")
            let tally = ChatToolKinds.tally(tool: name, input: input)
            #expect(tally.key == ChatToolKinds.tally(tool: "grep", input: [:]).key && tally.verb == "Searched")
        }
    }

    @Test func outlineAndZoomStillCountAsReads() {
        let input = ["target": "src/App.swift"]
        for name in ["outline", "aft_outline", "zoom", "aft_zoom"] {
            let row = ChatToolKinds.rowText(tool: name, input: input)
            #expect(row.title == (name.hasSuffix("outline") ? "App.swift" : "Read a symbol"))
            #expect(ChatToolKinds.tally(tool: name, input: input).key == ChatToolKinds.tally(tool: "read", input: [:]).key)
        }
    }

    @Test func aFileToolsRowIsTheFilesNameThenItsFolder() throws {
        let call = ChatFoldFixtures.source("read", #"{"path": "/Users/someone/Work/app/src/layout.rs", "startLine": 40, "endLine": 90}"#)
        let input = ChatToolKinds.input(for: call)
        let row = ChatToolKinds.rowText(tool: call.name, input: input)
        #expect(row.title == "layout.rs")
        #expect(row.subtitle == "~/Work/app/src")
        #expect(row.cutsMiddle)
        #expect(row.note == .muted("lines 40–90"))
        #expect(ChatToolKinds.kind(of: call, using: try ChatFoldFixtures.table().toolKinds) == "reads")
        let tally = ChatToolKinds.tally(tool: call.name, input: input)
        #expect(tally.verb == "Read" && tally.noun?.plural == "files")
        #expect(tally.things == ["/Users/someone/Work/app/src/layout.rs"])
        #expect(ChatToolKinds.doing(tool: call.name, row: row, tally: tally) == "Reading layout.rs")
    }

    @Test func aCommandIsNamedByWhatItIsForOrElseByItsFirstLine() {
        let described = ChatToolKinds.input(for: ChatFoldFixtures.source("bash", #"{"command": "cargo test\n", "description": "Run the tests"}"#))
        let row = ChatToolKinds.rowText(tool: "bash", input: described)
        #expect(row.title == "Run the tests")
        #expect(!row.monospaced)
        #expect(ChatToolKinds.doing(tool: "bash", row: row, tally: ChatToolKinds.tally(tool: "bash", input: described)) == "Run the tests")
        let bare = ChatToolKinds.input(for: ChatFoldFixtures.source("bash", #"{"command": "\ncargo test --locked\nls"}"#))
        let bareRow = ChatToolKinds.rowText(tool: "bash", input: bare)
        #expect(bareRow.title == "cargo test --locked")
        #expect(bareRow.monospaced)
    }

    @Test func aToolsKindCanTurnOnWhatItIsAsked() throws {
        let rules = try ChatFoldFixtures.table().toolKinds
        #expect(ChatToolKinds.kind(of: ChatFoldFixtures.source("work", #"{"action": "run"}"#), using: rules) == "workers")
        #expect(ChatToolKinds.kind(of: ChatFoldFixtures.source("work", #"{"action": "settle"}"#), using: rules) == "housekeeping")
        #expect(ChatToolKinds.kind(of: ChatFoldFixtures.source("aft_safety", #"{"op": "undo"}"#), using: rules) == "edits")
        #expect(ChatToolKinds.kind(of: ChatFoldFixtures.source("aft_safety", #"{"op": "list"}"#), using: rules) == "housekeeping")
        #expect(ChatToolKinds.kind(of: ChatFoldFixtures.source("a_new_tool"), using: rules) == "other")
    }

    @Test func anUnknownToolShowsByItsName() {
        let tool = "a_new_tool"
        let input = ChatToolKinds.input(for: ChatFoldFixtures.source(tool, #"{"count": 3, "about": "the first words\nand more"}"#))
        let row = ChatToolKinds.rowText(tool: tool, input: input)
        #expect(row.title == "a_new_tool")
        #expect(row.subtitle == "the first words")
        let sum = ChatToolKinds.tally(tool: tool, input: input)
        #expect(sum.verb == "Called a_new_tool")
        #expect(ChatToolKinds.doing(tool: tool, row: row, tally: sum) == "Calling a_new_tool")
    }

    @Test func aPatchReadsLikeAnEditOfItsFiles() throws {
        let one = ChatFoldFixtures.source("patch", #"{"patchText": "*** Begin Patch\n*** Update File: src/sample.txt\n@@\n-an old example\n+a new example\n*** End Patch"}"#)
        let row = ChatToolKinds.rowText(tool: one.name, input: ChatToolKinds.input(for: one))
        #expect(row.title == "sample.txt")
        #expect(row.subtitle == "src")
        #expect(ChatToolKinds.kind(of: one, using: try ChatFoldFixtures.table().toolKinds) == "edits")
        let two = ChatFoldFixtures.source("patch", #"{"patchText": "*** Begin Patch\n*** Update File: src/app/one.rs\n@@\n-a\n+b\n*** Add File: src/app/two.rs\n+c\n*** Update File: src/app/one.rs\n@@\n-d\n+e\n*** End Patch"}"#)
        let twoRow = ChatToolKinds.rowText(tool: two.name, input: ChatToolKinds.input(for: two))
        #expect(twoRow.title == "2 files")
        #expect(twoRow.subtitle == "src/app")
        let apart = ChatFoldFixtures.source("apply_patch", #"{"input": "*** Begin Patch\n*** Delete File: docs/a.md\n*** Update File: src/b.rs\n@@\n-x\n+y\n*** End Patch"}"#)
        let apartRow = ChatToolKinds.rowText(tool: apart.name, input: ChatToolKinds.input(for: apart))
        #expect(apartRow.title == "2 files")
        #expect(apartRow.subtitle == "")
        let unread = ChatFoldFixtures.source("patch", #"{"patchText": "not a patch"}"#)
        #expect(ChatToolKinds.rowText(tool: unread.name, input: ChatToolKinds.input(for: unread)).title == "Patch")
    }

    @Test func aListOfOutputsIsCounted() {
        #expect(ChatToolKinds.namedOutputCount("3-5,8,12-15") == 8)
        #expect(ChatToolKinds.namedOutputCount("") == 0)
        let input = ChatToolKinds.input(for: ChatFoldFixtures.source("ctx_reduce", #"{"drop": "1,2,9"}"#))
        #expect(ChatToolKinds.rowText(tool: "ctx_reduce", input: input).note == .muted("3 outputs"))
    }

    @Test func aRuleUsesTheProjectedInputWhenTheArgumentsAreTruncated() throws {
        let rules = try ChatFoldFixtures.table().toolKinds
        var call = ChatFoldFixtures.source("peer_inbox", #"{"action":"read"#)
        call.argumentsTruncated = true
        call.input = #"{"action":"read"}"#
        #expect(ChatToolKinds.kind(of: call, using: rules) == "reads")
        call.inputTruncatedFields = ["/action"]
        #expect(ChatToolKinds.kind(of: call, using: rules) == "housekeeping")
        call.argumentsJSON = #"{"action":"read"}"#
        call.argumentsTruncated = false
        #expect(ChatToolKinds.kind(of: call, using: rules) == "reads")
    }
}
