import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// What the rules for sending are told about the paired computers.
@MainActor
struct SendingComputersTests {
    private actor Computer: SendingComputer {
        nonisolated let computerID: String?
        private var session: SendingSession?
        private var listeners: [AsyncStream<Void>.Continuation] = []
        private(set) var asks = 0

        init(_ id: String, _ session: SendingSession? = nil) { (computerID, self.session) = (id, session) }

        func now(_ session: SendingSession?) {
            self.session = session
            for listener in listeners { listener.yield() }
        }

        func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
            #expect(includeSessionReplacements && includeCatalogChanges)
            let (stream, listener) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            listeners.append(listener)
            listener.yield()
            return stream
        }

        func sendingSession() async -> SendingSession? { session }
        func reach() async { asks += 1 }
        func call(method: String, params: [String: any Sendable]) async throws -> Data { throw CancellationError() }
        func call(method: String, params: [String: any Sendable], payload: Data) async throws -> Data { throw CancellationError() }
        func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch { throw CancellationError() }
        func isOperationAvailable(_ method: String) async -> Bool { true }
    }

    private final class Heard { var said: [String] = [] }

    private func follow(_ clients: [any SendingComputer], ended: Set<String> = []) -> (SendingComputers, Heard) {
        let computers = SendingComputers(hasEnded: { ended.contains($0) }), heard = Heard()
        computers.onChange = { id, standing in
            switch standing {
            case let .here(session): heard.said.append("\(id) \(session.serial) \(session.pieceBytes ?? 0)")
            case .away: heard.said.append("\(id) away")
            case .notPaired: heard.said.append("\(id) not paired")
            }
        }
        computers.follow(clients)
        return (computers, heard)
    }

    private func hears(_ said: [String], _ heard: Heard) async -> Bool {
        await WatchTestSupport.eventually { heard.said == said }
    }

    @Test func eachSessionIsToldAndEachChangeOfWhatItCanDo() async {
        let studio = Computer("studio")
        let (computers, heard) = follow([studio])
        #expect(await hears(["studio away"], heard))
        await studio.now(.init(serial: 1))
        #expect(await hears(["studio away", "studio 1 0"], heard))
        // The chat service is back after an update.
        await studio.now(.init(serial: 1, pieceBytes: 100))
        #expect(await hears(["studio away", "studio 1 0", "studio 1 100"], heard))
        // Nothing that sending needs has changed, and then the connection was replaced without a moment between.
        await studio.now(.init(serial: 1, pieceBytes: 100))
        await studio.now(.init(serial: 2, pieceBytes: 100))
        #expect(await hears(["studio away", "studio 1 0", "studio 1 100", "studio 2 100"], heard))
        #expect(computers.standing(of: "studio") == .here(.init(serial: 2, pieceBytes: 100)))
        await studio.now(nil)
        #expect(await WatchTestSupport.eventually { computers.standing(of: "studio") == .away })
    }

    /// A message for a computer that isn't paired any more stops at once, whichever side has ended it.
    @Test func aComputerThatIsNotPairedAnyMoreIsNotJustAway() async {
        let studio = Computer("studio", .init(serial: 1)), laptop = Computer("laptop", .init(serial: 1))
        let (computers, heard) = follow([studio, laptop], ended: ["laptop"])
        #expect(await WatchTestSupport.eventually { Set(heard.said) == ["studio 1 0", "laptop not paired"] })
        #expect(computers.standing(of: "never seen") == .notPaired)
        computers.follow([laptop])
        #expect(computers.standing(of: "studio") == .notPaired)
        #expect(heard.said.last == "studio not paired")
        // A change that its old connection still announces is heard no more.
        await studio.now(.init(serial: 5))
        await WatchTestSupport.settle()
        #expect(heard.said.last == "studio not paired")
    }

    @Test func aConnectionIsOpenedOnlyWhereNoneIs() async {
        let studio = Computer("studio", .init(serial: 1)), laptop = Computer("laptop")
        let (computers, _) = follow([studio, laptop])
        #expect(await WatchTestSupport.eventually { computers.standing(of: "studio") == .here(.init(serial: 1)) })
        for id in ["studio", "laptop", "never seen"] { computers.reach(id) }
        #expect(await WatchTestSupport.eventually { await laptop.asks == 1 })
        #expect(await studio.asks == 0)
    }

    /// The app can end right after the person has removed a computer, before anything that waits for it was told.
    @Test func whatWaitsForAComputerThatWasRemovedEarlierHearsOfIt() async {
        let (computers, heard) = follow([Computer("studio")])
        #expect(await hears(["studio away"], heard))
        computers.reach("laptop")
        #expect(heard.said.last == "laptop not paired")
    }

    @Test func noComputerCountsAsRemovedWhileTheListCannotBeRead() async {
        let (computers, heard) = follow([Computer("studio", .init(serial: 1))])
        #expect(await hears(["studio 1 0"], heard))
        computers.follow([], areAll: false)
        computers.reach("laptop")
        #expect(heard.said == ["studio 1 0", "studio away"] && computers.standing(of: "laptop") == .away)
    }
}
