import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct ManagementReadQueueTests: AsyncPredicateTestWaits {
    private actor Reads {
        private(set) var started: [String] = []
        private var held: [String: CheckedContinuation<Data, Never>] = [:]
        private var closed = false

        func read(_ label: String) async -> Data {
            started.append(label)
            if closed { return Data(label.utf8) }
            return await withCheckedContinuation { held[label] = $0 }
        }

        func release(_ label: String) {
            held.removeValue(forKey: label)?.resume(returning: Data(label.utf8))
        }

        func close() {
            closed = true
            for label in Array(held.keys) { release(label) }
        }
    }

    private struct Fixture {
        let queue = ManagementReadQueue()
        let reads = Reads()

        func request(
            _ label: String, key: String? = nil, module: String = "prefrontal",
            priority: ManagementReadPriority = .background
        ) -> Task<Data, any Error> {
            Task {
                try await queue.run(.init(module: module, method: "board.state", params: Data((key ?? label).utf8)),
                                    priority: priority) {
                    await reads.read(label)
                }
            }
        }
    }

    private func occupyBothSlots(in fixture: Fixture) async throws {
        _ = fixture.request("first")
        try #require(await eventually { await fixture.reads.started.count == 1 })
        _ = fixture.request("second")
        try #require(await eventually { await fixture.reads.started.count == 2 })
    }

    @Test func twoSlotsPerModuleAndWaitersAreAdmittedInOrder() async throws {
        let fixture = Fixture()
        defer { Task { await fixture.reads.close() } }
        try await occupyBothSlots(in: fixture)
        let third = fixture.request("third")
        try #require(await eventually { await fixture.queue.waitingCallerCount == 1 })
        let fourth = fixture.request("fourth")
        try #require(await eventually { await fixture.queue.waitingCallerCount == 2 })
        let other = fixture.request("other", module: "occipital")
        try #require(await eventually { await fixture.reads.started.count == 3 })
        #expect(await fixture.reads.started == ["first", "second", "other"])
        await fixture.reads.release("second")
        try #require(await eventually { await fixture.reads.started.count == 4 })
        #expect(await fixture.reads.started.last == "third")
        await fixture.reads.release("first")
        try #require(await eventually { await fixture.reads.started.count == 5 })
        #expect(await fixture.reads.started.last == "fourth")
        await fixture.reads.close()
        #expect(try await third.value == Data("third".utf8))
        #expect(try await fourth.value == Data("fourth".utf8))
        #expect(try await other.value == Data("other".utf8))
    }

    @Test func cancellingAWaitingReadNeverSendsIt() async throws {
        let fixture = Fixture()
        defer { Task { await fixture.reads.close() } }
        try await occupyBothSlots(in: fixture)
        let cancelled = fixture.request("cancelled")
        try #require(await eventually { await fixture.queue.waitingCallerCount == 1 })
        let following = fixture.request("following")
        try #require(await eventually { await fixture.queue.waitingCallerCount == 2 })
        cancelled.cancel()
        await fixture.reads.release("first")
        await #expect(throws: ManagementReadQueue.CancelledBeforeRead.self) { try await cancelled.value }
        try #require(await eventually { await fixture.reads.started.count == 3 })
        #expect(await fixture.reads.started == ["first", "second", "following"])
        await fixture.reads.close()
        _ = try await following.value
    }

    @Test func identicalWaitingReadsShareAReplyButAlreadySentReadsDoNot() async throws {
        let fixture = Fixture()
        defer { Task { await fixture.reads.close() } }
        try await occupyBothSlots(in: fixture)
        let queued = fixture.request("queued", key: "first")
        try #require(await eventually { await fixture.queue.waitingCallerCount == 1 })
        let joined = fixture.request("joined", key: "first")
        try #require(await eventually { await fixture.queue.waitingCallerCount == 2 })
        await fixture.reads.release("second")
        try #require(await eventually { await fixture.reads.started.count == 3 })
        #expect(await fixture.reads.started.last == "queued")
        await fixture.reads.release("queued")
        #expect(try await queued.value == Data("queued".utf8))
        #expect(try await joined.value == Data("queued".utf8))
    }

    @Test func foregroundPromotesAnIdenticalWaitingRead() async throws {
        let fixture = Fixture()
        defer { Task { await fixture.reads.close() } }
        try await occupyBothSlots(in: fixture)
        let earlier = fixture.request("earlier")
        try #require(await eventually { await fixture.queue.waitingCallerCount == 1 })
        let queued = fixture.request("queued", key: "ask")
        try #require(await eventually { await fixture.queue.waitingCallerCount == 2 })
        let foreground = fixture.request("foreground", key: "ask", priority: .foreground)
        try #require(await eventually { await fixture.reads.started.count == 3 })
        #expect(await fixture.reads.started == ["first", "second", "foreground"])
        #expect(await fixture.queue.waitingCallerCount == 1)
        await fixture.reads.release("foreground")
        #expect(try await foreground.value == Data("foreground".utf8))
        #expect(try await queued.value == Data("foreground".utf8))
        await fixture.reads.close()
        _ = try await earlier.value
        #expect(await fixture.reads.started == ["first", "second", "foreground", "earlier"])
    }
}
