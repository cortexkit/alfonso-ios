import Foundation
import Testing
import SubcChatAskSupport
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The fleet model's reads of what waits on the reader, against the scripted
/// fixture client: a failed read keeps the last pending asks, and an answer
/// given through the shared engine is read back at once.
// @MainActor: the view model is main-actor-isolated and the models are not
// Sendable, so assertions on its state must run on the same actor.
@Suite @MainActor struct ProjectsSurfaceTests {
    /// A failed ask read keeps the asks already shown: an empty list would
    /// claim nothing waits on the reader, from a failure to reach the computer.
    @Test func failedAskRefreshRetainsTheLastPendingAskSnapshot() async throws {
        let client = SelectiveFailureProjectsClient()
        let model = ProjectsViewModel(client: client)
        await model.refresh()

        let before = model.pendingAsks.map(\.requestID)
        #expect(before == ["ask_a1", "ask_a2", "ask_b1", "ask_unknown"])

        await client.setFailing("ask.list_pending_for_user")
        await model.refresh()

        #expect(model.pendingAsks.map(\.requestID) == before)
    }

    /// An answer given through the shared engine makes the model read again,
    /// so the answered ask leaves the pending list without waiting for a poll.
    @Test func answeringThroughTheSharedEngineUpdatesThePendingAsks() async throws {
        let model = ProjectsViewModel(client: ProjectsFixtureClient())
        await model.refresh()
        #expect(model.pendingAsks.filter(\.isPending).map(\.requestID)
            == ["ask_a1", "ask_a2", "ask_b1", "ask_unknown"])

        let updated = await model.askEngine.submitConfirmedAnswer("Go ahead", requestID: "ask_a1")
        #expect(updated?.answer == "Go ahead")
        #expect(updated?.state == "answered")

        #expect(model.pendingAsks.filter(\.isPending).map(\.requestID)
            == ["ask_a2", "ask_b1", "ask_unknown"])
    }

    /// An answer the computer recorded takes the ask off the pending list at
    /// once, before the reads that follow the answer come back.
    @Test func anAnsweredAskLeavesThePendingAsksBeforeTheListIsReadAgain() async throws {
        let client = HeldReadsProjectsClient()
        let model = ProjectsViewModel(client: client)
        await model.refresh()
        #expect(model.pendingAsks.map(\.requestID).contains("ask_a1"))

        await client.holdNextDetailRead()
        let answering = Task { _ = await model.askEngine.submitConfirmedAnswer("Go ahead", requestID: "ask_a1") }
        await client.waitUntilDetailReadHeld()
        #expect(!model.pendingAsks.map(\.requestID).contains("ask_a1"),
                "the answered ask stayed until the list was read again")
        await client.releaseDetailRead()
        await answering.value
    }

    /// A settle recorded for an ask the phone didn't hold, such as one a
    /// notification said was settled elsewhere, can't say which copy was
    /// settled. A later list read still lists the ask: it may be a newer round
    /// that waits on the reader.
    @Test func aSettleWithoutACopyDoesntHideTheAskFromTheList() async throws {
        let model = ProjectsViewModel(client: ProjectsFixtureClient())
        model.askEngine.applyLiveResolution(requestID: "ask_a1", record: nil)
        await model.refresh()
        #expect(model.pendingAsks.map(\.requestID).contains("ask_a1"),
                "a settle without a copy hid the ask from the list")
    }

    /// The computer can reply to a list read before the reader's answer
    /// reaches it, and that reply still lists the ask. When the reply arrives
    /// after the answer was recorded, it doesn't bring the ask back.
    @Test func aListReadAnsweredBeforeTheAnswerDoesntBringTheAskBack() async throws {
        let client = HeldReadsProjectsClient()
        let model = ProjectsViewModel(client: client)
        await model.refresh()

        await client.holdNextListRead()
        async let polled: Void = model.refresh()
        await client.waitUntilListReadHeld()
        await client.holdNextDetailRead()
        let answering = Task { _ = await model.askEngine.submitConfirmedAnswer("Go ahead", requestID: "ask_a1") }
        await client.waitUntilDetailReadHeld()

        await client.releaseListRead()
        await polled
        #expect(!model.pendingAsks.map(\.requestID).contains("ask_a1"),
                "a list read answered before the answer brought the ask back")
        await client.releaseDetailRead()
        await answering.value
    }
}

/// ProjectsFixtureClient's replies, with one ask detail read or one list read
/// held until the test lets it go. A held list read takes its reply when it
/// is called, as a computer answering it then would, and returns it only when
/// released.
private actor HeldReadsProjectsClient: ManagementClient {
    private let base = ProjectsFixtureClient()
    private var detail = HeldRead()
    private var list = HeldRead()

    private struct HeldRead {
        var armed = false
        var held = false
        var release: CheckedContinuation<Void, Never>?
        var heldWaiter: CheckedContinuation<Void, Never>?
    }

    func holdNextDetailRead() { detail.armed = true }
    func holdNextListRead() { list.armed = true }

    func waitUntilDetailReadHeld() async {
        if detail.held { return }
        await withCheckedContinuation { detail.heldWaiter = $0 }
    }

    func waitUntilListReadHeld() async {
        if list.held { return }
        await withCheckedContinuation { list.heldWaiter = $0 }
    }

    func releaseDetailRead() {
        detail.release?.resume()
        detail.release = nil
    }

    func releaseListRead() {
        list.release?.resume()
        list.release = nil
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.askGet.rawValue where detail.armed:
            detail.armed = false
            detail.held = true
            detail.heldWaiter?.resume()
            detail.heldWaiter = nil
            await withCheckedContinuation { detail.release = $0 }
            return try await base.call(method: method, params: params)
        case FedOperation.askListPendingForUser.rawValue where list.armed:
            list.armed = false
            let reply = try await base.call(method: method, params: params)
            list.held = true
            list.heldWaiter?.resume()
            list.heldWaiter = nil
            await withCheckedContinuation { list.release = $0 }
            return reply
        default:
            return try await base.call(method: method, params: params)
        }
    }
}

/// ProjectsFixtureClient provides the healthy responses; this wrapper can make
/// one read fail without changing the responses the others receive.
private actor SelectiveFailureProjectsClient: ManagementClient {
    private let base = ProjectsFixtureClient()
    private var failingMethod: String?

    func setFailing(_ method: String?) {
        failingMethod = method
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == failingMethod {
            throw ManagementCallError(message: "\(method): scripted failure")
        }
        return try await base.call(method: method, params: params)
    }
}

/// SwiftUI resolves `navigationDestination` BY TYPE, so two screens in one stack
/// that both register the same type collide silently: the outer registration
/// wins and receives values the inner one meant to handle. The symptom is not a
/// crash but a wrong destination: an id arriving at a lookup meant for another
/// kind of thing renders "no longer listed" for something that exists.
///
/// These assert the property that prevents it: every route type in the app is
/// DISTINCT, so two destinations can no longer be confused.
@MainActor
struct NavigationRouteTests {
    /// Every route is a different type. Written as a type-identity check because
    /// that is exactly what SwiftUI dispatches on — comparing values would pass
    /// even if two routes shared a type.
    ///
    /// This asserts the routes are distinct, not that the views use them; no
    /// unit test can see a `navigationDestination` registration. What it does
    /// buy is that there is a ready route type for every destination in the app,
    /// so reaching for a bare String is never the path of least resistance.
    @Test func everyRouteIsADistinctType() {
        let routes: [Any.Type] = [
            AskRoute.self,
            ElicitationRoute.self,
            RoomRoute.self,
            ComputerRoute.self,
            AddComputerRoute.self,
        ]
        let identifiers = Set(routes.map { ObjectIdentifier($0) })
        #expect(identifiers.count == routes.count, "each destination needs its own type")
    }

    /// None of the routes is a bare String. String is the type a push reaches
    /// for when it carries only an id, and it is the one type several
    /// destinations are likely to claim at once — at which point SwiftUI sends
    /// the value to whichever registration is outermost, not the intended one.
    @Test func noRouteIsABareString() {
        #expect(ObjectIdentifier(AskRoute.self) != ObjectIdentifier(String.self))
        #expect(ObjectIdentifier(ElicitationRoute.self) != ObjectIdentifier(String.self))
        #expect(ObjectIdentifier(RoomRoute.self) != ObjectIdentifier(String.self))
        #expect(ObjectIdentifier(ComputerRoute.self) != ObjectIdentifier(String.self))
        #expect(ObjectIdentifier(AddComputerRoute.self) != ObjectIdentifier(String.self))
    }
}
