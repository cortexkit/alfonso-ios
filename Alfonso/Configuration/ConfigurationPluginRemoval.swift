import Foundation

/// A plugin Turn off that was sent and isn't settled yet.
///
/// It lives outside the draft, `pluginErrors` and the page-wide read-back, so only that plugin's switch waits,
/// the person can leave the page, and no later Save or Discard sends it again or forgets it. Only reads
/// settle it: a fresh plugin list, the transport's record of the effect, and Approvals' own row.
struct ConfigurationPluginRemoval: Equatable {
    enum Phase: Equatable {
        /// The revoke is on its way.
        case sending
        /// Approvals answered that the grants are gone; a fresh plugin list has to show it.
        case confirming(PermissionRevokeOutcome)
        /// Approvals saved the revoke and Service Connections hasn't applied it yet.
        case pending
        /// The answer was lost, unreadable or unsure.
        case unconfirmed
    }

    /// Which send this is. The ID stays the same across re-grants, so a late read-back is matched to its
    /// own send by this number, never by the ID alone.
    let request: Int
    /// The `permission_id` that was sent, compared by its bytes.
    let permissionID: String
    /// The last plugin-read ticket taken before sending. Only a list read after it can settle this.
    let sentAfterRead: Int
    var phase: Phase = .sending
    var pendingMessage: String?
    /// The transport's id for the send, to read a lost answer back by.
    var effect: String?
    /// Whether the computer finished with the request: it answered, or the transport's record of the effect
    /// is final. Until then a plugin list still showing the grant may only mean the revoke hasn't run yet.
    var answered = false

    /// What the plugin's row says meanwhile, in the Permissions page's words.
    var line: String? {
        switch phase {
        case .sending: nil
        case .confirming(let outcome): PermissionsViewModel.notice(for: outcome)
        case .pending: PermissionsViewModel.notice(for: .pending(message: pendingMessage), module: ConfigurationWire.pluginModule)
        case .unconfirmed: PermissionsViewModel.unconfirmedRevokeNotice
        }
    }
}
