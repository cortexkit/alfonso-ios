import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Taking back a message that was refused, on every device.
@MainActor
struct ChatTakeBackTests {
    private func asked(_ computer: ChatListComputer) -> [String] {
        computer.calls.filter { $0.method == FedOperation.sessionChatTakeBack.rawValue }.compactMap { $0.members["ids"] }
    }

    @Test func aMessageGoesAtOnceAndStaysAway() async throws {
        let computer = ChatListComputer([])
        computer.answer(.sessionChatTakeBack, #"{"gone":["a"]}"#)
        let takeBack = ChatTakeBack(client: computer, session: "s", harness: "broca")
        var changes = 0
        takeBack.onChange = { changes += 1 }
        takeBack.take(["a"])
        #expect(takeBack.names == ["a"] && changes == 1)
        #expect(await ChatScreenSupport.eventually { asked(computer).count == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(takeBack.names == ["a"] && changes == 1)
        let call = try #require(computer.calls.last)
        #expect(call.members["session"] == "s" && call.members["harness"] == "broca")
    }

    /// One that the runner still holds, and one that the computer refused to
    /// take back, stand there again.
    @Test(arguments: [#"{"gone":["b"]}"#, nil] as [String?])
    func whatDidNotGoComesBack(_ reply: String?) async throws {
        let computer = ChatListComputer([])
        computer.answer(.sessionChatTakeBack) { _ in
            guard let reply else { throw ManagementCallError(message: "no", code: "unsupported") }
            return Data(reply.utf8)
        }
        let takeBack = ChatTakeBack(client: computer, session: "s", harness: "broca")
        takeBack.take(["a", "b"])
        let left: Set<String> = reply == nil ? [] : ["b"]
        #expect(await ChatScreenSupport.eventually { takeBack.names == left })
        #expect(asked(computer).count == 1, "a refusal isn't asked again")
    }

    /// The computer may have done it although its answer was lost.
    /// The computer takes a hundred names in one question.
    @Test func manyMessagesAreTakenBackInTurns() async throws {
        let computer = ChatListComputer()
        computer.answer(.sessionChatTakeBack) { params in
            let names = params["ids"] as? [String] ?? []
            guard names.count <= 100 else { throw ManagementCallError(message: "too many", code: "invalid_params") }
            return try JSONEncoder().encode(["gone": names])
        }
        let names = Set((1...230).map { "m\($0)" })
        let takeBack = ChatTakeBack(client: computer, session: "s", harness: "broca")
        takeBack.take(names)
        try #require(await ChatScreenSupport.eventually { computer.calls.count == 3 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(takeBack.names == names)
    }

    @Test func aLostAnswerIsAskedForAgain() async throws {
        let computer = ChatListComputer([])
        let lost = Lost()
        computer.answer(.sessionChatTakeBack) { _ in
            if lost.next() { throw URLError(.networkConnectionLost) }
            return Data(#"{"gone":["a"]}"#.utf8)
        }
        let takeBack = ChatTakeBack(client: computer, session: "s", harness: "broca")
        takeBack.take(["a"])
        #expect(await ChatScreenSupport.eventually { asked(computer).count == 2 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(takeBack.names == ["a"])
    }

    /// What a newer message replaced is asked for once with each opening of
    /// the chat, not with each of its changes.
    @Test func aReplacedMessageIsAskedForOnceAnOpening() async throws {
        let computer = ChatListComputer([])
        computer.answer(.sessionChatTakeBack) { _ in throw ManagementCallError(message: "no", code: "unsupported") }
        let takeBack = ChatTakeBack(client: computer, session: "s", harness: "broca")
        takeBack.takeReplaced(["a"])
        #expect(await ChatScreenSupport.eventually { takeBack.names.isEmpty && asked(computer).count == 1 })
        takeBack.takeReplaced(["a"])
        try await Task.sleep(for: .milliseconds(50))
        #expect(asked(computer).count == 1)
        takeBack.listOpened()
        takeBack.takeReplaced(["a"])
        #expect(await ChatScreenSupport.eventually { asked(computer).count == 2 })
    }

    private final class Lost: @unchecked Sendable {
        private let lock = NSLock()
        private var isLost = false
        /// True the first time.
        func next() -> Bool { lock.withLock { defer { isLost = true }; return !isLost } }
    }
}
