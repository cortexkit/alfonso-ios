import Foundation
import SignedKit
import Synchronization
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The rules for one list of several computers have their own tests (in the crate `phone-merge` of github.com/cortexkit/alfonso-rules). These are about what the app does
/// around them: how it hands in what a computer has served, whom it tells, and what it keeps over the end of the app.
@MainActor
struct JoinedListsTests {
    private func computers(_ ids: String...) -> [any ManagementClient] { ids.map { NamedComputer(computerID: $0) } }

    private func place(_ status: OneList.PlaceStatus, epoch: Int64, isSure: Bool = true) -> OneList.Said.Part {
        .places([.init(fonso: "ada", status: status, known: true, stale: !isSure, epoch: epoch, holderBox: nil, holderName: nil)])
    }

    /// Entorhinal's recorded replies: one that names an agent here and one elsewhere, and one with an agent in the archive.
    @Test func recordedPlacesReachTheRules() throws {
        for (file, count) in [("where-many-hub-mixed.json", 2), ("where-many-archived.json", 3)] {
            let served = try EntorhinalSamples.locations(file)
            #expect(served.count == count)
            let joined = JoinedLists(clients: computers("studio"))
            joined.hears([(0, .names(logPosition: 1, fonsos: served.map(\.agentId))), (0, .places(served.map(OneList.Place.init)))])
            for location in served {
                let at = joined.fonso(location.agentId)?.at
                switch location.status {
                case AgentLocation.heldHere: #expect(at == .on("studio"))
                case AgentLocation.archived: #expect(at == .archived)
                default:
                    // This computer's own id isn't known, so the other one could be it.
                    #expect(at == .elsewhere(name: location.holderName, notPaired: false))
                }
            }
        }
    }

    @Test func onlyAChangeIsTold() {
        let joined = JoinedLists(clients: computers("studio", "vm"))
        var told: [[String]] = []
        joined.observe { told.append($0.changed) }
        let ada = OneList.Said.Part.names(logPosition: 1, fonsos: ["ada"])
        joined.hears([(0, ada), (1, ada)])
        #expect(told.count == 1 && told[0].contains("fonsos"), "what is handed in together is told once")
        joined.hears([(0, ada)])
        joined.hears([])
        #expect(told.count == 1)
        joined.hears([(1, place(.heldHere, epoch: 1))])
        #expect(told.count == 2)
        #expect(joined.fonso("ada")?.at == .on("vm"))
    }

    /// A computer that has just started isn't sure of its own Fonsos. It's believed when it was known to have them, also when the app has been
    /// closed since, and only then.
    @Test(arguments: [true, false]) func anUnsureComputerIsBelievedAfterAStart(isKept: Bool) {
        let file = FileManager.default.temporaryDirectory.appending(path: "joined-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let names = OneList.Said.Part.names(logPosition: 1, fonsos: ["ada"])
        let before = JoinedLists(clients: computers("studio", "vm"), disk: .init(file: file))
        before.hears([(0, names), (0, place(.heldHere, epoch: 3)), (1, place(.heldElsewhere, epoch: 3))])
        #expect(before.fonso("ada")?.at == .on("studio"))
        if !isKept { JoinedListsMemory(file: file).clear() }

        let after = JoinedLists(clients: computers("studio", "vm"), disk: .init(file: file))
        after.hears([(0, names), (0, place(.heldHere, epoch: 3, isSure: false))])
        #expect(after.fonso("ada")?.at == (isKept ? .on("studio") : .unknown))
    }

    // MARK: The row of Fonsos

    private func fleet(_ ids: String..., asking: String? = nil) -> [(computer: Int, part: OneList.Said.Part)] {
        [(0, .names(logPosition: 1, fonsos: ids)),
         (0, .running(ids.map { .init(fonso: $0, running: true, board: nil, questions: $0 == asking ? 1 : 0, active: nil) }))]
    }

    /// The order and the one in the middle are there again after a start, before any computer has answered.
    @Test func theRowIsKeptOverAStart() {
        let file = FileManager.default.temporaryDirectory.appending(path: "joined-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let before = JoinedLists(clients: computers("studio"), disk: .init(file: file))
        before.hears(fleet("ada", "ben", "kim"))
        before.sortRow(.rows, shown: nil)
        before.sortRow(.chosen(fonso: "kim"), shown: nil)
        #expect(Set(before.order) == ["ada", "ben", "kim"] && before.chosen == "kim")

        let after = JoinedLists(clients: computers("studio"), disk: .init(file: file))
        #expect(after.order == before.order && after.chosen == "kim")
        after.hears(fleet("ada", "ben", "kim"))
        after.sortRow(.rows, shown: nil)
        #expect(after.order == before.order && after.chosen == "kim")
    }

    /// A row sorted by a computer's Fonsos alone would leave out who waits for the person.
    @Test func theRowIsSortedOnceQuestionsAndApprovalsWereReadToo() {
        let now = Synchronization.Mutex<Int64>(0)
        let joined = JoinedLists(clients: computers("studio"), steady: { now.withLock { $0 } })
        var events: [OneList.DockEvent] = []
        joined.onRowEvent = { events.append($0); joined.sortRow($0, shown: nil) }
        joined.hears(fleet("ada", "ben", "kim", "zoe"))
        joined.sortRow(.rows, shown: nil)
        joined.sortRow(.chosen(fonso: "ada"), shown: nil)
        joined.returnsToFront()

        joined.wasRead(.questions, of: 0)
        #expect(events == [.front(away: 0)], "a computer has answered once its Fonsos are there")
        joined.wasRead(.fonsos, of: 0)
        #expect(events.last == .answered(all: false))
        joined.hears(fleet("ada", "ben", "kim", "zoe", asking: "zoe"))
        joined.wasRead(.approvals, of: 0)
        #expect(events.last == .answered(all: true))
        let middle = joined.order.firstIndex(of: "ada")
        #expect(middle.map { joined.order[$0 + 1] } == "zoe", "\(joined.order)")

        // That was it, until the person has been away.
        let count = events.count
        joined.wasRead(.fonsos, of: 0)
        #expect(events.count == count)
        joined.leavesFront()
        now.withLock { $0 += 400_000 }
        joined.returnsToFront()
        #expect(events.last == .front(away: 400_000))
    }

    /// Tests and previews have computers without an id. They stay apart.
    @Test func computersWithoutAnIDAreDifferentOnes() {
        let joined = JoinedLists(clients: [NamedComputer(computerID: nil), NamedComputer(computerID: nil), NamedComputer(computerID: "")])
        #expect(Set(joined.computers).count == 3)
        #expect(joined.computers.indices.allSatisfy { joined.index(of: joined.computers[$0]) == $0 })
    }

    private struct NamedComputer: ManagementClient {
        let computerID: String?
        func call(method: String, params: [String: any Sendable]) async throws -> Data { throw ManagementCallError(message: "unused") }
    }
}
