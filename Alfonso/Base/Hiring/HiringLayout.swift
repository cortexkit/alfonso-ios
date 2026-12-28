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
               weight: UIFont.Weight = .regular, color: UIColor = PaperPalette.ink) -> MenuBox {
        .text(text, PaperText.font(style, category: category, weight: weight), color, width: width)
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

    package func group(_ rows: [MenuBox], ruleStart: CGFloat? = nil) -> MenuBox {
        var pieces: [MenuBox] = []
        for (index, row) in rows.enumerated() {
            pieces.append(row.inset(x: cardInset, top: index == 0 ? 14 : 12,
                                     bottom: index == rows.count - 1 ? 14 : 12, width: width))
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
        package let perform: () -> Void

        package init(title: String, kind: PaperButton.Kind = .quiet, enabled: Bool = true, perform: @escaping () -> Void) {
            self.title = title
            self.kind = kind
            self.enabled = enabled
            self.perform = perform
        }
    }

    package func button(_ title: String, perform: @escaping () -> Void) -> MenuBox {
        button(.init(title: title, perform: perform), width: width)
    }

    private func button(_ action: Action, width: CGFloat) -> MenuBox {
        let control = PaperButton(action.title, style: .init(kind: action.kind), action: action.perform)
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
