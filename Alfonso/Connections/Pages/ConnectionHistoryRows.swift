import UIKit

@MainActor
struct ConnectionHistoryRows {
    let layout: ConnectionPageLayout
    let model: ConnectionsModel
    var creature: (String) -> UIImage? = { AgentCreatureDirectory.creature(of: $0) }

    func recent(_ history: ConnectionHistory, open: @escaping (ConnectionWire.AuditEntry) -> Void,
                retry: @escaping () -> Void) -> [MenuBox] {
        list(history, entries: Array(history.entries.prefix(5)), prefix: "connection-recent", full: false,
             open: open, retry: retry)
    }

    func list(_ history: ConnectionHistory, entries: [ConnectionWire.AuditEntry], prefix: String, full: Bool,
              open: @escaping (ConnectionWire.AuditEntry) -> Void, retry: @escaping () -> Void) -> [MenuBox] {
        var boxes: [MenuBox] = []
        if !entries.isEmpty {
            let rows = entries.enumerated().map { index, entry in
                let holder: String? = if case .agent(let id) = entry.holder { id } else { nil }
                let subtitle = AgentNameLine.write { names in
                    [names.mark(model.holderName(entry.holder), as: holder), entry.time(),
                     entry.verdict == .held ? entry.verdictTitle : entry.refusalReason ?? entry.openEnd]
                        .compactMap { $0 }.joined(separator: " · ")
                }
                let icon = entry.verdictSymbol.map { MenuBox.icon($0, size: 19, color: entry.openEnd == nil ? entry.verdictColor : PaperPalette.inkFaint) }
                    ?? .dot(6, color: PaperPalette.inkFaint)
                return layout.row(entry.summaryTitle, lines: [subtitle], creature: creature, icon: icon,
                                  lastLineColor: entry.verdict == .refused ? PaperPalette.brick : PaperPalette.inkSoft,
                                  accessibilityStatus: entry.verdict == .held || entry.openEnd != nil ? nil : entry.verdictTitle,
                                  divider: index < entries.count - 1, id: "\(prefix)-\(index)") { open(entry) }
            }
            boxes.append(layout.group(rows))
        }
        if history.hasUnreadableRows { boxes.append(layout.note(ConnectionPageCopy.historyPartial).inset(top: 8)) }
        if history.isEmpty { boxes.append(layout.note(ConnectionPageCopy.historyEmpty)) }
        if history.problem != nil {
            let message = full && history.hasReadPage ? String(localized: .Connections.connMoreFailed) : ConnectionPageCopy.historyFailed
            boxes.append(layout.note(message).inset(top: 8))
            boxes.append(layout.link(String(localized: .Connections.tryAgain), id: "\(prefix)-retry", perform: retry).inset(top: 8))
        }
        if history.isLoading || (!history.hasReadPage && history.problem == nil) { boxes.append(layout.spinner().inset(top: 8)) }
        return boxes
    }
}

extension ConnectionsWire.AuditEntry {
    var summaryTitle: String {
        guard !targets.isEmpty else { return title }
        let label: String
        if targets.count == 1 { label = targets[0].value ?? String(localized: .Connections.connTargetUnavailable) }
        else if targets.allSatisfy({ $0.kind == .email }) { label = String(localized: .Connections.connReachedAddresses(count: targets.count)) }
        else if targets.allSatisfy({ $0.kind == .webHost }) { label = String(localized: .Connections.connReachedSites(count: targets.count)) }
        else { label = String(localized: .Connections.connReachedSeveral(count: targets.count)) }
        return "\(title) · \(label)"
    }

    func time(relativeTo now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(timestampMs) / 1000)
        let values = SentenceValues(now: now, locale: locale, calendar: calendar)
        return calendar.isDate(date, inSameDayAs: now) ? values.time(date) : values.dayAndTime(date)
    }

    var verdictTitle: String {
        switch verdict {
        case .allowed: String(localized: .Connections.connVerdictAllowed)
        case .held: String(localized: .Connections.connVerdictWaits)
        case .refused: String(localized: .Connections.connVerdictRefused)
        case .unknown: String(localized: .Connections.connUnknown)
        }
    }

    /// Allowed only means that the call was let through. A tick would say that it worked, too.
    var verdictSymbol: String? {
        switch verdict {
        case .allowed: completed ? "checkmark" : "circle"
        case .held: "hourglass"
        case .refused: "xmark"
        case .unknown: nil
        }
    }

    var verdictColor: UIColor {
        switch verdict {
        case .allowed: PaperPalette.moss
        case .held: PaperPalette.warning
        case .refused: PaperPalette.brick
        case .unknown: PaperPalette.inkSoft
        }
    }

    /// What the row says of a call that was let through and hasn't surely worked. Nil for all others.
    var openEnd: String? {
        guard verdict == .allowed, !completed else { return nil }
        return switch outcome {
        case .failed: String(localized: .Connections.connAllowedServiceError)
        case .notSent: String(localized: .Connections.connAllowedNotSent)
        default: verdictTitle
        }
    }

    var outcomeTitle: String {
        switch outcome {
        case .completed where completed: String(localized: .Connections.connEndingCompleted)
        case .failed: String(localized: .Connections.connEndingFailed)
        case .notSent: String(localized: .Connections.connEndingNotSent)
        case nil: String(localized: .Connections.connEndingNotRecorded)
        default: String(localized: .Connections.connUnknown)
        }
    }

    var refusalReason: String? {
        guard verdict == .refused else { return nil }
        return switch reasonCode {
        case "target_denied": String(localized: .Connections.connBecauseRule)
        case "policy_blocked": String(localized: .Connections.connBecauseSetting)
        case "consent_denied": String(localized: .Connections.connBecausePerson)
        // `approval_` stands in the row of a call that waited for an answer until its request ended.
        case "approval_expired", "consent_expired": String(localized: .Connections.connBecauseExpired)
        case "approval_withdrawn", "consent_withdrawn", "consent_outdated": String(localized: .Connections.connBecauseWithdrawn)
        default: String(localized: .Connections.connVerdictRefused)
        }
    }
}
