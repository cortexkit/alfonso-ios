import SignedKit
import UIKit

@MainActor
struct FolderApprovalLayout {
    static let title = String(localized: .FolderApprovals.folderApprovalsTitle)
    static let unavailable = String(localized: .FolderApprovals.projectFoldersNotRead)
    private static let fallbackWarning = String(localized: .FolderApprovals.foldersWarning)

    enum Placement { case trailing, belowPath }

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
        let words = FolderMarkedText.name([.words(text: label)], font: font, color: PaperPalette.inkSoft,
                                          width: max(1, width - icon.size.width - 8))
        return .line([icon, words], gap: 8)
    }

    func warning(_ sentence: SharedSentence?) -> MenuBox {
        MenuBox.text(sentence.map(say) ?? Self.fallbackWarning, font, PaperPalette.inkSoft,
                     width: max(1, width - 12), bodyLeading: true)
            .inset(x: 6, top: 14, bottom: 4, width: width)
    }

    func heading(_ title: String) -> MenuBox {
        MenuBox.text(title, font, PaperPalette.inkSoft, width: max(1, width - 12), header: true)
            .inset(x: 6, top: 19, width: width)
    }

    /// What isn't known about the folders of `computer`, and why.
    func notes(_ page: FolderRules.Page, computer: String, look: @escaping () -> Void) -> MenuBox? {
        guard !page.notes.isEmpty || page.retry != nil else { return nil }
        return messages(page.notes.map(say), because: reason(page.causes, on: computer, changes: false), action: page.retry.map(say), perform: look)
    }

    func messages(_ words: [String], because reason: TroubleNote? = nil, action: String? = nil, perform: (() -> Void)? = nil) -> MenuBox {
        var boxes: [MenuBox] = words.map { .text($0, font, PaperPalette.inkSoft, width: inner, bodyLeading: true) }
        if let reason { boxes.append(box(reason, .subheadline, width: inner)) }
        if let action, let perform { boxes.append(button(action, width: inner, perform: perform)) }
        return MenuBox.column(boxes, gap: 3, width: inner)
            .inset(x: inset, top: 14, bottom: 14, width: width).card(card)
    }

    func group(_ rows: [FolderRules.Row], computer: String, placement: Placement = .trailing,
               press: @escaping (String) -> Void) -> MenuBox {
        let boxes = rows.enumerated().map { index, row in
            rowBox(name: row.name, path: row.path, context: [say(row.kind), computer], status: row.status.map(say),
                   why: row.why.map(say), reason: reason(row.causes, on: computer, changes: true), action: row.button.map(say), placement: placement,
                   divider: index < rows.count - 1, perform: row.key.map { key in { press(key) } })
        }
        return .scrollGroup(boxes, width: width, top: 0, style: card)
    }

    /// Roots the Catalog already knew are only a reading aid. They have no approval control.
    func knownPaths(_ roots: [[FolderRules.PathStep]], computer: String, status: String?) -> MenuBox {
        let boxes = roots.enumerated().map { index, root in
            rowBox(name: [], path: root, context: [computer], status: status,
                   why: nil, action: nil, placement: .belowPath, divider: index < roots.count - 1, perform: nil)
        }
        return .scrollGroup(boxes, width: width, top: 0, style: card)
    }

    func confirmation(_ sheet: FolderRules.Sheet, yes: @escaping () -> Void, cancel: @escaping () -> Void) -> [MenuBox] {
        var boxes = [heading(say(sheet.title))]
        if !sheet.name.isEmpty, !FolderMarkedText.same(sheet.name, sheet.path) {
            boxes.append(FolderMarkedText.name(sheet.name, font: bold, color: PaperPalette.ink, width: width))
        }
        boxes.append(FolderMarkedText.path(sheet.path, font: bold, color: PaperPalette.ink, width: width))
        boxes.append(warning(sheet.warning))
        if let status = sheet.status { boxes.append(messages([say(status)])) }
        if let approve = sheet.approve { boxes.append(button(say(approve), width: width, perform: yes)) }
        boxes.append(button(String(localized: .Shared.cancelAction), width: width, perform: cancel))
        return boxes
    }

    func say(_ sentence: SharedSentence) -> String { CauseText().string(sentence) }

    /// The part of CortexKit that keeps the folders gives its reason with the refusal.
    private func reason(_ causes: String?, on computer: String, changes: Bool) -> TroubleNote? {
        .of(causes, module: "entorhinal", on: computer, changes: changes)
    }

    private func box(_ reason: TroubleNote, _ style: UIFont.TextStyle, width: CGFloat) -> MenuBox {
        reason.box(style, PaperPalette.inkSoft, width: width, category: category) {
            .text($0, PaperText.font(style, category: category), PaperPalette.inkSoft, width: width)
        }
    }

    private func rowBox(name: [RuleTextPart], path: [FolderRules.PathStep], context: [String], status: String?,
                        why: String?, reason: TroubleNote? = nil, action: String?, placement: Placement, divider: Bool,
                        perform: (() -> Void)?) -> MenuBox {
        let icon = MenuBox.icon("folder", size: 18)
        let start = icon.size.width + 10
        let wordsWidth = max(1, inner - start)
        let titleIsPath = placement == .belowPath || name.isEmpty || FolderMarkedText.same(name, path)
        let shownName = titleIsPath ? nil : FolderMarkedText.plain(name)
        let shownPath = FolderMarkedText.plain(path.flatMap(\.parts))
        let description = (context + [shownName, shownPath.isEmpty ? nil : FolderMarkedText.spoken(path)].compactMap { $0 }).joined(separator: ", ")
        let control = action.flatMap { title in perform.map { button(title, width: wordsWidth, value: description, perform: $0) } }
        // Prefer the trailing action when it fits without crowding the identity. Otherwise it goes below it.
        let entireTitle = shownName ?? shownPath
        let titleWidth = (entireTitle as NSString).size(withAttributes: [.font: bold]).width
        let trailing = placement == .trailing && control.map { $0.size.width + 10 + ceil(titleWidth) <= wordsWidth } == true
        let titleSpace = max(1, wordsWidth - (trailing ? (control?.size.width ?? 0) + 10 : 0))
        let title = titleIsPath
            ? FolderMarkedText.path(path, font: bold, color: PaperPalette.ink, width: titleSpace)
            : FolderMarkedText.name(name, font: bold, color: PaperPalette.ink, width: titleSpace)
        let band = max(28, title.size.height, trailing ? control?.size.height ?? 0 : 0)
        var textPieces = [(title, CGPoint(x: 0, y: (band - title.size.height) / 2))]
        var y = band
        func appendLine(_ line: MenuBox) {
            y += 3
            textPieces.append((line, CGPoint(x: 0, y: y)))
            y += line.size.height
        }
        if !titleIsPath, !path.isEmpty { appendLine(FolderMarkedText.path(path, font: detail, color: PaperPalette.inkSoft, width: wordsWidth)) }
        for line in [status, why].compactMap(\.self) { appendLine(.text(line, detail, PaperPalette.inkSoft, width: wordsWidth)) }

        let spoken = ([description, status, why].compactMap(\.self)).joined(separator: ", ")
        let text = MenuBox.positioned(textPieces, width: wordsWidth, height: y).combined(spoken)
        var pieces = [(icon, CGPoint(x: 0, y: (band - icon.size.height) / 2)), (text, CGPoint(x: start, y: 0))]
        // It can have a button of its own, so VoiceOver finds it beside the row and not in it.
        if let reason {
            let box = box(reason, .footnote, width: wordsWidth)
            pieces.append((box, CGPoint(x: start, y: y + 3)))
            y += 3 + box.size.height
        }
        if let control {
            if trailing {
                pieces.append((control, CGPoint(x: inner - control.size.width, y: (band - control.size.height) / 2)))
            } else {
                y += 4
                let x = placement == .trailing ? inner - control.size.width : start
                pieces.append((control, CGPoint(x: x, y: y)))
                y += control.size.height
            }
        }
        let height = y + 16
        var padded = [(MenuBox.positioned(pieces, width: inner, height: y), CGPoint(x: inset, y: 8))]
        if divider {
            let line = MenuBox(size: CGSize(width: inner, height: 0.5)) {
                let view = UIView()
                view.backgroundColor = PaperPalette.hairline
                return view
            }
            padded.append((line, CGPoint(x: inset, y: height - line.size.height)))
        }
        return .positioned(padded, width: width, height: height)
    }

    private func button(_ title: String, width: CGFloat, value: String? = nil, perform: @escaping () -> Void) -> MenuBox {
        let text = MenuBox.text(title, bold, UIColor.systemBlue, width: width)
        let w = min(width, max(44, text.size.width))
        let h = max(0, (44 - text.size.height) / 2)
        return text.inset(top: h, bottom: h, width: w, centered: true).action(title, value: value, perform: perform)
    }
}
