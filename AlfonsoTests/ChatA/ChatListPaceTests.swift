import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The reading pace against chats that grow at random.
struct ChatListPaceTests {
    private final class Clock: @unchecked Sendable { var time = 100.0 }

    private struct Dice {
        var state: UInt64
        mutating func roll(_ sides: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(sides))
        }
    }

    /// A chat as the computer has it: what the Fonso writes one after the
    /// other, and the person's messages at the end of what stood there.
    private struct Chat {
        struct Thing {
            let id: String
            let kind: String
            var words = ""
            var state: String?
            var place: String
        }
        var things: [Thing] = []
        private var count = 0

        mutating func add(_ kind: String, state: String? = nil) {
            count += 1
            things.append(Thing(id: "x\(count)", kind: kind, state: state, place: String(format: "%04d.00", count)))
        }

        func entries() throws -> [ChatListEntry] {
            try things.map { thing in
                var content: [String: Any] = ["text": thing.words]
                if thing.kind == "say" { content["message"] = ["text": thing.words] }
                if thing.kind == "passage" { content["final"] = true }
                if thing.kind == "call" { content = ["tool": "bash", "callKey": thing.id] }
                var raw: [String: Any] = ["id": thing.id, "kind": thing.kind, "place": thing.place,
                                          "message": "m" + thing.id, "content": content]
                raw["state"] = thing.state
                return try #require(ChatListEntry(raw))
            }
        }
    }

    private static let sentence = "Every **word** of this [reply](https://example.com/a) comes in its order, and none comes back. "

    private static func pace(_ clock: Clock) -> ChatListPace {
        ChatListPace(now: { clock.time }) { $0.kind == .passage || $0.kind == .thinking }
    }

    /// Whatever comes in whatever order: each drawing shows a beginning of the
    /// chat, never less than the one before, and soon all of it.
    @Test(arguments: 0..<60)
    func eachDrawingIsABeginningOfTheChat(_ seed: UInt64) throws {
        var dice = Dice(state: seed &* 977 &+ 11)
        let clock = Clock()
        var pace = Self.pace(clock)
        var chat = Chat()
        for _ in 0..<dice.roll(4) { chat.add("person"); chat.add("passage"); chat.things[chat.things.count - 1].words = "Before." }
        pace.receive(try chat.entries())
        pace.showAll()
        #expect(pace.visible.from(0) == (try chat.entries()), "a chat that opens stands there whole")

        var before = pace.visible.from(0)
        func look() throws {
            let all = try chat.entries()
            let shown = pace.visible.from(0)
            #expect(shown.filter { $0.kind == .person }.map(\.id) == all.filter { $0.kind == .person }.map(\.id),
                    "the person's own messages never wait")
            let (reply, whole) = (shown.filter { $0.kind != .person }, all.filter { $0.kind != .person })
            for (index, entry) in reply.enumerated() {
                #expect(entry.id == whole[index].id)
                let words = entry.words
                #expect(whole[index].words.hasPrefix(words))
                if index < reply.count - 1 { #expect(words == whole[index].words, "nothing stands behind words that haven't come") }
                else if words != whole[index].words {
                    #expect(entry.state == .writing)
                    let next = whole[index].words.dropFirst(words.count).first
                    #expect(words.isEmpty || words.last?.isWhitespace == true || next?.isWhitespace == true || next == "[",
                            "a word was cut: \(words.suffix(12))|\(next.map(String.init) ?? "")")
                }
            }
            let earlier = before.filter { $0.kind != .person }
            #expect(reply.count >= earlier.count)
            for (old, new) in zip(earlier, reply) { #expect(new.words.count >= old.words.count, "words went back") }
            before = shown
        }

        for _ in 0..<60 {
            switch dice.roll(10) {
            case 0: chat.add("person")
            case 1:
                if let last = chat.things.indices.last { chat.things[last].state = nil }
                chat.add("call", state: "running")
            case 2, 3:
                for index in chat.things.indices where chat.things[index].state == "writing" { chat.things[index].state = nil }
                chat.add(dice.roll(2) == 0 ? "passage" : "thinking", state: "writing")
            default:
                if let index = chat.things.lastIndex(where: { $0.state == "writing" }) {
                    let from = chat.things[index].words.count % Self.sentence.count
                    chat.things[index].words += Self.sentence.dropFirst(from).prefix(1 + dice.roll(200))
                }
            }
            pace.receive(try chat.entries())
            try look()
            for _ in 0..<dice.roll(30) {
                clock.time += 1.0 / 60
                pace.step()
                try look()
            }
        }
        for index in chat.things.indices { chat.things[index].state = nil }
        pace.receive(try chat.entries())
        for _ in 0..<12 {
            clock.time += 1.0 / 60
            pace.step()
            try look()
        }
        #expect(pace.visible.from(0) == (try chat.entries()), "a finished reply is shown within 0.2 s")
        #expect(!pace.isWaiting)
    }

    @Test func aChatNobodyWatchesIsNeverPaced() throws {
        let clock = Clock()
        var pace = Self.pace(clock)
        var chat = Chat()
        chat.add("passage", state: "writing")
        for _ in 0..<5 {
            chat.things[0].words += Self.sentence
            pace.receive(try chat.entries())
            #expect(pace.visible.from(0) == (try chat.entries()))
            #expect(!pace.isWaiting)
        }
        pace.showAll()
        chat.things[0].words += Self.sentence
        pace.receive(try chat.entries())
        #expect(pace.isWaiting)
        pace.stopWatching()
        #expect(pace.visible.from(0) == (try chat.entries()))
    }

    /// The network cuts text anywhere. A word or a link shows when it's whole.
    @Test func halfAWordAndHalfALinkWait() throws {
        let clock = Clock()
        var pace = Self.pace(clock)
        pace.showAll()
        var chat = Chat()
        chat.add("passage", state: "writing")
        for (words, shown) in [("Read the rel", "Read the "), ("Read the release [no", "Read the release "),
                               ("Read the release [notes](https://example.com) no", "Read the release [notes](https://example.com) ")] {
            chat.things[0].words = words
            pace.receive(try chat.entries())
            clock.time += 2
            pace.step()
            #expect(pace.visible.from(0).first?.words == shown)
            #expect(!pace.isWaiting, "there is nothing to do until more comes")
        }
        // The Fonso stopped in the middle: now it all shows.
        chat.things[0].words = "Read the release [no"
        chat.things[0].state = nil
        pace.receive(try chat.entries())
        clock.time += 0.2
        pace.step()
        #expect(pace.visible.from(0) == (try chat.entries()))
        // A text without spaces doesn't wait for one.
        chat.add("passage", state: "writing")
        chat.things[1].words = String(repeating: "漢", count: 60)
        pace.receive(try chat.entries())
        clock.time += 3
        pace.step()
        #expect(pace.visible.from(0).last?.words.count == 60)
    }

    /// A half-written component would stand there as its source, so it waits
    /// for its end also where words aren't paced.
    @Test(arguments: [false, true])
    func halfAComponentWaits(isWatched: Bool) throws {
        let before = "Two things.\n\n", component = "<Callout tone=\"warning\">\nCareful.\n</Callout>"
        func entry(_ words: String, isOver: Bool = false) throws -> ChatListEntry {
            var raw: [String: Any] = ["id": "x", "kind": "passage", "place": "1", "message": "m",
                                      "content": ["text": words, "final": true,
                                                  "richUi": ["dialect": "1.0", "catalogDigest": "sample-digest"]]]
            if !isOver { raw["state"] = "writing" }
            let entry = try #require(ChatListEntry(raw))
            #expect(entry.message.richUi != nil)
            return entry
        }
        var pace = Self.pace(Clock())
        for length in 1..<component.count {
            pace.receive([try entry(before + component.prefix(length))])
            if isWatched { pace.showAll() }
            #expect(pace.visible.from(0).first?.words == before, "after \(component.prefix(length))")
        }
        pace.receive([try entry(before + component, isOver: true)])
        pace.showAll()
        #expect(pace.visible.from(0).first?.words == before + component)
    }

    /// Something reaches the Fonso while it writes. It stands behind the words
    /// and comes when they are over, and until then there is nothing to do.
    @Test func whatStandsBehindUnfinishedWordsComesWithTheirEnd() throws {
        let clock = Clock()
        var pace = Self.pace(clock)
        pace.showAll()
        var chat = Chat()
        chat.add("passage", state: "writing")
        chat.things[0].words = "One moment, "
        chat.add("arrival")
        pace.receive(try chat.entries())
        clock.time += 2
        pace.step()
        #expect(pace.visible.from(0).map(\.words) == ["One moment, "] && !pace.isWaiting)
        chat.things[0].state = nil
        pace.receive(try chat.entries())
        clock.time += 0.2
        pace.step()
        #expect(pace.visible.from(0) == (try chat.entries()))
    }

    /// The first words of an answer can come before the computer has stored the message they answer. Both stand among the
    /// waiting ones then, below a message that is held back, and get their places in the chat together.
    @Test func anAnswerShowsBelowAMessageThatHasNoPlaceYet() throws {
        let clock = Clock()
        var pace = Self.pace(clock)
        var chat = Chat()
        chat.add("passage")
        chat.things[0].words = "Good morning."
        pace.receive(try chat.entries())
        pace.showAll()
        let (held, asked, answer, queued) = (1, 2, 3, 4)
        for (kind, state, place) in [("person", "waiting", "~01"), ("person", nil, "~02"), ("passage", "writing", "~02.00000"),
                                     ("person", "waiting", "~03")] {
            chat.add(kind, state: state)
            chat.things[chat.things.count - 1].place = place
        }
        chat.things[answer].words = "The second one, "
        let ids = chat.things.map(\.id)
        pace.receive(try chat.entries())
        clock.time += 2
        pace.step()
        #expect(pace.visible.from(0).map(\.name) == ids, "the answer shows, right below its question")
        #expect(pace.frontEntry?.words == "The second one, ")

        chat.things[asked].place = "0002.00"
        chat.things[answer].place = "0003.00"
        chat.things.sort { $0.place < $1.place }
        pace.receive(try chat.entries())
        #expect(pace.visible.from(0).map(\.name) == [ids[0], ids[asked], ids[answer], ids[held], ids[queued]])
        #expect(pace.frontEntry?.words == "The second one, ", "and no word is taken back")
    }

    /// At another level an entry is drawn in full that was one short line. It
    /// was there already, so it doesn't come word by word.
    @Test func anotherLevelTakesNoWordsAway() throws {
        let clock = Clock()
        var pace = Self.pace(clock)
        pace.setGrows { _ in false }
        pace.showAll()
        var chat = Chat()
        chat.add("passage", state: "writing")
        chat.things[0].words = Self.sentence + " "
        pace.receive(try chat.entries())
        clock.time += 1
        pace.step()
        pace.setGrows { _ in true }
        pace.receive(try chat.entries())
        #expect(pace.visible.from(0).first?.words == Self.sentence + " ")
    }

    /// A reply that is tried again under the same name can say something else.
    /// Its words don't begin in the middle of one.
    @Test func otherWordsUnderOneNameStartAtAWord() throws {
        let clock = Clock()
        var pace = Self.pace(clock)
        pace.showAll()
        var chat = Chat()
        chat.add("passage", state: "writing")
        chat.things[0].words = "Tests "
        pace.receive(try chat.entries())
        clock.time += 1
        pace.step()
        #expect(pace.visible.from(0).first?.words == "Tests ")
        chat.things[0].words = "Continuing with the release notes. "
        pace.receive(try chat.entries())
        let shown = try #require(pace.visible.from(0).first?.words)
        #expect(shown.isEmpty || shown.hasSuffix(" "), "\(shown)")
    }

    /// A long reply that comes at once doesn't take longer than half a
    /// second or so, and a pause while the person scrolls earns no words.
    @Test func thePaceKeepsUpAndAPauseDoesNotJump() throws {
        let clock = Clock()
        var pace = Self.pace(clock)
        pace.showAll()
        var chat = Chat()
        chat.add("passage", state: "writing")
        chat.things[0].words = String(repeating: Self.sentence, count: 40)
        pace.receive(try chat.entries())
        clock.time += 5
        pace.hold()
        pace.step()
        #expect(pace.visible.from(0).first?.words.isEmpty == true)
        var steps = 0
        while pace.isWaiting, steps < 600 {
            clock.time += 1.0 / 60
            pace.step()
            steps += 1
        }
        #expect(steps > 10)
        #expect(Double(steps) / 60 < 4)
    }

    /// Words that come together with the reply's end still come one after the
    /// other when nothing could be shown at first.
    @Test func aPauseDoesNotUseUpTheTimeOfTheLastWords() throws {
        let clock = Clock()
        var pace = Self.pace(clock)
        pace.showAll()
        var chat = Chat()
        chat.add("passage")
        chat.things[0].words = Self.sentence
        pace.receive(try chat.entries())
        clock.time += 1
        pace.hold()
        clock.time += 1.0 / 60
        pace.step()
        let shown = try #require(pace.visible.from(0).last?.words)
        #expect(shown != Self.sentence)
        for _ in 0..<12 {
            clock.time += 1.0 / 60
            pace.step()
        }
        #expect(pace.visible.from(0) == (try chat.entries()))
    }

    /// A reply that is withdrawn and tried again never leaves the front
    /// behind, and an older page above changes nothing below it.
    @Test func aWithdrawnFrontAndAnOlderPageLoseNothing() throws {
        let clock = Clock()
        var pace = Self.pace(clock)
        var chat = Chat()
        chat.add("person")
        chat.add("passage", state: "writing")
        pace.receive(try chat.entries())
        pace.showAll()
        chat.things[1].words = Self.sentence
        pace.receive(try chat.entries())
        clock.time += 0.1
        pace.step()
        let shown = try #require(pace.visible.from(0).last?.words)
        #expect(!shown.isEmpty && shown != Self.sentence)

        var older = try chat.entries()
        older.insert(try #require(ChatListEntry(["id": "older", "kind": "passage", "place": "0000.00", "content": ["text": "Older."]])), at: 0)
        pace.receive(older)
        #expect(pace.visible.from(0).map(\.words) == ["Older.", "", shown])

        pace.receive([older[0], older[1]])
        #expect(pace.visible.from(0).map(\.id) == [older[0].id, older[1].id])
        chat.add("passage")
        chat.things[2].words = "Again."
        pace.receive([older[0], older[1], try chat.entries()[2]])
        clock.time += 0.2
        pace.step()
        #expect(pace.visible.from(0).last?.words == "Again.")
    }
}
