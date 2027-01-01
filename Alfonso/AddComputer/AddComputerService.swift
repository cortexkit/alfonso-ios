import Foundation
import SubcFed
import Synchronization

/// What came of one of the account service's calls for adding a computer.
enum AddComputerAnswer<Value: Sendable>: Sendable {
    case done(Value)
    /// The service did nothing.
    case refused(DeviceAddRefusal)
    /// Nothing has left the phone.
    case notSent
    /// The call may have counted. The very same one can be sent again.
    case unknown
}

extension AddComputerAnswer: Equatable where Value: Equatable {}

/// The account service, as adding a computer uses it.
protocol AddComputerCalls: Sendable {
    func send<Value>(_ call: DeviceAddCall<Value>) async -> AddComputerAnswer<Value>
    /// The service's clock, in milliseconds since 1970. Its times are compared with this one, because a phone's clock can be wrong.
    func serviceNow() -> Int64
}

/// Passes each call on until the page is stopped. After that none goes out, also not from a task that was waiting to ask again.
final class AddComputerCallsUntilStopped: AddComputerCalls {
    private let calls: any AddComputerCalls
    private let isStopped = Synchronization.Mutex(false)

    init(_ calls: any AddComputerCalls) { self.calls = calls }

    func stop() { isStopped.withLock { $0 = true } }
    func serviceNow() -> Int64 { calls.serviceNow() }
    func send<Value>(_ call: DeviceAddCall<Value>) async -> AddComputerAnswer<Value> {
        isStopped.withLock { $0 } ? .notSent : await calls.send(call)
    }
}

/// Asks for the account that the page was opened in.
final class AddComputerAccount: AddComputerCalls {
    private let client: AccountClient
    private let scope: AccountRemovalOffers.Scope
    /// How far the service's clock is ahead of the phone's.
    private let ahead = Synchronization.Mutex<Int64>(0)

    init(client: AccountClient, scope: AccountRemovalOffers.Scope) { (self.client, self.scope) = (client, scope) }

    func serviceNow() -> Int64 { Self.phoneNow() + ahead.withLock { $0 } }
    private static func phoneNow() -> Int64 { Int64(Date().timeIntervalSince1970 * 1_000) }

    /// An expired pass is renewed once, as for every other call.
    func send<Value>(_ call: DeviceAddCall<Value>) async -> AddComputerAnswer<Value> {
        do {
            let (data, reply) = try await client.deviceExchangeRenewing(method: call.method, path: call.path, body: call.body, scope: scope)
            if let date = reply.value(forHTTPHeaderField: "Date").flatMap(PhoneClockCheck.time(in:)) {
                ahead.withLock { $0 = Int64(date.timeIntervalSince1970 * 1_000) - Self.phoneNow() }
            }
            guard let answer = try? call.decodeReply(data, statusCode: reply.statusCode) else { return .unknown }
            return switch answer {
            case let .success(value): .done(value)
            case let .refused(refusal): .refused(refusal)
            }
        } catch DeviceApprovalTransportError.notSent {
            return .notSent
        } catch is AppTooOldError {
            return .notSent
        } catch {
            return .unknown
        }
    }
}
