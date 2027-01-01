import UIKit

@MainActor
package struct HiringLayout {
    package let width: CGFloat
    package let category: UIContentSizeCategory
    package let scale: CGFloat
    package let cardInset: CGFloat = 16
    package let leadingGap: CGFloat = 10
    package var inside: CGFloat { max(1, width - 2 * cardInset) }

    package func words(_ text: String, width: CGFloat, style: UIFont.TextStyle = .subheadline,
               weight: UIFont.Weight = .regular, color: UIColor = PaperPalette.ink, alignment: NSTextAlignment = .natural) -> MenuBox {
        .text(text, PaperText.font(style, category: category, weight: weight), color, width: width, alignment: alignment)
    }

    package func note(_ text: String, width: CGFloat? = nil, color: UIColor = PaperPalette.inkSoft) -> MenuBox {
        words(text, width: width ?? self.width, style: .caption1, color: color)
    }

    package func box(_ view: UIView, width: CGFloat, height: CGFloat) -> MenuBox {
        MenuBox(size: CGSize(width: width, height: height)) { view }
    }

    package func creature(_ image: UIImage?, side: CGFloat) -> MenuBox {
        MenuBox(size: CGSize(width: side, height: side)) {
            CreatureImageView(side: side, shape: .natural, image: image)
        }
    }

    package func chevron(_ symbol: String = "chevron.right") -> MenuBox {
        .icon(symbol, size: 10, weight: .semibold)
    }

    package func row(_ title: String, detail: String? = nil, leading: MenuBox? = nil, trailing: MenuBox? = nil) -> MenuBox {
        row(leading: leading, trailing: trailing) { available in
            .column([words(title, width: available, weight: .semibold)]
                    + (detail.map { [note($0, width: available)] } ?? []), gap: 3)
        }
    }

    package func row(leading: MenuBox? = nil, trailing: MenuBox? = nil, body: (CGFloat) -> MenuBox) -> MenuBox {
        let left = leading.map { $0.size.width + leadingGap } ?? 0
        let right = trailing.map { $0.size.width + leadingGap } ?? 0
        let content = body(max(1, inside - left - right))
        let height = max(content.size.height, leading?.size.height ?? 0, trailing?.size.height ?? 0)
        var pieces = [(content, CGPoint(x: left, y: (height - content.size.height) / 2))]
        if let leading { pieces.append((leading, CGPoint(x: 0, y: (height - leading.size.height) / 2))) }
        if let trailing {
            pieces.append((trailing, CGPoint(x: inside - trailing.size.width, y: (height - trailing.size.height) / 2)))
        }
        return .positioned(pieces, width: inside, height: height)
    }

    /// What something is, and at the right what it's set to. `opens` when a tap leads to a choice.
    package func fact(_ title: String, _ value: String, picture: MenuBox? = nil, caption: String? = nil, opens: Bool = false,
                      color: UIColor = PaperPalette.ink, fixedValue: Bool = false) -> MenuBox {
        let arrow = opens ? chevron() : nil
        let right = arrow.map { $0.size.width + leadingGap } ?? 0
        let side = picture.map { $0.size.width + 6 } ?? 0
        let room = inside - right
        let label = words(title, width: room, color: PaperPalette.inkSoft)
        let stacked = category.isAccessibilityCategory
        let valueRoom = max(1, stacked ? room - side : room - side - min(label.size.width, room / 2) - 14)
        let name: MenuBox
        if fixedValue {
            let font = PaperText.font(.subheadline, category: category, weight: .semibold)
            let lines = stacked ? 2 : 1
            let drawn = MenuBox.text(value, font, color, width: valueRoom, lines: lines, alignment: stacked ? .natural : .right)
            let firstLine = ceil(font.lineHeight * scale) / scale
            let pitch = font.pointSize >= 24 ? ceil(font.lineHeight) : firstLine
            let height = firstLine + CGFloat(lines - 1) * pitch
            name = .positioned([(drawn, CGPoint(x: 0, y: (height - drawn.size.height) / 2))], width: drawn.size.width, height: height)
        } else {
            name = words(value, width: valueRoom, weight: .semibold, color: color, alignment: stacked ? .natural : .right)
        }
        let note = caption.map { words($0, width: valueRoom + side, style: .caption1, color: PaperPalette.inkSoft, alignment: stacked ? .natural : .right) }
        let first = max(name.size.height, picture?.size.height ?? 0)
        var pieces: [(MenuBox, CGPoint)] = []
        var height: CGFloat
        if stacked {
            pieces.append((label, .zero))
            let top = label.size.height + 3
            if let picture { pieces.append((picture, CGPoint(x: 0, y: top + (first - picture.size.height) / 2))) }
            pieces.append((name, CGPoint(x: side, y: top + (first - name.size.height) / 2)))
            height = top + first
            if let note { pieces.append((note, CGPoint(x: 0, y: height + 3))); height += 3 + note.size.height }
        } else {
            let shortWidth = max(1, room - side - name.size.width - 14)
            let short = fixedValue
                ? MenuBox.text(title, PaperText.font(.subheadline, category: category), PaperPalette.inkSoft, width: shortWidth, lines: 1)
                : words(title, width: shortWidth, color: PaperPalette.inkSoft)
            let top = max(first, short.size.height)
            pieces = [(short, CGPoint(x: 0, y: (top - short.size.height) / 2)), (name, CGPoint(x: room - name.size.width, y: (top - name.size.height) / 2))]
            if let picture { pieces.append((picture, CGPoint(x: room - name.size.width - side, y: (top - picture.size.height) / 2))) }
            height = top
            if let note { pieces.append((note, CGPoint(x: room - note.size.width, y: height + 3))); height += 3 + note.size.height }
        }
        if let arrow { pieces.append((arrow, CGPoint(x: inside - arrow.size.width, y: (height - arrow.size.height) / 2))) }
        return .positioned(pieces, width: inside, height: height)
    }

    /// A row of a group without padding: its own padding belongs to it, so that a finger finds it over its whole height.
    package func touchRow(_ row: MenuBox) -> MenuBox {
        let padding = max(12, (44 - row.size.height) / 2)
        return row.inset(top: padding, bottom: padding, width: inside)
    }

    package func group(_ rows: [MenuBox], ruleStart: CGFloat? = nil, padded: Bool = true) -> MenuBox {
        var pieces: [MenuBox] = []
        for (index, row) in rows.enumerated() {
            pieces.append(row.inset(x: cardInset, top: !padded ? 0 : index == 0 ? 14 : 12,
                                     bottom: !padded ? 0 : index == rows.count - 1 ? 14 : 12, width: width))
            if let ruleStart, index < rows.count - 1 {
                let rule = MenuBox(size: CGSize(width: width - ruleStart, height: 1 / scale)) {
                    let line = UIView()
                    line.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.55)
                    return line
                }
                pieces.append(rule.inset(x: ruleStart, width: width))
            }
        }
        return .scrollGroup(pieces, width: width, top: 0, style: .paper)
    }

    package func section(_ title: String, _ rows: [MenuBox], footnote: String? = nil) -> MenuBox {
        .column([note(title), group(rows, ruleStart: cardInset)] + (footnote.map { [note($0)] } ?? []), gap: 6, width: width)
    }

    package struct Action {
        package let title: String
        package var kind: PaperButton.Kind = .quiet
        package var enabled = true
        package var symbol: String?
        package let perform: () -> Void

        package init(title: String, kind: PaperButton.Kind = .quiet, enabled: Bool = true, symbol: String? = nil, perform: @escaping () -> Void) {
            self.title = title
            self.kind = kind
            self.enabled = enabled
            self.symbol = symbol
            self.perform = perform
        }
    }

    package func button(_ title: String, perform: @escaping () -> Void) -> MenuBox {
        button(.init(title: title, perform: perform), width: width)
    }

    package func button(_ action: Action) -> MenuBox { button(action, width: width) }

    private func button(_ action: Action, width: CGFloat) -> MenuBox {
        let control = PaperButton(action.title, symbol: action.symbol, style: .init(kind: action.kind), action: action.perform)
        control.isEnabled = action.enabled
        control.traitOverrides.preferredContentSizeCategory = category
        return box(control, width: width, height: control.measuredSize(width: width, category: category).height)
    }

    package func actions(_ first: Action, _ second: Action) -> MenuBox {
        let stacked = category.isAccessibilityCategory
        let buttonWidth = stacked ? width : (width - 8) / 2
        let controls = [button(first, width: buttonWidth), button(second, width: buttonWidth)]
        return stacked ? .column(controls, gap: 8) : .line(controls, gap: 8)
    }

    package init(width: CGFloat, category: UIContentSizeCategory, scale: CGFloat) {
        self.width = width
        self.category = category
        self.scale = scale
    }
}
