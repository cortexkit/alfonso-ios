import Testing
@testable import Alfonso

enum ChatFoldFixtures {
    static func table() throws -> ChatLevelsTable {
        try #require(ChatLevelsTable.load(onFailure: { Issue.record("Could not load bundled chat tables: \($0)") }))
    }

    static func values(_ id: String, in table: ChatLevelsTable) throws -> ChatLevelsTable.Values {
        try #require(table.levels.first { $0.id == id }).values
    }

    static func source(_ name: String, _ json: String = "{}") -> AgentToolCall {
        AgentToolCall(name: name, argumentsJSON: json, argumentsTruncated: false, outputBytes: nil, index: 0)
    }

    static func call(_ id: String, _ name: String, _ json: String = "{}", notices: [ChatFold.Notice] = []) -> ChatFold.Item {
        .call(ChatFold.Call(id: id, source: source(name, json), notices: notices))
    }

    static func notice(_ id: String) -> ChatFold.Notice {
        ChatFold.Notice(id: id, source: SessionNotice(sender: "Magic Context", text: "Context 41% full", deliveredAs: "result"))
    }

    static func message(_ id: String, _ kind: ChatFold.MessageKind, _ text: String) -> ChatFold.Item {
        let role = kind == .user || kind == .queuedUser ? "user" : "assistant"
        return .message(id: id, kind: kind, source: transcript(id, role: role, text: text))
    }

    static func transcript(_ id: String, role: String, text: String) -> AgentTranscriptMessage {
        AgentTranscriptMessage(ordinal: 0, role: role, messageID: id, text: text, blockSummaries: [])
    }

    static func ids(_ fold: ChatFold) -> [String] {
        fold.rows.map { row in
            switch row {
            case .stretch(let stretch): "\(stretch.id):\(stretch.how.rawValue)"
            case .now(.working): "now:Working"
            case .now(.doing(let words)): "now:\(words)"
            default: row.id
            }
        }
    }

    static func blockIDs(_ block: ChatFold.Block) -> [String] {
        block.entries.flatMap { [$0.id] + $0.notices.map(\.id) }
    }
}

struct ChatFoldTests {
    private typealias F = ChatFoldFixtures

    @Test func stablePrefixLeavesTheFormerNewestOpenStretchToBeDemoted() throws {
        let table = try F.table()
        let values = try F.values("work", in: table)
        let held: [ChatFold.Item] = [F.message("question", .user, "Which build?"),
            F.call("read", "read", #"{"path":"app.log"}"#), F.message("answer", .said, "Build 12.")]
        let additions = [F.call("next", "bash", #"{"command":"make check"}"#)]
        var fold = ChatFold(held, values: values, table: table)
        #expect(F.ids(fold).contains("run:read:Open"))
        let retained = Array(fold.rows.prefix(fold.stablePrefixRowCount))
        #expect(retained.map(\.id) == ["question"])
        fold.append(additions, live: true)
        let full = ChatFold(held + additions, values: values, table: table, live: true)
        #expect(retained + fold.rows.dropFirst(retained.count) == full.rows)
        #expect(F.ids(fold).contains("run:read:Line"))
    }

    @Test func mixedChatClosesTheRunningStretchAndCanOpenItAgain() throws {
        let table = try F.table()
        let values = try mixedValues(in: table)
        let items = mixedChat()
        var fold = ChatFold(Array(items.dropLast()), values: values, table: table, live: true)
        #expect(F.ids(fold) == ["start", "run:r1:Open", "now:Working"])

        fold.append(Array(items.suffix(1)), live: true)
        #expect(F.ids(fold) == ["start", "run:r1:Line", "answer", "now:Working"])
        let line = try stretch(in: fold)
        #expect(line.summary.phrases == ["Read 1 file", "Ran 1 command", "Edited 1 file", "Started 1 worker", "and 2 more"])

        let opened = ChatFold(items, values: values, table: table, chosen: ["run:r1": true])
        #expect(F.ids(opened) == ["start", "run:r1:Open", "answer"])
        let open = try stretch(in: opened)
        #expect(open.parts.map(partIDs) == [["r1", "on-result", "r2", "b1", "e1", "w1"], ["sent"], ["in"]])
        guard case .block(let calls) = try #require(open.parts.first) else {
            Issue.record("The stretch should start with the call block")
            return
        }
        #expect(calls.entries.first?.notices.first?.notice.source.text == "Context 41% full")
        #expect(calls.entries.first?.notices.first?.short == true)
        #expect(calls.entries.first(where: { $0.id == "b1" })?.short == true)
    }

    @Test func aChatHasTheSameRowsWhereverItWasExtended() async throws {
        let table = try F.table()
        let values = try mixedValues(in: table)
        let items = mixedChat()
        let chosen = ["run:r1": true]
        // The older items of a chat are folded once and kept, and the newer
        // ones behind them. Exercise every split.
        let comparisons = await Task.detached {
            let whole = ChatFold(items, values: values, table: table, chosen: chosen)
            return (0...items.count).map { cut in
                var paged = ChatFold(Array(items.prefix(cut)), values: values, table: table,
                                     chosen: chosen, live: true)
                paged.append(Array(items.dropFirst(cut)), live: false)
                return paged.rows == whole.rows
            }
        }.value
        for (cut, equal) in comparisons.enumerated() { #expect(equal, "cut at \(cut)") }
    }

    @Test func renamedToolsFollowTheSameVisibilityChoicesAsTheSavedCalls() throws {
        let table = try F.table()
        var values = try F.values("everything", in: table)
        values.kinds["reads"]?.show = false
        values.kinds["edits"]?.group = false
        values.kinds["housekeeping"]?.show = false
        let moves = [F.call("old", "aft_move"), F.call("new", "move")]
        let undo = F.call("restore", "safety", #"{"op":"restore"}"#)
        let hidden = [F.call("local", "search"), F.call("history", "code_search"),
                      F.call("github", "github_code_search"), F.call("list", "safety", #"{"op":"list"}"#)]
        let fold = ChatFold(moves + hidden + [undo], values: values, table: table)
        try #require(fold.rows.count == 1)
        guard case .block(let block) = try #require(fold.rows.first) else {
            Issue.record("Only the ungrouped edits should be visible")
            return
        }
        #expect(block.entries.map(\.item) == moves + [undo])
    }

    @Test func valuesControlShortFormsAndAppearanceWithoutLosingCallPayloads() throws {
        let table = try F.table()
        var values = try F.values("everything", in: table)
        values.bubbles = true
        values.lines = true
        values.kinds["commands"]?.group = false
        let command = F.call("b1", "bash", #"{"command":"pwd"}"#, notices: [F.notice("n1")])
        let all = ChatFold([command, .reasoning(id: "r1", text: "…")], values: values, table: table)
        #expect(all.appearance == ChatFold.Appearance(bubbles: true, lines: true, time: true, tokens: true, seal: true))
        guard case .block(let standalone) = try #require(all.rows.first) else {
            Issue.record("Ungrouped commands should stand apart")
            return
        }
        let row = try #require(standalone.entries.first)
        #expect(row.item == command)
        #expect(!row.short)
        #expect(row.notices.first?.short == false)

        values.kinds["rides"]?.show = false
        values.kinds["commands"]?.short = true
        values.bubbles = false
        values.lines = false
        values.time = false
        values.tokens = false
        values.seal = false
        let compact = ChatFold([command], values: values, table: table)
        #expect(compact.appearance == ChatFold.Appearance(bubbles: false, lines: false, time: false, tokens: false, seal: false))
        guard case .block(let block) = try #require(compact.rows.first) else {
            Issue.record("Short form doesn't change grouping")
            return
        }
        #expect(block.entries.first?.short == true)
        #expect(block.entries.first?.notices.isEmpty == true)
    }

    @Test func hiddenStretchesShowEnabledItemsAndTheirNoticesDirectly() throws {
        let table = try F.table()
        var values = try F.values("conversation", in: table)
        for id in ["thinking", "commands", "rides", "commentary", "arrivals", "sent"] {
            values.kinds[id]?.show = true
            values.kinds[id]?.group = true
        }
        let command = F.call("command", "bash", notices: [F.notice("result")])
        let hidden = F.call("read", "read", notices: [F.notice("hidden-notice")])
        let input: [ChatFold.Item] = [
            .reasoning(id: "thought", text: "Reviewing"), command, hidden,
            .commentary(id: "words", text: "Checking the answer."),
            .sent(.init(id: "sent", source: F.source("peer_send"))),
            .arrivals(id: "arrival", items: [.init(message: F.transcript("reply", role: "user", text: "Ready"))])
        ]
        var fold = ChatFold(Array(input.prefix(2)), values: values, table: table, live: true)
        guard case .block(let calls) = try #require(fold.rows.first) else {
            Issue.record("Expected the running call outside a stretch")
            return
        }
        #expect(F.blockIDs(calls) == ["thought", "command", "result"])
        #expect(calls.entries.first?.short == true)
        #expect(calls.entries.last?.short == true)
        fold.append(Array(input.dropFirst(2)), live: false)
        let ids = fold.rows.flatMap { row -> [String] in
            if case .block(let block) = row { return F.blockIDs(block) }
            return [row.id]
        }
        #expect(ids == ["thought", "command", "result", "words", "sent", "arrival"])
        #expect(fold.rows == ChatFold(input, values: values, table: table).rows)
        values.stretches = "open"
        #expect(F.ids(ChatFold(input, values: values, table: table)).count == 1)
        #expect(try stretch(in: ChatFold(input, values: values, table: table)).id == "run:thought")
    }

    /// A level that shows no work asks the computer for the messages alone.
    @Test func onlyALevelWithoutAnyWorkShowsNoWork() throws {
        let table = try F.table()
        var values = try F.values("conversation", in: table)
        #expect(values.showsNoWork)
        values.kinds["thinking"]?.show = true
        #expect(!values.showsNoWork)
        values.kinds["thinking"]?.show = false
        values.stretches = "collapsed"
        #expect(!values.showsNoWork)
    }

    private func mixedValues(in table: ChatLevelsTable) throws -> ChatLevelsTable.Values {
        var values = try F.values("activity", in: table)
        values.kinds["rides"]?.show = true
        return values
    }

    private func mixedChat() -> [ChatFold.Item] {
        [F.message("start", .user, "Please check the file."),
         F.call("r1", "read", #"{"path":"a.rs"}"#, notices: [F.notice("on-result")]),
         F.call("hidden", "board", #"{"verb":"show"}"#, notices: [F.notice("hidden-notice")]),
         F.call("r2", "read", #"{"path":"a.rs"}"#),
         F.call("b1", "bash"), F.call("e1", "edit", #"{"path":"a.rs"}"#),
         F.call("w1", "work", #"{"action":"run"}"#),
         .sent(ChatFold.Call(id: "sent", source: F.source("peer_send"))),
         .arrivals(id: "in", items: [.init(message: F.transcript("arrival", role: "user", text: "A reply arrived."))]),
         F.message("answer", .said, "Done.")]
    }

    private func stretch(in fold: ChatFold) throws -> ChatFold.Stretch {
        try #require(fold.rows.compactMap { row -> ChatFold.Stretch? in
            if case .stretch(let stretch) = row { return stretch }
            return nil
        }.first)
    }

    private func partIDs(_ part: ChatFold.Part) -> [String] {
        switch part {
        case .block(let block): F.blockIDs(block)
        case .item(let row): [row.id]
        }
    }
}
