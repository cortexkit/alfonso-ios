import UIKit

@MainActor
struct FolderApprovalLayout {
    static let title = String(localized: .FolderApprovals.folderApprovalsTitle)
    static let warning = String(localized: .FolderApprovals.foldersWarning)
    static let approveLabel = String(localized: .FolderApprovals.foldersApprove)
    static let approvedLabel = String(localized: .FolderApprovals.foldersApproved)
    static let readingLabel = String(localized: .FolderApprovals.foldersChecking)
    static let unresolved = String(localized: .FolderApprovals.foldersUnconfirmed)
    static let checkStatus = String(localized: .FolderApprovals.projectCheckStatus)

    enum Placement { case trailing, belowPath }

    struct Entry {
        let row: FolderApprovalRow
        let action: FolderApprovalAction
        let approve: (() -> Void)?
        var waiting = false
        var freezesAccessory = false
        /// The folder's state is still being read.
        var isReading = false
    }

    @MainActor struct Presentation {
        private let model: FolderApprovalModel
        private let inline: Set<FolderApprovalTarget>
        let separate: [FolderApprovalCoordinator.Status]

        init(model: FolderApprovalModel, rows: [FolderApprovalRow]) {
            self.model = model
            let pending = model.pending
            let targets = Set(rows.filter(\.isEligibleForApproval).compactMap(\.target))
            let inline = Set(pending.filter {
                $0.phase == .waiting && targets.contains($0.target) && model.hasCurrentOffer(for: $0.target)
            }.map(\.target))
            self.inline = inline
            separate = pending.filter { !inline.contains($0.target) } + model.settled
        }

        func entries(_ rows: [FolderApprovalRow]) -> [Entry] {
            rows.map { row in
                let waiting = row.target.map(inline.contains) == true
                let choice = waiting ? nil : model.choice(for: row)
                let action = inline.isEmpty ? model.action(for: row) : model.displayedAction(for: row)
                return Entry(row: row, action: action, approve: choice.map { [weak model] choice in
                    { Task { await model?.approve(choice) } }
                }, waiting: waiting, freezesAccessory: !inline.isEmpty)
            }
        }
    }

    let width: CGFloat
    let category: UIContentSizeCategory
    private let inset: CGFloat = 16
    private var inner: CGFloat { max(1, width - 2 * inset) }
    private var font: UIFont { PaperText.font(.subheadline, category: category) }
    private var bold: UIFont { PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded) }
    private var detail: UIFont { PaperText.font(.footnote, category: category) }
    private var card: PaperSurface.Style { .warm(radius: 18) }

    static func disclosure(width: CGFloat, category: UIContentSizeCategory, open: @escaping () -> Void) -> MenuBox {
        let layout = Self(width: width, category: category)
        let icon = MenuBox.icon("folder", size: 20)
        let chevron = MenuBox.icon("chevron.forward", size: 11, weight: .semibold)
        let wordsWidth = max(1, layout.inner - icon.size.width - chevron.size.width - 22)
        let subtitle = String(localized: .FolderApprovals.foldersTitle)
        let words = MenuBox.column([
            .text(title, layout.bold, PaperPalette.ink, width: wordsWidth),
            .text(subtitle, layout.detail, PaperPalette.inkSoft, width: wordsWidth),
        ], gap: 3, width: wordsWidth)
        return MenuBox.line([icon, words, chevron], gap: 11)
            .inset(x: layout.inset, top: 16, bottom: 16, width: width)
            .action(title, value: subtitle, perform: open)
    }

    func computer(_ label: String) -> MenuBox {
        let icon = MenuBox.icon("desktopcomputer", size: 17)
        let words = wrapping(label, font: font, color: PaperPalette.inkSoft, width: max(1, width - icon.size.width - 8))
        return .line([icon, words], gap: 8)
    }

    var warning: MenuBox {
        MenuBox.text(Self.warning, font, PaperPalette.inkSoft, width: max(1, width - 12), bodyLeading: true)
            .inset(x: 6, top: 14, bottom: 4, width: width)
    }

    func heading(_ title: String) -> MenuBox {
        MenuBox.text(title, font, PaperPalette.inkSoft, width: max(1, width - 12), header: true)
            .inset(x: 6, top: 19, width: width)
    }

    func message(_ text: String, action: String? = nil, perform: (() -> Void)? = nil) -> MenuBox {
        var boxes: [MenuBox] = [.text(text, font, PaperPalette.inkSoft, width: inner, bodyLeading: true)]
        if let action, let perform { boxes.append(button(action, width: inner, perform: perform)) }
        return MenuBox.column(boxes, gap: 3, width: inner)
            .inset(x: inset, top: 14, bottom: 14, width: width).card(card)
    }

    func group(_ entries: [Entry], computer: String, placement: Placement = .trailing) -> MenuBox {
        let rows = entries.enumerated().map { index, entry in
            row(entry, computer: computer, placement: placement, divider: index < entries.count - 1)
        }
        return .scrollGroup(rows, width: width, top: 0, style: card)
    }

    func statuses(_ statuses: [FolderApprovalCoordinator.Status], computer: String,
                  check: @escaping (FolderApprovalCoordinator.Status) -> Void) -> MenuBox {
        let rows = statuses.enumerated().map { index, status in
            let note = switch status.phase {
            case .unresolved: Self.unresolved
            case .settled(.approved): Self.approvedLabel
            case .settled(.notSent): FolderApprovalCoordinator.Notice.notSent.message
            case .settled(.refused(let text)): text
            case .waiting, .checking: FolderApprovalModel.waitingMessage
            }
            let kind = status.kind.title
            let description = [kind, computer, VisibleCodes.spokenFolderPath(status.path.value)].joined(separator: ", ")
            var boxes = [wrapping(VisibleCodes.folderPath(status.path.value), isPath: true, font: bold, color: PaperPalette.ink, width: inner)
                .combined(description), MenuBox.text(note, detail, PaperPalette.inkSoft, width: inner)]
            if status.phase == .unresolved {
                boxes.append(button(Self.checkStatus, width: inner, value: description) { check(status) })
            }
            return padded(MenuBox.column(boxes, gap: 4, width: inner), divider: index < statuses.count - 1)
        }
        return .scrollGroup(rows, width: width, top: 0, style: card)
    }

    private func row(_ entry: Entry, computer: String, placement: Placement, divider: Bool) -> MenuBox {
        let row = entry.row
        let icon = MenuBox.icon("folder", size: 18)
        let start = icon.size.width + 10
        let wordsWidth = max(1, inner - start)
        let title = placement == .trailing ? row.displayName ?? row.displayPath : row.displayPath
        let path = row.displayPath.flatMap { path in title?.utf8.elementsEqual(path.utf8) == true ? nil : path }
        // The title shows a folder path when it has the path's text. Only the
        // shown and spoken copies mark spaces at the edges of folder names.
        let titleIsPath = row.displayPath.map { title?.utf8.elementsEqual($0.utf8) == true } ?? false
        let shownTitle = titleIsPath ? title.map(VisibleCodes.folderPath) : title
        let spokenTitle = titleIsPath ? title.map(VisibleCodes.spokenFolderPath) : title
        let context = ([row.kind.title, computer]
            + [spokenTitle, path.map(VisibleCodes.spokenFolderPath)].compactMap { $0 }).joined(separator: ", ")

        let showApprove: Bool = switch entry.action {
        case .approve: entry.approve != nil || entry.freezesAccessory
        default: entry.waiting
        }
        let control: MenuBox? = if showApprove {
            button(Self.approveLabel, width: wordsWidth, value: context, perform: entry.waiting ? nil : entry.approve)
        } else if entry.action == .approved {
            .text(Self.approvedLabel, detail, PaperPalette.inkSoft, width: wordsWidth)
        } else if entry.isReading {
            .text(Self.readingLabel, detail, PaperPalette.inkSoft, width: wordsWidth)
        } else { nil }
        let controlIsSpoken = showApprove
        let wordWidth = shownTitle?.split(whereSeparator: \.isWhitespace).map {
            (String($0) as NSString).size(withAttributes: [.font: bold]).width
        }.max() ?? 0
        let trailing = placement == .trailing && control.map {
            $0.size.width <= wordsWidth * 0.6 && wordsWidth - $0.size.width - 10 >= ceil(wordWidth)
        } == true
        let right = trailing ? control : nil
        let note: String? = switch entry.action {
        case .unavailable: FolderApprovalModel.unavailableMessage
        case .unverified where row.status == .unverified: FolderApprovalRow.unverifiedMessage
        default: nil
        }
        let words = shownTitle.map {
            wrapping($0, isPath: titleIsPath, font: bold, color: PaperPalette.ink,
                     width: max(1, wordsWidth - (right.map { $0.size.width + 10 } ?? 0)))
        }
        let band = max(28, words?.size.height ?? 0, right?.size.height ?? 0)
        var textPieces: [(MenuBox, CGPoint)] = []
        if let words { textPieces.append((words, CGPoint(x: 0, y: (band - words.size.height) / 2))) }
        var y = band
        for (line, isPath) in [(path.map(VisibleCodes.folderPath), true), (note, false)] {
            guard let line else { continue }
            let box = wrapping(line, isPath: isPath, font: detail, color: PaperPalette.inkSoft, width: wordsWidth)
            y += 3
            textPieces.append((box, CGPoint(x: 0, y: y)))
            y += box.size.height
        }
        // Reserve the confirmation line before a tap. Place it after the
        // inline control on Project so the action remains just below the path.
        let waiting = showApprove || entry.waiting
            ? wrapping(FolderApprovalModel.waitingMessage, font: detail, color: PaperPalette.inkSoft, width: wordsWidth) : nil
        if placement == .trailing, let waiting {
            y += 3
            if entry.waiting { textPieces.append((waiting, CGPoint(x: 0, y: y))) }
            y += waiting.size.height
        }
        let state = entry.waiting ? FolderApprovalModel.waitingMessage : entry.action == .approved ? Self.approvedLabel
            : entry.isReading ? Self.readingLabel : note
        let description = [context, state].compactMap { $0 }.joined(separator: ", ")
        let text = MenuBox.positioned(textPieces, width: wordsWidth, height: y).combined(description)
        var pieces = [(icon, CGPoint(x: 0, y: (band - icon.size.height) / 2)), (text, CGPoint(x: start, y: 0))]
        if let right {
            let accessory = controlIsSpoken ? right : hiddenFromAccessibility(right)
            pieces.append((accessory, CGPoint(x: inner - right.size.width, y: (band - right.size.height) / 2)))
        } else if let control {
            let accessory = controlIsSpoken ? control : hiddenFromAccessibility(control)
            let x = placement == .trailing ? inner - control.size.width : start
            y += 4
            pieces.append((accessory, CGPoint(x: x, y: y)))
            y += control.size.height
        }
        if placement == .belowPath, let waiting {
            y += 3
            if entry.waiting { pieces.append((hiddenFromAccessibility(waiting), CGPoint(x: start, y: y))) }
            y += waiting.size.height
        }
        return padded(.positioned(pieces, width: inner, height: y), divider: divider, vertical: 8)
    }

    private func padded(_ box: MenuBox, divider: Bool, vertical: CGFloat = 12) -> MenuBox {
        let height = box.size.height + 2 * vertical
        var pieces = [(box, CGPoint(x: inset, y: vertical))]
        if divider {
            let line = MenuBox(size: CGSize(width: inner, height: 0.5)) {
                let view = UIView()
                view.backgroundColor = PaperPalette.hairline
                return view
            }
            pieces.append((line, CGPoint(x: inset, y: height - line.size.height)))
        }
        return .positioned(pieces, width: width, height: height)
    }

    private func button(_ title: String, width: CGFloat, value: String? = nil, perform: (() -> Void)?) -> MenuBox {
        let text = MenuBox.text(title, bold, UIColor.systemBlue, width: width)
        let w = min(width, max(44, text.size.width))
        let h = max(0, (44 - text.size.height) / 2)
        return text.inset(top: h, bottom: h, width: w, centered: true)
            .action(title, value: value, enabled: perform != nil, perform: perform ?? {})
    }

    private func hiddenFromAccessibility(_ box: MenuBox) -> MenuBox {
        MenuBox(size: box.size) {
            let view = box.make()
            view.isAccessibilityElement = false
            view.accessibilityElementsHidden = true
            return view
        }
    }

    private func wrapping(_ text: String, isPath: Bool = false, font: UIFont, color: UIColor, width: CGFloat) -> MenuBox {
        let breaksPath = isPath && ceil((text as NSString).size(withAttributes: [.font: font]).width) > width
        func makeLabel() -> UILabel {
            let label = PaperText.label(breaksPath ? VisibleCodes.breakingAtSlashes(text) : text, color: color)
            label.accessibilityLabel = text
            label.font = font
            label.numberOfLines = 0
            // A name can be one long word. Keep the full text and wrap it at
            // character boundaries rather than shrinking or shortening it.
            // A long path breaks after its slashes first.
            label.lineBreakMode = breaksPath ? .byWordWrapping : .byCharWrapping
            return label
        }
        let size = makeLabel().sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return MenuBox(size: CGSize(width: width, height: ceil(size.height)), make: makeLabel)
    }
}
