import UIKit

/// What a plugin's sign-in doesn't allow, and whether Fonsos may ask for more.
@MainActor
struct ConnectionAccessRows {
    let layout: ConnectionPageLayout

    /// What the plugin needs at its service and its sign-in doesn't allow.
    /// Only the computer can start the sign-in that adds it.
    func missing(_ connection: ConnectionWire.Connection, computer: String?) -> [MenuBox] {
        guard connection.missingPermissionLine != nil, let missing = connection.missingAccess else { return [] }
        var boxes: [MenuBox] = []
        if !missing.isEmpty {
            boxes.append(layout.body(String(localized: .Connections.connSignInLacks(connection: connection.name))).inset(top: 8))
            boxes += missing.map { words in
                let mark = layout.body("•", width: 16)
                return .line([mark, layout.body(words, width: layout.width - mark.size.width - 6)], gap: 6, centered: false)
                    .combined(words).inset(top: 4)
            }
        }
        if let computer {
            boxes.append(layout.body(String(localized: .Connections.connAddPermission(computer: computer, permissions: max(1, missing.count))),
                                     color: PaperPalette.inkSoft).inset(top: 8))
        }
        return boxes
    }

    /// The switch, with the open question below it.
    func asking(isOn: Bool, request: ConnectionWire.AccessRequest?, toggle: UISwitch, feedback: ConnectionPageCopy.Feedback?,
                openCard: @escaping (String) -> Void, refresh: @escaping () -> Void) -> [MenuBox] {
        let control = MenuBox(size: toggle.intrinsicContentSize) { toggle }
        let row = layout.pair(trailing: control) { width in
            let title = layout.body(ConnectionPageCopy.asksForAccess, width: width, weight: .semibold)
            // The switch itself has this name for VoiceOver.
            let silent = MenuBox(size: title.size) {
                let view = title.make()
                view.accessibilityElementsHidden = true
                return view
            }
            return .column([silent] + (isOn ? [] : [layout.note(ConnectionPageCopy.asksForNoAccess, width: width)]), gap: 3)
        }
        var rows = [layout.padded(row, divider: request != nil)]
        if let request {
            let words = ConnectionPageCopy.waitingAccess(request)
            let open = layout.body(ConnectionPageCopy.openCard, width: layout.stacked ? layout.inside : layout.inside / 2,
                                   color: PaperPalette.info, weight: .semibold)
            let content = layout.pair(trailing: open) { layout.body(words, width: $0) }
            rows.append(layout.identify(layout.padded(content).action(ConnectionPageCopy.openCard, value: words) { openCard(request.cardID) },
                                        "connection-access-card"))
        }
        var boxes = [layout.group(rows).inset(top: 16)]
        if let feedback { boxes += layout.feedback(feedback, id: "connection-access", refresh: refresh).map { $0.inset(top: 8) } }
        return boxes
    }
}

extension ConnectionPageCopy {
    static let asksForAccess = String(localized: .Connections.connAsksForAccess)
    static let asksForNoAccess = String(localized: .Connections.connAsksForNoAccess)
    static let openCard = String(localized: .Connections.openCard)

    /// The names come from the service, so what can't be seen in them shows as its code.
    static func waitingAccess(_ request: ConnectionWire.AccessRequest) -> String {
        guard !request.scopes.isEmpty else { return String(localized: .Connections.connAccessWaits) }
        return String(localized: .Connections.connAccessWaitsFor(
            scopes: request.scopes.map(VisibleCodes.display).joined(separator: ", ")))
    }
}

extension ConnectionsWire.Connection {
    /// Says that the sign-in works but lacks what the plugin needs. A sign-in
    /// can only be given more at Google and Slack, so other connections have
    /// no such line.
    var missingPermissionLine: String? {
        guard state == .active, missingAccess != nil, case .id(let id) = credential else { return nil }
        for (provider, name) in [("google-workspace", "Google"), ("slack", "Slack")]
        where id == "oauth:\(provider)" || id.hasPrefix("oauth:\(provider):") {
            return String(localized: .Connections.connNeedsPermissionAt(provider: name))
        }
        return nil
    }
}
