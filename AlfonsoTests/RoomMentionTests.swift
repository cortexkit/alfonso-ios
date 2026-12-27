import Foundation
import Testing
import UIKit
@testable import Alfonso

/// A room's members as the phone shows them: the names its message bar
/// offers to mention, its members list, and the screen that offers both.
@MainActor
struct RoomMembersTests {
    static let roomID = "room_members"

    /// Mentions go by registry name: an agent member by the name the fleet
    /// lists, even where the room gives it another, and a member the fleet
    /// doesn't list by the one-word name the room gives it. Not the reader,
    /// and not a member with no name at all. The members come first, then
    /// everyone, then the fleet's other agents under their heading.
    @Test func mentionsGoByRegistryName() async {
        let directory = AgentCreatureDirectory()
        directory.update([
            .init(agentID: "agent_mason", name: "MASON-7", harness: "mason", session: "agent-mason", creature: nil),
            .init(agentID: "agent_occi", name: "OCCI", harness: "opencode", session: "ses_occi", creature: nil),
        ])
        let model = RoomsViewModel(client: MembersRoomClient(roomID: Self.roomID), creatures: directory)
        await model.openRoom(Self.roomID)
        #expect(model.mentionSuggestions(prefix: "") == [
            .target(.person("Athena", detail: "Member of this room")),
            .target(.agent("MASON-7", detail: "Member of this room", creature: nil)),
            .target(.person("SUBC", detail: "Member of this room")),
            .target(.everyone()),
            .heading("Not in this room"),
            .outsider(.agent("OCCI", detail: "Not woken by this post", creature: nil)),
        ])
        #expect(model.addressing(of: "@MASON-7 look") == .members)
        #expect(model.addressing(of: "@Mason look") == .nobody,
                "the room's own name for an agent the fleet lists still counted as a mention")
    }

    /// Chairs first, then everyone else by name, the reader last as "You".
    /// An invitation not yet answered, or declined, says so.
    @Test func theMembersListPutsChairsFirstAndTheReaderLast() async {
        let model = RoomsViewModel(client: MembersRoomClient(roomID: Self.roomID))
        await model.openRoom(Self.roomID)
        let rows = model.memberRows
        #expect(rows.map(\.author.name) == ["Mason", "Athena", "nameless", "SUBC", "You"])
        #expect(rows.map(\.isChair) == [true, false, false, false, false])
        #expect(rows.map(RoomMembersSheet.detail) == ["Chair", nil, "Declined", "Invited", nil])
    }

    @Test func anAcceptedOrUnrecordedInvitationNeedsNoWord() {
        #expect(RoomsViewModel.invitationWording(nil) == nil)
        #expect(RoomsViewModel.invitationWording("accepted") == nil)
        #expect(RoomsViewModel.invitationWording("declined") == "Declined")
        #expect(RoomsViewModel.invitationWording("pending") == "Invited")
    }

    /// Typing "@" offers the room's members, then everyone; typing on narrows
    /// them; picking one puts a chip in the draft with a space after it, and
    /// the room's draft holds it as "@name".
    @Test func typingAnAtSignOffersTheMembersAndPickingOneWritesIt() async throws {
        let (screen, model, window) = try await openScreen()
        defer { window.isHidden = true }
        let field = try #require(Self.field(in: screen.view))
        #expect(field.becomeFirstResponder(), "setup: the bar's field didn't take focus")

        type("@", into: field)
        #expect(screen.mentionHandlesForTesting == ["Athena", "Mason", "SUBC", "all"])
        type("@S", into: field)
        #expect(screen.mentionHandlesForTesting == ["SUBC"])

        screen.pickMentionForTesting("SUBC")
        #expect(MentionDraft.chips(in: field.textStorage).map(\.name) == ["SUBC"], "the pick wrote no chip")
        #expect(MentionDraft.plainText(of: field) == "@SUBC ")
        #expect(model.composerText == "@SUBC ", "the picked name didn't reach the room's draft")
        #expect(field.selectedRange == NSRange(location: 2, length: 0), "the caret isn't after the chip and its space")
        #expect(screen.mentionHandlesForTesting.isEmpty, "the names stayed up after one was picked")
    }

    /// Sending a post takes the transcript to its newest post, so the reader
    /// sees their post arrive wherever they had scrolled.
    @Test func sendingAPostAsksForTheNewestPost() async throws {
        let (screen, model, window) = try await openScreen()
        defer { window.isHidden = true }
        let field = try #require(Self.field(in: screen.view))
        type("Hello room", into: field)
        #expect(model.composerText == "Hello room")
        #expect(screen.newestRequestsForTesting == 0)

        let send = try #require(Self.button(in: screen.view, labelled: "Send message"))
        send.sendActions(for: .touchUpInside)
        #expect(screen.newestRequestsForTesting == 1, "sending didn't take the transcript to the newest post")
    }

    /// Scrolled up away from the newest post, the screen shows the chat's
    /// jump button; tapping it takes the reader back, and it goes.
    @Test func theJumpButtonShowsAwayFromTheNewestPostAndTakesTheReaderBack() async throws {
        let (screen, _, window) = try await openScreen()
        defer { window.isHidden = true }
        #expect(!screen.showsJumpButtonForTesting, "the jump button showed at the newest post")

        let transcript = try #require(Self.transcriptScrollView(in: screen.view))
        transcript.setContentOffset(CGPoint(x: 0, y: -transcript.adjustedContentInset.top), animated: false)
        #expect(await eventuallyValue { screen.showsJumpButtonForTesting ? true : nil } == true,
                "no jump button after scrolling up to the room's first posts")

        let jump = try #require(Self.button(in: screen.view, identifier: "jump-to-newest"))
        jump.sendActions(for: .touchUpInside)
        #expect(await eventuallyValue { screen.showsJumpButtonForTesting ? nil : true } == true,
                "the jump button didn't take the reader back to the newest post")
    }

    // MARK: Urgency

    /// Whom a draft addresses follows the prefrontal service's mention matching:
    /// ASCII letters without case, not inside a word, and not carried on by a
    /// letter, digit, "_", "-" or a combining mark.
    @Test func addressingMatchesTheRoomServicesMentionRule() {
        let members = ["SUBC", "Athena"]
        for (text, expected) in [
            ("@all please look", RoomAddressing.everyone),
            ("Heads up @ALL, now", .everyone),
            ("(@all)", .everyone),
            ("@all and @SUBC", .everyone),
            ("@subc can you check", .members),
            ("thanks @Athena.", .members),
            ("x@all", .nobody),
            ("_@all", .nobody),
            ("@all-hands", .nobody),
            ("@allison", .nobody),
            ("@all\u{0301}", .nobody),
            ("@SUBCx", .nobody),
            ("no mention here", .nobody),
            ("", .nobody),
        ] {
            #expect(RoomMentions.addressing(of: text, memberHandles: members) == expected, "\(text)")
        }
    }

    /// Urgent goes out only when it is on and the post addresses someone, and
    /// it is off again after the post.
    @Test func urgentIsSentOnlyWhenOnAndThePostAddressesSomeone() async {
        let posts = PostRecorder()
        let model = RoomsViewModel(client: MembersRoomClient(roomID: Self.roomID, posts: posts))
        await model.openRoom(Self.roomID)

        model.composerText = "@all standup in five"
        model.composerUrgent = true
        await model.post()
        #expect(model.composerUrgent == false, "urgent stayed on after the post")

        model.composerText = "@SUBC please look"
        await model.post()

        model.composerText = "nobody is named here"
        model.composerUrgent = true
        await model.post()

        #expect(posts.urgent == [true, nil, nil])
    }

    /// The switch shows while the draft addresses someone, says what it does
    /// for that draft, and gives way to the names to mention while they show.
    @Test func theUrgentSwitchShowsWhileTheDraftAddressesSomeone() async throws {
        let (screen, model, window) = try await openScreen()
        defer { window.isHidden = true }
        let field = try #require(Self.field(in: screen.view))
        #expect(field.becomeFirstResponder(), "setup: the bar's field didn't take focus")

        type("Hello room", into: field)
        #expect(!screen.showsUrgencyForTesting, "the switch showed for a post that addresses no one")
        type("@all ", into: field)
        #expect(screen.showsUrgencyForTesting, "no switch for an @all post")
        type("@all @", into: field)
        #expect(!screen.mentionHandlesForTesting.isEmpty, "setup: no names offered after a second @")
        #expect(!screen.showsUrgencyForTesting, "the switch showed over the names to mention")
        type("@all ", into: field)
        #expect(screen.showsUrgencyForTesting, "no switch for an @all post")
        type("@SUBC look", into: field)
        #expect(screen.showsUrgencyForTesting, "no switch for a post to a named member")
        #expect(model.composerUrgent == false, "the switch wasn't off by default")
        type("never mind", into: field)
        #expect(!screen.showsUrgencyForTesting, "the switch stayed after the mention was removed")
    }

    /// The room's message field asks for the email layout: @ beside the space
    /// bar, so naming a member takes one key, and a return key, which the
    /// social layout lacks, so a post can still start a new line.
    @Test func theRoomFieldsKeyboardHasAnAtKey() async throws {
        let (screen, _, window) = try await openScreen()
        defer { window.isHidden = true }
        let field = try #require(Self.field(in: screen.view))
        #expect(field.keyboardType == .emailAddress)
    }

    /// In a meeting urgency does nothing for anyone but its chair, and "@all"
    /// already wakes every member, so a meeting offers no switch and its posts
    /// never go out urgent.
    @Test func aMeetingOffersNoUrgentSwitch() async throws {
        let posts = PostRecorder()
        let model = RoomsViewModel(client: MembersRoomClient(roomID: Self.roomID, posts: posts, mode: "meeting"))
        await model.openRoom(Self.roomID)
        #expect(!model.offersUrgency, "a meeting offered urgency")

        model.composerText = "@all decision time"
        model.composerUrgent = true
        await model.post()
        #expect(posts.urgent == [nil], "a meeting post went out urgent")

        let (screen, _, window) = try await openScreen(mode: "meeting")
        defer { window.isHidden = true }
        let field = try #require(Self.field(in: screen.view))
        type("@all ", into: field)
        #expect(!screen.showsUrgencyForTesting, "a meeting showed the switch")
    }

    /// The Urgent card grows with its text instead of cutting it off: at a
    /// large text size it is taller, and always exactly as tall as its
    /// content needs.
    @Test func theUrgentCardGrowsToFitItsText() async throws {
        let (screen, _, window) = try await openScreen()
        defer { window.isHidden = true }
        let field = try #require(Self.field(in: screen.view))
        type("@SUBC look", into: field)
        screen.view.layoutIfNeeded()
        #expect(screen.showsUrgencyForTesting, "setup: no switch for a post to a named member")
        let regular = screen.urgencyCardHeightsForTesting
        #expect(abs(regular.shown - regular.needed) < 0.5,
                "the card is \(regular.shown) tall where its content needs \(regular.needed)")

        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraLarge
        let large = await eventuallyValue { () -> (shown: CGFloat, needed: CGFloat)? in
            screen.view.setNeedsLayout()
            screen.view.layoutIfNeeded()
            let heights = screen.urgencyCardHeightsForTesting
            return heights.shown > regular.shown + 20 ? heights : nil
        }
        let grown = try #require(large, "the card kept its height when its text grew")
        #expect(abs(grown.shown - grown.needed) < 0.5,
                "the card is \(grown.shown) tall where its content needs \(grown.needed)")
    }

    /// The two room cards and the suggestion card share the composer shape.
    @Test func theCardsAboveTheBarShareItsCorners() throws {
        let width: CGFloat = 360
        let urgent = RoomUrgencyCard(urgent: false, addressing: .everyone, onChange: { _ in })
        let share = RoomShareCard(text: "Check the release notes.", more: 0, onEdit: {}, onDelete: {})
        for (card, height) in [(urgent as UIView, urgent.height(width: width, category: .large)),
                               (share as UIView, share.height(width: width, category: .large))] {
            card.frame = CGRect(x: 0, y: 0, width: width, height: height)
            card.layoutIfNeeded()
            let surface = try #require(card.subviews.first as? PaperSurface)
            #expect(surface.layer.cornerRadius == ComposerMetrics.floatingCardCornerRadius)
            #expect(surface.layer.cornerCurve == .continuous)
            #expect(surface.layer.borderWidth == 0.75)
            #expect(surface.layer.shadowOpacity > 0)
            let visible = surface.content.subviews.filter { !$0.isHidden }
            let leading = try #require(visible.map(\.frame.minX).min())
            #expect(abs(leading - RoomFloatingCard.inset) < 0.001)
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        #expect(try source("Alfonso/Mentions/MentionSuggestionListView.swift").contains("private let card = CommandCardView()"))
        #expect(try source("Alfonso/Rooms/RoomScreenController.swift").contains("private let mentionList = MentionSuggestionListView("))
        #expect(CommandOverlayMetrics.cornerRadius == ComposerMetrics.floatingCardCornerRadius)
    }

    // MARK: Shares that may already be posted

    /// A post the share sheet couldn't confirm waits above the bar in its own
    /// room on its own computer; Edit puts its words in the bar as a new draft
    /// and drops it from the list, so it is never posted under its old id.
    @Test func aShareThatMayBePostedOffersItsWordsForANewPost() async throws {
        let shares = Self.emptyShares()
        try shares.add(Self.share(id: "s1", computer: "computer-a", text: "Look at this article"))
        let (screen, _, window) = try await openScreen(computer: "computer-a", shares: shares)
        defer { window.isHidden = true }
        #expect(screen.shareCardShownForTesting, "a waiting share showed no card")

        screen.editShareForTesting()
        let field = try #require(Self.field(in: screen.view))
        #expect(field.text == "Look at this article")
        #expect(shares.all.isEmpty, "an edited share stayed listed, so it could be offered again")
        #expect(!screen.shareCardShownForTesting)
    }

    /// The list keys shares by the computer that keeps the room, so a share
    /// for a room of the same id on another computer isn't this room's.
    @Test func aShareFromAnotherComputersRoomShowsNoCard() async throws {
        let shares = Self.emptyShares()
        try shares.add(Self.share(id: "s1", computer: "computer-b", text: "Elsewhere"))
        let (screen, _, window) = try await openScreen(computer: "computer-a", shares: shares)
        defer { window.isHidden = true }
        #expect(!screen.shareCardShownForTesting)
    }

    @Test func theShareCardGivesWayToTheNamesAndTheUrgentSwitch() {
        #expect(RoomScreenController.showsShareCard(waiting: 1, mayPost: true, mentionsShowing: false, urgencyShowing: false))
        #expect(!RoomScreenController.showsShareCard(waiting: 0, mayPost: true, mentionsShowing: false, urgencyShowing: false))
        #expect(!RoomScreenController.showsShareCard(waiting: 1, mayPost: false, mentionsShowing: false, urgencyShowing: false))
        #expect(!RoomScreenController.showsShareCard(waiting: 1, mayPost: true, mentionsShowing: true, urgencyShowing: false))
        #expect(!RoomScreenController.showsShareCard(waiting: 1, mayPost: true, mentionsShowing: false, urgencyShowing: true))
    }

    private static func emptyShares() -> UnknownRoomShares {
        UnknownRoomShares(file: FileManager.default.temporaryDirectory
            .appendingPathComponent("room-shares-\(UUID().uuidString).json"))
    }

    private static func share(id: String, computer: String, text: String) -> UnknownRoomShares.Share {
        UnknownRoomShares.Share(
            shareId: id, roomId: roomID, computer: computer, text: text, sendId: id,
            sharedAt: Date(), problem: .shareMayHaveArrived(since: Date()))
    }

    @Test func theSwitchSaysWhatItDoesForEachDraft() {
        #expect(RoomUrgencyCard.detail(urgent: false, addressing: .everyone)
                == "Reaches everyone at their next wake.")
        #expect(RoomUrgencyCard.detail(urgent: false, addressing: .members)
                == "Wakes them outside quiet hours.")
        #expect(RoomUrgencyCard.detail(urgent: true, addressing: .everyone)
                == "Wakes them now, even in quiet hours.")
    }

    // MARK: Helpers

    /// The first value `read` returns within five seconds, polling.
    private func eventuallyValue<T>(_ read: () -> T?) async -> T? {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if let value = read() { return value }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return read()
    }

    private func openScreen(
        mode: String = "channel", computer: String? = nil, shares: UnknownRoomShares? = nil
    ) async throws -> (RoomScreenController, RoomsViewModel, UIWindow) {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // A directory of its own, so agents another test lists in the shared
        // one never show up among the names offered here.
        let model = RoomsViewModel(
            client: MembersRoomClient(roomID: Self.roomID, mode: mode, computerID: computer),
            creatures: AgentCreatureDirectory())
        await model.openRoom(Self.roomID)
        let screen = RoomScreenController(
            model: model, roomId: Self.roomID, unknownShares: shares ?? Self.emptyShares())
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = UINavigationController(rootViewController: screen)
        window.makeKeyAndVisible()
        _ = try #require(await eventuallyValue {
            Self.bar(in: screen.view).flatMap { $0.isHidden ? nil : $0 }
        }, "setup: no message bar was offered")
        try await Task.sleep(for: .milliseconds(400))
        return (screen, model, window)
    }

    /// Types `text` as the draft, with the caret at its end, as the keyboard
    /// would leave it.
    private func type(_ text: String, into field: UITextView) {
        field.text = text
        field.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        field.delegate?.textViewDidChange?(field)
    }

    private static func bar(in root: UIView) -> ScreenComposerContainer? {
        if let bar = root as? ScreenComposerContainer { return bar }
        return root.subviews.lazy.compactMap { bar(in: $0) }.first
    }

    private static func field(in root: UIView) -> ComposerTextField? {
        if let field = root as? ComposerTextField { return field }
        return root.subviews.lazy.compactMap { field(in: $0) }.first
    }

    private static func button(in root: UIView, labelled label: String) -> UIButton? {
        if let button = root as? UIButton, button.accessibilityLabel == label { return button }
        return root.subviews.lazy.compactMap { button(in: $0, labelled: label) }.first
    }

    private static func button(in root: UIView, identifier: String) -> UIButton? {
        if let button = root as? UIButton, button.accessibilityIdentifier == identifier { return button }
        return root.subviews.lazy.compactMap { button(in: $0, identifier: identifier) }.first
    }

    /// The transcript's scroll view: the tallest scroll view in the screen
    /// that isn't a text view (the bar's field is one too).
    private static func transcriptScrollView(in root: UIView) -> UIScrollView? {
        var found: [UIScrollView] = []
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView, !(scroll is UITextView) { found.append(scroll) }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found.max { $0.contentSize.height < $1.contentSize.height }
    }
}

/// Serves one channel with forty posts, taller than the screen, and five
/// members: Mason, its chair; Athena; a member the room gives no name, who
/// declined; SUBC, invited and not yet answered; and the reader.
private struct MembersRoomClient: ManagementClient {
    let roomID: String
    /// Records each post's `urgent` parameter, when a test asks.
    var posts: PostRecorder? = nil
    /// The room's mode; a test can serve the same room as a meeting.
    var mode = "channel"
    /// The paired computer the room's client stands for.
    var computerID: String? = nil

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.roomsReadForUser.rawValue:
            return try JSONSerialization.data(withJSONObject: Self.read(roomID: roomID, mode: mode))
        case FedOperation.roomsPost.rawValue:
            posts?.record(params["urgent"] as? Bool)
            return try JSONEncoder().encode(RoomWriteReceipt(roomId: roomID, eventId: "post", state: .committed))
        case FedOperation.roomsSignal.rawValue:
            return try JSONEncoder().encode(RoomWriteReceipt(roomId: roomID, eventId: "signal", state: .committed))
        default:
            return try JSONSerialization.data(withJSONObject: [String: Any]())
        }
    }

    private static func read(roomID: String, mode: String) -> [String: Any] {
        let mason: [String: Any] = ["kind": "member", "harness": "mason", "sessionId": "agent-mason"]
        let athena: [String: Any] = ["kind": "member", "harness": "athena", "sessionId": "agent-athena"]
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        let events: [[String: Any]] = (1...40).map { seq in
            [
                "seq": seq, "kind": "post", "author": seq % 2 == 0 ? mason : athena,
                "body": ["text": "Post \(seq) says something about the work in a sentence or two."],
                "createdAt": now - Int64(41 - seq) * 60_000,
            ]
        }
        return [
            "canPost": true,
            "canAck": true,
            "snapshot": [
                "room": ["roomId": roomID, "title": "Members", "state": "active", "mode": mode],
                "members": [
                    ["identity": ["harness": "mason", "sessionId": "agent-mason"],
                     "displayName": "Mason", "role": "chair", "rsvp": "accepted"],
                    ["identity": ["harness": "athena", "sessionId": "agent-athena"],
                     "displayName": "Athena", "role": "member", "rsvp": "accepted"],
                    ["identity": ["harness": "nameless", "sessionId": "agent-nameless"],
                     "role": "member", "rsvp": "declined"],
                    ["identity": ["harness": "subc", "sessionId": "agent-subc"],
                     "displayName": "SUBC", "role": "member", "rsvp": "pending"],
                    ["identity": ["harness": RoomsViewModel.operatorHarness, "sessionId": "operator"],
                     "displayName": "operator", "role": "member", "rsvp": "accepted"],
                ],
                "headSeq": 40,
            ],
            "events": events,
            "servedSeq": 40,
        ]
    }
}

/// The `urgent` parameter of each post a test's room client received, nil
/// where the post didn't carry one.
private final class PostRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Bool?] = []

    func record(_ urgent: Bool?) {
        lock.withLock { recorded.append(urgent) }
    }

    var urgent: [Bool?] { lock.withLock { recorded } }
}
