import UIKit

/// The tools of a server the person added that wait for a yes.
@MainActor
struct ConnectionToolRows {
    enum Approval {
        /// Nil while the list on the screen can't be approved.
        case offered((() -> Void)?)
        case onTheComputer
    }

    let layout: ConnectionPageLayout
    let computer: String
    let cache: ConnectionToolRowCache

    func section(_ review: ConnectionToolReview, waiting: Int, approval: Approval,
                 feedback: ConnectionPageCopy.Feedback?, retry: @escaping () -> Void) -> [MenuBox] {
        guard waiting > 0 || !review.tools.isEmpty || review.unshown > 0 || feedback != nil else { return [] }
        var boxes = [layout.heading("New tools")]
        let tools = review.shown
        if !tools.isEmpty {
            boxes.append(layout.note(ConnectionPageCopy.toolsNeedApproval).inset(bottom: 10))
            boxes.append(cache.rows(for: tools, layout: layout) {
                layout.group(tools.enumerated().map { index, tool in row(tool, divider: index < tools.count - 1) })
            })
        } else if waiting > 0 {
            boxes.append(layout.note(ConnectionPageCopy.waitingTools(waiting) + "."))
        }
        if review.later > 0 { boxes.append(layout.note(ConnectionPageCopy.laterTools(review.later)).inset(top: 8)) }
        if review.unshown > 0 {
            boxes.append(layout.note(ConnectionPageCopy.unshownTools(review.unshown, computer: computer)).inset(top: 8))
        }
        switch review.status {
        case .loading where tools.isEmpty && feedback?.spinning != true: boxes.append(layout.spinner().inset(top: 8))
        case .listing:
            boxes.append(layout.note("Checking for tools…").inset(top: 8))
            boxes.append(layout.link("Refresh", id: "connection-tools-retry", perform: retry).inset(top: 8))
        case .failed:
            boxes.append(layout.note("Couldn't load the tools.").inset(top: 8))
            boxes.append(layout.link("Try again", id: "connection-tools-retry", perform: retry).inset(top: 8))
        case .idle, .loading, .loaded, .unavailable: break
        }
        if let feedback {
            boxes += layout.feedback(feedback, id: "connection-tools", refresh: retry).map { $0.inset(top: 8) }
        }
        guard waiting > 0 || !tools.isEmpty else { return boxes }
        // Without a list there is nothing a yes could name.
        if case .offered(let approve) = approval, review.status != .unavailable {
            if !tools.isEmpty { boxes += button(tools.count, approve: approve) }
        } else {
            boxes.append(layout.note(ConnectionPageCopy.approveOnComputer(computer)).inset(top: 8))
        }
        return boxes
    }

    private func row(_ tool: ConnectionWire.WaitingTool, divider: Bool) -> MenuBox {
        let kind = layout.note(tool.onlyReads ? "Reads" : "Changes")
        let head = layout.pair(trailing: kind) { width in
            layout.body(ConnectionToolText.shown(name: tool.name), width: width, weight: .semibold)
        }
        var lines = [head]
        if tool.hasChanged { lines.append(layout.note("This tool has changed.", width: layout.inside, color: PaperPalette.warning)) }
        if let words = tool.serverWords {
            // Set apart in a box of its own, so nothing the server writes can pass for the app's text.
            let inset: CGFloat = 12
            let text = literal(ConnectionToolText.shown(words: words), width: max(1, layout.inside - 2 * inset))
            lines.append(layout.note("The server says:", width: layout.inside))
            lines.append(text.inset(x: inset, top: 10, bottom: 10, width: layout.inside)
                .card(.init(radius: 12, fill: PaperPalette.paper, border: .hairline, shadow: nil)))
        } else {
            lines.append(layout.note("The server says nothing about it.", width: layout.inside))
        }
        return layout.padded(.column(lines, gap: 5, width: layout.inside), divider: divider)
    }

    private func literal(_ text: String, width: CGFloat) -> MenuBox {
        let font = PaperText.font(.subheadline, category: layout.category)
        let make = { ApprovalLiteralText(text, font: font, ink: PaperPalette.ink, wraps: true) }
        // Only the view that draws the text knows where it breaks the lines, and none may be cut off.
        let height = make().sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return MenuBox(size: CGSize(width: width, height: ceil(height)), make: make)
    }

    private func button(_ count: Int, approve: (() -> Void)?) -> [MenuBox] {
        let title = ConnectionPageCopy.approveTools(count)
        let style = PaperButton.Style(kind: .primary)
        let height = max(44, PaperButton.size(for: title, width: layout.width, category: layout.category, style: style).height)
        let button = MenuBox(size: CGSize(width: layout.width, height: height)) {
            let button = PaperButton(title, style: style) { approve?() }
            button.isEnabled = approve != nil
            button.accessibilityIdentifier = "connection-approve-tools"
            return button
        }
        let check = MenuBox.icon(DeviceOwnerCheck.current().symbol, size: 15)
        let note = layout.note(VerificationWords.title, width: max(1, layout.width - check.size.width - 6))
        return [button.inset(top: 16), MenuBox.line([check, note], gap: 6).inset(top: 6, width: layout.width, centered: true)]
    }
}

/// Keeps the rows of the last list. The page draws itself again for every small
/// change, and a server can have a thousand tools whose texts have to be measured.
@MainActor
final class ConnectionToolRowCache {
    private var last: (tools: [ConnectionWire.WaitingTool], width: CGFloat, category: UIContentSizeCategory, rows: MenuBox)?

    func rows(for tools: [ConnectionWire.WaitingTool], layout: ConnectionPageLayout, make: () -> MenuBox) -> MenuBox {
        if let last, last.width == layout.width, last.category == layout.category, last.tools == tools { return last.rows }
        let rows = make()
        last = (tools, layout.width, layout.category, rows)
        return rows
    }
}

/// How a text that a server wrote is drawn.
enum ConnectionToolText {
    /// A name on one line. An invisible character is written out as a code like `\u{200B}`.
    static func shown(name: String) -> String { marking(VisibleCodes.display(name), allowing: []) }

    /// The server's text with its own line breaks. The characters that join
    /// letters and emoji stay as they are.
    static func shown(words: String) -> String {
        let lines = words.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        return marking(lines.map(VisibleCodes.display).joined(separator: "\n"), allowing: ["\u{200C}", "\u{200D}", "\u{FE0E}", "\u{FE0F}"])
    }

    private static func marking(_ text: String, allowing allowed: Set<Unicode.Scalar>) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar.properties.isDefaultIgnorableCodePoint, !allowed.contains(scalar) {
                let hex = String(scalar.value, radix: 16, uppercase: true)
                result.append(contentsOf: "\\u{\(String(repeating: "0", count: max(0, 4 - hex.count)))\(hex)}".unicodeScalars)
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }
}

extension ConnectionPageCopy {
    static let toolsNeedApproval = "No Fonso can use these tools before you approve them."

    static func waitingTools(_ count: Int) -> String {
        count == 1 ? "1 new tool waits for your approval" : "\(count.formatted()) new tools wait for your approval"
    }

    static func approveTools(_ count: Int) -> String {
        count == 1 ? "Approve 1 tool" : "Approve \(count.formatted()) tools"
    }

    static func approveOnComputer(_ computer: String) -> String { "Approve them in Alfonso on \(computer)." }

    static func laterTools(_ count: Int) -> String {
        count == 1 ? "1 more tool is shown after you approve these." : "\(count.formatted()) more tools are shown after you approve these."
    }

    static func unshownTools(_ count: Int, computer: String) -> String {
        count == 1 ? "1 tool can't be shown in full on this phone, so it can't be approved here. Approve it in Alfonso on \(computer)."
            : "\(count.formatted()) tools can't be shown in full on this phone, so they can't be approved here. Approve them in Alfonso on \(computer)."
    }

    static func toolFeedback(_ feedback: ConnectionMutationFeedback, computer: String) -> Feedback? {
        switch feedback {
        case .saving: return .init(line: "Approving…", spinning: true)
        case .checking: return .init(line: "Checking whether the tools were approved…", spinning: true)
        case .unconfirmed: return .init(line: "Couldn't check whether the tools were approved.")
        case .savedRefreshUnavailable: return .init(line: "Approved.")
        case .toolsChanged: return .init(line: "These tools changed while you were looking. Please check them again.")
        case .toolsStillWaiting: return .init(line: "No answer came, and the tools still wait. You can approve them again.")
        case .declined, .checkUnavailable: return .init(line: "Not approved. \(VerificationWords.incomplete)")
        case .failed(let code, _):
            let line: String = switch code {
            case "caller_not_allowed": "Not approved. This phone can't approve tools on \(computer)."
            case "local_server_needs_this_computer": "Not approved. The program behind this server has changed."
            case "unknown_tool": "Not approved. The server no longer offers one of these tools."
            case "tool_not_held": "Not approved. One of these tools no longer waits for your approval."
            case "credential_returning_tool": "Not approved. One of these tools can return keys or passwords, so no Fonso gets it."
            case "tools_not_from_server": "Not approved. The tools of this connection don't come from a server."
            default: "Not approved. Try again."
            }
            return .init(line: line)
        case .saved, .unchanged, .removalUnverifiable, .removalChanged, .removalPending: return nil
        }
    }
}
