import Foundation
import Testing
@testable import AlfonsoTestSupport
@testable import SignedKit

struct SendingRulesTests {
    private typealias Rules = SendingRules
    private static let now = Rules.Now(steady: 0, real: 1_800_000_000_000)
    private static let chat = Rules.Address(computer: "desk", harness: "opencode2", session: "chat")

    private struct Fixture: Decodable {
        let first: Rules.Turn
        let online: Rules.Turn
        let tap: Rules.Turn
        let stored: Rules.Turn
        let steps: [Step]
        let taken: Rules.Message
        let words: WordsFixture
    }

    private struct WordsFixture: Decodable {
        let stopped: Speech
        let waiting: Speech
    }

    private struct Speech: Decodable, Equatable {
        let title: Sentence?
        let text: Sentence?
        let help: Rules.Help?
        let buttons: [Button]

        init(_ says: Rules.Says) {
            title = says.title.map(Sentence.init)
            text = says.text.map(Sentence.init)
            help = says.help
            buttons = says.buttons.map(Button.init)
        }
    }

    private struct Sentence: Decodable, Equatable {
        struct Name: Decodable, Equatable {
            let text: String
            let of: SharedSentence.Whose
            let id: String?
        }

        let language: String
        let filled: Bool
        let names: [Name]

        init(_ sentence: SharedSentence) {
            language = sentence.language
            filled = sentence.pieces.contains { piece in
                if case .words(let text) = piece { return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                return false
            }
            names = sentence.pieces.compactMap { piece in
                guard case .name(let text, let of, let id) = piece else { return nil }
                return Name(text: text, of: of, id: id)
            }
        }
    }

    private struct Button: Decodable, Equatable {
        let command: Rules.Command
        let label: Sentence

        init(_ button: Rules.Button) { command = button.command; label = Sentence(button.label) }
    }

    private struct Step: Decodable {
        let event: Event
        let turn: Rules.Turn
    }

    /// What the Rust fixture's fake storage and service reported to the bridge.
    private enum Event: Decodable {
        case stored(of: Store, number: UInt64)
        case ended(of: Call, number: UInt64, end: End)

        enum Store: String, Decodable { case messages, files }
        enum Call: String, Decodable { case message, file }
        enum End: Decodable { case answered(body: Data) }

        var sends: Rules.Event {
            switch self {
            case .stored(let of, let number): .stored(of: of == .messages ? .messages : .files, number: number)
            case .ended(let of, let number, .answered(let body)):
                .ended(of: of == .message ? .message : .file, number: number, end: .answered(body: body))
            }
        }
    }

    private func fixtures() throws -> Fixture {
        let url = TestFolders.repository.appendingPathComponent("Packages/SignedKit/bridge/fixtures/sending/replies.json")
        return try Bridge.decoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    @Test func rustPhotoStoryPlaysThroughSwiftAndTheLinkedLibrary() throws {
        let fixture = try fixtures()
        let rules = Rules(start: .init(now: Self.now, messages: [], files: [], follow: true))
        #expect(rules.firstTurn == fixture.first)
        let online = rules.handle(.computer(id: "desk", standing: .here(session: 1, wakesSleeping: true, maxBytes: 131_072, photos: nil)),
                                  now: Self.now)
        #expect(online == fixture.online)
        let photo = Rules.File(id: "photo", storedAs: "photo.jpg", name: "photo.jpg", mime: "image/jpeg", size: 34,
                               sha256: "3c79e8e94bef7d64d2f194644ec221237379b47ec8d44306cd4fe3764f9f0239", longSide: 240)
        let letter = Rules.Letter(id: "m1", to: .chat(chat: Self.chat, mode: nil), text: "A test message", files: [photo],
                                  written: Self.now.real)
        let tap = rules.handle(.send(letter: letter), now: Self.now)
        #expect(tap == fixture.tap)
        guard case .write(.messages(let number, let changes))? = tap.actions.first,
              changes.count == 1,
              case .begin(let id, let record, let files, let from)? = changes.first else {
            Issue.record("The first turn after tapping send must store the message and its file together")
            return
        }
        #expect(id == "m1")
        #expect(files == ["photo"])
        #expect(from == nil)
        #expect(!record.isEmpty)
        #expect(rules.handle(.stored(of: .messages, number: number), now: Self.now) == fixture.stored)
        for step in fixture.steps {
            #expect(rules.handle(step.event.sends, now: Self.now) == step.turn)
        }
        let messages = try rules.messages(line: .chat(chat: Self.chat))
        #expect(messages == [fixture.taken])
        #expect(messages.first?.state == .taken(awaits: nil))
        #expect(try rules.progress(owner: "m1") == nil)
        #expect(try !rules.isUnsure(id: "m1"))
    }

    @Test func composerChecksFileLimitsWithoutAHandle() throws {
        let limits = Rules.Limits(photos: 1, files: 1, filesBytes: 12, photoBytes: 6, photoSide: 600)
        #expect(try Rules.limits(files: [.init(size: 12, mime: "image/jpeg")], limits: limits) == nil)
        #expect(try Rules.limits(files: [.init(size: 13, mime: "text/plain")], limits: limits) == .tooLarge(limit: 12))
        #expect(try Rules.limits(files: [.init(size: 1, mime: "image/jpeg"), .init(size: 1, mime: "image/png")], limits: limits) == .tooMany)
    }

    @Test func handsChatEntriesToRustWithTheirServiceKeysUnchanged() throws {
        let rules = Rules(start: .init(now: Self.now, messages: [], files: [], follow: true))
        let chat = Self.chat
        _ = rules.handle(.chatOpened(chat: chat), now: Self.now)
        _ = rules.handle(.watchOpened(chat: chat), now: Self.now)
        #expect(try rules.wantedIDs(chat: chat).isEmpty)
        let letter = Rules.Letter(id: "message_ID", to: .chat(chat: chat, mode: .queue), text: "Waiting for the chat",
                                  files: [], written: Self.now.real)
        let tap = rules.handle(.send(letter: letter), now: Self.now)
        guard case .write(.messages(let number, _))? = tap.actions.first else {
            Issue.record("The tap should ask to store the letter")
            return
        }
        _ = rules.handle(.stored(of: .messages, number: number), now: Self.now)
        #expect(try rules.wantedIDs(chat: chat) == ["message_ID"])
        let entry = try Rules.ChatEntry(state: "waiting", json: Data(#"{"awaits":{"party":"runner","reason":"runner_busy","sinceMs":1800000000000}}"#.utf8))
        let turn = rules.handle(.chatList(chat: chat, end: .init(log: "session-log", asOf: 42), givesBack: true,
                                         entries: ["message_ID": entry]), now: Self.now)
        #expect(turn.changed == ["message_ID"])
        let shown = try rules.messages().first
        guard case .taken(let waits)? = shown?.state else {
            Issue.record("The chat's waiting entry should tell the outbox the message was taken")
            return
        }
        #expect(waits?.since == Self.now.real)
        #expect(try rules.chat(chat: chat, isSure: true).deletes.isOffered)
        #expect(try !rules.chat(chat: chat, isSure: false).deletes.isOffered)
    }

    @Test func readsNamesHelpAndOrderedButtonsWithoutFixingTheWording() throws {
        let fixture = try fixtures().words
        let around = Rules.Around(languages: ["en"], computers: ["desk": "Fixture Computer"], fonsos: ["mila": "Fixture Fonso"])
        let to = Rules.To.fonso(fonso: "mila", mode: nil)
        let rules = Rules(start: .init(now: Self.now, messages: [], files: [], follow: true))
        _ = rules.handle(.computer(id: "desk", standing: .here(session: 1, wakesSleeping: true, maxBytes: nil, photos: nil)),
                         now: Self.now)
        _ = rules.handle(.fonso(id: "mila", place: .at(chat: Self.chat)), now: Self.now)
        let takenIn = Rules.Brought(id: "m1", firstID: nil, to: to, text: "A test message", files: [], written: Self.now.real,
                                    was: .stopped(why: .noProgram(harness: "claude-code", isBroken: false), code: nil,
                                                  since: Self.now.real, again: .sameID, left: nil))
        let stored = rules.handle(.takeIn(brought: takenIn), now: Self.now)
        let first = try #require(stored.actions.first)
        guard case .write(.messages(let number, _)) = first else {
            Issue.record("Taking in a stopped message should store it first")
            return
        }
        _ = rules.handle(.stored(of: .messages, number: number), now: Self.now)
        let messages = try rules.messages(around: around)
        let shown = try #require(messages.first)
        #expect(Speech(shown.says) == fixture.stopped)

        let entry = try rules.entry(state: "waiting", content: ["awaits": .object(["reason": .text("agent_asleep")])],
                                    to: to, around: around)
        let waiting = try #require(entry)
        #expect(Speech(waiting) == fixture.waiting)
        #expect(try rules.entry(state: "settled", content: [:], to: to, around: around) == nil)
    }

    @Test func keepsAnUnrecognizedActionWord() throws {
        let bytes = Data(#"{"uses_future_id_choice":{}}"#.utf8)
        #expect(try Bridge.decoder().decode(Rules.Action.self, from: bytes) == .other("uses_future_id_choice"))
    }

    @Test func retryOfferListedRetryAndIncompleteReplyCrossTheSwiftBridge() throws {
        let chat = Self.chat, now = Self.now
        let rules = Rules(start: .init(now: now, messages: [], files: [], follow: true))
        _ = rules.handle(.computer(id: chat.computer, standing: .here(session: 1, wakesSleeping: true, maxBytes: nil, photos: nil)), now: now)
        _ = rules.handle(.chatOpened(chat: chat), now: now)
        let entry = Rules.ChatEntry(state: "refused", content: [
            "state": .text("unsent"), "reason": .text("error"), "runnerCode": .text("account_limit_exhausted")
        ])
        _ = rules.handle(.chatList(chat: chat, end: nil, givesBack: true, entries: ["first": entry]), now: now)
        _ = rules.handle(.retryOffer(chat: chat, model: .init(provider: "sample", model: "green", variant: "high", serviceTier: "fast")), now: now)
        let tapped = rules.handle(.retryListed(to: .chat(chat: chat, mode: nil), chat: chat, id: "first", newID: "retry"), now: now)
        let pair = try #require(try rules.chat(chat: chat, isSure: true).retrying.first)
        #expect(pair.previous == "first" && pair.new == "retry" && pair.shownUnder == nil)
        #expect(tapped.chats == [chat])
        guard case .write(.messages(let first, _))? = tapped.actions.first,
              case .write(.messages(let second, _))? = rules.handle(.stored(of: .messages, number: first), now: now).actions.first,
              case .send(let request)? = rules.handle(.stored(of: .messages, number: second), now: now).actions.first else {
            Issue.record("A listed retry must be stored before the request leaves")
            return
        }
        #expect(try rules.mayDispatch(number: request.number, now: now))
        let ended = rules.handle(.ended(of: .message, number: request.number, end: .refused(code: "retry_incomplete", detail: nil)), now: now)
        guard case .write(.messages(let forget, _))? = ended.actions.first,
              case .reply(let reply)? = rules.handle(.stored(of: .messages, number: forget), now: now).actions.first else {
            Issue.record("The definitive refusal must be stored before its reply")
            return
        }
        #expect(reply.id == "first" && reply.command == .sendAgain && reply.answer == .retryIncomplete)
        #expect(try !rules.mayDispatch(number: request.number, now: now))
        #expect(try rules.chat(chat: chat, isSure: true).retrying.isEmpty)
    }

    @Test func anUnrecognizedRetryAnswerKeepsItsReply() throws {
        let bytes = Data(#"{"reply":{"id":"first","command":"send_again","answer":{"future_answer":42}}}"#.utf8)
        guard case .reply(let reply) = try Bridge.decoder().decode(Rules.Action.self, from: bytes) else {
            Issue.record("An unrecognized answer must not discard the reply")
            return
        }
        #expect(reply.id == "first" && reply.command == .sendAgain && reply.answer == .other("future_answer"))
    }
}
