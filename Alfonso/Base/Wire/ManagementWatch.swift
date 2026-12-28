import Foundation
import SubcFed

/// A connection or operation list can change without replacing the client.
package protocol ManagementCatalogSource: ManagementClient {
    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void>
}

/// A live subscription to one management operation on one computer. While it
/// is open, the computer sends a notice whenever what the operation reads
/// changes, so the read it stands in for needn't be polled. A watch is used
/// once: after it ends, the phone opens a new one.
package protocol ManagementWatch: Sendable {
    /// The watch's notices in arrival order, then one end, after which the
    /// stream finishes. Cancelling the task that iterates it cancels the watch.
    var events: AsyncStream<ManagementWatchEvent> { get }

    /// Stops the watch from the phone's side. The stream still delivers the
    /// notices already received, then an end with reason `unsubscribed`.
    func cancel() async
}

package enum ManagementWatchEvent: Sendable, Equatable {
    /// One notice body. Its keys are spelled like the reply of the read this
    /// watch replaces (see `FedManagementClient.decodeReply`), so one decoder
    /// reads both.
    case notice(Data)
    case ended(ManagementWatchEnd)
}

/// Why a watch ended, or why it could not be opened. A refused open is thrown
/// as this error.
package struct ManagementWatchEnd: Error, Sendable, Equatable {
    /// The transport's reason, kept as text so that a reason a newer computer
    /// adds reads as one this build doesn't know rather than failing.
    package let reason: String
    /// The module's own error code when `reason` is `module_error`, such as
    /// `watch_capacity`.
    package let moduleErrorCode: String?
    /// The module's message for that error, kept only for the console line
    /// that names why a watch ended.
    package let moduleErrorMessage: String?
    package let moduleErrorDetail: FedJSONValue?
    package let routeHint: ManagementRouteHint?
    package let moduleSource: ManagementModuleSource?

    package init(reason: String, moduleErrorCode: String? = nil, moduleErrorMessage: String? = nil,
         moduleErrorDetail: FedJSONValue? = nil,
         routeHint: ManagementRouteHint? = nil, moduleSource: ManagementModuleSource? = nil) {
        self.reason = reason
        self.moduleErrorCode = moduleErrorCode
        self.moduleErrorMessage = moduleErrorMessage
        self.moduleErrorDetail = moduleErrorDetail
        self.routeHint = routeHint
        self.moduleSource = moduleSource
    }

    /// The phone cancelled the watch.
    package static let unsubscribed = "unsubscribed"
    /// The module ended or refused the watch; `moduleErrorCode` says why.
    package static let moduleError = "module_error"
    /// The computer no longer offers this operation to the phone.
    package static let notExposed = "not_exposed"
    /// The computer withdrew the phone's access.
    package static let revoked = "revoked"
    /// There was no session to open the watch on, or it was lost.
    package static let sessionLost = "session_lost"
    /// This client, its session or the computer doesn't offer the watch.
    package static let unsupported = "unsupported"
    /// The session's catalog doesn't list the operation as a watch. The phone
    /// decides this itself, before anything is sent.
    package static let notWatch = "not_watch"
    /// The phone couldn't read a notice, so it closed the watch rather than
    /// apply part of one.
    package static let undecodable = "undecodable"
    /// The phone couldn't build a valid request body.
    package static let invalidRequest = "invalid_request"
}
