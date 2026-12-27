import UIKit

@MainActor
struct ConnectionSandboxRows {
    let layout: ConnectionPageLayout
    let computer: String

    func section(_ state: ConnectionSandboxState, retry: @escaping () -> Void) -> [MenuBox] {
        let name = VisibleCodes.display(computer)
        let heading = layout.heading(String(localized: .Connections.connSandboxHeading(computer: name)))
        switch state {
        case .notOffered, .loading:
            return []
        case .failed:
            return [heading] + failure(retry)
        case .loaded(let facts):
            var boxes = warning(facts, computer: name).map { [$0] } ?? []
            boxes.append(heading)
            guard let rows = accessRows(facts, computer: name) else { return boxes + failure(retry) }
            boxes.append(.scrollGroup(rows, width: layout.width, top: 0, style: .warm(radius: 22)))
            boxes.append(layout.note(String(localized: .Connections.connSandboxChangeNote(computer: name))).inset(top: 8))
            return boxes
        }
    }

    private func failure(_ retry: @escaping () -> Void) -> [MenuBox] {
        [layout.note(String(localized: .Connections.connSandboxFailed)),
         layout.link(String(localized: .Connections.tryAgain), id: "connection-sandbox-retry", perform: retry).inset(top: 8)]
    }

    private func accessRows(_ facts: ConnectionSandboxState.Facts, computer: String) -> [MenuBox]? {
        switch facts.access.effective {
        case "folders_internet", "folders_offline":
            let title = facts.access.effective == "folders_internet"
                ? String(localized: .Connections.connSandboxFoldersOn) : String(localized: .Connections.connSandboxFoldersOff)
            let folders = facts.access.folders.map(VisibleCodes.folderPath).joined(separator: ", ")
            let writes = facts.access.folders.isEmpty
                ? String(localized: .Connections.connSandboxTmpOnly)
                : String(localized: .Connections.connSandboxWrites(folders: folders))
            return [layout.padded(layout.body(title, width: layout.inside, weight: .semibold), divider: true),
                    fact(String(localized: .Connections.connSandboxCanRead), String(localized: .Connections.connSandboxCanReadText), divider: true),
                    fact(String(localized: .Connections.connSandboxCanWrite), writes, selectable: !facts.access.folders.isEmpty)]
        case "full":
            let windows = facts.accessChoices?.contains { $0.reason == "windows_runs_as_you" } == true
            let detail = windows
                ? String(localized: .Connections.connSandboxFullSystem(computer: computer))
                : String(localized: .Connections.connSandboxFullDetail)
            return [layout.padded(.column([
                layout.body(String(localized: .Connections.connSandboxFull), width: layout.inside, weight: .semibold),
                detailText(detail, width: layout.inside)
            ], gap: 4))]
        default:
            return nil
        }
    }

    private func fact(_ label: String, _ detail: String, divider: Bool = false, selectable: Bool = false) -> MenuBox {
        layout.padded(.column([
            layout.note(label, width: layout.inside),
            detailText(detail, width: layout.inside, selectable: selectable)
        ], gap: 1), divider: divider)
    }

    private func detailText(_ text: String, width: CGFloat, selectable: Bool = false) -> MenuBox {
        let font = PaperText.font(.subheadline, category: layout.category)
        guard selectable else { return .text(text, font, PaperPalette.ink, width: width) }
        let make = { ApprovalLiteralText(text, font: font, ink: PaperPalette.ink, wraps: true) }
        // Fit with the selectable view's own wrapping; a label can break a long path differently.
        let height = make().sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return MenuBox(size: CGSize(width: width, height: ceil(height)), make: make)
    }

    private func warning(_ facts: ConnectionSandboxState.Facts, computer: String) -> MenuBox? {
        guard facts.status.state == "refused" || facts.status.state == "failed" else { return nil }
        let message: String
        switch facts.status.reason {
        case "cwd_outside_folders":
            message = String(localized: .Connections.connNsFolder)
        case "access_unavailable", "sandbox_failed":
            message = String(localized: .Connections.connNsSandbox(computer: computer))
        default:
            message = String(localized: .Connections.connNsOther)
        }
        let icon = MenuBox.icon("exclamationmark.triangle", size: 17, color: PaperPalette.warning)
        let inside = layout.width - 28
        let text = { (width: CGFloat) -> MenuBox in
            var lines = [detailText(message, width: width)]
            if facts.status.reason == "cwd_outside_folders", let folder = facts.access.workingFolder {
                lines.append(.column([layout.note(String(localized: .Connections.connWorkingFolder), width: width),
                                      detailText(VisibleCodes.folderPath(folder), width: width, selectable: true)], gap: 1))
            }
            return .column(lines, gap: 8)
        }
        let content = layout.stacked ? MenuBox.column([icon, text(max(1, inside))], gap: 6)
            : .line([icon, text(max(1, inside - icon.size.width - 10))], gap: 10, centered: false)
        return content.inset(x: 14, top: 12, bottom: 12, width: layout.width)
            .card(.init(radius: 18, fill: PaperPalette.amberWash,
                        border: .init(width: 0.75, color: PaperPalette.amberLine), shadow: nil))
            .inset(top: 14)
    }
}
