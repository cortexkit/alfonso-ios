import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The chat's screen against a computer that serves the chat as one list.
@MainActor
@Suite(.serialized)
struct ChatListScreenTests {
    typealias Support = ChatScreenSupport

    private static let conversation: [ChatListSample] = [
        .person("How is the build?", message: 1),
        .thinking("The log should say.", message: 2, part: 0),
        .call("bash", message: 2, part: 1, input: ["command": "make test"]),
        .passage("All tests pass.", message: 3),
        .chat(isWorking: false),
    ]

    private static func ids(_ screen: Support.Screen) -> [String] { screen.controller.drawnRows.map(\.id) }
    private static func texts(_ screen: Support.Screen) -> String { Support.rowTexts(in: screen.window).joined(separator: "\n") }

    /// Notes the rows after each drawing, and what the growing row says.
    @MainActor private final class Film {
        private(set) var rows: [[String]] = []
        private(set) var words: [String] = []

        init(_ screen: Support.Screen) {
            screen.controller.onTranscriptRedrawForTesting = { [weak self, weak controller = screen.controller] in
                guard let self, let controller else { return }
                rows.append(controller.drawnRows.map(\.id))
                for case .display(_, let display) in controller.drawnRows where words.last != display.text { words.append(display.text) }
            }
        }
    }

    @Test func aChatStandsAsItsListSays() async throws {
        let screen = try Support.makeScreen(client: ChatListComputer(Self.conversation))
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually { Self.texts(screen).contains("All tests pass.") })
        let texts = Self.texts(screen)
        #expect(texts.contains("How is the build?") && texts.contains("The log should say.") && texts.contains("make test"))
        #expect(Self.ids(screen).first == "s:m1" && Self.ids(screen).contains("e:passage:m3#0"))
    }

    /// A reply comes word by word in the row it keeps, and nothing that stood
    /// goes away again.
    @Test func wordsFlowInTheRowTheyKeep() async throws {
        let computer = ChatListComputer([.person("Tell me about it.", message: 1), .chat(isWorking: true)])
        let screen = try Support.makeScreen(client: computer, paced: true)
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually { Self.texts(screen).contains("Tell me about it.") })
        let film = Film(screen)
        let reply = "The first tests ran in four minutes. " + (1...40).map { "Step \($0) went well." }.joined(separator: " ")
        for end in stride(from: 60, to: reply.count, by: 90) {
            computer.put(.passage(String(reply.prefix(end)), message: 2, writing: true))
            try await Task.sleep(for: .milliseconds(60))
        }
        #expect(await Support.eventually { film.words.count > 5 })
        computer.put(.passage(reply, message: 2), .chat(isWorking: false))
        #expect(await Support.eventually { Self.texts(screen).contains("Step 40 went well.") && Support.inFlightText(in: screen.window) == nil })
        for (before, after) in zip(film.words, film.words.dropFirst()) {
            #expect(after.hasPrefix(before), "what stood stays: \(before.suffix(20)) then \(after.suffix(20))")
        }
        #expect(film.words.allSatisfy { reply.hasPrefix($0) && ($0.count == reply.count || !$0.hasSuffix("Ste")) })
        let replyID = "e:passage:m2#0"
        let withReply = film.rows.drop { !$0.contains(replyID) }
        #expect(withReply.allSatisfy { $0.contains(replyID) && $0.first == "s:m1" })
    }

    /// The row has the same height while the last word grows in it as it has
    /// when the reply is finished.
    @Test(arguments: ["Short and done.", "# A title\n\nWith a list:\n\n- one\n- two\n\n```\ncode\n```\n\nAnd the end."])
    func aFinishedReplyKeepsItsHeight(_ reply: String) async throws {
        let computer = ChatListComputer([.person("Go.", message: 1), .chat(isWorking: true)])
        let screen = try Support.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually { !Self.ids(screen).isEmpty })
        computer.put(.passage(reply, message: 2, writing: true))
        #expect(await Support.eventually { Support.inFlightText(in: screen.window) != nil })
        func height() -> CGFloat? {
            guard let index = Self.ids(screen).firstIndex(of: "e:passage:m2#0") else { return nil }
            return screen.controller.collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame.height
        }
        let growing = try #require(height())
        computer.put(.passage(reply, message: 2))
        #expect(await Support.eventually { Support.inFlightText(in: screen.window) == nil })
        #expect(height() == growing)
    }

    /// A chat that was left and opened again shows what it showed, before the
    /// computer has said a word, and only what is new comes to it.
    @Test func aChatThatWasLeftStandsAsItWas() async throws {
        let copies = ChatListCopies(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let session = UUID().uuidString
        let computer = ChatListComputer(Self.conversation)
        let first = try Support.makeScreen(client: computer, session: session, copies: copies)
        #expect(await Support.eventually { Self.texts(first).contains("All tests pass.") })
        let rows = Self.ids(first)
        first.controller.viewWillDisappear(false)
        first.window.rootViewController = nil
        first.controller.viewDidDisappear(false)
        first.window.isHidden = true
        first.controller.list.close()
        // It's kept in the background.
        let left = ChatListCopies.Key(computer: computer.computerID, harness: ConversationHarness.chat, session: session)
        for _ in 0..<400 where await !copies.has(left) { try await Task.sleep(for: .milliseconds(25)) }
        try #require(await copies.has(left))

        let silent = ChatListComputer(Self.conversation)
        silent.refuse("runner_unavailable")
        let second = try Support.makeScreen(client: silent, session: session, copies: copies)
        defer { second.window.isHidden = true }
        #expect(await Support.eventually { !Self.ids(second).isEmpty })
        #expect(Self.ids(second) == rows)
        #expect(Self.texts(second).contains("All tests pass."))
    }

    /// The person's message keeps its row from the message field to its place
    /// in the chat.
    @Test func aMessageThatWaitsKeepsItsRow() async throws {
        let computer = ChatListComputer(Self.conversation + [.waiting("And the release?", id: "c-1")])
        let screen = try Support.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually { Self.texts(screen).contains("And the release?") })
        #expect(Self.ids(screen).filter { $0 == "s:c-1" }.count == 1)
        computer.put(.passage("One more thing.", message: 4))
        #expect(await Support.eventually { Self.texts(screen).contains("One more thing.") })
        let waits = Self.ids(screen)
        #expect(waits.last { $0.hasPrefix("s:") || $0.hasPrefix("e:") } == "s:c-1" && waits.contains("e:passage:m4#0"))
        computer.store("c-1", message: 5)
        computer.put(.passage("It goes out tonight.", message: 6))
        #expect(await Support.eventually { Self.texts(screen).contains("It goes out tonight.") })
        let stored = Self.ids(screen)
        #expect(stored.filter { $0 == "s:c-1" }.count == 1)
        #expect(stored.filter { ["s:c-1", "e:passage:m6#0"].contains($0) } == ["s:c-1", "e:passage:m6#0"])
    }

    /// Older messages come above without moving what is read.
    @Test func olderMessagesComeAboveWhatIsRead() async throws {
        let computer = ChatListComputer(lines: 300)
        let screen = try Support.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually { Self.texts(screen).contains("line 300") })
        var oldest = 300
        for _ in 0..<60 {
            try Support.drag(screen, by: -700)
            try await Task.sleep(for: .milliseconds(30))
            let lines = Support.rowTexts(in: screen.window).compactMap { Int($0.replacingOccurrences(of: "line ", with: "")) }
            #expect(zip(lines, lines.dropFirst()).allSatisfy { $1 == $0 + 1 } && !lines.isEmpty, "no hole on the screen: \(lines)")
            oldest = min(oldest, lines.first ?? oldest)
            if oldest == 1 { break }
        }
        #expect(oldest == 1)
    }

    /// The newest thirty entries can be the work of one turn, which stands in
    /// one line. What came before it is there without scrolling.
    @Test func aScreenThatFoldedWorkLeavesEmptyFillsByItself() async throws {
        var entries: [ChatListSample] = (1...12).map { .person("line \($0)", message: $0) }
        entries.append(.passage("I'll read the files.", message: 13))
        entries += (1...90).map { .call("read", message: 14, part: $0, input: ["path": "file\($0).txt"]) }
        entries.append(.chat(isWorking: false))
        let screen = try Support.makeScreen(client: ChatListComputer(entries), levelWiring: .fixture(level: "activity"))
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually { Self.texts(screen).contains("line 12") && Self.texts(screen).contains("I'll read the files.") },
                "\(Self.texts(screen))")
        #expect(screen.controller.collectionView?.sticksToBottom == true, "it still goes along with the end")
    }

    /// Losing the connection takes nothing off the screen, and what came in
    /// the meantime is there after it.
    @Test func aLostConnectionTakesNothingAway() async throws {
        let computer = ChatListComputer(Self.conversation)
        let screen = try Support.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually { Self.texts(screen).contains("All tests pass.") })
        let film = Film(screen)
        computer.loseConnection()
        computer.put(.person("Thanks.", message: 4))
        screen.controller.reopenList()
        #expect(await Support.eventually { Self.texts(screen).contains("Thanks.") })
        #expect(film.rows.allSatisfy { $0.starts(with: film.rows[0].dropLast()) })
    }

    /// The line at the end goes by what the chat says of itself, so it never
    /// says "working" under a reply that is over.
    @Test func theWorkingLineAndTheLastReplyChangeTogether() async throws {
        let computer = ChatListComputer([.person("Go.", message: 1), .call("bash", message: 2, input: ["command": "make"], state: "running"),
                                         .chat(isWorking: true)])
        let screen = try Support.makeScreen(client: computer, values: ChatTranscriptFixture.level("conversation"))
        defer { screen.window.isHidden = true }
        func line() -> String? {
            guard case .fold(let line)? = screen.controller.drawnRows.last, line.style == .now else { return nil }
            return line.title
        }
        #expect(await Support.eventually { line()?.isEmpty == false })
        var mixed = false
        screen.controller.onTranscriptRedrawForTesting = {
            let isThere = screen.controller.drawnRows.contains { $0.id == "e:passage:m3#0" }
            if isThere, line()?.isEmpty == false { mixed = true }
        }
        computer.put(.call("bash", message: 2, input: ["command": "make"]), .passage("Done.", message: 3), .chat(isWorking: false))
        #expect(await Support.eventually { Self.texts(screen).contains("Done.") && line()?.isEmpty == true })
        #expect(!mixed)
    }

    /// A chat can be opened in the middle of a turn, while no call runs. The line names the turn's last step all the same, keeps the
    /// newest one while the Fonso thinks, and begins anew with the next run.
    @Test func theLineAtTheEndNamesTheNewestStepOfTheRun() async throws {
        func state(_ run: String, _ facts: [String: Any] = [:]) -> ChatListSample {
            .chat(isWorking: true, ["lastRun": ["runId": run, "state": "active"]].merging(facts) { $1 })
        }
        let read: [String: Any] = ["id": "m2#0", "callKey": "s:2", "tool": "read", "startedAtMs": 1_797_940_800_000]
        let tests: [String: Any] = ["id": "m3#0", "callKey": "s:3", "tool": "bash", "input": ["description": "Run the tests"]]
        let computer = ChatListComputer([.person("Go.", message: 1), state("r1", ["lastCall": read])])
        let screen = try Support.makeScreen(client: computer, values: ChatTranscriptFixture.level("conversation"))
        defer { screen.window.isHidden = true }
        func line() -> String? {
            guard case .fold(let line)? = screen.controller.drawnRows.last, line.style == .now else { return nil }
            return line.title
        }
        let reading = ChatToolKinds.doing(tool: "read", input: [:]), thinking = String(localized: .ChatLevels.doingThink)
        #expect(await Support.eventually { line() == reading }, "\(line() ?? "no line")")
        computer.put(state("r1", ["running": tests]))
        #expect(await Support.eventually { line() == "Run the tests" }, "\(line() ?? "no line")")
        computer.put(.passage("All of them pass.", message: 4, writing: true), state("r1"))
        #expect(await Support.eventually { Support.inFlightText(in: screen.window)?.isEmpty == false })
        #expect(line() == "Run the tests")
        computer.put(.passage("All of them pass.", message: 4), .person("Thanks. Now the docs.", message: 5), state("r2"))
        #expect(await Support.eventually { line() == thinking }, "\(line() ?? "no line")")
    }

    /// Another level folds the same chat and leaves the message at the top of
    /// the screen where it is.
    @Test func anotherLevelKeepsThePlace() async throws {
        let entries = (1...60).flatMap { turn -> [ChatListSample] in
            [.person("question \(turn)", message: turn * 2 - 1),
             .call("bash", message: turn * 2, part: 0, input: ["command": "make \(turn)"]),
             .passage("answer \(turn)", message: turn * 2, part: 1)]
        }
        let wiring = ChatLevelWiring.fixture(level: "everything")
        let screen = try Support.makeScreen(client: ChatListComputer(entries, atOnce: 400), levelWiring: wiring)
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually { Self.texts(screen).contains("answer 60") })
        let list = try #require(screen.controller.collectionView)
        try Support.drag(screen, by: -900)
        try await Task.sleep(for: .milliseconds(200))
        func topQuestion() -> (String, CGFloat)? {
            list.visibleCells.compactMap { cell -> (String, CGFloat)? in
                guard let text = Support.words(in: cell).first(where: { $0.hasPrefix("question") }) else { return nil }
                return (text, cell.convert(cell.bounds, to: nil).minY)
            }.min { $0.1 < $1.1 }
        }
        let before = try #require(topQuestion())
        wiring.tuneFixture(ChatTranscriptFixture.level("conversation"))
        #expect(await Support.eventually { !Self.texts(screen).contains("make 5") })
        try await Task.sleep(for: .milliseconds(200))
        let after = list.visibleCells.first { Support.words(in: $0).contains(before.0) }.map { $0.convert($0.bounds, to: nil).minY }
        #expect(after.map { abs($0 - before.1) < 40 } == true, "\(before) then \(String(describing: after))")
    }

    /// A search finds an old message that begins with work the level folds
    /// away. The chat's end isn't held there, and news at it changes nothing.
    @Test func aJumpLandsOnTheRowThatHoldsItsMessage() async throws {
        let entries = (1...150).flatMap { turn -> [ChatListSample] in
            [.person("question \(turn)", message: turn * 2 - 1),
             .call("bash", message: turn * 2, part: 0, input: ["command": "make \(turn)"]),
             .passage("answer \(turn)", message: turn * 2, part: 1)]
        }
        let computer = ChatListComputer(entries + [.chat(isWorking: true)])
        let screen = try Support.makeScreen(client: computer, values: ChatTranscriptFixture.level("conversation"))
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually { Self.texts(screen).contains("answer 150") })
        #expect(await screen.controller.goTo(.message("m40")))
        #expect(await Support.eventually { Self.texts(screen).contains("answer 20") }, "\(Self.texts(screen)) \(screen.controller.standsAt ?? "at the end")")
        // What lies between here and the chat's end stays unread: nobody scrolled there.
        #expect(screen.controller.list.drawing.missesBelow)
        computer.put(.passage("One more thing.", message: 301), .person("And another", message: 302))
        try await Task.sleep(for: .milliseconds(300))
        #expect(Self.texts(screen).contains("answer 20") && !Self.texts(screen).contains("One more thing."))
        screen.controller.jumpTapped()
        #expect(await Support.eventually { Self.texts(screen).contains("One more thing.") })
    }

    /// An alert about a message of the Fonso's knows its call. The message can
    /// be far up by the time the person taps it.
    @Test(arguments: [true, false]) func anAlertOpensItsMessageFarUp(_ saysHowItStands: Bool) async throws {
        let entries = (1...150).flatMap { turn -> [ChatListSample] in
            [.person("question \(turn)", message: turn * 2 - 1), .say("news \(turn)", message: turn * 2)]
        }
        let session = UUID().uuidString
        let computer = ChatListComputer(entries + (saysHowItStands ? [.chat(isWorking: false)] : []))
        let screen = try Support.makeScreen(client: computer, session: session)
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually { Self.texts(screen).contains("news 150") })
        screen.controller.openAgentMessage(.init(agentID: "head", callKey: "k40.0", sessionID: session))
        #expect(await Support.eventually { Self.texts(screen).contains("news 20") },
                "\(computer.calls.map(\.members)) \(Self.texts(screen).suffix(6)) \(screen.controller.list.drawing.entries.map(\.name).prefix(4))")
        screen.controller.openAgentMessage(.init(agentID: "head", callKey: "nowhere", sessionID: session))
        #expect(await Support.eventually { Self.texts(screen).contains("news 150") })
    }

    /// What a jump looks for isn't in the chat, or the person goes elsewhere
    /// first: the chat stays at its end.
    @Test func aJumpToNothingLeavesTheChatWhereItIs() async throws {
        let computer = ChatListComputer(lines: 300)
        let screen = try Support.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually { Self.texts(screen).contains("line 300") })
        #expect(await !screen.controller.goTo(.message("nowhere")))
        let jump = Task { await screen.controller.goTo(.message("m20")) }
        await Task.yield()
        screen.controller.returnToEnd()
        #expect(await !jump.value)
        #expect(screen.controller.standsAt == nil)
        #expect(await Support.eventually { Self.texts(screen).contains("line 300") })
        computer.put(.person("line 301", message: 301))
        #expect(await Support.eventually { Self.texts(screen).contains("line 301") })
    }

    /// Nobody closes a chat that was pushed and left. It lets go of its watch
    /// by itself.
    @Test func aScreenThatIsGoneFollowsNothing() async throws {
        let computer = ChatListComputer(Self.conversation)
        weak var reader: ChatListReader?
        func openAndLeave() async throws {
            let screen = try Support.makeScreen(client: computer)
            #expect(await Support.eventually { Self.texts(screen).contains("All tests pass.") })
            reader = screen.controller.list
            screen.window.isHidden = true
            screen.window.rootViewController = nil
        }
        try await openAndLeave()
        #expect(await Support.eventually { reader == nil }, "the chat's reader outlives its screen")
        #expect(await Support.eventually { computer.watches.allSatisfy { $0.cancelCalled || $0.readerStopped } })
    }

    /// A message that never reached the computer is sent again: the new one
    /// takes the place of the old one.
    @Test func aMessageSentAgainStandsOnce() async throws {
        let rig = SendingRig(), first = OutboxDriver.newID()
        func refused(_ id: String) -> ChatListSample { .waiting("And the release?", id: id, state: "refused", ["reason": "runner_unavailable"]) }
        let computer = ChatListComputer(Self.conversation.dropLast() + [.chat(isWorking: false, ChatListSample.sendsAgain), refused(first)])
        rig.studio.chat = computer
        rig.studio.comes()
        rig.fonsos["mila"] = .at(chat: .init(computer: "studio", harness: ConversationHarness.chat, session: "ses_1"))
        let address = SendingRig.Rules.Address(computer: "studio", harness: ConversationHarness.chat, session: "ses_1")
        let stopped = SendingRig.Rules.Brought(id: first, firstID: nil, to: .fonso(fonso: "mila", mode: .steer),
            text: "And the release?", files: [], written: TurnedClock.begin,
            was: .stopped(why: .unknown, code: "runner_unavailable", since: TurnedClock.begin,
                          again: .newID(notBefore: nil), left: .chat(address)))
        try #require(await rig.driver.takeIn(stopped, from: .init()) == .done(id: first))
        let screen = try Support.makeScreen(client: rig.studio, session: "ses_1", fonso: "mila", outbox: rig.driver)
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually { Self.texts(screen).contains("All tests pass.") })
        try #require(await Support.eventually { screen.controller.own.buttons(of: first).contains { $0.command == .sendAgain } })
        func rows() -> Int { Self.texts(screen).components(separatedBy: "And the release?").count - 1 }
        #expect(rows() == 1)

        rig.studio.answers("session.retry_unsent", .lost)
        var isAnswered = false
        Task {
            _ = await rig.driver.sendAgain(first)
            isAnswered = true
        }
        try #require(await Support.eventually { rig.studio.asked("session.retry_unsent").count == 1 })
        let request = try JSONSerialization.jsonObject(with: #require(rig.studio.asked("session.retry_unsent").first).params) as? [String: String]
        let replacement = try #require(request?["clientMessageId"])
        #expect(replacement != first && request?["previousClientMessageId"] == first)
        // The chat shows the new message before the phone has the answer.
        computer.withdraw(first)
        computer.put(.waiting("And the release?", id: replacement))
        #expect(await Support.eventually { rows() == 1 && screen.controller.own.buttons(of: first).isEmpty })
        rig.studio.answers("session.retry_unsent", .body(#"{"ok":true,"clientMessageId":"\#(replacement)","duplicate":true}"#))
        // A clock that jumps looks to the outbox as if iOS had stopped the app, and then it waits a second longer. So time passes step by step.
        #expect(await Support.eventually {
            rig.clock.turn(by: 500)
            return isAnswered
        })
        #expect(await Support.eventually { rows() == 1 && rig.driver.message(first) == nil })
    }

    /// A new connection can come up before the app has proved to the computer
    /// that it's the genuine one. The chat is refused on it and served on the next one, and
    /// nobody has to open it again.
    @Test func aChatRefusedOnAnUnprovenConnectionComesWithTheNextOne() async throws {
        let computer = ChatListComputer(Self.conversation)
        computer.refuseUnproven()
        let screen = try Support.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually {
            Support.words(in: screen.window).joined(separator: " ").contains(ChatLoadProblem.notAllowed.sentence(computerName: nil))
        })
        computer.refuse(nil)
        #expect(await Support.eventually { Self.texts(screen).contains("All tests pass.") })
        #expect(!Support.words(in: screen.window).joined(separator: " ").contains(ChatLoadProblem.notAllowed.sentence(computerName: nil)))
    }

    @Test func aChatThatMayNotBeReadSaysWhy() async throws {
        let computer = ChatListComputer(Self.conversation)
        computer.refuse("unknown_session")
        let screen = try Support.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        #expect(await Support.eventually {
            Support.words(in: screen.window).joined(separator: " ").contains(ChatLoadProblem.unavailable.sentence(computerName: nil))
        })
    }
}
