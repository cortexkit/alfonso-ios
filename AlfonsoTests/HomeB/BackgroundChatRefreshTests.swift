import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The home screen keeps the chats beside the agent the dock rests on fresh,
/// nearest first, each at most every `backgroundChatInterval` seconds.
@MainActor
struct BackgroundChatRefreshTests {
    private let order = ["a", "b", "c", "d", "e", "f", "g"]
    private let now = Date(timeIntervalSince1970: 1_000)

    @Test func theNearestChatsAreReadFirst() {
        #expect(HomeShellLiveCoordinator.chatsToRead(
            dockOrder: order, focusedID: "d", readAt: [:], now: now,
            reach: 2, interval: 15, count: 4) == ["c", "e", "b", "f"])
    }

    /// The agent the dock is centred on is skipped: the home screen has built
    /// that agent's chat beside its page, and the chat reads its own messages.
    @Test func theRestingAgentIsSkipped() {
        #expect(!HomeShellLiveCoordinator.chatsToRead(
            dockOrder: order, focusedID: "d", readAt: [:], now: now,
            reach: 2, interval: 15, count: 7).contains("d"))
    }

    @Test func aChatReadRecentlyWaitsItsTurn() {
        let readAt = ["c": now.addingTimeInterval(-5), "e": now.addingTimeInterval(-20)]
        #expect(HomeShellLiveCoordinator.chatsToRead(
            dockOrder: order, focusedID: "d", readAt: readAt, now: now,
            reach: 2, interval: 15, count: 2) == ["e", "b"])
    }

    @Test func nothingIsReadWithoutAnAgentToRestOn() {
        #expect(HomeShellLiveCoordinator.chatsToRead(
            dockOrder: order, focusedID: nil, readAt: [:], now: now,
            reach: 2, interval: 15, count: 2).isEmpty)
    }
}

/// A chat that nothing happened in is brought up to date again and again. Its
/// file is left alone then, which spares the phone the writing.
struct UnchangedChatCopyTests {
    /// An atomic write replaces the file with a new one, so the same number
    /// shows that the file wasn't written again.
    private func number(of file: URL) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int)
    }

    @Test func keepingTheSameChatAgainDoesNotRewriteIt() async throws {
        try await withTemporaryFolder { folder in
            let key = ChatListCopies.Key(computer: "studio", harness: "broca", session: "quiet")
            let copies = ChatListCopies(directory: folder)
            await copies.write(Data("two messages".utf8), for: key)
            let file = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
            let written = try number(of: file)

            await copies.write(Data("two messages".utf8), for: key)
            #expect(try number(of: file) == written, "an unchanged chat was written again")

            // After the app starts again, what was read counts as written.
            let next = ChatListCopies(directory: folder)
            #expect(await next.read(key) == Data("two messages".utf8))
            await next.write(Data("two messages".utf8), for: key)
            #expect(try number(of: file) == written, "a chat that was only opened was written again")

            await next.write(Data("three messages".utf8), for: key)
            #expect(try number(of: file) != written, "a changed chat wasn't written")
            #expect(await next.read(key) == Data("three messages".utf8))
        }
    }
}
