import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// The one try of a request that the shared rules for sending asked for.
struct SendingCallsTests {
    /// A computer that does with a request what the test says.
    private struct Computer: ModuleRoutingClient {
        struct Came: Equatable { let method: String, module: String?, params: Data, piece: Data? }

        let came = LockedValue<[Came]>([])
        var computerID: String? { "studio" }
        let answer: @Sendable (_ mayLeave: () -> Bool) async throws -> Data

        private func take(_ method: String, _ module: String?, _ params: [String: any Sendable], _ piece: Data?,
                          _ mayLeave: (@Sendable () -> Bool)?) async throws -> Data {
            let body = try JSONSerialization.data(withJSONObject: params, options: .sortedKeys)
            came.withLock { $0.append(.init(method: method, module: module, params: body, piece: piece)) }
            return try await answer { mayLeave?() ?? true }
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data { try await take(method, nil, params, nil, nil) }
        func call(method: String, params: [String: any Sendable], payload: Data) async throws -> Data { try await take(method, nil, params, payload, nil) }
        func call(method: String, params: [String: any Sendable], module: String) async throws -> Data { try await take(method, module, params, nil, nil) }
        func callTracked(method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
            .init(body: try await take(method, nil, params, nil, dispatchAllowed), effect: nil)
        }
        func callTracked(method: String, params: [String: any Sendable], module: String, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
            .init(body: try await take(method, module, params, nil, dispatchAllowed), effect: nil)
        }
        func uploadCall(method: String, params: [String: any Sendable], payload: Data?, module: String, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
            try await take(method, module, params, payload, dispatchAllowed)
        }
        func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch { throw CancellationError() }
        func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch { throw CancellationError() }
        func isOperationAvailable(_ method: String) async -> Bool { true }
        func isOperationAvailable(_ method: String, module: String) async -> Bool { true }
    }

    private static let body = Data(#"{"ok":true}"#.utf8)

    private func calls(_ computer: Computer?, deadline: Duration = .seconds(30), grace: Duration = .milliseconds(50)) -> SendingCalls {
        SendingCalls(client: { $0 == "studio" ? computer : nil }, deadline: deadline, grace: grace)
    }

    private func request(_ service: String = "occipital", _ operation: String = "session.enqueue_user_message", piece: Data? = nil) -> SendingCalls.Request {
        .init(computer: "studio", service: service, operation: operation, params: Data(#"{"offset":4294967296,"text":"Hello"}"#.utf8), piece: piece)
    }

    @Test func aRequestGoesToItsServiceWithItsParametersAndItsPiece() async {
        let computer = Computer { mayLeave in _ = mayLeave(); return Self.body }
        let params = request().params, piece = Data([1, 2, 3])
        #expect(await calls(computer).run(request()) == .answered(Self.body))
        #expect(await calls(computer).run(request("prefrontal", "rooms.post")) == .answered(Self.body))
        #expect(await calls(computer).run(request("occipital", "upload.chunk", piece: piece)) == .answered(Self.body))
        #expect(await calls(computer).run(request("prefrontal", "attachment.append", piece: piece)) == .answered(Self.body))
        #expect(computer.came.withLock { $0 } == [
            .init(method: "session.enqueue_user_message", module: "occipital", params: params, piece: nil),
            .init(method: "rooms.post", module: nil, params: params, piece: nil),
            .init(method: "upload.chunk", module: "occipital", params: params, piece: piece),
            .init(method: "attachment.append", module: nil, params: params, piece: piece),
        ])
    }

    @Test func nothingElseGoesToAComputer() async {
        let computer = Computer { _ in Self.body }
        #expect(await calls(computer).run(request("occipital", "session.stop")) == .didNotRun(.notOffered))
        #expect(await calls(computer).run(request("prefrontal", "session.enqueue_user_message")) == .didNotRun(.notOffered))
        #expect(await calls(computer).run(request("cingulate", "consent.answer")) == .didNotRun(.notOffered))
        #expect(await calls(nil).run(request()) == .didNotRun(.noConnection))
        #expect(computer.came.withLock { $0 }.isEmpty)
    }

    @Test func whatNeverLeftDidNotRunWhateverTheErrorSays() async {
        let before = Computer { _ in throw FedFailure.disconnected }
        #expect(await calls(before).run(request("occipital", "upload.begin")) == .didNotRun(.noConnection))
        let after = Computer { mayLeave in _ = mayLeave(); throw FedFailure.disconnected }
        #expect(await calls(after).run(request("occipital", "upload.begin")) == .unknown)
        let fenced = Computer { mayLeave in _ = mayLeave(); throw UploadWriteInterruption.fencedLocally }
        #expect(await calls(fenced).run(request("occipital", "upload.chunk")) == .didNotRun(.notReady))
    }

    /// While the phone still looks for a way to the computer, the time of the try runs out. It must not leave after that, because the rules
    /// go on with the message, and the person may have it back in the field.
    @Test func aRequestThatHasNotLeftInTimeNeverLeaves() async {
        let mayGo = AsyncStream<Void>.makeStream(), left = LockedValue<Bool?>(nil)
        let computer = Computer { mayLeave in
            for await _ in mayGo.stream { break }
            left.withLock { $0 = mayLeave() }
            throw UndispatchedCallError(ManagementDispatchVeto())
        }
        #expect(await calls(computer, deadline: .milliseconds(20)).run(request()) == .didNotRun(.noConnection))
        mayGo.continuation.yield()
        await WatchTestSupport.eventually { left.withLock { $0 } != nil }
        #expect(left.withLock { $0 } == false)
    }

    @Test func aRequestThatLeftAndGetsNoAnswerIsInDoubt() async {
        let told = LockedValue(0), never = AsyncStream<Void>.makeStream()
        let computer = Computer { mayLeave in
            _ = mayLeave()
            for await _ in never.stream { break }
            return Self.body
        }
        #expect(await calls(computer, deadline: .milliseconds(20)).run(request(), leaves: { told.withLock { $0 += 1 } }) == .unknown)
        #expect(told.withLock { $0 } == 1)
        never.continuation.yield()
    }

    /// It passed the first look, and the second one stopped it. Then it's sure that nothing left.
    @Test func aRequestThatWasStoppedAtTheLastMomentDidNotRun() async {
        let computer = Computer { mayLeave in
            _ = mayLeave()
            while mayLeave() { try await Task.sleep(for: .milliseconds(2)) }
            throw UndispatchedCallError(ManagementDispatchVeto())
        }
        #expect(await calls(computer, deadline: .milliseconds(20), grace: .seconds(30)).run(request()) == .didNotRun(.notReady))
    }
}
