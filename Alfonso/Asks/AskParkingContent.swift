import SubcChatAskSupport
import UIKit

private typealias UI = AskPageUI
private typealias Pal = AskPageUI.Palette
private typealias Font = AskPageFonts

extension AskDetailView {
    func parkedBand(_ mark: AskParkMark, ask: AskRequest) -> UIView {
        let status = UI.caption(mark.title(now: now()), symbol: "bookmark", color: Pal.inkSoft)
        var summary = [status]
        if let note = mark.note, !note.isEmpty { summary.append(UI.text(note, Font.meta, Pal.inkSoft)) }
        let unpark: AskPageButton? = model.canChangeParking(requestID: ask.requestID)
            ? AskPageButton(String(localized: .Asks.parkBack), content: UI.text(String(localized: .Asks.parkBack), Font.action, Pal.ink), enabled: canSend) { [weak self] in
                self?.send(.unpark) { [weak self] in await self?.model.changeParking(.unpark, for: ask) }
            } : nil
        let line = AskPageLine(body: UI.column(summary, gap: 5), trailing: unpark, gap: 12)
        return AskPageCard(line, radius: 16, fill: Pal.inkSoft.withAlphaComponent(0.08), stroke: .clear,
                           inset: 12, castsShadow: false)
    }

    func actionCard(_ ask: AskRequest, canPark: Bool, dismiss: UIView) -> UIView {
        var rows: [AskPageColumn.Row] = []
        if canPark {
            rows.append(.init(view: parkDraft.map { parkForm(ask, draft: $0) } ?? parkRow(ask)))
            rows.append(.init(view: actionDivider(), before: 12))
        }
        rows.append(.init(view: dismiss, before: rows.isEmpty ? 0 : 12))
        return AskPageCard(AskPageColumn(rows), radius: 18)
    }

    private func actionDivider() -> UIView {
        let divider = UIView()
        divider.backgroundColor = Pal.hairline
        return AskPageFixedView(divider, height: 1 / max(view.traitCollection.displayScale, 1))
    }

    /// What the person can still do with an answered or closed question: open it
    /// again, or open it parked. Where that can't be done, the section says why
    /// when the computer does, and is missing otherwise.
    func openAgainSection(_ ask: AskRequest) -> UIView? {
        guard model.canOpenAgain(ask) else {
            guard !ask.isPending, model.recipient(of: ask.requestID) == nil, let reason = ask.reopenBlocked else { return nil }
            return AskPageColumn([.init(view: UI.text(AskOpenAgainWords.blocked(reason), Font.meta, Pal.inkSoft), inset: 4, fillsWidth: false)])
        }
        let asker = AskAsker.clarificationRecipient(ask, in: referenceDirectory)
        let open: UIView = if let openAgainDraft {
            noteForm(draft: openAgainDraft, field: ("open-again-note", String(localized: .Asks.againNote)), title: String(localized: .Asks.againOpen),
                     explanation: String(localized: asker.openAgainExplanation), control: .openAgain, edit: { [weak self] in self?.openAgainDraft = $0 }) { [weak self] text in
                await self?.model.openAgain(.open(draft: text), for: ask) == true
            }
        } else {
            noteRow(symbol: "arrow.uturn.backward", title: String(localized: .Asks.againOpen), explanation: String(localized: asker.openAgainExplanation)) { [weak self] in
                self?.openAgainDraft = ""
            }
        }
        let parkExplanation = String(localized: .Asks.againParkExplained)
        let park: UIView = if let parkDraft {
            noteForm(draft: parkDraft, field: ("park-note", String(localized: .Asks.parkNote)), title: String(localized: .Asks.park),
                     explanation: parkExplanation, control: .park, edit: { [weak self] in self?.parkDraft = $0 }) { [weak self] text in
                guard case let .park(note) = AskParkingChange.park(draft: text) else { return false }
                return await self?.model.openAgain(.park(note: note), for: ask) == true
            }
        } else {
            noteRow(symbol: "bookmark", title: String(localized: .Asks.park), explanation: parkExplanation) { [weak self] in self?.parkDraft = "" }
        }
        return AskPageCard(AskPageColumn([.init(view: open), .init(view: actionDivider(), before: 12), .init(view: park, before: 12)]), radius: 18)
    }

    /// How a question had ended before it was opened again, and by whom.
    func openedAgainBand(_ previous: AskPreviousOutcome, ask: AskRequest) -> UIView {
        let asker = AskAsker.clarificationRecipient(ask, in: referenceDirectory)
        var title = String(localized: previous.reopenedBy == "asker" ? asker.openedAgainTitle : .Asks.againByYou)
        if let at = previous.reopenedAtMs { title += " · " + AgentPagePresentation.compactAge(at, now: now()) }
        var lines = [UI.caption(title, symbol: "arrow.uturn.backward", color: Pal.inkSoft)]
        if let note = previous.note, !note.isEmpty { lines.append(UI.text(note, Font.meta, Pal.inkSoft)) }
        // A form shows the answers of its earlier rounds itself.
        if let answer = previous.answer, !answer.isEmpty {
            let label: LocalizedStringResource = previous.outcome == "default" ? .Asks.againEarlierDefault : .Asks.againEarlierAnswer
            lines.append(UI.column([UI.text(String(localized: label), Font.meta, Pal.inkFaint), UI.text(answer, Font.body, Pal.ink)], gap: 2))
        } else if previous.outcome == "dismissed" {
            lines.append(UI.text(String(localized: .Asks.againEarlierDismissed), Font.meta, Pal.inkSoft))
        }
        return AskPageCard(UI.column(lines, gap: 7), radius: 16, fill: Pal.inkSoft.withAlphaComponent(0.08), stroke: .clear,
                           inset: 12, castsShadow: false)
    }

    func actionRow(symbol: String, title: String, detail: String, color: UIColor, detailColor: UIColor = Pal.inkFaint,
                   sending: Bool = false) -> UIView {
        // The icon shares the title line's height, not that of the wrapped explanation.
        let icon = AskPageFixedView(UI.mark(symbol, font: Font.action, color: color, sending: sending),
                                    width: 22, height: Font.action.lineHeight)
        let text = UI.column([UI.text(title, Font.action, color), UI.text(detail, Font.meta, detailColor)], gap: 3)
        return AskPageLine(leading: icon, body: text, gap: 10, topAligned: true)
    }

    private func parkRow(_ ask: AskRequest) -> AskPageButton {
        let asker = AskAsker.clarificationRecipient(ask, in: referenceDirectory)
        return noteRow(symbol: "bookmark", title: String(localized: .Asks.park), explanation: String(localized: asker.parkingExplanation)) { [weak self] in
            self?.parkDraft = ""
        }
    }

    private func noteRow(symbol: String, title: String, explanation: String, open: @escaping () -> Void) -> AskPageButton {
        let row = AskPageButton(title, content: actionRow(symbol: symbol, title: title, detail: explanation, color: Pal.ink), enabled: canSend, action: open)
        row.accessibilityHint = explanation
        return row
    }

    private func parkForm(_ ask: AskRequest, draft: String) -> UIView {
        let asker = AskAsker.clarificationRecipient(ask, in: referenceDirectory)
        return noteForm(draft: draft, field: ("park-note", String(localized: .Asks.parkNote)), title: String(localized: .Asks.park),
                        explanation: String(localized: asker.parkingFormExplanation), control: .park,
                        edit: { [weak self] in self?.parkDraft = $0 }) { [weak self] text in
            await self?.model.changeParking(.park(draft: text), for: ask) == true
        }
    }

    /// The step after a row was tapped: a field for a note, what the button does,
    /// and the button. `edit` keeps the note, and nil closes the step.
    private func noteForm(draft: String, field: (key: String, placeholder: String), title: String, explanation: String, control: SendControl,
                          edit: @escaping (String?) -> Void, press: @escaping @MainActor (String) async -> Bool) -> UIView {
        let input = editor(key: field.key, placeholder: field.placeholder, text: draft, identifier: "ask-" + field.key)
        input.editor.isEditable = canSend
        input.onChange = { [weak input] text in
            let trimmed = AskParkingChange.limitedNote(text)
            if trimmed != text { input?.text = trimmed }
            edit(trimmed)
        }
        let button = UI.capsule(title, enabled: canSend, sending: isSending(control), showsSendingLabel: true) { [weak self, weak input] in
            let text = input?.text ?? ""
            input?.editor.resignFirstResponder()
            self?.send(control) { if await press(text) { edit(nil) } }
        }
        let cancel = AskPageButton(String(localized: .Asks.cancel), content: UI.text(String(localized: .Asks.cancel), Font.action, Pal.inkSoft), enabled: canSend) { [weak input] in
            input?.editor.resignFirstResponder()
            edit(nil)
        }
        let controls = AskPageLine(leading: cancel, body: UIView(), trailing: button, gap: 0)
        return AskPageColumn([.init(view: input), .init(view: UI.text(explanation, Font.meta, Pal.inkFaint), before: 10, fillsWidth: false),
                              .init(view: controls, before: 20)])
    }
}

private extension AskClarificationRecipient {
    var openAgainExplanation: LocalizedStringResource {
        switch self {
        case let .fonso(name): .Asks.againExplained(name: name)
        case let .workerOf(name): .Asks.againExplainedWorkerOf(lead: name)
        case .unnamedWorker: .Asks.againExplainedTheWorker
        case .unnamedFonso: .Asks.againExplainedTheFonso
        }
    }

    var openedAgainTitle: LocalizedStringResource {
        switch self {
        case let .fonso(name): .Asks.againByAsker(name: name)
        case let .workerOf(name): .Asks.againByAskerWorkerOf(lead: name)
        case .unnamedWorker: .Asks.againByAskerTheWorker
        case .unnamedFonso: .Asks.againByAskerTheFonso
        }
    }

    var parkingExplanation: LocalizedStringResource {
        switch self {
        case let .fonso(name): .Asks.parkExplained(name: name)
        case let .workerOf(name): .Asks.parkExplainedWorkerOf(lead: name)
        case .unnamedWorker: .Asks.parkExplainedTheWorker
        case .unnamedFonso: .Asks.parkExplainedTheFonso
        }
    }

    var parkingFormExplanation: LocalizedStringResource {
        switch self {
        case let .fonso(name): .Asks.parkFormExplained(name: name)
        case let .workerOf(name): .Asks.parkFormExplainedWorkerOf(lead: name)
        case .unnamedWorker: .Asks.parkFormExplainedTheWorker
        case .unnamedFonso: .Asks.parkFormExplainedTheFonso
        }
    }
}
