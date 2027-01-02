import SignedKit
import UIKit

@MainActor
struct BotLinksLayout {
    enum PressKind { case change, browse, token }

    let width: CGFloat
    let category: UIContentSizeCategory
    let words: CauseText
    let busy: Bool
    let spinning: UInt64?
    let feedback: BotLinksDriver.Feedback
    let allowsPersonPress: (ContinuousClock.Instant?) -> Bool
    let press: (BotLinks.Button, PressKind) -> Void

    private var inside: CGFloat { max(1, width - 32) }
    private var text: MailLayout { MailLayout(width: width, category: category, words: words) }

    func list(_ page: BotLinks.Page, open: @escaping (BotLinksRoute.Step) -> Void) -> [MenuBox] {
        var boxes: [MenuBox] = []
        if page.isReading { boxes.append(reading()) }
        if !page.trouble.isEmpty {
            boxes.append(text.warning(page.trouble.map { text.note($0, at: text.inside, color: PaperPalette.warning) }))
        }
        if !page.rows.isEmpty {
            boxes.append(group(page.rows.map { row in
                let step: BotLinksRoute.Step? = switch row.key {
                case .github: .github
                case .chat(let id): .chat(id)
                default: nil
                }
                let body = service(row.place, name: row.name, says: row.says, attention: row.attention, arrow: step != nil)
                guard let step else { return body }
                return body.action(words.string(row.name), value: words.string(row.says)) { open(step) }
            }))
        }
        if let notLinked = page.notLinked { boxes.append(heading(notLinked)) }
        if !page.offers.isEmpty {
            boxes.append(group(page.offers.map { one in
                service(one.place, name: one.name, says: one.says, attention: nil,
                        extra: { available in
                            (one.note.map { [text.note($0, at: available)] } ?? [])
                                + (one.connect.map { [button($0, width: available, kind: .browse)] } ?? [])
                        })
            }))
        }
        boxes.append(text.note(page.below))
        return boxes
    }

    func chat(_ page: BotLinks.Chat, showIgnored: Bool, toggleIgnored: @escaping () -> Void) -> [MenuBox] {
        let header = service(page.service, name: page.says, says: page.state, attention: nil) { available in
            (page.open.map { [button($0, width: available, kind: .browse)] } ?? [])
            + [page.switchOn, page.thisIsMe].compactMap { $0 }.map { button($0, width: available) }
        }
        var boxes = [group([header])]
        if let title = page.heading { boxes.append(heading(title)) }
        boxes += page.above.map { text.note($0, color: PaperPalette.warning) }
        if !page.people.isEmpty { boxes.append(group(page.people.map(person))) }
        if let ignored = page.ignored {
            boxes.append(plain(words.string(ignored), symbol: showIgnored ? "chevron.up" : "chevron.down", perform: toggleIgnored))
        }
        if showIgnored, !page.ignoredPeople.isEmpty { boxes.append(group(page.ignoredPeople.map(person))) }
        if let below = page.below { boxes.append(text.note(below)) }
        boxes.append(button(page.remove, danger: true, centered: true))
        return boxes
    }

    func github(_ page: BotLinks.GitHub) -> [MenuBox] {
        let header = service(.github, name: page.says, says: page.note, attention: nil) { available in
            page.buttons.map { button($0, width: available, kind: .browse) }
        }
        return [group([header])] + page.refused.map { text.note($0, color: PaperPalette.warning) }
    }

    func setup(_ page: BotLinks.Setup, tokenField: (BotLinks.Step.Field, Int, CGFloat) -> MenuBox) -> [MenuBox] {
        var boxes: [MenuBox] = page.trouble.map { [text.note($0, color: PaperPalette.warning)] } ?? []
        var tokenIndex = 0
        for (index, step) in page.steps.enumerated() {
            let limit = max(1, inside - 48)
            var content = [text.text(step.title, at: limit, weight: .semibold)]
            if let how = step.how { content.append(text.note(how, at: limit)) }
            for field in step.fields {
                content.append(tokenField(field, tokenIndex, limit))
                tokenIndex += 1
            }
            if let hint = step.hint { content.append(text.note(hint, at: limit)) }
            if let next = step.button, step.fields.isEmpty { content.append(button(next, width: limit)) }
            let number = SentenceValues(locale: words.locale(for: step.title.language)).count(index + 1)
            let row = topLine(badge(step.standing == .done ? nil : number, symbol: "checkmark"),
                              MenuBox.column(content, gap: 5, width: limit), width: inside)
            let card = group([row])
            if step.standing == .later {
                boxes.append(.init(size: card.size) {
                    let view = card.make()
                    view.alpha = 0.46
                    view.isUserInteractionEnabled = false
                    Self.disableControls(in: view)
                    return view
                })
            } else {
                boxes.append(card)
            }
            if let next = step.button, !step.fields.isEmpty, step.standing == .now {
                boxes.append(button(next, kind: .token, centered: true))
            }
        }
        if let you = page.you {
            var rows = [text.text(you.words, at: inside)]
            if let next = you.button { rows.append(button(next, width: inside)) }
            boxes.append(group([.column(rows, gap: 8, width: inside)]))
        }
        if let stop = page.stop { boxes.append(button(stop, danger: true, centered: true)) }
        return boxes
    }

    func topNotes() -> [MenuBox] {
        guard feedback.beside == nil else { return [] }
        return feedback.sentences.map { text.note($0, color: PaperPalette.warning) }
            + (feedback.again.map { [button($0)] } ?? [])
    }

    func reading() -> MenuBox { MenuBox.spinner(category: category).inset(top: 18, bottom: 18, width: width, centered: true) }

    func note(_ value: String) -> MenuBox {
        MenuBox.text(value, text.font(.footnote), PaperPalette.warning, width: width)
    }

    func inline(_ sentence: SharedSentence) -> MenuBox { text.note(sentence) }

    func code(_ code: BotLinks.Code, copy: @escaping () -> Void) -> MenuBox {
        let font = UIFont.monospacedSystemFont(ofSize: text.font(.title1, .semibold).pointSize, weight: .semibold)
        let value = MenuBox.text(code.code, font, PaperPalette.ink, width: inside, alignment: .center)
        let notes = [value, text.note(code.how, at: inside), text.note(code.untilWords, at: inside),
                     plain(String(localized: .Chat.messageCopy), width: inside, perform: copy)]
        return group([.column(notes, gap: 6, width: inside)])
    }

    func plain(_ title: String, width: CGFloat? = nil, symbol: String? = nil, perform: @escaping () -> Void) -> MenuBox {
        control(title, width: width ?? self.width, main: false, plain: true, danger: false, centered: false,
                symbol: symbol, spinning: false, enabled: true, language: nil, perform: perform)
    }

    private func heading(_ sentence: SharedSentence) -> MenuBox {
        let font = text.font(.footnote, .semibold)
        let label = words.string(sentence).uppercased(with: Locale(identifier: sentence.language))
        return MenuBox.text(label, font, PaperPalette.inkSoft, width: width, header: true).inset(top: 6)
    }

    private func group(_ rows: [MenuBox]) -> MenuBox {
        text.card(rows.enumerated().map { index, box in text.row(box, divider: index < rows.count - 1) })
    }

    private func service(_ place: BotLinks.Place, name: SharedSentence, says: SharedSentence?, attention: SharedSentence?,
                         arrow: Bool = false, extra: ((CGFloat) -> [MenuBox])? = nil) -> MenuBox {
        let room = max(1, inside - 48 - (arrow ? 22 : 0))
        let content = [text.text(name, at: room, weight: .semibold)]
            + (says.map { [text.note($0, at: room)] } ?? [])
            + (attention.map { [text.note($0, at: room, color: PaperPalette.warning)] } ?? [])
            + (extra?(room) ?? [])
        let line = topLine(sign(place), .column(content, gap: 4, width: room), width: inside)
        guard arrow else { return line }
        let mark = MenuBox.icon("chevron.forward", size: 12, weight: .semibold)
        return .positioned([(line, .zero), (mark, CGPoint(x: inside - mark.size.width, y: (line.size.height - mark.size.height) / 2))],
                           width: inside, height: line.size.height)
    }

    private func person(_ row: BotLinks.Person) -> MenuBox {
        let room = max(1, inside - 48)
        var labels = [text.text(row.name, at: room, weight: .semibold)]
            + (row.handle.map { [text.note($0, at: room)] } ?? []) + [text.note(row.says, at: room)]
        labels += row.warnings.map { text.note($0, at: room, color: PaperPalette.warning) }
        let actions = row.buttons.map { button($0, width: room, person: true) }
        if !actions.isEmpty, !category.isAccessibilityCategory, actions.map(\.size.width).reduce(0, +) + 8 <= room {
            labels.append(.line(actions, gap: 8))
        } else {
            labels += actions
        }
        labels += row.more.map { button($0, width: room, asLink: true, person: true) }
        if feedback.beside == row.key {
            labels += feedback.sentences.map { text.note($0, at: room, color: PaperPalette.warning) }
            if let again = feedback.again { labels.append(button(again, width: room, person: true)) }
        }
        let initial = words.string(row.name).first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() }
        return topLine(badge(initial, symbol: "person", round: true), .column(labels, gap: 4, width: room), width: inside)
    }

    private func topLine(_ mark: MenuBox, _ content: MenuBox, width: CGFloat) -> MenuBox {
        .positioned([(mark, .zero), (content, CGPoint(x: 48, y: 0))], width: width,
                    height: max(mark.size.height, content.size.height))
    }

    private func sign(_ place: BotLinks.Place) -> MenuBox {
        let asset: String? = switch place {
        case .github: "PhoneSignInGitHubBlack"
        case .slack: "bot-links-slack"
        case .telegram: "bot-links-telegram"
        case .discord: "bot-links-discord"
        default: nil
        }
        let mark = MenuBox(size: CGSize(width: 38, height: 38)) {
            let view = UIView()
            view.backgroundColor = PaperPalette.paper
            view.layer.cornerRadius = 10
            let image = asset.flatMap { UIImage(named: $0)?.withRenderingMode(.alwaysTemplate) }
                ?? UIImage(systemName: "message")
            let imageView = UIImageView(image: image)
            imageView.frame = CGRect(x: 9, y: 9, width: 20, height: 20)
            imageView.contentMode = .scaleAspectFit
            imageView.tintColor = PaperPalette.ink
            view.addSubview(imageView)
            view.accessibilityElementsHidden = true
            return view
        }
        return mark
    }

    private func badge(_ value: String?, symbol: String, round: Bool = false) -> MenuBox {
        let drawn = value.map { MenuBox.text($0, text.font(.subheadline, .semibold), PaperPalette.inkSoft, width: 38, alignment: .center) }
            ?? MenuBox.icon(symbol, size: 16, weight: .semibold, color: PaperPalette.inkSoft)
        return MenuBox.positioned([(drawn, CGPoint(x: (38 - drawn.size.width) / 2, y: (38 - drawn.size.height) / 2))],
                                  width: 38, height: 38).card(.init(radius: round ? 19 : 10, fill: PaperPalette.paper,
                                                                   border: .init(width: 0, color: .clear)))
    }

    private func button(_ button: BotLinks.Button, width: CGFloat? = nil, kind: PressKind = .change,
                        danger: Bool = false, centered: Bool = false, asLink: Bool = false, person: Bool = false) -> MenuBox {
        let title = words.string(button.label)
        let main = button.look == .main && !danger
        let limit = width ?? self.width
        let symbol = button.checks ? DeviceOwnerCheck.current().symbol : nil
        let control = control(title, width: limit, main: main, plain: asLink || danger, danger: danger, centered: centered,
                              symbol: symbol, spinning: spinning == button.number, enabled: !busy || kind == .browse,
                              language: button.label.language, person: person) { press(button, kind) }
        if kind != .token { return control }
        return MenuBox(size: control.size) {
            let view = control.make()
            view.accessibilityIdentifier = "bot-links-token-submit"
            return view
        }
    }

    private func control(_ title: String, width: CGFloat, main: Bool, plain: Bool, danger: Bool, centered: Bool,
                         symbol: String?, spinning: Bool, enabled: Bool, language: String?,
                         person: Bool = false, perform: @escaping () -> Void) -> MenuBox {
        let font = text.font(.subheadline, .semibold)
        let color = main ? PaperPalette.paper : danger ? PaperPalette.brick : plain ? PaperPalette.info : PaperPalette.ink
        let trailingRoom: CGFloat = symbol == nil ? 0 : font.pointSize + 8
        let padding: CGFloat = plain ? 0 : 24
        let content = max(1, width - trailingRoom - padding)
        let measured = PaperText.size(title, font: font, width: content)
        let label = MenuBox.text(title, font, color, width: min(content, ceil(measured.width) + 1), alignment: .center)
        let face = symbol.map { MenuBox.icon($0, size: font.pointSize, color: color) }
        let line = face.map { MenuBox.line([$0, label], gap: 7) } ?? label
        let height = max(44, line.size.height + 16)
        let span = centered || plain ? width : min(width, line.size.width + padding)
        let parts = spinning ? MenuBox.spinner(color, category: category) : line
        let x = centered || !plain ? (span - parts.size.width) / 2 : 0
        let frame = MenuBox.positioned([(parts, CGPoint(x: x, y: (height - parts.size.height) / 2))], width: span, height: height)
        let surface = plain ? frame : frame.card(.init(radius: min(26, height / 2), fill: main ? PaperPalette.ink : PaperPalette.card,
                                                       border: .init(width: 1, color: main ? .clear : PaperPalette.hairline)))
        if person {
            return .init(size: surface.size) {
                let button = BotLinksPersonControl(frame: .zero)
                let body = surface.make()
                body.frame = CGRect(origin: .zero, size: surface.size)
                body.isUserInteractionEnabled = false
                button.addSubview(body)
                button.accessibilityLabel = title
                button.accessibilityLanguage = language
                button.isEnabled = enabled && !spinning
                button.alpha = enabled || spinning ? 1 : 0.35
                button.whenPressed { time in if allowsPersonPress(time) { perform() } }
                return button
            }
        }
        let action = surface.action(title, enabled: enabled && !spinning, perform: perform)
        return .init(size: action.size) {
            let view = action.make()
            view.accessibilityLanguage = language
            if spinning { view.alpha = 1 }
            return view
        }
    }

    private static func disableControls(in view: UIView) {
        if let control = view as? UIControl {
            control.isEnabled = false
            control.accessibilityTraits.insert(.notEnabled)
        }
        for child in view.subviews { disableControls(in: child) }
    }
}
