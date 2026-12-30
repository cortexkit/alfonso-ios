import Foundation
import Observation
import os

/// Thrown instead of a reply when CortexKit's account service or push service
/// no longer understands this version of the app.
///
/// It says nothing about the account, the sign-in or the device token, so no
/// caller may read it as a refusal of one of those.
package struct AppTooOldError: LocalizedError, Equatable {
    package var errorDescription: String? { AppTooOld.sentence }

    package init() {}
}

/// Whether a CortexKit service has said that this version of the app is too
/// old for it.
///
/// The App Store makes nobody update, so a retired route answers HTTP 426 for
/// as long as old versions may be around. The contract is in cortexkit-cloud's
/// `docs/account-service.md`, "When an app is too old".
///
/// Held in memory only: an update replaces the process, and a service that
/// takes the route back is believed at the next start.
@MainActor @Observable
package final class AppTooOld {
    package nonisolated static let shared = AppTooOld()
    package nonisolated static let sentence = String(localized: .Shared.appTooOld)

    /// The path without its query: the same route with another cursor is
    /// just as retired. The host belongs to it, because the two services may
    /// name a route alike and retire only one.
    private struct Route: Hashable {
        let method: String
        let host: String
        let path: String

        init(_ request: URLRequest) {
            method = request.httpMethod ?? "GET"
            host = request.url?.host() ?? ""
            path = request.url?.path() ?? ""
        }
    }

    /// Stays true for the rest of this run, whatever other routes answer.
    package private(set) var isTooOld = false
    /// A service may retire one route and keep serving the others, so the
    /// refusal is remembered for each route.
    @ObservationIgnored private var refusedRoutes: Set<Route> = []

    package nonisolated init() {}

    package func refuses(_ request: URLRequest) -> Bool { refusedRoutes.contains(Route(request)) }

    package func noteRefusal(of request: URLRequest) {
        refusedRoutes.insert(Route(request))
        isTooOld = true
    }

    /// The rendezvous service shares no protocol version with this app.
    package func rendezvousRefusedThisVersion() { isTooOld = true }
}

/// Sends every HTTPS request to CortexKit's account service and push service,
/// so that no call can take a 426 for something else or repeat it.
package enum CortexKitServiceCall {
    package static let tooOldStatus = 426
    private static let logger = Logger(subsystem: "io.cortexkit.alfonso", category: "app-too-old")

    /// Records a 426 before returning it to a caller that needs the headers;
    /// otherwise throws `AppTooOldError`. Always throws without sending when
    /// the route already answered with 426 in this run.
    package static func data(
        for request: URLRequest, over session: URLSession,
        delegate: (any URLSessionTaskDelegate)? = nil, appTooOld: AppTooOld = .shared,
        returnVersionRefusal: Bool = false
    ) async throws -> (Data, URLResponse) {
        guard await !appTooOld.refuses(request) else { throw AppTooOldError() }
        var request = request
        // Some routes answer a browser with a page. Without this, a passkey sign-in got that page instead of its reply.
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request, delegate: delegate)
        PhoneClockCheck.shared.note(response)
        // The status alone decides. The body differs between the services and
        // is only worth a line in the log.
        guard (response as? HTTPURLResponse)?.statusCode == tooOldStatus else { return (data, response) }
        await appTooOld.noteRefusal(of: request)
        logger.error("""
            \(request.url?.host() ?? "", privacy: .public) answered 426: \
            \(String(decoding: data.prefix(200), as: UTF8.self), privacy: .private)
            """)
        if returnVersionRefusal { return (data, response) }
        throw AppTooOldError()
    }
}
