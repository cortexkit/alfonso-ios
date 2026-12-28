import Foundation
import Intents
import Testing
import UniformTypeIdentifiers
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The files the app and its share extension exchange, the message a share
/// becomes, and the share sheet's picking and ordering.
@MainActor
struct ShareExchangeTests {
    private static func folder() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("share-exchange-\(UUID().uuidString)", isDirectory: true)
    }

    private static let targets = ShareTargets(
        agents: [
            .init(agentId: "a-coral", name: "CORAL", computer: "k1", computerName: "home-mac",
                  session: "ses_1", harness: "opencode"),
            .init(agentId: "a-ale", name: "ALE", computer: "k1", computerName: "home-mac",
                  session: "ses_2", harness: "opencode"),
            .init(agentId: "a-suki", name: "SUKI", computer: "k2", computerName: "Test VM",
                  session: "ses_3", harness: nil),
        ],
        rooms: [.init(roomId: "room_notices", title: "release-notes", computer: "k1", computerName: "home-mac")],
        namesComputers: true)

    // MARK: The message

    @Test func aNoteComesFirstThenTheLinkWithItsTitle() throws {
        let link = try #require(URL(string: "https://github.com/cortexkit/magic-context/issues"))
        #expect(ShareMessage.text(note: "  Look at this one  ", link: link, title: "Issues · cortexkit/magic-context",
                                  sharedText: nil)
                == "Look at this one\n\n[Issues · cortexkit/magic-context](https://github.com/cortexkit/magic-context/issues)")
    }

    @Test func aLinkWithoutATitleIsSentAsItsAddress() throws {
        let link = try #require(URL(string: "https://example.com/a"))
        #expect(ShareMessage.text(note: "", link: link, title: nil, sharedText: nil) == "https://example.com/a")
        #expect(ShareMessage.text(note: "", link: link, title: "   ", sharedText: nil) == "https://example.com/a")
    }

    @Test func bracketsInATitleCantBreakTheLink() throws {
        let link = try #require(URL(string: "https://example.com/a"))
        #expect(ShareMessage.text(note: "", link: link, title: "[WIP] a\\b", sharedText: nil)
                == "[\\[WIP\\] a\\\\b](https://example.com/a)")
    }

    @Test func sharedTextFollowsTheNoteAndNeverRepeatsTheLink() throws {
        #expect(ShareMessage.text(note: "Why?", link: nil, title: nil, sharedText: "A quote\n") == "Why?\n\nA quote")
        let link = try #require(URL(string: "https://example.com/a"))
        #expect(ShareMessage.text(note: "", link: link, title: "A", sharedText: "https://example.com/a")
                == "[A](https://example.com/a)")
    }

    // MARK: The files

    @Test func targetsRoundTripAndAnotherVersionReadsAsNone() throws {
        let root = Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.targets.save(to: root)
        #expect(ShareTargets.load(from: root) == Self.targets)

        var future = Self.targets
        future.version = ShareTargets.currentVersion + 1
        try future.save(to: root)
        #expect(ShareTargets.load(from: root) == nil, "a format this build doesn't know was read")
    }

    @Test func inboxItemsLoadOldestFirstAndAnUnreadableFileIsLeftInPlace() throws {
        let root = Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let newer = ShareInboxItem(id: "b", createdAt: Date(timeIntervalSince1970: 200),
                                   target: .room(roomId: "r", computer: "k1"), text: "two", state: .uncertain)
        let older = ShareInboxItem(id: "a", createdAt: Date(timeIntervalSince1970: 100),
                                   target: .agent(agentId: "x", session: "s", harness: nil, computer: "k1"),
                                   text: "one", state: .notSent)
        try newer.save(to: root)
        try older.save(to: root)
        let junk = ShareInboxItem.file(id: "junk", in: root)
        try Data("{".utf8).write(to: junk)

        #expect(ShareInboxItem.loadAll(from: root) == [older, newer])
        ShareInboxItem.remove(id: "a", from: root)
        #expect(ShareInboxItem.loadAll(from: root) == [newer])
        #expect(FileManager.default.fileExists(atPath: junk.path), "an unreadable share was deleted")
    }

    // MARK: The share sheet

    @Test func aSuggestionPicksAnAgentButNotAnUnknownTargetOrARoom() throws {
        let root = Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.targets.save(to: root)
        let content = SharedContent(link: nil, title: nil, text: "A share")
        func sheet(_ id: String) -> ShareSheetModel {
            let intent = INSendMessageIntent(
                recipients: nil, outgoingMessageType: .outgoingMessageText, content: nil,
                speakableGroupName: nil, conversationIdentifier: id, serviceName: nil,
                sender: nil, attachments: nil)
            return ShareSheetModel(content: content, root: root, intent: intent)
        }

        let known = sheet("a-ale")
        #expect(known.picked == ["a-ale"])
        #expect(known.canSend)
        known.toggle("a-ale")
        #expect(known.picked.isEmpty)
        #expect(sheet("unknown").picked.isEmpty)
        #expect(sheet(Self.targets.rooms[0].id).picked.isEmpty)
    }

    @Test func recordedSharesDonateOncePerAgentAndNeverForRooms() throws {
        let root = Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let sheet = try model(root: root)
        sheet.toggle("a-ale")
        sheet.toggle(Self.targets.rooms[0].id)
        sheet.toggle("a-coral")
        var donations: [INInteraction] = []
        sheet.donateRecordedShares(sheet.plannedShares(), using: AgentInteractions(picture: { _ in nil }, donate: {
            donations.append($0)
        }))

        let intents = donations.compactMap { $0.intent as? INSendMessageIntent }
        #expect(donations.count == 2)
        #expect(intents.map(\.conversationIdentifier) == ["a-ale", "a-coral"])
        #expect(intents.allSatisfy { $0.content == nil && $0.attachments == nil })
    }

    private func model(root: URL, content: SharedContent? = nil) throws -> ShareSheetModel {
        try Self.targets.save(to: root)
        let link = try #require(URL(string: "https://example.com/page"))
        return ShareSheetModel(
            content: content ?? SharedContent(link: link, title: "Page", text: nil), root: root,
            now: { Date(timeIntervalSince1970: 1_000) })
    }

    @Test func eachPickedTargetGetsItsOwnItemWithItsOwnID() throws {
        let root = Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let sheet = try model(root: root)
        #expect(!sheet.canSend)
        sheet.note = "For you"
        sheet.toggle("a-ale")
        sheet.toggle(Self.targets.rooms[0].id)
        #expect(sheet.sendTitle == "Send")

        let items = sheet.items()
        #expect(items.map(\.target) == [
            .agent(agentId: "a-ale", session: "ses_2", harness: "opencode", computer: "k1"),
            .room(roomId: "room_notices", computer: "k1"),
        ])
        #expect(items.allSatisfy { $0.text == "For you\n\n[Page](https://example.com/page)" && $0.state == .notSent })
        #expect(Set(items.map(\.id)).count == 2, "two targets shared one id")

        sheet.toggle("a-ale")
        #expect(sheet.items().map(\.target) == [.room(roomId: "room_notices", computer: "k1")])
    }

    @Test func targetsSharedToBeforeComeFirstAndSearchNarrows() throws {
        let root = Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try model(root: root)
        #expect(first.agents.map(\.agentId) == ["a-coral", "a-ale", "a-suki"])
        first.toggle("a-suki")
        first.rememberPicked()

        let next = try model(root: root)
        #expect(next.agents.map(\.agentId) == ["a-suki", "a-coral", "a-ale"])
        next.query = "vm"
        #expect(next.agents.map(\.agentId) == ["a-suki"], "search didn't match the computer's name")
        next.query = "release"
        #expect(next.agents.isEmpty)
        #expect(next.rooms.map(\.roomId) == ["room_notices"])

        // Send goes to a picked one, so a search never hides it.
        next.toggle(try #require(next.rooms.first).id)
        next.query = "vm"
        next.toggle(try #require(next.agents.first).id)
        next.query = "matches nothing"
        #expect(next.agents.map(\.agentId) == ["a-suki"] && next.rooms.map(\.roomId) == ["room_notices"])
    }

    /// A share goes to at most `targetLimit` targets: one short-lived
    /// connection to a computer carries at most that many calls.
    @Test func pickingStopsAtTheTargetLimit() throws {
        let root = Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let many = ShareTargets(
            agents: (0..<10).map {
                ShareTargets.Agent(agentId: "a\($0)", name: "Agent \($0)", computer: "k1",
                                   computerName: "home-mac", session: "s\($0)", harness: nil)
            },
            rooms: [], namesComputers: false)
        try many.save(to: root)
        let link = try #require(URL(string: "https://example.com/page"))
        let sheet = ShareSheetModel(content: SharedContent(link: link, title: "Page", text: nil), root: root)
        for agent in many.agents { sheet.toggle(agent.id) }
        #expect(sheet.items().map(\.id).count == ShareSheetModel.targetLimit,
                "a share went to more targets than one connection carries")
        #expect(sheet.isAtTargetLimit)
        #expect(!sheet.canPick(many.agents[9].id))
        #expect(sheet.canPick(many.agents[0].id), "a picked target can't be unpicked at the limit")
        sheet.toggle(many.agents[0].id)
        #expect(sheet.canPick(many.agents[9].id))
    }

    /// A message over `textLimit` bytes of UTF-8 can't be sent; one at the
    /// limit can.
    @Test func aMessageOverTheTextLimitCantBeSent() throws {
        let root = Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let sheet = try model(root: root, content: SharedContent(link: nil, title: nil, text: "x"))
        sheet.toggle("a-ale")
        // Two bytes a character in UTF-8, so the limit counts bytes, not characters.
        sheet.note = String(repeating: "é", count: ShareSheetModel.textLimit / 2)
        #expect(sheet.messageText.utf8.count > ShareSheetModel.textLimit)
        #expect(sheet.isTooLong)
        #expect(!sheet.canSend)
        sheet.note = ""
        let fill = ShareSheetModel.textLimit - sheet.messageText.utf8.count
        sheet.note = String(repeating: "a", count: fill - 2)
        #expect(sheet.messageText.utf8.count <= ShareSheetModel.textLimit)
        #expect(sheet.canSend)
    }

    @Test func aSheetWithNoTargetsFileOffersNothing() {
        let sheet = ShareSheetModel(content: SharedContent(), root: Self.folder())
        #expect(sheet.targets == nil)
        #expect(sheet.agents.isEmpty && sheet.rooms.isEmpty)
    }

    // MARK: Reading what was shared

    @Test func aLinkTakesItsTitleFromTheItemsDescription() async throws {
        let url = try #require(URL(string: "https://github.com/cortexkit/aft"))
        let item = NSExtensionItem()
        item.attributedContentText = NSAttributedString(string: "cortexkit/aft")
        item.attachments = [NSItemProvider(item: url as NSURL, typeIdentifier: UTType.url.identifier)]
        let content = await SharedContent.load(from: [item])
        #expect(content == SharedContent(link: url, title: "cortexkit/aft", text: nil))
    }

    @Test func textThatIsOnlyAnAddressBecomesTheLink() async throws {
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(
            item: " https://example.com/x " as NSString, typeIdentifier: UTType.plainText.identifier)]
        let content = await SharedContent.load(from: [item])
        #expect(content.link == URL(string: "https://example.com/x"))
        #expect(content.text == nil)
    }

    @Test func aDescriptionThatIsTheLinkIsNotATitle() async throws {
        let url = try #require(URL(string: "https://example.com/y"))
        let item = NSExtensionItem()
        item.attributedContentText = NSAttributedString(string: "https://example.com/y")
        item.attachments = [NSItemProvider(item: url as NSURL, typeIdentifier: UTType.url.identifier)]
        #expect(await SharedContent.load(from: [item]).title == nil)
    }
}
