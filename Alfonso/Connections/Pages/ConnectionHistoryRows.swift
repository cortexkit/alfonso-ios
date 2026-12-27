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
                     entry.verdict == .held ? entry.verdictTitle : entry.refusalReason]
                        .compactMap { $0 }.joined(separator: " · ")
                }
                let icon = entry.verdictSymbol.map { MenuBox.icon($0, size: 19, color: entry.verdictColor) }
                    ?? .dot(6, color: PaperPalette.inkFaint)
                return layout.row(entry.summaryTitle, lines: [subtitle], creature: creature, icon: icon,
                                  lastLineColor: entry.verdict == .refused ? PaperPalette.brick : PaperPalette.inkSoft,
                                  accessibilityStatus: entry.verdict == .held ? nil : entry.verdictTitle,
                                  divider: index < entries.count - 1, id: "\(prefix)-\(index)") { open(entry) }
            }
            boxes.append(layout.group(rows))
        }
        if history.hasUnreadableRows { boxes.append(layout.note(ConnectionPageCopy.historyPartial).inset(top: 8)) }
        if history.isEmpty { boxes.append(layout.note(ConnectionPageCopy.historyEmpty)) }
        if history.problem != nil {
            let message = full && history.hasReadPage ? "Couldn't load more entries." : ConnectionPageCopy.historyFailed
            boxes.append(layout.note(message).inset(top: 8))
            boxes.append(layout.link("Try again", id: "\(prefix)-retry", perform: retry).inset(top: 8))
        }
        if history.isLoading || (!history.hasReadPage && history.problem == nil) { boxes.append(layout.spinner().inset(top: 8)) }
        return boxes
    }
}

extension ConnectionsWire.AuditEntry {
    var summaryTitle: String {
        guard !targets.isEmpty else { return title }
        let label: String
        if targets.count == 1 { label = targets[0].value ?? "Target unavailable" }
        else if targets.allSatisfy({ $0.kind == .email }) { label = "\(targets.count) addresses" }
        else if targets.allSatisfy({ $0.kind == .webHost }) { label = "\(targets.count) sites" }
        else { label = "\(targets.count) targets" }
        return "\(title) · \(label)"
    }

    func time(relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(timestampMs) / 1000)
        var style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).hour().minute()
        if !calendar.isDate(date, inSameDayAs: now) {
            style = style.day().month(.abbreviated)
            if !calendar.isDate(date, equalTo: now, toGranularity: .year) { style = style.year() }
        }
        return date.formatted(style)
    }

    var verdictTitle: String {
        switch verdict {
        case .allowed: "Allowed"
        case .held: "Waiting for your answer"
        case .refused: "Refused"
        case .unknown: "Unknown"
        }
    }

    var verdictSymbol: String? {
        switch verdict {
        case .allowed: "checkmark"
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

    var outcomeTitle: String {
        switch outcome {
        case .completed where completed: "Completed"
        case .failed: "Failed"
        case .notSent: "Not sent"
        case nil: "No outcome recorded"
        default: "Unknown"
        }
    }

    var refusalReason: String? {
        guard verdict == .refused else { return nil }
        return switch reasonCode {
        case "target_denied": "A rule says no"
        case "policy_blocked": "Blocked by the setting"
        case "consent_denied": "You declined"
        case "consent_expired": "The approval expired"
        case "consent_withdrawn": "The approval was withdrawn"
        default: "Refused"
        }
    }
}
