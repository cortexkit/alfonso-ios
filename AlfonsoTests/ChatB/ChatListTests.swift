import Foundation
import UIKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The chat list against answers that Chat Views recorded from its runners.
struct ChatListTests {
    private struct Recording {
        let opened: Data
        let notices: [Data]
        /// What stands on the screen in the end.
        let screen: [[String: Any]]

        init(_ name: String) throws {
            let folder = name == "steer" ? "chat-list-steer-pretag" : "chat-list-played-draft-7-pretag"
            let file = TestFolders.fixtures.appendingPathComponent("\(folder)/\(name).json")
            let raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            opened = try JSONSerialization.data(withJSONObject: #require(raw["opened"]))
            notices = try #require(raw["notices"] as? [Any]).map { try JSONSerialization.data(withJSONObject: $0) }
            screen = try #require(raw["screen"] as? [[String: Any]])
        }

    }

    /// A chat on the screen, with its watch open.
    private final class Player {
        let chat: ChatListFollower
        private var watch: UInt64?
        private var time: UInt64 = 0
        /// Where the watch said it goes on, when it was opened.
        private(set) var after: (log: String?, number: UInt64?)

        init(kept: Data = Data()) throws {
            chat = try ChatListFollower(kept: kept)
            for event in [ChatListFollower.Event.shows(.full, between: nil), .connection(true), .watch(true)] {
                for ask in try chat.handle(event, nowMs: 0).asks where ask.isWatch {
                    #expect(ask.method == FedOperation.sessionChatWatch.rawValue)
                    #expect(watch == nil, "one watch is enough")
                    watch = ask.id
                    after = (ask.members["log"] as? String, ask.members["after"] as? UInt64)
                }
            }
            #expect(watch != nil)
        }

        func take(_ notice: Data) throws {
            time += 1
            let output = try chat.handle(.notice(#require(watch)), body: notice, nowMs: time)
            #expect(!output.asks.contains { $0.isWatch }, "nothing was missing")
            #expect(output.drop.isEmpty)
        }
    }

    /// An answer that Chat Views gave to a read.
    private static func read(_ name: String) throws -> [String: Any] {
        let file = TestFolders.fixtures
            .appendingPathComponent("chat-list-draft-11/\(name).json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    private static func entries(_ name: String) throws -> [String: ChatListEntry] {
        let raw = try #require(read(name)["entries"] as? [[String: Any]])
        return Dictionary(uniqueKeysWithValues: try raw.map { (try #require($0["id"] as? String), try #require(ChatListEntry($0))) })
    }

    /// In "steer" the person writes while a command runs, and the message joins the turn after it.
    private static let recordings = ["anthropic", "antigravity", "claude-code", "gemini", "openai-chat", "openai-responses",
                                     "openai-responses-no-summary", "opencode2", "pi", "steer"]

    private static func input(_ level: ChatLevelsTable.Level, in table: ChatLevelsTable) -> ChatFoldApplier.Inputs {
        ChatFoldApplier.Inputs(table: table, values: level.values, agentName: "Sable", agentID: nil)
    }

    @Test(arguments: recordings)
    func aRecordedChatEndsOnItsScreen(_ name: String) throws {
        let recording = try Recording(name)
        let player = try Player()
        for notice in [recording.opened] + recording.notices { try player.take(notice) }
        let screen = try recording.screen.map { try #require(ChatListEntry($0)) }
        #expect(player.chat.entries == screen)
        #expect(Set(player.chat.entries.map(\.id)).count == player.chat.entries.count)
        #expect(player.chat.runs.map(\.count) == [screen.count])
        #expect(!player.chat.entries.contains { ChatListRows.pieces($0).isEmpty }, "an entry draws nothing")
    }

    /// After each notice the rows that were kept equal rows made from nothing,
    /// and none of them changes its place among the others.
    @Test(arguments: recordings)
    func keptRowsAreTheRowsMadeAnew(_ name: String) throws {
        let recording = try Recording(name)
        let table = try #require(ChatLevelsTable.load())
        for level in table.levels {
            let input = Self.input(level, in: table)
            let player = try Player()
            var fold = ChatListFold()
            var before: [AlfonChatEntry] = []
            for notice in [recording.opened] + recording.notices {
                try player.take(notice)
                let shown = ChatListShown(player.chat.entries)
                let kept = fold.update(shown, changedFrom: player.chat.changedFrom, chat: player.chat.state, input: input)
                player.chat.drawn()
                var anew = ChatListFold()
                #expect(kept.rows == anew.update(shown, changedFrom: 0, chat: player.chat.state, input: input).rows)
                #expect(kept.rows.prefix(kept.changedFrom).elementsEqual(before.prefix(kept.changedFrom)))
                #expect(Set(kept.rows.map(\.id)).count == kept.rows.count)
                let (old, new) = (before.map(\.id), kept.rows.map(\.id))
                #expect(old.filter(Set(new).contains) == new.filter(Set(old).contains), "\(level.id): rows changed places")
                before = kept.rows
            }
        }
    }

    /// A Fonso that works through notices ends most turns without a word and is woken again a moment later. Folding its list of steps in
    /// between would exchange the whole screen each time.
    @Test func aTurnThatEndsWithoutAWordMovesNothing() throws {
        let table = try #require(ChatLevelsTable.load()), level = try #require(table.levels.first { $0.id == "activity" })
        var input = Self.input(level, in: table), fold = ChatListFold()
        func rows(_ samples: [ChatListSample], live: Bool) throws -> [AlfonChatEntry] {
            input.live = live
            let entries = try samples.map { try #require(ChatListEntry($0.raw)) }
            // The line at the end says "Working" or keeps its room.
            return fold.update(ChatListShown(entries), changedFrom: 0, chat: nil, input: input).rows.filter {
                if case .fold(let line) = $0 { line.style != .now } else { true }
            }
        }
        func calls(in rows: [AlfonChatEntry]) -> Int { ChatTranscriptFixture.calls(in: rows).count }
        var chat: [ChatListSample] = [.person("Look after the notices.", message: 1)]
            + (2...4).map { .call("read", message: $0, input: ["path": "\($0).txt"]) }
        let atRest = try rows(chat, live: false)
        #expect(calls(in: atRest) == 0, "a chat that opens while nobody works is folded")

        let working = try rows(chat, live: true)
        #expect(calls(in: working) == 3)
        #expect(try rows(chat, live: false) == working)

        chat.append(.call("read", message: 5, input: ["path": "5.txt"]))
        let next = try rows(chat, live: true).map(\.id)
        #expect(working.map(\.id).allSatisfy(next.contains))
        #expect(try calls(in: rows(chat, live: false)) == 4)

        chat.append(.passage("All of them are done.", message: 6))
        #expect(try calls(in: rows(chat, live: true)) == 0, "the answer stands for the work above it")
    }

    /// Somebody reads a chat while nobody works in it, and its last steps stand there as one line. When the Fonso goes on, that line stays as
    /// it is, and the new steps stand below. The line takes them in once the work is over.
    @Test(arguments: [3, 90])
    func whatFoldedAtRestStaysFoldedWhenTheFonsoGoesOn(_ steps: Int) throws {
        let table = try #require(ChatLevelsTable.load()), level = try #require(table.levels.first { $0.id == "activity" })
        var input = Self.input(level, in: table), fold = ChatListFold()
        func rows(_ samples: [ChatListSample], live: Bool, from changed: Int = 0) throws -> [AlfonChatEntry] {
            input.live = live
            let entries = try samples.map { try #require(ChatListEntry($0.raw)) }
            let state = ChatListState(["content": ["activity": ["state": live ? "busy" : "idle"]]])
            return fold.update(ChatListShown(entries), changedFrom: changed, chat: state, input: input).rows.filter {
                if case .fold(let line) = $0 { line.style != .now } else { true }
            }
        }
        func calls(in rows: [AlfonChatEntry]) -> Int { ChatTranscriptFixture.calls(in: rows).count }
        func read(_ message: Int) -> ChatListSample { .call("read", message: message, input: ["path": "\(message).txt"]) }
        var chat: [ChatListSample] = [.person("Look after the notices.", message: 1)] + (2...steps + 1).map(read)
        let atRest = try rows(chat, live: false)
        #expect(calls(in: atRest) == 0)
        let working = try rows(chat, live: true)
        #expect(working == atRest, "nothing moves when it begins to work")

        // A turn that ends without a word, then the next one. Steps that are long gone by then are folded for good.
        for new in 1...60 {
            chat.append(read(steps + 1 + new))
            let now = try rows(chat, live: new % 3 != 0, from: chat.count - 1)
            #expect(Array(now.prefix(atRest.count)) == atRest, "the line still counts \(steps) steps")
            #expect(calls(in: now) == new, "the new ones stand below it")
        }

        // An older page comes in above. The same steps stay under the line.
        let older: [ChatListSample] = [.person("Good morning.", message: -1), .passage("Good morning!", message: 0)]
        let grown = try rows(older + chat, live: true)
        #expect(calls(in: grown) == 60)

        chat.append(.passage("All of them are done.", message: steps + 90))
        let done = try rows(older + chat, live: true)
        #expect(calls(in: done) == 0, "the answer stands for all of the work above it")
    }

    /// The person's own choice counts for the whole stretch.
    @Test func pressingTheShutLineOpensTheStepsBelowItToo() throws {
        let table = try #require(ChatLevelsTable.load()), level = try #require(table.levels.first { $0.id == "activity" })
        var input = Self.input(level, in: table), fold = ChatListFold()
        func rows(_ samples: [ChatListSample], live: Bool) throws -> [AlfonChatEntry] {
            input.live = live
            let entries = try samples.map { try #require(ChatListEntry($0.raw)) }
            let state = ChatListState(["content": ["activity": ["state": live ? "busy" : "idle"]]])
            return fold.update(ChatListShown(entries), changedFrom: 0, chat: state, input: input).rows
        }
        func read(_ message: Int) -> ChatListSample { .call("read", message: message, input: ["path": "\(message).txt"]) }
        let chat: [ChatListSample] = [.person("Look after the notices.", message: 1), read(2), read(3)]
        let line = try #require(rows(chat, live: false).compactMap { row -> String? in
            if case .fold(let line) = row, line.style == .stretch { line.id } else { nil }
        }.first)
        #expect(try ChatTranscriptFixture.calls(in: rows(chat + [read(4)], live: true)).count == 1)

        input.chosen = [line: true]
        fold = fold.anew()
        #expect(try ChatTranscriptFixture.calls(in: rows(chat + [read(4)], live: true)).count == 3)
        input.chosen = [line: false]
        fold = fold.anew()
        #expect(try ChatTranscriptFixture.calls(in: rows(chat + [read(4)], live: true)).isEmpty)
    }

    /// While words come one by one, the row they stand in is the only one that
    /// changes.
    @Test(arguments: recordings)
    func aNewWordChangesOneRow(_ name: String) throws {
        let recording = try Recording(name)
        let table = try #require(ChatLevelsTable.load())
        var words = 0
        for level in table.levels {
            let input = Self.input(level, in: table)
            let values = level.values
            let player = try Player()
            var time = 0.0
            var pace = withUnsafeMutablePointer(to: &time) { time in
                nonisolated(unsafe) let time = time
                return ChatListPace(now: { time.pointee }) { ChatListRows.grows($0, at: values) }
            }
            try player.take(recording.opened)
            pace.receive(player.chat.entries)
            pace.showAll()
            var fold = ChatListFold()
            var rows = fold.update(pace.visible, changedFrom: 0, chat: player.chat.state, input: input).rows
            for notice in recording.notices {
                try player.take(notice)
                pace.receive(player.chat.entries)
                rows = fold.update(pace.visible, changedFrom: player.chat.changedFrom, chat: player.chat.state, input: input).rows
                player.chat.drawn()
                for _ in 0..<18 {
                    time += 1.0 / 60
                    let step = pace.step()
                    guard step != .nothing else { continue }
                    let made = fold.update(pace.visible, changedFrom: nil, chat: player.chat.state, input: input).rows
                    if step == .words {
                        words += 1
                        let front = try #require(pace.frontEntry)
                        #expect(rows.map(\.id) == made.map(\.id))
                        #expect(zip(rows, made).filter { $0 != $1 }.map(\.1.id) == [front.id], "\(level.id): another row changed, or none")
                    }
                    rows = made
                }
            }
            #expect(!pace.isWaiting)
            #expect(rows == { var fold = ChatListFold(); return fold.update(ChatListShown(player.chat.entries), changedFrom: 0,
                                                                            chat: player.chat.state, input: input).rows }())
        }
        // The other recordings have texts too short to come in two steps, and
        // some levels don't show these.
        if name == "antigravity" { #expect(words > 0) }
    }

    /// A chat that is left at any moment stands there again at once, and goes
    /// on from there.
    @Test(arguments: recordings)
    func aChatThatIsLeftComesBackAsItWas(_ name: String) throws {
        let recording = try Recording(name)
        let all = [recording.opened] + recording.notices
        let player = try Player()
        for (index, notice) in all.enumerated() {
            try player.take(notice)
            let back = try Player(kept: player.chat.keep(mostEntries: 1_000, mostBytes: 1_000_000))
            #expect(back.chat.entries == player.chat.entries)
            #expect(back.chat.state == nil, "nobody knows yet whether the Fonso works")
            let log = try #require(back.after.log)
            let number = try #require(back.after.number)
            try back.take(try JSONSerialization.data(withJSONObject: ["log": log, "asOf": number, "after": number] as [String: Any]))
            for later in all[(index + 1)...] { try back.take(later) }
            #expect(back.chat.entries.map(\.id) == recording.screen.compactMap { ChatListEntry($0)?.id })
        }
    }

    /// Every kind of entry, and what its row is made from.
    @Test func everyKindOfEntryIsRead() throws {
        let entries = try Self.entries("every-kind")
        func entry(_ id: String) throws -> ChatListEntry { try #require(entries[id], "\(id)") }
        for entry in entries.values where entry.kind != .chat {
            #expect(entry.kind != .other && entry.state != .other, "\(entry.name)")
            #expect(ChatListRows.pieces(entry).isEmpty == [.empty, .instructions].contains(entry.kind), "\(entry.name)")
        }
        #expect(try entry("m1").message.text == "Is the page ready?")
        #expect(try entry("m1").message.isOwnMessage)
        let photo = try entry("c-photo").message
        #expect(photo.files.map(\.width) == [640] && photo.files.map(\.height) == [160])
        #expect(photo.clientMessageID == "c-photo" && photo.messageID == "m4")
        #expect(try entry("m2#k0").words == "Working on it." && !entry("m2#k0").isFinal)
        #expect(try entry("m6#k0").words == "The banner is cut off.")
        #expect(try entry("m6#ccall_say").words == "The banner is too wide for a phone.")
        #expect(try TranscriptAskQuestion(#require(entry("m6#ccall_ask").message.toolCalls.first)) != nil)
        let failed = try entry("m6#ccall_fail")
        #expect(try failed.state == .failed && #require(failed.message.toolCalls.first).isError)
        #expect(try entry("m5").message.hostCodes == ["interrupted"])
        #expect(try entry("m8").message.wakeResolution?.record?.items.count == 1)
        #expect(try entry("m9").message.wakeResolution?.handOffWords == "Is the release ready to tag?")
        #expect(try entry("m11#k0").message.modelFallback?.answered == "claude-opus-4-8")
        #expect(try entry("m12").message.unreadable)
        #expect(try entry("m14").message.sentBy != nil)
    }

    /// Someone who doesn't use `say`: all the reply's words speak, also the ones
    /// before a call, and a notice stands with the call it came with.
    @Test func plainWordsAndANoticeThatRodeAResult() throws {
        let raw = try #require(Self.read("plain-text")["entries"] as? [[String: Any]])
        let entries = try raw.map { try #require(ChatListEntry($0)) }.filter { $0.kind != .chat }
        #expect(entries.filter(\.isFinal).map(\.words) == ["Let me look.", "Only README.md.", "I'm reading it.", "It has one section."])
        let rode = try #require(entries.first { $0.rode != nil })
        #expect(rode.rode?.sender == "aft" && rode.rode?.text == "The background command finished.")
        let calls = ChatListRows.pieces(entries).compactMap { piece -> ChatFold.Call? in
            if case .call(let call) = piece.item { call } else { nil }
        }
        #expect(calls.map(\.notices.count) == [1, 0])
        #expect(ChatListRows.pieces(entries).count == entries.count - 1)
    }

    /// The unfinished end of a reply that the person stopped keeps its row
    /// and turns pale. The chat takes it away when it goes on.
    @Test(arguments: ["passage", "say"]) @MainActor
    func aStoppedReplyTurnsPaleInItsRow(_ kind: String) throws {
        func rows(_ state: String?) throws -> [AlfonChatEntry] {
            var raw: [String: Any] = ["id": "m5-cut#k0", "kind": kind, "place": "0000000005.00001", "message": "m5-cut", "part": "0",
                                      "turn": "r1", "content": ["text": "The second part is", "callKey": "k"]]
            raw["state"] = state
            return ChatListRows.pieces([try #require(ChatListEntry(raw))]).compactMap(\.entry)
        }
        let writing = try #require(rows("writing").first)
        let stopped = try #require(rows("stopped").first)
        #expect(stopped.isStopped && !writing.isStopped)
        #expect(stopped.id == writing.id && stopped != writing)

        let cell = TranscriptRowCell(frame: CGRect(x: 0, y: 0, width: 390, height: 80))
        let row = try #require(cell.contentView.subviews.first)
        cell.render(entry: stopped, onSelectCall: { _ in })
        #expect(row.alpha < 1)
        // The cell is used again for another message.
        cell.render(entry: writing, onSelectCall: { _ in })
        #expect(row.alpha == 1)
    }

    /// What a step says of itself comes with each of its entries and shows
    /// once: under the words it ends with, or in a row of its own.
    @Test func aStepsNoteShowsOnce() throws {
        let step: [String: Any] = ["completedAtMs": 3_000, "error": ["name": "APIError", "message": "Overloaded"]]
        func entry(_ kind: String, _ part: Int, _ content: [String: Any], message: Int = 2) throws -> ChatListEntry {
            try #require(ChatListEntry([
                "id": "m\(message)#\(part)", "kind": kind, "place": "000000000\(message).0000\(part)", "message": "m\(message)",
                "ordinal": message, "atMs": 2_000, "content": content.merging(["step": step]) { $1 }]))
        }
        func notes(_ entries: [ChatListEntry]) -> [String] {
            ChatListRows.pieces(entries).compactMap { piece in
                guard case .turn(let turn)? = piece.entry, turn.hasStepNote else { return nil }
                return turn.text
            }
        }
        let words = try entry("passage", 0, ["text": "Let me look."])
        let call = try entry("call", 1, ["tool": "bash", "callKey": "k", "arguments": "{}"])
        let reply = try entry("passage", 1, ["text": "Done.", "final": true])
        #expect(words.message.replyError != nil)
        #expect(notes([words, call]) == [""], "below the call, once")
        #expect(notes([words, reply]) == ["Done."], "under the reply's words")
        #expect(try notes([words, call, entry("passage", 0, ["text": "Next."], message: 3)]) == ["", ""], "each step its own")
        // A step without a word or a call has only its note.
        let empty = try entry("empty", 0, [:])
        #expect(ChatListRows.pieces([empty]).count == 1 && notes([empty]) == [""])
    }

    /// What its host did to the Fonso is said in the app's own words.
    @Test func whatTheHostDidIsARowOfItsOwn() throws {
        let entry = try #require(Self.entries("every-kind")["m5"])
        let piece = try #require(ChatListRows.pieces([entry]).first)
        guard case .message(_, .other, _) = piece.item, case .turn(let turn)? = piece.entry else {
            Issue.record("no row of its own")
            return
        }
        #expect(turn.isHostOnly && turn.hostNotes == ["You stopped the previous reply."])
    }

    /// A call says how far it is with its entry's state. Its page can read it
    /// whole only once it's stored.
    @Test(arguments: [("writing", ToolCallPhase.running), ("running", .running), ("unanswered", .unanswered), (nil, nil)] as [(String?, ToolCallPhase?)])
    func aCallKnowsHowFarItIs(_ state: String?, phase: ToolCallPhase?) throws {
        var raw: [String: Any] = ["id": "m2#2", "kind": "call", "place": "0000000002.00002", "message": "m2",
                                  "content": ["tool": "bash", "callId": "c", "callKey": "m2/c"]]
        raw["state"] = state
        let live = try #require(ChatListEntry(raw)?.message.toolCalls.first)
        #expect(live.phase == phase && live.messageOrdinal == nil)
        raw["ordinal"] = 2
        let stored = try #require(ChatListEntry(raw)?.message.toolCalls.first)
        #expect(stored.phase == phase && stored.messageOrdinal == 2)
    }

    @Test(arguments: ["instructions", "closing"])
    func whatIsNotForTheChatHasNoRow(_ kind: String) throws {
        let entry = try #require(ChatListEntry(["id": "m1", "kind": kind, "place": "0000000001", "message": "m1",
                                                "content": ["text": "Be brief."]]))
        #expect(ChatListRows.pieces(entry).isEmpty)
    }

    /// An open call's page follows its call: it hears of other calls, and of a
    /// notice that comes with the result later.
    @Test func aCallsPageHearsOfCallsAndNotices() async throws {
        let raw = try #require(Self.read("plain-text")["entries"] as? [[String: Any]])
        let entries = try raw.map { try #require(ChatListEntry($0)) }.filter { $0.kind != .chat }
        let notice = try #require(entries.firstIndex { $0.rode != nil })
        let call = try #require(entries[..<notice].last { $0.kind == .call }?.message.toolCalls.first?.callKey)
        let drawer = ChatListDrawer(table: ChatLevelsTable.load())
        func draw(_ count: Int, from: Int) async -> ChatListDrawer.Drawing {
            await drawer.draw(.init(view: .full, entries: Array(entries.prefix(count)),
                                    runs: [.init(count: count, from: nil, before: nil, entriesAbove: nil)],
                                    state: nil, changedFrom: from, trouble: nil, refused: nil, openings: 1), settings: .init())
        }
        let before = await draw(notice, from: 0)
        #expect(before.calls == 1 && before.notices.isEmpty)
        let after = await draw(notice + 1, from: notice)
        #expect(after.notices.mapValues { $0.map(\.text) } == [call: ["The background command finished."]])
        let whole = await draw(entries.count, from: notice + 1)
        #expect(whole.calls > before.calls)
        #expect(whole.notices[call]?.count == 1)
        // The same chat once more changes nothing.
        let again = await draw(entries.count, from: entries.count)
        #expect(again.notices[call]?.count == 1)
    }

    /// The same chat in the Simple view has the same rows as Simple draws.
    @Test func theSimpleViewHasOnlyWhatSpeaks() throws {
        let simple = try Self.entries("every-kind-simple").values.filter { $0.kind != .chat }
        #expect(!simple.contains { [.thinking, .arrival, .empty].contains($0.kind) })
        #expect(simple.contains { $0.kind == .say } && simple.contains { $0.kind == .askAnswer })
    }

    /// A harness can write several messages of the person's, and a notice, into
    /// one stored message. Each is a row of its own, under its own name.
    @Test func severalMessagesInOneAreSeveralRows() throws {
        let entries = try #require(Self.read("several-in-one")["entries"] as? [[String: Any]]).map { try #require(ChatListEntry($0)) }
        let pieces = ChatListRows.pieces(entries.filter { $0.message.messageID == "m1" })
        #expect(pieces.map(\.item.id) == [AlfonChatEntry.sentID("c-first"), AlfonChatEntry.sentID("c-second"), "e:arrival:m1#s2"])
        #expect(entries.prefix(2).map(\.message.clientMessageID) == ["c-first", "c-second"])
        #expect(entries.prefix(2).map(\.message.text) == ["First thing.", "Second thing."])
    }

    @Test func aMessageThatWaitsSaysSo() throws {
        let entry = try #require(Self.entries("waiting")["c-1"])
        #expect(entry.waits && entry.state == .waiting && entry.words.isEmpty)
        #expect(entry.id == AlfonChatEntry.sentID("c-1"), "the row the outbox drew")
        #expect(entry.message.text == "And the hour before that?")
        let queued = try #require(entry.unplaced)
        #expect(queued["state"] == .text("queued"))
        guard case let .object(held)? = queued["held"] else { Issue.record("Missing the held receipt"); return }
        #expect(held["untilMs"] == .integer(1_797_941_400_000))
    }

    @Test func theChatsOwnStateIsRead() throws {
        let states = try Self.read("chat-states").mapValues { ChatListState(["content": $0]) }
        #expect(states.values.allSatisfy { $0.harness == "broca" && $0.attachments?.maxImages == 4 })
        #expect(states.allSatisfy { ($0.value.messageTool == "say") == ($0.key != "everything-named") })
        let running = try #require(states["working"]?.running)
        #expect(running.id == "e:call:m2#ccall_run" && running.source.name == "bash" && running.source.phase == .running)
        let named = try #require(states["everything-named"])
        #expect(named.running == nil && named.nextSendModel?.model == "claude-opus-5")
        #expect(named.fallback?.answered == "anthropic/claude-opus-4-8")
        #expect(states["working"]?.activity == .busy && states["done"]?.activity == .idle)
        #expect(states["waits"]?.lastRun?.awaits?.reason == "provider_retry")
        #expect(states["stopped-by-an-error"]?.lastRun?.error?.limitWindow == "five_hour")
        #expect(states["takes-in-its-history"]?.takesInHistory == true && states["done"]?.takesInHistory == false)
        #expect(states["host-unknown"]?.hostIsUnknown == true && states["working"]?.hostIsUnknown == false)
        // One state names the types of file that may go with a message. The
        // others name only their kinds.
        #expect(states.values.allSatisfy { $0.attachable.acceptedMimeTypes == ["image/png", "image/jpeg", "application/pdf"] })
    }
}
