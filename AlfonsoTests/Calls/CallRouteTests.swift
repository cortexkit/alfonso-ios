import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

private final class CallRouteConnection: ModuleRoutingClient, RealtimeTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var checks: [String] = []
    let offersToken: Bool
    init(offersToken: Bool = true) { self.offersToken = offersToken }
    var checkedMethods: [String] { lock.withLock { checks } }
    func call(method: String, params: [String: any Sendable]) async throws -> Data { throw CancellationError() }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data { throw CancellationError() }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch { throw CancellationError() }
    func isOperationAvailable(_ method: String, module: String) async -> Bool { false }
    func voiceCall(_ method: String, params: [String: any Sendable]) async throws -> Data { throw CancellationError() }
    func voiceCallTracked(_ method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply { throw CancellationError() }
    func voiceSettledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data { throw CancellationError() }
    func voiceAppendPayloadLimit() async throws -> Int { 0 }
    func voiceAppend(params: [String: any Sendable], payload: Data) async throws -> Data { Data() }
    func voiceOperationAvailable(_ method: String) async -> Bool {
        lock.withLock { checks.append(method) }
        return method == RealtimeWire.Method.token && offersToken
    }
}

@Suite @MainActor
struct CallRouteTests {
    @Test(arguments: [SessionRoute.occipital])
    func theCallButtonOfferReachesTheComputerThroughHomesChatReader(route: SessionRoute) async {
        for offersToken in [true, false] {
            let connection = CallRouteConnection(offersToken: offersToken)
            let binding = SessionRouteBinding(computer: 0, harness: "opencode", session: "ses_call", route: route)
            let client = binding.reader(over: connection, allowsStop: true)
            let offered = await CallAvailability.computerOffersToken(from: client)
            #expect(connection.checkedMethods == [RealtimeWire.Method.token])
            #expect(offered == offersToken)
            #expect(CallAvailability.offered(computerOffersToken: offered, realIPhone: true, enabled: true) == offersToken)
        }
    }

    @Test func anUnresolvedChatRouteNeverAsksAComputer() async {
        let connection = CallRouteConnection()
        let binding = SessionRouteBinding(computer: 0, harness: "opencode", session: "ses_call", route: nil)
        let client = binding.reader(over: connection, allowsStop: true)
        #expect(await CallAvailability.computerOffersToken(from: client) == false)
        #expect(connection.checkedMethods.isEmpty)
    }
}

/// CallKit refuses every outgoing call from an app without the `voip`
/// background mode (`CXErrorCodeRequestTransactionError.unentitled`), before
/// the call makes any request. The simulator never offers calls, so only the
/// built app's own Info.plist can show the mode is there.
struct CallKitEntitlementTests {
    @Test func theAppDeclaresTheBackgroundModeCallKitRequires() {
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        #expect(modes.contains("remote-notification"), "the scan read the wrong bundle")
        #expect(modes.contains("voip"))
    }
}
