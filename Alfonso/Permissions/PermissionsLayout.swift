import SignedKit
import UIKit

@MainActor
struct PermissionsLayout {
    /// The words the desktop uses too, for a row whose revoke is saved but not
    /// yet applied by its module.
    static let revokePendingLabel = String(localized: .Permissions.permPending)

    let width: CGFloat
    let category: UIContentSizeCategory
    private var inside: CGFloat { max(1, width - 32) }
    private var stacked: Bool { category.isAccessibilityCategory }

    func note(_ text: String, width: CGFloat? = nil, color: UIColor = PaperPalette.inkSoft) -> MenuBox {
        .text(text, PaperText.font(.caption1, category: category), color, width: width ?? self.width)
    }

    func heading(_ title: String) -> MenuBox {
        .section(title, width: width, category: category, scales: true, header: true)
    }

    func notices(_ messages: [TroubleNote], places: [TroublePlace: () -> Void] = [:]) -> MenuBox {
        .column(messages.map { noted($0, width: inside, places: places) }, gap: 8)
            .inset(x: 16, top: 16, bottom: 16, width: width).card(.paper)
    }

    /// The same quiet text as ``note(_:width:color:)``, with a reason in its place if there is one.
    private func noted(_ note: TroubleNote, width: CGFloat, places: [TroublePlace: () -> Void] = [:]) -> MenuBox {
        note.box(.caption1, PaperPalette.inkSoft, width: width, category: category, places: places) { self.note($0, width: width) }
    }

    /// A computer's permissions are from an older day. `dismiss` ends that on every device; it changes no permission.
    func wentBack(_ note: PermissionsFleetViewModel.WentBack, dismiss: @escaping () -> Void) -> MenuBox {
        let font = PaperText.font(.body, category: category)
        let icon = MenuBox.icon("exclamationmark.triangle", size: font.pointSize + 1, color: PaperPalette.amber)
        let textWidth = stacked ? inside : max(1, inside - icon.size.width - 12)
        var pieces = [MenuBox.text(note.line, font, PaperPalette.ink, width: textWidth)]
        if note.end == .failed { pieces.append(self.note(PermissionsWentBack.notDismissed, width: textWidth, color: PaperPalette.warning)) }
        if let end = note.end {
            pieces.append(.capsule(PermissionsWentBack.dismissTitle, font: PaperText.font(.subheadline, category: category, weight: .semibold),
                                   width: textWidth, enabled: end != .underWay, perform: dismiss))
        }
        let words = MenuBox.column(pieces, gap: 12)
        let row: MenuBox = stacked ? .column([icon, words], gap: 8, width: inside)
            // The triangle stands beside the first line.
            : .positioned([(icon, CGPoint(x: 0, y: max(0, (font.lineHeight - icon.size.height) / 2))),
                           (words, CGPoint(x: icon.size.width + 12, y: 0))], width: inside, height: words.size.height)
        return row.inset(x: 16, top: 16, bottom: 16, width: width).card(.paper)
    }

    func link(_ title: String, detail: String? = nil, count: String? = nil, creature: UIImage? = nil,
              search: PermissionSearch? = nil, divider: Bool = false, perform: @escaping () -> Void) -> MenuBox {
        let chevron = MenuBox.icon("chevron.right", size: 10, weight: .semibold)
        let number = count.map { note($0, width: inside / 3) }
        let tail = MenuBox.line([number, chevron].compactMap { $0 }, gap: 10)
        let headWidth = max(1, inside - (stacked ? 0 : tail.size.width + 10))
        let body = holder(title, detail: detail, creature: creature, search: search, width: headWidth)
        let row: MenuBox
        if stacked {
            row = .column([body, trailing(tail, width: inside)], gap: 6, width: inside)
        } else {
            let height = max(body.size.height, tail.size.height)
            row = .positioned([(body, CGPoint(x: 0, y: (height - body.size.height) / 2)),
                               (tail, CGPoint(x: inside - tail.size.width, y: (height - tail.size.height) / 2))],
                              width: inside, height: height)
        }
        let padding: CGFloat = detail == nil ? 12 : 11.5
        let padded = ruled(row.inset(x: 16, top: padding, bottom: padding, width: width), divider: divider)
        return padded.action(title, value: detail ?? count, perform: perform)
    }

    func resultHeading(_ title: String, detail: String? = nil, creature: UIImage?, search: PermissionSearch,
                       perform: @escaping () -> Void) -> MenuBox {
        let heading = holder(title, detail: detail, creature: creature, search: search,
                             width: width - 4, imageSide: 32, imageGap: 8)
        let padding = creature == nil ? 0 : max(0, (36 - heading.size.height) / 2)
        return heading.inset(x: 3, top: padding, bottom: padding, width: width).action(title, value: detail, perform: perform)
    }

    private func holder(_ title: String, detail: String?, creature: UIImage?, search: PermissionSearch?,
                        width: CGFloat, imageSide: CGFloat = 36, imageGap: CGFloat = 10) -> MenuBox {
        let labelsWidth = max(1, width - (creature != nil && !stacked ? imageSide + imageGap : 0))
        var labels = [words(title, width: labelsWidth, search: search, weight: .semibold)]
        if let detail { labels.append(note(detail, width: labelsWidth)) }
        let text = MenuBox.column(labels, gap: 2)
        guard let creature else { return text }
        let image = MenuBox(size: CGSize(width: imageSide, height: imageSide)) {
            let view = UIImageView(image: creature)
            view.contentMode = .scaleAspectFit
            view.accessibilityElementsHidden = true
            return view
        }
        return stacked ? .column([image, text], gap: 6) : .line([image, text], gap: imageGap)
    }

    /// Text that does something, large enough for a finger.
    private func textButton(_ title: String, width: CGFloat, perform: @escaping () -> Void) -> MenuBox {
        let words = MenuBox.text(title, PaperText.font(.footnote, category: category, weight: .semibold), PaperPalette.info, width: width)
        let vertical = max(6, ceil((44 - words.size.height) / 2))
        return words.inset(x: 4, top: vertical, bottom: vertical).action(title, perform: perform)
    }

    /// Several rows of the page that wait on one computer: how many, and one press for all of them.
    func waiting(_ line: String, button title: String, perform: @escaping () -> Void) -> MenuBox {
        let button = textButton(title, width: inside, perform: perform)
        let textWidth = stacked ? inside : max(1, inside - button.size.width - 10)
        let text = MenuBox.text(line, PaperText.font(.subheadline, category: category, weight: .semibold), PaperPalette.amber, width: textWidth)
        let row: MenuBox
        if stacked {
            row = .column([text, trailing(button, width: inside)], gap: 4, width: inside)
        } else {
            let height = max(text.size.height, button.size.height)
            row = .positioned([(text, CGPoint(x: 0, y: (height - text.size.height) / 2)),
                               (button, CGPoint(x: inside - button.size.width, y: (height - button.size.height) / 2))],
                              width: inside, height: height)
        }
        return row.inset(x: 16, top: 6, bottom: 6, width: width).card(.paper)
    }

    /// `sign` is behind "Confirm…" and "Allow again…", and `showStop` leads to the refusal that stops the row.
    func grant(_ row: PermissionRowPresentation, search: PermissionSearch? = nil, divider: Bool = false,
               open: (() -> Void)? = nil, revoke: (() -> Void)? = nil, sign: (() -> Void)? = nil, showStop: (() -> Void)? = nil) -> MenuBox {
        let signing = row.signing.flatMap { action in
            sign.map { textButton(action == .confirm ? PermissionSigningWords.confirm : PermissionSigningWords.allowAgain, width: inside, perform: $0) }
        }
        let removal = revoke.map { perform in
            MenuBox.capsule(row.revokeTitle, font: PaperText.font(.footnote, category: category, weight: .semibold),
                            width: inside, compact: true, destructive: true, enabled: !row.revoking, perform: perform)
        }
        let button = signing.flatMap { signing in removal.map { below(signing, $0) } } ?? signing ?? removal
        let sideBySide = button != nil && !stacked
        let labelsWidth = max(1, inside - (sideBySide ? (button?.size.width ?? 0) + 10 : 0))
        let subject = row.subjectText ?? PermissionText(row.subject)
        var title = words(row.subject, width: labelsWidth, search: search, weight: search == nil ? .semibold : .regular)
            .speaking(subject.language)
        if row.broad, search == nil {
            let badge = MenuBox.text(String(localized: .Permissions.permBroad), PaperText.font(.caption1, category: category, weight: .semibold),
                                     PaperPalette.warning, width: max(1, labelsWidth - 12)).inset(x: 6, top: 1, bottom: 1)
            let outlined = badge.card(.init(radius: badge.size.height / 2, fill: .clear,
                                            border: .init(width: 1, color: PaperPalette.warning), shadow: nil))
            title = !stacked && title.size.width + 8 + outlined.size.width <= labelsWidth
                ? .line([title, outlined], gap: 8) : .column([title, outlined], gap: 4)
        }
        var facts = [title]
        for line in row.spokenDetails {
            facts.append(words(line.text, width: labelsWidth, search: search, weight: .regular, style: .caption1, color: PaperPalette.inkSoft)
                .speaking(line.language))
        }
        facts += row.warnings.map { note($0, width: labelsWidth, color: PaperPalette.amber) }
        if let hold = row.hold {
            let line = note(hold, width: labelsWidth, color: PaperPalette.amber)
            if let showStop, row.stoppedBy != nil {
                facts.append(line.action(hold, perform: showStop))
            } else {
                facts.append(line)
            }
        }
        if let sent = row.sent { facts.append(note(sent, width: labelsWidth)) }
        if let stale = row.stale { facts.append(note(stale, width: labelsWidth, color: PaperPalette.warning)) }
        if row.revoking { facts.append(note(String(localized: .Permissions.permRevoking), width: labelsWidth)) }
        let grant = row.located.grant
        let providerPending = row.revokePending && (!grant.isPlexusRule || !(grant.grantsAccess || grant.effect == "deny"))
        let pending = row.rulePendingLine ?? (providerPending ? TroubleNote(Self.revokePendingLabel) : nil)
        // In a list of results the row leads to the page that has the whole reason.
        if let pending { facts.append(open == nil ? noted(pending, width: labelsWidth) : note(pending.short, width: labelsWidth)) }
        let body = MenuBox.column(facts, gap: 4)
        let content: MenuBox
        if let button, sideBySide {
            let height = max(body.size.height, button.size.height)
            content = .positioned([(body, CGPoint(x: 0, y: (height - body.size.height) / 2)),
                                   (button, CGPoint(x: inside - button.size.width, y: (height - button.size.height) / 2))],
                                  width: inside, height: height)
        } else if let button {
            content = .column([body, trailing(button, width: inside)], gap: 10, width: inside)
        } else {
            content = body
        }
        let padding: CGFloat = open == nil ? 16 : 12
        let whole = row.problem.map { MenuBox.column([content, line, problem($0)], gap: 12, width: inside) } ?? content
        let padded = whole.inset(x: 16, top: padding, bottom: padding, width: width)
        if let open {
            let problem = row.problem.map { PermissionText($0.spoken, language: $0.language) }
            let states = row.warnings.map { PermissionText($0) } + [problem].compactMap { $0 }
                + [row.hold, row.sent, row.stale, pending?.short].compactMap { $0 }.map { PermissionText($0) }
            let spoken = row.spokenDetails + states
            return ruled(padded, divider: divider).action(row.subject, value: spoken.map(\.text).joined(separator: ", "), perform: open)
                .speaking(label: [subject], value: spoken)
        }
        return padded.card(.paper)
    }

    private func words(_ text: String, width: CGFloat, search: PermissionSearch?, weight: UIFont.Weight,
                       style: UIFont.TextStyle = .body, color: UIColor = PaperPalette.ink) -> MenuBox {
        let font = PaperText.font(style, category: category, weight: weight)
        let ranges = search?.ranges(in: text) ?? []
        guard !ranges.isEmpty else { return .text(text, font, color, width: width) }
        let bold = PaperText.font(style, category: category, weight: .bold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let marked = NSMutableAttributedString(string: text,
            attributes: [.font: font, .paragraphStyle: paragraph, .foregroundColor: color])
        for range in ranges { marked.addAttribute(.font, value: bold, range: range) }
        let size = marked.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size
        return MenuBox(size: CGSize(width: min(width, PaperText.drawingWidth(size.width)), height: ceil(size.height))) {
            let label = UILabel()
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.attributedText = marked
            return label
        }
    }

    /// Two buttons of one row, both at its trailing edge.
    private func below(_ first: MenuBox, _ second: MenuBox) -> MenuBox {
        let width = max(first.size.width, second.size.width)
        return .column([trailing(first, width: width), trailing(second, width: width)], gap: 4, width: width)
    }

    private func trailing(_ box: MenuBox, width: CGFloat) -> MenuBox {
        .positioned([(box, CGPoint(x: max(0, width - box.size.width), y: 0))], width: width, height: box.size.height)
    }

    private func ruled(_ box: MenuBox, divider: Bool) -> MenuBox {
        divider ? .column([box, line.inset(x: 16, width: width)], gap: 0, width: width) : box
    }

    private var line: MenuBox {
        MenuBox(size: CGSize(width: inside, height: 1 / max(1, UITraitCollection.current.displayScale))) {
            let view = UIView()
            view.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.55)
            view.accessibilityElementsHidden = true
            return view
        }
    }

    /// The computer's sentence beside a warning triangle, with the computer's name in bold.
    private func problem(_ problem: PermissionRowPresentation.Problem) -> MenuBox {
        let font = PaperText.font(.footnote, category: category), bold = PaperText.font(.footnote, category: category, weight: .semibold)
        let icon = MenuBox.icon("exclamationmark.triangle", size: font.pointSize + 2, color: PaperPalette.amber)
        let textWidth = max(1, inside - icon.size.width - 8)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let sentence = NSMutableAttributedString(string: problem.spoken, attributes: [
            .font: font, .paragraphStyle: paragraph, .foregroundColor: PaperPalette.ink])
        if let computer = problem.computer {
            sentence.addAttribute(.font, value: bold, range: NSRange(location: 0, length: (computer as NSString).length + 1))
        }
        let size = sentence.boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size
        let text = MenuBox(size: CGSize(width: textWidth, height: ceil(size.height))) {
            let label = UILabel()
            label.numberOfLines = 0
            label.attributedText = sentence
            return label
        }
        // The triangle stands beside the first line.
        let below = max(0, (font.lineHeight - icon.size.height) / 2)
        return .positioned([(icon, CGPoint(x: 0, y: below)), (text.speaking(problem.language), CGPoint(x: icon.size.width + 8, y: 0))],
                           width: inside, height: max(text.size.height, below + icon.size.height))
    }
}
