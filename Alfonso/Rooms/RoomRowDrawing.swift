import UIKit

/// Prepared frames are the common source for a row's height and for drawing it.
/// `RoomRowDrawing` is built without views; only the cell installs its graphics.
struct RoomRowDrawing: @unchecked Sendable {
    enum Action: Equatable {
        case earlier, quote(UInt64), fold(UInt64), ask(String)
        case foldPending(RoomRowInput.ID)
        case agree(UInt64), report(UInt64)
    }

    enum Graphic {
        case group(fill: UIColor? = nil, border: UIColor? = nil, radius: CGFloat = 0)
        case label(NSAttributedString, lines: Int)
        case prose(NSAttributedString)
        case symbol(String, UIColor, CGFloat)
        case avatar(RoomAuthor)
        case spinner
        case horizontalScroll(CGFloat, indicator: Bool)
        case trouble(String, MessageTrouble)
    }

    var frame: CGRect
    var graphic: Graphic
    var children: [RoomRowDrawing] = []
    var action: Action?
    var accessibilityLabel: String?
    var isPostCard = false

    var width: CGFloat { frame.width }
    var height: CGFloat { frame.height }

    func at(_ x: CGFloat, _ y: CGFloat) -> Self {
        var copy = self
        copy.frame.origin = CGPoint(x: x, y: y)
        return copy
    }

    func accessible(_ label: String) -> Self {
        var copy = self
        copy.accessibilityLabel = label
        return copy
    }

    func button(_ action: Action) -> Self {
        var copy = self
        copy.action = action
        return copy
    }

    static func group(_ size: CGSize, _ children: [Self], fill: UIColor? = nil,
                      border: UIColor? = nil, radius: CGFloat = 0) -> Self {
        Self(frame: CGRect(origin: .zero, size: size), graphic: .group(fill: fill, border: border, radius: radius),
            children: children)
    }
}

/// A scratch TextKit stack without a view. The cell's selectable views use the
/// same zero-inset TextKit 1 configuration; the scratch stack never has a window.
final class RoomRowTextMeter {
    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let container = NSTextContainer(size: .zero)

    init() {
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
    }

    func size(_ text: NSAttributedString, width: CGFloat, lines: Int = 0, rounds: Bool = true) -> CGSize {
        guard text.length > 0 else { return .zero }
        container.maximumNumberOfLines = lines
        container.lineBreakMode = lines > 0 ? .byTruncatingTail : .byWordWrapping
        container.size = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
        storage.setAttributedString(text)
        layout.ensureLayout(for: container)
        var usedWidth: CGFloat = 0
        let glyphs = layout.glyphRange(for: container)
        layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
            usedWidth = max(usedWidth, used.width)
        }
        let usedHeight = layout.usedRect(for: container).height
        let extraHeight = layout.extraLineFragmentTextContainer === container ? layout.extraLineFragmentRect.maxY : 0
        let height = max(usedHeight, extraHeight)
        return CGSize(width: min(width, rounds ? ceil(usedWidth) : usedWidth), height: rounds ? ceil(height) : height)
    }
}

extension RoomRowDrawing {
    static func verified(_ entry: RoomRowInput.Verified, width: CGFloat) -> Self {
        RoomRowBuilder().verified(entry, width: width)
    }
}

struct PreparedRoomRow: @unchecked Sendable {
    let input: RoomRowInput
    let width: CGFloat
    let category: UIContentSizeCategory
    let drawing: RoomRowDrawing

    static func height(for row: RoomRowInput, width: CGFloat) -> CGFloat {
        RoomRowBuilder().drawing(for: row, width: width).height
    }

    static func prepare(_ inputs: [RoomRowInput], width: CGFloat, category: UIContentSizeCategory,
                        retaining cache: [RoomRowInput.ID: Self]) -> [Self] {
        let builder = RoomRowBuilder(category: category)
        return inputs.compactMap { input in
            guard !Task.isCancelled else { return nil }
            if let old = cache[input.id], old.width == width, old.category == category, old.input == input { return old }
            return Self(input: input, width: width, category: category, drawing: builder.drawing(for: input, width: width))
        }
    }
}

private final class RoomRowBuilder {
    typealias Draw = RoomRowDrawing
    typealias Ink = AgentPagePalette.UIColors
    private let meter = RoomRowTextMeter()
    private let category: UIContentSizeCategory
    private static let side: CGFloat = 14
    private static let postFont = RoomStyle.prose.font
    private static let author = rounded(13.5, weight: .semibold)
    private static let line = rounded(12.5, weight: .medium)
    private static let meta = rounded(12, weight: .medium, digits: true)
    private static let smallBold = rounded(12, weight: .semibold)
    /// A member's picture beside its name inside a line of text.
    private static let inlineAvatar: CGFloat = 16
    private static let mineFill = RoomStyle.mineFillUIColor

    init(category: UIContentSizeCategory = .large) { self.category = category }

    private func preferredSize(_ style: UIFont.TextStyle) -> CGFloat {
        UIFont.preferredFont(forTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: category)).pointSize
    }

    private static func rounded(_ size: CGFloat, weight: UIFont.Weight, digits: Bool = false) -> UIFont {
        let base = digits ? UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            : UIFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }

    func drawing(for row: RoomRowInput, width: CGFloat) -> Draw {
        let inside = max(1, width - Self.side * 2)
        let content: Draw
        switch row.content {
        case let .cover(title, subtitle, meeting, tint, members):
            content = cover(title: title, subtitle: subtitle, meeting: meeting, tint: tint, members: members, width: inside)
        case .olderMarker:
            content = Draw.group(CGSize(width: inside, height: 1), [])
        case .earlier(let loading):
            content = earlier(loading: loading, width: inside)
        case .day(let day, let today):
            let caption = label(RoomWording.day(day, now: today), font: Self.meta, color: Ink.inkSoft, width: inside - 20)
            let capsule = box(caption, insets: (10, 4), fill: Ink.hairline.withAlphaComponent(0.7), radius: 30)
            content = place(capsule, width: inside, top: 18, bottom: 2)
        case .post(let post):
            content = self.post(post, id: row.id, width: inside)
        case let .quiet(text, symbol):
            let space = max(1, inside - 48 - (symbol == nil ? 0 : 20))
            let caption = label(text, font: Self.line, color: Ink.inkFaint, width: space, lines: 3, alignment: .center)
            let line = symbol.map { pair(icon($0, color: Ink.inkFaint, pointSize: 12.5, side: 14), caption, gap: 6) } ?? caption
            content = place(line, width: inside, top: 12, bottom: 0)
        }
        return Draw.group(CGSize(width: width, height: content.height), [content.at(Self.side, 0)])
    }

    private func label(_ string: String, font: UIFont, color: UIColor, width: CGFloat,
                       lines: Int = 0, alignment: NSTextAlignment = .natural) -> Draw {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        let text = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        return label(text, width: width, lines: lines)
    }

    private func label(_ text: NSAttributedString, width: CGFloat, lines: Int = 0) -> Draw {
        Draw(frame: CGRect(origin: .zero, size: meter.size(text, width: max(1, width), lines: lines)),
             graphic: .label(text, lines: lines))
    }

    fileprivate func prose(_ text: NSAttributedString, width: CGFloat, style: MarkdownProseStyle) -> Draw {
        var size = meter.size(text, width: max(1, width), rounds: style.isRoom)
        // Keep a passage with a chip at the full offered width, even when
        // its wrapped lines leave space at their ends.
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if style.isRoom, value is DeferredMentionChip {
                size.width = max(1, width)
                stop.pointee = true
            }
        }
        return Draw(frame: CGRect(origin: .zero, size: size), graphic: .prose(text))
    }

    private func icon(_ name: String, color: UIColor, pointSize: CGFloat, side: CGFloat? = nil) -> Draw {
        let side = side ?? ceil(pointSize + 2)
        return Draw(frame: CGRect(x: 0, y: 0, width: side, height: side), graphic: .symbol(name, color, pointSize))
    }

    private func bar(_ color: UIColor, width: CGFloat, height: CGFloat, radius: CGFloat = 0) -> Draw {
        Draw.group(CGSize(width: width, height: height), [], fill: color, radius: radius)
    }

    private func place(_ item: Draw, width: CGFloat, top: CGFloat, bottom: CGFloat, trailing: Bool = false) -> Draw {
        let x = trailing ? width - item.width : (width - item.width) / 2
        return Draw.group(CGSize(width: width, height: top + item.height + bottom), [item.at(x, top)])
    }

    private func box(_ item: Draw, insets: (CGFloat, CGFloat), fill: UIColor?, border: UIColor? = nil,
                     radius: CGFloat = 0) -> Draw {
        let (side, top) = insets
        return Draw.group(CGSize(width: item.width + 2 * side, height: item.height + 2 * top),
            [item.at(side, top)], fill: fill, border: border, radius: radius)
    }

    private func stack(_ items: [Draw], gap: CGFloat, width fixedWidth: CGFloat? = nil, center: Bool = false) -> Draw {
        let width = fixedWidth ?? items.map(\.width).max() ?? 0
        var y: CGFloat = 0
        var laidOut: [Draw] = []
        for item in items {
            if !laidOut.isEmpty { y += gap }
            laidOut.append(item.at(center ? (width - item.width) / 2 : 0, y))
            y += item.height
        }
        return Draw.group(CGSize(width: width, height: y), laidOut)
    }

    private func pair(_ first: Draw, _ second: Draw, gap: CGFloat) -> Draw {
        let height = max(first.height, second.height)
        return Draw.group(CGSize(width: first.width + gap + second.width, height: height),
            [first.at(0, (height - first.height) / 2), second.at(first.width + gap, (height - second.height) / 2)])
    }

    private func avatar(_ author: RoomAuthor, size: CGFloat) -> Draw {
        Draw(frame: CGRect(x: 0, y: 0, width: size, height: size), graphic: .avatar(author))
    }

    private func cover(title: String, subtitle: String, meeting: Bool, tint: CreatureTint,
                       members: [RoomAuthor], width: CGFloat) -> Draw {
        let accent = tint.accentColor
        let glyph = meeting ? icon("person.2.fill", color: accent, pointSize: 20)
            : label("#", font: Self.rounded(28, weight: .bold), color: accent, width: 56)
        let badge = Draw.group(CGSize(width: 56, height: 56), [glyph.at((56 - glyph.width) / 2, (56 - glyph.height) / 2)],
            fill: tint.washColor, border: accent.withAlphaComponent(0.22), radius: 28)
        let titleBase = UIFont.systemFont(ofSize: 25, weight: .semibold)
        let titleFont = titleBase.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: 25) } ?? titleBase
        var parts = [badge, label(title, font: titleFont, color: Ink.ink, width: width, alignment: .center),
            label(subtitle, font: Self.meta, color: Ink.inkSoft, width: width, alignment: .center)]
        if !members.isEmpty {
            let faces = members.enumerated().map { index, member in avatar(member, size: 30).at(CGFloat(index) * 22, 0) }
            parts.append(Draw.group(CGSize(width: CGFloat(members.count) * 22 + 8, height: 30), faces))
        }
        return place(stack(parts, gap: 10, center: true), width: width, top: 20, bottom: 8)
    }

    private func earlier(loading: Bool, width: CGFloat) -> Draw {
        let spinner = Draw(frame: CGRect(x: 0, y: 0, width: 16, height: 16), graphic: .spinner)
        let mark = loading ? spinner : icon("arrow.up", color: Ink.inkSoft, pointSize: 12.5)
        let title = label(String(localized: .Rooms.roomEarlier), font: Self.line, color: Ink.inkSoft, width: width - 50)
        let capsule = box(pair(mark, title, gap: 6), insets: (12, 7), fill: Ink.card, border: Ink.hairline, radius: 30)
        let item = loading ? capsule.accessible(String(localized: .Rooms.roomEarlier)) : capsule.accessible(String(localized: .Rooms.roomEarlier)).button(.earlier)
        return place(item, width: width, top: 4, bottom: 0)
    }

    private func post(_ post: RoomRowInput.Post, id: RoomRowInput.ID, width: CGFloat) -> Draw {
        let side: CGFloat = 44
        let top: CGFloat = post.startsRun ? 14 : 6
        let bodyWidth = max(1, width - side - 26)
        let accent = post.author.tint.accentColor
        let blocks = MarkdownBlock.parse(TextReferenceLinks.markdown(post.body, project: post.project, ids: true))
        let fold = RoomTranscriptLayout.folded(blocks)
        let shown = post.unfolded || !fold.foldedAway ? blocks : fold.shown
        let measurements = post.body.contains("|") ? MarkdownBlock.parse(post.body) : []
        var parts: [Draw] = []
        if let quote = post.quote { parts.append(reply(quote, width: bodyWidth)) }
        let proseBlocks = markdown(shown, measuring: measurements, mentions: post.mentions, width: bodyWidth, style: .room)
        if !proseBlocks.isEmpty { parts.append(stack(proseBlocks, gap: 6)) }
        if fold.foldedAway {
            let title = post.unfolded ? String(localized: .Rooms.postFold) : String(localized: .Rooms.postUnfold)
            let action: Draw.Action = if case .post(let sequence) = id { .fold(sequence) } else { .foldPending(id) }
            parts.append(label(title, font: Self.line, color: post.mine ? Ink.inkSoft : accent, width: bodyWidth)
                .accessible(title).button(action))
        }
        parts += post.verified.map { verified($0, width: bodyWidth) }
        if !post.reactions.isEmpty || !post.notes.isEmpty { parts.append(reactions(post, width: bodyWidth)) }
        var card = box(stack(parts, gap: 8), insets: (13, 11), fill: post.mine ? Self.mineFill : Ink.card,
            border: Ink.hairline, radius: 16)
        card.isPostCard = post.seq != nil
        let footer: String? = if let pending = post.pending, pending.trouble == nil { pending.statusLine }
            else { post.time.map { SentenceValues().time($0) } }
        let time = footer.map { label($0, font: Self.meta, color: Ink.inkFaint, width: bodyWidth) }
        let lane = width - side
        if post.mine {
            var children = [card.at(width - card.width, top)]
            var height = top + card.height
            if let pending = post.pending, let trouble = pending.trouble {
                let side = SendProblemMarkButton.side
                let frame = CGRect(x: width - card.width - side - 6, y: top + max(0, (card.height - side) / 2),
                                   width: side, height: side)
                children.append(Draw(frame: frame, graphic: .trouble(pending.id, trouble)))
            }
            if let time {
                children.append(time.at(width - time.width, height + 6))
                height += 6 + time.height
            }
            return Draw.group(CGSize(width: width, height: height), children)
        }
        var children: [Draw] = []
        var y = top
        if post.startsRun {
            children.append(avatar(post.author, size: 34).at(0, y))
            let name = label(post.author.name, font: Self.author, color: accent,
                width: lane - (time.map { $0.width + 6 } ?? 0), lines: 1)
            let header = time.map { pair(name, $0, gap: 6) } ?? name
            children.append(header.at(side, y))
            y += header.height + 6
        }
        children.append(card.at(side, y))
        return Draw.group(CGSize(width: width, height: max(y + card.height, post.startsRun ? top + 34 : 0)), children)
    }

    private func reply(_ quote: RoomRowInput.Quote, width: CGFloat) -> Draw {
        switch quote {
        case .earlier:
            return pair(icon("arrowshape.turn.up.left", color: Ink.inkFaint, pointSize: 12),
                label(String(localized: .Rooms.roomAnswersEarlier), font: Self.meta, color: Ink.inkFaint, width: width - 20), gap: 6)
        case let .held(sequence, author, excerpt):
            let accent = author.tint.accentColor
            let name = author.name
            let heading = pair(avatar(author, size: Self.inlineAvatar),
                label(name, font: Self.smallBold, color: accent, width: width - 11 - Self.inlineAvatar - 5), gap: 5)
            let quoted = stack([heading,
                label(excerpt, font: .systemFont(ofSize: 13), color: Ink.inkSoft, width: width - 11, lines: 2)], gap: 1)
            let line = bar(accent.withAlphaComponent(0.7), width: 3, height: quoted.height, radius: 1.5)
            return pair(line, quoted, gap: 8).accessible(String(localized: author.isCalledYou ? .Rooms.replyToReadersPost : .Rooms.replyToPost(name: name))).button(.quote(sequence))
        }
    }

    func verified(_ entry: RoomRowInput.Verified, width: CGFloat) -> Draw {
        let space = width - 24
        let words = entry.words
        let name = entry.person.isCalledYou ? nil : entry.person.name
        var heading = label(words.attribution(personName: name), font: Self.meta, color: Ink.inkSoft,
            width: space - (entry.askID == nil ? 0 : 17))
        if entry.askID != nil { heading = pair(heading, icon("chevron.right", color: Ink.inkFaint, pointSize: 9), gap: 6) }
        func question(_ text: String) -> Draw { label(text, font: Self.line, color: Ink.inkSoft, width: space, lines: 2) }
        func spoken(_ text: String) -> Draw { label(text, font: Self.postFont, color: Ink.ink, width: space) }
        let body: [Draw] = switch words {
        case .ask(let ask): [heading, question(ask.question), spoken(ask.answer)]
        case .clarification(let clarification): [heading, spoken(clarification.text), question(clarification.question)]
        case .userMessage(let message): [heading, spoken(message.text)]
        }
        let text = stack(body, gap: 6, width: space)
        let size = CGSize(width: width, height: text.height + 20)
        let stripe = bar(entry.person.tint.accentColor, width: 2, height: size.height)
        let card = Draw.group(size, [text.at(12, 10), stripe], fill: Self.mineFill, border: Ink.hairline, radius: 10)
            .accessible(words.accessibilityLabel(personName: name))
        return entry.askID.map { card.button(.ask($0)) } ?? card
    }

    private func reactions(_ post: RoomRowInput.Post, width: CGFloat) -> Draw {
        let chipCount = CGFloat(max(1, post.reactions.count))
        let space = (width - (chipCount - 1) * 6) / chipCount
        var chips: [Draw] = []
        var x: CGFloat = 0
        for reaction in post.reactions {
            let icon = icon(reaction.symbol, color: Ink.inkSoft, pointSize: 12)
            let name = label(reaction.names, font: Self.smallBold, color: Ink.inkSoft,
                width: space - 16 - icon.width - 6)
            let chip = box(pair(icon, name, gap: 6), insets: (8, 4), fill: Ink.paper, border: Ink.hairline, radius: 30)
                .accessible(reaction.spoken)
            chips.append(chip.at(x, 0))
            x += chip.width + 6
        }
        let notes = post.notes.map { note in
            let text = NSMutableAttributedString(string: note.author.name + ": ",
                attributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: Ink.inkSoft])
            text.append(NSAttributedString(string: note.text,
                attributes: [.font: UIFont.systemFont(ofSize: 13), .foregroundColor: Ink.inkSoft]))
            let line = label(text, width: width - Self.inlineAvatar - 5, lines: 3)
            let height = max(line.height, Self.inlineAvatar)
            return Draw.group(CGSize(width: width, height: height),
                [avatar(note.author, size: Self.inlineAvatar).at(0, 0), line.at(Self.inlineAvatar + 5, 0)])
        }
        let row = Draw.group(CGSize(width: max(0, x - 6), height: chips.map(\.height).max() ?? 0), chips)
        return stack((chips.isEmpty ? [] : [row]) + notes, gap: 6)
    }

    fileprivate func markdown(_ blocks: [MarkdownBlock], measuring originals: [MarkdownBlock],
                              mentions: MentionDisplaySnapshot, width: CGFloat, style: MarkdownProseStyle) -> [Draw] {
        var drawn: [Draw] = []
        var phrases: [NSAttributedString] = []
        func flush() {
            guard let first = phrases.first else { return }
            if phrases.count == 1 {
                drawn.append(prose(first, width: width, style: style))
            } else {
                let passage = NSMutableAttributedString()
                for (index, phrase) in phrases.enumerated() where phrase.length > 0 {
                    let paragraph = NSMutableAttributedString(attributedString: phrase)
                    if index < phrases.count - 1 {
                        let last = (paragraph.string as NSString).paragraphRange(for: NSRange(location: paragraph.length - 1, length: 1))
                        MarkdownAttributedText.applyParagraphSpacing(6, to: paragraph, range: last)
                        var attributes = paragraph.attributes(at: paragraph.length - 1, effectiveRange: nil)
                        attributes[.attachment] = nil
                        attributes[.link] = nil
                        paragraph.append(NSAttributedString(string: "\n", attributes: attributes))
                    }
                    passage.append(paragraph)
                }
                drawn.append(prose(passage, width: width, style: style))
            }
            phrases.removeAll(keepingCapacity: true)
        }
        for (index, block) in blocks.enumerated() {
            switch block {
            case .paragraph(let text):
                phrases.append(attributed(text, style: style.prose, mentions: mentions, allowsLinks: style.allowsLinks))
            case .heading(let level, let text):
                phrases.append(attributed(text, style: style.prose.heading(level), mentions: mentions, allowsLinks: style.allowsLinks))
            default:
                flush()
                let original = originals.indices.contains(index) ? originals[index] : nil
                drawn.append(markdown(block, measuring: original, mentions: mentions, width: width, style: style))
            }
            if !style.isRoom { flush() }
        }
        flush()
        return drawn
    }

    private func attributed(_ text: String, style: ProseStyle, mentions: MentionDisplaySnapshot, allowsLinks: Bool) -> NSAttributedString {
        // The inline parser draws link labels and image descriptions as words, without creating an attachment or action.
        MarkdownAttributedText.inline(text, font: style.font, lineSpacing: style.lineSpacing,
            keepingLinks: allowsLinks, mentions: allowsLinks ? mentions : .init(), color: style.color,
            linkColor: style.linkColor, underlineLinks: allowsLinks, preservingBaseFont: true, deferMentionImages: true)
    }

    private func markdown(_ block: MarkdownBlock, measuring original: MarkdownBlock?, mentions: MentionDisplaySnapshot,
                           width: CGFloat, style: MarkdownProseStyle) -> Draw {
        func inline(_ text: String, _ proseStyle: ProseStyle? = nil, width: CGFloat) -> Draw {
            prose(attributed(text, style: proseStyle ?? style.prose, mentions: mentions, allowsLinks: style.allowsLinks),
                  width: width, style: style)
        }
        switch block {
        case .paragraph(let text):
            return inline(text, width: width)
        case let .heading(level, text):
            return inline(text, style.prose.heading(level), width: width)
        case .quote(let text):
            let quoted = inline(text, style.prose.quote(), width: width - 11)
            return pair(bar(UIColor.secondaryLabel.withAlphaComponent(0.4), width: 3, height: quoted.height), quoted, gap: 8)
        case .bullet(let list), .numbered(let list):
            let runs = list.tightRuns.map { run in
                let lines = run.map { index in
                    let marker = label(list.marker(at: index), font: style.prose.font, color: style.prose.quote().color, width: width)
                    let margin = max(marker.width, 14) + 6
                    let body = inline(list.items[index], width: width - margin)
                    return Draw.group(CGSize(width: width, height: max(marker.height, body.height)),
                        [marker.at(margin - 6 - marker.width, 0), body.at(margin, 0)])
                }
                return stack(lines, gap: 3)
            }
            return stack(runs, gap: 6)
        case .code(let code, _):
            let font = UIFont.monospacedSystemFont(ofSize: preferredSize(.footnote), weight: .regular)
            let content = prose(NSAttributedString(string: code,
                 attributes: [.font: font, .foregroundColor: style.prose.color]), width: 100_000, style: style)
            let viewport = Draw(frame: CGRect(x: 0, y: 0, width: min(max(1, width - 16), content.width), height: content.height),
                graphic: .horizontalScroll(content.width, indicator: false), children: [content])
            return box(viewport, insets: (8, 8), fill: UIColor.secondaryLabel.withAlphaComponent(0.12), radius: 6)
        case .table(let header, let rows, let alignments):
            let source: ([String], [[String]]) = if case let .table(header, rows, _)? = original { (header, rows) }
                else { (header, rows) }
            return table(header: header, rows: rows, alignment: alignments, measuring: source, width: width, style: style)
        case .rule:
            return Draw.group(CGSize(width: width, height: 5), [bar(Ink.hairline, width: width, height: 1).at(0, 2)])
        }
    }

    private func table(header: [String], rows: [[String]], alignment: [MarkdownTableAlignment],
                        measuring source: ([String], [[String]]), width: CGFloat, style: MarkdownProseStyle) -> Draw {
        let gap: CGFloat = 14
        let measurementFont = UIFont.systemFont(ofSize: preferredSize(.body), weight: .semibold)
        func textWidth(_ value: String) -> CGFloat { (value as NSString).size(withAttributes: [.font: measurementFont]).width }
        let natural = MarkdownTableLayout.columnWidths(header: source.0, rows: source.1) { value, _ in textWidth(value) }
        let minimum = MarkdownTableLayout.minimumWidths(header: source.0, rows: source.1, natural: natural, measure: textWidth)
        let fitted = MarkdownTableLayout.fitted(natural: natural, minimums: minimum, available: width, spacing: gap)
        let columns = fitted ?? natural
        let tableWidth = columns.reduce(0, +) + CGFloat(max(0, columns.count - 1)) * gap
        var tableRows: [Draw] = []
        for (index, row) in ([header] + rows).enumerated() {
            var x: CGFloat = 0
            let font = index != 0 ? style.prose.font : style.isRoom
                ? UIFont.systemFont(ofSize: style.prose.font.pointSize, weight: .semibold) : style.prose.font.proseWeight(.semibold)
            let cells = columns.enumerated().map { column, columnWidth -> Draw in
                let source = row.indices.contains(column) ? row[column] : ""
                let text = MarkdownAttributedText.inline(source, font: font, lineSpacing: 0, keepingLinks: style.allowsLinks,
                     color: style.prose.color, underlineLinks: style.allowsLinks, preservingBaseFont: true)
                 let view = prose(text, width: columnWidth, style: style)
                let offset: CGFloat = switch alignment.indices.contains(column) ? alignment[column] : .unspecified {
                case .center: (columnWidth - view.width) / 2
                case .trailing: columnWidth - view.width
                case .unspecified, .leading: 0
                }
                defer { x += columnWidth + gap }
                return view.at(x + offset, 0)
            }
            let height = max(44, cells.map(\.height).max() ?? 0)
            tableRows.append(Draw.group(CGSize(width: tableWidth, height: height),
                cells.map { $0.at($0.frame.minX, (height - $0.height) / 2) }))
            if index < rows.count { tableRows.append(bar(Ink.hairline, width: tableWidth, height: 1)) }
        }
        let drawn = stack(tableRows, gap: 0)
        if fitted != nil { return drawn }
        return Draw(frame: CGRect(x: 0, y: 0, width: width, height: drawn.height),
            graphic: .horizontalScroll(tableWidth, indicator: true), children: [drawn])
    }
}

/// The room and standalone prose share block measurement and drawing.
enum RoomMarkdownDrawing {
    static func blocks(_ blocks: [MarkdownBlock], measuring originals: [MarkdownBlock], mentions: MentionDisplaySnapshot,
                       width: CGFloat, category: UIContentSizeCategory, style: MarkdownProseStyle) -> [RoomRowDrawing] {
        RoomRowBuilder(category: category).markdown(blocks, measuring: originals, mentions: mentions, width: width, style: style)
    }

    static func attributed(_ text: NSAttributedString, width: CGFloat, style: MarkdownProseStyle) -> RoomRowDrawing {
        RoomRowBuilder().prose(text, width: width, style: style)
    }
}
