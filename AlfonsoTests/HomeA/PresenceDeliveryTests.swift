import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct PresenceDeliveryTests {
    @MainActor final class Clock {
        var now: Duration = .zero
        var waiters: [UUID: (Duration, CheckedContinuation<Void, any Error>)] = [:]

        func sleep(_ duration: Duration) async throws {
            let id = UUID()
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try await withCheckedThrowingContinuation { continuation in
                    waiters[id] = (now + duration, continuation)
                }
            } onCancel: {
                Task { @MainActor in
                    self.waiters.removeValue(forKey: id)?.1.resume(throwing: CancellationError())
                }
            }
        }

        func advance(_ duration: Duration) {
            now += duration
            let ready = waiters.filter { $0.value.0 <= now }
            for (id, waiter) in ready {
                waiters[id] = nil
                waiter.1.resume()
            }
        }
    }

    @MainActor final class Client: ManagementClient {
        var available = true
        var fail = false
        var hold = false
        var calls: [(String, [String]?)] = []
        var probes: [String] = []
        var waiting: CheckedContinuation<Void, Never>?

        func isOperationAvailable(_ method: String) async -> Bool {
            probes.append(method)
            return available
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            #expect(method == FedOperation.presenceReport.rawValue)
            calls.append((params["state"] as? String ?? "missing", params["focus"] as? [String]))
            if hold { await withCheckedContinuation { waiting = $0 } }
            if fail { throw ManagementCallError(message: "private agent text", code: "invalid_params") }
            return Data(#"{"device_id":"phone:test","expires_at_ms":1700000001000}"#.utf8)
        }

        func release() { waiting?.resume(); waiting = nil }
    }

    static func settle() async {
        for _ in 0..<30 { await Task.yield() }
    }

    func make(_ clock: Clock, _ clients: [Client], refusal: @escaping (String) -> Void = { _ in }) -> PresenceDelivery {
        PresenceDelivery(computers: {
            clients.enumerated().map { PresenceDelivery.Computer(id: String($0.offset), client: $0.element) }
        }, sleep: { try await clock.sleep($0) }, refusal: refusal, attempt: { computer, report in
            _ = try await computer.client.call(method: FedOperation.presenceReport.rawValue, params: report.params)
        })
    }

    @Test func burstSendsOnlyTheLastStateToEveryComputer() async {
        let clock = Clock(), a = Client(), b = Client()
        let delivery = make(clock, [a, b])
        defer { delivery.cancelPending() }
        for id in ["first", "second", "last"] {
            delivery.update(PhonePresenceReport(state: .active, focus: [id]))
            await Self.settle()
        }
        #expect(a.calls.isEmpty && b.calls.isEmpty)
        clock.advance(.milliseconds(499))
        await Self.settle()
        #expect(a.calls.isEmpty)
        clock.advance(.milliseconds(1))
        await Self.settle()
        #expect(a.calls.count == 1 && b.calls.count == 1)
        #expect(a.calls.first?.1 == ["last"])
        #expect(b.calls.first?.1 == ["last"])
    }

    @Test func oneFlightPerComputerAndNewestPendingValueWins() async {
        let clock = Clock(), slow = Client(), fast = Client()
        slow.hold = true
        let delivery = make(clock, [slow, fast])
        defer { delivery.cancelPending() }
        delivery.update(PhonePresenceReport(state: .active, focus: ["first"]))
        await Self.settle()
        clock.advance(.milliseconds(500))
        await Self.settle()
        #expect(slow.calls.count == 1)
        for id in ["second", "last"] {
            delivery.update(PhonePresenceReport(state: .active, focus: [id]))
            await Self.settle()
            clock.advance(.milliseconds(500))
            await Self.settle()
        }
        #expect(slow.calls.count == 1)
        #expect(fast.calls.count == 3)
        slow.hold = false
        slow.release()
        await Self.settle()
        #expect(slow.calls.count == 2)
        #expect(slow.calls.last?.1 == ["last"])
    }

    @Test func refreshAtNinetySecondsAndBackgroundStopsIt() async {
        let clock = Clock(), client = Client()
        let delivery = make(clock, [client])
        defer { delivery.cancelPending() }
        delivery.update(PhonePresenceReport(state: .active, focus: ["reading"]))
        await Self.settle()
        clock.advance(.milliseconds(500))
        await Self.settle()
        #expect(client.calls.count == 1)
        clock.advance(.milliseconds(89_499))
        await Self.settle()
        #expect(client.calls.count == 1)
        clock.advance(.milliseconds(1))
        await Self.settle()
        #expect(client.calls.count == 2)
        delivery.update(PhonePresenceReport(state: .background, focus: nil))
        await Self.settle()
        #expect(client.calls.count == 3)
        #expect(client.calls.last?.0 == "background")
        #expect(client.calls.last?.1 == nil)
        clock.advance(.seconds(180))
        await Self.settle()
        #expect(client.calls.count == 3)
    }

    @Test func missingOperationIsSilentlySkipped() async {
        let clock = Clock(), client = Client()
        client.available = false
        let delivery = make(clock, [client])
        defer { delivery.cancelPending() }
        delivery.update(PhonePresenceReport(state: .active, focus: nil))
        await Self.settle()
        clock.advance(.milliseconds(500))
        await Self.settle()
        #expect(client.probes == [FedOperation.presenceReport.rawValue])
        #expect(client.calls.isEmpty)
    }

    @Test func failureIsConsumedUntilANewChangeOrRefresh() async {
        let clock = Clock(), client = Client()
        client.fail = true
        var codes: [String] = []
        let delivery = make(clock, [client], refusal: { codes.append($0) })
        defer { delivery.cancelPending() }
        delivery.update(PhonePresenceReport(state: .active, focus: nil))
        await Self.settle()
        clock.advance(.milliseconds(500))
        await Self.settle()
        #expect(client.calls.count == 1)
        #expect(codes == ["invalid_params"])
        clock.advance(.seconds(10))
        await Self.settle()
        #expect(client.calls.count == 1)
        delivery.update(PhonePresenceReport(state: .active, focus: nil))
        await Self.settle()
        #expect(client.calls.count == 1)
        delivery.update(PhonePresenceReport(state: .locked, focus: nil))
        await Self.settle()
        #expect(client.calls.count == 2)
        #expect(client.calls.last?.0 == "locked")
    }
}
