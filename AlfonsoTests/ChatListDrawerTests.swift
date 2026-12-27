import Foundation
import Synchronization
import Testing
@testable import Alfonso

/// What a chat's screen gets to draw when it stands in an old part of the
/// chat, and when something in the chat goes away again.
struct ChatListDrawerTests {
    private static func lines(_ messages: ClosedRange<Int>) -> [ChatListSample] {
        messages.map { .person("line \($0)", message: $0) }
    }

    /// A chat of which the phone holds the stretches `runs`, one after the
    /// other, with something missing between them.
    private static func chat(_ runs: [[ChatListSample]], changedFrom: Int?, touching: Bool = false, openings: Int = 1,
                             state: ChatListSample = .chat(isWorking: false)) -> ChatListFeed.Snapshot {
        ChatListFeed.Snapshot(
            view: .full, entries: runs.flatMap(ChatListSample.read),
            runs: runs.enumerated().map { index, run in
                let next = index + 1 < runs.count ? runs[index + 1].first?.place : nil
                return .init(count: run.count, from: index == 0 ? nil : run.first?.place,
                             before: next.map { touching ? $0 : $0 + ".gap" }, entriesAbove: nil)
            },
            state: ChatListState(state.raw), changedFrom: changedFrom, trouble: nil, refused: nil, openings: openings)
    }

    private static func settings(at name: String? = nil,
                                 _ values: ChatLevelsTable.Values = ChatTranscriptFixture.everything) -> ChatListDrawer.Settings {
        var settings = ChatListDrawer.Settings(values: values)
        settings.agentName = "Sable"
        settings.standsAt = name
        return settings
    }

    private static func texts(_ drawing: ChatListDrawer.Drawing) -> [String] {
        drawing.rows.compactMap { if case .turn(let turn) = $0 { turn.text } else { nil } }
    }

    private static func drawer() -> ChatListDrawer { ChatListDrawer(table: ChatLevelsTable.load()) }

    /// A module's notice. A newer one about the same thing takes its place.
    private static func notice(_ message: Int, about thing: String? = nil) -> ChatListSample {
        var record: [String: Any] = ["sender": "aft", "view": "nv1:aft:task:1", "data": ["title": "Build \(message)"]]
        record["key"] = thing
        return .arrival("Something happened.", message: message, sender: "aft", ["noticeRecord": record])
    }

    /// Somebody reads an old place while the chat goes on at its end.
    @Test func newsBehindAnOldPlaceLeavesItAsItIs() async throws {
        let drawer = Self.drawer()
        let old = Self.lines(1...20)
        let before = await drawer.draw(Self.chat([old, Self.lines(100...140)], changedFrom: 0), settings: Self.settings(at: "m5"))
        #expect(Self.texts(before) == (1...20).map { "line \($0)" } && before.missesBelow)
        for newest in [140, 141] {
            let after = await drawer.draw(Self.chat([old, Self.lines(100...newest)], changedFrom: 60), settings: Self.settings(at: "m5"))
            #expect(Self.texts(after) == Self.texts(before) && after.number == before.number)
            #expect(after.entriesNumber == before.entriesNumber)
        }
    }

    /// What was missing between an old place and the chat's end turns out to be
    /// nothing, or it's read: then both are one stretch.
    @Test func stretchesThatMeetAreDrawnAsOne() async throws {
        let drawer = Self.drawer()
        let runs = [Self.lines(1...20), Self.lines(21...30)]
        let before = await drawer.draw(Self.chat(runs, changedFrom: 0), settings: Self.settings(at: "m5"))
        #expect(Self.texts(before).last == "line 20")
        let after = await drawer.draw(Self.chat(runs, changedFrom: nil, touching: true), settings: Self.settings(at: "m5"))
        #expect(Self.texts(after) == (1...30).map { "line \($0)" } && !after.missesBelow)
    }

    /// The entry that a jump led to goes, or another level doesn't have it.
    @Test func thePlaceStaysWhenItsEntryGoes() async throws {
        let drawer = Self.drawer()
        let old = Self.lines(1...20), end = Self.lines(100...140)
        _ = await drawer.draw(Self.chat([old, end], changedFrom: 0), settings: Self.settings(at: "m5"))
        let after = await drawer.draw(Self.chat([old.filter { $0.id != "m5" }, end], changedFrom: 4), settings: Self.settings(at: "m5"))
        #expect(Self.texts(after).first == "line 1" && Self.texts(after).last == "line 20")
    }

    /// Two calls at once: each has the notices that came with its own result,
    /// though all of them stand behind the last call.
    @Test func aNoticeStandsWithItsOwnCall() async throws {
        let samples: [ChatListSample] = [
            .call("bash", message: 1, part: 0, input: ["command": "make"]),
            .call("read", message: 1, part: 1, input: ["path": "a.txt"]),
            .rode(["sender": "aft", "text": "The build is over."], message: 1, part: 0),
        ]
        let drawing = await ChatListSample.drawing(samples)
        #expect(drawing.notices.mapValues { $0.map(\.text) } == ["k1.0": ["The build is over."]])
        let notices = ChatListRows.pieces(ChatListSample.read(samples)).compactMap { piece -> Int? in
            if case .call(let call) = piece.item { call.notices.count } else { nil }
        }
        #expect(notices == [1, 0])
        // The notice goes again.
        let drawer = Self.drawer()
        _ = await ChatListSample.drawing(samples, by: drawer)
        #expect(await ChatListSample.drawing(Array(samples.prefix(2)), changedFrom: 2, by: drawer).notices.isEmpty)
    }

    /// The card of a module's notice couldn't be fetched. The next notice with
    /// that card gets it once the computer answers again.
    @Test func aCardThatCouldNotBeFetchedIsAskedForAgain() async throws {
        let asked = Mutex(0)
        let drawer = ChatListDrawer(table: ChatLevelsTable.load(), templates: { records in
            asked.withLock { $0 += records.count }
            return [:]
        })
        func notice(_ message: Int) -> ChatListSample { Self.notice(message) }
        try #require(ChatListSample.read([notice(1)]).first?.message.wakeResolution?.notice != nil, "the sample has a card")
        _ = await drawer.draw(Self.chat([[notice(1)]], changedFrom: 0), settings: Self.settings())
        _ = await drawer.draw(Self.chat([[notice(1), notice(2)]], changedFrom: 1), settings: Self.settings())
        #expect(asked.withLock { $0 } == 1, "not with every message while the computer can't be reached")
        _ = await drawer.draw(Self.chat([[notice(1), notice(2), notice(3)]], changedFrom: 2, openings: 2), settings: Self.settings())
        #expect(asked.withLock { $0 } == 2)
    }

    /// Rows that are kept from drawing to drawing are the rows a fresh drawer
    /// makes, also when an older notice comes back because the newer one that
    /// had replaced it was taken away.
    @Test func whatComesBackStandsWhereItStood() async throws {
        func notice(_ message: Int) -> ChatListSample { Self.notice(message, about: "build") }
        let older = Self.lines(1...4) + [notice(5)] + Self.lines(6...150)
        try #require(ChatListSample.read([notice(5)]).first?.message.wakeResolution?.notice?.record.foldKey != nil)
        let drawer = Self.drawer()
        let hidden = await drawer.draw(Self.chat([older + [notice(151)]], changedFrom: 0), settings: Self.settings())
        #expect(!hidden.rows.contains { $0.id.hasPrefix("e:arrival:m5") })
        let back = await drawer.draw(Self.chat([older], changedFrom: 150), settings: Self.settings())
        let anew = await Self.drawer().draw(Self.chat([older], changedFrom: 0), settings: Self.settings())
        #expect(back.rows == anew.rows)
        #expect(Set(back.rows.map(\.id)).count == back.rows.count, "no row stands twice")
    }

    /// The words that a reply had when the person stopped it stay until the chat goes on. The model never gets them, and one line
    /// below them says so. How the run ended is said beside it only if that isn't the person's own stop.
    @Test(arguments: [(nil, []), ("cancelled", []), ("interrupted", ["The reply was interrupted before it finished."])]
        as [(String?, [String])])
    func aStoppedReplyKeepsItsWordsAndSaysWhatTheyAre(_ ending: String?, _ more: [String]) async throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/chat-list-stopped-v3/stopped.json")
        let recording = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: [[String: Any]]])
        var held: [String: ChatListSample] = [:]
        func chat(after step: String) throws -> ChatListFeed.Snapshot {
            for answer in try #require(recording[step]) {
                for sample in try #require(answer["entries"] as? [[String: Any]]).map(ChatListSample.init) {
                    held[sample.id] = sample.raw["state"] as? String == "withdrawn" ? nil : sample
                }
            }
            var state = try #require(held["chat"])
            if let ending { state.content["lastRun"] = ["runId": "r1", "state": ending] }
            return Self.chat([held.values.filter { $0.id != "chat" }.sorted { $0.place < $1.place }], changedFrom: 0, state: state)
        }
        func lines(_ drawing: ChatListDrawer.Drawing) -> [String] {
            drawing.rows.compactMap { if case .runOutcome(let run) = $0 { run.reportingText } else { nil } }
        }
        let drawer = Self.drawer()
        for step in ["opened", "written"] { _ = await drawer.draw(try chat(after: step), settings: Self.settings()) }

        let stopped = await drawer.draw(try chat(after: "stopped"), settings: Self.settings())
        #expect(lines(stopped) == ["Stopped. The model doesn't have this part."] + more)
        let end = stopped.rows.firstIndex { $0.isStopped }, words = try #require(end)
        #expect(stopped.rows[words + 1] == .runOutcome(.stoppedPart))
        #expect(Set(stopped.rows.map(\.id)).count == stopped.rows.count)

        // Without the words there's nothing that the line could be about.
        let conversation = await Self.drawer().draw(
            try chat(after: "stopped"), settings: Self.settings(ChatTranscriptFixture.level("conversation")))
        let own = ending == "cancelled" ? ["The reply was stopped before it finished."] : more
        #expect(lines(conversation) == own)

        let goesOn = await drawer.draw(try chat(after: "goesOn"), settings: Self.settings())
        let stillStopped = goesOn.rows.contains { $0.isStopped }
        #expect(!stillStopped)
        #expect(!lines(goesOn).contains("Stopped. The model doesn't have this part."))
    }

    /// What the Fonso was just telling the person is what is stopped most often, and Conversation shows it, too. One line below its
    /// words says so. The computer names the stop as the end of the run as well, which would say it twice.
    @Test(arguments: ["conversation", "everything"])
    func aStoppedMessageToThePersonHasOneLineBelowIt(_ level: String) async throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/chat-list-stopped-v3/say.json")
        let recording = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: [[String: Any]]])
        let settings = await Self.settings(ChatTranscriptFixture.level(level))
        let drawer = Self.drawer()
        var held: [String: ChatListSample] = [:]
        func draw(_ step: String) async throws -> (lines: [String], isStopped: Bool) {
            for answer in try #require(recording[step]) {
                for sample in try #require(answer["entries"] as? [[String: Any]]).map(ChatListSample.init) {
                    held[sample.id] = sample.raw["state"] as? String == "withdrawn" ? nil : sample
                }
            }
            let entries = held.values.filter { $0.id != "chat" }.sorted { $0.place < $1.place }
            let drawing = await drawer.draw(Self.chat([entries], changedFrom: 0, state: try #require(held["chat"])), settings: settings)
            let words = drawing.rows.firstIndex { $0.isStopped }
            if let words { #expect(drawing.rows[words + 1] == .runOutcome(.stoppedPart)) }
            return (drawing.rows.compactMap { if case .runOutcome(let run) = $0 { run.reportingText } else { nil } }, words != nil)
        }
        for step in ["opened", "written"] {
            let before = try await draw(step)
            #expect(before.lines.isEmpty && !before.isStopped)
        }
        let stopped = try await draw("stopped")
        #expect(stopped.lines == ["Stopped. The model doesn't have this part."] && stopped.isStopped)
        let goesOn = try await draw("goesOn")
        #expect(!goesOn.isStopped && !goesOn.lines.contains("Stopped. The model doesn't have this part."))
    }

    /// The recordings have every way in which a call can end. Only a call that
    /// ran and answered with an error is red, while the turn runs and once it's
    /// stored. The others say why they have no answer.
    @Test(arguments: [
        ("claude-code", ["echo done", "Bash Failed", "echo done", "echo Not executed", "echo Cancelled"]),
        ("model-runner", ["bash Cancelled", "read done", "say Cancelled"]),
    ])
    func onlyACallThatRanCanFail(_ runner: String, stored: [String]) async throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/chat-list-stopped-call-v2/\(runner).json")
        let recording = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var held: [String: ChatListSample] = [:]
        func take(_ entries: Any?) throws {
            for sample in try #require(entries as? [[String: Any]]).map(ChatListSample.init) {
                held[sample.id] = sample.raw["state"] as? String == "withdrawn" ? nil : sample
            }
        }
        func ends() async throws -> [String] {
            let entries = held.values.filter { $0.id != "chat" }.sorted { $0.place < $1.place }
            let drawing = await Self.drawer().draw(Self.chat([entries], changedFrom: 0), settings: Self.settings())
            return drawing.rows.compactMap { row -> String? in
                guard case let .fold(line) = row, let call = line.call else { return nil }
                let end = switch line.trailing { case .running: "running"; case let .note(words, _): words; case nil: "done" }
                #expect(line.failed == (end == "Failed"), "\(end)")
                #expect((ToolCallPageHeader.outcome(for: call) == .failed) == line.failed, "\(end)")
                return "\(call.name) \(end)"
            }
        }
        try take((recording["opened"] as? [String: Any])?["entries"])
        var said: Set<String> = []
        for notice in try #require(recording["notices"] as? [[String: Any]]) {
            guard let entries = notice["entries"] else { continue } // a notice can bring only the chat's state
            try take(entries)
            said.formUnion(try await ends())
        }
        #expect(try await ends() == stored)
        // A failed call stands as done between its end and the notice that brings its result.
        let names = Set(stored.compactMap { $0.split(separator: " ").first.map(String.init) })
        #expect(said.isSubset(of: stored + names.map { "\($0) running" } + (runner == "claude-code" ? ["Bash done"] : [])), "\(said)")
        held = [:]
        try take(recording["screen"])
        #expect(try await ends() == stored)
    }

    /// An answer that is taken back leaves its question open again.
    @Test func aWithdrawnAnswerLeavesItsQuestion() async throws {
        let ask = ChatListSample.call("ask", message: 1, input: ["question": "Ship it?", "options": ["Yes", "No"]],
                                      ["record": ["askId": "ask_1"]])
        let answer = ChatListSample.arrival("Yes", message: 2, wake: [
            "items": [["at": 1_797_940_802_000, "kind": "ask_answer", "excerpt": "Yes", "refs": [
                "ask": "ask_1", "by": "person", "question": "Ship it?", "answer": ["option": "Yes"],
            ] as [String: Any]] as [String: Any]],
        ])
        func rows(_ drawing: ChatListDrawer.Drawing) -> [String] {
            drawing.rows.map { row in
                switch row {
                case .ask: "question"
                case .fold(let line) where line.style == .ask: "answered"
                default: "other"
                }
            }
        }
        let drawer = Self.drawer()
        let answered = await ChatListSample.drawing([ask, answer], by: drawer)
        try #require(rows(answered).contains("answered"), "the sample has an answer: \(rows(answered))")
        let open = await ChatListSample.drawing([ask], changedFrom: 1, by: drawer)
        #expect(rows(open).contains("question") && !rows(open).contains("answered"))
    }
}
