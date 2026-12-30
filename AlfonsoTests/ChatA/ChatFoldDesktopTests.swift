import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ChatFoldDesktopTests {
    private typealias F = ChatFoldFixtures
    private typealias Tally = ChatToolKinds.Tally

    @Test func aStretchsLineCountsEachThingOnceInTheOrderKindsFirstHappened() {
        var summary = ChatFold.SummaryBuilder()
        for item in [read("r1", "a.rs"), ran("b1"), read("r2", "a.rs"), read("r3", "b.rs"), ran("b2"), ran("b3")] {
            record(item, in: &summary)
        }
        record(pm("m1"), in: &summary)
        record(pm("m2"), in: &summary)
        record(arrived("in", 3), in: &summary)
        #expect(summary.result.phrases == ["Read 2 files", "Ran 3 commands", "Sent 2 PMs", "3 arrived"])
    }

    @Test func aKindWithNoNounIsSaidByItsVerbWithHowManyTimes() {
        var summary = ChatFold.SummaryBuilder()
        let stamp = Tally(verb: "Stamped old outputs", once: true)
        let board = Tally(verb: "Updated the board")
        let web = Tally(verb: "Searched the web")
        summary.record(F.call("s1", "ctx_reduce"), tally: stamp)
        summary.record(F.call("s2", "ctx_reduce"), tally: stamp)
        summary.record(F.call("b1", "board"), tally: board)
        summary.record(F.call("b2", "board"), tally: board)
        summary.record(F.call("w1", "web_search"), tally: web)
        summary.record(F.call("x", "unknown"))
        #expect(summary.result.phrases == ["Stamped old outputs", "Updated the board 2 times", "Searched the web", "Made 1 call"])
    }

    /// Only a `write` saves a memory: each `ctx_memory` action is counted on
    /// its own, in the desktop's words, so a stretch never says it saved what
    /// it archived or left unchanged. A look-up can take several memories in
    /// one call, so it isn't counted.
    @Test func eachMemoryActionCountsApartAndOnlyAWriteSaves() {
        var summary = ChatFold.SummaryBuilder()
        for (id, action) in [("m1", "write"), ("m2", "write"), ("m3", "accept"), ("m4", "keep"), ("m5", "keep"),
                             ("m6", "archive"), ("m7", "get"), ("m8", "get")] {
            summary.record(F.call(id, "ctx_memory"), tally: ChatToolKinds.tally(tool: "ctx_memory", input: ["action": action]))
        }
        #expect(summary.result.phrases
            == ["Saved 2 memories", "Accepted 1 memory change", "Kept 2 memories unchanged", "Archived 1 memory", "and 1 more"])
        var lookUps = ChatFold.SummaryBuilder()
        for id in ["g1", "g2"] {
            lookUps.record(F.call(id, "ctx_memory"), tally: ChatToolKinds.tally(tool: "ctx_memory", input: ["action": "get"]))
        }
        #expect(lookUps.result.phrases == ["Looked up memories"])
    }

    @Test func aLineNamesFourKindsAndSaysHowManyMore() {
        var summary = ChatFold.SummaryBuilder()
        for n in 0..<6 { summary.record(F.call("c\(n)", "unknown"), tally: Tally(verb: "Did \(n)")) }
        #expect(summary.result.phrases == ["Did 0", "Did 1", "Did 2", "Did 3", "and 2 more"])
    }

    @Test func aStretchThatOnlyThoughtSaysSoAndOneWithNothingSaysNothing() {
        var thought = ChatFold.SummaryBuilder()
        thought.record(.reasoning(id: "t", text: "…"))
        #expect(thought.result.phrases == ["Thought"])
        var words = ChatFold.SummaryBuilder()
        words.record(.commentary(id: "c", text: "Reading both files now."))
        #expect(words.result.phrases.isEmpty)
    }

    @Test func aStretchsTimeAndCostComeFromItsCalls() throws {
        var first = F.source("bash")
        first.startedAtMs = 1_000
        first.finishedAtMs = 4_000
        var second = F.source("bash")
        second.startedAtMs = 5_000
        second.finishedAtMs = 66_000
        second.isError = true
        var summary = ChatFold.SummaryBuilder()
        record(.call(.init(id: "a", source: first, context: .init(tokens: .init(tokens: 1_200)))), in: &summary)
        record(.call(.init(id: "b", source: second, context: .init(tokens: .init(tokens: 11_300, estimated: true)))), in: &summary)
        record(.call(.init(id: "c", source: F.source("bash"), context: .init(tokens: .init(tokens: 900), dropped: true))), in: &summary)
        let sum = summary.result
        #expect(sum.took == "1 m 05 s")
        #expect(sum.long == nil)
        let count = try #require(sum.tokens)
        #expect(count.tokens == 12_500)
        #expect(count.estimated)
        #expect(sum.failed == 1)
        #expect(ChatFold.thousands(count.tokens) == "12,500")
    }

    @Test func lengthsOfTimeReadInWords() {
        #expect(ChatFold.lasted(840) == "840 ms")
        #expect(ChatFold.lasted(3_240) == "3.2 s")
        #expect(ChatFold.lasted(45_400) == "45 s")
        #expect(ChatFold.lasted(125_000) == "2 m 05 s")
        #expect(ChatFold.lasted(119_600) == "2 m 00 s")
        #expect(ChatFold.lasted(4_800_000) == "1 h 20 m")
    }

    private func record(_ item: ChatFold.Item, in summary: inout ChatFold.SummaryBuilder) {
        if case .call(let call) = item {
            summary.record(item, tally: ChatToolKinds.tally(tool: call.source.name, input: ChatToolKinds.input(for: call.source)))
        } else {
            summary.record(item)
        }
    }

    private func read(_ id: String, _ path: String, notices: [ChatFold.Notice] = []) -> ChatFold.Item {
        F.call(id, "read", #"{"path":"\#(path)"}"#, notices: notices)
    }

    private func ran(_ id: String) -> ChatFold.Item { F.call(id, "bash") }

    private func pm(_ id: String) -> ChatFold.Item {
        .sent(ChatFold.Call(id: id, source: F.source("peer_send", #"{"peer_name":"CLOVER","message":"…"}"#)))
    }

    private func arrived(_ id: String, _ rows: Int) -> ChatFold.Item {
        .arrivals(id: id, items: (0..<rows).map { n in
            var message = F.transcript("\(id)-\(n)", role: "user", text: "…")
            message.speaksFor = TranscriptSpeaksFor(agentId: "CLOVER")
            return .init(message: message)
        })
    }
}

extension ChatFoldDesktopTests {
    @Test func notesWithoutWorkKeepTheirPlaceWithoutAHeading() throws {
        let notes: [ChatFold.Item] = [.commentary(id: "one", text: "Looking now."),
                                      .commentary(id: "two", text: "I found it.")]
        let answer = F.message("answer", .said, "The gate is green.")
        for level in ["conversation", "activity", "work", "everything"] {
            let visible = level == "work" || level == "everything"
            let expected = visible ? ["one", "two", "answer"] : ["answer"]
            var fold = try shown(notes, level: level)
            #expect(F.ids(fold) == Array(expected.dropLast()), "\(level) before the answer")
            fold.append([answer], live: false)
            #expect(F.ids(fold) == expected, "\(level) on append")
            let whole = try shown(notes + [answer], level: level)
            #expect(fold.rows == whole.rows, "\(level) on reopen")
        }
        var work = try shown([ran("check"), F.message("first", .said, "Done.")], level: "work")
        work.append(notes + [answer], live: false)
        #expect(F.ids(work) == ["run:check:Open", "first", "one", "two", "answer"])
        work.append([ran("next")], live: false)
        #expect(F.ids(work) == ["run:check:Line", "first", "one", "two", "answer", "run:next:Open"])
    }

    @Test func conversationShowsMessagesAlone() throws {
        let fold = try shown(turn(), level: "conversation")
        #expect(F.ids(fold) == ["u1", "s1", "u2", "s2"])
    }

    @Test func activityShowsOneLineForEachStretchAndAPressOpensIt() throws {
        let items = turn()
        let shut = try shown(items, level: "activity")
        #expect(F.ids(shut) == ["u1", "run:r1:Line", "s1", "u2", "run:b1:Line", "s2"])
        let second = try stretch(shut.rows[4])
        #expect(second.summary.phrases == ["Ran 2 commands"])
        #expect(second.newest)
        let open = try shown(items, level: "activity", chosen: ["run:r1": true])
        #expect(F.ids(open)[1] == "run:r1:Open")
    }

    @Test func workOpensTheNewestStretchAndLeavesHousekeepingOut() throws {
        let fold = try shown(turn(), level: "work")
        // A work note stays where it was written, so the steps before and after it are two stretches.
        #expect(F.ids(fold) == ["u1", "run:t1:Line", "s1", "u2", "run:b1:Line", "c1", "run:b2:Open", "s2"])
        let table = try F.table()
        var grouping = try F.values("work", in: table)
        grouping.kinds["commentary"]?.group = true
        let newest = try stretch(ChatFold(turn(), values: grouping, table: table).rows[4])
        let parts = newest.parts.map { part in
            switch part {
            case .block(let block): F.blockIDs(block).joined(separator: "+")
            case .item(let row): row.id
            }
        }
        #expect(parts == ["b1", "c1", "b2"])
    }

    @Test func aStretchStandsAsThePersonLastLeftIt() throws {
        let items = turn()
        let chosen = ["run:b1": false, "run:t1": true]
        let work = try shown(items, level: "work", chosen: chosen)
        #expect(F.ids(work) == ["u1", "run:t1:Open", "s1", "u2", "run:b1:Line", "c1", "run:b2:Open", "s2"])
        let everything = try shown(items, level: "everything", chosen: chosen)
        #expect(everything.rows.allSatisfy { row in
            if case .stretch(let stretch) = row { return stretch.how == .full }
            return true
        })
    }

    @Test func everythingShowsEveryStretchInFullWithWhatCameWithResults() throws {
        let fold = try shown(turn(), level: "everything")
        #expect(F.ids(fold) == ["u1", "run:t1:Full", "s1", "u2", "run:b1:Full", "c1", "run:b2:Full", "s2"])
        let first = try stretch(fold.rows[1])
        #expect(F.blockIDs(try firstBlock(first)) == ["t1", "r1", "n1"])
    }

    @Test func whatCameWithAResultGoesWhereItsCallGoes() throws {
        let items = [F.call("h1", "board", notices: [F.notice("n-hidden")]),
                     read("r1", "a.rs", notices: [F.notice("n-shown")])]
        let table = try F.table()
        var view = try F.values("work", in: table)
        let folded = ChatFold(items, values: view, table: table)
        #expect(F.blockIDs(try firstBlock(stretch(folded.rows[0]))) == ["r1", "n-shown"])
        view.kinds["reads"]?.group = false
        let apart = ChatFold(items, values: view, table: table)
        guard case .block(let block) = try #require(apart.rows.first) else {
            Issue.record("The reads should stand in a separate block")
            return
        }
        #expect(F.blockIDs(block) == ["r1", "n-shown"])
    }

    /// Every level ends a working Alfonso's chat with a line, as the desktop
    /// does. At Conversation, which hides the stretches, it says what the
    /// newest call does, or that the Alfonso thinks; wherever the stretches
    /// show, even as one line, it only says "Working".
    @Test func aWorkingAlfonsoHasALineAtTheChatsEnd() throws {
        var items = turn()
        items.removeLast()
        items.append(F.call("b9", "bash", #"{"description":"Running the tests"}"#))
        let quiet = try shown(items, level: "conversation", live: true)
        #expect(quiet.rows.last == .now(.doing("Running the tests")))
        for level in ["activity", "work", "everything"] {
            let folded = try shown(items, level: level, live: true)
            #expect(folded.rows.last == .now(.working), "\(level)")
        }
        let active = try shown(items, level: "work", live: true)
        #expect(Array(F.ids(active).suffix(2)) == ["run:b2:Open", "now:Working"])
        let thinking = try shown([F.message("u", .user, "Hello")], level: "conversation", live: true)
        #expect(thinking.rows.last == .now(.doing("Thinking")))
        let idle = try shown(items, level: "conversation", live: false)
        #expect(idle.rows.last?.id != "now")
    }

    /// A turn is mostly thinking. So the line keeps the last step until the next one begins, also while the Fonso thinks or writes.
    @Test func theLineKeepsTheLastStepUntilTheNextOne() throws {
        let table = try F.table()
        let asked = [F.message("u", .user, "Run them"), F.call("k1", "bash", #"{"description":"Run the tests"}"#)]
        var fold = ChatFold(asked, values: try F.values("conversation", in: table), table: table)
        fold.append([], live: true)
        #expect(fold.rows.last == .now(.doing("Run the tests")))
        fold.append([F.message("r", .reply, "All of them pass.")], live: true)
        #expect(fold.rows.last == .now(.doing("Run the tests")))
        fold.append([F.message("u2", .user, "Thanks")], live: true)
        #expect(fold.rows.last == .now(.doing("Thinking")))
        fold.append([], live: false)
        #expect(fold.rows.last?.id != "now")
    }

    /// While the model still writes a command, nobody knows it yet. The line
    /// says so rather than showing the tool's bare name.
    @Test func aCommandThatIsStillBeingWrittenIsSaidToBe() async throws {
        var call = ChatListSample.call("bash", message: 2, state: "writing")
        call.raw["content"] = ["tool": "bash", "callId": "c0"]
        let rows = await ChatListSample.drawing([.person("Run them", message: 1), call, .chat(isWorking: true)],
                                                values: try F.values("conversation", in: F.table())).rows
        #expect(rows.last == ChatFoldApplier.nowLine("Writing a command\u{2026}"))
    }

    private func turn() -> [ChatFold.Item] {
        [F.message("u1", .user, "Hello"),
         .reasoning(id: "t1", text: "…"), read("r1", "a.rs", notices: [F.notice("n1")]),
         F.message("s1", .said, "Done."), F.message("u2", .user, "Hello"), ran("b1"),
         .commentary(id: "c1", text: "Now the tests."), ran("b2"), F.call("h1", "board"),
         F.message("s2", .said, "Done.")]
    }

    private func shown(_ items: [ChatFold.Item], level: String, chosen: [String: Bool] = [:], live: Bool = false) throws -> ChatFold {
        let table = try F.table()
        return ChatFold(items, values: try F.values(level, in: table), table: table, chosen: chosen, live: live)
    }

    private func stretch(_ row: ChatFold.Row) throws -> ChatFold.Stretch {
        try #require({
            if case .stretch(let stretch) = row { return stretch }
            return nil
        }() as ChatFold.Stretch?)
    }

    private func firstBlock(_ stretch: ChatFold.Stretch) throws -> ChatFold.Block {
        try #require({
            if case .block(let block) = stretch.parts.first { return block }
            return nil
        }() as ChatFold.Block?)
    }
}
