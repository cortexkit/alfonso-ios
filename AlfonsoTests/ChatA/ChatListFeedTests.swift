import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The chat list's connection, against a computer that holds one chat and
/// answers as Chat Views does.
struct ChatListFeedTests {
    private static func feed(_ computer: ChatListComputer, kept: Data = Data()) throws -> ChatListFeed {
        try ChatListFeed(client: computer, session: "ses_1", harness: "broca", kept: kept)
    }

    private static func lines(_ feed: ChatListFeed) async -> [String] {
        await feed.snapshot().entries.map(\.message.text)
    }

    @MainActor
    @Test func aChatIsWatchedOnceAndGrows() async throws {
        let computer = ChatListComputer(lines: 3)
        let feed = try Self.feed(computer)
        await feed.shows(.full)
        await feed.watch(true)
        #expect(await WatchTestSupport.eventually { await Self.lines(feed).count == 3 })
        computer.put(.person("line 4", message: 4))
        #expect(await WatchTestSupport.eventually { await Self.lines(feed).last == "line 4" })
        let calls = computer.calls
        #expect(calls.map(\.method) == [FedOperation.sessionChatWatch.rawValue])
        #expect(calls[0].members["session"] == "ses_1" && calls[0].members["harness"] == "broca")
        #expect(calls[0].members["view"] == "full")
        await feed.close()
    }

    /// What is missing near the screen comes by itself, and only that.
    @MainActor
    @Test func whatIsMissingAboveIsRead() async throws {
        let computer = ChatListComputer(lines: 400)
        let feed = try Self.feed(computer)
        await feed.shows(.full)
        await feed.watch(true)
        #expect(await WatchTestSupport.eventually { await Self.lines(feed).count >= ChatListFollower.limits.ahead })
        await WatchTestSupport.settle()
        let held = await feed.snapshot()
        #expect(held.runs.count == 1 && held.entries.count < 400, "nobody has scrolled up that far")
        #expect(held.entries.map(\.message.text) == (401 - held.entries.count...400).map { "line \($0)" })
        // The reader scrolls to the top of it.
        await feed.shows(.full, between: .init(first: held.entries[0].name, last: held.entries[10].name))
        #expect(await WatchTestSupport.eventually { await Self.lines(feed).count > held.entries.count })
        await feed.close()
    }

    /// A lost connection leaves the chat as it is, and coming back asks only
    /// for what is new.
    @MainActor
    @Test func aLostConnectionIsNoNews() async throws {
        let computer = ChatListComputer(lines: 3)
        let feed = try Self.feed(computer)
        await feed.shows(.full)
        await feed.watch(true)
        #expect(await WatchTestSupport.eventually { await Self.lines(feed).count == 3 })
        computer.watches[0].send(WatchTestSupport.ended(ManagementWatchEnd.sessionLost))
        await WatchTestSupport.settle()
        let lost = await feed.snapshot()
        #expect(lost.entries.count == 3 && lost.trouble == nil && lost.refused == nil)
        await feed.connectionMayBeBack()
        #expect(await WatchTestSupport.eventually { computer.watches.count == 2 })
        #expect(computer.calls.last?.members["after"] == "101" && computer.calls.last?.members["log"] == "log")
        computer.put(.person("line 4", message: 4))
        #expect(await WatchTestSupport.eventually { await Self.lines(feed) == ["line 1", "line 2", "line 3", "line 4"] })
        await feed.close()
    }

    @MainActor
    @Test func aPlaceFarAwayIsFetchedWithWhatStandsAroundIt() async throws {
        let computer = ChatListComputer(lines: 1_000)
        let feed = try Self.feed(computer)
        await feed.shows(.full)
        await feed.watch(true)
        #expect(await WatchTestSupport.eventually { await Self.lines(feed).last == "line 1000" })
        #expect(await feed.find(.message("m40")) == .here("m40"))
        let there = await feed.snapshot()
        #expect(there.entries.contains { $0.name == "m40" } && there.runs.count == 2)
        #expect(await feed.find(.message("nowhere")) == .gone)
        await feed.close()
    }

    /// Nobody asks again for a chat that no app may read.
    @MainActor
    @Test func aRefusalForGoodIsSaidAndNotAskedAgain() async throws {
        let computer = ChatListComputer(lines: 3)
        computer.refuse("chat_not_readable")
        let feed = try Self.feed(computer)
        await feed.shows(.full)
        await feed.watch(true)
        #expect(await WatchTestSupport.eventually { await feed.snapshot().refused != nil })
        guard case .refused(let code, _, _) = await feed.snapshot().refused else { return #expect(Bool(false), "a refusal") }
        #expect(code == "chat_not_readable")
        await feed.connectionMayBeBack()
        await WatchTestSupport.settle()
        #expect(computer.calls.count == 1)
        await feed.close()
    }

    /// The copy on disk stands before the computer has said anything.
    @MainActor
    @Test func aKeptChatStandsAtOnce() async throws {
        let computer = ChatListComputer(lines: 3)
        let first = try Self.feed(computer)
        await first.shows(.full)
        await first.watch(true)
        #expect(await WatchTestSupport.eventually { await Self.lines(first).count == 3 })
        let kept = await first.copy()
        await first.close()
        let feed = try Self.feed(computer, kept: kept)
        await feed.shows(.full)
        #expect(await Self.lines(feed) == ["line 1", "line 2", "line 3"])
        #expect(await feed.snapshot().state == nil, "whether it works now isn't known yet")
        await feed.close()
    }

    /// Nothing is asked for a chat that isn't watched. Whoever waits for a
    /// place there still hears when the screen leaves.
    @Test func aSearchEndsWithItsScreen() async throws {
        let feed = try Self.feed(ChatListComputer(lines: 3))
        await feed.shows(.full)
        async let found = feed.find(.message("m1"))
        try await Task.sleep(for: .milliseconds(100))
        await feed.leaves()
        #expect(await found == .gone)
        await feed.close()
    }

    @MainActor
    @Test func closingEndsTheWatch() async throws {
        let computer = ChatListComputer(lines: 3)
        let feed = try Self.feed(computer)
        await feed.shows(.full)
        await feed.watch(true)
        #expect(await WatchTestSupport.eventually { computer.watches.count == 1 })
        await feed.close()
        #expect(await WatchTestSupport.eventually { computer.watches[0].readerStopped || computer.watches[0].cancelCalled })
        #expect(await feed.find(.message("m1")) == .gone)
    }
}
