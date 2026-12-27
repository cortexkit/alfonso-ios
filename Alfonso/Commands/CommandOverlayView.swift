import UIKit

/// The suggestions after a `/`, the picked command's preview card, or the
/// card a run left, standing just above the message bar.
///
/// Plain UIKit, like the rest of the chat screen. Every line has the fixed
/// height `CommandOverlayLayout` counts, so the overlay's height is set from
/// the same numbers before it draws, and the card never jumps while a preview
/// reloads.
@MainActor
final class CommandOverlayView: UIView {
    var onPick: ((UserCommand) -> Void)?
    var onOpen: ((UserCommandRunReply.Open) -> Void)?
    var onDismiss: (() -> Void)?
    var onToggleTable: (() -> Void)?
    var onArgumentEdit: ((String, CommandArgumentInput) -> Void)?

    private let card = CommandCardView()
    private var shown: (content: CommandOverlayContent, width: CGFloat)?
    private var previewStack: CommandRowStack?
    private var previewDetail: CommandRowStack?
    private var argumentRows: [CommandArgumentRow] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityIdentifier = "command-overlay"
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        let margin = CommandOverlayMetrics.sideMargin
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -margin),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Draws `content` for an overlay `width` wide. Content and width that are
    /// already shown are left alone.
    func show(_ content: CommandOverlayContent, width: CGFloat) {
        if let shown, shown.content == content, shown.width == width { return }
        let previous = shown
        shown = (content, width)
        let cardWidth = width - CommandOverlayMetrics.sideMargin * 2
        if case .preview(let preview) = content, let previous,
           case .preview(let old) = previous.content, old.command == preview.command, let previewStack {
            updatePreview(preview, old: old, cardWidth: cardWidth, widthChanged: previous.width != width,
                          stack: previewStack)
            return
        }
        card.clear()
        previewStack = nil
        previewDetail = nil
        argumentRows = []
        card.isHidden = content == .none
        switch content {
        case .none:
            break
        case .suggestions(let commands):
            buildSuggestions(commands)
        case .preview(let preview):
            buildPreview(preview, cardWidth: cardWidth)
        case .result(let result):
            buildResult(result, cardWidth: cardWidth)
        }
    }

    func focusFirstArgumentField() -> Bool {
        guard let field = argumentRows.compactMap(\.textField).first, field.becomeFirstResponder() else { return false }
        card.reveal(field)
        return true
    }

    // MARK: Suggestions

    private func buildSuggestions(_ commands: [UserCommand]) {
        card.accessibilityIdentifier = "command-suggestions"
        let stack = card.contentStack(padding: UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0), spacing: 0)
        for (index, command) in commands.enumerated() {
            if index > 0 {
                let rule = UIView()
                rule.backgroundColor = AgentPagePalette.UIColors.hairline
                let holder = UIView()
                holder.addSubview(rule)
                rule.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    rule.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 44),
                    rule.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                    rule.topAnchor.constraint(equalTo: holder.topAnchor),
                    rule.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                ])
                stack.addArranged(holder, height: 1)
            }
            let row = CommandSuggestionRow(command: command)
            row.addAction(UIAction { [weak self] _ in self?.onPick?(command) }, for: .touchUpInside)
            stack.addArranged(row, height: CommandOverlayMetrics.suggestionRow - (index > 0 ? 1 : 0))
        }
    }

    // MARK: Preview

    private func buildPreview(_ preview: CommandPreviewCard, cardWidth: CGFloat) {
        let m = CommandOverlayMetrics.self
        card.accessibilityIdentifier = "command-preview-card"
        let stack = card.contentStack(padding: UIEdgeInsets(
            top: m.padding, left: m.padding, bottom: m.padding, right: m.padding), spacing: m.spacing)
        stack.addArranged(Self.header(title: preview.command.title, module: preview.command.module),
                          height: m.headerLine)
        previewStack = stack
        for setting in preview.arguments {
            let row = CommandArgumentRow(arg: setting.arg) { [weak self] input in
                self?.onArgumentEdit?(setting.arg.key, input)
            }
            stack.addArrangedSubview(row)
            argumentRows.append(row)
        }
        updatePreview(preview, old: nil, cardWidth: cardWidth, widthChanged: true, stack: stack)
    }

    private func updatePreview(_ preview: CommandPreviewCard, old: CommandPreviewCard?, cardWidth: CGFloat,
                               widthChanged: Bool, stack: CommandRowStack) {
        let m = CommandOverlayMetrics.self
        for (row, setting) in zip(argumentRows, preview.arguments) {
            row.update(setting, width: cardWidth - 2 * m.padding, enabled: preview.editingArguments)
        }
        // Updating the preview, not its fields, preserves the keyboard and caret.
        guard widthChanged || old?.body != preview.body || old?.notice != preview.notice
                || old?.waitingForApproval != preview.waitingForApproval || old?.tableExpanded != preview.tableExpanded
                || old?.summarizerJoinNotice != preview.summarizerJoinNotice
        else { return }
        previewDetail?.removeFromSuperview()
        let height = preview.previewHeight(cardWidth: cardWidth)
        guard height > 0 else { previewDetail = nil; return }
        let detail = CommandRowStack()
        detail.axis = .vertical
        detail.spacing = m.spacing
        stack.addArranged(detail, height: height)
        previewDetail = detail
        buildPreviewDetail(preview, cardWidth: cardWidth, stack: detail)
    }

    private func buildPreviewDetail(_ preview: CommandPreviewCard, cardWidth: CGFloat, stack: CommandRowStack) {
        let m = CommandOverlayMetrics.self
        if let notice = preview.summarizerJoinNotice {
            let layout = preview.progressLayout(notice, cardWidth: cardWidth)
            let view = SummarizerProgressView(layout: layout)
            view.accessibilityIdentifier = "summarizer-join-notice"
            stack.addArranged(view, height: layout.height)
        }
        switch preview.body {
        case .waitingForArguments: break
        case .loading(let previous):
            let height = preview.loadingHeight(reserving: previous, cardWidth: cardWidth)
            guard height > 0 else { break }
            let holder = UIView()
            let label = Self.label(String(localized: .Commands.commandReading), font: m.sentenceFont, color: AgentPagePalette.UIColors.inkSoft)
            holder.addSubview(label)
            label.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: holder.topAnchor), label.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                label.trailingAnchor.constraint(equalTo: holder.trailingAnchor), label.heightAnchor.constraint(equalToConstant: m.line),
            ])
            stack.addArranged(holder, height: height)
        case .failed:
            stack.addArranged(Self.label(CommandWording.previewFailed, font: m.sentenceFont,
                                         color: AgentPagePalette.UIColors.inkSoft), height: m.line)
        case .unavailable(let sentence):
            let height = m.sentenceHeight(sentence, font: m.sentenceFont, cardWidth: cardWidth - m.unavailableIconWidth)
            stack.addArranged(Self.unavailableLine(sentence), height: height)
        case let .available(effect, facts, figure, table):
            if let effect {
                stack.addArranged(Self.label(effect, font: m.sentenceFont, color: AgentPagePalette.UIColors.ink, lines: 0),
                                  height: m.effectHeight(effect, cardWidth: cardWidth))
            }
            if !facts.isEmpty {
                stack.addArranged(CommandFactGridView(facts: facts, cardWidth: cardWidth),
                                  height: CommandFactGrid.height(facts, cardWidth: cardWidth))
            }
            if let figure {
                stack.addArranged(Self.figureLine(figure), height: m.line)
            }
            if let table {
                stack.addArranged(tableToggle(expanded: preview.tableExpanded), height: m.toggleRow)
                if preview.tableExpanded {
                    let height = m.tableHeader + CGFloat(min(table.rows.count, m.tableVisibleRows)) * m.tableRow
                    stack.addArranged(CommandTableView(table: table), height: height)
                }
            }
        case let .summarizing(facts, progress):
            if let progress {
                let layout = preview.progressLayout(progress, cardWidth: cardWidth)
                stack.addArranged(SummarizerProgressView(layout: layout), height: layout.height)
            }
            if !facts.isEmpty {
                stack.addArranged(CommandFactGridView(facts: facts, cardWidth: cardWidth),
                                  height: CommandFactGrid.height(facts, cardWidth: cardWidth))
            }
            if progress?.isActive == true {
                let label = Self.label(SummarizerProgress.closingLine, font: m.noticeFont, color: AgentPagePalette.UIColors.inkSoft)
                label.textAlignment = .right
                stack.addArranged(label, height: m.line)
            }
        }
        if preview.waitingForApproval {
            let waiting = Self.iconLine(
                symbol: "hand.raised", text: CommandWording.waitingForApproval,
                font: .systemFont(ofSize: 14, weight: .medium), color: AgentPagePalette.UIColors.amber)
            waiting.accessibilityIdentifier = "command-waiting"
            stack.addArranged(waiting, height: m.line)
        }
        if let notice = preview.notice {
            let label = Self.label(notice, font: m.noticeFont, color: AgentPagePalette.UIColors.inkSoft, lines: 2)
            stack.addArranged(label, height: m.sentenceHeight(notice, font: m.noticeFont, cardWidth: cardWidth))
        }
    }

    private func tableToggle(expanded: Bool) -> UIView {
        let button = UIButton(type: .custom)
        let title = expanded ? String(localized: .Commands.commandHide) : String(localized: .Commands.commandShow)
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = .zero
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 6
        configuration.image = UIImage(systemName: expanded ? "chevron.up" : "chevron.down",
                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        configuration.baseForegroundColor = AgentPagePalette.UIColors.ink
        var attributed = AttributedString(title)
        attributed.font = .systemFont(ofSize: 14, weight: .medium)
        configuration.attributedTitle = attributed
        button.configuration = configuration
        button.contentHorizontalAlignment = .leading
        button.accessibilityLabel = title
        button.accessibilityIdentifier = "command-table-toggle"
        button.addAction(UIAction { [weak self] _ in self?.onToggleTable?() }, for: .touchUpInside)
        return button
    }

    // MARK: Result

    private func buildResult(_ result: CommandPalette.Result, cardWidth: CGFloat) {
        let m = CommandOverlayMetrics.self
        card.accessibilityIdentifier = "command-result-card"
        let stack = card.contentStack(padding: UIEdgeInsets(
            top: m.padding, left: m.padding, bottom: m.padding, right: m.padding), spacing: m.spacing)

        let header = UIStackView()
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 8
        let mark = UIImageView(image: UIImage(
            systemName: result.succeeded ? "checkmark.circle.fill" : "info.circle",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17)))
        mark.tintColor = result.succeeded ? AgentPagePalette.UIColors.moss : AgentPagePalette.UIColors.inkSoft
        mark.isAccessibilityElement = false
        mark.setContentHuggingPriority(.required, for: .horizontal)
        let title = Self.label(result.title, font: .systemFont(ofSize: 15, weight: .semibold),
                               color: AgentPagePalette.UIColors.ink)
        title.accessibilityTraits = .header
        let dismiss = UIButton(type: .custom)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "xmark",
                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))
        configuration.baseForegroundColor = AgentPagePalette.UIColors.inkSoft
        configuration.contentInsets = .zero
        dismiss.configuration = configuration
        dismiss.accessibilityLabel = String(localized: .Commands.commandDismiss)
        dismiss.accessibilityIdentifier = "command-result-dismiss"
        dismiss.addAction(UIAction { [weak self] _ in self?.onDismiss?() }, for: .touchUpInside)
        dismiss.widthAnchor.constraint(equalToConstant: 28).isActive = true
        dismiss.heightAnchor.constraint(equalToConstant: 28).isActive = true
        for view in [mark, title, dismiss] { header.addArrangedSubview(view) }
        stack.addArranged(header, height: m.headerLine)

        stack.addArranged(
            Self.label(result.sentence, font: m.sentenceFont, color: AgentPagePalette.UIColors.ink, lines: 2),
            height: m.sentenceHeight(result.sentence, font: m.sentenceFont, cardWidth: cardWidth))
        let facts = Array(result.facts.prefix(m.factsShown))
        if !facts.isEmpty {
            stack.addArranged(CommandFactGridView(facts: facts, cardWidth: cardWidth),
                              height: CommandFactGrid.height(facts, cardWidth: cardWidth))
        }
        if let open = result.open, let openTitle = CommandWording.openTitle(open.kind) {
            let button = UIButton(type: .custom)
            var configuration = UIButton.Configuration.filled()
            configuration.baseBackgroundColor = AgentPagePalette.UIColors.ink
            configuration.baseForegroundColor = AgentPagePalette.UIColors.paper
            configuration.cornerStyle = .capsule
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14)
            var attributed = AttributedString(openTitle)
            attributed.font = .systemFont(ofSize: 14, weight: .semibold)
            configuration.attributedTitle = attributed
            button.configuration = configuration
            button.accessibilityIdentifier = "command-result-open"
            button.addAction(UIAction { [weak self] _ in self?.onOpen?(open) }, for: .touchUpInside)
            // The button keeps its own width at the card's leading edge.
            let holder = UIView()
            button.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(button)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                button.topAnchor.constraint(equalTo: holder.topAnchor),
                button.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                button.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor),
            ])
            stack.addArranged(holder, height: m.openButton)
        }
    }

    // MARK: Lines

    static func label(_ text: String, font: UIFont, color: UIColor, lines: Int = 1) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = font
        label.textColor = color
        label.numberOfLines = lines
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    /// The title, with its module's name after it in a quieter type.
    static func header(title: String, module: String) -> UIView {
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: AgentPagePalette.UIColors.ink,
        ])
        text.append(NSAttributedString(string: "  " + ModuleNames.name(for: module), attributes: [
            .font: UIFont.systemFont(ofSize: 12),
            .foregroundColor: AgentPagePalette.UIColors.inkFaint,
        ]))
        let label = UILabel()
        label.attributedText = text
        label.lineBreakMode = .byTruncatingTail
        label.accessibilityLabel = "\(title), \(ModuleNames.name(for: module))"
        label.accessibilityTraits = .header
        return label
    }

    static func figureLine(_ figure: CommandFactLine) -> UIView {
        let text = NSMutableAttributedString(string: figure.label, attributes: [
            .font: UIFont.systemFont(ofSize: 14),
            .foregroundColor: AgentPagePalette.UIColors.inkSoft,
        ])
        text.append(NSAttributedString(string: "  " + figure.text, attributes: [
            .font: UIFont.systemFont(ofSize: 14, weight: .semibold),
            .foregroundColor: AgentPagePalette.UIColors.ink,
        ]))
        let label = UILabel()
        label.attributedText = text
        label.lineBreakMode = .byTruncatingTail
        label.accessibilityLabel = "\(figure.label): \(figure.text)"
        return label
    }

    /// A symbol before one line of text.
    static func iconLine(symbol: String, text: String, font: UIFont, color: UIColor) -> UIView {
        let icon = UIImageView(image: UIImage(
            systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: font)))
        icon.tintColor = color
        icon.contentMode = .center
        icon.isAccessibilityElement = false
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let label = label(text, font: font, color: color)
        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        return stack
    }

    /// Why the command can't run now: the pause mark and up to two lines.
    static func unavailableLine(_ sentence: String) -> UIView {
        let m = CommandOverlayMetrics.self
        let holder = UIView()
        holder.accessibilityIdentifier = "command-unavailable"
        let icon = UIImageView(image: UIImage(
            systemName: "pause.circle", withConfiguration: UIImage.SymbolConfiguration(font: m.sentenceFont)))
        icon.tintColor = AgentPagePalette.UIColors.inkSoft
        icon.contentMode = .center
        icon.isAccessibilityElement = false
        let text = label(sentence, font: m.sentenceFont, color: AgentPagePalette.UIColors.inkSoft, lines: 2)
        for view in [icon, text] {
            view.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            icon.widthAnchor.constraint(equalToConstant: m.unavailableIconWidth - 6),
            icon.centerYAnchor.constraint(equalTo: holder.topAnchor, constant: m.line / 2),
            text.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: m.unavailableIconWidth),
            text.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            text.topAnchor.constraint(equalTo: holder.topAnchor),
            text.bottomAnchor.constraint(lessThanOrEqualTo: holder.bottomAnchor),
        ])
        return holder
    }
}

/// The card's surface: the app's card colour with a hairline edge and a soft
/// shadow, rounded like the capsule below it. The edge and shadow colours are
/// layer colours, so they're resolved for the current appearance on layout.
@MainActor
final class CommandCardView: UIView {
    private var stack: CommandRowStack?
    private let scroller = UIScrollView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = AgentPagePalette.UIColors.card
        layer.cornerRadius = CommandOverlayMetrics.cornerRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.08
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 2)
        scroller.translatesAutoresizingMaskIntoConstraints = false
        scroller.layer.cornerRadius = layer.cornerRadius
        scroller.layer.cornerCurve = .continuous
        scroller.contentInsetAdjustmentBehavior = .never
        scroller.accessibilityIdentifier = "command-card-scroll"
        addSubview(scroller)
        NSLayoutConstraint.activate([
            scroller.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroller.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroller.topAnchor.constraint(equalTo: topAnchor),
            scroller.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        accessibilityElements = []
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: CommandCardView, _) in
            view.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.borderColor = AgentPagePalette.UIColors.hairline.resolvedColor(with: traitCollection).cgColor
        layer.shadowPath = UIBezierPath(
            roundedRect: bounds, cornerRadius: CommandOverlayMetrics.cornerRadius).cgPath
    }

    func clear() {
        stack?.removeFromSuperview()
        stack = nil
        scroller.contentOffset = .zero
    }

    func reveal(_ field: UIView) {
        layoutIfNeeded()
        scroller.scrollRectToVisible(field.convert(field.bounds, to: scroller), animated: false)
    }

    /// A fresh column of lines inside the card, `padding` from its edges.
    func contentStack(padding: UIEdgeInsets, spacing: CGFloat) -> CommandRowStack {
        clear()
        let stack = CommandRowStack()
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroller.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scroller.contentLayoutGuide.leadingAnchor, constant: padding.left),
            stack.trailingAnchor.constraint(equalTo: scroller.contentLayoutGuide.trailingAnchor, constant: -padding.right),
            stack.topAnchor.constraint(equalTo: scroller.contentLayoutGuide.topAnchor, constant: padding.top),
            stack.bottomAnchor.constraint(equalTo: scroller.contentLayoutGuide.bottomAnchor, constant: -padding.bottom),
            stack.widthAnchor.constraint(equalTo: scroller.frameLayoutGuide.widthAnchor,
                                         constant: -padding.left - padding.right),
        ])
        self.stack = stack
        accessibilityElements = [scroller]
        return stack
    }
}

/// A column whose every line has the fixed height the layout counted.
@MainActor
final class CommandRowStack: UIStackView {
    func addArranged(_ view: UIView, height: CGFloat) {
        view.heightAnchor.constraint(equalToConstant: height).isActive = true
        addArrangedSubview(view)
    }
}

@MainActor
struct CommandArgumentLayout {
    static let font = UIFont.systemFont(ofSize: 14)
    static let lineHeight: CGFloat = 18
    static let controlHeight: CGFloat = 34
    static let gap: CGFloat = 10
    static let refusedHeight: CGFloat = 22

    let lines: [String]
    let labelWidth: CGFloat
    let controlWidth: CGFloat
    let stacked: Bool
    let height: CGFloat

    init(settings: CommandArgumentSettings, width: CGFloat) {
        let width = max(1, width)
        switch settings.arg.kind {
        case "number": controlWidth = min(82, width)
        case "toggle": controlWidth = min(52, width)
        case "text", "agent", "choice": controlWidth = min(148, width)
        default: controlWidth = 0
        }
        let sideBySide = max(1, width - controlWidth - Self.gap)
        stacked = controlWidth > 0 && Self.measure(settings.label) > sideBySide
        if controlWidth == 0 {
            labelWidth = width
        } else if stacked {
            let widestWord = settings.label.split(whereSeparator: \.isWhitespace).map { Self.measure(String($0)) }.max() ?? 0
            labelWidth = min(width, max(sideBySide, width / 2, widestWord))
        } else {
            labelWidth = sideBySide
        }
        lines = Self.wrap(settings.label, width: labelWidth)
        let labelHeight = CGFloat(lines.count) * Self.lineHeight
        let controls = stacked ? labelHeight + 4 + Self.controlHeight : max(labelHeight, Self.controlHeight)
        height = (controlWidth == 0 ? labelHeight : controls) + (settings.refused ? Self.refusedHeight : 0)
    }

    private static func measure(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Only break between words. An unusually wide single word is ellipsized by its label.
    private static func wrap(_ text: String, width: CGFloat) -> [String] {
        var lines: [String] = []
        var line = ""
        for word in text.split(whereSeparator: \.isWhitespace) {
            let joined = line.isEmpty ? String(word) : line + " " + word
            if !line.isEmpty, measure(joined) > width {
                lines.append(line)
                line = String(word)
            } else {
                line = joined
            }
        }
        lines.append(line)
        return lines
    }
}

@MainActor
final class CommandArgumentRow: UIView, UITextFieldDelegate {
    private let arg: UserCommand.Arg
    private let onEdit: (CommandArgumentInput) -> Void
    private let names = UIStackView()
    private let refused = CommandOverlayView.label(String(localized: .Commands.commandSettingRefused), font: CommandOverlayMetrics.noticeFont,
                                                   color: PaperPalette.brick)
    private var control: UIControl?
    private var settings: CommandArgumentSettings?
    private var geometry: CommandArgumentLayout?
    private lazy var rowHeight = heightAnchor.constraint(equalToConstant: 0)

    var textField: UITextField? { control as? UITextField }

    init(arg: UserCommand.Arg, onEdit: @escaping (CommandArgumentInput) -> Void) {
        self.arg = arg
        self.onEdit = onEdit
        super.init(frame: .zero)
        names.axis = .vertical
        addSubview(names)
        refused.accessibilityIdentifier = "command-argument-refused-\(arg.key)"
        addSubview(refused)
        switch arg.kind {
        case "number", "text", "agent":
            let field = UITextField()
            field.font = CommandArgumentLayout.font
            field.textColor = PaperPalette.ink
            field.backgroundColor = PaperPalette.bubble
            field.borderStyle = .none
            field.layer.cornerRadius = 8
            field.layer.cornerCurve = .continuous
            field.layer.borderWidth = 1
            field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 9, height: 1))
            field.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 9, height: 1))
            field.leftViewMode = .always
            field.rightViewMode = .always
            field.adjustsFontForContentSizeCategory = false
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            if arg.kind == "number" {
                field.keyboardType = .decimalPad
                field.textAlignment = .right
            }
            field.delegate = self
            field.addAction(UIAction { [weak self, weak field] _ in
                guard let field, field.markedTextRange == nil else { return }
                self?.onEdit(.text(field.text ?? ""))
            }, for: .editingChanged)
            let borderUpdate = UIAction { [weak self] _ in self?.setNeedsLayout() }
            field.addAction(borderUpdate, for: [.editingDidBegin, .editingDidEnd])
            control = field
        case "choice":
            let button = UIButton(type: .system)
            button.showsMenuAsPrimaryAction = true
            control = button
        case "toggle":
            let toggle = UISwitch()
            toggle.onTintColor = PaperPalette.moss
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                guard let toggle else { return }
                self?.onEdit(.value(.toggle(toggle.isOn)))
            }, for: .valueChanged)
            control = toggle
        default: break
        }
        if let control {
            control.accessibilityLabel = arg.label
            control.accessibilityIdentifier = "command-argument-\(arg.key)"
            addSubview(control)
        }
        rowHeight.isActive = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: CommandArgumentRow, _) in
            view.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func update(_ settings: CommandArgumentSettings, width: CGFloat, enabled: Bool) {
        let oldInput = self.settings?.input
        let initial = self.settings == nil
        self.settings = settings
        let layout = settings.layout(innerWidth: width)
        if geometry?.lines != layout.lines {
            names.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for line in layout.lines {
                let name = CommandOverlayView.label(line, font: CommandArgumentLayout.font,
                                                   color: arg.isEditable ? PaperPalette.ink : PaperPalette.inkSoft)
                name.isAccessibilityElement = false
                names.addArrangedSubview(name)
            }
            names.isAccessibilityElement = !arg.isEditable
            names.accessibilityLabel = settings.label
        }
        geometry = layout
        rowHeight.constant = layout.height
        if control?.isEnabled != enabled { control?.isEnabled = enabled }
        if initial || oldInput != settings.input {
            if let field = textField {
                let text = Self.fieldText(settings.input)
                if field.text != text { field.text = text }
            } else if let choice = control as? UIButton {
                configureChoice(choice, input: settings.input)
            } else if let toggle = control as? UISwitch, case .value(.toggle(let isOn))? = settings.input {
                if toggle.isOn != isOn { toggle.setOn(isOn, animated: false) }
            }
        }
        refused.isHidden = !settings.refused
        setNeedsLayout()
    }

    private static func fieldText(_ input: CommandArgumentInput?) -> String {
        switch input {
        case .text(let text)?, .value(.string(let text))?: return text
        case .value(.number(let number))?:
            var text = String(number)
            if text.hasSuffix(".0") { text.removeLast(2) }
            return text.replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")
        default: return ""
        }
    }

    private func configureChoice(_ button: UIButton, input: CommandArgumentInput?) {
        func isSelected(_ option: UserCommand.Arg.Option) -> Bool { input == .value(.string(option.value)) }
        let selected = arg.options.first(where: isSelected)?.label
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = PaperPalette.bubble
        config.baseForegroundColor = PaperPalette.ink
        config.background.cornerRadius = 8
        config.cornerStyle = .fixed
        config.contentInsets = .init(top: 0, leading: 9, bottom: 0, trailing: 9)
        config.imagePlacement = .trailing
        config.imagePadding = 7
        config.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10))
        config.titleLineBreakMode = .byTruncatingTail
        var title = AttributedString(selected ?? "")
        title.font = CommandArgumentLayout.font
        config.attributedTitle = title
        button.configuration = config
        button.accessibilityValue = selected
        button.menu = UIMenu(options: .singleSelection, children: arg.options.map { option in
            UIAction(title: option.label, state: isSelected(option) ? .on : .off) { [weak self] _ in
                self?.onEdit(.value(.string(option.value)))
            }
        })
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let geometry, let settings else { return }
        let m = CommandArgumentLayout.self
        let labelHeight = CGFloat(geometry.lines.count) * m.lineHeight
        let sideY = max(0, (m.controlHeight - labelHeight) / 2)
        names.frame = CGRect(x: 0, y: geometry.stacked || control == nil ? 0 : sideY,
                             width: geometry.labelWidth, height: labelHeight)
        if let control {
            let y = geometry.stacked ? labelHeight + 4 : 0
            let x = geometry.stacked ? 0 : bounds.width - geometry.controlWidth
            if let toggle = control as? UISwitch {
                let size = toggle.intrinsicContentSize
                toggle.frame = CGRect(x: x + geometry.controlWidth - size.width,
                                      y: y + (m.controlHeight - size.height) / 2,
                                      width: size.width, height: size.height)
            } else {
                control.frame = CGRect(x: x, y: y, width: geometry.controlWidth, height: m.controlHeight)
            }
        }
        refused.frame = CGRect(x: 0, y: bounds.height - m.refusedHeight + 2,
                               width: bounds.width, height: m.refusedHeight - 2)
        if let field = textField {
            let border = settings.refused ? PaperPalette.brick : (field.isFirstResponder ? PaperPalette.inkSoft : PaperPalette.hairline)
            field.layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
        }
    }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        guard string.rangeOfCharacter(from: .newlines) == nil,
              let current = textField.text, let range = Range(range, in: current) else { return false }
        if arg.kind == "text" { return current.replacingCharacters(in: range, with: string).unicodeScalars.count <= 2_000 }
        return true
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if arg.kind == "text", textField.text?.isEmpty == true { onEdit(.text("")) }
        textField.resignFirstResponder()
        return false
    }
}

/// One suggested command: the slash mark, its title and module, and its
/// summary on one line.
@MainActor
final class CommandSuggestionRow: UIControl {
    init(command: UserCommand) {
        super.init(frame: .zero)
        let slash = UILabel()
        slash.text = "/"
        slash.font = .monospacedSystemFont(ofSize: 15, weight: .semibold)
        slash.textColor = AgentPagePalette.UIColors.inkFaint
        slash.textAlignment = .center
        slash.backgroundColor = AgentPagePalette.UIColors.bubble
        slash.layer.cornerRadius = 6
        slash.layer.cornerCurve = .continuous
        slash.clipsToBounds = true
        let title = CommandOverlayView.header(title: command.title, module: command.module)
        let summary = CommandOverlayView.label(
            command.summary, font: .systemFont(ofSize: 13), color: AgentPagePalette.UIColors.inkSoft)
        for view in [slash, title, summary] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            slash.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            slash.centerYAnchor.constraint(equalTo: centerYAnchor),
            slash.widthAnchor.constraint(equalToConstant: 22),
            slash.heightAnchor.constraint(equalToConstant: 22),
            title.leadingAnchor.constraint(equalTo: slash.trailingAnchor, constant: 10),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            title.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            summary.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            summary.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            summary.topAnchor.constraint(equalTo: centerYAnchor, constant: 3),
        ])
        isAccessibilityElement = true
        accessibilityLabel = "\(command.title), \(ModuleNames.name(for: command.module))"
        accessibilityHint = command.summary
        accessibilityTraits = .button
        accessibilityIdentifier = "command-suggestion-\(command.id)"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? AgentPagePalette.UIColors.hairline : .clear }
    }
}

/// Each fact's label above its value in the value's tone, laid out
/// as `CommandFactGrid` decides.
@MainActor
final class CommandFactGridView: UIStackView {
    init(facts: [CommandFactLine], cardWidth: CGFloat) {
        super.init(frame: .zero)
        let m = CommandOverlayMetrics.self
        axis = .vertical
        spacing = m.factRowSpacing
        let columns = CommandFactGrid.columns(facts, cardWidth: cardWidth)
        for start in stride(from: 0, to: facts.count, by: columns) {
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.spacing = m.factSpacing
            for index in start..<(start + columns) {
                // A short last row keeps its columns as wide as the rows above.
                row.addArrangedSubview(index < facts.count ? Self.cell(facts[index]) : UIView())
            }
            row.heightAnchor.constraint(equalToConstant: m.factRow).isActive = true
            addArrangedSubview(row)
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not from a nib") }

    private static func cell(_ fact: CommandFactLine) -> UIView {
        let m = CommandOverlayMetrics.self
        let cell = UIView()
        let label = CommandOverlayView.label(
            fact.label, font: .systemFont(ofSize: 11), color: AgentPagePalette.UIColors.inkSoft, lines: 2)
        label.allowsDefaultTighteningForTruncation = true
        let value = CommandOverlayView.label(
            fact.text, font: m.factValueFont,
            color: fact.refused ? AgentPagePalette.UIColors.inkFaint : fact.tone.valueInk)
        value.adjustsFontSizeToFitWidth = true
        value.minimumScaleFactor = 0.7
        for view in [label, value] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        NSLayoutConstraint.activate([
            // The label sits at the foot of its two-line box, just above its value.
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            label.bottomAnchor.constraint(equalTo: cell.topAnchor, constant: m.factLabel),
            label.topAnchor.constraint(greaterThanOrEqualTo: cell.topAnchor),
            value.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            value.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            value.topAnchor.constraint(equalTo: cell.topAnchor, constant: m.factLabel + 2),
            value.heightAnchor.constraint(equalToConstant: m.line),
        ])
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = "\(fact.label): \(fact.refused ? "unavailable" : fact.text)"
        return cell
    }
}

private extension RichTone {
    /// Values read in ink unless the module gave them a tone.
    var valueInk: UIColor { self == .neutral ? AgentPagePalette.UIColors.ink : ink }
}

/// A preview's table: its column labels, then up to six rows before it
/// scrolls. Each cell is a fact worded by `FactFormatting`.
@MainActor
final class CommandTableView: UIView {
    init(table: UserCommandPreview.Table) {
        super.init(frame: .zero)
        let m = CommandOverlayMetrics.self
        accessibilityIdentifier = "command-table"
        // Short state columns should not take space from the row's name on
        // a narrow phone. Measure the worded cells, within the existing limit.
        let columnWidths = table.columns.enumerated().map { index, column in
            let header = (column as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 11, weight: .semibold)]).width
            let values = table.rows.map { row -> CGFloat in
                guard index < row.cells.count else { return 0 }
                let text = CommandFactLine.cell(row.cells[index], row: row.label).text
                return (text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 13)]).width
            }
            return min(table.columns.count == 1 ? 160 : 96, ceil(max(header, values.max() ?? 0)))
        }

        let header = UIStackView()
        header.axis = .horizontal
        header.spacing = 8
        header.addArrangedSubview(UIView())
        for (index, column) in table.columns.enumerated() {
            let label = CommandOverlayView.label(
                column, font: .systemFont(ofSize: 11, weight: .semibold), color: AgentPagePalette.UIColors.inkFaint)
            label.textAlignment = .right
            label.widthAnchor.constraint(equalToConstant: columnWidths[index]).isActive = true
            header.addArrangedSubview(label)
        }

        let rows = UIStackView()
        rows.axis = .vertical
        for row in table.rows {
            let line = UIStackView()
            line.axis = .horizontal
            line.spacing = 8
            let label = CommandOverlayView.label(
                row.label, font: .systemFont(ofSize: 13), color: AgentPagePalette.UIColors.inkSoft)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            line.addArrangedSubview(label)
            var spoken = [row.label]
            for index in table.columns.indices {
                let cell = index < row.cells.count
                    ? CommandFactLine.cell(row.cells[index], row: row.label)
                    : CommandFactLine(label: row.label, text: CommandFactLine.placeholder, tone: .neutral, refused: true)
                let value = CommandOverlayView.label(
                    cell.text, font: .systemFont(ofSize: 13),
                    color: cell.refused ? AgentPagePalette.UIColors.inkFaint : cell.tone.valueInk)
                value.textAlignment = .right
                value.adjustsFontSizeToFitWidth = true
                value.minimumScaleFactor = 0.8
                value.widthAnchor.constraint(equalToConstant: columnWidths[index]).isActive = true
                line.addArrangedSubview(value)
                spoken.append(cell.refused ? "unavailable" : cell.text)
            }
            line.heightAnchor.constraint(equalToConstant: m.tableRow).isActive = true
            line.isAccessibilityElement = true
            line.accessibilityLabel = spoken.joined(separator: ", ")
            rows.addArrangedSubview(line)
        }

        let scroller = UIScrollView()
        scroller.showsVerticalScrollIndicator = table.rows.count > m.tableVisibleRows
        scroller.isScrollEnabled = table.rows.count > m.tableVisibleRows
        for view in [header, scroller] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        rows.translatesAutoresizingMaskIntoConstraints = false
        scroller.addSubview(rows)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.topAnchor.constraint(equalTo: topAnchor),
            header.heightAnchor.constraint(equalToConstant: m.tableHeader),
            scroller.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroller.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroller.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroller.bottomAnchor.constraint(equalTo: bottomAnchor),
            rows.leadingAnchor.constraint(equalTo: scroller.contentLayoutGuide.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: scroller.contentLayoutGuide.trailingAnchor),
            rows.topAnchor.constraint(equalTo: scroller.contentLayoutGuide.topAnchor),
            rows.bottomAnchor.constraint(equalTo: scroller.contentLayoutGuide.bottomAnchor),
            rows.widthAnchor.constraint(equalTo: scroller.frameLayoutGuide.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}
