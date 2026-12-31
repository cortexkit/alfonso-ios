import SignedKit
import UIKit

@MainActor
struct ComputerDevicesLayout {
    typealias Rules = DeviceRules
    typealias Press = (UInt64, ComputerDevicesVisit.Row) -> Void

    let width: CGFloat
    let category: UIContentSizeCategory
    let now: Date

    private var inner: CGFloat { max(1, width - 32) }
    private var title: UIFont { PaperText.font(.subheadline, category: category, weight: .semibold, design: .rounded) }
    private var detail: UIFont { PaperText.font(.footnote, category: category) }
    private var formatter: CauseText { CauseText(now: now) }

    func boxes(_ section: Rules.Section, pending: ComputerDevicesVisit.Row?, outcome: SharedSentence?,
               press: @escaping Press) -> [MenuBox] {
        var boxes = [MenuBox.section(formatter.string(section.title), width: width, category: category, scales: true, header: true)
            .speaking(section.title.language)]
        var rows: [MenuBox] = []
        if let rename = section.rename {
            let id = ComputerDevicesVisit.Row.rename
            rows.append(row(icon: nil, button: button(rename.button, row: id, pending: pending, press: press), why: rename.why) { width in
                let name = rename.name.map { MenuBox.text($0, title, PaperPalette.ink, width: width) }
                    ?? text(rename.noName, font: title, color: PaperPalette.ink, width: width)
                return .column([small(rename.label, width: width), name] + (rename.main.map { [small($0, width: width)] } ?? []), gap: 2, width: width)
            })
        }
        for device in section.rows {
            let id = ComputerDevicesVisit.Row.device(device.id)
            let icon: String = switch device.icon {
            case .computer: "desktopcomputer"
            case .phone: "iphone"
            case .unknown: "questionmark.circle"
            }
            rows.append(row(icon: icon, button: button(device.button, row: id, pending: pending, destructive: true, press: press),
                            why: device.why) { width in
                var words = [text(device.name, font: title, color: PaperPalette.ink, width: width)]
                if !device.details.isEmpty {
                    let line = device.details.map(formatter.string).joined(separator: " · ")
                    words.append(MenuBox.text(line, detail, PaperPalette.inkSoft, width: width, bodyLeading: true)
                        .speaking(device.details.first?.language))
                }
                return .column(words, gap: 3, width: width)
            })
        }
        for link in section.links {
            let id = ComputerDevicesVisit.Row.pair(link.left, link.right)
            rows.append(row(icon: nil, button: button(link.button, row: id, pending: pending, press: press), why: link.why) {
                text(link.text, font: title, color: PaperPalette.ink, width: $0)
            })
        }
        if !rows.isEmpty {
            let separated = rows.enumerated().flatMap { index, row in index == 0 ? [row] : [hairline(), row] }
            boxes.append(MenuBox.column(separated, gap: 0, width: inner)
                .inset(x: 16, top: 4, bottom: 4, width: width).card(.warm(radius: 18)))
        }
        let lines = ([outcome].compactMap { $0 } + section.lines).map { small($0, width: width) }
        if !lines.isEmpty { boxes.append(.column(lines, gap: 6, width: width)) }
        return boxes
    }

    private func small(_ sentence: SharedSentence, width: CGFloat) -> MenuBox {
        text(sentence, font: detail, color: PaperPalette.inkSoft, width: width, bodyLeading: true)
    }

    private func text(_ sentence: SharedSentence, font: UIFont, color: UIColor, width: CGFloat, bodyLeading: Bool = false) -> MenuBox {
        MenuBox.text(formatter.string(sentence), font, color, width: width, bodyLeading: bodyLeading).speaking(sentence.language)
    }

    private static let icons = ["desktopcomputer", "iphone", "questionmark.circle"]

    private func row(icon: String?, button: MenuBox?, why: SharedSentence?, words: (CGFloat) -> MenuBox) -> MenuBox {
        let image = icon.map { MenuBox.icon($0, size: title.pointSize, color: PaperPalette.inkSoft) }
        // The icons differ in width, and the names stand below each other.
        let column = image == nil ? 0 : Self.icons.map { MenuBox.icon($0, size: title.pointSize).size.width }.max() ?? 0
        let leading = image == nil ? 0 : column + 10
        let stacked = category.isAccessibilityCategory
        let trailing = stacked ? 0 : (button.map { $0.size.width + 10 } ?? 0)
        let textWidth = max(1, inner - leading - trailing)
        let label = words(textWidth)
        let contentHeight = max(label.size.height, image?.size.height ?? 0, stacked ? 0 : button?.size.height ?? 0)
        var pieces = [(label, CGPoint(x: leading, y: (contentHeight - label.size.height) / 2))]
        if let image { pieces.append((image, CGPoint(x: (column - image.size.width) / 2, y: (contentHeight - image.size.height) / 2))) }
        var height = contentHeight
        if let button {
            let top = stacked ? contentHeight + 6 : (contentHeight - button.size.height) / 2
            pieces.append((button, CGPoint(x: inner - button.size.width, y: top)))
            height = max(height, top + button.size.height)
        }
        if let why {
            let reason = small(why, width: inner - leading)
            pieces.append((reason, CGPoint(x: leading, y: height + 4)))
            height += reason.size.height + 4
        }
        return MenuBox.positioned(pieces, width: inner, height: height).inset(top: 8, bottom: 8)
    }

    private func button(_ control: Rules.Button?, row: ComputerDevicesVisit.Row, pending: ComputerDevicesVisit.Row?,
                        destructive: Bool = false, press: @escaping Press) -> MenuBox? {
        guard let control else { return nil }
        let style = PaperButton.Style(kind: destructive ? .danger : .quiet, compact: true)
        let label = formatter.string(control.label)
        let limit = category.isAccessibilityCategory ? inner : inner * 0.47
        let words = MenuBox.text(label, title, PaperPalette.ink, width: limit, lines: 1)
        let side = min(limit, max(44, words.size.width + style.horizontal * 2 + 4))
        let height = max(44, PaperButton.height(for: label, width: side, category: category, style: style))
        return MenuBox(size: CGSize(width: side, height: height)) {
            let button = PaperButton(label, style: style) { if let key = control.key { press(key, row) } }
            button.isEnabled = control.key != nil || pending == row
            button.isWorking = pending == row
            button.accessibilityLanguage = control.label.language
            return button
        }
    }

    private func hairline() -> MenuBox {
        MenuBox(size: CGSize(width: inner, height: PaperBorder.hairline.width)) {
            let view = UIView()
            view.backgroundColor = PaperPalette.hairline
            view.accessibilityElementsHidden = true
            return view
        }
    }

    static func prompt(_ question: Rules.Question) -> PaperConfirmationContent.Prompt {
        let formatter = CauseText()
        return .init(title: formatter.string(question.title), message: question.texts.map(formatter.string).joined(separator: "\n\n"),
                     confirmTitle: formatter.string(question.yes), cancelTitle: formatter.string(question.no), multilineTextSpacing: 1.8)
    }
}

/// A name is submitted exactly as typed. The shared rules decide which names work.
final class ComputerRenameSheet: UIViewController, UITextFieldDelegate {
    private let words: DeviceRules.Rename
    private let submit: (String) -> Void
    private let scroll = UIScrollView()
    private let field = UITextField()
    private var measuredHeight: CGFloat = 270
    private lazy var save = PaperButton(CauseText().string(words.save), style: .init(kind: .primary)) { [weak self] in self?.saveName() }
    private lazy var cancel = PaperButton(CauseText().string(words.cancel)) { [weak self] in self?.dismiss(animated: true) }
    private lazy var titleLabel = PaperText.label(CauseText().string(words.ask), header: true)
    private lazy var explanation = PaperText.label(CauseText().string(words.text), color: PaperPalette.inkSoft)

    init(_ words: DeviceRules.Rename, submit: @escaping (String) -> Void) {
        self.words = words
        self.submit = submit
        super.init(nibName: nil, bundle: nil)
        PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { [weak self] in self?.measuredHeight ?? 270 }])
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(scroll)
        let elements: [UIView] = [titleLabel, field, explanation, save, cancel]
        for element in elements { scroll.addSubview(element) }
        titleLabel.numberOfLines = 0
        explanation.numberOfLines = 0
        field.borderStyle = .roundedRect
        field.text = words.name
        field.accessibilityLabel = CauseText().string(words.label)
        field.delegate = self
        field.returnKeyType = .done
        field.addAction(UIAction { [weak self] _ in self?.nameChanged() }, for: .editingChanged)
        nameChanged()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (sheet: Self, _) in sheet.view.setNeedsLayout() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        field.becomeFirstResponder()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.frame = view.safeAreaLayoutGuide.layoutFrame
        let width = max(1, scroll.bounds.width - 40)
        let category = traitCollection.preferredContentSizeCategory
        titleLabel.font = PaperSheetStyle.titleFont(category)
        explanation.font = PaperText.font(.subheadline, category: category)
        field.font = PaperText.font(.body, category: category)
        var top: CGFloat = 20
        func place(_ element: UIView, _ height: CGFloat) {
            element.frame = CGRect(x: 20, y: top, width: width, height: height)
            top += height + 12
        }
        let limit = CGSize(width: width, height: .greatestFiniteMagnitude)
        place(titleLabel, titleLabel.sizeThatFits(limit).height.rounded(.up))
        place(field, max(44, (field.font?.lineHeight ?? 20) + 18))
        place(explanation, explanation.sizeThatFits(limit).height.rounded(.up))
        place(save, PaperButton.height(for: save.title, width: width, category: category, style: save.style))
        place(cancel, PaperButton.height(for: cancel.title, width: width, category: category, style: cancel.style))
        scroll.contentSize = CGSize(width: scroll.bounds.width, height: top)
        if measuredHeight != top {
            measuredHeight = top
            sheetPresentationController?.invalidateDetents()
        }
    }

    private func nameChanged() { save.isEnabled = field.text?.isEmpty == false }

    private func saveName() {
        guard let name = field.text, !name.isEmpty else { return }
        save.isEnabled = false
        dismiss(animated: true) { [submit] in submit(name) }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        saveName()
        return false
    }
}
