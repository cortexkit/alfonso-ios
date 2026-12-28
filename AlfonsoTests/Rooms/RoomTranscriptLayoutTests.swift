import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A room's transcript laid out for the screen: day dates, posts grouped by
/// author, reactions on their posts, and room events merged into lines.
struct RoomTranscriptLayoutTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        return calendar
    }()

    /// 16 October 2026, 09:00 in Madrid.
    private static let morning: Double = 1_792_134_000_000

    private static func event(
        _ seq: UInt64, _ kind: String, by session: String? = "ses_ale", harness: String = "opencode",
        at minutes: Double, body: EventBody? = nil, targetSeq: UInt64? = nil
    ) -> RoomEvent {
        RoomEvent(
            seq: seq, kind: kind,
            author: session.map { EventAuthor(kind: "member", harness: harness, sessionId: $0) }
                ?? EventAuthor(kind: "system", harness: nil, sessionId: nil),
            body: body, createdAt: morning + minutes * 60_000, targetSeq: targetSeq)
    }

    private static func post(_ seq: UInt64, by session: String = "ses_ale", at minutes: Double) -> RoomEvent {
        event(seq, "post", by: session, at: minutes, body: EventBody(text: "post \(seq)"))
    }

    private static func items(_ events: [RoomEvent]) -> [RoomTranscriptItem] {
        RoomTranscriptLayout.items(
            events, isSelf: { $0?.harness == RoomsViewModel.operatorHarness }, calendar: calendar)
    }

    private static func posts(_ items: [RoomTranscriptItem]) -> [[UInt64]] {
        items.compactMap { if case .posts(let group) = $0 { group.seqs } else { nil } }
    }

    /// The gap is measured from the author's previous post, so a post exactly
    /// ten minutes after it still shares the header.
    @Test func postsByOneAuthorCloseTogetherShareAHeader() {
        let items = Self.items([
            Self.post(1, at: 0), Self.post(2, at: 4), Self.post(3, at: 14), Self.post(4, at: 25),
            Self.post(5, by: "ses_suki", at: 26), Self.post(6, at: 27),
        ])
        #expect(Self.posts(items) == [[1, 2, 3], [4], [5], [6]],
                "posts more than ten minutes apart, or by someone else, shared a header")
    }

    @Test func theReadersOwnPostsAreMarkedAsTheirs() throws {
        let mine = Self.event(1, "post", by: "operator", harness: RoomsViewModel.operatorHarness,
                              at: 0, body: EventBody(text: "hello"))
        let items = Self.items([mine, Self.post(2, at: 1)])
        let groups = items.compactMap { if case .posts(let group) = $0 { group } else { nil } }
        #expect(groups.map(\.mine) == [true, false])
    }

    @Test func aNewDayStartsWithItsDate() {
        let items = Self.items([Self.post(1, at: 0), Self.post(2, at: 60 * 24)])
        let days = items.compactMap { if case .day(let day) = $0 { day } else { nil } }
        #expect(days.count == 2)
        #expect(Self.posts(items) == [[1], [2]], "posts on different days shared a header")
        guard case .day = items.first else {
            Issue.record("the transcript didn't open with its first day")
            return
        }
    }

    /// A reaction to a post the screen holds is drawn on that post, not as a
    /// line of its own. One to a post it doesn't hold keeps its own line.
    @Test func reactionsSitOnThePostTheyReactTo() {
        let agree = EventBody(kind: "ACK_AGREE", beatSeq: 1)
        let events = [
            Self.post(1, at: 0),
            Self.event(2, "signal", by: "ses_suki", at: 1, body: agree, targetSeq: 1),
            Self.event(3, "signal", by: "ses_suki", at: 2, body: agree, targetSeq: 99),
            Self.event(4, "signal", by: "ses_suki", at: 3, body: agree),
            Self.event(5, "signal", by: "ses_suki", at: 24 * 60, body: agree, targetSeq: 1),
        ]
        let items = Self.items(events)
        #expect(!items.contains(.signal(2)), "a reaction to a held post got its own line")
        #expect(items.contains(.signal(3)), "a reaction to a post outside the window vanished")
        #expect(items.contains(.signal(4)), "an untargeted signal with a beat anchor lost its line")
        #expect(items.compactMap { if case .day(let day) = $0 { day } else { nil } }.count == 1)
        #expect(RoomTranscriptLayout.reactions(events)[1]?.map(\.seq) == [2, 5])
    }

    /// The transcript draws only the newest posts it holds. A reaction to a
    /// held post above them is drawn on that post once it is drawn, not as
    /// a line of its own now.
    @Test func aReactionToAHeldPostAboveTheDrawnOnesWaitsForIt() {
        let agree = EventBody(kind: "ACK_AGREE")
        let held = [
            Self.post(1, at: 0),
            Self.post(2, by: "ses_suki", at: 30),
            Self.event(3, "signal", by: "ses_suki", at: 31, body: agree, targetSeq: 1),
        ]
        let drawn = Array(held.dropFirst())
        let items = RoomTranscriptLayout.items(
            drawn, isSelf: { _ in false }, heldPosts: [1, 2], calendar: Self.calendar)
        #expect(!items.contains(.signal(3)), "a reaction to a held post above the drawn ones got its own line")
        #expect(Self.items(drawn).contains(.signal(3)), "setup: without the held posts, the reaction keeps its line")
    }

    @Test func joinedAndEnterForTheReaderShareOneLine() throws {
        let events = [
            Self.event(1, "joined", by: "operator", harness: RoomsViewModel.operatorHarness, at: 0),
            Self.event(2, "enter", by: "operator", harness: RoomsViewModel.operatorHarness, at: 0.1),
        ]
        let lines = Self.items(events).compactMap { if case .system(let line) = $0 { line } else { nil } }
        #expect(lines.map(\.seqs) == [[1, 2]])
        let line = try #require(lines.first)
        let authors = line.seqs.compactMap { seq in
            events.first { $0.seq == seq }.map { $0.author?.harness == RoomsViewModel.operatorHarness ? "You" : "ALE" }
        }
        #expect(RoomWording.systemLine(kind: line.kind, authors: authors, targets: [], reasons: [], rsvps: [])
                == "You joined")
    }

    @Test func mixedJoinsListEachMemberOnce() throws {
        let events = [
            Self.event(1, "enter", at: 0),
            Self.event(2, "joined", by: "operator", harness: RoomsViewModel.operatorHarness, at: 0.1),
            Self.event(3, "enter", by: "operator", harness: RoomsViewModel.operatorHarness, at: 0.2),
        ]
        let lines = Self.items(events).compactMap { if case .system(let line) = $0 { line } else { nil } }
        #expect(lines.map(\.seqs) == [[1, 2, 3]])
        let line = try #require(lines.first)
        let authors = line.seqs.compactMap { seq in
            events.first { $0.seq == seq }.map { $0.author?.harness == RoomsViewModel.operatorHarness ? "You" : "ALE" }
        }
        #expect(RoomWording.systemLine(kind: line.kind, authors: authors, targets: [], reasons: [], rsvps: [])
                == "ALE and You joined")
    }

    @Test func runsOfJoinsMergeIntoOneLine() {
        let items = Self.items([
            Self.event(1, "enter", by: "ses_a", at: 0),
            Self.event(2, "enter", by: "ses_b", at: 0.1),
            Self.event(3, "enter", by: "ses_c", at: 0.2),
            Self.event(4, "adjourn", by: "ses_a", at: 1),
            Self.event(5, "adjourn", by: "ses_b", at: 1.1),
        ])
        let lines = items.compactMap { if case .system(let line) = $0 { line } else { nil } }
        #expect(lines.map(\.seqs) == [[1, 2, 3], [4], [5]],
                "joins didn't merge, or room events that aren't joins did")
    }

    /// Agents start posts with "NAME → ", which the header already shows.
    /// Only the author's own name is removed, so a post that names someone
    /// else first keeps it.
    @Test func theAuthorsOwnNameInFrontOfAPostIsRemoved() {
        #expect(RoomTranscriptLayout.bodyText("ALE → @all core is live", authorNames: ["ALE"])
                == "@all core is live")
        #expect(RoomTranscriptLayout.bodyText("CORAL -> @AYA thanks", authorNames: ["Alfonso iOS", "CORAL"])
                == "@AYA thanks")
        #expect(RoomTranscriptLayout.bodyText("SUKI → @ALE placed", authorNames: ["ALE"])
                == "SUKI → @ALE placed", "someone else's name was removed")
        #expect(RoomTranscriptLayout.bodyText("ALFRED → hi", authorNames: ["ALE"]) == "ALFRED → hi")
    }

    @Test func aReplyQuotesThePlainFirstLine() {
        let text = "BROOK → **release card** for `ck-broca` 0.3.201, ready for the next module cut.\nmore"
        #expect(RoomTranscriptLayout.excerpt(text, authorNames: ["BROOK"], limit: 200)
                == "release card for ck-broca 0.3.201, ready for the next module cut.")
        let long = String(repeating: "word ", count: 40)
        let cut = RoomTranscriptLayout.excerpt(long, authorNames: [], limit: 30)
        #expect(cut.count <= 30)
        #expect(cut.hasSuffix("…"))
        #expect(RoomTranscriptLayout.excerpt("```\ncode\n```\n# Heading here", authorNames: [])
                == "code", "a code fence was quoted")
    }

    /// A long post shows its first blocks, up to the budget, behind "Show
    /// more"; one barely over the budget isn't folded; the first block always
    /// shows.
    @Test func longPostsFoldAfterAFewParagraphs() {
        let paragraph = String(repeating: "x", count: 200)
        let short = Array(repeating: MarkdownBlock.paragraph(paragraph), count: 3)
        #expect(RoomTranscriptLayout.folded(short).foldedAway == false, "a 600-character post was folded")

        let long = Array(repeating: MarkdownBlock.paragraph(paragraph), count: 8)
        let folded = RoomTranscriptLayout.folded(long)
        #expect(folded.foldedAway)
        #expect(folded.shown.count == 2, "shown \(folded.shown.count) of 8 paragraphs of 200")

        let giant = [MarkdownBlock.paragraph(String(repeating: "y", count: 2_000)),
                     MarkdownBlock.paragraph(paragraph)]
        #expect(RoomTranscriptLayout.folded(giant).shown.count == 1, "the first block wasn't shown")
    }

    @Test func foldedLooseListsKeepCountingAndStopAtBlankLines() {
        let item = String(repeating: "x", count: 200)
        let blocks = MarkdownBlock.parse("3. \(item)\n\n1. \(item)\n\n1. \(item)\n1. \(item)")
        let folded = RoomTranscriptLayout.folded(blocks)
        #expect(folded.foldedAway)
        #expect(folded.shown == [.numbered(.init([item, item], start: 3, breaks: [1]))])
    }
}

/// The words a room uses for its events and reactions.
struct RoomWordingTests {
    @Test func namesReadLikeASentence() {
        #expect(RoomWording.names(["ALE"]) == "ALE")
        #expect(RoomWording.names(["ALE", "SUKI"]) == "ALE and SUKI")
        #expect(RoomWording.names(["ALE", "SUKI", "BROOK"]) == "ALE, SUKI and BROOK")
        #expect(RoomWording.names(["ALE", "SUKI", "BROOK", "AYA", "FERN"]) == "ALE, SUKI and 3 others")
        #expect(RoomWording.names(["ALE", "ALE", "SUKI"]) == "ALE and SUKI", "a name was counted twice")
    }

    @Test func roomEventsReadAsPlainSentences() {
        #expect(RoomWording.systemLine(kind: "enter", authors: ["ALE", "SUKI"], targets: [], reasons: [], rsvps: [])
                == "ALE and SUKI joined")
        #expect(RoomWording.systemLine(kind: "invite", authors: ["ALE"], targets: ["CORAL", "AYA"],
                                       reasons: [], rsvps: []) == "ALE invited CORAL and AYA")
        #expect(RoomWording.systemLine(kind: "cancelled", authors: [], targets: [],
                                       reasons: ["entry_quorum"], rsvps: [])
                == "The meeting was cancelled: not enough members came")
        #expect(RoomWording.systemLine(kind: "rsvp", authors: ["AYA"], targets: [], reasons: [],
                                       rsvps: ["accepted"]) == "AYA accepted")
        #expect(RoomWording.systemLine(kind: "agenda_advance", authors: [], targets: [], reasons: [], rsvps: [])
                == "Agenda advance", "an unknown kind lost its name")
    }

    @Test func daysAreNamedRelativeToToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        let now = Date(timeIntervalSince1970: 1_792_134_000)
        let day: (Int) -> Date = { calendar.startOfDay(for: now.addingTimeInterval(Double($0) * 86_400)) }
        #expect(RoomWording.day(day(0), now: now, calendar: calendar) == "Today")
        #expect(RoomWording.day(day(-1), now: now, calendar: calendar) == "Yesterday")
        #expect(RoomWording.day(day(-3), now: now, calendar: calendar)
                == day(-3).formatted(.dateTime.weekday(.wide)))
    }

    @Test func lastActivityIsShortAndCoarse() {
        let now = Date(timeIntervalSince1970: 1_792_134_000)
        #expect(RoomWording.lastActivity(now.addingTimeInterval(-20), now: now) == "just now")
        #expect(RoomWording.lastActivity(now.addingTimeInterval(-4 * 60), now: now) == "4 min ago")
        #expect(RoomWording.lastActivity(now.addingTimeInterval(-3 * 3_600), now: now) == "3 h ago")
        #expect(RoomWording.lastActivity(now.addingTimeInterval(-30 * 3_600), now: now) == "yesterday")
        #expect(RoomWording.lastActivity(nil, now: now) == nil)
    }

    /// A room keeps its colour from launch to launch, and rooms differ.
    @Test func aRoomsColourIsStable() {
        #expect(RoomStyle.tint(for: "rm_fleet") == RoomStyle.tint(for: "rm_fleet"))
        // By hue: a colour with a light and a dark value is a new object each
        // time, so comparing the colours themselves would always find them
        // different.
        let hues = Set((0..<12).compactMap { RoomStyle.tint(for: "rm_\($0)").hue })
        #expect(hues.count > 6, "rooms share too few colours: \(hues.count) of 12")
    }
}

/// Who wrote each post, as the room screen shows them.
@MainActor
struct RoomAuthorTests {
    private final class NoClient: ManagementClient {
        func call(method: String, params: [String: any Sendable]) async throws -> Data { Data() }
    }

    @Test func theOperatorIsTheReader() {
        let model = RoomsViewModel(client: NoClient(), creatures: AgentCreatureDirectory())
        let me = EventAuthor(kind: "member", harness: "ck-operator", sessionId: "operator")
        #expect(model.isSelf(me))
        #expect(model.author(me).name == "You")
        #expect(!model.isSelf(EventAuthor(kind: "member", harness: "opencode", sessionId: "operator")))
    }

    /// An agent the fleet lists shows with the fleet's name and its creature;
    /// one it doesn't list falls back to the harness; a system beat is the
    /// room's own.
    @Test func agentsShowWithTheirCreatures() {
        let directory = AgentCreatureDirectory()
        let face = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let tint = CreatureTint(hue: 0.87, accentSaturation: 0.5)
        directory.update([AgentCreatureDirectory.Agent(
            agentID: "agent_ale", name: "ALE", harness: "opencode", session: "ses_ale", creature: face, tint: tint)])
        let model = RoomsViewModel(client: NoClient(), creatures: directory)

        let ale = model.author(EventAuthor(kind: "member", harness: "opencode", sessionId: "ses_ale"))
        #expect(ale.name == "ALE")
        #expect(ale.creature === face)
        #expect(ale.tint == tint, "the avatar's prepared tint wasn't used")

        let stranger = model.author(EventAuthor(kind: "member", harness: "pi", sessionId: "pi_x"))
        #expect(stranger.name == "pi")
        #expect(stranger.creature == nil)
        #expect(model.author(EventAuthor(kind: "system", harness: nil, sessionId: nil)).name == "Room")
    }

    /// The parts of a beat body the screen draws decode from the shape the
    /// computer stores. A target named some other way decodes as an unknown
    /// target rather than failing the whole transcript.
    @Test func beatBodiesDecodeTheirTargetsLeniently() throws {
        let json = Data("""
            [{"seq":1,"kind":"signal","body":{"kind":"ACK_AGREE","beatSeq":64,"note":"ok"}},
             {"seq":2,"kind":"invite","body":{"displayName":"ALE","target":{"harness":"opencode","sessionId":"ses_ale"}}},
             {"seq":3,"kind":"stage_grant","body":{"target":{"agent_id":"agent_x"}}},
             {"seq":4,"kind":"rsvp","body":{"rsvp":"accepted"}}]
            """.utf8)
        let events = try JSONDecoder().decode([RoomEvent].self, from: json)
        #expect(events[0].body?.beatSeq == 64)
        #expect(events[1].body?.target == RoomTargetIdentity(harness: "opencode", sessionId: "ses_ale"))
        #expect(events[1].body?.displayName == "ALE")
        #expect(events[2].body?.target == RoomTargetIdentity(harness: nil, sessionId: nil))
        #expect(events[3].body?.rsvp == "accepted")
    }
}

/// A room opens on its newest page, and earlier pages load when the reader
/// asks, until the room's first post.
@MainActor
struct RoomWindowTests {
    /// A computer serving one room of `head` posts that records the window
    /// each read asked for.
    final class WindowedRoom: ManagementClient, @unchecked Sendable {
        let head: UInt64
        let listsHead: Bool
        private let lock = NSLock()
        private var recorded: [(since: UInt64, limit: Int)] = []

        init(head: UInt64, listsHead: Bool = true) {
            self.head = head
            self.listsHead = listsHead
        }

        var reads: [(since: UInt64, limit: Int)] {
            lock.withLock { recorded }
        }

        private static var room: [String: Any] {
            ["roomId": "rm_big", "title": "Big room", "state": "active", "mode": "channel"]
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            switch method {
            case FedOperation.roomsListForUser.rawValue:
                var row: [String: Any] = ["room": Self.room]
                if listsHead { row["headSeq"] = head }
                return try JSONSerialization.data(withJSONObject: ["rooms": [row]])
            case FedOperation.roomsReadForUser.rawValue:
                let since = params["sinceSeq"] as? UInt64 ?? 0
                let limit = params["limit"] as? Int ?? 500
                lock.withLock { recorded.append((since, limit)) }
                let last = min(head, since + UInt64(limit))
                let events: [[String: Any]] = since < last
                    ? (since + 1...last).map { seq in
                        [
                            "seq": seq, "kind": "post",
                            "author": ["kind": "member", "harness": "opencode", "sessionId": "ses_a"],
                            "body": ["text": "post \(seq)"],
                            "createdAt": 1_792_134_000_000 + Double(seq) * 1_000,
                        ]
                    }
                    : []
                return try JSONSerialization.data(withJSONObject: [
                    "snapshot": ["room": Self.room, "headSeq": head],
                    "events": events, "servedSeq": last,
                ] as [String: Any])
            default:
                return Data("null".utf8)
            }
        }
    }

    @Test func aBusyRoomOpensOnItsNewestPage() async {
        let room = WindowedRoom(head: 400)
        let model = RoomsViewModel(client: room, creatures: AgentCreatureDirectory())
        await model.refreshRooms()
        await model.openRoom("rm_big")

        #expect(room.reads.first?.since == 250, "the room didn't open on its newest page")
        #expect(model.events.first?.seq == 251)
        #expect(model.events.last?.seq == 400)
        #expect(!model.reachedStart)
    }

    @Test func earlierPagesLoadUntilTheRoomsFirstPost() async {
        let room = WindowedRoom(head: 400)
        let model = RoomsViewModel(client: room, creatures: AgentCreatureDirectory())
        await model.refreshRooms()
        await model.openRoom("rm_big")

        await model.loadEarlier()
        #expect(room.reads.last.map { [$0.since, UInt64($0.limit)] } == [100, 150])
        #expect(model.events.first?.seq == 101)
        #expect(!model.reachedStart)

        await model.loadEarlier()
        #expect(room.reads.last.map { [$0.since, UInt64($0.limit)] } == [0, 100])
        #expect(model.events.map(\.seq) == Array(1...400), "posts were missed or doubled")
        #expect(model.reachedStart)

        let readsBefore = room.reads.count
        await model.loadEarlier()
        #expect(room.reads.count == readsBefore, "a room already read from its start was read again")
    }

    /// Opened before the list has the room, it reads its first page, learns
    /// the head from that read, and moves to the newest page, keeping none of
    /// the first.
    @Test func aRoomTheListDoesntKnowMovesToItsNewestPage() async {
        let room = WindowedRoom(head: 400, listsHead: false)
        let model = RoomsViewModel(client: room, creatures: AgentCreatureDirectory())
        await model.openRoom("rm_big")

        #expect(room.reads.map(\.since) == [0, 250])
        #expect(room.reads.first?.limit == 150)
        #expect(model.events.first?.seq == 251)
        #expect(model.events.count == 150, "posts from the first page were kept")
        #expect(!model.reachedStart)
    }

    @Test func aSmallRoomOpensWhole() async {
        let room = WindowedRoom(head: 40)
        let model = RoomsViewModel(client: room, creatures: AgentCreatureDirectory())
        await model.refreshRooms()
        await model.openRoom("rm_big")

        #expect(room.reads.first?.since == 0)
        #expect(model.events.count == 40)
        #expect(model.reachedStart)
    }
}
