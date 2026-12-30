import SubcChatAskSupport
import UIKit

private typealias UI = AskPageUI
private typealias Pal = AskPageUI.Palette
private typealias Font = AskPageFonts

/// Keeps each editor's ancestors mounted for the lifetime of its form round.
@MainActor final class AskFormRows {
    @MainActor final class Question {
        let content = AskPageColumn()
        lazy var card = AskPageCard(content, radius: 18)
        let choices = AskPageColumn()
        var text: (box: MentionTextBoxView, card: AskPageCard, content: AskPageColumn)?
        var number: AskFormNumberRows?
    }

    let round: Int
    let content = AskPageColumn()
    var questions: [String: Question] = [:]

    init(round: Int) { self.round = round }
}

extension AskDetailView {
    func formSection(_ ask: AskRequest) -> UIView {
        guard let round = AskForm.currentRound(of: ask) else {
            formRows = nil
            return UI.block(String(localized: .Asks.askYourAnswers), [UI.text(String(localized: .Asks.askFormUnreadable), Font.body, Pal.inkSoft)])
        }
        let mounted = formRows.flatMap { $0.round == round.round ? $0 : nil } ?? AskFormRows(round: round.round)
        formRows = mounted
        let questionIDs = Set(round.questions.map(\.id))
        mounted.questions = mounted.questions.filter { questionIDs.contains($0.key) }
        var rows: [AskPageColumn.Row] = []
        let earlier = AskForm.earlierRounds(of: ask)
        if !earlier.isEmpty {
            let label = earlier.count == 1 ? String(localized: .Asks.askEarlier) : String(localized: .Asks.askEarlierRounds(count: earlier.count))
            let chevron = AskPageDisclosureChevron("chevron.down", angle: .pi, color: Pal.inkSoft)
            let line = AskPageLine(body: UI.text(label, Font.action), trailing: chevron)
            let disclosure = AskPageDisclosure(label, header: line, isOpen: earlierRoundsOpen, gap: 10,
                updateHeader: { button, open in
                    chevron.setOpen(open)
                    if open { button.accessibilityTraits.insert(.selected) }
                    else { button.accessibilityTraits.remove(.selected) }
                }, makeBody: { [weak self] open in
                    guard let self, open else { return nil }
                    return AskFormAnswerList(rounds: earlier, project: referenceProject,
                                             mentions: .fleet(directory: referenceDirectory), linkScope: linkScope)
                }, didToggle: { [weak self] in self?.earlierRoundsOpen = $0 },
                relayout: { [weak self] in self?.layoutDisclosure($0) })
            rows.append(.init(view: AskPageCard(disclosure, radius: 18)))
        }
        rows.append(.init(view: UI.section(String(localized: .Asks.askYourAnswers)), before: rows.isEmpty ? 0 : 14, inset: 2, fillsWidth: false))
        let sendSlot = AskPageControlSlot()
        var displayed: (Bool, Bool)?
        let updateSend = { [weak self, weak sendSlot] in
            guard let self, let sendSlot else { return }
            let sending = isSending(.form)
            let armed = sending || model.isFormArmed(requestID: ask.requestID)
            let sendable = model.formDrafts[ask.requestID]?.wireAnswers(for: round) != nil
            if let displayed, displayed == (armed, sendable) { return }
            let label = armed ? documentNotes.confirmation(String(localized: .Asks.askArmed)) : documentNotes.sendTitle(multiple: true)
            let send = UI.capsule(label, armed: armed, enabled: canSend && sendable,
                                  sending: sending, showsSendingLabel: true) { [weak self] in
                guard let self else { return }
                self.send(.form) {
                     if let updated = await self.model.submitForm(ask) {
                         self.formVoiceTextSent(ask)
                         self.didUpdateRecord(updated)
                     }
                }
            }
            if sendable {
                sendSlot.show(send)
            } else {
                let note = UI.text(String(localized: .Asks.formFixToSend), Font.meta, Pal.inkSoft)
                sendSlot.show(AskTrailingColumn([send, note], gap: 6))
            }
            displayed = (armed, sendable)
            relayoutContent(from: sendSlot)
        }
        updateSend()
        rows += round.questions.map { question in
            let questionRows = mounted.questions[question.id] ?? AskFormRows.Question()
            mounted.questions[question.id] = questionRows
            return .init(view: formQuestion(question, ask: ask, mounted: questionRows, updateSend: updateSend), before: 14)
        }
        rows.append(.init(view: answerPhotos.row(for: ask, send: sendSlot), before: 18))
        if let line = notesLine() { rows.append(.init(view: line, before: 12)) }
        mounted.content.setRows(rows)
        return mounted.content
    }

    private func formQuestion(_ question: AskFormQuestion, ask: AskRequest, mounted: AskFormRows.Question,
                              updateSend: @escaping () -> Void) -> UIView {
        let title = inline(question.title, font: AgentBoardRow.Font.question.ui)
        let header: UIView
        if let subtitle = question.subtitle, !subtitle.isEmpty {
            header = UI.column([title, inline(subtitle, color: Pal.inkSoft)], gap: 4)
        } else { header = title }
        let key = "form-\(ask.requestID)-\(ask.round ?? 0)-\(question.id)"
        let value = model.formDrafts[ask.requestID]?.values[question.id]
        var rows: [UIView] = [header]
        let content = mounted.content
        var fixedRowCount = 0
        var displayedProblem: AskForm.Problem?
        let updateProblem = { [weak self, weak content] in
            guard let self, let content else { return }
            let problem = model.formProblem(for: question, requestID: ask.requestID)
            guard problem != displayedProblem else { return }
            displayedProblem = problem
            let tail = problem.map { problem in
                let computer = model.computerName(for: ask.requestID, in: computerNames)
                return AskPageColumn.Row(view: UI.caption(problem.text(for: question, computer: computer),
                    symbol: "exclamationmark.circle", color: Pal.brick), before: 12)
            }
            content.replaceTrailingRows(after: fixedRowCount, with: tail.map { [$0] } ?? [])
            relayoutContent(from: content)
        }
        let set: (AskFormDraft.Value) -> Void = { [weak self] value in
            self?.model.setFormValue(value, question: question.id, requestID: ask.requestID)
        }
        let edit: (AskFormDraft.Value) -> Void = { [weak self] value in
            self?.editFormValue(value, question: question.id, requestID: ask.requestID)
            updateProblem()
            updateSend()
        }
        switch (AskForm.Kind(question.kind), value) {
        case (.unknown, _):
            var pieces: [UIView] = [UI.text(String(localized: .Asks.askFormNewer), Font.body, Pal.inkSoft)]
            if let recommended = question.recommended {
                pieces.append(AskPageInlineProse(text: AskForm.jsonText(recommended), style: AskPageProse.body,
                     mentions: .init(), verbatim: true, linkScope: linkScope))
            }
            rows.append(UI.column(pieces, gap: 6))
        case (.single, .choice?), (.single, .own?):
            rows.append(choices(question, value: value, ask: ask, key: key, mounted: mounted, multiple: false, set: set, edit: edit))
        case (.multi, .choices?), (.multi, .choicesWithOwn?):
            rows.append(choices(question, value: value, ask: ask, key: key, mounted: mounted, multiple: true, set: set, edit: edit))
        case let (.text, .text(text)?):
            rows.append(formText(text, question: question, key: key, mounted: mounted, limit: AskForm.textLimit, lines: 1...4,
                                 recommended: { Self.recommended($0, question: question) }) { edit(.text($0)) })
        case let (.longText, .text(text)?):
            rows.append(formText(text, question: question, key: key, mounted: mounted, limit: AskForm.longTextLimit, lines: 4...12,
                                 recommended: { Self.recommended($0, question: question) }) { edit(.text($0)) })
        case let (.number, .number(text)?):
            rows.append(number(question, text: text, key: key, mounted: mounted,
                               stepTo: { set(.number($0)) }) { edit(.number($0)) })
        default: break
        }
        fixedRowCount = rows.count
        content.setRows(UI.rows(rows, gap: 12))
        updateProblem()
        return mounted.card
    }

    private static func recommended(_ text: String, question: AskFormQuestion) -> Bool {
        if case let .string(recommended)? = question.recommended { return !text.isEmpty && text == recommended }
        return false
    }

    private func choices(_ question: AskFormQuestion, value: AskFormDraft.Value?, ask: AskRequest, key: String,
                         mounted: AskFormRows.Question,
                         multiple: Bool, set: @escaping (AskFormDraft.Value) -> Void,
                         edit: @escaping (AskFormDraft.Value) -> Void) -> UIView {
        let chosen: Set<String>
        let own: String?
        switch value {
        case let .choice(id)?: chosen = Set(id.map { [$0] } ?? []); own = nil
        case let .choices(ids)?: chosen = ids; own = nil
        case let .own(text)?: chosen = []; own = text
        case let .choicesWithOwn(ids, text)?: chosen = ids; own = text
        default: chosen = []; own = nil
        }
        func symbol(_ selected: Bool) -> String {
            multiple ? (selected ? "checkmark.square.fill" : "square") : (selected ? "largecircle.fill.circle" : "circle")
        }
        let enabled = !model.isSubmitting
        var views: [UIView] = (question.options ?? []).map { option in
            let selected = chosen.contains(option.id)
            let showRecommendation = switch question.recommended {
            case let .string(value)?: value == option.id
            case let .array(items)?: items.contains(.string(option.id))
            default: false
            }
            let last = showRecommendation ? UI.text(String(localized: .Asks.askRecommended), Font.meta, Pal.amber) : nil
            var rows: [UIView] = [AskPageLine(body: UI.text(option.label, Font.option), trailing: last,
                                             topAligned: true, alignsTextBaseline: true)]
            if let detail = option.detail, !detail.isEmpty { rows.append(inline(detail, color: Pal.inkSoft)) }
            let accessory = UI.symbol(symbol(selected), font: .preferredFont(forTextStyle: .body), color: selected ? Pal.amber : Pal.inkFaint)
            let content = AskPageLine(leading: accessory, body: UI.column(rows, gap: 3), gap: 10, topAligned: true)
            let optionContent: UIView = multiple ? content : AskPageBottomPixel(content)
            let card = AskPageCard(optionContent, radius: 14, fill: selected ? Pal.amberWash : Pal.card,
                                   stroke: selected ? Pal.amberLine : Pal.hairline, inset: 12)
            let label = [option.label, showRecommendation ? String(localized: .Asks.askRecommended) : nil, option.detail].compactMap { $0 }.joined(separator: ", ")
            return AskPageButton(label, content: card, enabled: enabled, traits: selected ? .selected : [], disabledOpacity: 0.35) {
                if multiple || !selected || own != nil { Haptics.play(.selection) }
                if multiple {
                    let ids = chosen.symmetricDifference([option.id])
                    set(own.map { .choicesWithOwn(ids, $0) } ?? .choices(ids))
                } else { set(.choice(option.id)) }
            }
        }
        let selected = own != nil
        let ownLabel = String(localized: .Asks.askWriteOwn)
        let icon = UI.symbol(symbol(selected), font: .preferredFont(forTextStyle: .body), color: selected ? Pal.amber : Pal.inkFaint)
        let line = AskPageLine(leading: icon, body: UI.text(ownLabel, Font.option), gap: 10)
        let card = AskPageCard(line, radius: 14, fill: selected ? Pal.amberWash : Pal.card,
                               stroke: selected ? Pal.amberLine : Pal.hairline, inset: 12)
        views.append(AskPageButton(ownLabel, content: card, enabled: enabled, traits: selected ? .selected : [], disabledOpacity: 0.35) { [weak self] in
            if multiple, own != nil {
                Haptics.play(.selection)
                set(.choices(chosen))
            } else {
                if own == nil { Haptics.play(.selection) }
                let text = own ?? self?.model.formDrafts[ask.requestID]?.ownTexts[question.id] ?? ""
                set(multiple ? .choicesWithOwn(chosen, text) : .own(text))
            }
        })
        if let own {
            views.append(formText(own, question: question, key: key + "-own", mounted: mounted, limit: AskForm.textLimit, lines: 1...4,
                                  enabled: enabled) { edit(multiple ? .choicesWithOwn(chosen, $0) : .own($0)) })
        }
        mounted.choices.setRows(UI.rows(views, gap: 8))
        return mounted.choices
    }

    private func formText(_ text: String, question: AskFormQuestion, key: String, mounted: AskFormRows.Question, limit: Int,
                          lines: ClosedRange<Int>, recommended: @escaping (String) -> Bool = { _ in false },
                          enabled: Bool = true, change: @escaping (String) -> Void) -> UIView {
        let box = editor(key: key, placeholder: String(localized: .Asks.askTypeAnswer), text: text, lines: lines,
                         identifier: "ask-form-answer")
        let voice = voiceInput(for: box, key: key, ask: current, enabled: enabled)
        voice.visibleWords = { question.visibleWords }
        let textRows = mounted.text.flatMap { $0.box === box ? $0 : nil } ?? {
            let row = VoiceInputEditorRow(editor: box, voice: voice) { [weak box] width in
                box?.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height ?? 0
            }
            let card = AskPageCard(row, radius: 12, fill: Pal.bubble, stroke: .clear, inset: 10, castsShadow: false)
            return (box, card, AskPageColumn([.init(view: card)]))
        }()
        mounted.text = textRows
        let (_, input, content) = textRows
        // Disabling a focused text view ends editing. Apply the sending state once it blurs.
        if !box.editor.isFirstResponder { box.editor.isEditable = enabled }
        box.onFocus = { [weak self, weak input, weak box] focused in
            if focused, let input { self?.revealCard(input) }
            if !focused { box?.editor.isEditable = enabled }
        }
        var displayed: (Bool, Int?)?
        let updateDetails = { [weak self, weak content] (text: String) in
            guard let content else { return }
            let isRecommended = recommended(text)
            let used = text.unicodeScalars.count
            let count = used > limit - 20 ? used : nil
            if let displayed, displayed == (isRecommended, count) { return }
            displayed = (isRecommended, count)
            let tail: [AskPageColumn.Row]
            if isRecommended || count != nil {
                let first = isRecommended ? UI.text(String(localized: .Asks.askRecommended), Font.meta, Pal.amber) : UIView()
                let last = count.map { UI.text("\($0) / \(limit)", Font.meta, $0 > limit ? Pal.brick : Pal.inkSoft) }
                tail = [.init(view: AskPageLine(body: first, trailing: last), before: 4)]
            } else { tail = [] }
            content.replaceTrailingRows(after: 1, with: tail)
            self?.relayoutContent(from: content)
        }
        updateDetails(text)
        box.onChange = { [weak voice] text in
            voice?.fieldDidChange()
            change(text)
            updateDetails(text)
        }
        return content
    }
}

extension AskDetailView {
    private func number(_ question: AskFormQuestion, text: String, key: String, mounted: AskFormRows.Question,
                        stepTo: @escaping (String) -> Void,
                        edit: @escaping (String) -> Void) -> UIView {
        let input = numberEditors[key] ?? UITextField()
        if numberEditors[key] == nil {
            numberEditors[key] = input
            input.placeholder = String(localized: .Asks.askNumber)
            input.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
            input.textAlignment = .center
            input.textColor = Pal.ink
        }
        if input.text != text { input.text = text }
        let keyboard: UIKeyboardType = (question.min ?? -1) < 0 ? .numbersAndPunctuation
            : (AskForm.decimals(for: question) == 0 ? .numberPad : .decimalPad)
        if input.keyboardType != keyboard { input.keyboardType = keyboard }
        let rows = mounted.number ?? AskFormNumberRows(input)
        mounted.number = rows
        let field = rows.field
        _ = field.resize(toWidth: max(60, input.intrinsicContentSize.width - 1))
        let unit = question.unit.flatMap { $0.isEmpty ? nil : UI.text($0, Font.body, Pal.inkSoft) }
        let canStep = question.step != nil || question.integer == true
        func step(_ direction: Int) -> UIView {
            let symbol = UI.symbol(direction < 0 ? "minus" : "plus", font: .systemFont(ofSize: 15, weight: .semibold), color: Pal.ink)
            return AskPageButton(direction < 0 ? String(localized: .Asks.askNumberDown) : String(localized: .Asks.askNumberUp),
                content: AskPageCard(symbol, radius: 18, fill: Pal.bubble, stroke: .clear, inset: 0, castsShadow: false), size: CGSize(width: 36, height: 36)) { [weak input] in
                    if let next = AskForm.stepped(AskForm.number(from: input?.text ?? ""), by: direction, for: question) {
                        stepTo(AskForm.numberText(next, for: question))
                    }
                }
        }
        rows.setAccessories(unit: unit, decrease: canStep ? step(-1) : nil, increase: canStep ? step(1) : nil)
        let range = Self.numberRangeText(question)
        let content = rows.content
        var displayedRecommendation: Bool?
        let updateRecommendation = { [weak content] (text: String) -> Bool in
            guard let content else { return false }
            let isRecommended = AskForm.recommendedNumber(question).map { AskForm.number(from: text) == $0 } ?? false
            guard displayedRecommendation != isRecommended else { return false }
            displayedRecommendation = isRecommended
            var tail: [AskPageColumn.Row] = []
            if range != nil || isRecommended {
                let label = range.map { UI.text($0, Font.meta, Pal.inkSoft) } ?? UIView()
                let recommended = isRecommended ? UI.text(String(localized: .Asks.askRecommended), Font.meta, Pal.amber) : nil
                tail.append(.init(view: AskPageLine(body: label, trailing: recommended, topAligned: true), before: 6.33))
            }
            content.replaceTrailingRows(after: 1, with: tail)
            return true
        }
        _ = updateRecommendation(text)
        input.addAction(UIAction(identifier: .init("ask-number-edit")) { [weak self, weak input, weak field, weak content] _ in
            guard let input, let field, let content else { return }
            let text = input.text ?? ""
            edit(text)
            let widthChanged = field.resize(toWidth: max(60, input.intrinsicContentSize.width - 1))
            if updateRecommendation(text) || widthChanged { self?.relayoutContent(from: content) }
        }, for: .editingChanged)
        return content
    }

    private static func numberRangeText(_ question: AskFormQuestion) -> String? {
        func render(_ number: Double) -> String { AskForm.numberText(number, for: question) }
        var parts: [String] = []
        switch (question.min, question.max) {
        case let (low?, high?): parts.append(String(localized: .Asks.formConstraintBetween(low: render(low), high: render(high))))
        case let (low?, nil): parts.append(String(localized: .Asks.formConstraintAtLeast(low: render(low))))
        case let (nil, high?): parts.append(String(localized: .Asks.formConstraintAtMost(high: render(high))))
        case (nil, nil): break
        }
        if let step = question.step { parts.append(String(localized: .Asks.formConstraintStep(step: render(step)))) }
        else if question.integer == true { parts.append(String(localized: .Asks.formConstraintWholeNumbers)) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// The recorded answers are shown in their original order, with recommended
/// answers marked separately from the answer text. `ownAnswer` leads in an
/// answer that isn't one of the options.
@MainActor func AskFormAnswerList(rounds: [AskFormRound], project: ProjectInformation? = nil,
                                 mentions: MentionDisplaySnapshot = .fleet(), linkScope: ChatLinkScope? = nil,
                                 ownAnswer: String = String(localized: .Asks.ownWordsAnswer)) -> UIView {
    let answers = rounds.flatMap { round in
        round.questions.map { question -> UIView in
            let title = AskPageInlineProse(text: TextReferenceLinks.markdown(question.title, project: project),
                style: ProseStyle(font: Font.meta, color: Pal.inkSoft), mentions: mentions, linkScope: linkScope)
            let line: UIView
            if let answer = round.answers?[question.id] {
                let text = AskPageInlineProse(text: AskForm.answerText(answer.value, for: question, own: ownAnswer),
                                              style: AskPageProse.body, mentions: .init(), verbatim: true, avoidsOrphans: true, linkScope: linkScope)
                let recommendation = answer.source == "recommended" ? UI.text(String(localized: .Asks.askRecommended), Font.meta, Pal.amber) : nil
                line = AskPageLine(body: text, trailing: recommendation ?? UIView(), topAligned: true)
            } else {
                line = UI.text(String(localized: .Asks.answerMissing), Font.body, Pal.inkFaint)
            }
            return UI.column([title, line], gap: 3)
        }
    }
    return UI.column(answers, gap: 12)
}

private final class AskTrailingColumn: UIView {
    private let views: [UIView]
    private let gap: CGFloat

    init(_ views: [UIView], gap: CGFloat) {
        self.views = views
        self.gap = gap
        super.init(frame: .zero)
        views.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let sizes = views.map { $0.sizeThatFits(size) }
        return CGSize(width: sizes.map(\.width).max() ?? 0,
                      height: sizes.map(\.height).reduce(0, +) + gap * CGFloat(max(0, sizes.count - 1)))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var y: CGFloat = 0
        for view in views {
            let size = view.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
            view.frame = CGRect(x: bounds.width - size.width, y: y, width: size.width, height: size.height)
            y += size.height + gap
        }
    }
}

@MainActor final class AskFormNumberRows {
    let field: AskPageFixedView
    private let value: AskPageLine
    private let pill: AskNumberPill
    private let steps: AskPageLine
    let content: AskPageColumn

    init(_ input: UITextField) {
        field = AskPageFixedView(input, height: 21)
        value = AskPageLine(leading: field, body: UIView(), gap: 0, fitsContent: true)
        pill = AskNumberPill(value)
        steps = AskPageLine(body: pill, gap: 10, fitsContent: true)
        content = AskPageColumn([.init(view: steps, fillsWidth: false)])
    }

    func setAccessories(unit: UIView?, decrease: UIView?, increase: UIView?) {
        value.setParts(leading: field, body: unit ?? UIView(), gap: unit == nil ? 0 : 6)
        steps.setParts(leading: decrease, body: pill, trailing: increase, gap: 10)
    }
}

private final class AskNumberPill: UIView {
    private let content: UIView

    init(_ content: UIView) {
        self.content = content
        super.init(frame: .zero)
        backgroundColor = Pal.bubble
        layer.cornerRadius = 18
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let measured = content.sizeThatFits(CGSize(width: max(0, size.width - 24), height: size.height))
        return CGSize(width: measured.width + 24, height: measured.height + 16)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds.insetBy(dx: 12, dy: 8)
    }
}

private final class AskPageBottomPixel: UIView {
    private let content: UIView

    init(_ content: UIView) {
        self.content = content
        super.init(frame: .zero)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    private var pixel: CGFloat { 1 / max(1, traitCollection.displayScale) }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let fitted = content.sizeThatFits(size)
        return CGSize(width: fitted.width, height: fitted.height + pixel)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - pixel))
    }
}
